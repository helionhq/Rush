"""Shared sculpting toolkit for the hero road cars (``car_m5`` sedan, ``car_suv`` super-SUV).

The hero bodies are PCHIP cross-section lofts (see ``car_m5.py`` / ``car_suv.py``). This module adds
the pieces that turn the loft into a believable production car:

* :class:`EndFace` -- the nose / tail fascia as a dense heightfield spanning the end-ring outline.
  Bumper bulges, rounded corners, recessed pockets (kidneys, intakes, diffuser tunnels, plate coves,
  lamp housings) and proud lenses are all *one watertight skin*: no coplanar stickers, no z-fighting.
* :func:`emit_skin` -- emits the body loft with per-triangle materials, so a material boundary may run
  diagonally through the station lattice (Hofmeister kink, swept D-pillar, swept headlight housings).
* :class:`Surface` -- samples the lofted skin at (z, fractional ring index) with normal lift.
* Lofted parts: :func:`frame_loop` (grille/lamp surrounds), :func:`exhaust_tip`, :func:`lip_spoiler`,
  :func:`aero_mirror`, :func:`surface_strip`, :func:`add_prism`.

SceneKit Y-up, forward = -Z, rear = +Z. Everything left of X = 0 is the mirror image of the right.
"""

from __future__ import annotations

import math

import numpy as np

from .mesh_utils import CarMeshBuilder

_MX = np.array([-1.0, 1.0, 1.0])


def smoothstep(e0, e1, x):
    t = np.clip((np.asarray(x, dtype=float) - e0) / (e1 - e0), 0.0, 1.0)
    r = t * t * (3.0 - 2.0 * t)
    return float(r) if np.ndim(r) == 0 else r


def _tri(b: CarMeshBuilder, g, m, p0, p1, p2, mirror=True):
    p0, p1, p2 = np.asarray(p0, float), np.asarray(p1, float), np.asarray(p2, float)
    if np.linalg.norm(np.cross(p1 - p0, p2 - p0)) < 1e-9:
        return
    b.add_triangle(g, m, p0, p1, p2)
    if mirror:
        b.add_triangle(g, m, p0 * _MX, p2 * _MX, p1 * _MX)


# --------------------------------------------------------------------------- #
# 2D polygon helpers (x >= 0 half of a fascia, (x, y) in metres)
# --------------------------------------------------------------------------- #
def inside_poly(px, py, poly) -> np.ndarray:
    """Vectorised even-odd point-in-polygon test."""
    poly = np.asarray(poly, dtype=float)
    x, y = poly[:, 0], poly[:, 1]
    xj, yj = np.roll(x, 1), np.roll(y, 1)
    px = np.asarray(px, dtype=float)[..., None]
    py = np.asarray(py, dtype=float)[..., None]
    with np.errstate(divide="ignore", invalid="ignore"):
        xc = (xj - x) * (py - y) / np.where(np.abs(yj - y) < 1e-12, 1e-12, yj - y) + x
    cond = ((y > py) != (yj > py)) & (px < xc)
    return (np.count_nonzero(cond, axis=-1) % 2) == 1


def rounded(poly, iters=2, closed=True):
    """Chaikin corner cutting -> softly radiused production-style outline."""
    p = np.asarray(poly, dtype=float)
    for _ in range(iters):
        q = []
        n = len(p)
        for i in range(n if closed else n - 1):
            a, c = p[i], p[(i + 1) % n]
            q += [0.75 * a + 0.25 * c, 0.25 * a + 0.75 * c]
        p = np.array(q)
    return p


def rect(x0, y0, x1, y1):
    return [(x0, y0), (x1, y0), (x1, y1), (x0, y1)]


def mirror_poly(half):
    """Full closed outline from a right-half outline running bottom-centre (x=0) -> top-centre (x=0)."""
    h = np.asarray(half, dtype=float)
    left = h[1:-1][::-1] * np.array([-1.0, 1.0])
    return np.vstack([h, left])


# --------------------------------------------------------------------------- #
# End fascia heightfield
# --------------------------------------------------------------------------- #
class Region:
    def __init__(self, poly, depth, gm, center_test):
        self.poly = np.asarray(poly, dtype=float)
        self.depth = float(depth)
        self.gm = gm
        self.center_test = center_test


class EndFace:
    """Sculpted end cap over the outline of a 17-point half ring.

    ``facing`` = +1 for the tail (normal +Z), -1 for the nose (normal -Z). Depths are measured along
    the facing direction: positive = proud of the end station (bumper bulge), negative = recessed.
    The outline uses ring points 1 (floor edge) and 3..N-1 (rocker -> side -> deck -> centre).
    """

    def __init__(self, ring, z0, facing, base_fn=None, edge_round=0.10, dx=0.02, dy=0.02,
                 x_breaks=(), y_breaks=(), default=("body", "paint"), skirt_gm=("trim", "trim"),
                 top_fade=None):
        ring = np.asarray(ring, dtype=float)
        self.top_fade = top_fade                     # (y0, y1): bulge melts into the deck/hood
        pts = [ring[1]] + list(ring[3:])
        P = np.array([(p[0], p[1]) for p in pts])
        for k in range(1, len(P)):                       # strictly increasing y for the outline
            P[k, 1] = max(P[k, 1], P[k - 1, 1] + 2e-4)
        self.Px, self.Py = P[:, 0], P[:, 1]
        self.z0, self.facing = float(z0), float(facing)
        self.base_fn = base_fn
        self.edge_round = edge_round
        self.dx, self.dy = dx, dy
        self.x_breaks, self.y_breaks = list(x_breaks), list(y_breaks)
        self.default = default
        self.skirt_gm = skirt_gm
        self.regions: list[Region] = []

    # ---- queries ----
    @property
    def y_min(self):
        return float(self.Py[0])

    @property
    def y_max(self):
        return float(self.Py[-1])

    def edge_x(self, y):
        return np.interp(y, self.Py, self.Px)

    def base_depth(self, x, y):
        if self.base_fn is None:
            return np.zeros_like(np.asarray(x, dtype=float))
        e = self.edge_x(y)
        fall = smoothstep(0.0, self.edge_round, e - np.asarray(x, dtype=float))
        if self.top_fade is not None:
            fall = fall * (1.0 - smoothstep(self.top_fade[0], self.top_fade[1], np.asarray(y, dtype=float)))
        return self.base_fn(np.asarray(x, dtype=float), np.asarray(y, dtype=float)) * fall

    def surface_z(self, x, y, extra=0.0):
        """World z of the (base) fascia surface at (|x|, y), plus ``extra`` along the facing."""
        return self.z0 + self.facing * (float(self.base_depth(abs(x), y)) + extra)

    def add(self, poly, depth=0.0, gm=None, center_test=None):
        """Add a region. depth != 0 -> pocket/lens; gm -> material (walls take it too)."""
        if center_test is None:
            center_test = depth == 0.0
        r = Region(poly, depth, gm, center_test)
        self.regions.append(r)
        return r

    # ---- mesh ----
    def _axes(self):
        ys = list(np.arange(self.y_min, self.y_max, self.dy)) + list(self.Py) + \
            [y for y in self.y_breaks if self.y_min < y < self.y_max]
        ys = np.unique(np.round(ys, 5))
        keep = [ys[0]]
        for y in ys[1:]:
            if y - keep[-1] > 0.004:
                keep.append(y)
        if keep[-1] < self.y_max - 1e-6:
            keep[-1] = self.y_max
        ys = np.array(keep)
        xmax = float(self.Px.max())
        xs = list(np.arange(0.0, xmax + self.dx, self.dx)) + [x for x in self.x_breaks if 0 < x < xmax]
        xs = np.unique(np.round(xs, 5))
        keepx = [xs[0]]
        for x in xs[1:]:
            if x - keepx[-1] > 0.004:
                keepx.append(x)
        return ys, np.array(keepx)

    def emit(self, b: CarMeshBuilder):
        ys, xs = self._axes()
        E = self.edge_x(ys)
        X = np.minimum(xs[None, :], E[:, None])
        Y = np.repeat(ys[:, None], len(xs), axis=1)
        edge = xs[None, :] >= E[:, None] - 1e-7
        D = self.base_depth(X, Y)
        ins = []
        for r in self.regions:
            m = inside_poly(X, Y, r.poly)
            ins.append(m)
            if r.depth:
                D = D + np.where(m, r.depth, 0.0)
        D[edge] = 0.0
        Z = self.z0 + self.facing * D
        V = np.stack([X, Y, Z], axis=-1)

        nr, nc = X.shape
        Xc = 0.25 * (X[:-1, :-1] + X[1:, :-1] + X[:-1, 1:] + X[1:, 1:])
        Yc = 0.25 * (Y[:-1, :-1] + Y[1:, :-1] + Y[:-1, 1:] + Y[1:, 1:])
        mat_grid = [[self.default] * (nc - 1) for _ in range(nr - 1)]
        for r, m in zip(self.regions, ins):
            if r.gm is None:
                continue
            if r.center_test:
                sel = inside_poly(Xc, Yc, r.poly)
            else:
                sel = m[:-1, :-1] | m[1:, :-1] | m[:-1, 1:] | m[1:, 1:]
            for i, k in zip(*np.nonzero(sel)):
                mat_grid[i][k] = r.gm

        f = self.facing
        for i in range(nr - 1):
            for k in range(nc - 1):
                p00, p10, p11, p01 = V[i, k], V[i, k + 1], V[i + 1, k + 1], V[i + 1, k]
                g, m = mat_grid[i][k]
                if f > 0:
                    _tri(b, g, m, p00, p10, p11)
                    _tri(b, g, m, p00, p11, p01)
                else:
                    _tri(b, g, m, p00, p11, p10)
                    _tri(b, g, m, p00, p01, p11)

        # skirt: close the bottom row back to the end-station floor plane (diffusers open downward)
        g, m = self.skirt_gm
        for k in range(nc - 1):
            q0, q1 = V[0, k], V[0, k + 1]
            b0, b1 = np.array([q0[0], q0[1], self.z0]), np.array([q1[0], q1[1], self.z0])
            if abs(q0[2] - self.z0) < 1e-6 and abs(q1[2] - self.z0) < 1e-6:
                continue
            for tri in ((q0, q1, b1), (q0, b1, b0)):
                a_, b_, c_ = tri
                n = np.cross(b_ - a_, c_ - a_)
                if n[1] > 0:
                    tri = (a_, c_, b_)
                _tri(b, g, m, *tri)


# --------------------------------------------------------------------------- #
# Body skin: per-triangle material with diagonal boundaries
# --------------------------------------------------------------------------- #
def emit_skin(b: CarMeshBuilder, zs, R, mat_at):
    """Emit the half-ring loft (mirrored). ``mat_at(z, s)`` -> (group, material) where s is the
    fractional ring index (band j spans s in [j, j+1]). Quads whose corners disagree are split along
    the diagonal that best follows the boundary, so edges can run diagonally across bands."""
    S, N = R.shape[:2]
    for i in range(S - 1):
        z0, z1 = zs[i], zs[i + 1]
        for j in range(N - 1):
            a, bb, c, d = R[i, j], R[i, j + 1], R[i + 1, j + 1], R[i + 1, j]

            def m(fz, fs):
                return mat_at(z0 + (z1 - z0) * fz, j + fs)

            corners = [m(0.18, 0.18), m(0.18, 0.82), m(0.82, 0.82), m(0.82, 0.18)]  # a, bb, c, d
            if all(cc == corners[0] for cc in corners):
                _tri(b, *corners[0], a, bb, c)
                _tri(b, *corners[0], a, c, d)
                continue
            odd = [k for k in range(4) if sum(cc == corners[k] for cc in corners) == 1]
            if len(odd) == 1 and odd[0] in (0, 2):
                _tri(b, *m(1 / 3, 1 / 3), a, bb, d)
                _tri(b, *m(2 / 3, 2 / 3), bb, c, d)
            else:
                _tri(b, *m(1 / 3, 2 / 3), a, bb, c)
                _tri(b, *m(2 / 3, 1 / 3), a, c, d)


class Surface:
    """Bilinear sampler over the half-ring lattice R[station, ring_index]."""

    def __init__(self, zs, R):
        self.z = np.asarray(zs, dtype=float)
        self.R = np.asarray(R, dtype=float)

    def point(self, z, s, lift=0.0):
        Z, R = self.z, self.R
        i = int(np.clip(np.searchsorted(Z, z) - 1, 0, len(Z) - 2))
        tz = (z - Z[i]) / (Z[i + 1] - Z[i])
        j = int(np.clip(math.floor(s), 0, R.shape[1] - 2))
        ts = s - j
        p = ((1 - tz) * ((1 - ts) * R[i, j] + ts * R[i, j + 1])
             + tz * ((1 - ts) * R[i + 1, j] + ts * R[i + 1, j + 1]))
        if lift:
            ds = (1 - tz) * (R[i, j + 1] - R[i, j]) + tz * (R[i + 1, j + 1] - R[i + 1, j])
            dz = (1 - ts) * (R[i + 1, j] - R[i, j]) + ts * (R[i + 1, j + 1] - R[i, j + 1])
            n = np.cross(ds, dz)
            p = p + lift * n / max(np.linalg.norm(n), 1e-9)
        return p

    def normal(self, z, s):
        return self.point(z, s, lift=1.0) - self.point(z, s)

    def deck_y(self, z, x, j0=9):
        """Height of the upper skin (belt -> centreline) at station z and half-width x."""
        i = int(np.clip(np.searchsorted(self.z, z) - 1, 0, len(self.z) - 2))
        tz = (z - self.z[i]) / (self.z[i + 1] - self.z[i])
        r = (1 - tz) * self.R[i] + tz * self.R[i + 1]
        xs, ys = r[j0:, 0][::-1], r[j0:, 1][::-1]
        return float(np.interp(abs(x), xs, ys))


def surface_strip(b, surf: Surface, path_zs, path_ss, width, lift, group, mat, mirror=True,
                  thick=0.004):
    """A thin raised strip conforming to the skin along a (z, s) path (pillars, light blades)."""
    rings = []
    pts = [surf.point(z, s, lift=lift) for z, s in zip(path_zs, path_ss)]
    for k, (z, s) in enumerate(zip(path_zs, path_ss)):
        p = pts[k]
        t = pts[min(k + 1, len(pts) - 1)] - pts[max(k - 1, 0)]
        t /= max(np.linalg.norm(t), 1e-9)
        n = surf.normal(z, s)
        n /= max(np.linalg.norm(n), 1e-9)
        side = np.cross(n, t)
        side /= max(np.linalg.norm(side), 1e-9)
        h = 0.5 * width
        rings.append([p - side * h - n * thick, p + side * h - n * thick,
                      p + side * h * 0.8 + n * thick * 0.6, p - side * h * 0.8 + n * thick * 0.6])
    b.add_loft(group, mat, rings, closed_u=True, cap_start=True, cap_end=True, mirror_x=mirror)


# --------------------------------------------------------------------------- #
# Lofted parts
# --------------------------------------------------------------------------- #
def add_prism(b, group, mat, outline_zy, x0, x1, mirror=False):
    """Extrude a convex z-y outline between x0 and x1 (fins, strakes, endplates)."""
    o = np.asarray(outline_zy, dtype=float)
    r0 = [(x0, y, z) for z, y in o]
    r1 = [(x1, y, z) for z, y in o]
    b.add_loft(group, mat, [r0, r1], closed_u=True, cap_start=True, cap_end=True, mirror_x=mirror)


def add_face_bar(b, face: EndFace, group, mat, p0, p1, width, z_lo, z_hi, mirror=True):
    """A bar lying in the fascia plane from p0=(x, y) to p1, between face-relative heights
    z_lo..z_hi (measured along the facing from the base surface). Used for light guides & slats."""
    p0, p1 = np.asarray(p0, float), np.asarray(p1, float)
    t = p1 - p0
    length = float(np.linalg.norm(t))
    t /= max(length, 1e-9)
    nrm = np.array([-t[1], t[0]]) * 0.5 * width
    rings = []
    n_seg = max(1, int(math.ceil(length / 0.045)))       # short segments: follows the fascia & sorts cleanly
    for p in (p0 + (p1 - p0) * u for u in np.linspace(0.0, 1.0, n_seg + 1)):
        quad = [p - nrm, p + nrm]
        rings.append([(q[0], q[1], face.surface_z(q[0], q[1], z_lo)) for q in quad] +
                     [(q[0], q[1], face.surface_z(q[0], q[1], z_hi)) for q in quad[::-1]])
    b.add_loft(group, mat, rings, closed_u=True, cap_start=True, cap_end=True, mirror_x=mirror)


def frame_loop(b, face: EndFace, poly, group, mat, w_in=0.006, w_out=0.022, proud=0.012,
               embed=0.012, mirror=True):
    """Lofted surround that follows a closed (x, y) outline on the fascia (bezel / chrome frame)."""
    p = np.asarray(poly, dtype=float)
    n = len(p)
    area = 0.5 * np.sum(p[:, 0] * np.roll(p[:, 1], -1) - np.roll(p[:, 0], -1) * p[:, 1])
    rings = []
    for k in range(n):
        t = p[(k + 1) % n] - p[k - 1]
        t /= max(np.linalg.norm(t), 1e-9)
        out = np.array([t[1], -t[0]]) * (1.0 if area > 0 else -1.0)
        qi, qo = p[k] - out * w_in, p[k] + out * w_out
        rings.append([
            (qi[0], qi[1], face.surface_z(qi[0], qi[1], -embed)),
            (qo[0], qo[1], face.surface_z(qo[0], qo[1], -embed)),
            (qo[0], qo[1], face.surface_z(qo[0], qo[1], proud * 0.55)),
            (qi[0], qi[1], face.surface_z(qi[0], qi[1], proud)),
        ])
    rings.append(rings[0])
    b.add_loft(group, mat, rings, closed_u=True, mirror_x=mirror)


def splitter(b, x_half, z_front_c, z_front_e, z_rear, y_lo, y_hi, group="trim", mat="carbon", n=25):
    """Carbon chin splitter: plan-curved leading edge, thin blade, finely ringed across the car."""
    rings = []
    for x in np.linspace(-x_half, x_half, n):
        u = abs(x) / x_half
        zf = z_front_c + (z_front_e - z_front_c) * u ** 2.2
        zm = zf + 0.06
        th = (y_hi - y_lo) * (1.0 - 0.35 * u ** 6)
        rings.append([(x, y_lo, z_rear), (x, y_lo, zm), (x, y_lo + 0.004, zf), (x, y_lo + th * 0.75, zf - 0.004),
                      (x, y_lo + th, zm), (x, y_lo + th, z_rear)])
    b.add_loft(group, mat, rings, closed_u=True, cap_start=True, cap_end=True)


def light_bar(b, group, mat, x_half, y, z, height, depth, rx_deg=0.0, n=13):
    """Finely ringed lamp bar (high-mount stop lamps) spanning -x_half..x_half."""
    c, s = math.cos(math.radians(rx_deg)), math.sin(math.radians(rx_deg))
    sec = [(-0.5 * depth, -0.5 * height), (0.5 * depth, -0.5 * height), (0.5 * depth, 0.5 * height), (-0.5 * depth, 0.5 * height)]
    rings = [[(x, y + dz * s + dy * c, z + dz * c - dy * s) for dz, dy in sec] for x in np.linspace(-x_half, x_half, n)]
    b.add_loft(group, mat, rings, closed_u=True, cap_start=True, cap_end=True)


def _superellipse(rx, ry, p=2.0, n=24):
    out = []
    for t in np.linspace(0, 2 * math.pi, n, endpoint=False):
        c, s = math.cos(t), math.sin(t)
        out.append((rx * math.copysign(abs(c) ** (2.0 / p), c), ry * math.copysign(abs(s) ** (2.0 / p), s)))
    return np.array(out)


def exhaust_tip(b, x, y, z_back, z_out, rx, ry, p=2.0, wall=0.0055, facing=1.0, n=24, mirror=True):
    """Double-wall chrome/titanium tip with rolled lip and a dark recessed core."""
    sh = _superellipse(rx, ry, p, n)
    shl = _superellipse(rx + 0.004, ry + 0.004, p, n)
    shi = _superellipse(rx - wall, ry - wall, p, n)
    lip = 0.010 * facing

    def ring(shape, z):
        return [(x + u, y + v, z) for u, v in shape]

    rings = [ring(sh, z_back), ring(sh, z_out - lip), ring(shl, z_out - 0.4 * lip), ring(sh, z_out),
             ring(shi, z_out), ring(shi, z_back + 0.02 * facing), ring(sh, z_back)]
    b.add_loft("exhaust", "chrome", rings, closed_u=True, mirror_x=mirror)
    # inner second wall (double-wall look) and dark core
    shi2 = _superellipse(rx - 2.6 * wall, ry - 2.6 * wall, p, n)
    shi3 = _superellipse(rx - 3.6 * wall, ry - 3.6 * wall, p, n)
    zi = z_out - 0.018 * facing
    b.add_loft("exhaust", "chrome", [ring(shi2, z_back + 0.03 * facing), ring(shi2, zi), ring(shi3, zi),
                                     ring(shi3, z_back + 0.03 * facing)], closed_u=True,
               cap_start=True, cap_end=True, mirror_x=mirror)
    b.add_loft("exhaust", "trim", [ring(shi3 * 0.98, z_back + 0.02 * facing), ring(shi3 * 0.98, z_out - 0.045 * facing)],
               closed_u=True, cap_start=True, cap_end=True, mirror_x=mirror)


def lip_spoiler(b, surf: Surface, x_half, z_root, z_te, height, group="trim", mat="carbon",
                overhang=0.02, n=17, embed=0.006, kick=1.0):
    """Carbon ducktail lip that follows the deck crown across the car (wedge rising rearward)."""
    rings = []
    for x in np.linspace(-x_half, x_half, n):
        u = abs(x) / x_half
        taper = (1.0 - u ** 6) ** 0.5
        h = max(height * taper, 0.004)
        yb0 = surf.deck_y(z_root, x)
        yb1 = surf.deck_y(z_te, x)
        zt = z_te + overhang * taper
        zm = z_root + 0.55 * (z_te - z_root)
        ym = surf.deck_y(zm, x)
        rings.append([
            (x, yb0 - embed, z_root),
            (x, yb1 - embed - 0.010, z_te - 0.01),
            (x, yb1 - 0.004 + 0.30 * h, zt),
            (x, yb1 + h * kick, zt + 0.004),
            (x, ym + 0.40 * h, zm),
            (x, yb0 + 0.002, z_root - 0.01),
        ])
    b.add_loft(group, mat, rings, closed_u=True, cap_start=True, cap_end=True)


def aero_mirror(b, root0, root1, center, half_w, half_h, length, housing=("trim", "carbon"),
                cap_gm=None, glass_gm=("trim", "chrome"), mirror=True):
    """Teardrop mirror pod: rounded nose, flat rear glass, swept stalk (all lofted)."""
    cx, cy, cz = center
    stalk_rings = []
    r0, r1 = np.asarray(root0, float), np.asarray(root1, float)
    for t in np.linspace(0, 1, 5):
        p = r0 + (r1 - r0) * t
        w, h = 0.030 - 0.010 * t, 0.012
        stalk_rings.append([(p[0], p[1] - h, p[2] - w), (p[0], p[1] - h * 0.4, p[2] + w * 0.9),
                            (p[0], p[1] + h * 0.6, p[2] + w * 0.6), (p[0], p[1] + h, p[2] - w * 0.6)])
    b.add_loft(housing[0], housing[1], stalk_rings, closed_u=True, cap_start=True, cap_end=True, mirror_x=mirror)

    # pod: rounded teardrop nose growing into a full D-section, slightly rolled rear rim
    zs = np.linspace(cz - 0.5 * length, cz + 0.5 * length, 8)
    profile = []
    for k in range(len(zs)):
        t = k / (len(zs) - 1)
        sc = max((math.sin(math.pi * 0.5 * min(t / 0.70, 1.0))) ** 0.55, 0.20)
        if k == len(zs) - 1:
            sc = 0.96
        profile.append(sc)
    angles = np.linspace(0, 2 * math.pi, 16, endpoint=False)

    def pod_ring(z, sc):
        hw, hh = half_w * sc, half_h * (0.50 + 0.50 * sc)
        return [(cx + hw * math.cos(a), cy + hh * math.sin(a) * (0.80 if math.sin(a) < 0 else 1.0), z)
                for a in angles]

    rings = [pod_ring(z, sc) for z, sc in zip(zs, profile)]
    b.add_loft(housing[0], housing[1], rings, closed_u=True, cap_start=True, cap_end=True, mirror_x=mirror)
    if cap_gm is not None:   # contrasting upper shell over the forward 2/3 (carbon CS cap)
        cap = []
        for z, sc in list(zip(zs, profile))[1:6]:
            hw, hh = half_w * sc + 0.0035, half_h * (0.50 + 0.50 * sc) + 0.0035
            ring = [(cx + hw * math.cos(a), cy + hh * math.sin(a), z) for a in np.linspace(-0.25, math.pi + 0.25, 9)]
            inner = [(px - (px - cx) * 0.02, cy + (py - cy) * 0.90, pz) for px, py, pz in ring[::-1]]
            cap.append(ring + inner)
        b.add_loft(cap_gm[0], cap_gm[1], cap, closed_u=True, cap_start=True, cap_end=True, mirror_x=mirror)
    # mirror glass inset in the rear face
    hw_e, hh_e = half_w * 0.80, half_h * 0.80
    disc0 = [(cx + hw_e * math.cos(a), cy + hh_e * math.sin(a) * (0.80 if math.sin(a) < 0 else 1.0), zs[-1] - 0.004)
             for a in angles]
    disc1 = [(px, py, zs[-1] + 0.0025) for px, py, _ in disc0]
    b.add_loft(glass_gm[0], glass_gm[1], [disc0, disc1], closed_u=True, cap_start=True, cap_end=True,
               mirror_x=mirror)

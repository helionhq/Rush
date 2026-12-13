"""Flagship player car: ``car_hypercar`` -- *Apex V10-X* mid-engine hypercar.

SceneKit Y-up, forward = -Z, rear = +Z, tire contact patches at Y = 0.

The main body is one sculpted cross-section loft (half rings mirrored across
X = 0). Every ring is a fixed 17-point path: underbody -> wheelhouse wall ->
rocker -> coke-bottle side -> fender crown -> deck valley -> canopy/hood/engine
cover -> centreline. Materials are assigned per (band, z-segment), so glass,
carbon roof spine, side intakes, hood vent, engine-cover louvres, carbon arch
lips and headlight slits are all seamless parts of the same skin.
Wheel openings are carved by lifting the lower side edge over each arch arc, so
no body panel ever passes through a tire.

Run:  python -m tools.models_gen.car_hypercar
"""

from __future__ import annotations

import math
from pathlib import Path

import numpy as np

from .mesh_utils import CarMeshBuilder

# --------------------------------------------------------------------------- #
# Hard specs
# --------------------------------------------------------------------------- #
Z_FRONT, Z_REAR = -1.36, 1.40          # axle positions (wheelbase 2.76 m)
R_F, R_R = 0.345, 0.365                # staggered wheel radii
CX_F, CX_R = 0.90, 0.92                # track half-widths
TW_F, TW_R = 0.30, 0.35                # tire widths
ARCH_GAP = 0.040                       # arch radius clearance above the tire
RA_F, RA_R = R_F + ARCH_GAP, R_R + ARCH_GAP

Z_NOSE, Z_TAIL = -2.30, 2.33           # painted body extent (splitter/diffuser go further)
X_TUB = 0.62                           # inner wheelhouse wall / tub half width

EXHAUST_Y = 0.585
EXHAUST_XS = (-0.215, -0.075, 0.075, 0.215)
EXHAUST_Z0, EXHAUST_Z1 = 2.285, 2.375  # titanium hex tips; Z1 = outlet plane

# ring point indices
J_FLOOR_C, J_FLOOR_E, J_WALL, J_ROCK_IN = 0, 1, 2, 3
J_ROCK, J_LDOOR, J_WAIST, J_UPPER, J_SHOULDER, J_CROWN = 4, 5, 6, 7, 8, 9
J_DECK, J_VALLEY = 10, 11
J_C1, J_C2, J_C3, J_C4, J_TOP = 12, 13, 14, 15, 16
N_RING = 17


# --------------------------------------------------------------------------- #
# Smooth monotone interpolation (PCHIP, Fritsch-Carlson)
# --------------------------------------------------------------------------- #
class Pchip:
    def __init__(self, pts):
        pts = sorted(pts)
        self.x = np.array([p[0] for p in pts], dtype=float)
        self.y = np.array([p[1] for p in pts], dtype=float)
        h = np.diff(self.x)
        d = np.diff(self.y) / h
        m = np.zeros_like(self.y)
        for i in range(1, len(self.x) - 1):
            if d[i - 1] * d[i] > 0:
                w1, w2 = 2 * h[i] + h[i - 1], h[i] + 2 * h[i - 1]
                m[i] = (w1 + w2) / (w1 / d[i - 1] + w2 / d[i])
        m[0], m[-1] = d[0], d[-1]
        self.h, self.m = h, m

    def __call__(self, x: float) -> float:
        xs, ys, m, h = self.x, self.y, self.m, self.h
        if x <= xs[0]:
            return float(ys[0] + m[0] * (x - xs[0]))
        if x >= xs[-1]:
            return float(ys[-1] + m[-1] * (x - xs[-1]))
        i = int(np.searchsorted(xs, x) - 1)
        t = (x - xs[i]) / h[i]
        t2, t3 = t * t, t * t * t
        return float((2 * t3 - 3 * t2 + 1) * ys[i] + (t3 - 2 * t2 + t) * h[i] * m[i]
                     + (-2 * t3 + 3 * t2) * ys[i + 1] + (t3 - t2) * h[i] * m[i + 1])


def smoothstep(e0, e1, x):
    t = min(max((x - e0) / (e1 - e0), 0.0), 1.0)
    return t * t * (3.0 - 2.0 * t)


# --------------------------------------------------------------------------- #
# Body profile laws (all functions of z)
# --------------------------------------------------------------------------- #
F_FLOOR = Pchip([(-2.30, 0.105), (-2.10, 0.100), (-1.0, 0.095), (1.55, 0.095),
                 (1.80, 0.110), (2.10, 0.190), (2.33, 0.300)])
F_SILL = Pchip([(-2.30, 0.125), (-2.0, 0.135), (-1.0, 0.140), (1.0, 0.140),
                (1.9, 0.190), (2.33, 0.340)])
# body half width: wide front fenders, coke-bottle waist, huge rear haunches
F_WIDTH = Pchip([(-2.30, 0.80), (-2.20, 0.90), (-2.00, 0.975), (-1.75, 1.035), (-1.36, 1.065),
                 (-0.98, 1.040), (-0.60, 0.985), (-0.20, 0.960), (0.30, 0.975), (0.75, 1.030),
                 (1.05, 1.090), (1.40, 1.110), (1.80, 1.095), (2.10, 1.060), (2.33, 1.000)])
F_CROWN_Y = Pchip([(-2.30, 0.48), (-2.15, 0.60), (-1.80, 0.745), (-1.36, 0.805), (-0.95, 0.770),
                   (-0.50, 0.745), (0.00, 0.760), (0.60, 0.830), (1.00, 0.895), (1.40, 0.935),
                   (1.90, 0.905), (2.20, 0.870), (2.33, 0.845)])
F_CROWN_INSET = Pchip([(-2.30, 0.10), (-1.36, 0.12), (0.0, 0.14), (1.40, 0.165), (2.33, 0.15)])
F_VALLEY_X = Pchip([(-2.30, 0.42), (-1.80, 0.60), (-1.00, 0.63), (0.00, 0.64),
                    (1.00, 0.68), (2.00, 0.68), (2.33, 0.66)])
F_VALLEY_Y = Pchip([(-2.30, 0.43), (-1.80, 0.64), (-1.36, 0.685), (-0.80, 0.715), (0.00, 0.745),
                    (0.60, 0.775), (1.00, 0.805), (1.40, 0.830), (2.33, 0.815)])
# centreline: nose -> hood -> raked screen -> teardrop canopy -> engine cover -> tail
F_TOP = Pchip([(-2.30, 0.42), (-2.00, 0.56), (-1.40, 0.665), (-0.78, 0.725), (-0.55, 0.840),
               (-0.30, 0.985), (0.00, 1.110), (0.15, 1.140), (0.35, 1.120), (0.55, 1.050),
               (0.80, 0.925), (1.00, 0.895), (1.60, 0.880), (2.10, 0.860), (2.33, 0.850)])
# canopy plan-width factor (teardrop: wide wraparound screen, tapering tail)
F_CW = Pchip([(-1.30, 1.00), (-0.78, 0.84), (-0.40, 0.95), (0.10, 0.90), (0.45, 0.80),
              (0.80, 0.70), (1.20, 0.82), (2.33, 0.86)])

Z_SCREEN0, Z_SIDEGLASS0, Z_REARGLASS0, Z_ENGINE0, Z_ENGINE1 = -0.76, -0.05, 0.50, 0.80, 2.18


def dome(z: float) -> float:
    """0 = flat crowned hood / deck, 1 = full fighter canopy bubble."""
    if z < Z_ENGINE0 - 0.30:
        return smoothstep(-0.80, -0.52, z)
    return 1.0 - 0.75 * smoothstep(0.50, 0.85, z)


def side_x(z: float, y: float) -> float:
    """Outer skin half-width at station z, height y (along the side polyline)."""
    r = ring(z)
    for j in range(J_ROCK_IN, J_CROWN):
        (x0, y0, _), (x1, y1, _) = r[j], r[j + 1]
        if min(y0, y1) <= y <= max(y0, y1) and abs(y1 - y0) > 1e-9:
            return float(x0 + (x1 - x0) * (y - y0) / (y1 - y0))
    return float(r[J_UPPER, 0])


def arch_of(z: float):
    for cz, cy, ra in ((Z_FRONT, R_F, RA_F), (Z_REAR, R_R, RA_R)):
        if abs(z - cz) < ra + 0.30:
            return cz, cy, ra
    return None


def arch_blend(z: float) -> float:
    a = arch_of(z)
    if a is None:
        return 0.0
    d = abs(z - a[0])
    return 1.0 - smoothstep(a[2] + 0.01, a[2] + 0.26, d)


def y_low(z: float) -> float:
    """Bottom edge of the outer side skin: sill, or the wheel-arch arc."""
    sill = F_SILL(z)
    a = arch_of(z)
    if a is not None:
        cz, cy, ra = a
        dz = abs(z - cz)
        if dz <= ra + 1e-9:
            return max(sill, cy + math.sqrt(max(ra * ra - dz * dz, 0.0)))
    return sill


def intake_depth(z: float) -> float:
    """Giant side air intake carved behind the doors (sharp mouth, long taper)."""
    return 0.165 * smoothstep(0.02, 0.15, z) * (1.0 - smoothstep(0.55, 0.95, z))


# side-skin template: (fraction of [y_low, crown_y], inset from body half width)
SIDE = [(0.00, 0.060), (0.10, 0.020), (0.30, 0.028), (0.55, 0.050), (0.80, 0.010), (0.93, 0.040)]
CAN_DOME = [(0.98, 0.10), (0.90, 0.55), (0.74, 0.86), (0.42, 0.98), (0.0, 1.0)]
CAN_FLAT = [(0.80, 0.36), (0.60, 0.64), (0.40, 0.84), (0.20, 0.96), (0.0, 1.0)]


def ring(z: float) -> np.ndarray:
    """Half cross-section (x >= 0), bottom centre -> top centre, at station z."""
    yf, yl = F_FLOOR(z), y_low(z)
    W, ysh = F_WIDTH(z), F_CROWN_Y(z)
    a = arch_blend(z)
    flare = 1.0 - 0.85 * a           # fender lip goes flush/outboard over the tires
    xt = min(X_TUB, W - 0.25)
    pts = [(0.0, yf), (xt, yf), (xt, yl)]
    dep = intake_depth(z)
    # intake opening tapers rearward into a wedge (lower edge rises, upper edge drops)
    win = smoothstep(-0.15, 0.02, z) * (1.0 - smoothstep(0.95, 0.99, z))
    u = smoothstep(0.10, 0.95, z)
    fy_adj = {2: (-0.02 + 0.17 * u) * win, 4: (0.04 - 0.17 * u) * win}
    for k, (fy, ins) in enumerate(SIDE):
        fy += fy_adj.get(k, 0.0)
        x = W - ins * flare
        if k == 2:
            x -= 0.45 * dep
        elif k == 3:
            x -= dep
        elif k == 4:
            x -= 0.25 * dep
        pts.append((x, yl + fy * (ysh - yl)))
    xsh = W - F_CROWN_INSET(z)
    pts.append((xsh, ysh))
    ytop = F_TOP(z)
    xcb = F_VALLEY_X(z)
    ycb = min(F_VALLEY_Y(z), ytop - 0.012)
    pts.append((0.5 * (xsh + xcb), 0.5 * (ysh + ycb) + 0.006))
    pts.append((xcb, ycb))
    D = dome(z)
    cw = F_CW(z) if z > -1.30 else 1.0
    for (dx, dy), (fx, fyy) in zip(CAN_DOME, CAN_FLAT):
        ux = cw * (D * dx + (1.0 - D) * fx)
        uy = D * dy + (1.0 - D) * fyy
        pts.append((xcb * ux, ycb + (ytop - ycb) * uy))
    r = np.array([(x, y, z) for x, y in pts], dtype=float)
    assert len(r) == N_RING
    return r


# --------------------------------------------------------------------------- #
# Station sampling
# --------------------------------------------------------------------------- #
FEATURE_Z = [Z_SCREEN0, Z_SIDEGLASS0, Z_REARGLASS0, Z_ENGINE0, Z_ENGINE1,
             0.02, 0.06, 0.10, 0.15, 0.95,            # side intake mouth
             -0.93, -0.80,                            # front fender air outlet
             -1.95, -1.45,                            # hood vent
             1.00, 2.06,                              # engine louvre field
             -2.27, -2.24, -2.08,                     # headlight slits
             -0.10, 0.55]                             # roof spine


def stations() -> list[float]:
    arch = []
    for cz, ra in ((Z_FRONT, RA_F), (Z_REAR, RA_R)):
        for th in np.linspace(-math.pi / 2, math.pi / 2, 13):
            arch.append(cz + ra * math.sin(th))
        arch += [cz - ra - 0.008, cz + ra + 0.008]
    zs = list(np.linspace(Z_NOSE, Z_TAIL, 50))
    zs += [Z_NOSE + 0.015, Z_NOSE + 0.04, Z_NOSE + 0.08, Z_TAIL - 0.015, Z_TAIL - 0.04]
    fixed = arch + FEATURE_Z + [Z_NOSE, Z_TAIL]

    def in_arch(z):
        return any(abs(z - cz) < ra + 0.05 for cz, ra in ((Z_FRONT, RA_F), (Z_REAR, RA_R)))

    out = sorted(set(round(z, 5) for z in fixed))
    for z in zs:
        if in_arch(z) or any(abs(z - f) < 0.03 for f in out):
            continue
        out.append(round(z, 5))
    return sorted(z for z in set(out) if Z_NOSE - 1e-9 <= z <= Z_TAIL + 1e-9)


# --------------------------------------------------------------------------- #
# Body skin materials per (band j -> j+1, segment midpoint z)
# --------------------------------------------------------------------------- #
def band_material(j: int, z: float):
    if j < J_ROCK_IN:                                     # underbody / wheelhouse ceiling
        return ("trim", "carbon") if z > 1.75 else ("trim", "trim")
    if j == J_ROCK_IN:                                    # carbon rocker blade + arch lips
        return ("body", "carbon")
    if 0.02 < z < 0.95 and j in (J_LDOOR, J_WAIST):       # side air intake throat
        return ("grille", "grille")
    if -0.93 < z < -0.80 and j in (J_LDOOR, J_WAIST, J_UPPER):  # fender air outlet
        return ("grille", "grille")
    if -2.27 < z < -2.08 and j == J_SHOULDER:             # razor headlight slits
        return ("headlights", "headlight")
    if -2.27 < z < -2.08 and j == J_CROWN:                # headlight housing
        return ("trim", "trim")
    if j >= J_VALLEY:
        if -1.95 < z < -1.45 and j >= J_C3:               # sculpted hood vent
            return ("grille", "grille")
        if Z_SCREEN0 < z < Z_REARGLASS0:
            if j == J_VALLEY:
                return ("body", "carbon") if z > Z_SIDEGLASS0 else ("body", "paint")
            if j == J_C4 and -0.10 < z < 0.55:            # carbon roof spine
                return ("body", "carbon")
            return ("glass", "glass")
        if Z_REARGLASS0 < z < Z_ENGINE0 and j >= J_C1:    # engine viewing glass
            return ("glass", "glass")
        if Z_ENGINE0 < z < Z_ENGINE1 and j >= J_C1:
            if 1.00 < z < 2.06 and j >= J_C2:             # louvre field under the slats
                return ("grille", "grille")
            return ("body", "carbon")
    return ("body", "paint")


# --------------------------------------------------------------------------- #
# Helpers that emit with explicit winding (body rings: outward = dP/dj x dP/dz)
# --------------------------------------------------------------------------- #
def _tri(b: CarMeshBuilder, g, m, p0, p1, p2, mirror=True):
    b.add_triangle(g, m, p0, p1, p2)
    if mirror:
        M = np.array([-1.0, 1.0, 1.0])
        b.add_triangle(g, m, p0 * M, p2 * M, p1 * M)


def _quad(b, g, m, a, bb, c, d, mirror=True):
    _tri(b, g, m, a, bb, c, mirror)
    _tri(b, g, m, a, c, d, mirror)


def _cap(b, g, m, rg, facing_rear: bool):
    c = rg.mean(axis=0)
    n = len(rg)
    for j in range(n):
        p, q = rg[j], rg[(j + 1) % n]
        if facing_rear:
            _tri(b, g, m, c, p, q)
        else:
            _tri(b, g, m, c, q, p)


def _bezier(p0, p1, p2, p3, t):
    s = 1.0 - t
    return s ** 3 * p0 + 3 * s * s * t * p1 + 3 * s * t * t * p2 + t ** 3 * p3


class Body:
    def __init__(self):
        self.z = np.array(stations())
        self.R = np.stack([ring(z) for z in self.z])          # (S, N, 3)

    def point(self, z, s, lift=0.0):
        """Surface point on the faceted body at station z and fractional ring index s."""
        i = int(np.clip(np.searchsorted(self.z, z) - 1, 0, len(self.z) - 2))
        tz = (z - self.z[i]) / (self.z[i + 1] - self.z[i])
        j = int(np.clip(math.floor(s), 0, N_RING - 2))
        ts = s - j
        R = self.R
        p = ((1 - tz) * ((1 - ts) * R[i, j] + ts * R[i, j + 1])
             + tz * ((1 - ts) * R[i + 1, j] + ts * R[i + 1, j + 1]))
        if lift:
            ds = ((1 - tz) * (R[i, j + 1] - R[i, j]) + tz * (R[i + 1, j + 1] - R[i + 1, j]))
            dz = ((1 - ts) * (R[i + 1, j] - R[i, j]) + ts * (R[i + 1, j + 1] - R[i, j + 1]))
            n = np.cross(ds, dz)
            p = p + lift * n / max(np.linalg.norm(n), 1e-9)
        return p

    def emit(self, b: CarMeshBuilder):
        R, Z = self.R, self.z
        for i in range(len(Z) - 1):
            zm = 0.5 * (Z[i] + Z[i + 1])
            for j in range(N_RING - 1):
                g, m = band_material(j, zm)
                _quad(b, g, m, R[i, j], R[i, j + 1], R[i + 1, j + 1], R[i + 1, j])
        # front fascia (big dark intake face) and rear fascia (open mesh tail)
        nose = R[0].copy()
        tail_in = R[-1].copy()          # recessed rear mesh inside a body-colour frame
        cy_t = 0.5 * (tail_in[:, 1].min() + tail_in[:, 1].max())
        tail_in[:, 0] *= 0.935
        tail_in[:, 1] = cy_t + (tail_in[:, 1] - cy_t) * 0.93
        tail_in[:, 2] = Z_TAIL - 0.025
        for j in range(N_RING - 1):
            _quad(b, "body", "paint", R[-1, j], R[-1, j + 1], tail_in[j + 1], tail_in[j])
        _cap(b, "grille", "grille", nose, facing_rear=False)
        _cap(b, "grille", "grille", tail_in, facing_rear=True)


# --------------------------------------------------------------------------- #
# Components
# --------------------------------------------------------------------------- #
def add_surface_slats(b, body: Body, zs, s0, s1, mat="carbon", group="body",
                      height=0.022, chord=0.030, rake=0.6):
    """Transverse aero slats that hug the surface between ring indices s0..s1 (mirrored)."""
    ss = np.linspace(s0, s1, max(3, int((s1 - s0) * 2) + 1))
    for z in zs:
        rings = []
        for s in ss:
            p = body.point(z, s)
            up = body.point(z, s, lift=1.0) - p
            fwd = np.array([0.0, 0.0, -1.0])
            p = p - up * 0.004
            rings.append([p + fwd * chord * 0.5, p - fwd * chord * 0.5,
                          p - fwd * chord * (0.5 + rake * 0.3) + up * height,
                          p + fwd * chord * (0.5 - rake * 0.6) + up * height * 1.05])
        b.add_loft(group, mat, rings, closed_u=True, cap_start=True, cap_end=True, mirror_x=True)


def add_prism(b, group, mat, outline_zy, x0, x1, mirror=False):
    """Extrude a convex z-y outline between x0 and x1 (fins, endplates)."""
    o = np.asarray(outline_zy, dtype=float)
    r0 = [(x0, y, z) for z, y in o]
    r1 = [(x1, y, z) for z, y in o]
    b.add_loft(group, mat, [r0, r1], closed_u=True, cap_start=True, cap_end=True, mirror_x=mirror)


def airfoil(chord, thick, n=7):
    """Inverted (downforce) airfoil in local (c along +z, t up): flat top, cambered belly."""
    top, bot = [], []
    for k in range(n):
        u = 0.5 * (1 - math.cos(math.pi * k / (n - 1)))
        th = thick * (2.969 * math.sqrt(u) - 1.26 * u - 3.516 * u ** 2 + 2.843 * u ** 3 - 1.015 * u ** 4)
        camber = -0.55 * thick * 4 * u * (1 - u)
        top.append((u * chord, camber + 0.5 * th))
        bot.append((u * chord, camber - 0.5 * th))
    pts = top + bot[::-1][1:-1]
    return pts


def build_rear_wing(b):
    """Swan-neck carbon wing: wing hangs from two pylons that arc over its leading edge."""
    z_le, chord, aoa = 1.975, 0.36, math.radians(9.0)
    y_le = 1.150
    prof = airfoil(chord, 0.034)

    def wpt(x, c, t):
        z = z_le + c * math.cos(aoa) + t * math.sin(aoa)
        y = y_le + c * math.sin(aoa) * 1.0 - 0.0 + t * math.cos(aoa)
        return (x, y, z)

    spans = np.linspace(-0.90, 0.90, 11)
    rings = []
    for x in spans:
        droop = 0.012 * (abs(x) / 0.9) ** 2           # tips sweep down into the endplates
        rings.append([(px, py - droop, pz) for px, py, pz in (wpt(x, c, t) for c, t in prof)])
    b.add_loft("body", "carbon", rings, closed_u=True, cap_start=True, cap_end=True)
    # gurney flap
    te = np.array(wpt(0.0, chord, 0.0))
    b.add_box("body", "carbon", (0.0, te[1] + 0.012, te[2] - 0.004), (1.76, 0.022, 0.006), rot_xyz=(-8, 0, 0))
    # center high-mount brake light under the trailing edge
    b.add_box("brake_lights", "brake_light", (0.0, te[1] - 0.016, te[2] - 0.012), (0.56, 0.010, 0.012))
    # endplates
    ep = [(1.930, 1.075), (2.020, 1.050), (2.360, 1.105), (2.360, 1.208), (2.250, 1.212), (1.955, 1.172)]
    add_prism(b, "body", "carbon", ep, 0.900, 0.914, mirror=True)
    # swan-neck pylons (rooted on engine cover, hooking onto wing top surface)
    top_mid = np.array(wpt(0.32, 0.50 * chord, 0.0)) + np.array([0, 0.014, 0])
    P0 = np.array([0.0, 0.840, 1.700])
    P1 = np.array([0.0, 1.080, 1.780])
    P2 = np.array([0.0, 1.195, 1.930])
    P3 = np.array([0.0, top_mid[1] - 0.006, top_mid[2]])
    for x in (0.32,):
        rings = []
        ts = np.linspace(0.0, 1.0, 13)
        for i, t in enumerate(ts):
            p = _bezier(P0, P1, P2, P3, t)
            pa = _bezier(P0, P1, P2, P3, min(t + 0.02, 1.0))
            pb = _bezier(P0, P1, P2, P3, max(t - 0.02, 0.0))
            T = (pa - pb) / np.linalg.norm(pa - pb)
            N = np.cross(T, np.array([1.0, 0.0, 0.0]))
            ch = 0.055 - 0.015 * t
            th = 0.013
            c = np.array([x, p[1], p[2]])
            rings.append([c + T * ch, c + T * ch * 0.3 + np.array([th, 0, 0]) + N * 0.0,
                          c - T * ch * 0.6 + np.array([th * 0.7, 0, 0]), c - T * ch,
                          c - T * ch * 0.6 - np.array([th * 0.7, 0, 0]),
                          c + T * ch * 0.3 - np.array([th, 0, 0])])
        b.add_loft("body", "carbon", rings, closed_u=True, cap_start=True, cap_end=True, mirror_x=True)
    return float(max(p[1] for r in rings for p in r))


def build_buttresses(b):
    """Flying buttresses: sweep from the canopy roof edge down to the tail deck."""
    path = [(0.40, 1.085, 0.30), (0.50, 1.030, 0.62), (0.575, 0.985, 0.95), (0.620, 0.950, 1.30),
            (0.650, 0.925, 1.65), (0.665, 0.895, 1.98), (0.670, 0.865, 2.22)]
    rings = []
    for k, (x, y, z) in enumerate(path):
        w = 0.070 if 0 < k < len(path) - 1 else 0.05
        h = 0.20
        rings.append([(x - w * 0.55, y - h, z), (x - w * 0.50, y - 0.010, z), (x - w * 0.15, y + 0.004, z),
                      (x + w * 0.35, y - 0.004, z), (x + w * 0.50, y - h, z)])
    b.add_loft("body", "paint", rings, closed_u=True, cap_start=True, cap_end=True, mirror_x=True)


def build_front(b, body: Body):
    # carbon shark-nose splitter
    plan = [(-0.70, -2.360), (0.70, -2.360), (0.90, -2.300), (0.955, -2.200), (0.945, -1.900),
            (0.70, -1.80), (-0.70, -1.80), (-0.945, -1.900), (-0.955, -2.200), (-0.90, -2.300)]
    lo = [(x, 0.072, z) for x, z in plan]
    hi = [(x, 0.100, z) for x, z in plan]
    b.add_loft("body", "carbon", [lo, hi], closed_u=True, cap_start=True, cap_end=True)
    # splitter end fences
    add_prism(b, "body", "carbon", [(-2.33, 0.095), (-1.92, 0.095), (-1.95, 0.20), (-2.24, 0.19)],
              0.900, 0.912, mirror=True)
    # body-colour shark nose wedge splitting the two front intakes (wide top, raked, pointed chin)
    rings = []
    for y, hw, zf in ((0.105, 0.085, -2.345), (0.180, 0.120, -2.340), (0.270, 0.165, -2.330),
                      (0.350, 0.215, -2.318), (0.415, 0.270, -2.296)):
        zb = -2.270
        rings.append([(-hw * 0.80, y, zf), (-hw, y, zf + 0.012), (-hw, y, zb),
                      (hw, y, zb), (hw, y, zf + 0.012), (hw * 0.80, y, zf)])
    b.add_loft("body", "paint", rings, closed_u=True, cap_start=True, cap_end=True)
    # carbon intake dividers + horizontal vanes
    b.add_box("body", "carbon", (0.56, 0.26, -2.300), (0.035, 0.27, 0.06), chamfer=0.008, mirror_x=True)
    for y in (0.20, 0.30):
        b.add_box("trim", "trim", (0.40, y, -2.296), (0.30, 0.012, 0.03), rot_xyz=(15, 0, 0), mirror_x=True)
    # dive canards (two per side), rooted 1.5 cm inside the bumper skin
    for z, y, span, chord, dihedral in ((-2.03, 0.265, 0.13, 0.17, 12), (-1.96, 0.360, 0.10, 0.13, 16)):
        x_root = side_x(z, y) - 0.015
        b.add_box("body", "carbon", (x_root + 0.5 * span, y + 0.5 * span * math.sin(math.radians(dihedral)), z),
                  (span, 0.009, chord), rot_xyz=(-9, 0, dihedral), mirror_x=True)
    # hood vent blades
    add_surface_slats(b, body, np.linspace(-1.90, -1.50, 5), J_C3 + 0.05, J_TOP, height=0.018, chord=0.035)
    # side mirrors
    stalk0, stalk1 = np.array([0.83, 0.755, -0.48]), np.array([0.98, 0.875, -0.43])
    b.add_cylinder("body", "carbon", stalk0, stalk1, 0.014, 0.012, segs=8, mirror_x=True)
    rings = []
    for k, t in enumerate(np.linspace(0, 1, 6)):
        z = -0.53 + 0.20 * t
        sc = math.sin(math.pi * min(max(t, 0.04), 0.96)) ** 0.6 if 0 < t < 1 else 0.25
        hw, hh = 0.09 * sc, 0.045 * sc
        cx, cyy = 1.025, 0.885
        rings.append([(cx + hw * math.cos(a), cyy + hh * math.sin(a), z)
                      for a in np.linspace(0, 2 * math.pi, 10, endpoint=False)])
    b.add_loft("body", "paint", rings, closed_u=True, cap_start=True, cap_end=True, mirror_x=True)


def build_rear(b):
    # razor-thin full-width LED taillight blade + brake light fangs
    zt = Z_TAIL + 0.010
    b.add_box("taillights", "taillight", (0.0, 0.802, zt), (1.86, 0.016, 0.022), chamfer=0.004)
    for x0, x1 in ((0.84, 0.93),):
        b.add_box("brake_lights", "brake_light", (0.5 * (x0 + x1), 0.700, zt), (x1 - x0, 0.17, 0.020),
                  chamfer=0.004, mirror_x=True)
        b.add_box("brake_lights", "brake_light", (0.80, 0.780, zt), (0.10, 0.014, 0.020), mirror_x=True)
    # carbon frame strip above the blade
    b.add_box("trim", "trim", (0.0, 0.822, Z_TAIL + 0.004), (1.80, 0.012, 0.012))
    # horizontal carbon louvres over the rear mesh
    for y in (0.665, 0.715):
        b.add_box("body", "carbon", (0.0, y, Z_TAIL + 0.008), (1.40, 0.012, 0.03), rot_xyz=(20, 0, 0))
    # exhaust heat shield + quad hex titanium tips (high, centre)
    b.add_box("body", "carbon", (0.0, EXHAUST_Y, Z_TAIL + 0.004), (0.62, 0.155, 0.05), chamfer=0.016)
    for x in EXHAUST_XS:
        c = np.array([x, EXHAUST_Y, 0.5 * (EXHAUST_Z0 + EXHAUST_Z1)])
        b.add_tube_ring("exhaust", "chrome", c, (0, 0, 1), 0.056, 0.047, EXHAUST_Z1 - EXHAUST_Z0, segs=6)
        b.add_cylinder("exhaust", "trim", (x, EXHAUST_Y, EXHAUST_Z0 - 0.02),
                       (x, EXHAUST_Y, EXHAUST_Z1 - 0.035), 0.048, 0.048, segs=6)
    # multi-fin carbon race diffuser framed by tunnel walls
    for x in (0.0, 0.17, 0.34, 0.51):
        fin = [(1.80, F_FLOOR(1.80) + 0.012), (2.05, F_FLOOR(2.05) + 0.012), (2.33, F_FLOOR(2.33) + 0.005),
               (2.36, 0.285), (2.36, 0.135), (1.95, 0.104)]
        h = 0.006
        add_prism(b, "body", "carbon", fin, x - h, x + h, mirror=x > 0)
    wall = [(1.78, F_FLOOR(1.78) + 0.03), (2.05, F_FLOOR(2.05) + 0.04), (2.32, 0.34),
            (2.36, 0.33), (2.36, 0.115), (1.90, 0.098)]
    add_prism(b, "body", "carbon", wall, 0.600, 0.618, mirror=True)
    b.add_box("body", "carbon", (0.0, 0.128, 2.345), (1.236, 0.012, 0.03))   # trailing lip
    # rear tow hook / rain light
    b.add_box("brake_lights", "brake_light", (0.0, 0.40, Z_TAIL + 0.008), (0.05, 0.05, 0.012), chamfer=0.006)


def build_engine_cover(b, body: Body):
    add_surface_slats(b, body, np.linspace(1.06, 2.00, 10), J_C2 + 0.10, J_TOP,
                      height=0.026, chord=0.034, rake=0.8)
    # carbon spine strake down the engine cover centre
    b.add_box("body", "carbon", (0.0, body.point(1.55, J_TOP)[1] + 0.018, 1.55), (0.03, 0.04, 0.95),
              rot_xyz=(2.0, 0, 0), chamfer=0.008)


def build_interior(b):
    b.add_box("interior", "interior", (0.0, 0.36, -0.12), (1.20, 0.20, 1.36))          # tub floor
    b.add_box("interior", "interior", (0.605, 0.60, -0.15), (0.03, 0.30, 1.20), mirror_x=True)  # door cards
    b.add_box("interior", "interior", (0.0, 0.62, -0.62), (1.14, 0.16, 0.24), rot_xyz=(-10, 0, 0))  # dash
    b.add_box("interior", "carbon", (0.0, 0.66, 0.48), (1.10, 0.44, 0.05))              # bulkhead
    for x in (-0.26, 0.26):
        b.add_box("interior", "interior", (x, 0.505, 0.10), (0.38, 0.09, 0.50), chamfer=0.02)
        b.add_box("interior", "interior", (x, 0.71, 0.32), (0.38, 0.44, 0.08), rot_xyz=(20, 0, 0), chamfer=0.025)
    # steering wheel (LHD) + column
    ax = np.array([0.0, 0.35, 1.0]) / np.linalg.norm([0.0, 0.35, 1.0])
    swc = np.array([-0.26, 0.665, -0.36])
    b.add_tube_ring("interior", "interior", swc, ax, 0.150, 0.130, 0.025, segs=20)
    b.add_cylinder("interior", "trim", swc - ax * 0.02, swc - ax * 0.30, 0.03, 0.035, segs=8)
    # V10 intake plenum visible through engine glass
    for x in (-0.17, 0.17):
        b.add_box("interior", "chrome", (x, 0.76, 0.85), (0.20, 0.07, 0.60), chamfer=0.02)
    b.add_box("interior", "carbon", (0.0, 0.73, 0.85), (0.16, 0.05, 0.58), chamfer=0.01)


def build_wheels(b):
    wheels = {
        "wheel_fl": (-CX_F, R_F, Z_FRONT, R_F, TW_F, True),
        "wheel_fr": (CX_F, R_F, Z_FRONT, R_F, TW_F, False),
        "wheel_rl": (-CX_R, R_R, Z_REAR, R_R, TW_R, True),
        "wheel_rr": (CX_R, R_R, Z_REAR, R_R, TW_R, False),
    }
    for name, (cx, cy, cz, r, w, left) in wheels.items():
        b.add_wheel(name, cx, cy, cz, r, w, left, spoke_count=5, spoke_style="y_spoke")
    # dark recessed wheelhouses spanning tub wall -> fender lip (never outboard of the body)
    for cz, cy, ra, zr in ((Z_FRONT, R_F, RA_F, Z_FRONT), (Z_REAR, R_R, RA_R, Z_REAR)):
        lip = ring(zr)[J_ROCK_IN, 0]
        x_in, x_out = X_TUB + 0.035, lip - 0.012
        for left in (True, False):
            s = -1.0 if left else 1.0
            b.add_wheel_arch_liner(s * 0.5 * (x_in + x_out), cy, cz, ra - 0.007, x_out - x_in, left)
    return wheels


# --------------------------------------------------------------------------- #
# Entry point
# --------------------------------------------------------------------------- #
def _m(kd, ks, ns, ke=(0.0, 0.0, 0.0)):
    return {"Kd": kd, "Ka": tuple(round(c * 0.1, 4) for c in kd), "Ks": ks, "Ns": ns, "Ke": ke}


MATERIAL_OVERRIDES = {
    "paint": _m((0.95, 0.27, 0.06), (0.80, 0.74, 0.68), 420.0),          # volcanic orange metallic
    "rim": _m((0.50, 0.52, 0.56), (0.70, 0.72, 0.76), 180.0),            # dark satin titanium
    "caliper": _m((1.0, 0.62, 0.04), (0.70, 0.70, 0.66), 240.0),         # acid orange/yellow
    "chrome": _m((0.52, 0.51, 0.58), (0.95, 0.93, 1.0), 700.0),          # burnt titanium tips
    "carbon": _m((0.05, 0.05, 0.058), (0.60, 0.60, 0.64), 260.0),
    "taillight": _m((0.70, 0.03, 0.02), (0.90, 0.90, 0.90), 500.0, (0.70, 0.02, 0.01)),
    "brake_light": _m((0.95, 0.05, 0.04), (0.90, 0.90, 0.90), 500.0, (1.0, 0.08, 0.04)),
}


def build_car_hypercar(out_dir: Path) -> dict:
    b = CarMeshBuilder("car_hypercar")

    body = Body()
    body.emit(b)
    build_buttresses(b)
    build_front(b, body)
    build_engine_cover(b, body)
    build_rear(b)
    build_rear_wing(b)
    build_interior(b)
    wheels = build_wheels(b)

    info = b.export(out_dir, material_overrides=MATERIAL_OVERRIDES)
    return {
        "dimensions": info["dimensions"],
        "wheels": {
            "wheel_fl": {"center": [-CX_F, R_F, Z_FRONT], "radius": R_F},
            "wheel_fr": {"center": [CX_F, R_F, Z_FRONT], "radius": R_F},
            "wheel_rl": {"center": [-CX_R, R_R, Z_REAR], "radius": R_R},
            "wheel_rr": {"center": [CX_R, R_R, Z_REAR], "radius": R_R},
        },
        "exhaust_tips": [[x, EXHAUST_Y, EXHAUST_Z1] for x in EXHAUST_XS],
        "triangle_count": info["triangle_count"],
        "groups": info["groups"],
        "dropped_degenerate": info["dropped_degenerate"],
        "obj": info["obj"],
    }


if __name__ == "__main__":
    # Write standalone test exports to a preview dir; run `python tools/generate_models.py` to update bundled assets + metadata.
    res = build_car_hypercar(Path("tools/previews/single_models"))
    d = res["dimensions"]
    print(f"car_hypercar (preview export) -> {res['obj']}")
    print(f"  size  W {d['width']:.3f}  H {d['height']:.3f}  L {d['length']:.3f}")
    print(f"  min {np.round(d['min'], 3).tolist()}  max {np.round(d['max'], 3).tolist()}")
    print(f"  triangles {res['triangle_count']}  (dropped degenerate: {res['dropped_degenerate']})")
    wheel_tris = sum(v for k, v in res["groups"].items() if k.startswith("wheel_") or k.startswith("caliper"))
    print(f"  body/detail triangles {res['triangle_count'] - wheel_tris}, wheel+caliper triangles {wheel_tris}")
    for g, n in sorted(res["groups"].items()):
        print(f"    {g:<13} {n}")
    print(f"  exhaust tips {res['exhaust_tips']}")

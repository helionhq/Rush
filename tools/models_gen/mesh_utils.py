"""Reusable automotive mesh toolkit for SceneKit OBJ + MTL export.

Coordinate system (Y-up, right-handed):
    +X = right, +Y = up, -Z = forward (front of car at negative Z, rear at +Z).
    Tire contact patches sit exactly at Y = 0.0 (so a wheel's center cy == radius).

All emitted triangles are wound counter-clockwise when seen from outside
(outward-facing normals). Closed shells are orientation-checked with a signed
volume test; revolved surfaces are oriented per-face from the profile normal.
"""

from __future__ import annotations

import copy
import math
from pathlib import Path

import numpy as np

CREASE_ANGLE_DEG = 42.0
_WELD_SCALE = 1e6          # vertex welding resolution: 1 micron
_MIN_EDGE = 1e-5           # shortest allowed triangle edge
_MIN_SLIVER = 1e-7         # |cross| / longest_edge^2 below this => degenerate

_E1 = np.array([0.0, 1.0, 0.0])  # wheel-plane "up"     (theta = 0 is the top)
_E2 = np.array([0.0, 0.0, 1.0])  # wheel-plane "rear"   (theta = +90deg is rearward)


# --------------------------------------------------------------------------- #
# Materials
# --------------------------------------------------------------------------- #
def _mat(kd, ks=(0.5, 0.5, 0.5), ns=100.0, d=1.0, ke=(0.0, 0.0, 0.0), ka_scale=0.1):
    return {
        "Ka": tuple(round(c * ka_scale, 4) for c in kd),
        "Kd": tuple(kd),
        "Ks": tuple(ks),
        "Ns": float(ns),
        "d": float(d),
        "Ke": tuple(ke),
    }


DEFAULT_MATERIALS: dict[str, dict] = {
    "paint":       _mat((0.75, 0.06, 0.05), (0.65, 0.65, 0.65), 320.0),
    "glass":       _mat((0.04, 0.05, 0.06), (0.95, 0.95, 0.95), 600.0, d=0.35),
    "trim":        _mat((0.025, 0.025, 0.028), (0.12, 0.12, 0.12), 24.0),
    "carbon":      _mat((0.06, 0.06, 0.07), (0.55, 0.55, 0.58), 220.0),
    "grille":      _mat((0.02, 0.02, 0.022), (0.25, 0.25, 0.25), 60.0),
    "headlight":   _mat((0.88, 0.90, 0.95), (1.0, 1.0, 1.0), 700.0, ke=(0.65, 0.68, 0.72)),
    "taillight":   _mat((0.50, 0.02, 0.02), (0.85, 0.85, 0.85), 450.0, ke=(0.35, 0.0, 0.0)),
    "brake_light": _mat((0.90, 0.05, 0.04), (0.9, 0.9, 0.9), 450.0, ke=(0.95, 0.06, 0.03)),
    "chrome":      _mat((0.55, 0.56, 0.58), (1.0, 1.0, 1.0), 900.0),
    "interior":    _mat((0.08, 0.07, 0.07), (0.06, 0.06, 0.06), 12.0),
    "tire":        _mat((0.035, 0.035, 0.038), (0.08, 0.08, 0.08), 14.0),
    "rim":         _mat((0.62, 0.63, 0.66), (0.85, 0.85, 0.88), 360.0),
    "rotor":       _mat((0.36, 0.36, 0.37), (0.5, 0.5, 0.5), 120.0),
    "caliper":     _mat((0.85, 0.12, 0.05), (0.6, 0.6, 0.6), 220.0),
}


# --------------------------------------------------------------------------- #
# Small math helpers
# --------------------------------------------------------------------------- #
def _v(p) -> np.ndarray:
    return np.asarray(p, dtype=np.float64).reshape(3)


def _norm(v: np.ndarray) -> np.ndarray:
    n = float(np.linalg.norm(v))
    return v / n if n > 1e-12 else np.zeros(3)


def _basis(axis):
    """Return (a, u, w): unit axis plus two perpendicular unit vectors."""
    a = _norm(_v(axis))
    ref = np.array([0.0, 1.0, 0.0]) if abs(a[1]) < 0.9 else np.array([1.0, 0.0, 0.0])
    u = _norm(np.cross(ref, a))
    return a, u, np.cross(a, u)


def _rot_matrix(rot_xyz_deg) -> np.ndarray:
    rx, ry, rz = (math.radians(float(r)) for r in rot_xyz_deg)
    cx, sx, cy, sy, cz, sz = math.cos(rx), math.sin(rx), math.cos(ry), math.sin(ry), math.cos(rz), math.sin(rz)
    Rx = np.array([[1, 0, 0], [0, cx, -sx], [0, sx, cx]])
    Ry = np.array([[cy, 0, sy], [0, 1, 0], [-sy, 0, cy]])
    Rz = np.array([[cz, -sz, 0], [sz, cz, 0], [0, 0, 1]])
    return Rz @ Ry @ Rx


_MIRROR = np.array([-1.0, 1.0, 1.0])


def ensure_outward_winding(verts, faces, center=None):
    """Make a consistently-wound shell face outward.

    Uses the signed volume about ``center`` (equivalently the radial dot test
    sum(area * normal . (centroid - center))). For closed shells the result is
    independent of ``center``; for open shells ``center`` should be a point
    "inside" the surface (defaults to the vertex centroid).

    Returns ``(faces, flipped)``; faces are reversed when the shell was inside-out.
    """
    verts = np.asarray(verts, dtype=np.float64).reshape(-1, 3)
    faces = np.asarray(faces, dtype=np.int64).reshape(-1, 3)
    if len(faces) == 0:
        return faces, False
    c = verts[np.unique(faces)].mean(axis=0) if center is None else _v(center)
    a, b, d = verts[faces[:, 0]] - c, verts[faces[:, 1]] - c, verts[faces[:, 2]] - c
    vol = float(np.einsum("ij,ij->", a, np.cross(b, d)))
    if vol < 0.0:
        return faces[:, ::-1].copy(), True
    return faces, False


def _build_loft(rings, closed_u, cap_start, cap_end):
    rings = [np.asarray(r, dtype=np.float64).reshape(-1, 3) for r in rings]
    if len(rings) < 1:
        raise ValueError("loft needs at least one ring")
    k = len(rings[0])
    if any(len(r) != k for r in rings):
        raise ValueError("all loft rings must have the same point count")
    verts = list(np.vstack(rings))
    faces = []
    jmax = k if closed_u else k - 1
    for i in range(len(rings) - 1):
        o0, o1 = i * k, (i + 1) * k
        for j in range(jmax):
            j1 = (j + 1) % k
            a, b, c, d = o0 + j, o0 + j1, o1 + j1, o1 + j
            faces += [(a, b, c), (a, c, d)]

    def cap(ring_idx, reverse):
        nonlocal verts
        ci = len(verts)
        verts.append(rings[ring_idx].mean(axis=0))
        o = ring_idx * k
        for j in range(jmax):
            j1 = (j + 1) % k
            faces.append((ci, o + j1, o + j) if not reverse else (ci, o + j, o + j1))

    if cap_start:
        cap(0, reverse=False)
    if cap_end:
        cap(len(rings) - 1, reverse=True)
    return np.asarray(verts), np.asarray(faces, dtype=np.int64).reshape(-1, 3)


# --------------------------------------------------------------------------- #
# Builder
# --------------------------------------------------------------------------- #
class CarMeshBuilder:
    def __init__(self, name: str):
        self.name = name
        self._groups: dict[str, dict[str, list[np.ndarray]]] = {}
        self.dropped_degenerate = 0

    # ---------------- primitives ----------------
    def _push(self, group, mat, a, b, c) -> bool:
        a, b, c = _v(a), _v(b), _v(c)
        tri = np.stack([a, b, c])
        if not np.isfinite(tri).all():
            raise ValueError(f"non-finite vertex in group={group!r} mat={mat!r}")
        e0, e1, e2 = b - a, c - a, c - b
        l2 = (e0 @ e0, e1 @ e1, e2 @ e2)
        cr = float(np.linalg.norm(np.cross(e0, e1)))
        if min(l2) < _MIN_EDGE ** 2 or cr < _MIN_SLIVER * max(l2):
            self.dropped_degenerate += 1
            return False
        self._groups.setdefault(group, {}).setdefault(mat, []).append(tri)
        return True

    def add_triangle(self, group, mat, v0, v1, v2):
        self._push(group, mat, v0, v1, v2)

    def add_quad(self, group, mat, v0, v1, v2, v3):
        self._push(group, mat, v0, v1, v2)
        self._push(group, mat, v0, v2, v3)

    def _add_oriented(self, group, mat, a, b, c, desired):
        n = np.cross(b - a, c - a)
        if n @ desired < 0.0:
            b, c = c, b
        self._push(group, mat, a, b, c)

    def _emit(self, group, mat, verts, faces, mirror_x=False, center=None, orient=True):
        verts = np.asarray(verts, dtype=np.float64)
        if orient:
            faces, _ = ensure_outward_winding(verts, faces, center)
        for f in faces:
            self._push(group, mat, verts[f[0]], verts[f[1]], verts[f[2]])
        if mirror_x:
            mv = verts * _MIRROR
            for f in faces:  # mirroring flips handedness -> reverse winding
                self._push(group, mat, mv[f[0]], mv[f[2]], mv[f[1]])

    # ---------------- lofts / solids ----------------
    def add_loft(self, group, mat, rings, closed_u=False, cap_start=False, cap_end=False,
                 mirror_x=False, center=None):
        """Connect ordered cross-section rings; auto-oriented outward.

        ``center`` (optional) is an interior reference point for open shells.
        """
        verts, faces = _build_loft(rings, closed_u, cap_start, cap_end)
        self._emit(group, mat, verts, faces, mirror_x=mirror_x, center=center)

    def add_box(self, group, mat, center, size, rot_xyz=(0, 0, 0), chamfer=0.0, mirror_x=False):
        """Axis-aligned box (optionally rotated, degrees XYZ) with optional 45deg edge chamfer."""
        hx, hy, hz = (0.5 * float(s) for s in size)
        c = min(float(chamfer), 0.45 * min(hx, hy, hz)) if chamfer > 0 else 0.0

        def octo(ex, ey, cut, z):
            return np.array([
                (-ex + cut, -ey, z), (ex - cut, -ey, z), (ex, -ey + cut, z), (ex, ey - cut, z),
                (ex - cut, ey, z), (-ex + cut, ey, z), (-ex, ey - cut, z), (-ex, -ey + cut, z),
            ])

        if c <= 0.0:
            rect = np.array([(-hx, -hy, 0), (hx, -hy, 0), (hx, hy, 0), (-hx, hy, 0)], dtype=float)
            rings = [rect + (0, 0, -hz), rect + (0, 0, hz)]
        else:
            rings = [octo(hx - c, hy - c, 0.0, -hz), octo(hx, hy, c, -hz + c),
                     octo(hx, hy, c, hz - c), octo(hx - c, hy - c, 0.0, hz)]
        verts, faces = _build_loft(rings, True, True, True)
        verts = verts @ _rot_matrix(rot_xyz).T + _v(center)
        self._emit(group, mat, verts, faces, mirror_x=mirror_x)

    def add_cylinder(self, group, mat, p0, p1, r0, r1, segs=16, cap0=True, cap1=True, mirror_x=False):
        """Oriented cylinder / frustum from p0 (radius r0) to p1 (radius r1)."""
        p0, p1 = _v(p0), _v(p1)
        _, u, w = _basis(p1 - p0)
        t = np.linspace(0.0, 2.0 * math.pi, segs, endpoint=False)
        circ = np.cos(t)[:, None] * u + np.sin(t)[:, None] * w
        rings = [p0 + r0 * circ, p1 + r1 * circ]
        verts, faces = _build_loft(rings, True, cap0, cap1)
        closed = cap0 and cap1
        self._emit(group, mat, verts, faces, mirror_x=mirror_x,
                   center=None if closed else 0.5 * (p0 + p1))

    def _revolve(self, group, mat, origin, axis, profile, segs, theta0=0.0, theta1=2.0 * math.pi,
                 flip=False, e1=None, e2=None):
        """Revolve a (a, r) profile around ``axis``. Face normals follow the left-hand
        normal of the profile tangent (-dr, da) in (axial, radial) space (``flip`` inverts)."""
        origin = _v(origin)
        ax, u, w = _basis(axis)
        if e1 is not None:
            u, w = _v(e1), _v(e2)
        prof = np.asarray(profile, dtype=np.float64)
        full = abs((theta1 - theta0) - 2.0 * math.pi) < 1e-9
        th = np.linspace(theta0, theta1, segs + 1)
        if full:
            th[-1] = th[0]
        radial = np.cos(th)[:, None] * u + np.sin(th)[:, None] * w
        pts = origin + prof[:, 0][:, None, None] * ax + prof[:, 1][:, None, None] * radial[None]
        sgn = -1.0 if flip else 1.0
        for i in range(len(prof) - 1):
            da, dr = prof[i + 1] - prof[i]
            na, nr = sgn * -dr, sgn * da
            for k in range(segs):
                tm = theta0 + (theta1 - theta0) * (k + 0.5) / segs
                desired = na * ax + nr * (math.cos(tm) * u + math.sin(tm) * w)
                p00, p01 = pts[i, k], pts[i, k + 1]
                p10, p11 = pts[i + 1, k], pts[i + 1, k + 1]
                self._add_oriented(group, mat, p00, p01, p11, desired)
                self._add_oriented(group, mat, p00, p11, p10, desired)

    def add_tube_ring(self, group, mat, center, axis, r_outer, r_inner, length, segs=20, mirror_x=False):
        """Hollow cylinder (exhaust tip, rim barrel, brake rotor) centered on ``center``."""
        h = 0.5 * float(length)
        prof = [(-h, r_outer), (h, r_outer), (h, r_inner), (-h, r_inner), (-h, r_outer)]
        self._revolve(group, mat, center, axis, prof, segs)
        if mirror_x:
            self._revolve(group, mat, _v(center) * _MIRROR, _v(axis) * _MIRROR, prof, segs)

    # ---------------- wheels ----------------
    def add_wheel(self, group, cx, cy, cz, radius, width, is_left: bool, spoke_count=10,
                  spoke_style="split", caliper_color_side=1, detail: str = "hero"):
        """Sculpted wheel: tire + rim/spokes + rotor in ``group``; caliper in ``"calipers"``.

        ``cy`` should equal ``radius`` so the tread touches Y = 0.
        ``caliper_color_side``: >= 0 places the caliper on the rear (+Z) side of the
        rotor, < 0 on the front (-Z) side.
        ``detail``: "hero" (high-res 48-seg for player cars) or "traffic" (fast 20-seg for 120 FPS traffic).
        """
        C = np.array([cx, cy, cz], dtype=np.float64)
        s = -1.0 if is_left else 1.0
        ax = np.array([s, 0.0, 0.0])           # +a = outboard face of the wheel
        R, hw = float(radius), 0.5 * float(width)
        rim_r = R * 0.70
        is_traffic = (detail == "traffic")
        segs = 20 if is_traffic else 48

        # --- tire: bead -> sidewall -> rounded shoulder -> tread -> mirror ---
        rb = rim_r * 1.01
        rs = min(hw * 0.45, (R - rb) * 0.45)
        sw_pts = 3 if is_traffic else 6
        sh_pts = 3 if is_traffic else 6
        left = [(-hw * (0.90 + 0.10 * math.sin(t * math.pi / 2)), rb + (R - rs - rb) * t)
                for t in np.linspace(0.0, 1.0, sw_pts)]
        left += [(-hw + rs + rs * math.cos(p), R - rs + rs * math.sin(p))
                 for p in np.linspace(math.pi, math.pi / 2, sh_pts)[1:]]
        tread_half = hw - rs
        if is_traffic:
            tread = [(-tread_half * 0.4, R), (tread_half * 0.4, R)]
        else:
            gw, gd = hw * 0.035, R * 0.012
            tread = []
            for g in (-0.55, -0.18, 0.18, 0.55):
                ga = g * tread_half
                tread += [(ga - gw, R), (ga - gw, R - gd), (ga + gw, R - gd), (ga + gw, R)]
        prof = left + tread + [(-a, r) for a, r in reversed(left)]
        self._revolve(group, "tire", C, ax, prof, segs, e1=_E1, e2=_E2)

        # --- rim: lip + deep-dish barrel (inner surface faces the axle) ---
        if is_traffic:
            rim_prof = [(hw * 0.86, rim_r * 1.05), (hw * 0.94, rim_r * 1.01),
                        (hw * 0.82, rim_r * 0.95), (-hw * 0.80, rim_r * 0.95)]
        else:
            rim_prof = [(hw * 0.84, rim_r * 1.07), (hw * 0.93, rim_r * 1.06), (hw * 0.96, rim_r * 1.01),
                        (hw * 0.92, rim_r * 0.975), (hw * 0.80, rim_r * 0.965), (hw * 0.70, rim_r * 0.94),
                        (-hw * 0.80, rim_r * 0.94), (-hw * 0.88, rim_r * 1.0)]
        self._revolve(group, "rim", C, ax, rim_prof, segs, e1=_E1, e2=_E2)

        # --- hub + lug nuts + center cap ---
        hub_prof = [(hw * 0.15, rim_r * 0.26), (hw * 0.52, rim_r * 0.26), (hw * 0.58, 0.0)]
        self._revolve(group, "rim", C, ax, hub_prof, 14 if is_traffic else 32, e1=_E1, e2=_E2)
        if not is_traffic:
            for k in range(5):
                th = 2.0 * math.pi * k / 5
                p = C + (math.cos(th) * _E1 + math.sin(th) * _E2) * rim_r * 0.14
                self.add_cylinder(group, "chrome", p + ax * hw * 0.52, p + ax * hw * 0.64,
                                  rim_r * 0.03, rim_r * 0.026, segs=6)
            self.add_cylinder(group, "trim", C + ax * hw * 0.55, C + ax * hw * 0.62,
                              rim_r * 0.075, rim_r * 0.07, segs=24)

        # --- spokes (concave: hub sits deep, spoke ends flare out to the lip) ---
        r_h, r_r = rim_r * 0.20, rim_r * 0.97
        a_h, a_r = hw * 0.42, hw * 0.86

        def a_of_r(r):
            u = min(max((r - r_h) / (r_r - r_h), 0.0), 1.0)
            return a_h + (a_r - a_h) * u ** 1.6

        def spoke(th0, r0, th1, r1, w0, w1, t, steps=7):
            us = np.linspace(0.0, 1.0, steps)
            pts = []
            for u in us:
                r, th = r0 + (r1 - r0) * u, th0 + (th1 - th0) * u
                pts.append(C + ax * a_of_r(r) + r * (math.cos(th) * _E1 + math.sin(th) * _E2))
            pts = np.asarray(pts)
            rings = []
            for i, u in enumerate(us):
                T = _norm(pts[min(i + 1, steps - 1)] - pts[max(i - 1, 0)])
                sd = _norm(np.cross(T, ax))
                up = _norm(np.cross(sd, T))
                if up @ ax < 0:
                    up = -up
                wh, th_ = 0.5 * (w0 + (w1 - w0) * u), 0.5 * t
                P = pts[i]
                rings.append([P - sd * wh - up * th_, P + sd * wh - up * th_,
                              P + sd * wh + up * th_ * 0.2, P + sd * wh * 0.64 + up * th_,
                              P - sd * wh * 0.64 + up * th_, P - sd * wh + up * th_ * 0.2])
            self.add_loft(group, "rim", rings, closed_u=True, cap_start=True, cap_end=True)

        n = max(1, int(spoke_count))
        t = hw * 0.16
        if spoke_style == "simple":
            for k in range(n):
                th = 2.0 * math.pi * k / n
                spoke(th, r_h, th, r_r, rim_r * 0.20 * (5 / n) ** 0.5, rim_r * 0.13 * (5 / n) ** 0.5, hw * 0.2)
        elif spoke_style == "y_spoke":
            r_m = rim_r * 0.55
            d = math.pi / n * 0.5
            for k in range(n):
                th = 2.0 * math.pi * k / n
                spoke(th, r_h, th, r_m + rim_r * 0.03, rim_r * 0.16, rim_r * 0.11, t)
                spoke(th, r_m, th - d, r_r, rim_r * 0.08, rim_r * 0.06, t)
                spoke(th, r_m, th + d, r_r, rim_r * 0.08, rim_r * 0.06, t)
        elif spoke_style == "five_split":
            groups, gap = max(1, n // 2), rim_r * 0.045
            for k in range(groups):
                base = 2.0 * math.pi * k / groups
                for sg in (-1.0, 1.0):
                    spoke(base + sg * 0.5 * gap / r_h, r_h, base + sg * 0.8 * gap / r_r * 2.0, r_r,
                          rim_r * 0.075, rim_r * 0.06, t)
        else:  # "split": V-pairs (10-spoke forged)
            pairs = max(1, n // 2)
            d = math.pi / pairs * 0.32
            for k in range(pairs):
                base = 2.0 * math.pi * k / pairs
                for sg in (-1.0, 1.0):
                    spoke(base + sg * d * 0.12, r_h, base + sg * d, r_r, rim_r * 0.09, rim_r * 0.065, t)

        # --- brake rotor + hat ---
        rc = C + ax * (-hw * 0.05)
        self.add_tube_ring(group, "rotor", rc, ax, rim_r * 0.80, rim_r * 0.36, width * 0.11, segs=16 if is_traffic else 40)
        self.add_cylinder(group, "rotor", rc, C + ax * hw * 0.18, rim_r * 0.40, rim_r * 0.36, segs=12 if is_traffic else 24)

        # --- stationary per-wheel caliper (steers with front hub, never spins with rotor) ---
        side_z = 1.0 if caliper_color_side >= 0 else -1.0
        thc, span = side_z * math.radians(55.0), math.radians(38.0)
        r_in, r_out = rim_r * 0.60, rim_r * 0.89
        a_in, a_out = -hw * 0.30, hw * 0.26
        ch = rim_r * 0.05
        sec = [(a_in, r_in), (a_in, r_out), (a_out - ch, r_out), (a_out, r_out - ch), (a_out, r_in)]
        rings = []
        for th in np.linspace(thc - span / 2, thc + span / 2, 4 if is_traffic else 7):
            rad = math.cos(th) * _E1 + math.sin(th) * _E2
            rings.append([C + ax * a + rad * r for a, r in sec])
        caliper_group = f"caliper_{group}"
        self.add_loft(caliper_group, "caliper", rings, closed_u=True, cap_start=True, cap_end=True)
        return group

    def add_wheel_arch_liner(self, cx, cy, cz, arch_radius, arch_depth, is_left: bool, segs=32):
        """Dark recessed wheelhouse: upper drum facing the tire + inboard back wall."""
        C = np.array([cx, cy, cz], dtype=np.float64)
        ax = np.array([-1.0 if is_left else 1.0, 0.0, 0.0])
        hd, R = 0.5 * float(arch_depth), float(arch_radius)
        self._revolve("trim", "trim", C, ax, [(hd, R), (-hd, R)], segs,
                      theta0=-1.85, theta1=1.85, e1=_E1, e2=_E2)
        self._revolve("trim", "trim", C, ax, [(-hd, R), (-hd, 0.0)], segs,
                      theta0=-1.85, theta1=1.85, e1=_E1, e2=_E2)

    # ---------------- export ----------------
    def triangle_count(self) -> int:
        return sum(len(l) for m in self._groups.values() for l in m.values())

    def export(self, out_dir: Path, material_overrides: dict | None = None) -> dict:
        out_dir = Path(out_dir)
        out_dir.mkdir(parents=True, exist_ok=True)

        buckets, tris, bids = [], [], []
        for g, mats in self._groups.items():
            for m, lst in mats.items():
                if lst:
                    buckets.append((g, m))
                    tris.extend(lst)
                    bids.extend([len(buckets) - 1] * len(lst))
        if not tris:
            raise ValueError(f"{self.name}: no geometry to export")
        P = np.asarray(tris)                      # (T, 3, 3)
        T = len(P)
        bid = np.asarray(bids, dtype=np.int64)
        if not np.isfinite(P).all():
            raise ValueError(f"{self.name}: NaN/inf in vertex data")

        # weld positions
        flat = P.reshape(-1, 3)
        q = np.round(flat * _WELD_SCALE).astype(np.int64)
        _, first, vid = np.unique(q, axis=0, return_index=True, return_inverse=True)
        vid = vid.reshape(-1)
        V = flat[first]
        F = vid.reshape(T, 3)
        if ((F[:, 0] == F[:, 1]) | (F[:, 1] == F[:, 2]) | (F[:, 0] == F[:, 2])).any():
            raise ValueError(f"{self.name}: degenerate triangle after welding")
        cr = np.cross(V[F[:, 1]] - V[F[:, 0]], V[F[:, 2]] - V[F[:, 0]])
        clen = np.linalg.norm(cr, axis=1)
        if (clen <= 1e-14).any():
            raise ValueError(f"{self.name}: zero-area triangle")
        fn = cr / clen[:, None]

        # crease-aware smooth normals: share only within (group, material, position)
        corner_tri = np.repeat(np.arange(T), 3)
        key = np.stack([np.repeat(bid, 3), vid], axis=1)
        _, sv = np.unique(key, axis=0, return_inverse=True)
        sv = sv.reshape(-1)
        order = np.argsort(sv, kind="stable")
        counts = np.bincount(sv)
        starts = np.concatenate([[0], np.cumsum(counts)[:-1]])
        kp = counts[sv[order]]
        total = int(kp.sum())
        I = np.repeat(order, kp)
        base = np.repeat(starts[sv[order]], kp)
        local = np.arange(total) - np.repeat(np.cumsum(kp) - kp, kp)
        J = order[base + local]
        ti, tj = corner_tri[I], corner_tri[J]
        keep = np.einsum("ij,ij->i", fn[ti], fn[tj]) >= math.cos(math.radians(CREASE_ANGLE_DEG))
        Ik, wk = I[keep], cr[tj[keep]]           # area-weighted
        N = np.stack([np.bincount(Ik, weights=wk[:, c], minlength=3 * T) for c in range(3)], axis=1)
        nl = np.linalg.norm(N, axis=1)
        bad = nl < 1e-12
        N[bad] = fn[corner_tri[bad]]
        nl[bad] = 1.0
        N /= nl[:, None]
        if not np.isfinite(N).all():
            raise ValueError(f"{self.name}: NaN in normals")
        nq = np.round(N * 1e4).astype(np.int64)
        _, nfirst, nid = np.unique(nq, axis=0, return_index=True, return_inverse=True)
        nid = nid.reshape(-1)
        VN = N[nfirst]
        NI = nid.reshape(T, 3)

        # materials
        mats = copy.deepcopy(DEFAULT_MATERIALS)
        for k, v in (material_overrides or {}).items():
            mats.setdefault(k, copy.deepcopy(DEFAULT_MATERIALS["trim"])).update(v)
        for _, m in buckets:
            mats.setdefault(m, _mat((0.5, 0.5, 0.5)))

        obj_path, mtl_path = out_dir / f"{self.name}.obj", out_dir / f"{self.name}.mtl"
        lines = [f"# {self.name} - generated by tools/models_gen (Y-up, forward -Z)",
                 f"mtllib {mtl_path.name}"]
        lines += [f"v {x:.6f} {y:.6f} {z:.6f}" for x, y, z in V]
        lines += [f"vn {x:.4f} {y:.4f} {z:.4f}" for x, y, z in VN]
        F1, N1 = F + 1, NI + 1
        cur_group, ofs, group_tris = None, 0, {}
        for b, (g, m) in enumerate(buckets):
            cnt = int((bid == b).sum())
            if g != cur_group:
                lines.append(f"o {g}")
                cur_group = g
            lines.append(f"usemtl {m}")
            lines += [f"f {F1[t, 0]}//{N1[t, 0]} {F1[t, 1]}//{N1[t, 1]} {F1[t, 2]}//{N1[t, 2]}"
                      for t in range(ofs, ofs + cnt)]
            group_tris[g] = group_tris.get(g, 0) + cnt
            ofs += cnt
        obj_path.write_text("\n".join(lines) + "\n", encoding="utf-8")

        def fmt3(t):
            return " ".join(f"{c:.4f}" for c in t)

        ml = [f"# {self.name} materials"]
        for name, p in mats.items():
            ml += [f"newmtl {name}", f"Ka {fmt3(p['Ka'])}", f"Kd {fmt3(p['Kd'])}", f"Ks {fmt3(p['Ks'])}",
                   f"Ke {fmt3(p.get('Ke', (0, 0, 0)))}", f"Ns {float(p['Ns']):.2f}",
                   f"d {float(p.get('d', 1.0)):.3f}", "illum 2", ""]
        mtl_path.write_text("\n".join(ml), encoding="utf-8")

        vmin, vmax = V.min(axis=0), V.max(axis=0)
        ext = vmax - vmin
        return {
            "name": self.name,
            "obj": str(obj_path),
            "mtl": str(mtl_path),
            "dimensions": {"width": float(ext[0]), "height": float(ext[1]), "length": float(ext[2]),
                           "min": vmin.tolist(), "max": vmax.tolist()},
            "triangle_count": int(T),
            "vertex_count": int(len(V)),
            "normal_count": int(len(VN)),
            "groups": group_tris,
            "materials": sorted({m for _, m in buckets}),
            "dropped_degenerate": int(self.dropped_degenerate),
        }

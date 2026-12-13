"""Highway traffic vehicles: sedan, coupe, SUV and cab-over box truck.

SceneKit Y-up, forward = -Z, rear = +Z, tire contact at Y = 0.

Every body is one closed loft of 22-point cross sections. The sections come
from smooth (monotone cubic) longitudinal profiles, and the wheel arches are
cut into the loft itself: at stations above a wheel the lower body rides over
the arch circle, so no panel ever passes through a tire. Lights, glass and
trim reuse the loft faces through a region classifier (no extra triangles),
and glass is a thin offset skin over a dark interior band. Small applied
parts (plates, mirrors, bumpers, rails) are cheap boxes.
"""

from __future__ import annotations

import math
from dataclasses import dataclass, field
from pathlib import Path

import numpy as np

from .mesh_utils import CarMeshBuilder, _build_loft, ensure_outward_winding

RING_N = 22          # points per full cross-section ring (12 right-half points, mirrored)
ARCH_GAP = 0.055     # tire-to-arch radial clearance
GLASS_OFFSET = 0.007


# --------------------------------------------------------------------------- #
# Smooth profile curves (Fritsch-Carlson monotone cubic: no overshoot)
# --------------------------------------------------------------------------- #
class Curve:
    def __init__(self, keys):
        k = np.asarray(sorted(keys), dtype=np.float64)
        self.x, self.y = k[:, 0], k[:, 1]
        h = np.diff(self.x)
        d = np.diff(self.y) / h
        m = np.empty_like(self.y)
        m[0], m[-1] = d[0], d[-1]
        for i in range(1, len(self.x) - 1):
            if d[i - 1] * d[i] <= 0.0:
                m[i] = 0.0
            else:
                w1, w2 = 2.0 * h[i] + h[i - 1], h[i] + 2.0 * h[i - 1]
                m[i] = (w1 + w2) / (w1 / d[i - 1] + w2 / d[i])
        self.m = m

    def __call__(self, z: float) -> float:
        x, y, m = self.x, self.y, self.m
        z = min(max(float(z), x[0]), x[-1])
        i = int(min(max(np.searchsorted(x, z) - 1, 0), len(x) - 2))
        h = x[i + 1] - x[i]
        t = (z - x[i]) / h
        t2, t3 = t * t, t * t * t
        return float((2 * t3 - 3 * t2 + 1) * y[i] + (t3 - 2 * t2 + t) * h * m[i]
                     + (-2 * t3 + 3 * t2) * y[i + 1] + (t3 - t2) * h * m[i + 1])


@dataclass
class BodySpec:
    hw: Curve       # body half width (shoulder)
    ybot: Curve     # rocker / bumper bottom height
    belt: Curve     # beltline (window sill / fender crest)
    top: Curve      # centerline top (hood, roof, deck)
    tophw: Curve    # half width of the upper surface (roof / hood top)
    rr: float = 0.09          # roof-edge radius inset
    drop_max: float = 0.05    # extra drop of the side-glass top edge under the roof rail
    sh_ratio: float = 0.80    # shoulder height between ybot and belt
    low_ratio: float = 0.40   # lower door height between ybot and belt
    x_in: float = 0.6         # inner edge of the wheel wells
    arches: list = field(default_factory=list)  # [(cz, cy, arch_radius)]


def _clamp01(v):
    return min(max(v, 0.0), 1.0)


def section(s: BodySpec, z: float) -> np.ndarray:
    """Right-half cross section at ``z`` (12 points, bottom center -> top center).

    Segments: 0 floor, 1 floor/arch roof, 2 rocker lip, 3 lower door, 4 door,
    5 shoulder->belt, 6 belt shelf, 7 side glass, 8 roof rail / A-pillar,
    9-10 roof / windshield / hood top.
    """
    hw, yb0, belt = s.hw(z), s.ybot(z), s.belt(z)
    top = max(s.top(z), belt + 0.035)
    thw = min(s.tophw(z), hw - 0.08)
    yb = yb0
    for cz, cy, ra in s.arches:
        dz = abs(z - cz)
        if dz <= ra + 1e-6:
            yb = max(yb, cy + math.sqrt(max(ra * ra - dz * dz, 0.0)))
    x_in = min(s.x_in, hw - 0.14)
    y_sh = yb0 + (belt - yb0) * s.sh_ratio
    y_lo = yb0 + (belt - yb0) * s.low_ratio
    y5 = min(max(y_sh, yb + 0.11), belt - 0.025)
    y4 = min(max(y_lo, yb + 0.08), y5 - 0.02)
    y3 = min(yb + 0.05, y4 - 0.015)
    g = _clamp01((top - belt - 0.06) / 0.30)          # 0 = hood/deck, 1 = cabin
    drop = 0.02 + s.drop_max * g
    rr = s.rr * (0.45 + 0.55 * g)
    return np.array([
        (0.0, yb0),
        (x_in, yb),
        (hw - 0.07, yb),
        (hw - 0.02, y3),
        (hw - 0.005, y4),
        (hw, y5),
        (hw - 0.035, belt),
        (hw - 0.075, belt + 0.02),
        (thw, top - drop),
        (thw - rr, top - 0.012 - 0.008 * g),
        (0.5 * (thw - rr), top - 0.004),
        (0.0, top),
    ])


def _check_section(name, z, h):
    ys = h[2:7, 1]
    xs = h[7:12, 0]
    if np.any(np.diff(ys) < 0.004) or np.any(np.diff(xs) > -0.004) or h[1, 0] > h[2, 0] - 0.02 \
            or h[8, 1] < h[6, 1]:
        raise ValueError(f"{name}: invalid cross section at z={z:.3f}:\n{np.round(h, 4)}")


def ring3d(s: BodySpec, z: float) -> np.ndarray:
    h = section(s, z)
    pts = [(x, y, z) for x, y in h] + [(-x, y, z) for x, y in h[10:0:-1]]
    return np.asarray(pts, dtype=np.float64)


def _pid(r: int) -> int:
    return r if r <= 11 else RING_N - r


def _stations(base, arches):
    zs = list(base)
    for cz, _, ra in arches:
        zs += [cz + f * ra for f in (-1.0, -0.92, -0.70, -0.38, 0.0, 0.38, 0.70, 0.92, 1.0)]
        zs += [cz - ra - 0.012, cz + ra + 0.012]
    out = []
    for z in sorted(zs):
        if not out or z - out[-1] > 0.006:
            out.append(z)
    return out


def build_body(b: CarMeshBuilder, s: BodySpec, stations, rules):
    """Loft the body and paint each face by region.

    ``rules``: [(segments, z0, z1, group, material, glass_skin)], first match wins.
    """
    for z in stations:
        _check_section(b.name, z, section(s, z))
    rings = [ring3d(s, z) for z in stations]
    verts, faces = _build_loft(rings, closed_u=True, cap_start=True, cap_end=True)
    faces, _ = ensure_outward_winding(verts, faces)
    tri = verts[faces]
    fn = np.cross(tri[:, 1] - tri[:, 0], tri[:, 2] - tri[:, 0])
    vn = np.zeros_like(verts)
    for c in range(3):
        np.add.at(vn, faces[:, c], fn)
    vn /= np.maximum(np.linalg.norm(vn, axis=1, keepdims=True), 1e-12)

    nquad = (len(stations) - 1) * RING_N * 2
    for fi, f in enumerate(faces):
        group, mat, glass = "body", "paint", False
        if fi < nquad:
            i, rem = divmod(fi, 2 * RING_N)
            j = rem // 2
            seg = min(_pid(j), _pid((j + 1) % RING_N))
            zm = 0.5 * (stations[i] + stations[i + 1])
            for segs, z0, z1, g, m, gl in rules:
                if seg in segs and z0 <= zm <= z1:
                    group, mat, glass = g, m, gl
                    break
        b.add_triangle(group, mat, *tri[fi])
        if glass:
            b.add_triangle("glass", "glass", *(tri[fi] + vn[f] * GLASS_OFFSET))


# --------------------------------------------------------------------------- #
# Shared parts
# --------------------------------------------------------------------------- #
def _plate(b, group, mat, z_face, facing, x0, x1, y0, y1, proud=0.008, depth=0.024,
           mirror=True, chamfer=0.0):
    """Thin box on a flat front (facing=-1) or rear (facing=+1) face."""
    zc = z_face + facing * (proud - 0.5 * depth)
    b.add_box(group, mat, (0.5 * (x0 + x1), 0.5 * (y0 + y1), zc), (x1 - x0, y1 - y0, depth),
              chamfer=chamfer, mirror_x=mirror)


def _face(s, z):
    h = section(s, z)
    return {"hw": h[5, 0], "sh": h[5, 1], "belt": h[6, 1], "yb": h[0, 1], "top": h[11, 1]}


def _car_mirrors(b, s, z):
    hw, belt = s.hw(z), s.belt(z)
    b.add_box("trim", "trim", (hw - 0.02, belt + 0.045, z + 0.01), (0.16, 0.03, 0.06), mirror_x=True)
    b.add_box("body", "paint", (hw + 0.11, belt + 0.075, z), (0.17, 0.105, 0.115),
              chamfer=0.022, mirror_x=True)
    b.add_box("trim", "chrome", (hw + 0.115, belt + 0.075, z + 0.058), (0.14, 0.078, 0.006), mirror_x=True)


def _door_handles(b, s, zs):
    for z in zs:
        h = section(s, z)
        b.add_box("trim", "chrome", (h[5, 0] - 0.004, h[5, 1] - 0.035, z), (0.022, 0.022, 0.13), mirror_x=True)


def _liners(b, s, cx, axles):
    for cz, r, _ in axles:
        ra = r + ARCH_GAP
        outer = s.hw(cz) - 0.04
        depth, xc = outer - s.x_in, 0.5 * (outer + s.x_in)
        for left in (True, False):
            b.add_wheel_arch_liner(-xc if left else xc, r, cz, ra - 0.012, depth, is_left=left, segs=16)


def _wheels(b, cx_list, axles, spokes):
    wheels = {}
    for tag, cx, (cz, r, tw) in zip("fr", cx_list, axles):
        for side, left in (("l", True), ("r", False)):
            name = f"wheel_{tag}{side}"
            x = -cx if left else cx
            b.add_wheel(name, x, r, cz, r, tw, is_left=left, spoke_count=spokes, spoke_style="simple", detail="traffic")
            wheels[name] = {"center": [round(x, 4), round(r, 4), round(cz, 4)], "radius": r}
    return wheels


def _car_setup(s, axles):
    """Place wheels flush under the fenders; set wheel-well inner edge and arches."""
    cxs = [s.hw(cz) - 0.035 - 0.5 * tw for cz, _, tw in axles]
    s.x_in = min(cx - 0.5 * tw for cx, (_, _, tw) in zip(cxs, axles)) - 0.03
    s.arches = [(cz, r, r + ARCH_GAP) for cz, r, _ in axles]
    return cxs


# --------------------------------------------------------------------------- #
# 1. Sedan
# --------------------------------------------------------------------------- #
def _sedan():
    zf, zr = -2.30, 2.30
    axles = [(-1.35, 0.33, 0.225), (1.39, 0.33, 0.225)]
    s = BodySpec(
        hw=Curve([(-2.30, 0.74), (-2.25, 0.835), (-2.14, 0.885), (-1.85, 0.912), (-1.35, 0.92),
                  (0.0, 0.92), (1.39, 0.92), (1.95, 0.905), (2.17, 0.875), (2.26, 0.84), (2.30, 0.79)]),
        ybot=Curve([(-2.30, 0.30), (-2.25, 0.24), (-2.12, 0.19), (-1.80, 0.17), (1.85, 0.17),
                    (2.12, 0.21), (2.25, 0.27), (2.30, 0.33)]),
        belt=Curve([(-2.30, 0.66), (-2.25, 0.72), (-2.12, 0.78), (-1.75, 0.84), (-1.35, 0.87),
                    (-0.80, 0.90), (0.40, 0.945), (1.40, 0.985), (2.05, 0.99), (2.24, 0.965), (2.30, 0.92)]),
        top=Curve([(-2.30, 0.695), (-2.25, 0.765), (-2.12, 0.825), (-1.70, 0.895), (-1.20, 0.925),
                   (-0.82, 0.95), (-0.42, 1.21), (-0.05, 1.405), (0.30, 1.44), (0.75, 1.415),
                   (1.10, 1.25), (1.45, 1.07), (2.05, 1.045), (2.24, 1.02), (2.30, 0.97)]),
        tophw=Curve([(-2.30, 0.50), (-2.12, 0.62), (-1.70, 0.68), (-0.82, 0.71), (-0.42, 0.68),
                     (-0.05, 0.62), (0.75, 0.61), (1.10, 0.64), (1.45, 0.70), (2.10, 0.72), (2.30, 0.62)]),
        rr=0.09,
    )
    cxs = _car_setup(s, axles)
    stations = _stations([zf, zf + 0.05, zf + 0.14, zf + 0.30, -0.82, -0.42, -0.05, 0.30, 0.40, 0.46,
                          0.75, 1.10, 1.45, zr - 0.30, zr - 0.14, zr - 0.05, zr], s.arches)
    glass = ("interior", "interior", True)
    rules = [
        ({5, 6}, zf, zf + 0.30, "headlights", "headlight", False),
        ({5, 6}, zr - 0.30, zr, "taillights", "taillight", False),
        ({7}, 0.40, 0.46, "trim", "trim", False),                  # B-pillar
        ({7}, -0.42, 1.10, *glass),                                 # side glass
        ({9, 10}, -0.82, -0.05, *glass),                            # windshield
        ({9, 10}, 0.75, 1.45, *glass),                              # rear window
        ({6}, -0.42, 1.10, "trim", "chrome", False),                # chrome DLO sill
        ({0, 1}, -9.0, 9.0, "trim", "trim", False),                 # underbody / wheel-well roof
    ]
    b = CarMeshBuilder("traffic_sedan")
    build_body(b, s, stations, rules)
    _liners(b, s, cxs, axles)

    F, R = _face(s, zf), _face(s, zr)
    # front: slim LED headlamps + DRL, upper slot grille, lower grille in a trim surround, splitter
    _plate(b, "headlights", "headlight", zf, -1, 0.34, F["hw"] - 0.08, F["sh"] + 0.012, F["belt"] - 0.008)
    _plate(b, "headlights", "headlight", zf, -1, 0.30, F["hw"] - 0.10, F["sh"] - 0.012, F["sh"] + 0.002,
           proud=0.014)
    _plate(b, "grille", "grille", zf, -1, -0.28, 0.28, F["sh"] - 0.02, F["belt"] - 0.02, mirror=False)
    _plate(b, "trim", "trim", zf, -1, -0.54, 0.54, F["yb"] + 0.02, F["yb"] + 0.22, proud=0.005,
           mirror=False, chamfer=0.01)
    _plate(b, "grille", "grille", zf, -1, -0.50, 0.50, F["yb"] + 0.04, F["yb"] + 0.20, proud=0.009, mirror=False)
    b.add_box("trim", "trim", (0.0, F["yb"] - 0.005, zf + 0.10), (1.40, 0.03, 0.26))
    # rear: taillamps with brake elements, connecting light bar, bumper, diffuser, reflectors, CHMSL
    _plate(b, "taillights", "taillight", zr, 1, 0.40, R["hw"] - 0.07, R["sh"] + 0.008, R["belt"] - 0.012)
    _plate(b, "brake_lights", "brake_light", zr, 1, 0.46, R["hw"] - 0.10, R["sh"] + 0.03, R["belt"] - 0.035,
           proud=0.013)
    _plate(b, "taillights", "taillight", zr, 1, -0.40, 0.40, R["belt"] - 0.05, R["belt"] - 0.032, mirror=False)
    b.add_box("body", "paint", (0.0, R["yb"] + 0.10, zr - 0.10), (2 * (R["hw"] - 0.015), 0.26, 0.27), chamfer=0.04)
    b.add_box("trim", "trim", (0.0, R["yb"] - 0.08, zr - 0.13), (1.30, 0.12, 0.30))
    _plate(b, "taillights", "taillight", zr + 0.035, 1, 0.60, 0.72, R["yb"] + 0.06, R["yb"] + 0.085, proud=0.004)
    b.add_box("brake_lights", "brake_light", (0.0, s.top(zr - 0.05) + 0.004, zr - 0.05), (0.40, 0.018, 0.03))
    _car_mirrors(b, s, -0.60)
    _door_handles(b, s, [0.15, 1.00])
    return b, cxs, axles, 5, None


# --------------------------------------------------------------------------- #
# 2. Coupe
# --------------------------------------------------------------------------- #
def _coupe():
    zf, zr = -2.225, 2.225
    axles = [(-1.27, 0.34, 0.245), (1.39, 0.34, 0.245)]
    s = BodySpec(
        hw=Curve([(-2.225, 0.74), (-2.17, 0.84), (-2.05, 0.895), (-1.70, 0.92), (-1.27, 0.925),
                  (-0.40, 0.915), (0.50, 0.92), (1.10, 0.935), (1.39, 0.94), (1.85, 0.93),
                  (2.10, 0.90), (2.19, 0.86), (2.225, 0.80)]),
        ybot=Curve([(-2.225, 0.26), (-2.17, 0.20), (-2.05, 0.15), (-1.70, 0.14), (1.85, 0.14),
                    (2.10, 0.19), (2.19, 0.25), (2.225, 0.30)]),
        belt=Curve([(-2.225, 0.62), (-2.17, 0.68), (-2.05, 0.74), (-1.60, 0.84), (-1.27, 0.875),
                    (-0.75, 0.86), (0.20, 0.87), (0.90, 0.90), (1.39, 0.95), (1.85, 0.95),
                    (2.19, 0.92), (2.225, 0.88)]),
        top=Curve([(-2.225, 0.655), (-2.17, 0.715), (-2.05, 0.77), (-1.55, 0.88), (-1.00, 0.905),
                   (-0.72, 0.92), (-0.35, 1.13), (0.0, 1.28), (0.30, 1.30), (0.70, 1.265),
                   (1.20, 1.15), (1.70, 1.035), (2.05, 0.995), (2.19, 0.975), (2.225, 0.935)]),
        tophw=Curve([(-2.225, 0.50), (-2.05, 0.62), (-1.55, 0.68), (-0.72, 0.70), (-0.35, 0.66),
                     (0.0, 0.60), (0.70, 0.585), (1.20, 0.62), (1.70, 0.70), (2.10, 0.74), (2.225, 0.64)]),
        rr=0.08,
    )
    cxs = _car_setup(s, axles)
    stations = _stations([zf, zf + 0.05, zf + 0.13, zf + 0.28, -0.72, -0.35, 0.0, 0.30, 0.70, 1.20,
                          1.70, zr - 0.30, zr - 0.14, zr - 0.045, zr], s.arches)
    glass = ("interior", "interior", True)
    rules = [
        ({5, 6}, zf, zf + 0.28, "headlights", "headlight", False),
        ({6}, zr - 0.14, zr, "taillights", "taillight", False),     # slim wrap of the light bar
        ({7}, -0.35, 1.20, *glass),
        ({9, 10}, -0.72, 0.0, *glass),
        ({9, 10}, 0.70, 1.70, *glass),                              # long fastback glass
        ({6}, -0.35, 1.20, "trim", "trim", False),
        ({2}, -9.0, 9.0, "trim", "carbon", False),                  # carbon side skirts / arch lips
        ({0, 1}, -9.0, 9.0, "trim", "trim", False),
    ]
    b = CarMeshBuilder("traffic_coupe")
    build_body(b, s, stations, rules)
    _liners(b, s, cxs, axles)

    F, R = _face(s, zf), _face(s, zr)
    _plate(b, "headlights", "headlight", zf, -1, 0.40, F["hw"] - 0.08, F["sh"] + 0.008, F["belt"] - 0.012)
    _plate(b, "trim", "trim", zf, -1, -0.60, 0.60, F["yb"] + 0.02, F["yb"] + 0.22, proud=0.005,
           mirror=False, chamfer=0.01)
    _plate(b, "grille", "grille", zf, -1, -0.56, 0.56, F["yb"] + 0.04, F["yb"] + 0.20, proud=0.009, mirror=False)
    b.add_box("trim", "carbon", (0.0, F["yb"] - 0.01, zf + 0.10), (1.50, 0.03, 0.28))
    # rear: full-width slim light bar with brake segments, bumper, carbon diffuser, dual exhaust
    _plate(b, "taillights", "taillight", zr, 1, -(R["hw"] - 0.06), R["hw"] - 0.06,
           R["belt"] - 0.075, R["belt"] - 0.045, mirror=False)
    _plate(b, "brake_lights", "brake_light", zr, 1, 0.50, R["hw"] - 0.08, R["belt"] - 0.07, R["belt"] - 0.05,
           proud=0.013)
    b.add_box("body", "paint", (0.0, R["yb"] + 0.10, zr - 0.10), (2 * (R["hw"] - 0.02), 0.20, 0.27), chamfer=0.04)
    b.add_box("trim", "carbon", (0.0, R["yb"] - 0.07, zr - 0.145), (1.40, 0.14, 0.31))
    b.add_tube_ring("exhaust", "chrome", (0.46, R["yb"] - 0.065, zr + 0.01), (0, 0, 1),
                    0.048, 0.040, 0.14, segs=16, mirror_x=True)
    b.add_box("brake_lights", "brake_light", (0.0, s.top(zr - 0.04) + 0.004, zr - 0.04), (0.36, 0.016, 0.025))
    _car_mirrors(b, s, -0.53)
    _door_handles(b, s, [0.25])
    return b, cxs, axles, 5, None


# --------------------------------------------------------------------------- #
# 3. SUV / crossover
# --------------------------------------------------------------------------- #
def _suv():
    zf, zr = -2.375, 2.375
    axles = [(-1.42, 0.38, 0.235), (1.42, 0.38, 0.235)]
    s = BodySpec(
        hw=Curve([(-2.375, 0.80), (-2.32, 0.89), (-2.20, 0.94), (-1.90, 0.962), (-1.42, 0.97),
                  (1.42, 0.97), (1.95, 0.96), (2.25, 0.935), (2.34, 0.905), (2.375, 0.86)]),
        ybot=Curve([(-2.375, 0.42), (-2.32, 0.34), (-2.18, 0.27), (-1.85, 0.24), (1.85, 0.25),
                    (2.20, 0.30), (2.33, 0.37), (2.375, 0.44)]),
        belt=Curve([(-2.375, 0.86), (-2.32, 0.92), (-2.18, 0.97), (-1.80, 1.01), (-0.85, 1.08),
                    (0.50, 1.11), (1.60, 1.13), (2.20, 1.14), (2.33, 1.12), (2.375, 1.08)]),
        top=Curve([(-2.375, 0.895), (-2.32, 0.96), (-2.18, 1.015), (-1.70, 1.065), (-0.88, 1.12),
                   (-0.55, 1.40), (-0.18, 1.615), (0.30, 1.645), (1.50, 1.64), (2.08, 1.61),
                   (2.20, 1.52), (2.30, 1.34), (2.35, 1.22), (2.375, 1.16)]),
        tophw=Curve([(-2.375, 0.58), (-2.18, 0.70), (-1.70, 0.75), (-0.88, 0.77), (-0.55, 0.73),
                     (-0.18, 0.68), (1.50, 0.67), (2.08, 0.68), (2.30, 0.74), (2.375, 0.70)]),
        rr=0.09, drop_max=0.06,
    )
    cxs = _car_setup(s, axles)
    stations = _stations([zf, zf + 0.055, zf + 0.15, zf + 0.32, -0.88, -0.55, -0.18, 0.30, 0.55, 0.62,
                          1.40, 1.50, 1.56, 1.95, zr - 0.32, 2.08, 2.20, 2.30, 2.35, zr], s.arches)
    glass = ("interior", "interior", True)
    rules = [
        ({5, 6}, zf, zf + 0.32, "headlights", "headlight", False),
        ({5, 6}, zr - 0.32, zr, "taillights", "taillight", False),
        ({7}, 0.55, 0.62, "trim", "trim", False),                   # B-pillar
        ({7}, 1.50, 1.56, "trim", "trim", False),                   # C-pillar
        ({7}, -0.55, 1.95, *glass),
        ({9, 10}, -0.88, -0.18, *glass),                            # windshield
        ({10}, 0.30, 1.40, *glass),                                 # panoramic roof
        ({9, 10}, 2.08, 2.30, *glass),                              # tailgate glass
        ({6}, -0.55, 1.95, "trim", "chrome", False),
        ({0, 1, 2, 3}, -9.0, 9.0, "trim", "trim", False),           # black cladding + arch flares
    ]
    b = CarMeshBuilder("traffic_suv")
    build_body(b, s, stations, rules)
    _liners(b, s, cxs, axles)

    F, R = _face(s, zf), _face(s, zr)
    _plate(b, "headlights", "headlight", zf, -1, 0.46, F["hw"] - 0.07, F["sh"] + 0.008, F["belt"] - 0.01)
    _plate(b, "trim", "chrome", zf, -1, -0.47, 0.47, F["yb"] + 0.06, F["sh"], proud=0.006, mirror=False)
    _plate(b, "grille", "grille", zf, -1, -0.44, 0.44, F["yb"] + 0.08, F["sh"] - 0.02, proud=0.010, mirror=False)
    _plate(b, "headlights", "headlight", zf, -1, 0.56, 0.70, F["yb"] + 0.06, F["yb"] + 0.11)
    b.add_box("trim", "chrome", (0.0, F["yb"] - 0.01, zf + 0.06), (0.90, 0.05, 0.22))
    # rear: bold L-shaped clusters, brake elements, light bar, bumper with skid plate
    _plate(b, "taillights", "taillight", zr, 1, 0.50, R["hw"] - 0.06, R["sh"] + 0.008, R["belt"] - 0.012)
    _plate(b, "taillights", "taillight", zr, 1, R["hw"] - 0.18, R["hw"] - 0.06, R["sh"] - 0.17, R["sh"] + 0.008)
    _plate(b, "brake_lights", "brake_light", zr, 1, 0.52, 0.66, R["sh"] + 0.03, R["belt"] - 0.03, proud=0.013)
    _plate(b, "taillights", "taillight", zr, 1, -0.50, 0.50, R["belt"] - 0.045, R["belt"] - 0.03, mirror=False)
    b.add_box("trim", "trim", (0.0, R["yb"] + 0.10, zr - 0.10), (2 * (R["hw"] - 0.015), 0.30, 0.27), chamfer=0.04)
    _plate(b, "trim", "chrome", zr + 0.035, 1, -0.36, 0.36, R["yb"] + 0.0, R["yb"] + 0.04, proud=0.005, mirror=False)
    _plate(b, "taillights", "taillight", zr + 0.035, 1, 0.62, 0.78, R["yb"] + 0.14, R["yb"] + 0.165, proud=0.004)
    # roof rails, tailgate spoiler with CHMSL
    x_r = s.tophw(1.0) - s.rr - 0.02
    b.add_box("trim", "trim", (x_r, 1.70, 0.90), (0.045, 0.035, 2.0), chamfer=0.01, mirror_x=True)
    for zl in (-0.02, 1.82):
        b.add_box("trim", "trim", (x_r, 1.65, zl), (0.05, 0.10, 0.12), mirror_x=True)
    b.add_box("body", "paint", (0.0, s.top(2.10) + 0.005, 2.16), (1.36, 0.04, 0.24), rot_xyz=(6, 0, 0),
              chamfer=0.012)
    b.add_box("brake_lights", "brake_light", (0.0, 1.575, 2.265), (0.34, 0.02, 0.02))
    _car_mirrors(b, s, -0.72)
    _door_handles(b, s, [0.10, 1.10])
    return b, cxs, axles, 5, None


# --------------------------------------------------------------------------- #
# 4. Cab-over box truck
# --------------------------------------------------------------------------- #
def _truck():
    zf, zr, zcab = -3.175, 3.175, -1.32
    r, tw = 0.44, 0.30
    axles = [(-2.15, r, tw), (1.75, r, tw)]
    s = BodySpec(
        hw=Curve([(-3.175, 0.98), (-3.14, 1.055), (-3.08, 1.09), (-2.95, 1.10), (-1.42, 1.10),
                  (-1.35, 1.085), (-1.32, 1.05)]),
        ybot=Curve([(-3.175, 0.46), (-3.10, 0.44), (-1.32, 0.46)]),
        belt=Curve([(-3.175, 1.28), (-3.12, 1.33), (-3.00, 1.36), (-2.80, 1.38), (-1.32, 1.40)]),
        top=Curve([(-3.175, 1.34), (-3.12, 1.43), (-3.06, 1.62), (-2.96, 1.98), (-2.86, 2.26),
                   (-2.76, 2.41), (-2.62, 2.46), (-1.45, 2.46), (-1.35, 2.43), (-1.32, 2.38)]),
        tophw=Curve([(-3.175, 0.84), (-3.06, 0.95), (-2.90, 1.00), (-1.42, 1.01), (-1.32, 0.96)]),
        rr=0.10, drop_max=0.22,
    )
    cx = 0.91                                   # tire outer face at x = 1.06, inside cab (1.10) and box (1.12)
    s.x_in = cx - 0.5 * tw - 0.03
    s.arches = [(axles[0][0], r, r + 0.06)]     # only the cab needs an arch; the box rides above the rear tires
    stations = _stations([zf, -3.15, -3.12, -3.06, -2.96, -2.86, -2.80, -2.76, -1.50, -1.42, -1.36, zcab],
                         s.arches)
    glass = ("interior", "interior", True)
    rules = [
        ({7, 8, 9, 10}, -3.06, -2.86, *glass),                      # wraparound windshield corners
        ({8, 9, 10}, -3.12, -3.06, *glass),
        ({7}, -2.86, -2.80, "trim", "trim", False),                 # A-pillar
        ({7}, -2.80, -1.94, *glass),                                # door glass
        ({0, 1, 2}, -9.0, 9.0, "trim", "trim", False),
    ]
    b = CarMeshBuilder("traffic_truck")
    build_body(b, s, stations, rules)
    _liners_truck = [(axles[0][0], r, tw)]
    for cz, rr_, _ in _liners_truck:
        ra = rr_ + 0.06
        outer = s.hw(cz) - 0.04
        depth, xc = outer - s.x_in, 0.5 * (outer + s.x_in)
        for left in (True, False):
            b.add_wheel_arch_liner(-xc if left else xc, rr_, cz, ra - 0.012, depth, is_left=left, segs=16)

    F = _face(s, zf)
    # cab front: chrome-framed grille with bars, headlamps in bezels, bumper with fogs, sun visor
    _plate(b, "trim", "chrome", zf, -1, -0.56, 0.56, 0.78, 1.22, proud=0.010, mirror=False, chamfer=0.01)
    _plate(b, "grille", "grille", zf, -1, -0.52, 0.52, 0.82, 1.18, proud=0.016, mirror=False)
    for yb_ in (0.88, 0.96, 1.04, 1.12):
        _plate(b, "grille", "chrome", zf, -1, -0.52, 0.52, yb_, yb_ + 0.018, proud=0.022, mirror=False)
    _plate(b, "trim", "trim", zf, -1, 0.62, F["hw"] - 0.06, 0.82, 1.04, proud=0.008, chamfer=0.01)
    _plate(b, "headlights", "headlight", zf, -1, 0.64, F["hw"] - 0.08, 0.84, 1.02, proud=0.014)
    b.add_box("trim", "trim", (0.0, 0.50, zf + 0.06), (2.14, 0.28, 0.22), chamfer=0.03)
    _plate(b, "headlights", "headlight", zf - 0.05, -1, 0.72, 0.88, 0.46, 0.52, proud=0.006)
    b.add_box("trim", "trim", (0.0, 2.38, -2.84), (1.90, 0.04, 0.16))
    for xm in (-0.22, 0.0, 0.22):
        _plate(b, "trim", "caliper", -2.92, -1, xm - 0.03, xm + 0.03, 2.365, 2.395, proud=0.008, mirror=False)
    # big West-coast mirrors on arms, cab steps, door handles
    b.add_box("trim", "trim", (1.19, 1.88, -2.95), (0.26, 0.04, 0.04), mirror_x=True)
    b.add_box("trim", "trim", (1.19, 1.54, -2.95), (0.26, 0.04, 0.04), mirror_x=True)
    b.add_box("trim", "trim", (1.34, 1.71, -2.95), (0.07, 0.44, 0.20), chamfer=0.02, mirror_x=True)
    b.add_box("trim", "chrome", (1.34, 1.71, -2.848), (0.05, 0.40, 0.006), mirror_x=True)
    b.add_box("trim", "trim", (1.02, 0.40, -1.52), (0.16, 0.04, 0.24), mirror_x=True)
    b.add_box("trim", "chrome", (1.101, 1.30, -1.60), (0.02, 0.025, 0.16), mirror_x=True)

    # chassis: frame rails, fuel tank, battery box, box subframe, mud flaps
    b.add_box("trim", "trim", (0.42, 0.77, 0.03), (0.10, 0.30, 6.06), mirror_x=True)
    b.add_cylinder("trim", "chrome", (-0.80, 0.62, -1.05), (-0.80, 0.62, -0.25), 0.20, 0.20, segs=14)
    b.add_box("trim", "trim", (0.86, 0.64, -0.70), (0.36, 0.36, 0.60))
    b.add_box("trim", "trim", (0.0, 0.97, 1.0), (1.40, 0.10, 4.30))
    b.add_box("trim", "trim", (cx, 0.42, axles[1][0] + r + 0.08), (0.34, 0.56, 0.02), mirror_x=True)

    # cargo box (chamfered) with rub rails
    box_z0, box_y0, box_y1, box_hw = -1.175, 1.02, 2.75, 1.12
    b.add_box("body", "paint", (0.0, 0.5 * (box_y0 + box_y1), 0.5 * (box_z0 + zr)),
              (2 * box_hw, box_y1 - box_y0, zr - box_z0), chamfer=0.05)
    b.add_box("trim", "trim", (1.105, 1.06, 1.0), (0.04, 0.06, 4.30), mirror_x=True)
    # amber clearance markers on the box front (visible over the cab roof)
    for xm in (-0.18, 0.0, 0.18):
        _plate(b, "trim", "caliper", box_z0, -1, xm - 0.03, xm + 0.03, 2.64, 2.675, proud=0.01, mirror=False)
    _plate(b, "trim", "caliper", box_z0, -1, 0.96, 1.02, 2.64, 2.675, proud=0.01)

    # rear: roll-up door frame, slats, handle, lights, clearance markers
    _plate(b, "trim", "chrome", zr, 1, 0.98, 1.07, 1.07, 2.70, proud=0.008)
    _plate(b, "trim", "chrome", zr, 1, -1.07, 1.07, 2.58, 2.70, proud=0.008, mirror=False)
    _plate(b, "trim", "chrome", zr, 1, -1.07, 1.07, 1.07, 1.14, proud=0.010, mirror=False)
    for ys in (1.40, 1.70, 2.00, 2.30):
        _plate(b, "trim", "trim", zr, 1, -0.97, 0.97, ys, ys + 0.012, proud=0.004, mirror=False)
    _plate(b, "trim", "chrome", zr, 1, -0.12, 0.12, 1.18, 1.22, proud=0.02, mirror=False)
    _plate(b, "taillights", "taillight", zr, 1, 0.985, 1.065, 1.16, 1.36, proud=0.016)
    _plate(b, "brake_lights", "brake_light", zr, 1, 0.985, 1.065, 1.38, 1.48, proud=0.016)
    for xm in (-0.15, 0.0, 0.15):
        _plate(b, "taillights", "taillight", zr, 1, xm - 0.03, xm + 0.03, 2.62, 2.66, proud=0.02, mirror=False)
    _plate(b, "taillights", "taillight", zr, 1, 0.99, 1.05, 2.62, 2.66, proud=0.02)
    # steel underride guard with lamps
    b.add_box("trim", "chrome", (0.0, 0.50, 3.13), (2.00, 0.14, 0.12), chamfer=0.02)
    b.add_box("trim", "trim", (0.42, 0.58, 3.06), (0.08, 0.16, 0.08), mirror_x=True)
    _plate(b, "taillights", "taillight", 3.19, 1, 0.78, 0.96, 0.47, 0.53, proud=0.006)
    _plate(b, "brake_lights", "brake_light", 3.19, 1, 0.60, 0.76, 0.47, 0.53, proud=0.006)

    overrides = {
        "paint": {"Kd": (0.92, 0.92, 0.93), "Ka": (0.09, 0.09, 0.09)},
        # truck calipers are hidden behind 6-spoke rims; the material doubles as amber marker lamps
        "caliper": {"Kd": (1.0, 0.55, 0.05), "Ka": (0.1, 0.055, 0.005), "Ke": (0.85, 0.42, 0.0)},
    }
    return b, [cx, cx], axles, 6, overrides


# --------------------------------------------------------------------------- #
# Entry point
# --------------------------------------------------------------------------- #
_BUILDERS = {
    "traffic_sedan": _sedan,
    "traffic_coupe": _coupe,
    "traffic_suv": _suv,
    "traffic_truck": _truck,
}


def build_all_traffic(out_dir: Path, verbose: bool = False) -> dict[str, dict]:
    out_dir = Path(out_dir)
    results: dict[str, dict] = {}
    for name, fn in _BUILDERS.items():
        b, cxs, axles, spokes, overrides = fn()
        body_tris = b.triangle_count()
        wheels = _wheels(b, cxs, axles, spokes)
        info = b.export(out_dir, material_overrides=overrides)
        results[name] = {
            "dimensions": info["dimensions"],
            "wheels": wheels,
            "exhaust_tips": [],
            "triangle_count": info["triangle_count"],
        }
        if verbose:
            d = info["dimensions"]
            print(f"{name:15s} L={d['length']:.3f} W={d['width']:.3f} H={d['height']:.3f} "
                  f"min_y={d['min'][1]:.4f}  body+details={body_tris} tris  "
                  f"total={info['triangle_count']} tris  dropped={info['dropped_degenerate']}  "
                  f"groups={sorted(info['groups'])}")
    return results


if __name__ == "__main__":
    # Write standalone test exports to a preview dir; run `python tools/generate_models.py` to update bundled assets + metadata.
    build_all_traffic(Path("tools/previews/single_models"), verbose=True)

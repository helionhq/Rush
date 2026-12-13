"""Flagship player car: ``car_m5`` -- *Valkyrie M5-R* Executive Super-Sedan.

Inspired by the BMW M5 CS / F90 Competition.
Built on the shared PCHIP sculpted cross-section loft + wheel-arch cutout architecture
of ``mesh_utils.py`` / ``car_hypercar.py``, plus the fascia/skin sculpting toolkit in
``sculpt_utils.py``:

* Rear fascia is one heightfield skin: rolled bumper corners, deep carbon diffuser tunnel with
  fins, recessed exhaust pockets, recessed plate cove, smoked L-shaped lamp housings with proud
  light guides that wrap round onto the quarter panels.
* Front fascia: shark-nose bulge, deep twin kidney pockets with gold-bronze surrounds and double
  slats, tri-intake bumper, swept flush headlight housings with twin L-shaped DRLs.
* Skin materials run diagonally across the station lattice: Hofmeister-kink C-pillar,
  headlight housings swept back over the fenders, black shadow-line, carbon CS roof.

SceneKit Y-up, forward = -Z, rear = +Z, tire contact patches at Y = 0.000.

Run:  python -m tools.models_gen.car_m5
"""

from __future__ import annotations

import math
from pathlib import Path

import numpy as np

from .mesh_utils import CarMeshBuilder
from .sculpt_utils import (EndFace, Surface, add_face_bar, add_prism, aero_mirror, emit_skin,
                           exhaust_tip, frame_loop, rect, rounded, smoothstep, splitter,
                           surface_strip)

# --------------------------------------------------------------------------- #
# Hard specs (4.95m L x 2.12m W x 1.41m H, widebody F90 M5 CS proportions)
# --------------------------------------------------------------------------- #
Z_FRONT, Z_REAR = -1.48, 1.48          # wheelbase 2.96 m
R_W = 0.355                            # 20-inch forged CS wheels
CX_F, CX_R = 0.860, 0.875              # subtle staggered wider rear stance
TW_F, TW_R = 0.29, 0.32
ARCH_GAP = 0.042                       # tight sporty lowered M suspension clearance
RA_W = R_W + ARCH_GAP

Z_NOSE, Z_TAIL = -2.44, 2.43
X_TUB = 0.61

EXHAUST_Y = 0.345
EXHAUST_XS = (-0.60, -0.46, 0.46, 0.60)
EXHAUST_LEN = 0.15                     # tip barrel length; outlet plane computed from the bumper

# 17-point half cross-section ring indices
J_FLOOR_C, J_FLOOR_E, J_WALL, J_ROCK_IN = 0, 1, 2, 3
J_ROCK, J_LDOOR, J_WAIST, J_UPPER, J_SHOULDER, J_BELT = 4, 5, 6, 7, 8, 9
J_SILL_G, J_PILLAR_MID = 10, 11
J_G1, J_G2, J_ROOF_EDGE, J_ROOF_CROWN, J_TOP = 12, 13, 14, 15, 16
N_RING = 17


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


# --------------------------------------------------------------------------- #
# Super-Sedan Profile Laws (long hood, planted wide fenders, fastback sedan deck)
# --------------------------------------------------------------------------- #
F_FLOOR = Pchip([(-2.44, 0.130), (-2.10, 0.125), (-1.00, 0.122), (1.35, 0.125),
                 (1.90, 0.155), (2.20, 0.210), (2.43, 0.275)])
F_SILL = Pchip([(-2.44, 0.145), (-2.00, 0.145), (-0.85, 0.142), (0.95, 0.145),
                (1.95, 0.185), (2.43, 0.300)])

# Planted widebody stance: fenders cover the tires, coke-bottle doors, muscular rear haunches
F_WIDTH = Pchip([(-2.44, 0.80), (-2.30, 0.915), (-2.00, 0.990), (-1.48, 1.020),
                 (-0.98, 0.990), (-0.10, 0.976), (0.72, 0.995), (1.18, 1.040),
                 (1.48, 1.058), (1.92, 1.032), (2.24, 0.978), (2.43, 0.905)])

# Crisp BMW character shoulder line rising from the low nose to the sculpted trunk deck
F_BELT_Y = Pchip([(-2.44, 0.655), (-2.26, 0.745), (-1.85, 0.822), (-1.48, 0.852),
                  (-0.88, 0.885), (0.00, 0.920), (0.85, 0.955), (1.52, 0.990),
                  (2.05, 0.985), (2.32, 0.965), (2.43, 0.945)])
F_BELT_INSET = Pchip([(-2.44, 0.085), (-1.48, 0.095), (0.00, 0.100), (1.48, 0.112), (2.43, 0.110)])

# 3-box silhouette: long sculpted hood -> raked screen -> sleek roof -> fastback glass -> crisp deck
F_TOP = Pchip([(-2.44, 0.705), (-2.18, 0.800), (-1.55, 0.880), (-0.88, 0.930),
               (-0.62, 1.095), (-0.28, 1.295), (0.08, 1.402), (0.50, 1.410),
               (0.92, 1.385), (1.32, 1.275), (1.68, 1.110), (1.94, 1.015),
               (2.24, 0.998), (2.35, 1.004), (2.43, 1.024)])          # integrated CS ducktail kick

# Sleek tapered greenhouse width
F_ROOF_X = Pchip([(-2.44, 0.68), (-1.60, 0.80), (-0.88, 0.82), (-0.28, 0.715),
                  (0.25, 0.680), (0.85, 0.672), (1.45, 0.695), (1.94, 0.755), (2.43, 0.740)])

Z_WS0, Z_WS1 = -0.86, -0.18
Z_SIDE0 = -0.18
Z_REAR_G0, Z_REAR_G1 = 1.32, 1.92
Z_ROOF0, Z_ROOF1 = -0.06, 1.20        # exposed carbon CS roof panel
Z_LAMP = 2.255                         # taillight wrap leading edge on the quarter panel
Z_LIP = 2.35                           # carbon ducktail lip starts here
Z_CHMSL = (1.365, 1.395)               # centre high-mount stop lamp band at the top of the rear glass

# Hofmeister kink: DLO trailing edge as a function of the fractional ring index
_KINK_S = [J_SILL_G, J_SILL_G + 1, J_G1, J_G2, J_ROOF_EDGE]
_KINK_Z = [1.22, 1.32, 1.20, 1.08, 0.98]


def z_dlo_end(s: float) -> float:
    return float(np.interp(s, _KINK_S, _KINK_Z))


def z_headlamp_end(s: float) -> float:
    """Swept headlight housing trailing edge (long on the fender flank, short on the hood)."""
    return -2.075 - 0.050 * (s - J_UPPER)


def cabin_blend(z: float) -> float:
    rise = smoothstep(-0.92, -0.52, z)
    fall = 1.0 - smoothstep(1.62, 2.02, z)
    return rise * fall


def arch_of(z: float):
    for cz in (Z_FRONT, Z_REAR):
        if abs(z - cz) < RA_W + 0.28:
            return cz, R_W, RA_W
    return None


def arch_blend(z: float) -> float:
    a = arch_of(z)
    if a is None:
        return 0.0
    d = abs(z - a[0])
    return 1.0 - smoothstep(a[2] + 0.015, a[2] + 0.24, d)


def y_low(z: float) -> float:
    sill = F_SILL(z)
    a = arch_of(z)
    if a is not None:
        cz, cy, ra = a
        dz = abs(z - cz)
        if dz <= ra + 1e-9:
            return max(sill, cy + math.sqrt(max(ra * ra - dz * dz, 0.0)))
    return sill


def haunch(z: float) -> float:
    """Extra outward muscle on the upper rear quarter (the M5's wide shoulders over the rear axle)."""
    return 0.024 * smoothstep(0.70, 1.30, z) * (1.0 - smoothstep(1.85, 2.38, z))


SIDE_TEMPLATE = [
    (0.00, 0.055),  # J_ROCK_IN
    (0.10, 0.016),  # J_ROCK
    (0.30, 0.036),  # J_LDOOR (clean lower door undercut)
    (0.56, 0.028),  # J_WAIST
    (0.80, 0.006),  # J_UPPER (iconic razor-sharp BMW character line!)
    (0.93, 0.030),  # J_SHOULDER
]
HAUNCH_GAIN = (0.0, 0.0, 0.25, 0.75, 1.0, 0.85)


def ring(z: float) -> np.ndarray:
    yf, yl = F_FLOOR(z), y_low(z)
    W, ybelt = F_WIDTH(z), F_BELT_Y(z)
    a = arch_blend(z)
    flare = 1.0 - 0.84 * a
    xt = min(X_TUB, W - 0.23)
    hn = haunch(z)

    pts = [(0.0, yf), (xt, yf), (xt, yl)]

    door_scoop = 0.028 * smoothstep(-0.96, -0.60, z) * (1.0 - smoothstep(0.65, 1.00, z))
    for k, (fy, ins) in enumerate(SIDE_TEMPLATE):
        x = W - ins * flare + hn * HAUNCH_GAIN[k]
        if k == 2:
            x -= door_scoop
        elif k == 3:
            x -= 0.5 * door_scoop
        pts.append((x, yl + fy * (ybelt - yl)))

    xbelt = W - F_BELT_INSET(z) + 0.55 * hn
    pts.append((xbelt, ybelt))

    ytop = F_TOP(z)
    xroof = min(F_ROOF_X(z), xbelt - 0.025)
    cb = cabin_blend(z)

    if cb > 0.02:
        g_fracs = [(0.04, 0.02), (0.24, 0.26), (0.52, 0.55), (0.80, 0.82),
                   (0.97, 0.94), (0.50, 0.992), (0.00, 1.000)]
        h_fracs = [(0.92, 0.14), (0.80, 0.34), (0.65, 0.58), (0.50, 0.80),
                   (0.35, 0.94), (0.18, 0.985), (0.00, 1.000)]
        for idx, ((gt, gy), (hx, hy)) in enumerate(zip(g_fracs, h_fracs)):
            gx = (xbelt + (xroof - xbelt) * gt) if idx <= 4 else (xroof * gt)
            fx = xbelt * hx
            x = fx * (1.0 - cb) + gx * cb
            y = ybelt + (ytop - ybelt) * (hy * (1.0 - cb) + gy * cb)
            pts.append((x, y))
    else:
        # Sculpted M5 power-dome hood creases
        hood_dome = 0.024 * smoothstep(-2.30, -1.85, z) * (1.0 - smoothstep(-1.12, -0.86, z))
        h_fracs = [
            (0.92, 0.14, 0.0),
            (0.80, 0.34, 0.0),
            (0.64, 0.58, hood_dome * 0.45),
            (0.46, 0.82, hood_dome * 1.05),  # crisp twin hood dome ridges
            (0.30, 0.93, hood_dome * 0.90),
            (0.15, 0.98, hood_dome * 0.75),
            (0.00, 1.00, hood_dome * 0.70),
        ]
        for hx, hy, hd in h_fracs:
            pts.append((xbelt * hx, ybelt + (ytop - ybelt) * hy + hd))

    r = np.array([(x, y, z) for x, y in pts], dtype=float)
    assert len(r) == N_RING
    return r


FEATURE_Z = [
    -2.415, -2.385, -2.345, -2.31, -2.275, -2.225, -2.175, -2.125, -2.075, -2.02,  # nose + headlamp sweep
    -1.06, -0.94,                                                       # fender gill
    Z_WS0, -0.52, Z_WS1, Z_ROOF0,
    0.34, 0.43,                                                         # B-pillar
    0.98, 1.08, 1.20, 1.22, Z_REAR_G0,                                  # Hofmeister kink
    Z_CHMSL[0], Z_CHMSL[1], 1.65, Z_REAR_G1, 2.12, 2.20, Z_LAMP, 2.30, Z_LIP, 2.39, 2.415,  # deck
]


def stations() -> list[float]:
    arch = []
    for cz in (Z_FRONT, Z_REAR):
        for th in np.linspace(-math.pi / 2, math.pi / 2, 13):
            arch.append(cz + RA_W * math.sin(th))
        arch += [cz - RA_W - 0.009, cz + RA_W + 0.009]
    zs = list(np.linspace(Z_NOSE, Z_TAIL, 52))
    fixed = arch + FEATURE_Z + [Z_NOSE, Z_TAIL]

    def in_arch(z):
        return any(abs(z - cz) < RA_W + 0.05 for cz in (Z_FRONT, Z_REAR))

    out = sorted(set(round(z, 5) for z in fixed))
    for z in zs:
        if in_arch(z) or 0.95 < z < Z_REAR_G0 + 0.03 or any(abs(z - f) < 0.035 for f in out):
            continue
        out.append(round(z, 5))
    return sorted(z for z in set(out) if Z_NOSE - 1e-9 <= z <= Z_TAIL + 1e-9)


PAINT, TRIM, CARBON, GLASS = ("body", "paint"), ("trim", "trim"), ("trim", "carbon"), ("glass", "glass")
GRILLE, HEAD = ("grille", "grille"), ("headlights", "headlight")
TAIL, BRAKE = ("taillights", "taillight"), ("brake_lights", "brake_light")


def mat_at(z: float, s: float):
    """Skin material at station z, fractional ring index s (band j = floor(s))."""
    j = int(min(max(math.floor(s), 0), N_RING - 2))
    if j < J_ROCK_IN:
        return TRIM
    if j == J_ROCK_IN:
        return CARBON                       # carbon rocker blade & arch inner lip
    if -1.06 < z < -0.94 and j in (J_WAIST, J_UPPER):
        return GRILLE                       # M fender breather
    # Swept flush headlight housing wrapping over the front fender (diagonal trailing edge)
    if J_UPPER <= s <= J_SILL_G and z < z_headlamp_end(s):
        if j == J_SHOULDER and z < z_headlamp_end(s) - 0.10:
            return HEAD                     # razor DRL blade running back along the fender crest
        return TRIM
    # L-taillight wrapping round onto the quarter panel
    if z > Z_LAMP and j == J_UPPER:
        return BRAKE
    if z > Z_LAMP and j == J_SHOULDER:
        return TRIM
    # Windshield (A-pillars are lofted on top)
    if Z_WS0 < z < Z_WS1 and j >= J_SILL_G:
        return GLASS
    # Side DLO with Hofmeister kink + gloss-black B-pillar + shadow-line
    if Z_SIDE0 <= z < z_dlo_end(s) and J_SILL_G <= s < J_ROOF_EDGE:
        if 0.34 < z < 0.43:
            return TRIM
        return GLASS
    if j == J_BELT and -0.70 < z < z_dlo_end(J_SILL_G):
        return TRIM                         # black shadow-line window sill
    if j >= J_ROOF_EDGE and Z_ROOF0 < z < Z_ROOF1:
        return CARBON                       # exposed carbon-fibre CS roof
    if j >= J_BELT and z > Z_LIP:
        return CARBON                       # carbon CS ducktail lip (part of the deck skin)
    if Z_REAR_G0 < z < Z_REAR_G1 and j >= J_G1:
        if j == J_ROOF_CROWN and Z_CHMSL[0] < z < Z_CHMSL[1]:
            return BRAKE                    # high-mount stop lamp
        return GLASS
    return PAINT


def build_body(b: CarMeshBuilder) -> Surface:
    zs = np.array(stations())
    R = np.stack([ring(z) for z in zs])
    emit_skin(b, zs, R, mat_at)
    return Surface(zs, R)


# --------------------------------------------------------------------------- #
# Front fascia
# --------------------------------------------------------------------------- #
def nose_base(x, y):
    """Shark-nose: kidney zone pushed forward, bumper bulge, softly rolled top edge."""
    bump = 0.034 * smoothstep(0.12, 0.30, y) * (1.0 - smoothstep(0.46, 0.70, y))
    kidney = 0.020 * (1.0 - smoothstep(0.10, 0.38, x)) * smoothstep(0.34, 0.46, y) * (1.0 - smoothstep(0.62, 0.71, y))
    return 0.018 + bump + kidney


KIDNEY = rounded([(0.040, 0.425), (0.272, 0.425), (0.300, 0.455), (0.290, 0.628),
                  (0.262, 0.648), (0.062, 0.648), (0.040, 0.622)], iters=2)
INTAKE_C = rounded([(-0.02, 0.185), (0.320, 0.185), (0.372, 0.235), (0.345, 0.340), (-0.02, 0.340)], iters=1)
INTAKE_S = rounded([(0.455, 0.165), (0.700, 0.165), (0.742, 0.235), (0.715, 0.420),
                    (0.520, 0.420), (0.455, 0.345)], iters=2)


def build_front_fascia(b: CarMeshBuilder):
    rn = ring(Z_NOSE)
    y_belt = rn[J_BELT, 1]
    headlamp = [(0.405, 0.585), (0.560, 0.552), (1.20, 0.540), (1.20, y_belt - 0.006), (0.385, y_belt - 0.006)]
    face = EndFace(rn, Z_NOSE, -1, base_fn=nose_base, edge_round=0.16, dx=0.022, dy=0.02,
                   x_breaks=[0.04, 0.30, 0.385, 0.455, 0.655, 0.74], y_breaks=[0.185, 0.34, 0.425, 0.648, y_belt - 0.006],
                   top_fade=(y_belt - 0.055, y_belt + 0.004))
    face.add(INTAKE_C, depth=-0.085, gm=GRILLE)
    face.add(INTAKE_S, depth=-0.075, gm=GRILLE)
    face.add(KIDNEY, depth=-0.060, gm=GRILLE)
    face.add(headlamp, depth=-0.022, gm=TRIM)
    face.add(rect(0.655, y_belt - 0.006, 1.2, 1.0), gm=TRIM)          # housing lip rolling onto the hood
    face.emit(b)

    # Gold-bronze CS kidney surrounds + M double slats
    frame_loop(b, face, KIDNEY, "trim", "rim", w_in=0.006, w_out=0.024, proud=0.014, embed=0.02)
    for x in (0.080, 0.104, 0.160, 0.184, 0.240):
        add_face_bar(b, face, "trim", "carbon", (x, 0.432), (x + 0.004, 0.640), 0.010, -0.064, -0.006)
    # Gloss-black intake bezels + carbon air-curtain blades
    frame_loop(b, face, INTAKE_S, "trim", "trim", w_in=0.004, w_out=0.020, proud=0.008, embed=0.02)
    add_face_bar(b, face, "trim", "carbon", (0.468, 0.300), (0.728, 0.288), 0.016, -0.075, -0.004)
    add_face_bar(b, face, "trim", "carbon", (0.000, 0.262), (0.352, 0.262), 0.014, -0.085, -0.010)
    for x in (0.08, 0.17, 0.26):
        add_face_bar(b, face, "trim", "carbon", (x, 0.192), (x, 0.334), 0.010, -0.085, -0.012)

    # Twin L-shaped LED DRLs + projector pods floating inside the smoked headlamp housing
    for (x0, x1, yb, yt) in ((0.425, 0.555, 0.598, 0.655), (0.585, 0.735, 0.585, 0.645)):
        add_face_bar(b, face, "headlights", "headlight", (x0, yb), (x0 + 0.006, yt), 0.013, -0.026, -0.004)
        add_face_bar(b, face, "headlights", "headlight", (x0, yt), (x1, yt - 0.006), 0.013, -0.026, -0.004)
    for x in (0.49, 0.655):
        add_face_bar(b, face, "headlights", "chrome", (x - 0.03, 0.612), (x + 0.03, 0.610), 0.022, -0.026, -0.012)

    # Carbon M Performance front splitter (wraps under the rolled nose)
    splitter(b, 0.90, Z_NOSE - 0.080, Z_NOSE + 0.10, -2.05, 0.096, 0.124)
    return face


# --------------------------------------------------------------------------- #
# Side details
# --------------------------------------------------------------------------- #
def build_side_details(b: CarMeshBuilder, surf: Surface):
    # Body-colour A-pillars framing the wraparound screen
    zs = np.linspace(-0.735, -0.19, 9)
    ss = np.linspace(J_SILL_G + 0.05, J_ROOF_EDGE + 0.15, 9)
    surface_strip(b, surf, zs, ss, 0.058, 0.004, "body", "paint")

    # Aerodynamic M mirrors: swept carbon stalk + teardrop pod with carbon CS cap
    root = surf.point(-0.53, J_BELT + 0.4)
    aero_mirror(b, root + np.array([-0.01, -0.005, 0.0]), (0.995, 0.955, -0.47), (1.055, 0.975, -0.455),
                0.088, 0.056, 0.19, housing=("body", "paint"), cap_gm=("trim", "carbon"))

    # Flush door handles (seated in the upper door)
    for hz in (-0.06, 0.78):
        p = surf.point(hz, J_UPPER + 0.25)
        b.add_box("trim", "trim", (p[0] - 0.006, p[1], hz), (0.020, 0.024, 0.16), chamfer=0.007, mirror_x=True)

    # Carbon M Performance side-skirt blade following the rocker between the arches
    rings = []
    for z in np.linspace(-1.03, 1.03, 15):
        r = ring(z)
        xr, yl = r[J_ROCK, 0], r[J_ROCK_IN, 1]
        t = 1.0 - (abs(z) / 1.03) ** 8
        o = 0.022 * t
        rings.append([(xr - 0.060, yl - 0.004, z), (xr + o, yl - 0.010, z),
                      (xr + o * 0.7, yl + 0.030, z), (xr - 0.030, yl + 0.050, z)])
    b.add_loft("trim", "carbon", rings, closed_u=True, cap_start=True, cap_end=True, mirror_x=True)

    # Carbon fender-gill blade over the breather
    surface_strip(b, surf, [-0.935, -0.94, -0.945], [J_WAIST + 0.1, J_WAIST + 1.0, J_UPPER + 0.9],
                  0.022, 0.004, "trim", "carbon")


# --------------------------------------------------------------------------- #
# Rear fascia
# --------------------------------------------------------------------------- #
def tail_base(x, y):
    """Rolled rear bumper: lower bumper stands proud of the trunk-lid face."""
    return 0.012 + 0.042 * (1.0 - smoothstep(0.56, 0.76, y))


def build_rear_fascia(b: CarMeshBuilder, surf: Surface):
    rt = ring(Z_TAIL)
    yf = rt[J_FLOOR_E, 1]
    y_up, y_sh, y_belt = rt[J_UPPER, 1], rt[J_SHOULDER, 1], rt[J_BELT, 1]

    lamp = [(0.405, y_up + 0.020), (0.62, y_up + 0.004), (1.20, y_up), (1.20, y_belt - 0.004),
            (0.40, y_belt - 0.012), (0.378, y_belt - 0.030)]
    lens = [(0.428, y_up + 0.032), (0.62, y_up + 0.016), (1.20, y_up + 0.010), (1.20, y_sh + 0.002),
            (0.42, y_sh - 0.008), (0.405, y_sh - 0.022)]
    plate = rect(-0.02, 0.640, 0.262, 0.795)
    plate_in = rect(-0.02, 0.657, 0.242, 0.778)
    diffuser = [(-0.02, yf - 0.02), (0.76, yf - 0.02), (0.76, 0.392), (0.70, 0.440), (-0.02, 0.440)]
    pocket = rounded(rect(0.393, 0.287, 0.668, 0.403), iters=2)

    face = EndFace(rt, Z_TAIL, +1, base_fn=tail_base, edge_round=0.13, dx=0.024, dy=0.02,
                   top_fade=(y_belt - 0.05, y_belt + 0.004),
                   x_breaks=[0.262, 0.40, 0.42, 0.62, 0.76],
                   y_breaks=[0.440, 0.640, 0.657, 0.778, 0.795, y_up + 0.010, y_up + 0.032, y_sh - 0.008],
                   skirt_gm=TRIM)
    face.add(diffuser, depth=-0.085, gm=TRIM)
    face.add(pocket, depth=-0.030, gm=TRIM)
    face.add(plate, depth=-0.022, gm=TRIM)
    face.add(plate_in, depth=+0.010, gm=CARBON)
    face.add(lamp, depth=-0.012, gm=TRIM)
    face.add(lens, depth=+0.004, gm=BRAKE)
    face.add(rect(0.745, 0.470, 0.80, 0.560), gm=BRAKE)            # bumper corner reflectors
    face.emit(b)

    # Glowing 3D L light-guides (always-on taillight) floating proud in the smoked lens
    x_out = 0.92
    y1, y2 = y_up + 0.030, y_sh - 0.010
    for (x0, yb, yt) in ((0.445, y1, y2 - 0.002), (0.585, y1 + 0.020, y2 - 0.003)):
        add_face_bar(b, face, "taillights", "taillight", (x0, yb), (x0 + 0.004, yt), 0.012, -0.010, 0.004)
        add_face_bar(b, face, "taillights", "taillight", (x0, yb), (x_out, yb - 0.010), 0.012, -0.010, 0.004)
    # ...continuing round the corner along the quarter-panel lens
    surface_strip(b, surf, np.linspace(Z_LAMP + 0.012, Z_TAIL, 5), [J_UPPER + 0.30] * 5, 0.014, 0.003,
                  "taillights", "taillight")


    # Diffuser fins standing in the carbon tunnel
    for x in (0.0, 0.115, 0.23, 0.335):
        zb0, zf0 = face.surface_z(x, yf + 0.004, -0.092), face.surface_z(x, yf + 0.004, -0.003)
        zb1, zf1 = face.surface_z(x, 0.432, -0.092), face.surface_z(x, 0.432, -0.006)
        fin = [(zb0, yf + 0.004), (zf0, yf + 0.004), (zf1, 0.432), (zb1, 0.432)]
        add_prism(b, "trim", "carbon", fin, x - 0.007, x + 0.007, mirror=x > 0)

    # Carbon diffuser floor blade tying the fins together
    add_face_bar(b, face, "trim", "carbon", (0.0, yf + 0.011), (0.765, yf + 0.011), 0.022, -0.092, 0.006)
    # Quad M titanium/chrome tips emerging from the recessed pockets
    tips = []
    for x in EXHAUST_XS:
        z_out = face.surface_z(x, EXHAUST_Y, 0.014)
        exhaust_tip(b, x, EXHAUST_Y, z_out - EXHAUST_LEN, z_out, 0.049, 0.049, mirror=False)
        tips.append([x, EXHAUST_Y, round(float(z_out), 4)])
    return tips


def build_interior(b: CarMeshBuilder):
    b.add_box("interior", "interior", (0.0, 0.48, 0.12), (1.32, 0.22, 1.98))
    b.add_box("interior", "interior", (0.0, 0.84, -0.58), (1.28, 0.18, 0.30), rot_xyz=(-8, 0, 0))
    for x in (-0.34, 0.34):
        b.add_box("interior", "interior", (x, 0.88, 0.18), (0.40, 0.50, 0.10), rot_xyz=(18, 0, 0), chamfer=0.025)
        b.add_box("interior", "interior", (x, 0.88, 0.96), (0.40, 0.44, 0.10), rot_xyz=(16, 0, 0), chamfer=0.025)


def build_wheels(b: CarMeshBuilder):
    wheels = {
        "wheel_fl": (-CX_F, R_W, Z_FRONT, R_W, TW_F, True),
        "wheel_fr": (CX_F, R_W, Z_FRONT, R_W, TW_F, False),
        "wheel_rl": (-CX_R, R_W, Z_REAR, R_W, TW_R, True),
        "wheel_rr": (CX_R, R_W, Z_REAR, R_W, TW_R, False),
    }
    for name, (cx, cy, cz, r, w, left) in wheels.items():
        b.add_wheel(name, cx, cy, cz, r, w, left, spoke_count=10, spoke_style="split")
    for cz in (Z_FRONT, Z_REAR):
        lip = ring(cz)[J_ROCK_IN, 0]
        x_in, x_out = X_TUB + 0.03, lip - 0.010
        for left in (True, False):
            s = -1.0 if left else 1.0
            b.add_wheel_arch_liner(s * 0.5 * (x_in + x_out), R_W, cz, RA_W - 0.008, x_out - x_in, left)
    return wheels


def _m(kd, ks, ns, ke=(0.0, 0.0, 0.0)):
    return {"Kd": kd, "Ka": tuple(round(c * 0.1, 4) for c in kd), "Ks": ks, "Ns": ns, "Ke": ke}


MATERIAL_OVERRIDES = {
    "paint": _m((0.06, 0.27, 0.20), (0.72, 0.82, 0.78), 360.0),         # Frozen Isle-of-Man Emerald
    "glass": {**_m((0.03, 0.04, 0.05), (0.22, 0.23, 0.25), 220.0), "d": 0.35},   # smoked glass, soft spec
    "rim": _m((0.76, 0.64, 0.42), (0.90, 0.84, 0.68), 380.0),           # Iconic M5 CS Gold-Bronze forged rims!
    "caliper": _m((0.88, 0.10, 0.06), (0.65, 0.65, 0.65), 240.0),       # Crimson M-Compound calipers
    "chrome": _m((0.76, 0.78, 0.82), (0.96, 0.96, 1.00), 820.0),        # Polished titanium/chrome quad tips
    "taillight": _m((0.90, 0.06, 0.04), (0.90, 0.90, 0.90), 500.0, (0.95, 0.07, 0.03)),   # always-on L guides
    "brake_light": _m((0.40, 0.02, 0.02), (0.92, 0.92, 0.92), 500.0, (0.20, 0.0, 0.0)),   # smoked lens (lit by game)
}


def build_car_m5(out_dir: Path) -> dict:
    b = CarMeshBuilder("car_m5")
    surf = build_body(b)
    build_front_fascia(b)
    build_side_details(b, surf)
    tips = build_rear_fascia(b, surf)
    build_interior(b)
    build_wheels(b)

    info = b.export(out_dir, material_overrides=MATERIAL_OVERRIDES)
    return {
        "dimensions": info["dimensions"],
        "wheels": {
            "wheel_fl": {"center": [-CX_F, R_W, Z_FRONT], "radius": R_W},
            "wheel_fr": {"center": [CX_F, R_W, Z_FRONT], "radius": R_W},
            "wheel_rl": {"center": [-CX_R, R_W, Z_REAR], "radius": R_W},
            "wheel_rr": {"center": [CX_R, R_W, Z_REAR], "radius": R_W},
        },
        "exhaust_tips": tips,
        "triangle_count": info["triangle_count"],
        "groups": info["groups"],
        "dropped_degenerate": info["dropped_degenerate"],
        "obj": info["obj"],
    }


if __name__ == "__main__":
    # Write standalone test exports to a preview dir so bundled Rush/Resources/Models & model_metadata.json stay in sync.
    # Run `python tools/generate_models.py` to update bundled assets + metadata together.
    res = build_car_m5(Path("tools/previews/single_models"))
    d = res["dimensions"]
    print(f"car_m5 (preview export) -> {res['obj']}")
    print(f"  size  W {d['width']:.3f}  H {d['height']:.3f}  L {d['length']:.3f}  min_y={d['min'][1]:.4f}")
    print(f"  triangles {res['triangle_count']}  (dropped degenerate: {res['dropped_degenerate']})")
    print(f"  exhaust tips {res['exhaust_tips']}")

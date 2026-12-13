"""Flagship player car: ``car_suv`` -- *Titan RS-Q* Super-SUV.

Inspired by the Lamborghini Urus Performante / BMW X5 M Competition / Audi RS Q8.
Built on the shared PCHIP sculpted cross-section loft + wheel-arch cutout architecture
of ``mesh_utils.py`` / ``car_hypercar.py``, plus the fascia/skin sculpting toolkit in
``sculpt_utils.py``:

* Rear fascia is one heightfield skin: proud rolled bumper, deep diffuser tunnel with carbon
  fins and floor blade, quad rounded-square tips in recessed pockets, recessed plate cove and a
  smoked full-width lamp channel with a glowing light bar and Y-signature corner lamps that wrap
  onto the quarter panels.
* Roof spoiler grows out of a carbon roof band and overhangs the steeply raked tailgate glass;
  carbon ducktail is part of the deck skin.
* Front fascia: hexagonal grille pocket with gloss-black bezel and slats, angular side intakes
  with carbon blades, Y-signature DRLs in flush smoked housings swept back over the fenders.
* Swept fastback D-pillar, louvred carbon hood vents, squared-off carbon arch flares.

SceneKit Y-up, forward = -Z, rear = +Z, tire contact patches at Y = 0.000.

Run:  python -m tools.models_gen.car_suv
"""

from __future__ import annotations

import math
from pathlib import Path

import numpy as np

from .mesh_utils import CarMeshBuilder
from .sculpt_utils import (EndFace, Surface, add_face_bar, add_prism, aero_mirror, emit_skin,
                           exhaust_tip, frame_loop, light_bar, mirror_poly, rect, rounded,
                           smoothstep, splitter, surface_strip)

# --------------------------------------------------------------------------- #
# Hard specs (5.10m L x 2.24m W x 1.65m H, commanding Super-SUV stance)
# --------------------------------------------------------------------------- #
Z_FRONT, Z_REAR = -1.50, 1.50          # wheelbase 3.00 m
R_W = 0.405                            # massive 23-inch performance wheels
CX_F, CX_R = 0.905, 0.915              # broad planted track
TW_F, TW_R = 0.32, 0.34                # wide front/rear performance tires
ARCH_GAP = 0.055                       # clean athletic SUV wheel-arch clearance
RA_W = R_W + ARCH_GAP

Z_NOSE, Z_TAIL = -2.51, 2.50
X_TUB = 0.65

EXHAUST_Y = 0.455
EXHAUST_XS = (-0.64, -0.49, 0.49, 0.64)
EXHAUST_LEN = 0.16                     # tip barrel length; outlet plane computed from the bumper

# 17-point half cross-section ring indices (bottom center -> side -> shoulder -> cabin -> roof center)
J_FLOOR_C, J_FLOOR_E, J_WALL, J_ROCK_IN = 0, 1, 2, 3
J_ROCK, J_LDOOR, J_WAIST, J_UPPER, J_SHOULDER, J_BELT = 4, 5, 6, 7, 8, 9
J_SILL_G, J_PILLAR_MID = 10, 11
J_G1, J_G2, J_ROOF_EDGE, J_ROOF_CROWN, J_TOP = 12, 13, 14, 15, 16
N_RING = 17


# --------------------------------------------------------------------------- #
# Smooth monotone interpolation (PCHIP)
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


# --------------------------------------------------------------------------- #
# Super-SUV Profile Laws (Urus Performante / X5 M muscular coupe-SUV silhouette)
# --------------------------------------------------------------------------- #
F_FLOOR = Pchip([(-2.51, 0.215), (-2.15, 0.195), (-1.20, 0.190), (1.35, 0.195),
                 (1.95, 0.225), (2.25, 0.285), (2.50, 0.365)])
F_SILL = Pchip([(-2.51, 0.225), (-2.05, 0.220), (-0.90, 0.215), (0.95, 0.220),
                (1.95, 0.265), (2.50, 0.405)])

# Broad fenders that fully cover the 23-inch tires, pinched doors, huge rear haunches
F_WIDTH = Pchip([(-2.51, 0.87), (-2.38, 0.975), (-2.12, 1.045), (-1.50, 1.085),
                 (-0.98, 1.050), (-0.20, 1.035), (0.65, 1.052), (1.15, 1.092),
                 (1.50, 1.105), (1.98, 1.080), (2.32, 1.030), (2.50, 0.950)])

# Muscular rising beltline (high hood -> sweeping shoulder -> high rear haunch)
F_BELT_Y = Pchip([(-2.51, 0.800), (-2.34, 0.900), (-1.90, 1.010), (-1.50, 1.055),
                  (-0.92, 1.090), (-0.20, 1.115), (0.60, 1.145), (1.30, 1.180),
                  (1.85, 1.195), (2.28, 1.180), (2.50, 1.145)])
F_BELT_INSET = Pchip([(-2.51, 0.08), (-1.50, 0.095), (0.00, 0.105), (1.50, 0.118), (2.50, 0.115)])

# Sculpted long hood -> raked windshield -> athletic fastback coupe-SUV roof -> carbon ducktail
F_TOP = Pchip([(-2.51, 0.875), (-2.25, 0.990), (-1.65, 1.075), (-1.04, 1.125),
               (-0.76, 1.300), (-0.42, 1.505), (-0.06, 1.625), (0.35, 1.648),
               (0.82, 1.630), (1.28, 1.578), (1.68, 1.480), (2.06, 1.320),
               (2.32, 1.205), (2.43, 1.204), (2.50, 1.222)])

# Greenhouse tumblehome width (tapers inward cleanly above the beltline)
F_ROOF_X = Pchip([(-2.51, 0.72), (-1.80, 0.84), (-1.04, 0.86), (-0.42, 0.755),
                  (0.25, 0.725), (0.95, 0.710), (1.50, 0.695), (2.05, 0.725), (2.50, 0.760)])

Z_WS0, Z_WS1 = -1.02, -0.34            # windshield
Z_SIDE0 = -0.34                        # side DLO leading edge
Z_REAR_G0, Z_REAR_G1 = 1.54, 2.24      # steeply raked coupe-SUV tailgate glass
Z_SPOILER_ROOT = 1.40                  # carbon roof band the roof spoiler grows out of
Z_LIP = 2.40                           # carbon ducktail lip
Z_LAMP = 2.30                          # Y-lamp wrap leading edge on the quarter panels
Z_VENT0, Z_VENT1 = -1.92, -1.52        # louvred hood vents
VENT_STATIONS = list(np.round(np.linspace(Z_VENT0, Z_VENT1, 9), 4))

# Swept fastback D-pillar: DLO trailing edge vs fractional ring index
_DLO_S = [J_SILL_G, J_PILLAR_MID, J_G1, J_G2, J_ROOF_EDGE]
_DLO_Z = [1.66, 1.60, 1.50, 1.38, 1.26]


def z_dlo_end(s: float) -> float:
    return float(np.interp(s, _DLO_S, _DLO_Z))


def z_headlamp_end(s: float) -> float:
    return -2.14 - 0.050 * (s - J_UPPER)


def cabin_blend(z: float) -> float:
    """0 on hood/tailgate deck, 1 across full greenhouse."""
    rise = smoothstep(-1.08, -0.68, z)
    fall = 1.0 - smoothstep(1.92, 2.34, z)
    return rise * fall


def arch_of(z: float):
    for cz in (Z_FRONT, Z_REAR):
        if abs(z - cz) < RA_W + 0.30:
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
            # Slightly squared-off athletic Urus-style superellipse wheel arch
            u = min(dz / ra, 1.0)
            arc = math.sqrt(max(1.0 - u ** 2.35, 0.0))
            return max(sill, cy + ra * arc)
    return sill


def haunch(z: float) -> float:
    """Extra outward muscle over the rear axle (the Urus' broad rear shoulders)."""
    return 0.026 * smoothstep(0.65, 1.25, z) * (1.0 - smoothstep(1.90, 2.42, z))


SIDE_TEMPLATE = [
    (0.00, 0.055),  # J_ROCK_IN
    (0.08, 0.018),  # J_ROCK (gloss lower rocker)
    (0.28, 0.042),  # J_LDOOR (sculpted door undercut crease!)
    (0.54, 0.036),  # J_WAIST (muscular mid-door)
    (0.78, 0.008),  # J_UPPER (sharp character shoulder ridge!)
    (0.92, 0.032),  # J_SHOULDER
]
HAUNCH_GAIN = (0.0, 0.0, 0.25, 0.75, 1.0, 0.85)


def ring(z: float) -> np.ndarray:
    yf, yl = F_FLOOR(z), y_low(z)
    W, ybelt = F_WIDTH(z), F_BELT_Y(z)
    a = arch_blend(z)
    flare = 1.0 - 0.80 * a
    xt = min(X_TUB, W - 0.24)
    hn = haunch(z)

    pts = [(0.0, yf), (xt, yf), (xt, yl)]

    door_scoop = 0.038 * smoothstep(-0.98, -0.62, z) * (1.0 - smoothstep(0.62, 0.98, z))
    for k, (fy, ins) in enumerate(SIDE_TEMPLATE):
        x = W - ins * flare + hn * HAUNCH_GAIN[k]
        if k == 2:
            x -= door_scoop
        elif k == 3:
            x -= 0.55 * door_scoop
        pts.append((x, yl + fy * (ybelt - yl)))

    xbelt = W - F_BELT_INSET(z) + 0.55 * hn
    pts.append((xbelt, ybelt))  # J_BELT (9)

    ytop = F_TOP(z)
    xroof = min(F_ROOF_X(z), xbelt - 0.025)
    cb = cabin_blend(z)

    if cb > 0.02:
        g_fracs = [(0.04, 0.02), (0.24, 0.25), (0.52, 0.54), (0.80, 0.80),
                   (0.97, 0.93), (0.50, 0.992), (0.00, 1.000)]
        h_fracs = [(0.92, 0.14), (0.80, 0.34), (0.65, 0.58), (0.50, 0.80),
                   (0.35, 0.94), (0.18, 0.985), (0.00, 1.000)]
        for idx, ((gt, gy), (hx, hy)) in enumerate(zip(g_fracs, h_fracs)):
            gx = (xbelt + (xroof - xbelt) * gt) if idx <= 4 else (xroof * gt)
            fx = xbelt * hx
            x = fx * (1.0 - cb) + gx * cb
            y = ybelt + (ytop - ybelt) * (hy * (1.0 - cb) + gy * cb)
            pts.append((x, y))
    else:
        # Sculpted hood power dome (raised twin creases) or rear tailgate deck
        hood_bulge = 0.022 * smoothstep(-2.35, -1.95, z) * (1.0 - smoothstep(-1.25, -0.98, z))
        h_fracs = [
            (0.92, 0.14, 0.0),
            (0.80, 0.34, 0.0),
            (0.65, 0.60, hood_bulge * 0.6),
            (0.50, 0.82, hood_bulge),
            (0.35, 0.94, hood_bulge * 0.85),
            (0.18, 0.985, hood_bulge * 0.5),
            (0.00, 1.000, hood_bulge * 0.4),
        ]
        for hx, hy, hb in h_fracs:
            pts.append((xbelt * hx, ybelt + (ytop - ybelt) * hy + hb))

    r = np.array([(x, y, z) for x, y in pts], dtype=float)
    assert len(r) == N_RING
    return r


FEATURE_Z = [
    -2.49, -2.465, -2.43, -2.39, -2.34, -2.29, -2.24, -2.19, -2.14, -2.09,   # nose + headlamp sweep
    *VENT_STATIONS,                                                   # hood louvres
    Z_WS0, -0.68, Z_WS1,
    0.26, 0.34,                                                       # B-pillar
    1.26, Z_SPOILER_ROOT, 1.50, Z_REAR_G0, 1.60, 1.66,                # swept D-pillar + spoiler root
    1.88, Z_REAR_G1, Z_LAMP, 2.36, Z_LIP, 2.45, 2.485,                # tailgate, lamps, ducktail
]


def stations() -> list[float]:
    arch = []
    for cz in (Z_FRONT, Z_REAR):
        for th in np.linspace(-math.pi / 2, math.pi / 2, 13):
            arch.append(cz + RA_W * math.sin(th))
        arch += [cz - RA_W - 0.010, cz + RA_W + 0.010]
    zs = list(np.linspace(Z_NOSE, Z_TAIL, 52))
    fixed = arch + FEATURE_Z + [Z_NOSE, Z_TAIL]

    def in_arch(z):
        return any(abs(z - cz) < RA_W + 0.05 for cz in (Z_FRONT, Z_REAR))

    out = sorted(set(round(z, 5) for z in fixed))
    for z in zs:
        if in_arch(z) or 1.22 < z < 1.70 or any(abs(z - f) < 0.035 for f in out):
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
    if j in (J_ROCK_IN, J_ROCK):
        return CARBON                       # carbon lower cladding + arch inner lip
    # Louvred carbon hood vents (alternating slot / blade between vent stations)
    if Z_VENT0 < z < Z_VENT1 and j in (J_G1, J_G2):
        k = int(np.searchsorted(VENT_STATIONS, z)) - 1
        return GRILLE if k % 2 == 0 else CARBON
    # Swept flush headlamp housing with Y-DRL blade along the fender crest
    if J_UPPER <= s <= J_SILL_G and z < z_headlamp_end(s):
        if j == J_SHOULDER and z < z_headlamp_end(s) - 0.10:
            return HEAD
        return TRIM
    # Y-taillights wrapping round onto the quarter panels
    if z > Z_LAMP and j == J_UPPER:
        return BRAKE
    if z > Z_LAMP and j == J_SHOULDER:
        return TRIM
    # Windshield
    if Z_WS0 < z < Z_WS1 and j >= J_SILL_G:
        return GLASS
    # Side DLO with swept D-pillar + gloss-black B-pillar + black shadow-line
    if Z_SIDE0 <= z < z_dlo_end(s) and J_SILL_G <= s < J_ROOF_EDGE:
        if 0.26 < z < 0.34:
            return TRIM
        return GLASS
    if j == J_BELT and -0.90 < z < z_dlo_end(J_SILL_G):
        return TRIM
    if j >= J_ROOF_EDGE and -0.10 < z < 1.15 and j == J_ROOF_CROWN:
        return GLASS                        # panoramic glass roof
    if j >= J_ROOF_EDGE and Z_SPOILER_ROOT < z < Z_REAR_G0:
        return CARBON                       # carbon roof band carrying the roof spoiler
    if j >= J_BELT and z > Z_LIP:
        return CARBON                       # carbon ducktail
    if Z_REAR_G0 < z < Z_REAR_G1 and j >= J_G1:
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
    bump = 0.036 * smoothstep(0.22, 0.38, y) * (1.0 - smoothstep(0.58, 0.78, y))
    return 0.020 + bump


HEX = mirror_poly([(0.0, 0.330), (0.355, 0.330), (0.470, 0.430), (0.445, 0.615),
                   (0.360, 0.665), (0.0, 0.665)])
INTAKE_S = rounded([(0.545, 0.255), (0.800, 0.245), (0.842, 0.330), (0.810, 0.548),
                    (0.592, 0.500), (0.525, 0.385)], iters=1)
LOWER = rect(-0.02, 0.245, 0.400, 0.302)


def build_front_fascia(b: CarMeshBuilder):
    rn = ring(Z_NOSE)
    y_belt = rn[J_BELT, 1]
    headlamp = [(0.500, 0.712), (0.640, 0.690), (1.30, 0.668), (1.30, y_belt - 0.006), (0.470, y_belt - 0.006)]
    face = EndFace(rn, Z_NOSE, -1, base_fn=nose_base, edge_round=0.16, dx=0.022, dy=0.02,
                   x_breaks=[0.355, 0.40, 0.47, 0.525, 0.70, 0.842],
                   y_breaks=[0.245, 0.302, 0.330, 0.665, y_belt - 0.006],
                   top_fade=(y_belt - 0.06, y_belt + 0.004))
    face.add(LOWER, depth=-0.050, gm=GRILLE)
    face.add(HEX, depth=-0.075, gm=GRILLE)
    face.add(INTAKE_S, depth=-0.075, gm=GRILLE)
    face.add(headlamp, depth=-0.022, gm=TRIM)
    face.add(rect(0.70, y_belt - 0.006, 1.3, 1.2), gm=TRIM)
    face.emit(b)

    # Gloss-black hexagon bezel + horizontal carbon slats
    frame_loop(b, face, HEX, "trim", "trim", w_in=0.006, w_out=0.026, proud=0.014, embed=0.02, mirror=False)
    for y in (0.385, 0.445, 0.505, 0.565, 0.620):
        xe = float(np.interp(y, [0.33, 0.43, 0.615, 0.665], [0.355, 0.47, 0.445, 0.36])) - 0.01
        add_face_bar(b, face, "trim", "carbon", (-xe, y), (xe, y), 0.014, -0.078, -0.008, mirror=False)
    # Angular side intakes: bezel + double carbon Y-blades
    frame_loop(b, face, INTAKE_S, "trim", "carbon", w_in=0.005, w_out=0.022, proud=0.010, embed=0.02)
    add_face_bar(b, face, "trim", "carbon", (0.548, 0.390), (0.830, 0.392), 0.018, -0.075, 0.002)
    add_face_bar(b, face, "trim", "carbon", (0.690, 0.392), (0.815, 0.515), 0.014, -0.075, -0.002)
    add_face_bar(b, face, "trim", "carbon", (0.690, 0.390), (0.805, 0.262), 0.014, -0.075, -0.002)

    # Y-signature LED DRLs in the smoked housing (sideways Y: stem + two diverging arms)
    yc = 0.738
    add_face_bar(b, face, "headlights", "headlight", (0.505, yc), (0.640, yc), 0.013, -0.026, -0.004)
    add_face_bar(b, face, "headlights", "headlight", (0.635, yc), (0.790, yc + 0.042), 0.013, -0.026, -0.004)
    add_face_bar(b, face, "headlights", "headlight", (0.635, yc), (0.790, yc - 0.040), 0.013, -0.026, -0.004)

    # Carbon aggressive front chin splitter with end fences
    splitter(b, 0.96, Z_NOSE - 0.082, Z_NOSE + 0.10, -2.10, 0.172, 0.204)
    return face


# --------------------------------------------------------------------------- #
# Side details
# --------------------------------------------------------------------------- #
def build_side_details(b: CarMeshBuilder, surf: Surface):
    # Squared-off carbon fender arch flares around all 4 wheels
    for cz in (Z_FRONT, Z_REAR):
        rings = []
        for th in np.linspace(-1.55, 1.55, 17):
            u = abs(math.sin(th))
            arc = math.sqrt(max(1.0 - u ** 2.35, 0.0))
            rz = cz + (RA_W + 0.015) * math.sin(th)
            ry = R_W + (RA_W + 0.015) * arc
            rx = ring(rz)[J_ROCK, 0] - 0.004
            rings.append([
                (rx - 0.045, ry - 0.008, rz),
                (rx + 0.020, ry - 0.008, rz),
                (rx + 0.024, ry + 0.040, rz),
                (rx - 0.035, ry + 0.050, rz),
            ])
        b.add_loft("trim", "carbon", rings, closed_u=True, cap_start=True, cap_end=True, mirror_x=True)

    # Gloss-black A-pillars framing the wraparound screen
    zs = np.linspace(-0.92, -0.35, 9)
    ss = np.linspace(J_SILL_G + 0.05, J_ROOF_EDGE + 0.15, 9)
    surface_strip(b, surf, zs, ss, 0.064, 0.004, "trim", "trim")

    # Sculpted aero mirrors: body-colour pod with carbon cap on a swept stalk
    root = surf.point(-0.66, J_BELT + 0.4)
    aero_mirror(b, root + np.array([-0.01, -0.005, 0.0]), (1.075, 1.165, -0.60), (1.13, 1.19, -0.585),
                0.098, 0.064, 0.21, housing=("body", "paint"), cap_gm=("trim", "carbon"))

    # Flush door handles (front & rear doors)
    for hz in (-0.12, 0.80):
        p = surf.point(hz, J_UPPER + 0.25)
        b.add_box("trim", "trim", (p[0] - 0.006, p[1], hz), (0.022, 0.028, 0.18), chamfer=0.008, mirror_x=True)

    # Carbon side-skirt blade following the rocker between the arches
    rings = []
    for z in np.linspace(-1.00, 1.00, 15):
        r = ring(z)
        xr, yl = r[J_ROCK, 0], r[J_ROCK_IN, 1]
        t = 1.0 - (abs(z) / 1.00) ** 8
        o = 0.026 * t
        rings.append([(xr - 0.070, yl - 0.004, z), (xr + o, yl - 0.012, z),
                      (xr + o * 0.7, yl + 0.034, z), (xr - 0.030, yl + 0.060, z)])
    b.add_loft("trim", "carbon", rings, closed_u=True, cap_start=True, cap_end=True, mirror_x=True)


# --------------------------------------------------------------------------- #
# Rear fascia
# --------------------------------------------------------------------------- #
def tail_base(x, y):
    """Rolled super-SUV bumper standing proud of the tailgate."""
    return 0.012 + 0.050 * (1.0 - smoothstep(0.62, 0.86, y))


def build_roof_spoiler(b: CarMeshBuilder, surf: Surface):
    """Urus-style roof spoiler growing out of the carbon roof band and overhanging the tailgate glass."""
    z_le, z_te = Z_REAR_G0 - 0.012, 1.86
    rings = []
    xs = np.linspace(-0.70, 0.70, 15)
    for x in xs:
        u = abs(x) / 0.70
        y_le = surf.deck_y(z_le, x) - 0.004
        droop = 0.050 + 0.018 * u ** 2
        th = 0.034 * (1.0 - 0.25 * u ** 4)
        rings.append([
            (x, y_le - 0.008, z_le),
            (x, y_le - droop * 0.55 - 0.004, z_le + 0.55 * (z_te - z_le)),
            (x, y_le - droop - 0.002, z_te),
            (x, y_le - droop + 0.010, z_te + 0.006),
            (x, y_le - droop * 0.45 + th, z_le + 0.40 * (z_te - z_le)),
            (x, y_le + 0.006, z_le - 0.02),
        ])
    b.add_loft("trim", "carbon", rings, closed_u=True, cap_start=True, cap_end=True)
    # Side winglets running down the D-pillars' trailing edge
    for side in (1.0,):
        x0 = 0.70 * side
        yl = surf.deck_y(z_le, x0)
        add_prism(b, "trim", "carbon", [(z_le, yl - 0.006), (z_te + 0.004, yl - 0.066), (z_te + 0.004, yl - 0.110),
                                        (z_le + 0.20, yl - 0.060)], x0 - 0.016, x0 + 0.002, mirror=True)
    # Centre high-mount stop lamp under the trailing edge
    yt = surf.deck_y(z_le, 0.0) - 0.004 - 0.050
    light_bar(b, "brake_lights", "brake_light", 0.23, yt - 0.008, z_te - 0.012, 0.012, 0.016, rx_deg=-10)


def build_rear_fascia(b: CarMeshBuilder, surf: Surface):
    rt = ring(Z_TAIL)
    yf = rt[J_FLOOR_E, 1]
    y_up, y_sh, y_belt = rt[J_UPPER, 1], rt[J_SHOULDER, 1], rt[J_BELT, 1]

    yb0, yb1 = 1.046, 1.082                        # full-width lamp channel
    lamp = [(-0.02, yb0), (0.485, yb0), (0.545, y_up - 0.004), (1.30, y_up - 0.012),
            (1.30, y_belt - 0.006), (0.545, y_belt - 0.010), (0.485, yb1), (-0.02, yb1)]
    lens = [(0.565, y_up + 0.010), (1.30, y_up + 0.002), (1.30, y_sh + 0.004), (0.565, y_belt - 0.024)]
    plate = rect(-0.02, 0.720, 0.300, 0.895)
    plate_in = rect(-0.02, 0.737, 0.280, 0.878)
    diffuser = [(-0.02, yf - 0.02), (0.84, yf - 0.02), (0.84, 0.510), (0.77, 0.565), (-0.02, 0.565)]
    pocket = rounded(rect(0.408, 0.392, 0.722, 0.520), iters=2)

    face = EndFace(rt, Z_TAIL, +1, base_fn=tail_base, edge_round=0.15, dx=0.024, dy=0.02,
                   top_fade=(y_belt - 0.05, y_belt + 0.004),
                   x_breaks=[0.28, 0.30, 0.485, 0.545, 0.565, 0.84],
                   y_breaks=[yb0, yb1, 0.565, 0.720, 0.737, 0.878, 0.895, y_up + 0.010],
                   skirt_gm=TRIM)
    face.add(diffuser, depth=-0.090, gm=TRIM)
    face.add(pocket, depth=-0.030, gm=TRIM)
    face.add(plate, depth=-0.024, gm=TRIM)
    face.add(plate_in, depth=+0.010, gm=CARBON)
    face.add(lamp, depth=-0.014, gm=TRIM)
    face.add(lens, depth=+0.005, gm=BRAKE)
    face.add(rect(0.815, 0.640, 0.885, 0.740), gm=BRAKE)            # bumper corner reflectors
    face.emit(b)

    # Glowing full-width light bar + Y-signature light guides (always-on taillight)
    ym = 0.5 * (yb0 + yb1)
    add_face_bar(b, face, "taillights", "taillight", (0.0, ym), (0.70, ym), 0.012, -0.014, 0.003)
    x_out = 0.94
    for dy, x_split in ((0.0, 0.70), (0.0, 0.80)):
        add_face_bar(b, face, "taillights", "taillight", (x_split, ym), (x_out, ym + 0.050 + dy), 0.012, -0.010, 0.004)
        add_face_bar(b, face, "taillights", "taillight", (x_split, ym), (x_out, ym - 0.050 - dy), 0.012, -0.010, 0.004)
    # ...continuing round the corner along the quarter-panel lens
    surface_strip(b, surf, np.linspace(Z_LAMP + 0.012, Z_TAIL, 5), [J_UPPER + 0.5] * 5, 0.014, 0.003,
                  "taillights", "taillight")

    # Diffuser: carbon fins + floor blade
    for x in (0.0, 0.125, 0.25, 0.365):
        zb0, zf0 = face.surface_z(x, yf + 0.004, -0.096), face.surface_z(x, yf + 0.004, -0.003)
        zb1, zf1 = face.surface_z(x, 0.556, -0.096), face.surface_z(x, 0.556, -0.006)
        add_prism(b, "trim", "carbon", [(zb0, yf + 0.004), (zf0, yf + 0.004), (zf1, 0.556), (zb1, 0.556)],
                  x - 0.008, x + 0.008, mirror=x > 0)
    add_face_bar(b, face, "trim", "carbon", (0.0, yf + 0.012), (0.845, yf + 0.012), 0.024, -0.096, 0.006)

    # Quad rounded-square dark-chrome tips in recessed pockets
    tips = []
    for x in EXHAUST_XS:
        z_out = face.surface_z(x, EXHAUST_Y, 0.014)
        exhaust_tip(b, x, EXHAUST_Y, z_out - EXHAUST_LEN, z_out, 0.060, 0.050, p=3.2, mirror=False)
        tips.append([x, EXHAUST_Y, round(float(z_out), 4)])
    return tips


def build_interior(b: CarMeshBuilder):
    b.add_box("interior", "interior", (0.0, 0.62, 0.15), (1.42, 0.26, 2.15))
    b.add_box("interior", "interior", (0.0, 1.02, -0.68), (1.38, 0.22, 0.34), rot_xyz=(-8, 0, 0))
    for x in (-0.36, 0.36):
        b.add_box("interior", "interior", (x, 1.08, 0.18), (0.44, 0.56, 0.11), rot_xyz=(16, 0, 0), chamfer=0.03)
        b.add_box("interior", "interior", (x, 1.08, 1.02), (0.44, 0.50, 0.11), rot_xyz=(14, 0, 0), chamfer=0.03)


def build_wheels(b: CarMeshBuilder):
    wheels = {
        "wheel_fl": (-CX_F, R_W, Z_FRONT, R_W, TW_F, True),
        "wheel_fr": (CX_F, R_W, Z_FRONT, R_W, TW_F, False),
        "wheel_rl": (-CX_R, R_W, Z_REAR, R_W, TW_R, True),
        "wheel_rr": (CX_R, R_W, Z_REAR, R_W, TW_R, False),
    }
    for name, (cx, cy, cz, r, w, left) in wheels.items():
        b.add_wheel(name, cx, cy, cz, r, w, left, spoke_count=10, spoke_style="five_split")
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
    "paint": _m((0.20, 0.22, 0.26), (0.72, 0.74, 0.78), 320.0),         # satin titanium graphite
    "glass": {**_m((0.03, 0.04, 0.05), (0.22, 0.23, 0.25), 220.0), "d": 0.35},   # smoked glass, soft spec
    "rim": _m((0.74, 0.76, 0.80), (0.90, 0.92, 0.95), 400.0),           # bright machined silver-titanium
    "caliper": _m((0.92, 0.08, 0.08), (0.65, 0.65, 0.65), 240.0),       # bold crimson calipers
    "chrome": _m((0.46, 0.48, 0.52), (0.92, 0.94, 0.98), 760.0),        # dark chrome quad tips
    "taillight": _m((0.90, 0.06, 0.04), (0.90, 0.90, 0.90), 500.0, (0.95, 0.07, 0.03)),   # always-on light guides
    "brake_light": _m((0.40, 0.02, 0.02), (0.92, 0.92, 0.92), 500.0, (0.20, 0.0, 0.0)),   # smoked lens (lit by game)
}


def build_car_suv(out_dir: Path) -> dict:
    b = CarMeshBuilder("car_suv")
    surf = build_body(b)
    build_front_fascia(b)
    build_side_details(b, surf)
    build_roof_spoiler(b, surf)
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
    # Write standalone test exports to a preview dir; run `python tools/generate_models.py` to update bundled assets + metadata.
    res = build_car_suv(Path("tools/previews/single_models"))
    d = res["dimensions"]
    print(f"car_suv (preview export) -> {res['obj']}")
    print(f"  size  W {d['width']:.3f}  H {d['height']:.3f}  L {d['length']:.3f}  min_y={d['min'][1]:.4f}")
    print(f"  triangles {res['triangle_count']}  (dropped degenerate: {res['dropped_degenerate']})")
    print(f"  exhaust tips {res['exhaust_tips']}")

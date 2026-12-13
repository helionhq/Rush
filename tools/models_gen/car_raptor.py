"""Flagship player truck: ``car_raptor`` -- *GOLIATH RAPTOR-X* mega Baja trophy pickup.

Inspired by the F-150 Raptor R / Hennessey VelociRaptor / Ram TRX / Baja trophy trucks.
Built on the same PCHIP cross-section loft + wheel-arch cutout architecture as ``car_suv`` /
``car_hypercar`` and the fascia/skin toolkit in ``sculpt_utils``:

* One 17-point half-ring loft carries the whole body. Its upper 7 points morph between three
  sections: sculpted power-dome hood (recessed heat-extractor troughs), upright crew-cab greenhouse,
  and an *open pickup bed* (rail caps -> inner bed walls -> bedliner floor, with rounded wheel tubs
  following the rear arch). Abrupt station steps form the cab back wall, the bed front wall and the
  inner tailgate wall, so the bed is a real recessed tub that is part of the same watertight skin.
* The underbody opens up behind the cab so the frame rails, solid rear axle, differential,
  trailing links, bypass shocks and exhaust plumbing are visible under the tall bed.
* Nose / tailgate are sculpted :class:`EndFace` heightfields (honeycomb grille pocket, C-clamp
  headlamp housings, tailgate applique, C-clamp vertical taillamps) with separate lofted steel
  prerunner bumpers, a brushed-aluminium skid plate, tow hooks and quad large-bore tips.
* Wide-body flares, rock sliders, chase rack + chase light bar, roof LED bar, leaning 37" spare.

SceneKit Y-up, forward = -Z, rear = +Z, tire contact patches at Y = 0.000.

Run:  python -m tools.models_gen.car_raptor
"""

from __future__ import annotations

import math
from pathlib import Path

import numpy as np

from .mesh_utils import CarMeshBuilder
from .sculpt_utils import (EndFace, Surface, _tri, add_face_bar, add_prism, emit_skin, exhaust_tip,
                           frame_loop, light_bar, mirror_poly, rect, rounded, smoothstep,
                           surface_strip)

# --------------------------------------------------------------------------- #
# Hard specs (5.68m L x ~2.34m W x 2.04m roof / 2.14m light bar, 37" tires)
# --------------------------------------------------------------------------- #
Z_FRONT, Z_REAR = -1.78, 1.74          # wheelbase 3.52 m
R_W = 0.475                            # 37-inch off-road tires (contact patch at Y = 0)
CX_F, CX_R = 0.96, 0.97                # broad wide-track stance
TW_F, TW_R = 0.37, 0.39                # meaty tires
ARCH_GAP = 0.15                        # lifted Baja arch clearance
RA_W = R_W + ARCH_GAP
ARCH_P = 2.6                           # squared-off truck arch (superellipse exponent)
TREAD_H = 0.012                        # MT tread block height (base tire radius = R_W - TREAD_H)

Z_NOSE, Z_TAIL = -2.84, 2.84           # overall (steel bumpers)
Z_FACE_F, Z_FACE_R = -2.74, 2.76       # sculpted fascia planes (loft ends)
X_TUB = 0.64                           # inner wheelhouse wall half-width

# greenhouse / cab
Z_COWL0, Z_WS0, Z_WS1 = -1.10, -1.02, -0.42
Z_B0, Z_B1 = 0.18, 0.26                # B-pillar
Z_DLO_END = 0.76                       # C-pillar
Z_CAB_BACK, Z_CAB_STEP, Z_BED_FRONT = 0.900, 0.905, 0.915
# bed / tailgate
Z_BED_END, Z_TG_IN = 2.700, 2.712
Y_BED = 0.92                           # bedliner floor
RAIL_H = 0.035                         # bed rail cap height above the beltline
X_TUB_IN = X_TUB - 0.04                # bed wheel-tub inner face

Z_VENT0, Z_VENT1 = -2.28, -1.84        # recessed hood heat extractors
Z_FV0, Z_FV1 = -1.12, -1.00            # fender heat-extractor vents behind the front wheels
Z_SEAMS = (-0.97, 0.22, 0.84)          # door shut lines

EXHAUST_Y = 0.455
EXHAUST_XS = (-0.66, -0.50, 0.50, 0.66)
EXHAUST_Z_OUT = 2.815

# 17-point half ring indices (bottom centre -> wheelhouse -> side -> belt -> hood/cab/bed -> centre)
J_FLOOR_C, J_FLOOR_E, J_WALL, J_ROCK_IN = 0, 1, 2, 3
J_ROCK, J_LDOOR, J_WAIST, J_UPPER, J_SHOULDER, J_BELT = 4, 5, 6, 7, 8, 9
J_SILL_G, J_PILLAR_MID, J_G1, J_G2, J_ROOF_EDGE, J_ROOF_CROWN, J_TOP = 10, 11, 12, 13, 14, 15, 16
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


def _lerp(a, b, t):
    return tuple(float(p + (q - p) * t) for p, q in zip(a, b))


# --------------------------------------------------------------------------- #
# Mega-truck profile laws
# --------------------------------------------------------------------------- #
# Underbody: flat armoured belly under the cab, opens up under the bed (frame/axle visible),
# closes again at the rear crossmember behind the axle.
F_FLOOR = Pchip([(-2.74, 0.455), (-2.45, 0.420), (-1.60, 0.400), (0.92, 0.400), (1.02, 0.800),
                 (2.42, 0.800), (2.58, 0.570), (2.76, 0.560)])
F_SILL = Pchip([(-2.74, 0.500), (-2.30, 0.505), (-1.20, 0.520), (0.92, 0.520), (1.20, 0.560),
                (2.40, 0.600), (2.76, 0.620)])

# Slab-sided wide body: fat front fenders, broad bed over the rear axle
F_WIDTH = Pchip([(-2.74, 0.990), (-2.62, 1.045), (-2.35, 1.072), (-1.78, 1.085), (-1.15, 1.075),
                 (-0.50, 1.065), (0.50, 1.065), (0.90, 1.070), (1.30, 1.085), (1.74, 1.092),
                 (2.35, 1.088), (2.76, 1.075)])

# Tall flat beltline: hood shut line -> window sills -> bed rails
F_BELT_Y = Pchip([(-2.74, 1.300), (-2.55, 1.352), (-2.00, 1.388), (-1.05, 1.428), (0.00, 1.440),
                  (0.90, 1.446), (2.00, 1.446), (2.76, 1.442)])
F_BELT_INSET = Pchip([(-2.74, 0.070), (-1.00, 0.060), (0.90, 0.060), (0.96, 0.036), (2.76, 0.036)])

# Centreline: blunt nose -> long flat hood -> upright screen -> flat crew-cab roof
F_TOP = Pchip([(-2.74, 1.380), (-2.60, 1.440), (-2.20, 1.478), (-1.50, 1.502), (-1.06, 1.512),
               (-0.95, 1.560), (-0.70, 1.735), (-0.42, 1.955), (-0.25, 2.020), (0.20, 2.040),
               (0.70, 2.036), (0.90, 2.024), (2.76, 2.0)])
F_ROOF_X = Pchip([(-1.10, 0.97), (-0.42, 0.885), (0.20, 0.875), (0.90, 0.868), (2.76, 0.868)])


def cabin_blend(z: float) -> float:
    """0 on the hood, 1 across the full greenhouse (cab ends abruptly at the cab back wall)."""
    return smoothstep(-1.08, -0.86, z)


def hood_dome(z: float) -> float:
    """Raised centre power dome along the hood."""
    return 0.058 * smoothstep(-2.72, -2.45, z) * (1.0 - smoothstep(-1.32, -1.08, z))


def vent_depth(z: float) -> float:
    """Recessed heat-extractor troughs either side of the dome."""
    return 0.032 * smoothstep(Z_VENT0 - 0.05, Z_VENT0 + 0.01, z) * (1.0 - smoothstep(Z_VENT1 - 0.01, Z_VENT1 + 0.05, z))


def arch_arc(u: float) -> float:
    return math.sqrt(max(1.0 - min(abs(u), 1.0) ** ARCH_P, 0.0))


def arch_of(z: float):
    for cz in (Z_FRONT, Z_REAR):
        if abs(z - cz) < RA_W + 0.32:
            return cz
    return None


def arch_blend(z: float) -> float:
    cz = arch_of(z)
    if cz is None:
        return 0.0
    return 1.0 - smoothstep(RA_W + 0.015, RA_W + 0.24, abs(z - cz))


def y_low(z: float) -> float:
    sill = F_SILL(z)
    cz = arch_of(z)
    if cz is not None and abs(z - cz) <= RA_W + 1e-9:
        return max(sill, R_W + RA_W * arch_arc((z - cz) / RA_W))
    return sill


def tub(z: float):
    """Rear wheel tub inside the bed: (blend 0..1, tub top height)."""
    dz = abs(z - Z_REAR)
    ra = RA_W + 0.04
    raw = R_W + ra * arch_arc(dz / ra) if dz <= ra else 0.0
    t = smoothstep(Y_BED + 0.005, Y_BED + 0.10, raw)
    return t, max(raw, Y_BED + 0.05)


# side template: (fraction of [y_low, belt], inset from body half width) -- slab truck flanks
SIDE_TEMPLATE = [
    (0.00, 0.050),   # J_ROCK_IN (tucked lower lip)
    (0.05, 0.014),   # J_ROCK
    (0.30, 0.004),   # J_LDOOR (full lower body)
    (0.52, 0.016),   # J_WAIST (subtle concave door plane)
    (0.74, 0.000),   # J_UPPER (crisp character line)
    (0.90, 0.016),   # J_SHOULDER
]


def _upper_cab(z, xbelt, ybelt):
    ytop = F_TOP(z)
    xroof = min(F_ROOF_X(z), xbelt - 0.04)
    cb = cabin_blend(z)
    dome, vent = hood_dome(z), vent_depth(z)
    g_fracs = [(0.03, 0.03), (0.30, 0.33), (0.62, 0.66), (0.90, 0.92), (1.00, 0.975), (0.55, 0.997), (0.0, 1.0)]
    h_fracs = [(0.93, 0.10), (0.80, 0.32), (0.66, 0.56), (0.52, 0.80), (0.36, 0.93), (0.18, 0.985), (0.0, 1.0)]
    dome_w = (0.0, 0.0, 0.08, 0.80, 1.0, 1.0, 1.0)
    vent_w = (0.30, 1.0, 0.25, 0.0, 0.0, 0.0, 0.0)
    out = []
    for idx, ((gt, gy), (hx, hy)) in enumerate(zip(g_fracs, h_fracs)):
        gx = (xbelt + (xroof - xbelt) * gt) if idx <= 4 else (xroof * gt)
        x = xbelt * hx * (1.0 - cb) + gx * cb
        y = ybelt + (ytop - ybelt) * (hy * (1.0 - cb) + gy * cb)
        y += (dome * dome_w[idx] - vent * vent_w[idx]) * (1.0 - cb)
        out.append((x, y))
    return out


def _upper_deck(xbelt, ybelt):
    """Flat rail-height deck (tailgate top / cab-to-bed step)."""
    yr = ybelt + RAIL_H
    return [(xbelt - 0.012, yr - 0.004), (xbelt - 0.150, yr + 0.002), (0.84, yr + 0.008),
            (0.62, yr + 0.013), (0.40, yr + 0.017), (0.20, yr + 0.019), (0.0, yr + 0.020)]


def _upper_bed(z, xbelt, ybelt):
    """Open cargo bed: rail cap -> inner wall -> (wheel tub) -> bedliner floor."""
    yr = ybelt + RAIL_H
    xr_i = xbelt - 0.150
    x_in = xr_i - 0.025
    t, y_tub = tub(z)
    return [
        (xbelt - 0.012, yr - 0.004),
        (xr_i, yr + 0.002),
        (x_in, yr - 0.045),
        (x_in, Y_BED + 0.26 + (y_tub - Y_BED - 0.26) * t),
        _lerp((x_in - 0.006, Y_BED + 0.03), (X_TUB_IN + 0.03, y_tub), t),
        _lerp((x_in - 0.045, Y_BED), (X_TUB_IN, Y_BED), t),
        (0.0, Y_BED),
    ]


def ring(z: float) -> np.ndarray:
    yf, yl = F_FLOOR(z), y_low(z)
    W, ybelt = F_WIDTH(z), F_BELT_Y(z)
    flare = 1.0 - 0.80 * arch_blend(z)
    xt = min(X_TUB, W - 0.24)
    pts = [(0.0, yf), (xt, yf), (xt, yl)]
    for fy, ins in SIDE_TEMPLATE:
        pts.append((W - ins * flare, yl + fy * (ybelt - yl)))
    xbelt = W - F_BELT_INSET(z)
    pts.append((xbelt, ybelt))
    if z <= Z_CAB_BACK + 1e-6:
        pts += _upper_cab(z, xbelt, ybelt)
    elif z <= Z_CAB_STEP + 1e-6 or z > Z_BED_END + 1e-6:
        pts += _upper_deck(xbelt, ybelt)
    else:
        pts += _upper_bed(z, xbelt, ybelt)
    r = np.array([(x, y, z) for x, y in pts], dtype=float)
    assert len(r) == N_RING
    return r


FEATURE_Z = [
    Z_FACE_F, -2.725, -2.705, -2.685, -2.66, -2.63, -2.59, -2.54,        # nose + headlamp wrap
    Z_VENT0 - 0.05, Z_VENT0, Z_VENT1, Z_VENT1 + 0.05,                   # hood heat extractors
    Z_COWL0, Z_WS0, -0.95, -0.86, -0.70, -0.55, Z_WS1, -0.34, -0.26,     # cowl + windshield + light bar
    Z_FV0, Z_FV1,                                                        # fender vents
    -0.97, Z_B0, 0.22, Z_B1, Z_DLO_END, 0.84,                            # doors / pillars
    Z_CAB_BACK, Z_CAB_STEP, Z_BED_FRONT, 0.95, 0.99, 1.03,               # cab back, bed front, floor rise
    2.42, 2.50, 2.58, 2.64, Z_BED_END, Z_TG_IN, 2.725, 2.74, Z_FACE_R,   # rear crossmember, tailgate
]


def stations() -> list[float]:
    arch = []
    for cz in (Z_FRONT, Z_REAR):
        for th in np.linspace(-math.pi / 2, math.pi / 2, 15):
            arch.append(cz + RA_W * math.sin(th))
        arch += [cz - RA_W - 0.010, cz + RA_W + 0.010]
    for sg in (-1.0, 1.0):                                       # rear tub ends
        arch += [Z_REAR + sg * (RA_W + 0.035)]

    # Always preserve authored transition stations (Z_CAB_BACK / Z_CAB_STEP / Z_BED_FRONT / tailgate steps)
    must_keep = sorted(set(round(float(z), 5) for z in (
        Z_FACE_F, Z_CAB_BACK, Z_CAB_STEP, Z_BED_FRONT, Z_BED_END, Z_TG_IN, Z_FACE_R
    )))
    fixed = list(must_keep)
    for z in sorted(set(round(float(z), 5) for z in FEATURE_Z + arch)):
        if any(abs(z - mk) <= 0.006 for mk in fixed):
            continue
        fixed.append(z)
    fixed.sort()

    def in_arch(z):
        return any(abs(z - cz) < RA_W + 0.06 for cz in (Z_FRONT, Z_REAR))

    out = list(fixed)
    for z in np.linspace(Z_FACE_F, Z_FACE_R, 46):
        if in_arch(z) or any(abs(z - f) < 0.035 for f in fixed):
            continue
        out.append(round(float(z), 5))
    out = [z for z in out if not (Z_CAB_STEP < z < Z_BED_FRONT or Z_CAB_BACK < z < Z_CAB_STEP
                                  or Z_BED_END < z < Z_TG_IN)]
    return sorted(z for z in set(out) if Z_FACE_F - 1e-9 <= z <= Z_FACE_R + 1e-9)


PAINT, TRIM, CARBON, GLASS = ("body", "paint"), ("trim", "trim"), ("trim", "carbon"), ("glass", "glass")
GRILLE, HEAD = ("grille", "grille"), ("headlights", "headlight")
TAIL, BRAKE = ("taillights", "taillight"), ("brake_lights", "brake_light")


def mat_at(z: float, s: float):
    j = int(min(max(math.floor(s), 0), N_RING - 2))
    if j < J_ROCK_IN:
        return TRIM                                   # underbody / wheelhouse
    if j == J_ROCK_IN:
        return TRIM                                   # black lower lip
    if z < -2.63 and j in (J_UPPER, J_SHOULDER):      # headlamp housings wrapping the fenders
        return HEAD if (j == J_SHOULDER and z < -2.69) else TRIM
    if z > Z_TG_IN and j in (J_LDOOR, J_WAIST, J_UPPER):   # C-clamp tail lamps wrapping the bedsides
        return BRAKE if z > 2.728 else TRIM
    if Z_CAB_BACK < z < Z_CAB_STEP:
        return PAINT                                  # cab back wall
    if Z_CAB_STEP < z < Z_BED_FRONT:
        return TRIM if j > J_BELT else PAINT          # bed front wall (bedliner)
    if z > Z_BED_FRONT:
        if j == J_BELT + 1:
            return CARBON                             # bed rail caps
        if j > J_BELT + 1:
            return TRIM if z < Z_TG_IN else CARBON    # bedliner / tailgate top cap
        return PAINT
    if Z_VENT0 < z < Z_VENT1 and j in (J_SILL_G, J_PILLAR_MID):
        return GRILLE                                 # hood heat-extractor troughs
    if Z_FV0 < z < Z_FV1 and j == J_WAIST:
        return GRILLE                                 # fender heat-extractor vents
    if j == J_LDOOR and -0.93 + 0.30 * (s - J_LDOOR) < z < 0.62 + 0.30 * (s - J_LDOOR):
        return TRIM                                   # slashed black Baja side graphic
    if Z_COWL0 < z < Z_WS0 and j >= J_SILL_G:
        return TRIM                                   # cowl panel
    if Z_WS0 < z < Z_WS1 and j >= J_SILL_G:
        return GLASS                                  # windshield
    if Z_WS1 <= z < Z_DLO_END and J_SILL_G <= j < J_G2:
        return TRIM if Z_B0 < z < Z_B1 else GLASS     # side glass + blacked-out B-pillar
    if Z_WS1 <= z < Z_DLO_END and j == J_G2:
        return TRIM                                   # window frame / drip rail
    if j == J_BELT and Z_WS0 < z < Z_DLO_END:
        return TRIM                                   # belt molding
    return PAINT


REAR_WIN_GLASS = rounded(rect(-0.60, 1.56, 0.60, 1.92), iters=2)
REAR_WIN_FRAME = rounded(rect(-0.635, 1.53, 0.635, 1.95), iters=2)


def _emit_cab_back_wall(b: CarMeshBuilder, r_back: np.ndarray, r_step: np.ndarray):
    """Painted cab-back bulkhead between Z_CAB_BACK and Z_CAB_STEP with a true rear-window opening."""
    outer = list(r_step[J_TOP:J_BELT - 1:-1]) + list(r_back[J_BELT:J_TOP + 1])
    y_belt = float(r_step[J_BELT, 1])
    y_roof = float(r_back[J_TOP, 1])

    def wall_z(y: float) -> float:
        t = min(max((y_roof - y) / max(y_roof - y_belt, 1e-6), 0.0), 1.0)
        return Z_CAB_BACK + (Z_CAB_STEP - Z_CAB_BACK) * t

    right_win = [(float(x), float(y)) for x, y in REAR_WIN_GLASS if x > 1e-4]
    inner_xy = [(0.0, 1.56)] + right_win + [(0.0, 1.92)]
    inner = [np.array([x, y, wall_z(y)], dtype=float) for x, y in inner_xy]

    cy = 1.74
    ang_o = [math.atan2(p[1] - cy, p[0]) for p in outer]
    ang_i = [math.atan2(p[1] - cy, p[0]) for p in inner]

    def emit_pos_z(p0, p1, p2):
        n = np.cross(p1 - p0, p2 - p0)
        if n[2] < 0.0:
            p1, p2 = p2, p1
        _tri(b, "body", "paint", p0, p1, p2)

    io, ii = 0, 0
    no, ni = len(outer) - 1, len(inner) - 1
    while io < no or ii < ni:
        if ii == ni or (io < no and ang_o[io + 1] <= ang_i[ii + 1]):
            emit_pos_z(outer[io], outer[io + 1], inner[ii])
            io += 1
        else:
            emit_pos_z(outer[io], inner[ii + 1], inner[ii])
            ii += 1


def build_body(b: CarMeshBuilder) -> Surface:
    zs = np.array(stations())
    R = np.stack([ring(z) for z in zs])
    # Emit the full loft, replacing the cab-back upper panel (Z_CAB_BACK -> Z_CAB_STEP, j >= J_BELT)
    # with an explicitly cutout painted wall so the rear window opens directly into the cabin.
    for i in range(len(zs) - 1):
        z0, z1 = zs[i], zs[i + 1]
        is_cab_back = (abs(z0 - Z_CAB_BACK) < 1e-5 and abs(z1 - Z_CAB_STEP) < 1e-5)
        if is_cab_back:
            emit_skin(b, zs[i:i + 2], R[i:i + 2, :J_BELT + 1], mat_at)
            _emit_cab_back_wall(b, R[i], R[i + 1])
        else:
            emit_skin(b, zs[i:i + 2], R[i:i + 2], mat_at)
    return Surface(zs, R)


# --------------------------------------------------------------------------- #
# Generic lofted helpers
# --------------------------------------------------------------------------- #
def _chaikin_open(pts, iters):
    p = np.asarray(pts, dtype=float)
    for _ in range(iters):
        q = [p[0]]
        for i in range(len(p) - 1):
            a, c = p[i], p[i + 1]
            q += [0.75 * a + 0.25 * c, 0.25 * a + 0.75 * c]
        q.append(p[-1])
        p = np.array(q)
    return p


def tube_path(b, group, mat, pts, r, segs=12, smooth=2, mirror=False):
    """Round steel tube swept along a polyline with radiused bends (parallel-transport frames)."""
    P = _chaikin_open(pts, smooth)
    keep = [P[0]]
    for p in P[1:]:
        if np.linalg.norm(p - keep[-1]) > 2e-3:
            keep.append(p)
    P = np.array(keep)
    n = len(P)
    T = []
    for i in range(n):
        t = P[min(i + 1, n - 1)] - P[max(i - 1, 0)]
        T.append(t / np.linalg.norm(t))
    ref = np.array([0.0, 1.0, 0.0]) if abs(T[0][1]) < 0.9 else np.array([1.0, 0.0, 0.0])
    N = np.cross(T[0], ref)
    N /= np.linalg.norm(N)
    ang = np.linspace(0.0, 2.0 * math.pi, segs, endpoint=False)
    rings = []
    for i in range(n):
        N = N - (N @ T[i]) * T[i]
        N /= np.linalg.norm(N)
        B = np.cross(T[i], N)
        rings.append([P[i] + r * (math.cos(a) * N + math.sin(a) * B) for a in ang])
    b.add_loft(group, mat, rings, closed_u=True, cap_start=True, cap_end=True, mirror_x=mirror)


def _rx(deg):
    c, s = math.cos(math.radians(deg)), math.sin(math.radians(deg))
    return np.array([[1.0, 0.0, 0.0], [0.0, c, -s], [0.0, s, c]])


def _ry(deg):
    c, s = math.cos(math.radians(deg)), math.sin(math.radians(deg))
    return np.array([[c, 0.0, s], [0.0, 1.0, 0.0], [-s, 0.0, c]])


_BOX_FACES = ((0, 3, 2, 1), (4, 5, 6, 7), (0, 1, 5, 4), (2, 3, 7, 6), (1, 2, 6, 5), (0, 4, 7, 3))


def box12(b, group, mat, center, size, R=None):
    """Lean 12-triangle box (outward winding), optionally rotated by matrix R."""
    hx, hy, hz = (0.5 * float(v) for v in size)
    loc = np.array([(-hx, -hy, -hz), (hx, -hy, -hz), (hx, hy, -hz), (-hx, hy, -hz),
                    (-hx, -hy, hz), (hx, -hy, hz), (hx, hy, hz), (-hx, hy, hz)])
    P = (loc @ R.T if R is not None else loc) + np.asarray(center, dtype=float)
    c = P.mean(axis=0)
    for f in _BOX_FACES:
        q = [P[k] for k in f]
        if np.cross(q[1] - q[0], q[2] - q[0]) @ (q[0] - c) < 0:
            q = q[::-1]
        b.add_quad(group, mat, *q)


def helix_spring(b, bottom, top, r_coil, r_wire, turns, mirror=True):
    bottom, top = np.asarray(bottom, float), np.asarray(top, float)
    a = top - bottom
    L = np.linalg.norm(a)
    a /= L
    ref = np.array([1.0, 0.0, 0.0]) if abs(a[0]) < 0.9 else np.array([0.0, 0.0, 1.0])
    u = np.cross(a, ref)
    u /= np.linalg.norm(u)
    w = np.cross(a, u)
    ts = np.linspace(0.10, 0.90, int(turns * 7) + 1)
    pts = [bottom + a * L * t + r_coil * (math.cos(2 * math.pi * turns * t) * u + math.sin(2 * math.pi * turns * t) * w)
           for t in ts]
    tube_path(b, "trim", "caliper", pts, r_wire, segs=5, smooth=0, mirror=mirror)


def face_strip(b, face, group, mat, pts, width, z_lo, z_hi, cap=True, mirror=False):
    """Mitred bar following an (x, y) polyline on a fascia (one loft per polyline: cheap mesh lattices)."""
    P = np.asarray(pts, dtype=float)
    n = len(P)
    rings = []
    for i in range(n):
        t = P[min(i + 1, n - 1)] - P[max(i - 1, 0)]
        t /= np.linalg.norm(t)
        nrm = np.array([-t[1], t[0]])
        scale = 1.0
        if 0 < i < n - 1:
            t0 = (P[i] - P[i - 1]) / np.linalg.norm(P[i] - P[i - 1])
            scale = 1.0 / max(abs(np.array([-t0[1], t0[0]]) @ nrm), 0.5)
        q0, q1 = P[i] - nrm * 0.5 * width * scale, P[i] + nrm * 0.5 * width * scale
        rings.append([(q0[0], q0[1], face.surface_z(q0[0], q0[1], z_lo)), (q1[0], q1[1], face.surface_z(q1[0], q1[1], z_lo)),
                      (q1[0], q1[1], face.surface_z(q1[0], q1[1], z_hi)), (q0[0], q0[1], face.surface_z(q0[0], q0[1], z_hi))])
    b.add_loft(group, mat, rings, closed_u=True, cap_start=cap, cap_end=cap, mirror_x=mirror)


def surface_slats(b, surf: Surface, zs, s0, s1, group="trim", mat="carbon", height=0.016, chord=0.030,
                  sink=0.004, n=4):
    """Transverse louvre blades hugging the skin between ring indices s0..s1 (mirrored)."""
    for z in zs:
        rings = []
        for s in np.linspace(s0, s1, n):
            p = surf.point(z, s)
            up = surf.normal(z, s)
            up /= max(np.linalg.norm(up), 1e-9)
            fwd = np.array([0.0, 0.0, -1.0])
            p = p - up * sink
            rings.append([p + fwd * chord * 0.5, p - fwd * chord * 0.5,
                          p - fwd * chord * 0.75 + up * height, p + fwd * chord * 0.15 + up * height * 1.05])
        b.add_loft(group, mat, rings, closed_u=True, cap_start=True, cap_end=True, mirror_x=True)


def section_sweep(b, group, mat, sec_fy, xs, z_back_fn, depth_dir, scale_fn=None, bow_fn=None):
    """Sweep an (f, y) section across x; f is measured from z_back(x) along depth_dir (+1 = +Z)."""
    rings = []
    fmax = max(f for f, _ in sec_fy)
    for x in xs:
        sc = scale_fn(abs(x)) if scale_fn else 1.0
        bow = bow_fn(abs(x)) if bow_fn else 0.0
        zb = z_back_fn(abs(x))
        rings.append([(x, y, zb + depth_dir * (f * sc + bow * f / fmax)) for f, y in sec_fy])
    b.add_loft(group, mat, rings, closed_u=True, cap_start=True, cap_end=True)


# --------------------------------------------------------------------------- #
# Front fascia: honeycomb grille, C-clamp lamps, Raptor markers, prerunner bumper, skid plate
# --------------------------------------------------------------------------- #
def nose_base(x, y):
    return 0.012 + 0.020 * smoothstep(0.86, 0.98, y) * (1.0 - smoothstep(1.24, 1.33, y))


GRILLE_HALF = [(0.0, 0.845), (0.55, 0.845), (0.612, 0.905), (0.612, 1.205), (0.565, 1.272), (0.0, 1.272)]
GRILLE_POLY = rounded(mirror_poly(GRILLE_HALF), iters=1)


def _honeycomb(x_half, y0, y1, s):
    """Pointy-top hexagon lattice in [-x_half, x_half] x [y0, y1] as (zigzag polylines, vertical struts)."""
    w = math.sqrt(3.0) * s
    hw = 0.5 * w
    imax = int(x_half / hw)
    zigzags, struts = [], []
    r = 0
    while True:
        cy = y0 + 0.5 * s + r * 1.5 * s           # row r hexagon centres
        if cy - 0.5 * s > y1:
            break
        lo, hi = cy + 0.5 * s, cy + s               # zigzag above row r
        if hi <= y1:
            zigzags.append([(i * hw, hi if (i + r) % 2 == 0 else lo) for i in range(-imax, imax + 1)])
        if cy + 0.5 * s <= y1:
            for i in range(-imax, imax + 1):
                if (i + r) % 2 == 1:
                    struts.append(((i * hw, cy - 0.5 * s), (i * hw, cy + 0.5 * s)))
        r += 1
    return zigzags, struts


def build_front_fascia(b: CarMeshBuilder):
    rn = ring(Z_FACE_F)
    y_belt = rn[J_BELT, 1]
    face = EndFace(rn, Z_FACE_F, -1, base_fn=nose_base, edge_round=0.10, dx=0.065, dy=0.06,
                   x_breaks=[0.55, 0.612, 0.636, 0.66],
                   y_breaks=[0.845, 0.905, 1.00, 1.205, 1.272, 1.285],
                   top_fade=(y_belt - 0.05, y_belt + 0.004))
    xe = lambda y: float(face.edge_x(y)) - 0.012
    head = [(0.636, 1.000), (1.30, 1.000), (1.30, 1.272), (0.66, 1.285), (0.636, 1.262)]
    face.add(rect(-0.02, 0.40, 1.30, 0.845), gm=TRIM)                  # lower valance behind the bumper
    face.add(GRILLE_POLY, depth=-0.075, gm=GRILLE)
    face.add(head, depth=-0.030, gm=TRIM)
    face.emit(b)
    # Close the lower-corner J_FLOOR_E -> J_WALL -> J_ROCK_IN triangle skipped by EndFace's outline
    _tri(b, "trim", "trim", rn[J_FLOOR_E], rn[J_WALL], rn[J_ROCK_IN])

    # Gloss-black bezels
    frame_loop(b, face, GRILLE_POLY, "trim", "trim", w_in=0.006, w_out=0.030, proud=0.018, embed=0.02, mirror=False)
    head_frame = [(0.636, 1.000), (xe(1.0), 1.000), (xe(1.27), 1.272), (0.66, 1.285), (0.636, 1.262)]
    frame_loop(b, face, head_frame, "trim", "carbon", w_in=0.004, w_out=0.014, proud=0.010, embed=0.02)

    # Honeycomb mesh behind a chunky body-colour horizontal bar
    zigzags, struts = _honeycomb(0.590, 0.850, 1.268, 0.057)
    for zz in zigzags:
        face_strip(b, face, "grille", "carbon", zz, 0.010, -0.076, -0.034)
    for p, q in struts:
        face_strip(b, face, "grille", "carbon", [p, q], 0.010, -0.076, -0.034, cap=False)
    face_strip(b, face, "body", "paint", [(x, 1.072) for x in np.linspace(-0.60, 0.60, 5)], 0.082, -0.076, 0.016)

    # Three Raptor marker lamps in the upper grille
    for x in (-0.115, 0.0, 0.115):
        z = face.surface_z(x, 1.218, -0.026)
        box12(b, "headlights", "headlight", (x, 1.218, z), (0.058, 0.022, 0.026))

    # Projector reflectors: alloy bowls with a bright LED core, framed by the C-clamp DRL
    for xc, r in ((0.736, 0.050), (0.858, 0.042)):
        z0, z1 = face.surface_z(xc, 1.136, -0.030), face.surface_z(xc, 1.136, -0.012)
        b.add_cylinder("trim", "chrome", (xc, 1.136, z0), (xc, 1.136, z1), r, r * 0.92, segs=12, mirror_x=True)
        b.add_cylinder("headlights", "headlight", (xc, 1.136, z1), (xc, 1.136, z1 - 0.004), r * 0.42, r * 0.40,
                       segs=8, mirror_x=True)
    zl, zh = -0.030, -0.004
    xo = xe(1.14) - 0.030
    add_face_bar(b, face, "headlights", "headlight", (0.668, 1.250), (xo, 1.250), 0.016, zl, zh)
    add_face_bar(b, face, "headlights", "headlight", (xo, 1.258), (xo, 1.018), 0.016, zl, zh)
    add_face_bar(b, face, "headlights", "headlight", (xo, 1.026), (0.690, 1.026), 0.016, zl, zh)

    build_front_bumper(b)
    return face


def _fb_zback(u):
    return Z_FACE_F + 0.032 + 0.55 * max(0.0, u - 0.80)


def _fb_scale(u):
    return 1.0 - 0.30 * smoothstep(0.80, 1.02, u)


def _fb_bow(u):
    return 0.012 * (1.0 - (u / 1.02) ** 2)


FB_SEC = [(0.0, 0.885), (0.088, 0.885), (0.106, 0.868), (0.106, 0.705), (0.082, 0.612),
          (0.040, 0.540), (0.0, 0.540)]


def fb_front_z(x, f=0.106):
    u = abs(x)
    return _fb_zback(u) - (f * _fb_scale(u) + _fb_bow(u) * f / 0.106)


def build_front_bumper(b: CarMeshBuilder):
    """Heavy steel prerunner bumper with wrap-around ends, fog LEDs, tow hooks and alloy skid plate."""
    section_sweep(b, "trim", "trim", FB_SEC, np.linspace(-1.02, 1.02, 35), _fb_zback, -1.0, _fb_scale, _fb_bow)
    # carbon top tray insert
    box12(b, "trim", "carbon", (0.0, 0.888, fb_front_z(0.0, 0.05)), (1.30, 0.008, 0.07))
    # centre intake slot: honeycomb-dark opening in a carbon surround with two steel uprights
    zc = fb_front_z(0.0) - 0.002
    box12(b, "trim", "carbon", (0.0, 0.700, zc), (0.84, 0.110, 0.012))
    box12(b, "grille", "grille", (0.0, 0.700, zc - 0.004), (0.78, 0.074, 0.010))
    for x in (-0.20, 0.20):
        box12(b, "trim", "trim", (x, 0.700, zc - 0.008), (0.030, 0.090, 0.012))
    # LED fog pods
    for sg in (-1.0, 1.0):
        z = fb_front_z(0.70) - 0.004
        box12(b, "trim", "carbon", (sg * 0.70, 0.790, z + 0.002), (0.20, 0.052, 0.010))
        box12(b, "headlights", "headlight", (sg * 0.70, 0.790, z - 0.002), (0.17, 0.032, 0.008))
    # orange tow hooks (forward-facing D loops)
    for xc in (0.44,):
        f = 0.072
        zc = fb_front_z(xc, f) + 0.012
        b.add_tube_ring("trim", "caliper", (xc, 0.590, zc), (1.0, 0.0, 0.0), 0.046, 0.028, 0.026, segs=14, mirror_x=True)
        b.add_box("trim", "trim", (xc, 0.590, zc + 0.03), (0.07, 0.06, 0.04), mirror_x=True)
    # brushed alloy skid plate sweeping back under the nose
    plate = [(-2.785, 0.532), (-2.350, 0.398), (-2.330, 0.420), (-2.745, 0.556)]
    add_prism(b, "trim", "chrome", plate, -0.62, 0.62)
    for x in (-0.40, 0.0, 0.40):                                 # bolt-on ribs
        add_prism(b, "trim", "chrome", [(-2.74, 0.548), (-2.42, 0.448), (-2.42, 0.430), (-2.75, 0.530)],
                  x - 0.018, x + 0.018)
    # skid side cheeks
    add_prism(b, "trim", "carbon", [(-2.70, 0.545), (-2.40, 0.425), (-2.38, 0.47), (-2.66, 0.575)], 0.60, 0.64, mirror=True)


# --------------------------------------------------------------------------- #
# Hood, flares, sides
# --------------------------------------------------------------------------- #
def build_hood_details(b: CarMeshBuilder, surf: Surface):
    # carbon heat-extractor blades inside the recessed troughs
    surface_slats(b, surf, np.linspace(Z_VENT0 + 0.04, Z_VENT1 - 0.04, 7), J_SILL_G + 0.15, J_G1 - 0.15,
                  height=0.020, chord=0.034, sink=0.006)
    # raised power-dome edge creases (carbon pinstripe accents)
    zs = np.linspace(-2.55, -1.20, 7)
    surface_strip(b, surf, zs, [J_G1 + 0.55] * len(zs), 0.012, 0.0015, "trim", "carbon", thick=0.003)
    # cowl / wiper hint
    for x in (-0.30, 0.30):
        p = surf.point(Z_WS0 + 0.02, J_ROOF_CROWN)
        b.add_box("trim", "trim", (x, p[1] + 0.004, Z_WS0 + 0.03), (0.52, 0.012, 0.018), rot_xyz=(-30, 0, 0))


def build_flares(b: CarMeshBuilder):
    """Massive wide-body carbon flares tracing every arch from rocker to rocker."""
    for cz, cx, tw in ((Z_FRONT, CX_F, TW_F), (Z_REAR, CX_R, TW_R)):
        x_out = cx + 0.5 * tw + 0.009
        path = []
        for phi in np.linspace(-math.pi / 2, math.pi / 2, 27):
            u = math.sin(phi)
            z = cz + RA_W * u
            y = max(F_SILL(z), R_W + RA_W * arch_arc(u))
            if not path or math.hypot(z - path[-1][0], y - path[-1][1]) > 0.004:
                path.append((z, y))
        path = np.array(path)
        rings = []
        for i, (z, y) in enumerate(path):
            t = path[min(i + 1, len(path) - 1)] - path[max(i - 1, 0)]
            t /= np.linalg.norm(t)
            nz, ny = -t[1], t[0]
            xb = F_WIDTH(z) - 0.010
            sec = [(-0.006, xb - 0.035), (-0.006, x_out), (0.052, x_out + 0.003),
                   (0.108, xb + 0.038), (0.128, xb - 0.025)]
            rings.append([(x, y + r * ny, z + r * nz) for r, x in sec])
        b.add_loft("trim", "carbon", rings, closed_u=True, cap_start=True, cap_end=True, mirror_x=True)


def build_side_details(b: CarMeshBuilder, surf: Surface):
    # Gloss-black A-pillars framing the upright screen
    zs = np.linspace(Z_WS0 + 0.02, Z_WS1 + 0.01, 9)
    ss = np.linspace(J_SILL_G + 0.05, J_ROOF_EDGE + 0.10, 9)
    surface_strip(b, surf, zs, ss, 0.070, 0.004, "trim", "trim")

    # Door shut lines
    for zc in Z_SEAMS:
        ss = np.linspace(J_ROCK + 0.15, J_BELT - 0.05, 4)
        surface_strip(b, surf, [zc] * len(ss), ss, 0.006, 0.0012, "trim", "trim", thick=0.002)

    # Door handles (just under the character line)
    for hz in (0.05, 0.68):
        p = surf.point(hz, J_UPPER - 0.30)
        for sg in (-1.0, 1.0):
            box12(b, "trim", "trim", (sg * (p[0] + 0.004), p[1], hz), (0.026, 0.034, 0.20))

    # Fender heat-extractor vent blades
    for k in range(3):
        s = J_WAIST + 0.22 + 0.28 * k
        surface_strip(b, surf, np.linspace(Z_FV0 + 0.008, Z_FV1 - 0.008, 4), [s] * 4, 0.022, 0.006,
                      "trim", "carbon", thick=0.004)

    # Chunky squared truck mirrors on dual-arm stalks
    hc = np.array([1.095, 1.605, -0.80])
    b.add_box("trim", "carbon", tuple(hc), (0.13, 0.25, 0.10), chamfer=0.022, mirror_x=True)
    b.add_box("taillights", "taillight", tuple(hc + [0.064, -0.08, -0.01]), (0.006, 0.05, 0.05), mirror_x=True)
    b.add_box("trim", "chrome", tuple(hc + [0.0, 0.0, 0.050]), (0.104, 0.215, 0.006), chamfer=0.002, mirror_x=True)
    sail = np.array([1.00, 1.47, -0.90])
    b.add_box("trim", "trim", tuple(sail), (0.06, 0.06, 0.12), chamfer=0.012, mirror_x=True)
    b.add_cylinder("trim", "trim", sail + [0.0, 0.01, 0.02], hc + [-0.05, -0.09, 0.0], 0.016, 0.014, segs=8, mirror_x=True)
    b.add_cylinder("trim", "trim", sail + [0.0, 0.02, -0.03], hc + [-0.05, 0.08, -0.01], 0.015, 0.013, segs=8, mirror_x=True)

    # Rock sliders: round steel tube + flat step plate between the arches
    zf, zr = Z_FRONT + RA_W + 0.14, Z_REAR - RA_W - 0.14
    y = 0.535
    tube_path(b, "trim", "carbon", [(1.00, y, zf - 0.02), (1.105, y, zf + 0.09), (1.105, y, zr - 0.09), (1.00, y, zr + 0.02)],
              0.034, segs=10, smooth=1, mirror=True)
    for sg in (-1.0, 1.0):
        box12(b, "trim", "trim", (sg * 1.055, 0.578, 0.5 * (zf + zr)), (0.115, 0.016, zr - zf - 0.10))
    for zc in np.linspace(zf + 0.20, zr - 0.20, 4):
        box12(b, "trim", "trim", (1.03, 0.52, zc), (0.10, 0.05, 0.05))                       # mount gussets
        box12(b, "trim", "trim", (-1.03, 0.52, zc), (0.10, 0.05, 0.05))
    for zc in np.linspace(zf + 0.15, zr - 0.15, 7):
        for sg in (-1.0, 1.0):
            box12(b, "trim", "carbon", (sg * 1.06, 0.590, zc), (0.09, 0.008, 0.10))                   # grip pads


def build_roof_details(b: CarMeshBuilder, surf: Surface):
    """Low-profile off-road LED light bar on the roof front + cab high-mount stop lamp."""
    zc = -0.335
    yr = surf.deck_y(zc, 0.55, j0=J_BELT)
    yc = yr + 0.104
    b.add_box("trim", "trim", (0.0, yc, zc), (1.30, 0.074, 0.070), chamfer=0.014)
    b.add_box("headlights", "headlight", (0.0, yc, zc - 0.034), (1.20, 0.044, 0.010), chamfer=0.003)
    for x in np.linspace(-0.55, 0.55, 12):
        box12(b, "trim", "trim", (x, yc, zc - 0.040), (0.008, 0.050, 0.006))
    for x in (-0.52, 0.52):
        yb = surf.deck_y(zc, abs(x), j0=J_BELT)
        box12(b, "trim", "carbon", (x, 0.5 * (yb + yc), zc + 0.01), (0.05, yc - yb + 0.02, 0.06))
    # cab back: high-mount stop lamp + rear glass with hollow perimeter trim ring & sliding-window split
    yt = F_TOP(Z_CAB_BACK) - 0.040
    light_bar(b, "brake_lights", "brake_light", 0.18, yt, Z_CAB_STEP + 0.006, 0.024, 0.014, n=9)
    zg = 0.5 * (Z_CAB_BACK + Z_CAB_STEP)
    b.add_loft("glass", "glass",
               [[(x, y, zg - 0.003) for x, y in REAR_WIN_GLASS], [(x, y, zg + 0.006) for x, y in REAR_WIN_GLASS]],
               closed_u=True, cap_start=True, cap_end=True)
    ring_sections = [
        [(xi, yi, zg - 0.004), (xo, yo, zg - 0.004), (xo, yo, zg + 0.009), (xi, yi, zg + 0.009)]
        for (xi, yi), (xo, yo) in zip(REAR_WIN_GLASS, REAR_WIN_FRAME)
    ]
    ring_sections.append(ring_sections[0])
    b.add_loft("trim", "trim", ring_sections, closed_u=True)
    for x in (-0.20, 0.20):
        b.add_box("trim", "trim", (x, 1.74, zg + 0.010), (0.022, 0.36, 0.008))


# --------------------------------------------------------------------------- #
# Bed: chase rack, chase lights, leaning spare, ribs
# --------------------------------------------------------------------------- #
def build_bed(b: CarMeshBuilder, surf: Surface):
    yr = F_BELT_Y(1.1) + RAIL_H
    xr = F_WIDTH(1.1) - F_BELT_INSET(1.1) - 0.08
    z0 = 1.06
    # bedliner ribs
    for x in (0.12, 0.32, 0.50):
        for sg in (-1.0, 1.0):
            box12(b, "trim", "carbon", (sg * x, Y_BED + 0.006, 0.5 * (Z_BED_FRONT + Z_BED_END)),
                  (0.040, 0.016, Z_BED_END - Z_BED_FRONT - 0.10))
    # front bed-wall bulkhead cap
    b.add_box("trim", "carbon", (0.0, yr + 0.010, Z_BED_FRONT + 0.010), (2 * xr - 0.02, 0.022, 0.04), chamfer=0.006)

    # Baja chase rack hoop
    hoop = [(-xr, yr - 0.02, z0 + 0.04), (-xr + 0.02, 1.80, z0 + 0.02), (-0.80, 2.01, z0), (0.80, 2.01, z0),
            (xr - 0.02, 1.80, z0 + 0.02), (xr, yr - 0.02, z0 + 0.04)]
    tube_path(b, "trim", "carbon", hoop, 0.036, segs=10, smooth=2)
    # rearward-tapering braces along the bed rails
    tube_path(b, "trim", "carbon", [(0.84, 1.95, z0 + 0.01), (0.92, 1.70, 1.50), (xr, yr - 0.02, 2.06)], 0.030,
              segs=10, smooth=2, mirror=True)
    tube_path(b, "trim", "carbon", [(xr - 0.01, 1.72, z0 + 0.03), (0.925, 1.64, 1.58)], 0.024, segs=8, smooth=0,
              mirror=True)
    # lower cross tube
    tube_path(b, "trim", "carbon", [(-xr + 0.03, 1.74, z0 + 0.03), (xr - 0.03, 1.74, z0 + 0.03)], 0.026, segs=10, smooth=0)
    # rail feet
    for zf in (z0 + 0.04, 2.06):
        b.add_box("trim", "trim", (xr, yr + 0.004, zf), (0.10, 0.02, 0.12), mirror_x=True)
    # chase light housing on the hoop top: stop strip + amber/red chase pods (all rear-facing)
    b.add_box("trim", "trim", (0.0, 2.01, z0 + 0.045), (0.96, 0.060, 0.040), chamfer=0.010)
    light_bar(b, "brake_lights", "brake_light", 0.44, 2.01, z0 + 0.067, 0.030, 0.008, n=9)
    for x in (-0.64, 0.64):
        b.add_cylinder("trim", "trim", (x, 2.01, z0 + 0.02), (x, 2.01, z0 + 0.085), 0.050, 0.052, segs=16)
        b.add_cylinder("taillights", "taillight", (x, 2.01, z0 + 0.084), (x, 2.01, z0 + 0.092), 0.040, 0.038, segs=16)
    build_spare(b, center=(0.0, 1.44, 1.45), tilt_deg=-20.0)


def add_tread(b, group, C, is_left, width, r_out, n=16):
    """Staggered mud-terrain lugs; flat outer faces at r_out so the bottom lug rests exactly on Y = 0.
    Lugs reach down over the shoulders to read as aggressive sidewall biters."""
    C = np.asarray(C, dtype=float)
    hw = 0.5 * width
    s = -1.0 if is_left else 1.0
    pitch = 2.0 * math.pi / n
    h = 0.070
    for a0, a1, off in ((-0.985, -0.05, 0.0), (0.05, 0.985, 0.5)):
        ac = 0.5 * (a0 + a1) * hw
        for k in range(n):
            th = (k + off) * pitch
            rc = r_out - 0.5 * h
            p = C + np.array([s * ac, math.cos(th) * rc, math.sin(th) * rc])
            box12(b, group, "tire", p, ((a1 - a0) * hw, h, 0.078), R=_rx(math.degrees(th)))


def add_beadlock(b, group, C, is_left, radius, width, bolts=8, segs=28):
    C = np.asarray(C, dtype=float)
    s = -1.0 if is_left else 1.0
    ax = np.array([s, 0.0, 0.0])
    hw = 0.5 * width
    rim_r = radius * 0.70
    b.add_tube_ring(group, "trim", C + ax * hw * 0.915, ax, rim_r * 1.10, rim_r * 0.965, hw * 0.15, segs=segs)
    for k in range(bolts):
        th = 2.0 * math.pi * (k + 0.5) / bolts
        p = C + np.array([0.0, math.cos(th), math.sin(th)]) * rim_r * 1.035
        b.add_cylinder(group, "chrome", p + ax * hw * 0.975, p + ax * hw * 1.01, 0.0085, 0.0075, segs=5)


def build_spare(b: CarMeshBuilder, center, tilt_deg):
    """Full-size 37" spare leaning against the chase rack, wheel face towards the chase cam."""
    tb = CarMeshBuilder("spare_tmp")
    r0 = R_W - TREAD_H
    tb.add_wheel("spare", 0.0, 0.0, 0.0, r0, TW_R, False, spoke_count=6, spoke_style="simple", detail="traffic")
    add_tread(tb, "spare", (0.0, 0.0, 0.0), False, TW_R, R_W, n=12)
    add_beadlock(tb, "spare", (0.0, 0.0, 0.0), False, r0, TW_R, bolts=0, segs=20)
    M = _rx(tilt_deg) @ _ry(-90.0)                       # wheel axis +X -> +Z (rear), top leans forward
    C = np.asarray(center, dtype=float)
    for g, mats in tb._groups.items():
        if g.startswith("caliper"):
            continue
        for m, tris in mats.items():
            if m == "rotor":
                continue
            for tri in tris:
                p = tri @ M.T + C
                b.add_triangle("spare", m, p[0], p[1], p[2])
    # hub cover where the brake hardware would be + floor cradle
    hub = C + M @ np.array([-0.06, 0.0, 0.0])
    b.add_cylinder("spare", "trim", hub, C + M @ np.array([0.10, 0.0, 0.0]), 0.12, 0.10, segs=10)
    box12(b, "trim", "trim", (0.0, Y_BED + 0.02, C[2] + 0.20), (0.50, 0.04, 0.08))


# --------------------------------------------------------------------------- #
# Rear: tailgate, C-clamp lamps, stepped bumper, hitch, tow hooks, quad tips
# --------------------------------------------------------------------------- #
TG_X, TG_Y0 = 0.845, 0.800


def tail_base(x, y):
    gate = 0.012 * smoothstep(0.80, 0.87, y) * (1.0 - smoothstep(1.36, 1.44, y))
    crease = 0.006 * smoothstep(1.22, 1.27, y) * (1.0 - smoothstep(1.29, 1.34, y))
    return gate + crease


def _rb_zback(u):
    return Z_FACE_R - 0.022 - 0.45 * max(0.0, u - 0.84)


def _rb_scale(u):
    return 1.0 - 0.30 * smoothstep(0.84, 1.02, u)


RB_SEC = [(0.0, 0.790), (0.090, 0.790), (0.102, 0.777), (0.102, 0.660), (0.074, 0.642),
          (0.074, 0.562), (0.052, 0.525), (0.0, 0.525)]


def rb_z(x, f):
    u = abs(x)
    return _rb_zback(u) + f * _rb_scale(u)


def build_rear_fascia(b: CarMeshBuilder):
    rt = ring(Z_FACE_R)
    y_belt = rt[J_BELT, 1]
    face = EndFace(rt, Z_FACE_R, +1, base_fn=tail_base, edge_round=0.08, dx=0.07, dy=0.065,
                   top_fade=(y_belt - 0.02, y_belt + 0.03),
                   x_breaks=[0.11, 0.62, TG_X, TG_X + 0.014, 0.875, 0.89],
                   y_breaks=[0.785, TG_Y0, 0.90, 0.93, 1.02, 1.24, 1.33, 1.385],
                   skirt_gm=TRIM)
    face.add(rect(-0.02, 0.40, 1.30, 0.785), gm=TRIM)                              # valance behind bumper
    face.add(rect(TG_X, 0.785, TG_X + 0.014, 1.70), depth=-0.012, gm=TRIM)         # tailgate shut lines
    face.add(rect(-0.02, 0.785, TG_X, TG_Y0), depth=-0.012, gm=TRIM)
    face.add(rect(-0.62, 1.02, 0.62, 1.24), depth=-0.010, gm=CARBON)                # recessed applique
    face.add(rect(-0.02, 1.33, 0.11, 1.385), depth=-0.018, gm=TRIM)                # handle pocket
    face.add(rect(0.875, 0.90, 1.30, 1.385), depth=-0.006, gm=TRIM)                # lamp housings
    face.add(rect(0.89, 0.93, 1.30, 1.33), depth=0.012, gm=BRAKE)                 # smoked brake lens
    face.emit(b)
    # Close the lower-corner J_FLOOR_E -> J_WALL -> J_ROCK_IN triangle skipped by EndFace's outline
    _tri(b, "trim", "trim", rt[J_FLOOR_E], rt[J_ROCK_IN], rt[J_WALL])
    frame_loop(b, face, rounded(rect(-0.625, 1.015, 0.625, 1.245), iters=1), "trim", "trim",
               w_in=0.004, w_out=0.012, proud=0.004, embed=0.016, mirror=False)

    # C-clamp light guides (always-on taillight) proud of the brake lens
    xe = lambda y: float(face.edge_x(y)) - 0.016
    zl, zh = 0.0, 0.012
    add_face_bar(b, face, "taillights", "taillight", (0.905, 1.348), (xe(1.348), 1.348), 0.015, zl, zh)
    add_face_bar(b, face, "taillights", "taillight", (0.905, 1.355), (0.905, 0.940), 0.015, zl, zh)
    add_face_bar(b, face, "taillights", "taillight", (0.905, 0.948), (xe(0.948), 0.948), 0.015, zl, zh)
    add_face_bar(b, face, "taillights", "taillight", (0.935, 1.15), (xe(1.15), 1.15), 0.010, zl, zh)
    # tailgate applique accents: brushed bar + paint embossed panel
    face_strip(b, face, "trim", "chrome", [(x, 1.13) for x in np.linspace(-0.50, 0.50, 5)], 0.016, -0.010, 0.004)
    add_face_bar(b, face, "trim", "trim", (-0.03, 1.36), (0.03, 1.36), 0.016, -0.018, -0.004, mirror=False)

    # Stepped heavy-duty steel bumper
    section_sweep(b, "trim", "trim", RB_SEC, np.linspace(-1.02, 1.02, 33), _rb_zback, 1.0, _rb_scale)
    b.add_box("trim", "carbon", (0.0, 0.792, rb_z(0.0, 0.045)), (1.60, 0.006, 0.07))      # step pad
    b.add_box("trim", "carbon", (0.0, 0.716, rb_z(0.0, 0.102) + 0.002), (0.42, 0.10, 0.006), chamfer=0.002)  # plate
    b.add_box("trim", "trim", (0.0, 0.590, 2.795), (0.080, 0.080, 0.09), chamfer=0.006)   # hitch receiver
    b.add_box("trim", "grille", (0.0, 0.590, 2.8405), (0.050, 0.050, 0.002))
    for xc in (0.36,):
        b.add_tube_ring("trim", "caliper", (xc, 0.508, 2.795), (1.0, 0.0, 0.0), 0.040, 0.024, 0.024, segs=16, mirror_x=True)
    # rear corner reflectors on the bumper ends
    b.add_box("taillights", "taillight", (0.90, 0.72, rb_z(0.90, 0.102) + 0.001), (0.10, 0.03, 0.004), mirror_x=True)

    # Quad large-bore exhaust tips under the bumper + pipes + muffler
    tips = []
    for x in EXHAUST_XS:
        exhaust_tip(b, x, EXHAUST_Y, EXHAUST_Z_OUT - 0.20, EXHAUST_Z_OUT, 0.056, 0.056, p=2.0, mirror=False, n=13)
        tips.append([x, EXHAUST_Y, round(EXHAUST_Z_OUT, 4)])
    for x in (0.50, 0.66):
        b.add_cylinder("exhaust", "trim", (x, EXHAUST_Y, EXHAUST_Z_OUT - 0.19), (x, EXHAUST_Y, 2.14), 0.044, 0.044,
                       segs=8, mirror_x=True)
    for sg in (-1.0, 1.0):
        box12(b, "exhaust", "trim", (sg * 0.58, 0.485, 2.02), (0.36, 0.15, 0.26))
    return tips


# --------------------------------------------------------------------------- #
# Chassis / suspension (visible under the bed and through the arch gaps)
# --------------------------------------------------------------------------- #
def coilover(b, bottom, top, reservoir_off, n_coils=5, spring=True):
    bottom, top = np.asarray(bottom, float), np.asarray(top, float)
    axis = top - bottom
    L = np.linalg.norm(axis)
    a = axis / L
    b.add_cylinder("trim", "chrome", bottom, top, 0.026, 0.026, segs=8, mirror_x=True)
    b.add_cylinder("trim", "trim", top - a * 0.04, top + a * 0.02, 0.050, 0.050, segs=10, mirror_x=True)
    b.add_cylinder("trim", "trim", bottom - a * 0.02, bottom + a * 0.05, 0.036, 0.036, segs=8, mirror_x=True)
    if spring:
        helix_spring(b, bottom + axis * 0.12, bottom + axis * 0.96, 0.054, 0.010, n_coils)
    ro = np.asarray(reservoir_off, float)
    r0, r1 = bottom + axis * 0.45 + ro, bottom + axis * 0.92 + ro
    b.add_cylinder("trim", "chrome", r0, r1, 0.027, 0.027, segs=8, mirror_x=True)
    b.add_cylinder("trim", "caliper", r1 - a * 0.03, r1 + a * 0.005, 0.029, 0.029, segs=8, mirror_x=True)
    b.add_cylinder("trim", "trim", r1, top - a * 0.02, 0.010, 0.010, segs=6, mirror_x=True)


def build_chassis(b: CarMeshBuilder):
    # front long-travel coilovers with piggyback reservoirs (seen above the tires in the arch gap)
    coilover(b, (0.690, 0.60, Z_FRONT + 0.07), (0.690, 1.04, Z_FRONT - 0.02), (0.0, 0.0, 0.085), n_coils=4)
    # upper control arm hint
    b.add_cylinder("trim", "trim", (0.66, 0.90, Z_FRONT - 0.20), (0.745, 0.86, Z_FRONT - 0.02), 0.020, 0.018, segs=8, mirror_x=True)
    # rear solid axle + diff + flanges
    b.add_cylinder("trim", "trim", (-0.745, R_W, Z_REAR), (0.745, R_W, Z_REAR), 0.056, 0.056, segs=10)
    for sg in (-1.0, 1.0):
        b.add_cylinder("trim", "carbon", (sg * 0.70, R_W, Z_REAR), (sg * 0.76, R_W, Z_REAR), 0.085, 0.085, segs=14)
    b.add_cylinder("trim", "carbon", (0.0, R_W, Z_REAR - 0.10), (0.0, R_W, Z_REAR + 0.10), 0.13, 0.15, segs=12)
    b.add_cylinder("trim", "carbon", (0.0, R_W, Z_REAR + 0.10), (0.0, R_W, Z_REAR + 0.16), 0.15, 0.10, segs=12)
    b.add_cylinder("trim", "trim", (0.0, R_W, Z_REAR - 0.10), (0.0, R_W + 0.03, Z_REAR - 0.62), 0.045, 0.040, segs=10)
    # frame rails + crossmembers under the bed
    for sg in (-1.0, 1.0):
        box12(b, "trim", "trim", (sg * 0.48, 0.705, 1.76), (0.075, 0.17, 1.66))
    for zc in (1.05, 2.38):
        box12(b, "trim", "trim", (0.0, 0.72, zc), (0.92, 0.12, 0.07))
    # trailing links + bypass shocks with reservoirs
    for x in (0.56,):
        b.add_cylinder("trim", "trim", (x, 0.43, Z_REAR), (x - 0.04, 0.64, 1.08), 0.030, 0.028, segs=10, mirror_x=True)
    coilover(b, (0.615, 0.52, Z_REAR + 0.07), (0.580, 0.86, Z_REAR - 0.12), (0.0, 0.0, 0.075), spring=False)
    # fuel tank / belly armour edge under the cab
    b.add_box("trim", "carbon", (0.0, 0.392, -0.10), (1.10, 0.012, 1.90), chamfer=0.004)


# --------------------------------------------------------------------------- #
# Interior
# --------------------------------------------------------------------------- #
def build_interior(b: CarMeshBuilder):
    """Rugged crew-cab cabin (hidden with the glass in driver POV). Panels are split into modest pieces
    and kept well inboard of the skin."""
    I = "interior"
    for zc in (-0.60, -0.08, 0.46):                                                   # cab floor tub
        box12(b, I, "interior", (0.0, 0.99, zc), (1.66, 0.12, 0.50))
    for x in (-0.55, 0.0, 0.55):                                                      # dash
        box12(b, I, "interior", (x, 1.34, -0.86), (0.54, 0.22, 0.34), R=_rx(-10))
    box12(b, I, "carbon", (0.0, 1.465, -0.80), (1.50, 0.02, 0.18), R=_rx(-12))        # dash top trim
    box12(b, I, "interior", (0.0, 1.13, -0.38), (0.26, 0.22, 0.80))                    # console
    for x in (-0.36, 0.36):                                                           # front buckets
        box12(b, I, "interior", (x, 1.10, -0.06), (0.52, 0.13, 0.54))
        box12(b, I, "interior", (x, 1.47, 0.19), (0.50, 0.66, 0.12), R=_rx(12))
        box12(b, I, "interior", (x, 1.86, 0.25), (0.26, 0.15, 0.09), R=_rx(12))
    for x in (-0.54, 0.0, 0.54):                                                      # rear bench
        box12(b, I, "interior", (x, 1.10, 0.58), (0.52, 0.13, 0.46))
        box12(b, I, "interior", (x, 1.44, 0.79), (0.52, 0.58, 0.10), R=_rx(8))
    # LHD steering wheel + column
    ax = np.array([0.0, 0.45, 1.0]) / np.linalg.norm([0.0, 0.45, 1.0])
    swc = np.array([-0.34, 1.43, -0.60])
    b.add_tube_ring(I, "interior", swc, ax, 0.195, 0.168, 0.030, segs=20)
    b.add_cylinder(I, "trim", swc - ax * 0.02, swc - ax * 0.32, 0.035, 0.045, segs=10)
    box12(b, I, "trim", swc + ax * 0.005, (0.30, 0.03, 0.02))
    box12(b, I, "carbon", (0.0, 1.40, -0.78), (0.30, 0.18, 0.02), R=_rx(-25))           # infotainment


# --------------------------------------------------------------------------- #
# Wheels
# --------------------------------------------------------------------------- #
def build_wheels(b: CarMeshBuilder):
    wheels = {
        "wheel_fl": (-CX_F, Z_FRONT, TW_F, True),
        "wheel_fr": (CX_F, Z_FRONT, TW_F, False),
        "wheel_rl": (-CX_R, Z_REAR, TW_R, True),
        "wheel_rr": (CX_R, Z_REAR, TW_R, False),
    }
    r0 = R_W - TREAD_H
    for name, (cx, cz, w, left) in wheels.items():
        b.add_wheel(name, cx, R_W, cz, r0, w, left, spoke_count=6, spoke_style="simple")
        add_tread(b, name, (cx, R_W, cz), left, w, R_W)
        add_beadlock(b, name, (cx, R_W, cz), left, r0, w)
    # No add_wheel_arch_liner here: on this lifted body its +-106deg drum would hang below the rockers.
    # The loft already closes every wheelhouse with a black inner wall (J_FLOOR_E -> J_WALL) and a
    # ceiling that follows the squared arch exactly (J_WALL -> J_ROCK_IN).
    return wheels


# --------------------------------------------------------------------------- #
# Entry point
# --------------------------------------------------------------------------- #
def _m(kd, ks, ns, ke=(0.0, 0.0, 0.0)):
    return {"Kd": kd, "Ka": tuple(round(c * 0.1, 4) for c in kd), "Ks": ks, "Ns": ns, "Ke": ke}


MATERIAL_OVERRIDES = {
    "paint": _m((0.98, 0.38, 0.04), (0.82, 0.76, 0.66), 380.0),          # Code Orange metallic
    "glass": {**_m((0.03, 0.04, 0.05), (0.24, 0.25, 0.27), 220.0), "d": 0.35},   # smoked glass
    "trim": _m((0.030, 0.030, 0.033), (0.10, 0.10, 0.10), 20.0),        # textured matte black steel
    "carbon": _m((0.055, 0.055, 0.062), (0.52, 0.52, 0.56), 200.0),     # gloss black flares / tubes
    "rim": _m((0.30, 0.22, 0.12), (0.62, 0.52, 0.38), 180.0),           # satin dark bronze beadlocks
    "caliper": _m((0.95, 0.10, 0.04), (0.65, 0.62, 0.60), 240.0),       # race red tow hooks / springs
    "chrome": _m((0.66, 0.67, 0.70), (0.90, 0.91, 0.94), 520.0),        # brushed alloy skid + tips
    "headlight": _m((0.95, 0.93, 0.86), (1.0, 1.0, 1.0), 700.0, (0.78, 0.74, 0.62)),   # warm-white LEDs
    "taillight": _m((0.90, 0.06, 0.04), (0.90, 0.90, 0.90), 500.0, (0.95, 0.07, 0.03)),
    "brake_light": _m((0.40, 0.02, 0.02), (0.92, 0.92, 0.92), 500.0, (0.20, 0.0, 0.0)),
}


def build_car_raptor(out_dir: Path) -> dict:
    b = CarMeshBuilder("car_raptor")
    surf = build_body(b)
    build_front_fascia(b)
    build_hood_details(b, surf)
    build_flares(b)
    build_side_details(b, surf)
    build_roof_details(b, surf)
    build_bed(b, surf)
    tips = build_rear_fascia(b)
    build_chassis(b)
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
    res = build_car_raptor(Path("tools/previews/single_models"))
    d = res["dimensions"]
    print(f"car_raptor (preview export) -> {res['obj']}")
    print(f"  size  W {d['width']:.3f}  H {d['height']:.3f}  L {d['length']:.3f}  min_y={d['min'][1]:.4f}")
    print(f"  min {np.round(d['min'], 3).tolist()}  max {np.round(d['max'], 3).tolist()}")
    print(f"  triangles {res['triangle_count']}  (dropped degenerate: {res['dropped_degenerate']})")
    wheel_tris = sum(v for k, v in res["groups"].items() if k.startswith("wheel_") or k.startswith("caliper"))
    print(f"  body/detail triangles {res['triangle_count'] - wheel_tris}, wheel+caliper triangles {wheel_tris}")
    for g, n in sorted(res["groups"].items()):
        print(f"    {g:<13} {n}")
    print(f"  exhaust tips {res['exhaust_tips']}")

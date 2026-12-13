"""Flagship megacar: ``car_megacar`` -- *PHANTOM MACH-X* speed-record longtail.

SceneKit Y-up, forward = -Z, rear = +Z, tire contact patches at Y = 0.

Built like ``car_hypercar`` but longer, lower and more extreme:

* One sculpted PCHIP cross-section loft (half rings mirrored across X = 0). Every ring is a fixed
  19-point path: underbody -> wheelhouse wall -> rocker -> coke-bottle side -> fender crown -> pod
  valley -> 7-point canopy/hood/spine -> centreline. Materials are assigned per triangle via
  :func:`sculpt_utils.emit_skin`, so swept headlamp housings, the curved screen base, front intakes,
  the carbon Venturi side channel, the side-intake throat, fender louvre fields, the sunken NACA
  hood duct (real recessed geometry with a vertical mouth wall), engine glass and the carbon dorsal
  spine are all seamless parts of the same skin.
* Wheel openings are carved by lifting the lower side edge over each arch arc, so no body panel
  ever passes through a tire; dark wheelhouse liners sit behind the arches.
* Bolt-on aero: needle splitter + tall end fences, dual dive planes, carbon bargeboards and side
  blades, roof scoop flowing into an LMP1 dorsal shark fin, twin longtail stabiliser fins carrying
  a low-drag wing blade, tall-strake Venturi diffuser, quad afterburner exhaust nacelle, X-blade
  tail lamps and a central F1 rain light.

Run:  python -m tools.models_gen.car_megacar
"""

from __future__ import annotations

import math
from pathlib import Path

import numpy as np

from .mesh_utils import CarMeshBuilder
from .sculpt_utils import Surface, add_prism, aero_mirror, emit_skin, exhaust_tip, surface_strip

# --------------------------------------------------------------------------- #
# Hard specs
# --------------------------------------------------------------------------- #
Z_FRONT, Z_REAR = -1.42, 1.44          # axle positions (wheelbase 2.86 m)
R_F, R_R = 0.345, 0.370                # staggered wheel radii
CX_F, CX_R = 0.91, 0.94                # track half-widths
TW_F, TW_R = 0.31, 0.37                # tire widths
ARCH_GAP = 0.040                       # arch radius clearance above the tire
RA_F, RA_R = R_F + ARCH_GAP, R_R + ARCH_GAP

Z_NOSE, Z_TAIL = -2.42, 2.66           # painted body extent (splitter / diffuser / tips go further)
X_TUB = 0.62                           # inner wheelhouse wall / tub half width

# quad afterburner tips: 2 x 2 cluster in a carbon nacelle, high and central
EXHAUST_XS = (-0.074, 0.074)
EXHAUST_YS = (0.548, 0.664)
EXHAUST_R = 0.049
EXHAUST_Z0, EXHAUST_Z1 = 2.600, 2.722  # tip back / outlet plane
POD_Y, POD_HW, POD_HH, POD_Z1 = 0.606, 0.200, 0.142, 2.698

# ring point indices
J_FLOOR_C, J_FLOOR_E, J_WALL, J_ROCK_IN = 0, 1, 2, 3
J_ROCK, J_LDOOR, J_WAIST, J_UPPER, J_SHOULDER, J_CROWN = 4, 5, 6, 7, 8, 9
J_DECK, J_VALLEY = 10, 11
J_C1, J_C2, J_C3, J_C4, J_C5, J_C6, J_TOP = 12, 13, 14, 15, 16, 17, 18
N_RING = 19

PAINT, CARBON, GRILLE = ("body", "paint"), ("body", "carbon"), ("grille", "grille")
TRIM, GLASS, UNDER, UNDER_C = ("trim", "trim"), ("glass", "glass"), ("trim", "trim"), ("trim", "carbon")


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
F_FLOOR = Pchip([(-2.42, 0.110), (-2.20, 0.100), (-1.00, 0.092), (1.80, 0.092),
                 (2.05, 0.130), (2.35, 0.225), (2.66, 0.330)])
F_SILL = Pchip([(-2.42, 0.128), (-2.10, 0.132), (-1.00, 0.135), (1.00, 0.140),
                (2.00, 0.200), (2.66, 0.380)])
# body half width: needle nose, wide front pods, wasp-waist cockpit, huge flush rear haunches
F_WIDTH = Pchip([(-2.42, 0.620), (-2.36, 0.800), (-2.26, 0.910), (-2.10, 0.990), (-1.85, 1.048),
                 (-1.42, 1.080), (-1.05, 1.052), (-0.75, 0.990), (-0.40, 0.945), (0.00, 0.940),
                 (0.40, 0.975), (0.80, 1.050), (1.10, 1.105), (1.44, 1.128), (1.85, 1.118),
                 (2.25, 1.082), (2.66, 1.010)])
F_CROWN_Y = Pchip([(-2.42, 0.355), (-2.30, 0.500), (-2.10, 0.640), (-1.80, 0.745), (-1.42, 0.802),
                   (-1.05, 0.772), (-0.60, 0.715), (-0.10, 0.705), (0.40, 0.750), (0.90, 0.840),
                   (1.44, 0.905), (1.95, 0.890), (2.35, 0.862), (2.66, 0.832)])
F_CROWN_INSET = Pchip([(-2.42, 0.080), (-1.42, 0.110), (0.0, 0.130), (1.44, 0.160), (2.66, 0.150)])
F_VALLEY_X = Pchip([(-2.42, 0.300), (-2.15, 0.460), (-1.80, 0.550), (-1.20, 0.580), (-0.60, 0.615),
                    (0.00, 0.630), (0.80, 0.660), (1.60, 0.670), (2.30, 0.660), (2.66, 0.620)])
F_VALLEY_Y = Pchip([(-2.42, 0.345), (-2.20, 0.500), (-1.80, 0.668), (-1.42, 0.718), (-0.95, 0.700),
                    (-0.40, 0.700), (0.20, 0.725), (0.80, 0.790), (1.44, 0.825), (2.10, 0.815),
                    (2.66, 0.800)])
# centreline: needle nose -> sunken hood tunnel -> 20deg screen -> fighter canopy -> dorsal spine -> tail
F_TOP = Pchip([(-2.42, 0.350), (-2.25, 0.430), (-2.00, 0.515), (-1.60, 0.580), (-1.20, 0.622),
               (-0.98, 0.645), (-0.75, 0.760), (-0.45, 0.905), (-0.15, 1.008), (0.10, 1.045),
               (0.30, 1.040), (0.55, 1.000), (0.85, 0.952), (1.20, 0.928), (1.80, 0.906),
               (2.30, 0.886), (2.66, 0.870)])
# canopy plan-width factor (wide wraparound screen, teardrop taper into a narrow dorsal spine)
F_CW = Pchip([(-1.30, 1.00), (-0.95, 0.88), (-0.50, 0.96), (0.00, 0.92), (0.40, 0.82),
              (0.75, 0.66), (1.20, 0.54), (2.00, 0.52), (2.66, 0.58)])

Z_SCREEN0 = -0.97                      # windscreen base (centre); curves rearward at the sides
Z_SILL_C = -0.55                       # canopy sill turns carbon behind here
Z_REARGLASS0, Z_ENGINE0, Z_ENGINE1 = 0.50, 0.57, 1.10
Z_SPINE1 = 2.50                        # carbon dorsal spine ends
Z_LOUV0, Z_LOUV1 = 1.24, 2.16          # engine-cover louvre field
ZD0, ZD1 = -2.02, -1.52                # NACA hood duct tip / mouth
Z_INTAKE1 = -2.200                     # front intakes wrap the nose corners up to here


def dome(z: float) -> float:
    """0 = flat hood / tunnel, 1 = full fighter canopy bubble, ~0.55 = dorsal spine."""
    if z < 0.40:
        return smoothstep(-1.02, -0.70, z)
    return 1.0 - 0.45 * smoothstep(0.45, 1.10, z)


def arch_of(z: float):
    for cz, cy, ra in ((Z_FRONT, R_F, RA_F), (Z_REAR, R_R, RA_R)):
        if abs(z - cz) < ra + 0.30:
            return cz, cy, ra
    return None


def arch_blend(z: float) -> float:
    a = arch_of(z)
    if a is None:
        return 0.0
    return 1.0 - smoothstep(a[2] + 0.01, a[2] + 0.26, abs(z - a[0]))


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


def scallop(z: float) -> float:
    """Coke-bottle Venturi channel scooped into the lower door behind the front wheel."""
    return 0.072 * smoothstep(-1.00, -0.80, z) * (1.0 - smoothstep(0.02, 0.22, z))


def intake_depth(z: float) -> float:
    """Wide side air-intake mouth behind the doors (sharp mouth, long taper into the haunch)."""
    return 0.175 * smoothstep(0.04, 0.16, z) * (1.0 - smoothstep(0.60, 0.98, z))


def naca(z: float):
    """(blend, half_width, depth) of the sunken NACA duct on the hood tunnel centreline."""
    if z <= ZD0 - 0.10 or z >= ZD1 + 0.12:
        return 0.0, 0.0, 0.0
    t = min(max((z - ZD0) / (ZD1 - ZD0), 0.0), 1.0)
    wd = 0.016 + 0.104 * t ** 1.35
    if z < ZD0:
        return smoothstep(ZD0 - 0.10, ZD0, z), wd, 0.0
    if z <= ZD1 + 1e-9:
        return 1.0, wd, 0.052 * t ** 0.9
    return 1.0 - smoothstep(ZD1 + 0.004, ZD1 + 0.12, z), wd, 0.0


# side-skin template: (fraction of [y_low, crown_y], inset from body half width)
SIDE = [(0.00, 0.060), (0.10, 0.020), (0.30, 0.030), (0.55, 0.050), (0.80, 0.010), (0.93, 0.040)]
# canopy points (C1..TOP): (x fraction of valley x, y fraction valley -> top)
CAN_DOME = [(0.985, 0.08), (0.94, 0.40), (0.86, 0.66), (0.72, 0.84), (0.52, 0.95), (0.27, 0.99), (0.0, 1.0)]
CAN_FLAT = [(0.90, 0.42), (0.78, 0.78), (0.64, 0.93), (0.48, 0.975), (0.32, 0.992), (0.16, 0.998), (0.0, 1.0)]


def ring(z: float) -> np.ndarray:
    """Half cross-section (x >= 0), bottom centre -> top centre, at station z."""
    yf, yl = F_FLOOR(z), y_low(z)
    W, ysh = F_WIDTH(z), F_CROWN_Y(z)
    a = arch_blend(z)
    flare = 1.0 - 0.85 * a           # fender lip goes flush / outboard over the tires
    xt = min(X_TUB, W - 0.25)
    pts = [(0.0, yf), (xt, yf), (xt, yl)]
    sc, dep = scallop(z), intake_depth(z)
    # intake opening tapers rearward into a wedge (lower edge rises, upper edge drops)
    win = smoothstep(-0.15, 0.04, z) * (1.0 - smoothstep(0.95, 0.99, z))
    u = smoothstep(0.10, 0.95, z)
    fy_adj = {2: (-0.02 + 0.17 * u) * win, 4: (0.04 - 0.17 * u) * win}
    cut = {1: 0.55 * sc + 0.15 * dep, 2: sc + 0.45 * dep, 3: 0.85 * sc + dep, 4: 0.22 * sc + 0.25 * dep}
    for k, (fy, ins) in enumerate(SIDE):
        fy += fy_adj.get(k, 0.0)
        pts.append((W - ins * flare - cut.get(k, 0.0), yl + fy * (ysh - yl)))
    xsh = W - F_CROWN_INSET(z)
    pts.append((xsh, ysh))
    ytop = F_TOP(z)
    xcb, ycb = F_VALLEY_X(z), F_VALLEY_Y(z)
    pts.append((0.5 * (xsh + xcb), 0.5 * (ysh + ycb) + 0.006))
    pts.append((xcb, ycb))
    D = dome(z)
    cw = F_CW(z) if z > -1.30 else 1.0
    can = []
    for (dx, dy), (fx, fyy) in zip(CAN_DOME, CAN_FLAT):
        ux = cw * (D * dx + (1.0 - D) * fx)
        uy = D * dy + (1.0 - D) * fyy
        can.append([xcb * ux, ycb + (ytop - ycb) * uy])
    k, wd, d = naca(z)
    if k > 0.0:
        px = np.array([xcb] + [c[0] for c in can])[::-1]
        py = np.array([ycb] + [c[1] for c in can])[::-1]
        for idx, xt_ in ((-3, wd + 0.016), (-2, wd)):
            xn = (1.0 - k) * can[idx][0] + k * xt_
            can[idx] = [xn, float(np.interp(xn, px, py))]
        can[-2][1] -= d
        can[-1][1] -= d
    pts += [tuple(c) for c in can]
    r = np.array([(x, y, z) for x, y in pts], dtype=float)
    assert len(r) == N_RING
    return r


def side_x(z: float, y: float) -> float:
    """Outer skin half-width at station z, height y (along the side polyline)."""
    r = ring(z)
    for j in range(J_ROCK_IN, J_CROWN):
        (x0, y0, _), (x1, y1, _) = r[j], r[j + 1]
        if min(y0, y1) <= y <= max(y0, y1) and abs(y1 - y0) > 1e-9:
            return float(x0 + (x1 - x0) * (y - y0) / (y1 - y0))
    return float(r[J_UPPER, 0])


# --------------------------------------------------------------------------- #
# Station sampling
# --------------------------------------------------------------------------- #
FEATURE_Z = [Z_SCREEN0, Z_SILL_C, Z_REARGLASS0, Z_ENGINE0, Z_ENGINE1, Z_SPINE1, Z_LOUV0, Z_LOUV1,
             0.04, 0.10, 0.16, 0.95,                  # side intake mouth
             -0.98, -0.93,                            # front fender air outlet
             ZD0 - 0.10, ZD0, -1.90, -1.77, -1.64, ZD1, ZD1 + 0.004, ZD1 + 0.06, ZD1 + 0.12,  # NACA
             -0.20, 0.55,                             # roof scoop footprint
             Z_INTAKE1] + list(np.arange(Z_NOSE + 0.02, -2.10, 0.022))   # dense nose for lamps/intakes


def stations() -> list[float]:
    arch = []
    for cz, ra in ((Z_FRONT, RA_F), (Z_REAR, RA_R)):
        for th in np.linspace(-math.pi / 2, math.pi / 2, 15):
            arch.append(cz + ra * math.sin(th))
        arch += [cz - ra - 0.008, cz + ra + 0.008]
    zs = list(np.linspace(Z_NOSE, Z_TAIL, 112))
    zs += [Z_NOSE + 0.012, Z_NOSE + 0.03, Z_NOSE + 0.06, Z_TAIL - 0.012, Z_TAIL - 0.03]
    fixed = arch + FEATURE_Z + [Z_NOSE, Z_TAIL]

    def in_arch(z):
        return any(abs(z - cz) < ra + 0.05 for cz, ra in ((Z_FRONT, RA_F), (Z_REAR, RA_R)))

    out = sorted(set(round(z, 5) for z in fixed))
    for z in zs:
        if in_arch(z) or any(abs(z - f) < 0.02 for f in out):
            continue
        out.append(round(z, 5))
    return sorted(z for z in set(out) if Z_NOSE - 1e-9 <= z <= Z_TAIL + 1e-9)


# --------------------------------------------------------------------------- #
# Body skin materials: mat_at(z, s), s = fractional ring index
# --------------------------------------------------------------------------- #
HL_S0, HL_S1 = J_UPPER + 0.15, J_DECK + 0.60      # swept headlamp housing (ring index span)
HL_Z0, HL_Z1, HL_HW = -2.205, -2.345, 0.030


def hl_zc(s: float) -> float:
    t = min(max((s - HL_S0) / (HL_S1 - HL_S0), 0.0), 1.0)
    return HL_Z0 + (HL_Z1 - HL_Z0) * t ** 0.9


def mat_at(z: float, s: float):
    j = int(math.floor(s))
    if j < J_ROCK_IN:                                     # underbody / tub walls / wheelhouse ceiling
        return UNDER_C if z > 1.80 else UNDER
    if j == J_ROCK_IN:                                    # carbon rocker blade + arch lips
        return CARBON
    if HL_S0 <= s <= HL_S1 and abs(z - hl_zc(s)) < HL_HW:  # swept headlamp housings
        return TRIM
    if z < Z_INTAKE1 and J_ROCK <= j < J_UPPER:
        return GRILLE                                     # wraparound front intakes under the lamps
    if -0.98 < z < -0.93 and J_LDOOR <= j <= J_UPPER:     # fender air outlet behind the front wheel
        return GRILLE
    if 0.04 < z < 0.95 and j in (J_LDOOR, J_WAIST):       # side intake throat
        return GRILLE
    if -0.98 < z < 0.98 and j == J_ROCK or -0.98 < z <= 0.04 and j == J_LDOOR:
        return CARBON                                     # carbon Venturi side channel
    if -1.36 < z < -1.06 and J_CROWN + 0.30 < s < J_VALLEY - 0.25:   # front fender louvre fields
        return GRILLE
    if j >= J_VALLEY:
        if ZD0 < z < ZD1 + 0.004 and s >= J_C5:           # NACA duct walls / floor / mouth
            if z > ZD1 - 1e-6:
                return GRILLE
            return GRILLE if j >= J_C6 else CARBON
        if j == J_VALLEY:
            return PAINT                                  # canopy sits on a silver sill
        zs0 = Z_SCREEN0 + 0.24 * ((J_TOP - s) / (J_TOP - J_VALLEY)) ** 2.2
        if zs0 < z < Z_REARGLASS0:
            if j >= J_C6 and z > -0.22:
                return CARBON                             # roof spine under the dorsal scoop
            return GLASS                                  # teardrop fighter canopy
        if Z_REARGLASS0 <= z < Z_ENGINE0 and j >= J_C1:
            return CARBON                                 # carbon roll-hoop band
        if Z_ENGINE0 <= z < Z_ENGINE1 and j >= J_C2:
            return GLASS                                  # engine viewing glass
        if Z_LOUV0 < z < Z_LOUV1 and J_C2 <= j < J_C5:
            return GRILLE                                 # engine-cover louvre field
        if Z_ENGINE0 <= z < Z_SPINE1 and j >= J_C5:
            return CARBON                                 # carbon dorsal spine under the fin
    return PAINT


# --------------------------------------------------------------------------- #
# Helpers (body rings: outward = dP/ds x dP/dz)
# --------------------------------------------------------------------------- #
_MX = np.array([-1.0, 1.0, 1.0])


def _tri(b: CarMeshBuilder, g, m, p0, p1, p2, mirror=True):
    b.add_triangle(g, m, p0, p1, p2)
    if mirror:
        b.add_triangle(g, m, p0 * _MX, p2 * _MX, p1 * _MX)


def _quad(b, g, m, a, bb, c, d, mirror=True):
    _tri(b, g, m, a, bb, c, mirror)
    _tri(b, g, m, a, c, d, mirror)


def _earclip(P) -> list[tuple[int, int, int]]:
    """Ear-clipping triangulation of a simple 2D polygon; triangles come out counter-clockwise."""
    P = np.asarray(P, dtype=float)
    n = len(P)
    area = 0.5 * float(np.sum(P[:, 0] * np.roll(P[:, 1], -1) - np.roll(P[:, 0], -1) * P[:, 1]))
    idx = list(range(n)) if area > 0 else list(range(n))[::-1]

    def cross(o, a, c):
        return (a[0] - o[0]) * (c[1] - o[1]) - (a[1] - o[1]) * (c[0] - o[0])

    tris = []
    while len(idx) > 3:
        m = len(idx)
        for k in range(m):
            i0, i1, i2 = idx[k - 1], idx[k], idx[(k + 1) % m]
            a, bb, c = P[i0], P[i1], P[i2]
            if cross(a, bb, c) <= 1e-12:
                continue
            if any(cross(a, bb, P[q]) > 1e-12 and cross(bb, c, P[q]) > 1e-12 and cross(c, a, P[q]) > 1e-12
                   for q in idx if q not in (i0, i1, i2)):
                continue
            tris.append((i0, i1, i2))
            idx.pop(k)
            break
        else:                       # only collinear remnants left
            break
    if len(idx) == 3:
        tris.append(tuple(idx))
    return tris


def _cap(b, g, m, rg, facing_rear: bool):
    """Flat end cap over a half ring (closed along X = 0), mirrored; robust for concave outlines."""
    for i0, i1, i2 in _earclip(rg[:, :2]):
        if facing_rear:
            _tri(b, g, m, rg[i0], rg[i1], rg[i2])
        else:
            _tri(b, g, m, rg[i0], rg[i2], rg[i1])


def _bezier(p0, p1, p2, p3, t):
    s = 1.0 - t
    return s ** 3 * p0 + 3 * s * s * t * p1 + 3 * s * t * t * p2 + t ** 3 * p3


class Body:
    def __init__(self):
        self.z = np.array(stations())
        self.R = np.stack([ring(z) for z in self.z])          # (S, N, 3)
        self.surf = Surface(self.z, self.R)

    def emit(self, b: CarMeshBuilder):
        R = self.R
        emit_skin(b, self.z, R, mat_at)
        # nose: dark intake face; tail: recessed open mesh fascia inside a body-colour frame
        tail_in = R[-1].copy()
        cy_t = 0.5 * (tail_in[:, 1].min() + tail_in[:, 1].max())
        tail_in[:, 0] *= 0.94
        tail_in[:, 1] = cy_t + (tail_in[:, 1] - cy_t) * 0.93
        tail_in[:, 2] = Z_TAIL - 0.030
        for j in range(N_RING - 1):
            g, m = CARBON if j < J_ROCK else PAINT
            _quad(b, g, m, R[-1, j], R[-1, j + 1], tail_in[j + 1], tail_in[j])
        _cap(b, "grille", "grille", R[0].copy(), facing_rear=False)
        _cap(b, "grille", "grille", tail_in, facing_rear=True)


# --------------------------------------------------------------------------- #
# Components
# --------------------------------------------------------------------------- #
def add_surface_slats(b, surf: Surface, zs, s0, s1, mat="carbon", group="body",
                      height=0.022, chord=0.030, rake=0.6, n=None):
    """Transverse aero slats that hug the surface between ring indices s0..s1 (mirrored)."""
    ss = np.linspace(s0, s1, n or max(3, int((s1 - s0) * 2) + 1))
    fwd = np.array([0.0, 0.0, -1.0])
    for z in zs:
        rings = []
        for s in ss:
            p = surf.point(z, s)
            up = surf.point(z, s, lift=1.0) - p
            p = p - up * 0.004
            rings.append([p + fwd * chord * 0.5, p - fwd * chord * 0.5,
                          p - fwd * chord * (0.5 + rake * 0.3) + up * height,
                          p + fwd * chord * (0.5 - rake * 0.6) + up * height * 1.05])
        b.add_loft(group, mat, rings, closed_u=True, cap_start=True, cap_end=True, mirror_x=True)


def add_plate(b, group, mat, bottom, top, x0, x1, n=14, n_v=3, mirror=False):
    """Vertical carbon plate (fin / fence / strake) lofted along z between a lower and an upper
    (z, y) polyline spanning the same z range -- finely ringed, so it shades and sorts cleanly."""
    bz, by = np.array(bottom, dtype=float).T
    tz, ty = np.array(top, dtype=float).T
    rings = []
    for z in np.linspace(max(bz[0], tz[0]), min(bz[-1], tz[-1]), n):
        yb = float(np.interp(z, bz, by))
        yt = max(float(np.interp(z, tz, ty)), yb + 0.004)
        ys = np.linspace(yb, yt, n_v + 1)
        rings.append([(x0, y, z) for y in ys[::-1]] + [(x1, y, z) for y in ys])
    b.add_loft(group, mat, rings, closed_u=True, cap_start=True, cap_end=True, mirror_x=mirror)


def airfoil(chord, thick, camber=0.55, n=8):
    """Inverted (downforce) airfoil in local (c along +z, t up): flat top, cambered belly."""
    top, bot = [], []
    for k in range(n):
        u = 0.5 * (1 - math.cos(math.pi * k / (n - 1)))
        th = thick * (2.969 * math.sqrt(u) - 1.26 * u - 3.516 * u ** 2 + 2.843 * u ** 3 - 1.015 * u ** 4)
        cb = -camber * thick * 4 * u * (1 - u)
        top.append((u * chord, cb + 0.5 * th))
        bot.append((u * chord, cb - 0.5 * th))
    return top + bot[::-1][1:-1]


def build_front(b, body: Body):
    surf = body.surf
    # needle-pointed carbon splitter (arrow plan, thin blade)
    rings = []
    xh = 0.965
    for x in np.linspace(-xh, xh, 27):
        u = abs(x) / xh
        zf = -2.565 + 0.170 * u ** 1.15
        th = 0.026 * (1.0 - 0.30 * u ** 4)
        rings.append([(x, 0.068, -1.93), (x, 0.068, zf + 0.05), (x, 0.071, zf), (x, 0.068 + th * 0.8, zf - 0.003),
                      (x, 0.068 + th, zf + 0.05), (x, 0.068 + th, -1.93)])
    b.add_loft("body", "carbon", rings, closed_u=True, cap_start=True, cap_end=True)
    # tall vertical splitter end fences
    add_plate(b, "body", "carbon", [(-2.405, 0.072), (-1.94, 0.072)],
              [(-2.405, 0.236), (-2.30, 0.290), (-2.12, 0.300), (-1.97, 0.230), (-1.94, 0.205)],
              0.952, 0.968, n=10, mirror=True)
    # body-colour needle nose cone splitting the two front intakes (raked prow)
    rings = []
    for y, hw, zf in ((0.094, 0.060, -2.525), (0.150, 0.090, -2.512), (0.220, 0.118, -2.490),
                      (0.290, 0.140, -2.462), (0.335, 0.146, -2.440), (0.352, 0.128, -2.426)):
        zb = -2.360
        rings.append([(-hw * 0.55, y, zf), (-hw, y, zf + 0.028), (-hw, y, zb),
                      (hw, y, zb), (hw, y, zf + 0.028), (hw * 0.55, y, zf)])
    b.add_loft("body", "paint", rings, closed_u=True, cap_start=True, cap_end=True)
    # carbon intake vanes across the nose grille
    for y in (0.170, 0.255):
        b.add_box("body", "carbon", (0.36, y, -2.432), (0.36, 0.012, 0.035), rot_xyz=(18, 0, 0), mirror_x=True)
    # dual dive planes per side, rooted 1.5 cm inside the nose skin
    for z, y, span, chord, dihedral in ((-2.16, 0.235, 0.120, 0.165, 10), (-2.04, 0.330, 0.095, 0.130, 15)):
        x_root = side_x(z, y) - 0.015
        b.add_box("body", "carbon", (x_root + 0.5 * span, y + 0.5 * span * math.sin(math.radians(dihedral)), z),
                  (span, 0.009, chord), rot_xyz=(-10, 0, dihedral), mirror_x=True)
    # deep front fender louvres over the front wheels
    add_surface_slats(b, surf, np.linspace(-1.33, -1.09, 6), J_CROWN + 0.36, J_VALLEY - 0.32,
                      height=0.020, chord=0.032, rake=0.8, n=5)
    # NACA duct lip (carbon) across the mouth
    p = surf.point(ZD1 + 0.006, J_C5)
    b.add_box("body", "carbon", (0.0, p[1] + 0.004, ZD1 + 0.012), (2 * p[0] + 0.02, 0.010, 0.022), chamfer=0.003)
    # ultra-slim swept LED headlight blades inside the dark housings
    ss = np.linspace(HL_S0 + 0.12, HL_S1 - 0.12, 17)
    for off, w in ((-0.008, 0.013), (0.014, 0.007)):
        surface_strip(b, surf, [hl_zc(s) + off for s in ss], ss, w, 0.0045, "headlights", "headlight", thick=0.003)
    # aero mirrors on carbon stalks
    root = surf.point(-0.56, J_CROWN + 0.45)
    aero_mirror(b, root + np.array([-0.02, -0.012, 0.0]), (0.985, 0.835, -0.51), (1.045, 0.850, -0.495),
                0.080, 0.042, 0.17, housing=("body", "carbon"), cap_gm=("body", "paint"))


def build_sides(b, body: Body):
    # carbon side-skirt blade following the rocker between the arches (Venturi channel floor)
    rings = []
    for z in np.linspace(-1.00, 1.00, 21):
        r = ring(z)
        xr, yl = r[J_ROCK_IN, 0], r[J_ROCK_IN, 1]
        t = 1.0 - (abs(z) / 1.00) ** 8
        o = 0.030 * t
        rings.append([(xr - 0.080, yl - 0.006, z), (xr + o, yl - 0.016, z),
                      (xr + o * 0.8, yl + 0.012, z), (xr - 0.050, yl + 0.040, z)])
    b.add_loft("body", "carbon", rings, closed_u=True, cap_start=True, cap_end=True, mirror_x=True)
    # bargeboard turning vanes standing in the channel behind the front wheel
    for xo, (z0, z1), top in ((0.0, (-0.96, -0.58), 0.44), (-0.035, (-0.86, -0.52), 0.36)):
        xb = ring(-0.75)[J_ROCK_IN, 0] - 0.050 + xo
        add_prism(b, "body", "carbon", [(z0, 0.135), (z1, 0.135), (z1 + 0.03, 0.20), (z0 + 0.16, top),
                                        (z0 + 0.04, top - 0.02)], xb, xb + 0.011, mirror=True)
    # carbon splitter vane across the side-intake mouth
    p = body.surf.point(0.09, J_WAIST + 0.5)
    b.add_box("body", "carbon", (p[0] + 0.03, p[1], 0.10), (0.012, 0.13, 0.10), rot_xyz=(0, -20, 0), mirror_x=True)


def build_dorsal(b, body: Body):
    """Roof-mounted air scoop flowing seamlessly into the LMP1 dorsal shark fin (one loft)."""
    surf = body.surf
    z0 = -0.17
    W_D = Pchip([(z0, 0.112), (0.08, 0.116), (0.36, 0.098), (0.64, 0.042), (0.92, 0.0095), (2.62, 0.0075)])
    Y_T = Pchip([(z0, 1.082), (0.12, 1.100), (0.42, 1.094), (0.90, 1.070), (1.50, 1.042),
                 (2.00, 1.020), (2.35, 1.004), (2.52, 0.978), (2.62, 0.915)])

    def sec(z, w, yt, yb):
        rr = min(0.028, 0.4 * (yt - yb))
        return [(-w, yb, z), (w, yb, z), (w, yt - rr, z), (0.82 * w, yt - 0.25 * rr, z), (0.45 * w, yt, z),
                (-0.45 * w, yt, z), (-0.82 * w, yt - 0.25 * rr, z), (-w, yt - rr, z)]

    def base(z):
        return surf.point(z, J_TOP)[1] - 0.035

    lip = 0.012
    zm = z0 + 0.055
    # body-colour roof scoop: wide mouth over the canopy, tapering into the fin root
    rings = [sec(zm, W_D(z0) - lip, Y_T(z0) - lip, base(zm) + 0.004),
             sec(z0, W_D(z0) - lip, Y_T(z0) - lip, base(z0) + 0.004)]
    for z in np.linspace(z0, 0.82, 18):
        rings.append(sec(z, W_D(z), Y_T(z), base(z)))
    b.add_loft("body", "paint", rings, closed_u=True, cap_start=True, cap_end=True)
    # carbon shark fin emerging from the scoop and running down the spine to the wing
    rings = [sec(z, min(W_D(z), 0.0090), Y_T(z) - 0.004, base(z)) for z in np.linspace(0.50, 2.62, 36)]
    b.add_loft("body", "carbon", rings, closed_u=True, cap_start=True, cap_end=True)
    # dark intake throat
    b.add_loft("grille", "grille", [sec(zm - 0.004, W_D(z0) - lip - 0.002, Y_T(z0) - lip - 0.002, base(zm) + 0.006),
                                    sec(zm - 0.010, W_D(z0) - lip - 0.002, Y_T(z0) - lip - 0.002, base(zm) + 0.006)],
               closed_u=True, cap_start=True, cap_end=True)


def build_tail_aero(b, body: Body):
    surf = body.surf
    # twin longtail stabiliser fins (Jesko-Absolut style), also the wing endplates
    x0, x1 = 0.800, 0.820
    bottom = [(z, min(surf.deck_y(z, x0), surf.deck_y(z, x1)) - 0.030) for z in np.linspace(1.72, 2.62, 10)]
    bottom.append((2.745, 0.790))
    top = [(1.72, bottom[0][1] + 0.004), (1.90, 0.930), (2.090, 0.998), (2.260, 1.036), (2.650, 1.042),
           (2.745, 0.945)]
    add_plate(b, "body", "carbon", bottom, top, x0, x1, n=22, n_v=4, mirror=True)
    # low-drag active wing blade spanning the fins
    z_le, chord, aoa, y_le = 2.310, 0.300, math.radians(3.5), 0.974
    prof = airfoil(chord, 0.030, camber=0.35)

    def wpt(x, c, t):
        return (x, y_le + c * math.sin(aoa) + t * math.cos(aoa), z_le + c * math.cos(aoa) - t * math.sin(aoa))

    rings = [[wpt(x, c, t) for c, t in prof] for x in np.linspace(-0.812, 0.812, 13)]
    b.add_loft("body", "carbon", rings, closed_u=True, cap_start=True, cap_end=True)
    te = np.array(wpt(0.0, chord, 0.0))
    b.add_box("body", "carbon", (0.0, te[1] + 0.010, te[2] - 0.004), (1.60, 0.016, 0.005), rot_xyz=(-8, 0, 0))
    # high-mount stop lamp under the trailing edge
    b.add_box("brake_lights", "brake_light", (0.0, te[1] - 0.014, te[2] - 0.016), (0.50, 0.009, 0.012))
    # engine-cover louvres flanking the fin
    add_surface_slats(b, surf, np.linspace(Z_LOUV0 + 0.06, Z_LOUV1 - 0.05, 9), J_C2 + 0.15, J_C5 - 0.10,
                      height=0.020, chord=0.030, rake=0.8)


def build_rear(b):
    zt = Z_TAIL + 0.004
    # full-width cyber-slit LED blade
    b.add_box("taillights", "taillight", (0.0, 0.786, zt + 0.004), (1.80, 0.013, 0.020), chamfer=0.003)
    b.add_box("trim", "trim", (0.0, 0.804, zt), (1.74, 0.010, 0.012))
    # razor X-blade lamp signature (one arm 3 mm proud of the other)
    xc, yc, arm = 0.625, 0.610, 0.300
    for ang, dz in ((24.0, 0.0), (-24.0, 0.003)):
        b.add_box("taillights", "taillight", (xc, yc, zt + 0.006 + dz), (arm, 0.016, 0.018),
                  rot_xyz=(0, 0, ang), chamfer=0.003, mirror_x=True)
    # outer vertical brake-light fangs + inner chevrons
    b.add_box("brake_lights", "brake_light", (0.915, 0.600, zt + 0.006), (0.020, 0.230, 0.018),
              chamfer=0.004, mirror_x=True)
    b.add_box("brake_lights", "brake_light", (0.835, 0.752, zt + 0.006), (0.14, 0.012, 0.018), mirror_x=True)
    # horizontal carbon louvres across the open mesh
    for y in (0.455, 0.505):
        b.add_box("body", "carbon", (0.0, y, Z_TAIL - 0.006), (1.62, 0.011, 0.040), rot_xyz=(22, 0, 0))
    # carbon heat-shield exhaust nacelle (hexagonal, chamfered) + quad afterburner tips
    def hexring(z, sx, sy):
        hw, hh = POD_HW * sx, POD_HH * sy
        return [(-hw, POD_Y - hh * 0.55, z), (-hw * 0.62, POD_Y - hh, z), (hw * 0.62, POD_Y - hh, z),
                (hw, POD_Y - hh * 0.55, z), (hw, POD_Y + hh * 0.55, z), (hw * 0.62, POD_Y + hh, z),
                (-hw * 0.62, POD_Y + hh, z), (-hw, POD_Y + hh * 0.55, z)]
    b.add_loft("body", "carbon", [hexring(Z_TAIL - 0.06, 1.0, 1.0), hexring(POD_Z1 - 0.016, 1.0, 1.0),
                                  hexring(POD_Z1, 0.93, 0.90)], closed_u=True, cap_start=True, cap_end=True)
    tips = []
    for x in EXHAUST_XS:
        for y in EXHAUST_YS:
            exhaust_tip(b, x, y, EXHAUST_Z0, EXHAUST_Z1, EXHAUST_R, EXHAUST_R, wall=0.0055, mirror=False)
            # afterburner flame-holder cone deep in the core
            b.add_cylinder("exhaust", "chrome", (x, y, EXHAUST_Z1 - 0.070), (x, y, EXHAUST_Z1 - 0.040),
                           EXHAUST_R * 0.52, 0.006, segs=16)
            tips.append([x, y, EXHAUST_Z1])
    # central F1-style rain light under the nacelle
    b.add_box("brake_lights", "brake_light", (0.0, 0.405, zt + 0.006), (0.070, 0.042, 0.014), chamfer=0.005)
    # tall-strake exposed Venturi diffuser
    roof = [(z, F_FLOOR(z) + 0.010) for z in np.linspace(1.86, 2.66, 9)] + [(2.745, 0.352)]
    strake = [(1.86, 0.092), (2.20, 0.080), (2.55, 0.082), (2.745, 0.128)]
    for x in (0.0, 0.150, 0.300, 0.450):
        add_plate(b, "body", "carbon", strake, roof, x - 0.006, x + 0.006, n=14, mirror=x > 0)
    add_plate(b, "body", "carbon", strake, [(z, y + 0.02 * (z > 2.6)) for z, y in roof], 0.598, 0.618,
              n=14, mirror=True)
    b.add_box("body", "carbon", (0.0, 0.128, 2.735), (1.236, 0.010, 0.026))   # trailing tunnel lip
    return tips


def build_interior(b):
    b.add_box("interior", "interior", (0.0, 0.300, -0.20), (1.12, 0.16, 1.42))          # tub floor
    b.add_box("interior", "interior", (0.585, 0.520, -0.22), (0.03, 0.26, 1.20), mirror_x=True)  # door cards
    b.add_box("interior", "interior", (0.0, 0.585, -0.74), (1.06, 0.11, 0.26), rot_xyz=(-12, 0, 0))  # dash
    b.add_box("interior", "carbon", (0.0, 0.590, 0.50), (0.84, 0.34, 0.05), chamfer=0.012)  # bulkhead
    b.add_box("interior", "carbon", (0.0, 0.430, -0.30), (0.16, 0.12, 0.90), chamfer=0.02)   # centre spine
    for x in (-0.26, 0.26):
        b.add_box("interior", "interior", (x, 0.425, 0.06), (0.38, 0.08, 0.50), chamfer=0.02)   # cushion
        b.add_box("interior", "interior", (x, 0.650, 0.30), (0.38, 0.42, 0.08), rot_xyz=(24, 0, 0), chamfer=0.025)
        for sx in (-0.16, 0.16):                                                     # bucket bolsters
            b.add_box("interior", "interior", (x + sx, 0.520, 0.12), (0.06, 0.16, 0.44), chamfer=0.02)
    # LHD yoke-style steering wheel + column
    ax = np.array([0.0, 0.40, 1.0]) / np.linalg.norm([0.0, 0.40, 1.0])
    swc = np.array([-0.26, 0.665, -0.44])
    b.add_tube_ring("interior", "interior", swc, ax, 0.140, 0.120, 0.024, segs=20)
    b.add_box("interior", "carbon", tuple(swc), (0.18, 0.05, 0.02), rot_xyz=(-22, 0, 0))
    b.add_cylinder("interior", "trim", swc - ax * 0.02, swc - ax * 0.28, 0.028, 0.034, segs=8)
    # twin-turbo V12: two banks of velocity stacks + carbon plenums under the engine glass
    for x in (-0.135, 0.135):
        b.add_box("interior", "carbon", (x, 0.700, 0.84), (0.13, 0.06, 0.52), chamfer=0.015)
        for z in np.linspace(0.62, 1.06, 6):
            b.add_cylinder("interior", "chrome", (x, 0.725, z), (x, 0.790, z), 0.028, 0.034, segs=10)
        b.add_cylinder("interior", "chrome", (x * 2.25, 0.66, 1.00), (x * 2.25, 0.66, 1.10), 0.058, 0.058, segs=14)
    b.add_box("interior", "chrome", (0.0, 0.705, 0.84), (0.07, 0.05, 0.50), chamfer=0.012)


_E1, _E2 = np.array([0.0, 1.0, 0.0]), np.array([0.0, 0.0, 1.0])


def add_liner(b, cx, cy, cz, radius, depth, is_left, segs=32, t=0.006, th=1.85):
    """Dark recessed wheelhouse as thin *closed* shells (drum + inboard back wall), capped at both
    angular ends of the partial [-th, +th] sweep so it stays watertight and open at the bottom."""
    C = np.array([cx, cy, cz])
    ax = np.array([-1.0 if is_left else 1.0, 0.0, 0.0])
    hd, R = 0.5 * depth, radius
    drum = [(-hd, R + t), (hd, R + t), (hd, R), (-hd, R), (-hd, R + t)]
    wall = [(-hd - 0.0005, R), (-hd - 0.0005, 0.0), (-hd - t, 0.0), (-hd - t, R), (-hd - 0.0005, R)]
    for prof in (drum, wall):
        b._revolve("trim", "trim", C, ax, prof, segs, theta0=-th, theta1=th, e1=_E1, e2=_E2)
        corners = prof[:-1]
        for angle, sign in ((-th, -1.0), (th, 1.0)):
            rad = math.cos(angle) * _E1 + math.sin(angle) * _E2
            tang = (-math.sin(angle) * _E1 + math.cos(angle) * _E2) * sign
            pts = [C + a * ax + r * rad for a, r in corners]
            b._add_oriented("trim", "trim", pts[0], pts[1], pts[2], tang)
            b._add_oriented("trim", "trim", pts[0], pts[2], pts[3], tang)


def build_wheels(b, body: Body):
    wheels = {
        "wheel_fl": (-CX_F, R_F, Z_FRONT, R_F, TW_F, True),
        "wheel_fr": (CX_F, R_F, Z_FRONT, R_F, TW_F, False),
        "wheel_rl": (-CX_R, R_R, Z_REAR, R_R, TW_R, True),
        "wheel_rr": (CX_R, R_R, Z_REAR, R_R, TW_R, False),
    }
    for name, (cx, cy, cz, r, w, left) in wheels.items():
        b.add_wheel(name, cx, cy, cz, r, w, left, spoke_count=10, spoke_style="five_split")
    # dark recessed wheelhouses spanning tub wall -> fender lip (never outboard of the body)
    for cz, cy, ra in ((Z_FRONT, R_F, RA_F), (Z_REAR, R_R, RA_R)):
        lip = ring(cz)[J_ROCK_IN, 0]
        x_in, x_out = X_TUB + 0.095, lip - 0.012
        for left in (True, False):
            s = -1.0 if left else 1.0
            add_liner(b, s * 0.5 * (x_in + x_out), cy, cz, ra - 0.007, x_out - x_in, left)
    return wheels


# --------------------------------------------------------------------------- #
# Entry point
# --------------------------------------------------------------------------- #
def _m(kd, ks, ns, ke=(0.0, 0.0, 0.0)):
    return {"Kd": kd, "Ka": tuple(round(c * 0.1, 4) for c in kd), "Ks": ks, "Ns": ns, "Ke": ke}


MATERIAL_OVERRIDES = {
    "paint": _m((0.60, 0.645, 0.70), (0.92, 0.94, 0.98), 460.0),         # metallic Glacier Silver
    "rim": _m((0.20, 0.21, 0.24), (0.62, 0.64, 0.70), 200.0),           # dark forged satin graphite
    "caliper": _m((0.02, 0.78, 0.96), (0.70, 0.80, 0.85), 260.0),       # ice-cyan anodised
    "chrome": _m((0.56, 0.54, 0.66), (0.95, 0.93, 1.0), 720.0),         # blued titanium tips
    "carbon": _m((0.045, 0.048, 0.056), (0.62, 0.62, 0.68), 280.0),
    "headlight": _m((0.90, 0.94, 1.00), (1.0, 1.0, 1.0), 720.0, (0.72, 0.80, 0.90)),
    "taillight": _m((0.72, 0.03, 0.03), (0.90, 0.90, 0.90), 500.0, (0.80, 0.03, 0.02)),
    "brake_light": _m((0.95, 0.05, 0.04), (0.90, 0.90, 0.90), 500.0, (1.0, 0.08, 0.04)),
}


def build_car_megacar(out_dir: Path) -> dict:
    b = CarMeshBuilder("car_megacar")

    body = Body()
    body.emit(b)
    build_front(b, body)
    build_sides(b, body)
    build_dorsal(b, body)
    build_tail_aero(b, body)
    tips = build_rear(b)
    build_interior(b)
    build_wheels(b, body)

    info = b.export(out_dir, material_overrides=MATERIAL_OVERRIDES)
    return {
        "dimensions": info["dimensions"],
        "wheels": {
            "wheel_fl": {"center": [-CX_F, R_F, Z_FRONT], "radius": R_F},
            "wheel_fr": {"center": [CX_F, R_F, Z_FRONT], "radius": R_F},
            "wheel_rl": {"center": [-CX_R, R_R, Z_REAR], "radius": R_R},
            "wheel_rr": {"center": [CX_R, R_R, Z_REAR], "radius": R_R},
        },
        "exhaust_tips": tips,
        "triangle_count": info["triangle_count"],
        "groups": info["groups"],
        "dropped_degenerate": info["dropped_degenerate"],
        "obj": info["obj"],
    }


if __name__ == "__main__":
    # Write standalone test exports to a preview dir; run `python tools/generate_models.py` to update bundled assets + metadata.
    res = build_car_megacar(Path("tools/previews/single_models"))
    d = res["dimensions"]
    print(f"car_megacar (preview export) -> {res['obj']}")
    print(f"  size  W {d['width']:.3f}  H {d['height']:.3f}  L {d['length']:.3f}")
    print(f"  min {np.round(d['min'], 3).tolist()}  max {np.round(d['max'], 3).tolist()}")
    print(f"  triangles {res['triangle_count']}  (dropped degenerate: {res['dropped_degenerate']})")
    wheel_tris = sum(v for k, v in res["groups"].items() if k.startswith("wheel_") or k.startswith("caliper"))
    print(f"  body/detail triangles {res['triangle_count'] - wheel_tris}, wheel+caliper triangles {wheel_tris}")
    for g, n in sorted(res["groups"].items()):
        print(f"    {g:<13} {n}")
    print(f"  exhaust tips {res['exhaust_tips']}")

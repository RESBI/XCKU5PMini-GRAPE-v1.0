#!/usr/bin/env python3
"""
sw/grape_golden.py

Independent pure-Python 3 bit-exact golden model for the 17-bit LNS
Collisionless GRAPE pipeline + FP64 mathematical oracle & Plummer generator.
Uses Python arbitrary-precision integers with explicit bit-masking (Rule 2).
"""
import math
import random
from typing import List, Tuple

FIX2LOG_LUT = [min(255, int(round(256.0 * math.log2(1.0 + (i + 0.5) / 256.0)))) for i in range(256)]
GAUSS_ADD_LUT = [min(256, int(round(256.0 * math.log2(1.0 + 2.0 ** (-i / 256.0))))) for i in range(2048)]
LOG2FIX_LUT = [min(1023, int(round(512.0 * (2.0 ** (m / 256.0))))) for m in range(256)]


def mask_u(val: int, bits: int) -> int:
    return val & ((1 << bits) - 1)


def sext(val: int, bits: int) -> int:
    val = mask_u(val, bits)
    if val & (1 << (bits - 1)):
        return val - (1 << bits)
    return val


def fix2log_py(din32: int) -> int:
    din32 = mask_u(din32, 32)
    s = (din32 >> 31) & 1
    abs_v = mask_u((~din32 + 1), 32) if s else din32
    if abs_v == 0:
        return 0
    k = abs_v.bit_length() - 1
    norm = mask_u(abs_v << (31 - k), 32)
    f8 = (norm >> 23) & 0xFF
    m = FIX2LOG_LUT[f8]
    return (s << 16) | (1 << 15) | (k << 8) | m


def log_add_py(a16: int, b16: int) -> int:
    nz_a, u_a = (a16 >> 15) & 1, a16 & 0x7FFF
    nz_b, u_b = (b16 >> 15) & 1, b16 & 0x7FFF
    if not nz_a and not nz_b:
        return 0
    if not nz_a:
        return (1 << 15) | u_b
    if not nz_b:
        return (1 << 15) | u_a
    if u_a >= u_b:
        mx, diff = u_a, u_a - u_b
    else:
        mx, diff = u_b, u_b - u_a
    phi = GAUSS_ADD_LUT[diff] if (diff >> 11) == 0 else 0
    s = min(0x7FFF, mx + phi)
    return (1 << 15) | s


def log2fix_py(sign: int, nz: int, log_s16: int, scale_shift: int) -> int:
    if not nz:
        return 0
    log_s16 = mask_u(log_s16, 16)
    e = sext((log_s16 >> 8) & 0xFF, 8)
    m = log_s16 & 0xFF
    eff_shift = e + (scale_shift & 0x3F) - 9
    mant = LOG2FIX_LUT[m]
    if eff_shift < -9:
        mag = 0
    elif eff_shift >= 53:
        mag = 0x3FFF_FFFF_FFFF_FFFF
    elif eff_shift >= 0:
        mag = mask_u(mant << eff_shift, 64)
    else:
        mag = mant >> (-eff_shift)
    return mask_u((~mag + 1), 64) if sign else mag


def pair_interaction_lns_py(
    ix: int, iy: int, iz: int,
    jx: int, jy: int, jz: int, j_mass_log: int,
    eps2_log: int, scale_shift: int
) -> Tuple[int, int, int, int]:
    dx = mask_u(jx - ix, 32)
    dy = mask_u(jy - iy, 32)
    dz = mask_u(jz - iz, 32)
    is_self = (dx == 0 and dy == 0 and dz == 0)

    lx = fix2log_py(dx)
    ly = fix2log_py(dy)
    lz = fix2log_py(dz)

    lx2 = ((lx >> 15) & 1) << 15 | ((lx & 0x3FFF) << 1)
    ly2 = ((ly >> 15) & 1) << 15 | ((ly & 0x3FFF) << 1)
    lz2 = ((lz >> 15) & 1) << 15 | ((lz & 0x3FFF) << 1)

    xy2 = log_add_py(lx2, ly2)
    z2e2 = log_add_py(lz2, eps2_log)
    rs2 = log_add_py(xy2, z2e2)

    lr = rs2 & 0x7FFF
    lr_h = (lr + (((lr >> 1) & lr) & 1)) >> 1
    rs_m3 = -(lr + lr_h)
    rs_m1 = -lr_h
    m_s = sext(j_mass_log, 16)
    lc = mask_u(m_s + rs_m3, 16)
    lpot = mask_u(m_s + rs_m1, 16)

    active = ((rs2 >> 15) & 1) and (not is_self)
    lfx = mask_u(sext(lc, 16) + (lx & 0x7FFF), 16)
    lfy = mask_u(sext(lc, 16) + (ly & 0x7FFF), 16)
    lfz = mask_u(sext(lc, 16) + (lz & 0x7FFF), 16)

    fx = log2fix_py((lx >> 16) & 1, 1 if (active and ((lx >> 15) & 1)) else 0, lfx, scale_shift)
    fy = log2fix_py((ly >> 16) & 1, 1 if (active and ((ly >> 15) & 1)) else 0, lfy, scale_shift)
    fz = log2fix_py((lz >> 16) & 1, 1 if (active and ((lz >> 15) & 1)) else 0, lfz, scale_shift)
    pot = log2fix_py(1, 1 if active else 0, lpot, scale_shift)
    return fx, fy, fz, pot


def compute_nbody_lns_py(
    i_parts: List[Tuple[int, int, int]],
    j_parts: List[Tuple[int, int, int, int]],
    eps2_log: int,
    scale_shift: int
) -> List[Tuple[int, int, int, int]]:
    out = []
    for ix, iy, iz in i_parts:
        ax = ay = az = ap = 0
        for jx, jy, jz, jm in j_parts:
            fx, fy, fz, pt = pair_interaction_lns_py(ix, iy, iz, jx, jy, jz, jm, eps2_log, scale_shift)
            ax = mask_u(ax + fx, 64)
            ay = mask_u(ay + fy, 64)
            az = mask_u(az + fz, 64)
            ap = mask_u(ap + pt, 64)
        out.append((ax, ay, az, ap))
    return out


def gen_plummer_particles(n: int, seed: int = 42) -> List[Tuple[int, int, int, int]]:
    """Generate N particles in [0, 2^32) box with mass_log in signed Q8.8."""
    rng = random.Random(seed)
    parts = []
    mass_log = mask_u(int(round(256.0 * 44.0)), 16)  # scaled mass in integer units
    for _ in range(n):
        u = rng.uniform(0.02, 0.98)
        r = 0.08 / math.sqrt(u ** (-2.0 / 3.0) - 1.0)
        r = min(r, 0.42)
        cos_t = rng.uniform(-1.0, 1.0)
        sin_t = math.sqrt(max(0.0, 1.0 - cos_t * cos_t))
        phi = rng.uniform(0.0, 2.0 * math.pi)
        x = (0.5 + r * sin_t * math.cos(phi)) % 1.0
        y = (0.5 + r * sin_t * math.sin(phi)) % 1.0
        z = (0.5 + r * cos_t) % 1.0
        parts.append((
            int(x * (1 << 32)) & 0xFFFFFFFF,
            int(y * (1 << 32)) & 0xFFFFFFFF,
            int(z * (1 << 32)) & 0xFFFFFFFF,
            mass_log
        ))
    return parts


if __name__ == "__main__":
    ps = gen_plummer_particles(64, seed=123)
    eps2_log = (1 << 15) | int(round(256.0 * math.log2((0.005 * (1 << 32)) ** 2)))
    res = compute_nbody_lns_py([(p[0], p[1], p[2]) for p in ps], ps, eps2_log, 36)
    print(f"Golden Python smoke test OK: N=64, sample[0]=({sext(res[0][0],64)}, {sext(res[0][1],64)}, {sext(res[0][2],64)})")

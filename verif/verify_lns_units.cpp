// ==============================================================================
// verif/verify_lns_units.cpp
//
// Pillar 1 (rtl-c-python-behavioral-sim):
//   Bit-exact C++17 (-O2) datapath transcription of grape_fix2log, grape_log_add,
//   grape_log2fix, and pair interaction vs FP64 mathematical oracle across:
//   - Exhaustive corner vectors (0, +-1, +-2^k, +-2^k-1, INT32_MIN/MAX, PBC wrap)
//   - 2,000,000 pseudorandom vectors (fixed seed)
//   - N=2,048 Plummer sphere total force RMS error vs FP64 oracle
// ==============================================================================
#include <cmath>
#include <cstdint>
#include <cstdio>
#include <cstdlib>
#include <random>
#include <vector>
#include "grape_luts.hpp"

static inline uint64_t mask_u(int bits) {
    return (bits >= 64) ? ~0ULL : ((1ULL << bits) - 1ULL);
}

static inline int64_t sext(uint64_t val, int bits) {
    uint64_t m = mask_u(bits);
    val &= m;
    uint64_t sb = 1ULL << (bits - 1);
    return (val & sb) ? static_cast<int64_t>(val | ~m) : static_cast<int64_t>(val);
}

// Exact transcription of rtl/grape_fix2log.v
static inline uint32_t rtl_fix2log(uint32_t din) {
    uint32_t s = (din >> 31) & 1u;
    uint32_t abs_v = s ? ((~din + 1u) & 0xFFFFFFFFu) : din;
    if (abs_v == 0u) return 0u;
    uint32_t k = 0u;
    for (uint32_t b = 0; b < 32; ++b) {
        if ((abs_v >> b) & 1u) k = b;
    }
    uint32_t norm = (abs_v << (31u - k)) & 0xFFFFFFFFu;
    uint32_t f8 = (norm >> 23) & 0xFFu;
    uint32_t m = LUT_FIX2LOG[f8];
    return (s << 16) | (1u << 15) | ((k & 0x7Fu) << 8) | m;
}

// Exact transcription of rtl/grape_log_add.v
static inline uint16_t rtl_log_add(uint16_t a_in, uint16_t b_in) {
    bool nz_a = (a_in >> 15) & 1u;
    bool nz_b = (b_in >> 15) & 1u;
    uint16_t u_a = a_in & 0x7FFFu;
    uint16_t u_b = b_in & 0x7FFFu;
    if (!nz_a && !nz_b) return 0u;
    if (!nz_a) return (1u << 15) | u_b;
    if (!nz_b) return (1u << 15) | u_a;
    uint16_t mx = (u_a >= u_b) ? u_a : u_b;
    uint16_t diff = (u_a >= u_b) ? (u_a - u_b) : (u_b - u_a);
    uint16_t phi = ((diff >> 11) == 0u) ? LUT_GAUSS_ADD[diff & 0x7FFu] : 0u;
    uint32_t sum = static_cast<uint32_t>(mx) + static_cast<uint32_t>(phi);
    uint16_t sat = (sum > 0x7FFFu) ? 0x7FFFu : static_cast<uint16_t>(sum);
    return (1u << 15) | sat;
}

// Exact transcription of rtl/grape_log2fix.v
static inline uint64_t rtl_log2fix(bool sign_in, bool nz_in, uint16_t log_in, uint8_t scale_shift) {
    if (!nz_in) return 0ULL;
    int64_t exp_s = sext((log_in >> 8) & 0xFFu, 8);
    int64_t eff_shift = exp_s + static_cast<int64_t>(scale_shift & 0x3Fu) - 9;
    uint64_t mant = LUT_LOG2FIX[log_in & 0xFFu];
    uint64_t mag = 0ULL;
    if (eff_shift < -9) {
        mag = 0ULL;
    } else if (eff_shift >= 53) {
        mag = 0x3FFFFFFFFFFFFFFFULL;
    } else if (eff_shift >= 0) {
        mag = mant << static_cast<unsigned>(eff_shift);
    } else {
        mag = mant >> static_cast<unsigned>(-eff_shift);
    }
    return sign_in ? (~mag + 1ULL) : mag;
}

struct PairOut { uint64_t fx, fy, fz, pot; };

static inline PairOut rtl_pair(uint32_t ix, uint32_t iy, uint32_t iz,
                               uint32_t jx, uint32_t jy, uint32_t jz,
                               uint16_t j_mass_log, uint16_t eps2_log, uint8_t scale_shift) {
    uint32_t dx = jx - ix;
    uint32_t dy = jy - iy;
    uint32_t dz = jz - iz;
    bool self = (dx == 0u && dy == 0u && dz == 0u);

    uint32_t lx = rtl_fix2log(dx);
    uint32_t ly = rtl_fix2log(dy);
    uint32_t lz = rtl_fix2log(dz);

    uint16_t lx2 = static_cast<uint16_t>(((lx >> 15) & 1u) << 15 | ((lx & 0x3FFFu) << 1));
    uint16_t ly2 = static_cast<uint16_t>(((ly >> 15) & 1u) << 15 | ((ly & 0x3FFFu) << 1));
    uint16_t lz2 = static_cast<uint16_t>(((lz >> 15) & 1u) << 15 | ((lz & 0x3FFFu) << 1));

    uint16_t xy2  = rtl_log_add(lx2, ly2);
    uint16_t z2e2 = rtl_log_add(lz2, eps2_log);
    uint16_t rs2  = rtl_log_add(xy2, z2e2);

    uint16_t lr   = rs2 & 0x7FFFu;
    uint16_t lr_h = (lr + ((lr >> 1) & lr & 1u)) >> 1;
    int16_t rs_m3 = static_cast<int16_t>(-static_cast<int32_t>(lr + lr_h));
    int16_t rs_m1 = static_cast<int16_t>(-static_cast<int32_t>(lr_h));
    int16_t m_s   = static_cast<int16_t>(j_mass_log);
    int16_t lc    = static_cast<int16_t>(m_s + rs_m3);
    int16_t lpot  = static_cast<int16_t>(m_s + rs_m1);

    bool active = ((rs2 >> 15) & 1u) && !self;
    uint16_t lfx = static_cast<uint16_t>(lc + static_cast<int16_t>(lx & 0x7FFFu));
    uint16_t lfy = static_cast<uint16_t>(lc + static_cast<int16_t>(ly & 0x7FFFu));
    uint16_t lfz = static_cast<uint16_t>(lc + static_cast<int16_t>(lz & 0x7FFFu));

    PairOut o;
    o.fx  = rtl_log2fix((lx >> 16) & 1u, active && ((lx >> 15) & 1u), lfx, scale_shift);
    o.fy  = rtl_log2fix((ly >> 16) & 1u, active && ((ly >> 15) & 1u), lfy, scale_shift);
    o.fz  = rtl_log2fix((lz >> 16) & 1u, active && ((lz >> 15) & 1u), lfz, scale_shift);
    o.pot = rtl_log2fix(true,            active,                      static_cast<uint16_t>(lpot), scale_shift);
    return o;
}

int main() {
    std::mt19937_64 rng(20261125ULL);

    // 1. Exhaustive corner checks for Fix2Log, LogAdd, Log2Fix, Self-Interaction, PBC Wrap
    int corner_err = 0;
    std::vector<uint32_t> corners = {
        0u, 1u, 2u, 0xFFFFFFFFu, 0xFFFFFFFEu, 0x80000000u, 0x7FFFFFFFu,
        0x55555555u, 0xAAAAAAAAu
    };
    for (int k = 0; k < 31; ++k) {
        corners.push_back(1u << k);
        corners.push_back((1u << k) - 1u);
        corners.push_back(static_cast<uint32_t>(-(1LL << k)));
    }
    for (uint32_t v : corners) {
        uint32_t l = rtl_fix2log(v);
        if (v == 0u) {
            if (l != 0u) corner_err++;
        } else {
            double ref = std::log2(std::fabs(static_cast<double>(static_cast<int32_t>(v))));
            double got = static_cast<double>(l & 0x7FFFu) / 256.0;
            if (std::fabs(got - ref) > 0.008) corner_err++;
        }
    }
    // Check LogAdd d=0 exact carry (Phi(0)=256 -> +1.0)
    uint16_t la0 = rtl_log_add(0x8000u | (10u << 8), 0x8000u | (10u << 8));
    if (la0 != (0x8000u | (11u << 8))) corner_err++;
    // Check self-interaction strictly zero
    PairOut self_o = rtl_pair(12345u, 67890u, 11111u, 12345u, 67890u, 11111u, 44 * 256, 0xAC00u, 36);
    if (self_o.fx != 0 || self_o.fy != 0 || self_o.fz != 0 || self_o.pot != 0) corner_err++;
    // Check PBC minimum-image wrap: jx=10, ix=0xFFFFFFF6 (-10) -> dx = +20
    PairOut pbc_o = rtl_pair(0xFFFFFFF6u, 0u, 0u, 10u, 0u, 0u, 44 * 256, 0x8400u, 36);
    if (static_cast<int64_t>(pbc_o.fx) <= 0) corner_err++;

    // 2. 2,000,000 random vectors for Fix2Log + LogAdd + Log2Fix + Pairwise Force RMS
    const int N_VEC = 2000000;
    double sum_sq_err = 0.0;
    double sum_sq_ref = 0.0;
    uint16_t eps2_log = static_cast<uint16_t>(0x8000u | static_cast<uint16_t>(std::llround(256.0 * std::log2(std::pow(0.005 * 4294967296.0, 2.0)))));
    double eps2_fp = std::pow(0.005 * 4294967296.0, 2.0);
    uint16_t m_log = static_cast<uint16_t>(44 * 256);
    double m_fp = std::pow(2.0, 44.0);
    uint8_t scale_shift = 36;
    double scale_fp = std::pow(2.0, static_cast<double>(scale_shift));

    for (int i = 0; i < N_VEC; ++i) {
        uint32_t ix = static_cast<uint32_t>(rng());
        uint32_t iy = static_cast<uint32_t>(rng());
        uint32_t iz = static_cast<uint32_t>(rng());
        uint32_t jx = static_cast<uint32_t>(rng());
        uint32_t jy = static_cast<uint32_t>(rng());
        uint32_t jz = static_cast<uint32_t>(rng());
        PairOut o = rtl_pair(ix, iy, iz, jx, jy, jz, m_log, eps2_log, scale_shift);

        double dx = static_cast<double>(static_cast<int32_t>(jx - ix));
        double dy = static_cast<double>(static_cast<int32_t>(jy - iy));
        double dz = static_cast<double>(static_cast<int32_t>(jz - iz));
        double rs2 = dx * dx + dy * dy + dz * dz + eps2_fp;
        double inv_r3 = m_fp / (rs2 * std::sqrt(rs2));
        double rfx = dx * inv_r3;
        double rfy = dy * inv_r3;
        double rfz = dz * inv_r3;

        double gfx = static_cast<double>(static_cast<int64_t>(o.fx)) / scale_fp;
        double gfy = static_cast<double>(static_cast<int64_t>(o.fy)) / scale_fp;
        double gfz = static_cast<double>(static_cast<int64_t>(o.fz)) / scale_fp;

        double e2 = (gfx - rfx)*(gfx - rfx) + (gfy - rfy)*(gfy - rfy) + (gfz - rfz)*(gfz - rfz);
        double f2 = rfx*rfx + rfy*rfy + rfz*rfz;
        if (f2 > 0.0) {
            sum_sq_err += e2 / f2;
            sum_sq_ref += 1.0;
        }
    }
    double pairwise_rms = std::sqrt(sum_sq_err / sum_sq_ref);

    // 3. N=2048 Plummer sphere total force RMS vs FP64 oracle
    const int N_PLUM = 2048;
    std::vector<uint32_t> px(N_PLUM), py(N_PLUM), pz(N_PLUM);
    std::uniform_real_distribution<double> u01(0.02, 0.98);
    std::uniform_real_distribution<double> ucos(-1.0, 1.0);
    std::uniform_real_distribution<double> uphi(0.0, 2.0 * M_PI);
    for (int i = 0; i < N_PLUM; ++i) {
        double r = std::min(0.42, 0.08 / std::sqrt(std::pow(u01(rng), -2.0/3.0) - 1.0));
        double ct = ucos(rng), st = std::sqrt(std::max(0.0, 1.0 - ct*ct)), ph = uphi(rng);
        px[i] = static_cast<uint32_t>(std::fmod(0.5 + r*st*std::cos(ph) + 1.0, 1.0) * 4294967296.0);
        py[i] = static_cast<uint32_t>(std::fmod(0.5 + r*st*std::sin(ph) + 1.0, 1.0) * 4294967296.0);
        pz[i] = static_cast<uint32_t>(std::fmod(0.5 + r*ct + 1.0, 1.0) * 4294967296.0);
    }

    double tot_e2 = 0.0, tot_f2 = 0.0;
    for (int i = 0; i < N_PLUM; ++i) {
        uint64_t ax = 0, ay = 0, az = 0;
        double rx = 0, ry = 0, rz = 0;
        for (int j = 0; j < N_PLUM; ++j) {
            PairOut o = rtl_pair(px[i], py[i], pz[i], px[j], py[j], pz[j], m_log, eps2_log, scale_shift);
            ax += o.fx; ay += o.fy; az += o.fz;
            if (i != j) {
                double dx = static_cast<double>(static_cast<int32_t>(px[j] - px[i]));
                double dy = static_cast<double>(static_cast<int32_t>(py[j] - py[i]));
                double dz = static_cast<double>(static_cast<int32_t>(pz[j] - pz[i]));
                double rs2 = dx*dx + dy*dy + dz*dz + eps2_fp;
                double inv_r3 = m_fp / (rs2 * std::sqrt(rs2));
                rx += dx * inv_r3; ry += dy * inv_r3; rz += dz * inv_r3;
            }
        }
        double gx = static_cast<double>(static_cast<int64_t>(ax)) / scale_fp;
        double gy = static_cast<double>(static_cast<int64_t>(ay)) / scale_fp;
        double gz = static_cast<double>(static_cast<int64_t>(az)) / scale_fp;
        tot_e2 += (gx-rx)*(gx-rx) + (gy-ry)*(gy-ry) + (gz-rz)*(gz-rz);
        tot_f2 += rx*rx + ry*ry + rz*rz;
    }
    double total_force_rms = std::sqrt(tot_e2 / tot_f2);

    std::printf("[PILLAR 1: C++17 LNS DATAPATH VERIFICATION]\n");
    std::printf("  Corner checks errors     : %d (expected 0)\n", corner_err);
    std::printf("  Random vectors tested    : %d\n", N_VEC);
    std::printf("  Pairwise force RMS error : %.4f%% (GRAPE-5 target <= 0.35%%)\n", pairwise_rms * 100.0);
    std::printf("  Plummer N=%d total RMS : %.4f%% (physical relax noise = 2.21%%, target <= 0.10%%)\n", N_PLUM, total_force_rms * 100.0);

    bool pass = (corner_err == 0) && (pairwise_rms < 0.0035) && (total_force_rms < 0.0010);
    std::printf("  RESULT: %s\n", pass ? "PASS" : "FAIL");
    return pass ? 0 : 1;
}

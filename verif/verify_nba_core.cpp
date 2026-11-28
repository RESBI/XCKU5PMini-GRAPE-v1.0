// ==============================================================================
// verif/verify_nba_core.cpp
//
// Pillar 2 (rtl-c-python-behavioral-sim):
//   Strict Two-Phase NBA (cur -> nxt) cycle-accurate behavioral transcription
//   of grape_lns_pipe + grape_pipe_array (64 pipes x 8-way VMP = 512 virtual
//   pipes, 3-stage Fix2Log, 3-stage DOA_REG=1 LogAdd, 4-stage Log2Fix,
//   3-stage pipelined RAM32M S7a->S7b->S7c accumulator, 8-cycle sequential
//   clear sweep, 4-cycle cluster-registered readout mux, 1-cycle URAM prefetch).
// ==============================================================================
#include <array>
#include <cmath>
#include <cstdint>
#include <cstdio>
#include <cstring>
#include <memory>
#include <random>
#include <vector>
#include "grape_luts.hpp"

static constexpr int NUM_PIPES = 64;
static constexpr int VMP_WAYS  = 8;
static constexpr int BATCH_I   = NUM_PIPES * VMP_WAYS; // 512
static constexpr int NUM_CLUST = (NUM_PIPES + 7) / 8;

static inline uint64_t mask_u(int bits) { return (bits >= 64) ? ~0ULL : ((1ULL << bits) - 1ULL); }
static inline int64_t sext(uint64_t val, int bits) {
    uint64_t m = mask_u(bits); val &= m;
    uint64_t sb = 1ULL << (bits - 1);
    return (val & sb) ? static_cast<int64_t>(val | ~m) : static_cast<int64_t>(val);
}

struct Fix2LogState {
    bool s1a_sign = false, s1a_nz = false;
    uint8_t s1a_k = 0;
    uint32_t s1a_abs = 0;
    bool s1b_sign = false, s1b_nz = false;
    uint8_t s1b_k = 0, s1b_f8 = 0;
    uint32_t dout = 0;
};

static inline void step_fix2log(const Fix2LogState& cur, Fix2LogState& nxt, bool rstn, uint32_t din) {
    if (!rstn) { nxt = Fix2LogState{}; return; }
    bool w_sign = (din >> 31) & 1u;
    uint32_t w_abs = w_sign ? (~din + 1u) : din;
    bool w_nz = (w_abs != 0u);
    uint8_t w_k = 0;
    for (int b = 0; b < 32; ++b) if ((w_abs >> b) & 1u) w_k = static_cast<uint8_t>(b);
    nxt.s1a_sign = w_sign; nxt.s1a_nz = w_nz; nxt.s1a_k = w_k; nxt.s1a_abs = w_abs;

    uint32_t w_norm = cur.s1a_abs << (31u - cur.s1a_k);
    nxt.s1b_sign = cur.s1a_sign; nxt.s1b_nz = cur.s1a_nz; nxt.s1b_k = cur.s1a_k;
    nxt.s1b_f8   = static_cast<uint8_t>((w_norm >> 23) & 0xFFu);

    uint8_t w_m = LUT_FIX2LOG[cur.s1b_f8];
    nxt.dout = cur.s1b_nz ? ((uint32_t(cur.s1b_sign) << 16) | (1u << 15) | (uint32_t(cur.s1b_k) << 8) | w_m) : 0u;
}

struct LogAddState {
    bool s1_nz = false, s1_in_range = false;
    uint16_t s1_max = 0, s1_phi_raw = 0;
    bool s2_nz = false, s2_in_range = false;
    uint16_t s2_max = 0, s2_phi_raw = 0;
    uint16_t sum_out = 0;
};

static inline void step_log_add(const LogAddState& cur, LogAddState& nxt, bool rstn, uint16_t a_in, uint16_t b_in) {
    bool nz_a = (a_in >> 15) & 1u, nz_b = (b_in >> 15) & 1u;
    uint16_t u_a = a_in & 0x7FFFu, u_b = b_in & 0x7FFFu;
    uint16_t d_ab = static_cast<uint16_t>(u_a - u_b);
    uint16_t d_ba = static_cast<uint16_t>(u_b - u_a);
    bool a_ge_b = ((d_ab >> 15) & 1u) == 0u;
    uint16_t w_max = (!nz_a) ? u_b : ((!nz_b) ? u_a : (a_ge_b ? u_a : u_b));
    uint16_t w_diff = a_ge_b ? (d_ab & 0x7FFFu) : (d_ba & 0x7FFFu);
    bool w_in_range = nz_a && nz_b && ((w_diff >> 11) == 0u);

    nxt.s1_phi_raw = LUT_GAUSS_ADD[w_diff & 0x7FFu];
    nxt.s2_phi_raw = cur.s1_phi_raw;

    if (!rstn) {
        nxt.s1_nz = false; nxt.s1_in_range = false; nxt.s1_max = 0;
        nxt.s2_nz = false; nxt.s2_in_range = false; nxt.s2_max = 0;
        nxt.sum_out = 0;
        return;
    }

    nxt.s1_nz = nz_a || nz_b; nxt.s1_in_range = w_in_range; nxt.s1_max = w_max;
    nxt.s2_nz = cur.s1_nz;    nxt.s2_in_range = cur.s1_in_range; nxt.s2_max = cur.s1_max;

    uint16_t w_phi = cur.s2_in_range ? cur.s2_phi_raw : 0u;
    uint32_t w_sum_ext = static_cast<uint32_t>(cur.s2_max) + static_cast<uint32_t>(w_phi);
    uint16_t w_sum_sat = (w_sum_ext > 0x7FFFu) ? 0x7FFFu : static_cast<uint16_t>(w_sum_ext);
    nxt.sum_out = cur.s2_nz ? (0x8000u | w_sum_sat) : 0u;
}

struct Log2FixState {
    bool s1_sign = false, s1_nz = false;
    int16_t s1_shift = 0;
    uint16_t s1_mant = 0;
    bool s2_sign = false, s2_nz = false;
    int16_t s2_shift = 0;
    uint16_t s2_mant = 0;
    bool s3_sign = false;
    uint64_t s3_mag = 0;
    uint64_t fix_out = 0;
};

static inline void step_log2fix(const Log2FixState& cur, Log2FixState& nxt, bool rstn,
                                bool sign_in, bool nz_in, uint16_t log_in, uint8_t scale_shift) {
    nxt.s1_mant = LUT_LOG2FIX[log_in & 0xFFu];
    nxt.s2_mant = cur.s1_mant;

    if (!rstn) {
        nxt.s1_sign = false; nxt.s1_nz = false; nxt.s1_shift = 0;
        nxt.s2_sign = false; nxt.s2_nz = false; nxt.s2_shift = 0;
        nxt.s3_sign = false; nxt.s3_mag = 0;
        nxt.fix_out = 0;
        return;
    }

    int16_t w_exp = static_cast<int16_t>(sext((log_in >> 8) & 0xFFu, 8));
    nxt.s1_sign  = sign_in;
    nxt.s1_nz    = nz_in;
    nxt.s1_shift = static_cast<int16_t>(w_exp + static_cast<int16_t>(scale_shift & 0x3Fu) - 9);

    nxt.s2_sign  = cur.s1_sign;
    nxt.s2_nz    = cur.s1_nz;
    nxt.s2_shift = cur.s1_shift;

    uint64_t w_mag = 0;
    if (!cur.s2_nz || cur.s2_shift < -9) w_mag = 0;
    else if (cur.s2_shift >= 53) w_mag = 0x3FFFFFFFFFFFFFFFULL;
    else if (cur.s2_shift >= 0) w_mag = static_cast<uint64_t>(cur.s2_mant) << static_cast<unsigned>(cur.s2_shift);
    else w_mag = static_cast<uint64_t>(cur.s2_mant) >> static_cast<unsigned>(-cur.s2_shift);
    nxt.s3_sign = cur.s2_sign;
    nxt.s3_mag  = w_mag;

    nxt.fix_out = cur.s3_sign ? (~cur.s3_mag + 1ULL) : cur.s3_mag;
}

struct PipeState {
    uint32_t reg_ix[VMP_WAYS]{}, reg_iy[VMP_WAYS]{}, reg_iz[VMP_WAYS]{};
    bool s1_valid = false, s1_self = false;
    uint8_t s1_vmp = 0;
    uint32_t s1_dx = 0, s1_dy = 0, s1_dz = 0;
    uint16_t s1_mass = 0;
    Fix2LogState f2l_x, f2l_y, f2l_z;
    bool sb_valid[15]{};
    uint8_t sb_vmp[15]{};
    uint16_t sb_mass[9]{};
    bool sb_self[10]{};
    uint32_t dl_lx[7]{}, dl_ly[7]{}, dl_lz[7]{};
    LogAddState la_xy, la_ze, la_r2;
    int16_t s4_lc = 0, s4_lpot = 0;
    bool s4_nz = false;
    bool s5_sx = false, s5_sy = false, s5_sz = false;
    bool s5_nzx = false, s5_nzy = false, s5_nzz = false, s5_nzp = false;
    uint16_t s5_lfx = 0, s5_lfy = 0, s5_lfz = 0, s5_lpot = 0;
    Log2FixState l2f_x, l2f_y, l2f_z, l2f_p;
    uint32_t acc_fx_lo[VMP_WAYS]{}, acc_fx_hi[VMP_WAYS]{};
    uint32_t acc_fy_lo[VMP_WAYS]{}, acc_fy_hi[VMP_WAYS]{};
    uint32_t acc_fz_lo[VMP_WAYS]{}, acc_fz_hi[VMP_WAYS]{};
    uint32_t acc_pt_lo[VMP_WAYS]{}, acc_pt_hi[VMP_WAYS]{};
    bool clr_busy = false;
    uint8_t clr_idx = 0;
    // S7a (T+17)
    bool s7a_valid = false;
    uint8_t s7a_vmp = 0;
    uint32_t s7a_rd_fx_lo = 0, s7a_rd_fy_lo = 0, s7a_rd_fz_lo = 0, s7a_rd_pt_lo = 0;
    uint64_t s7a_s6_fx = 0, s7a_s6_fy = 0, s7a_s6_fz = 0, s7a_s6_pt = 0;
    // S7b (T+18)
    bool s7b_valid = false;
    uint8_t s7b_vmp = 0;
    uint32_t s7b_rd_fx_hi = 0, s7b_rd_fy_hi = 0, s7b_rd_fz_hi = 0, s7b_rd_pt_hi = 0;
    uint32_t s7b_fx_hi_in = 0, s7b_fy_hi_in = 0, s7b_fz_hi_in = 0, s7b_pt_hi_in = 0;
    bool s7b_fx_cy = false, s7b_fy_cy = false, s7b_fz_cy = false, s7b_pt_cy = false;
};

static inline void pipe_readout_reg(const PipeState& cur,
                                    uint64_t& fx, uint64_t& fy, uint64_t& fz, uint64_t& pot) {
    fx  = (uint64_t(cur.s7b_rd_fx_hi) << 32) | cur.s7a_rd_fx_lo;
    fy  = (uint64_t(cur.s7b_rd_fy_hi) << 32) | cur.s7a_rd_fy_lo;
    fz  = (uint64_t(cur.s7b_rd_fz_hi) << 32) | cur.s7a_rd_fz_lo;
    pot = (uint64_t(cur.s7b_rd_pt_hi) << 32) | cur.s7a_rd_pt_lo;
}

static inline void step_pipe(const PipeState& cur, PipeState& nxt, bool rstn,
                             bool i_wr_en, uint8_t i_wr_addr, uint32_t ix, uint32_t iy, uint32_t iz,
                             bool acc_clr, uint8_t acc_rd_addr, uint16_t eps2_log, uint8_t scale_shift,
                             bool j_valid, uint8_t vmp_sel, uint32_t jx, uint32_t jy, uint32_t jz, uint16_t jm) {
    nxt = cur;
    if (i_wr_en) {
        nxt.reg_ix[i_wr_addr] = ix;
        nxt.reg_iy[i_wr_addr] = iy;
        nxt.reg_iz[i_wr_addr] = iz;
    }

    // RAM32M accumulator writes (S7b writes lo, S7c writes hi, no reset)
    uint64_t sx = uint64_t(cur.s7a_rd_fx_lo) + (cur.s7a_s6_fx & 0xFFFFFFFFULL);
    uint64_t sy = uint64_t(cur.s7a_rd_fy_lo) + (cur.s7a_s6_fy & 0xFFFFFFFFULL);
    uint64_t sz = uint64_t(cur.s7a_rd_fz_lo) + (cur.s7a_s6_fz & 0xFFFFFFFFULL);
    uint64_t sp = uint64_t(cur.s7a_rd_pt_lo) + (cur.s7a_s6_pt & 0xFFFFFFFFULL);

    if (cur.clr_busy || cur.s7a_valid) {
        uint8_t wa = cur.clr_busy ? cur.clr_idx : cur.s7a_vmp;
        nxt.acc_fx_lo[wa] = cur.clr_busy ? 0u : uint32_t(sx);
        nxt.acc_fy_lo[wa] = cur.clr_busy ? 0u : uint32_t(sy);
        nxt.acc_fz_lo[wa] = cur.clr_busy ? 0u : uint32_t(sz);
        nxt.acc_pt_lo[wa] = cur.clr_busy ? 0u : uint32_t(sp);
    }
    if (cur.clr_busy || cur.s7b_valid) {
        uint8_t wa = cur.clr_busy ? cur.clr_idx : cur.s7b_vmp;
        nxt.acc_fx_hi[wa] = cur.clr_busy ? 0u : (cur.s7b_rd_fx_hi + cur.s7b_fx_hi_in + uint32_t(cur.s7b_fx_cy));
        nxt.acc_fy_hi[wa] = cur.clr_busy ? 0u : (cur.s7b_rd_fy_hi + cur.s7b_fy_hi_in + uint32_t(cur.s7b_fy_cy));
        nxt.acc_fz_hi[wa] = cur.clr_busy ? 0u : (cur.s7b_rd_fz_hi + cur.s7b_fz_hi_in + uint32_t(cur.s7b_fz_cy));
        nxt.acc_pt_hi[wa] = cur.clr_busy ? 0u : (cur.s7b_rd_pt_hi + cur.s7b_pt_hi_in + uint32_t(cur.s7b_pt_cy));
    }

    if (!rstn) {
        PipeState z{};
        std::memcpy(z.reg_ix, nxt.reg_ix, sizeof(z.reg_ix));
        std::memcpy(z.reg_iy, nxt.reg_iy, sizeof(z.reg_iy));
        std::memcpy(z.reg_iz, nxt.reg_iz, sizeof(z.reg_iz));
        std::memcpy(z.acc_fx_lo, nxt.acc_fx_lo, sizeof(z.acc_fx_lo));
        std::memcpy(z.acc_fx_hi, nxt.acc_fx_hi, sizeof(z.acc_fx_hi));
        std::memcpy(z.acc_fy_lo, nxt.acc_fy_lo, sizeof(z.acc_fy_lo));
        std::memcpy(z.acc_fy_hi, nxt.acc_fy_hi, sizeof(z.acc_fy_hi));
        std::memcpy(z.acc_fz_lo, nxt.acc_fz_lo, sizeof(z.acc_fz_lo));
        std::memcpy(z.acc_fz_hi, nxt.acc_fz_hi, sizeof(z.acc_fz_hi));
        std::memcpy(z.acc_pt_lo, nxt.acc_pt_lo, sizeof(z.acc_pt_lo));
        std::memcpy(z.acc_pt_hi, nxt.acc_pt_hi, sizeof(z.acc_pt_hi));
        nxt = z;
        return;
    }

    // S1
    uint32_t w_dx = jx - cur.reg_ix[vmp_sel];
    uint32_t w_dy = jy - cur.reg_iy[vmp_sel];
    uint32_t w_dz = jz - cur.reg_iz[vmp_sel];
    nxt.s1_valid = j_valid; nxt.s1_vmp = vmp_sel;
    nxt.s1_dx = w_dx; nxt.s1_dy = w_dy; nxt.s1_dz = w_dz;
    nxt.s1_mass = jm;
    nxt.s1_self = (w_dx == 0u && w_dy == 0u && w_dz == 0u);

    // S2
    step_fix2log(cur.f2l_x, nxt.f2l_x, rstn, cur.s1_dx);
    step_fix2log(cur.f2l_y, nxt.f2l_y, rstn, cur.s1_dy);
    step_fix2log(cur.f2l_z, nxt.f2l_z, rstn, cur.s1_dz);

    // Sideband
    nxt.sb_valid[0] = cur.s1_valid; nxt.sb_vmp[0] = cur.s1_vmp;
    nxt.sb_mass[0]  = cur.s1_mass;  nxt.sb_self[0] = cur.s1_self;
    for (int k = 1; k <= 14; ++k) { nxt.sb_valid[k] = cur.sb_valid[k-1]; nxt.sb_vmp[k] = cur.sb_vmp[k-1]; }
    for (int k = 1; k <= 8;  ++k) nxt.sb_mass[k] = cur.sb_mass[k-1];
    for (int k = 1; k <= 9;  ++k) nxt.sb_self[k] = cur.sb_self[k-1];

    nxt.dl_lx[0] = cur.f2l_x.dout; nxt.dl_ly[0] = cur.f2l_y.dout; nxt.dl_lz[0] = cur.f2l_z.dout;
    for (int k = 1; k < 7; ++k) {
        nxt.dl_lx[k] = cur.dl_lx[k-1]; nxt.dl_ly[k] = cur.dl_ly[k-1]; nxt.dl_lz[k] = cur.dl_lz[k-1];
    }

    // S3a & S3b
    uint16_t w_lx2 = static_cast<uint16_t>(((cur.f2l_x.dout >> 15) & 1u) << 15 | ((cur.f2l_x.dout & 0x3FFFu) << 1));
    uint16_t w_ly2 = static_cast<uint16_t>(((cur.f2l_y.dout >> 15) & 1u) << 15 | ((cur.f2l_y.dout & 0x3FFFu) << 1));
    uint16_t w_lz2 = static_cast<uint16_t>(((cur.f2l_z.dout >> 15) & 1u) << 15 | ((cur.f2l_z.dout & 0x3FFFu) << 1));
    step_log_add(cur.la_xy, nxt.la_xy, rstn, w_lx2, w_ly2);
    step_log_add(cur.la_ze, nxt.la_ze, rstn, w_lz2, eps2_log);
    step_log_add(cur.la_r2, nxt.la_r2, rstn, cur.la_xy.sum_out, cur.la_ze.sum_out);

    // S4
    uint16_t w_lr = cur.la_r2.sum_out & 0x7FFFu;
    uint16_t w_lr_h = (w_lr + ((w_lr >> 1) & w_lr & 1u)) >> 1;
    int16_t w_rs_m3 = static_cast<int16_t>(-static_cast<int32_t>(w_lr + w_lr_h));
    int16_t w_rs_m1 = static_cast<int16_t>(-static_cast<int32_t>(w_lr_h));
    nxt.s4_lc   = static_cast<int16_t>(static_cast<int16_t>(cur.sb_mass[8]) + w_rs_m3);
    nxt.s4_lpot = static_cast<int16_t>(static_cast<int16_t>(cur.sb_mass[8]) + w_rs_m1);
    nxt.s4_nz   = (cur.la_r2.sum_out >> 15) & 1u;

    // S5
    bool w_act = cur.s4_nz && !cur.sb_self[9];
    nxt.s5_sx   = (cur.dl_lx[6] >> 16) & 1u;
    nxt.s5_sy   = (cur.dl_ly[6] >> 16) & 1u;
    nxt.s5_sz   = (cur.dl_lz[6] >> 16) & 1u;
    nxt.s5_nzx  = w_act && ((cur.dl_lx[6] >> 15) & 1u);
    nxt.s5_nzy  = w_act && ((cur.dl_ly[6] >> 15) & 1u);
    nxt.s5_nzz  = w_act && ((cur.dl_lz[6] >> 15) & 1u);
    nxt.s5_nzp  = w_act;
    nxt.s5_lfx  = static_cast<uint16_t>(cur.s4_lc + static_cast<int16_t>(cur.dl_lx[6] & 0x7FFFu));
    nxt.s5_lfy  = static_cast<uint16_t>(cur.s4_lc + static_cast<int16_t>(cur.dl_ly[6] & 0x7FFFu));
    nxt.s5_lfz  = static_cast<uint16_t>(cur.s4_lc + static_cast<int16_t>(cur.dl_lz[6] & 0x7FFFu));
    nxt.s5_lpot = static_cast<uint16_t>(cur.s4_lpot);

    // S6
    step_log2fix(cur.l2f_x, nxt.l2f_x, rstn, cur.s5_sx, cur.s5_nzx, cur.s5_lfx,  scale_shift);
    step_log2fix(cur.l2f_y, nxt.l2f_y, rstn, cur.s5_sy, cur.s5_nzy, cur.s5_lfy,  scale_shift);
    step_log2fix(cur.l2f_z, nxt.l2f_z, rstn, cur.s5_sz, cur.s5_nzz, cur.s5_lfz,  scale_shift);
    step_log2fix(cur.l2f_p, nxt.l2f_p, rstn, true,      cur.s5_nzp, cur.s5_lpot, scale_shift);

    // Always capture registered RAM32M reads (also drives idle readout)
    bool w_s6_v = cur.sb_valid[14];
    uint8_t w_s6_vmp = cur.sb_vmp[14];
    uint8_t lo_r = w_s6_v ? w_s6_vmp : acc_rd_addr;
    uint8_t hi_r = cur.s7a_valid ? cur.s7a_vmp : acc_rd_addr;
    nxt.s7a_rd_fx_lo = cur.acc_fx_lo[lo_r];
    nxt.s7a_rd_fy_lo = cur.acc_fy_lo[lo_r];
    nxt.s7a_rd_fz_lo = cur.acc_fz_lo[lo_r];
    nxt.s7a_rd_pt_lo = cur.acc_pt_lo[lo_r];
    nxt.s7b_rd_fx_hi = cur.acc_fx_hi[hi_r];
    nxt.s7b_rd_fy_hi = cur.acc_fy_hi[hi_r];
    nxt.s7b_rd_fz_hi = cur.acc_fz_hi[hi_r];
    nxt.s7b_rd_pt_hi = cur.acc_pt_hi[hi_r];

    if (acc_clr) {
        nxt.clr_busy  = true;
        nxt.clr_idx   = 0;
        nxt.s7a_valid = false;
        nxt.s7b_valid = false;
    } else {
        if (cur.clr_busy) {
            if (cur.clr_idx == VMP_WAYS - 1) {
                nxt.clr_busy = false;
                nxt.clr_idx  = 0;
            } else {
                nxt.clr_idx  = cur.clr_idx + 1;
            }
        }
        nxt.s7a_valid = w_s6_v;
        nxt.s7a_vmp   = w_s6_vmp;
        if (w_s6_v) {
            nxt.s7a_s6_fx = cur.l2f_x.fix_out;
            nxt.s7a_s6_fy = cur.l2f_y.fix_out;
            nxt.s7a_s6_fz = cur.l2f_z.fix_out;
            nxt.s7a_s6_pt = cur.l2f_p.fix_out;
        }
        nxt.s7b_valid = cur.s7a_valid;
        nxt.s7b_vmp   = cur.s7a_vmp;
        if (cur.s7a_valid) {
            nxt.s7b_fx_cy = (sx >> 32) & 1u; nxt.s7b_fx_hi_in = uint32_t(cur.s7a_s6_fx >> 32);
            nxt.s7b_fy_cy = (sy >> 32) & 1u; nxt.s7b_fy_hi_in = uint32_t(cur.s7a_s6_fy >> 32);
            nxt.s7b_fz_cy = (sz >> 32) & 1u; nxt.s7b_fz_hi_in = uint32_t(cur.s7a_s6_fz >> 32);
            nxt.s7b_pt_cy = (sp >> 32) & 1u; nxt.s7b_pt_hi_in = uint32_t(cur.s7a_s6_pt >> 32);
        }
    }
}

struct ArrayState {
    bool b1_valid = false, b1_acc_clr = false; uint8_t b1_vmp = 0, b1_scale_shift = 32;
    uint32_t b1_jx = 0, b1_jy = 0, b1_jz = 0; uint16_t b1_jm = 0, b1_eps2_log = 0x8000u;
    bool cl_valid[NUM_CLUST]{}, cl_acc_clr[NUM_CLUST]{};
    uint8_t cl_vmp[NUM_CLUST]{}, cl_scale_shift[NUM_CLUST]{};
    uint32_t cl_jx[NUM_CLUST]{}, cl_jy[NUM_CLUST]{}, cl_jz[NUM_CLUST]{};
    uint16_t cl_jm[NUM_CLUST]{}, cl_eps2_log[NUM_CLUST]{};
    uint8_t cl_rd_vmp[NUM_CLUST]{}, cl_rd_sub_d1[NUM_CLUST]{}, cl_rd_sub_d2[NUM_CLUST]{};
    uint64_t cl_rd_fx[NUM_CLUST]{}, cl_rd_fy[NUM_CLUST]{}, cl_rd_fz[NUM_CLUST]{}, cl_rd_pot[NUM_CLUST]{};
    uint8_t rd_cl_sel_d1 = 0, rd_cl_sel_d2 = 0, rd_cl_sel_d3 = 0;
    uint64_t rd_fx = 0, rd_fy = 0, rd_fz = 0, rd_pot = 0;
    PipeState pipes[NUM_PIPES];
};

static void golden_batch(const std::vector<std::array<uint32_t, 4>>& ip,
                         const std::vector<std::array<uint32_t, 4>>& jp,
                         uint16_t eps2_log, uint8_t scale_shift,
                         std::vector<std::array<uint64_t, 4>>& out) {
    out.assign(ip.size(), {0, 0, 0, 0});
    for (size_t i = 0; i < ip.size(); ++i) {
        uint64_t ax = 0, ay = 0, az = 0, ap = 0;
        for (size_t j = 0; j < jp.size(); ++j) {
            uint32_t dx = jp[j][0] - ip[i][0], dy = jp[j][1] - ip[i][1], dz = jp[j][2] - ip[i][2];
            bool self = (dx == 0 && dy == 0 && dz == 0);
            auto f2l = [](uint32_t v) -> uint32_t {
                uint32_t s = (v >> 31) & 1u, a = s ? (~v + 1u) : v;
                if (!a) return 0;
                uint32_t k = 0; for (int b = 0; b < 32; ++b) if ((a >> b) & 1u) k = b;
                return (s << 16) | (1u << 15) | (k << 8) | LUT_FIX2LOG[((a << (31 - k)) >> 23) & 0xFFu];
            };
            auto la = [](uint16_t a, uint16_t b) -> uint16_t {
                bool na = a >> 15, nb = b >> 15; uint16_t ua = a & 0x7FFF, ub = b & 0x7FFF;
                if (!na && !nb) return 0; if (!na) return 0x8000 | ub; if (!nb) return 0x8000 | ua;
                uint16_t mx = ua >= ub ? ua : ub, df = ua >= ub ? ua - ub : ub - ua;
                uint32_t s = mx + ((df >> 11) == 0 ? LUT_GAUSS_ADD[df] : 0);
                return 0x8000 | uint16_t(s > 0x7FFF ? 0x7FFF : s);
            };
            auto l2f = [&](bool sg, bool nz, uint16_t lv) -> uint64_t {
                if (!nz) return 0;
                int64_t sh = sext((lv >> 8) & 0xFF, 8) + scale_shift - 9;
                uint64_t m = LUT_LOG2FIX[lv & 0xFF], mag = 0;
                if (sh < -9) mag = 0; else if (sh >= 53) mag = 0x3FFFFFFFFFFFFFFFULL;
                else if (sh >= 0) mag = m << sh; else mag = m >> (-sh);
                return sg ? (~mag + 1ULL) : mag;
            };
            uint32_t lx = f2l(dx), ly = f2l(dy), lz = f2l(dz);
            uint16_t rs2 = la(la(((lx >> 15) & 1) << 15 | ((lx & 0x3FFF) << 1),
                                 ((ly >> 15) & 1) << 15 | ((ly & 0x3FFF) << 1)),
                              la(((lz >> 15) & 1) << 15 | ((lz & 0x3FFF) << 1), eps2_log));
            uint16_t lr = rs2 & 0x7FFF, lrh = (lr + ((lr >> 1) & lr & 1u)) >> 1;
            int16_t lc = int16_t(jp[j][3]) - int16_t(lr + lrh);
            int16_t lp = int16_t(jp[j][3]) - int16_t(lrh);
            bool act = ((rs2 >> 15) & 1) && !self;
            ax += l2f((lx >> 16) & 1, act && ((lx >> 15) & 1), uint16_t(lc + int16_t(lx & 0x7FFF)));
            ay += l2f((ly >> 16) & 1, act && ((ly >> 15) & 1), uint16_t(lc + int16_t(ly & 0x7FFF)));
            az += l2f((lz >> 16) & 1, act && ((lz >> 15) & 1), uint16_t(lc + int16_t(lz & 0x7FFF)));
            ap += l2f(true,           act,                     uint16_t(lp));
        }
        out[i] = {ax, ay, az, ap};
    }
}

int run_nba_workload(const char* name, int n_i, int n_j) {
    std::mt19937_64 rng(777 + n_i * 13 + n_j);
    uint16_t eps2_log = 0xAC00u;
    uint8_t scale_shift = 36;
    std::vector<std::array<uint32_t, 4>> ip(n_i), jp(n_j);
    for (int i = 0; i < n_i; ++i) ip[i] = {uint32_t(rng()), uint32_t(rng()), uint32_t(rng()), 44u * 256u};
    for (int j = 0; j < n_j; ++j) jp[j] = (j < n_i && (j % 3 == 0)) ? ip[j] : std::array<uint32_t,4>{uint32_t(rng()), uint32_t(rng()), uint32_t(rng()), 44u * 256u};

    std::vector<std::array<uint64_t, 4>> ref;
    golden_batch(ip, jp, eps2_log, scale_shift, ref);

    auto cur = std::make_unique<ArrayState>();
    auto nxt = std::make_unique<ArrayState>();

    // Seed RAM32M with non-zero garbage before run to verify 8-cycle clear sweep!
    for (int p = 0; p < NUM_PIPES; ++p) {
        for (int v = 0; v < VMP_WAYS; ++v) {
            cur->pipes[p].acc_fx_lo[v] = 0xDEADBEEFu; cur->pipes[p].acc_fx_hi[v] = 0xCAFEBABEu;
            cur->pipes[p].acc_fy_lo[v] = 0x12345678u; cur->pipes[p].acc_fy_hi[v] = 0x87654321u;
            cur->pipes[p].acc_fz_lo[v] = 0xA5A5A5A5u; cur->pipes[p].acc_fz_hi[v] = 0x5A5A5A5Au;
            cur->pipes[p].acc_pt_lo[v] = 0xFFFFFFFFu; cur->pipes[p].acc_pt_hi[v] = 0x11111111u;
        }
    }

    uint64_t total_cycles = 0;
    uint64_t active_pipe_cycles = 0;
    int mismatches = 0;

    auto tick = [&](bool rstn, bool i_en, int i_p, int i_v, uint32_t ix, uint32_t iy, uint32_t iz,
                    bool clr, int rd_pipe, int rd_vmp,
                    bool jv, uint8_t vsel, uint32_t jx, uint32_t jy, uint32_t jz, uint16_t jm) {
        *nxt = *cur;
        if (!rstn) {
            nxt->b1_valid = false; nxt->b1_acc_clr = false; nxt->b1_vmp = 0;
            nxt->b1_jx = nxt->b1_jy = nxt->b1_jz = 0; nxt->b1_jm = 0;
            nxt->b1_eps2_log = 0x8000u; nxt->b1_scale_shift = 32;
            nxt->rd_cl_sel_d1 = nxt->rd_cl_sel_d2 = nxt->rd_cl_sel_d3 = 0;
            nxt->rd_fx = nxt->rd_fy = nxt->rd_fz = nxt->rd_pot = 0;
            for (int c = 0; c < NUM_CLUST; ++c) {
                nxt->cl_valid[c] = false; nxt->cl_acc_clr[c] = false; nxt->cl_vmp[c] = 0;
                nxt->cl_jx[c] = nxt->cl_jy[c] = nxt->cl_jz[c] = 0; nxt->cl_jm[c] = 0;
                nxt->cl_eps2_log[c] = 0x8000u; nxt->cl_scale_shift[c] = 32;
                nxt->cl_rd_vmp[c] = nxt->cl_rd_sub_d1[c] = nxt->cl_rd_sub_d2[c] = 0;
                nxt->cl_rd_fx[c] = nxt->cl_rd_fy[c] = nxt->cl_rd_fz[c] = nxt->cl_rd_pot[c] = 0;
            }
        } else {
            nxt->b1_valid = jv; nxt->b1_vmp = vsel;
            nxt->b1_jx = jx; nxt->b1_jy = jy; nxt->b1_jz = jz; nxt->b1_jm = jm;
            nxt->b1_acc_clr = clr; nxt->b1_eps2_log = eps2_log; nxt->b1_scale_shift = scale_shift;
        }

        for (int c = 0; c < NUM_CLUST; ++c) {
            if (rstn) {
                nxt->cl_valid[c] = cur->b1_valid; nxt->cl_vmp[c] = cur->b1_vmp;
                nxt->cl_jx[c] = cur->b1_jx; nxt->cl_jy[c] = cur->b1_jy; nxt->cl_jz[c] = cur->b1_jz; nxt->cl_jm[c] = cur->b1_jm;
                nxt->cl_acc_clr[c] = cur->b1_acc_clr;
                nxt->cl_eps2_log[c] = cur->b1_eps2_log;
                nxt->cl_scale_shift[c] = cur->b1_scale_shift;
                nxt->cl_rd_vmp[c] = uint8_t(rd_vmp);
                nxt->cl_rd_sub_d1[c] = uint8_t(rd_pipe & 7);
                nxt->cl_rd_sub_d2[c] = cur->cl_rd_sub_d1[c];
            }
            uint64_t lp_fx[8]{}, lp_fy[8]{}, lp_fz[8]{}, lp_pot[8]{};
            for (int p = 0; p < 8; ++p) {
                int pid = c * 8 + p;
                if (pid < NUM_PIPES) {
                    pipe_readout_reg(cur->pipes[pid], lp_fx[p], lp_fy[p], lp_fz[p], lp_pot[p]);
                    step_pipe(cur->pipes[pid], nxt->pipes[pid], rstn,
                              i_en && (i_p == pid), uint8_t(i_v), ix, iy, iz,
                              cur->cl_acc_clr[c], cur->cl_rd_vmp[c], cur->cl_eps2_log[c], cur->cl_scale_shift[c],
                              cur->cl_valid[c], cur->cl_vmp[c], cur->cl_jx[c], cur->cl_jy[c], cur->cl_jz[c], cur->cl_jm[c]);
                }
            }
            if (rstn) {
                int sub = cur->cl_rd_sub_d2[c];
                nxt->cl_rd_fx[c]  = lp_fx[sub];
                nxt->cl_rd_fy[c]  = lp_fy[sub];
                nxt->cl_rd_fz[c]  = lp_fz[sub];
                nxt->cl_rd_pot[c] = lp_pot[sub];
            }
        }
        if (rstn) {
            nxt->rd_cl_sel_d1 = uint8_t(rd_pipe >> 3);
            nxt->rd_cl_sel_d2 = cur->rd_cl_sel_d1;
            nxt->rd_cl_sel_d3 = cur->rd_cl_sel_d2;
            if (cur->rd_cl_sel_d3 < NUM_CLUST) {
                nxt->rd_fx  = cur->cl_rd_fx[cur->rd_cl_sel_d3];
                nxt->rd_fy  = cur->cl_rd_fy[cur->rd_cl_sel_d3];
                nxt->rd_fz  = cur->cl_rd_fz[cur->rd_cl_sel_d3];
                nxt->rd_pot = cur->cl_rd_pot[cur->rd_cl_sel_d3];
            } else {
                nxt->rd_fx = nxt->rd_fy = nxt->rd_fz = nxt->rd_pot = 0;
            }
        }
        if (jv) active_pipe_cycles++;
        total_cycles++;
        *cur = *nxt;
    };

    tick(false, false, 0, 0, 0, 0, 0, false, 0, 0, false, 0, 0, 0, 0, 0);
    total_cycles = 0; active_pipe_cycles = 0;

    for (int off = 0; off < n_i; off += BATCH_I) {
        int bn = std::min(BATCH_I, n_i - off);
        tick(true, false, 0, 0, 0, 0, 0, true, 0, 0, false, 0, 0, 0, 0, 0);
        for (int b = 0; b < bn; ++b) {
            tick(true, true, b / VMP_WAYS, b % VMP_WAYS, ip[off + b][0], ip[off + b][1], ip[off + b][2],
                 false, 0, 0, false, 0, 0, 0, 0, 0);
        }
        int j_rd_addr = 0;
        std::array<uint32_t, 4> uram_s1{0,0,0,0}, uram_s2{0,0,0,0}, uram_dout{0,0,0,0};
        // 3 prime cycles for 3-stage pipelined UltraRAM (matches grape_top.v)
        for (int pr = 0; pr < 3; ++pr) {
            std::array<uint32_t, 4> next_s1 = jp[j_rd_addr];
            std::array<uint32_t, 4> next_s2 = uram_s1;
            std::array<uint32_t, 4> next_do = uram_s2;
            tick(true, false, 0, 0, 0, 0, 0, false, 0, 0, false, 0, 0, 0, 0, 0);
            uram_s1 = next_s1; uram_s2 = next_s2; uram_dout = next_do;
        }
        for (int j = 0; j < n_j; ++j) {
            for (int v = 0; v < VMP_WAYS; ++v) {
                std::array<uint32_t, 4> cur_j = uram_dout;
                std::array<uint32_t, 4> next_s1 = jp[j_rd_addr];
                std::array<uint32_t, 4> next_s2 = uram_s1;
                std::array<uint32_t, 4> next_do = uram_s2;
                int next_addr = j_rd_addr;
                if (v == VMP_WAYS - 4 && j + 1 < n_j) next_addr = j + 1;
                tick(true, false, 0, 0, 0, 0, 0, false, 0, 0,
                     true, uint8_t(v), cur_j[0], cur_j[1], cur_j[2], uint16_t(cur_j[3]));
                uram_s1 = next_s1; uram_s2 = next_s2; uram_dout = next_do;
                j_rd_addr = next_addr;
            }
        }
        // Drain 26 cycles (matches grape_top.v ST_DRAIN)
        for (int d = 0; d < 26; ++d)
            tick(true, false, 0, 0, 0, 0, 0, false, 0, 0, false, 0, 0, 0, 0, 0);

        // Verify bit-for-bit every single 64-bit output through the 4-cycle readout path!
        for (int b = 0; b < bn; ++b) {
            int pid = b / VMP_WAYS, vid = b % VMP_WAYS;
            for (int w = 0; w < 4; ++w)
                tick(true, false, 0, 0, 0, 0, 0, false, pid, vid, false, 0, 0, 0, 0, 0);
            if (cur->rd_fx != ref[off+b][0] || cur->rd_fy != ref[off+b][1] ||
                cur->rd_fz != ref[off+b][2] || cur->rd_pot != ref[off+b][3])
                mismatches++;
        }
    }

    double util = 100.0 * double(active_pipe_cycles) / double(total_cycles);
    double sec_300m = double(total_cycles) / 300e6;
    double gflops = (38.0 * double(n_i) * double(n_j)) / (sec_300m * 1e9);
    std::printf("  %-18s N_i=%4d N_j=%4d | cyc=%7llu | util=%5.1f%% | @300MHz=%6.1f GFLOPS | mismatches=%d\n",
                name, n_i, n_j, (unsigned long long)total_cycles, util, gflops, mismatches);
    return mismatches;
}

int main() {
    std::printf("[PILLAR 2: C++17 TWO-PHASE NBA CYCLE-ACCURATE 64-PIPE x 8-VMP SIMULATION]\n");
    int err = 0;
    err += run_nba_workload("Tiny edge 1x1",   1,    1);
    err += run_nba_workload("Tiny edge 3x2",   3,    2);
    err += run_nba_workload("Odd small",     137,  251);
    err += run_nba_workload("Exact 1 batch", 512,  512);
    err += run_nba_workload("Multi-batch",  1024, 2048);
    err += run_nba_workload("Odd multi",     777, 1025);
    std::printf("  RESULT: %s (total bit-exact mismatches = %d)\n", err == 0 ? "PASS" : "FAIL", err);
    return err == 0 ? 0 : 1;
}

// ==============================================================================
// rtl/grape_lns_pipe.v
//
// Full 19-cycle (S1..S7c), II=1 17-bit LNS Collisionless Gravity + Potential
// Pipeline with 8-way Virtual Multiple Pipeline (VMP) stored in UltraScale+
// Distributed RAM (RAM32M) and 3-stage pipelined 64b accumulator (Read -> Add/Write)
// for clean 300 MHz timing closure on xcku5p-ffvb676-1-e.
//
// Pipeline latency map (from j_valid at cycle T):
//   T+1 : S1  32-bit PBC wrapping subtraction (dx, dy, dz) + self-mask
//   T+4 : S2  Fix2Log (3 stages: abs+LOD -> shift -> RAMB18E2 DOA_REG=1)
//   T+7 : S3a LogAdd(dx^2, dy^2) and LogAdd(dz^2, eps^2) (3 stages, DOA_REG=1)
//   T+10: S3b LogAdd(xy2, z2e2) -> L(r_s^2) (3 stages, DOA_REG=1)
//   T+11: S4  -3/2 power + mass -> L_c (force scalar) & L_pot
//   T+12: S5  L_c + L(dx,dy,dz) with SRL-aligned delta + self-interaction mask
//   T+16: S6  Log2Fix (4 stages: BRAM -> DOA_REG=1 -> shift -> negate)
//   T+17: S7a Registered RAM32M low-word read (0 CARRY8)
//   T+18: S7b Low 32-bit Add + RAM32M write & Registered RAM32M high-word read
//   T+19: S7c High 32-bit Add + RAM32M write
//
// Because VMP_WAYS=8, the same vmp_id repeats only every 8 cycles (> 2-cycle
// read-to-write latency), guaranteeing ZERO RAW data hazards at 300 MHz!
// ==============================================================================
`timescale 1ns / 1ps

module grape_lns_pipe #(
    parameter VMP_WAYS = 8,
    parameter VMP_LOG2 = 3
) (
    input  wire                clk,
    input  wire                rstn,

    // Target i-particle context load interface (when idle / loading batch)
    input  wire                i_wr_en,
    input  wire [VMP_LOG2-1:0] i_wr_addr,
    input  wire [31:0]         i_wr_x,
    input  wire [31:0]         i_wr_y,
    input  wire [31:0]         i_wr_z,

    // Accumulator clear & 1-cycle registered readout interface
    input  wire                acc_clr,
    input  wire [VMP_LOG2-1:0] acc_rd_addr,
    output wire [63:0]         acc_rd_fx,
    output wire [63:0]         acc_rd_fy,
    output wire [63:0]         acc_rd_fz,
    output wire [63:0]         acc_rd_pot,

    // Global runtime parameters
    input  wire [15:0]         eps2_log,     // {1'b1, Q7.8} log2(eps_int^2)
    input  wire [5:0]          scale_shift,  // Log2Fix fixed-point scale shift

    // Broadcast j-particle stream + VMP slot selector
    input  wire                j_valid,
    input  wire [VMP_LOG2-1:0] vmp_sel,
    input  wire [31:0]         j_x,
    input  wire [31:0]         j_y,
    input  wire [31:0]         j_z,
    input  wire [15:0]         j_mass_log    // signed Q8.8 log2(m_j)
);

    // ------------------------------------------------------------------
    // Target i-particle register file (8 contexts in RAM32M LUTRAM)
    // ------------------------------------------------------------------
    (* ram_style = "distributed" *) reg [31:0] reg_ix [0:VMP_WAYS-1];
    (* ram_style = "distributed" *) reg [31:0] reg_iy [0:VMP_WAYS-1];
    (* ram_style = "distributed" *) reg [31:0] reg_iz [0:VMP_WAYS-1];

    always @(posedge clk) begin
        if (i_wr_en) begin
            reg_ix[i_wr_addr] <= i_wr_x;
            reg_iy[i_wr_addr] <= i_wr_y;
            reg_iz[i_wr_addr] <= i_wr_z;
        end
    end

    // ------------------------------------------------------------------
    // S1: 32-bit PBC wrapping coordinate subtraction (j - i for attractive force)
    // ------------------------------------------------------------------
    reg                s1_valid;
    reg [VMP_LOG2-1:0] s1_vmp;
    reg [31:0]         s1_dx, s1_dy, s1_dz;
    reg [15:0]         s1_mass;
    reg                s1_self;

    wire [31:0] w_dx = j_x - reg_ix[vmp_sel];
    wire [31:0] w_dy = j_y - reg_iy[vmp_sel];
    wire [31:0] w_dz = j_z - reg_iz[vmp_sel];

    always @(posedge clk) begin
        if (!rstn) begin
            s1_valid <= 1'b0;
            s1_vmp   <= {VMP_LOG2{1'b0}};
            s1_dx    <= 32'd0;
            s1_dy    <= 32'd0;
            s1_dz    <= 32'd0;
            s1_mass  <= 16'd0;
            s1_self  <= 1'b0;
        end else begin
            s1_valid <= j_valid;
            s1_vmp   <= vmp_sel;
            s1_dx    <= w_dx;
            s1_dy    <= w_dy;
            s1_dz    <= w_dz;
            s1_mass  <= j_mass_log;
            s1_self  <= (w_dx == 32'd0) && (w_dy == 32'd0) && (w_dz == 32'd0);
        end
    end

    // ------------------------------------------------------------------
    // S2: 3x Fix2Log (3-stage latency -> valid at T+4)
    // ------------------------------------------------------------------
    wire [16:0] s2_lx, s2_ly, s2_lz;
    grape_fix2log u_f2l_x (.clk(clk), .rstn(rstn), .din(s1_dx), .dout(s2_lx));
    grape_fix2log u_f2l_y (.clk(clk), .rstn(rstn), .din(s1_dy), .dout(s2_ly));
    grape_fix2log u_f2l_z (.clk(clk), .rstn(rstn), .din(s1_dz), .dout(s2_lz));

    // Sideband shift register for valid, vmp_id, mass, self-mask (S1 -> S6)
    // sb_*[k] is valid at T + 2 + k:
    //   S3b_out (T+10) -> sb_mass[8]
    //   S4_out  (T+11) -> sb_self[9]
    //   S6_out  (T+16) -> sb_valid[14], sb_vmp[14]
    reg                sb_valid [0:14];
    reg [VMP_LOG2-1:0] sb_vmp   [0:14];
    reg [15:0]         sb_mass  [0:8];
    reg                sb_self  [0:9];

    integer k;
    always @(posedge clk) begin
        if (!rstn) begin
            for (k = 0; k <= 14; k = k + 1) begin
                sb_valid[k] <= 1'b0;
                sb_vmp[k]   <= {VMP_LOG2{1'b0}};
            end
            for (k = 0; k <= 8; k = k + 1) sb_mass[k] <= 16'd0;
            for (k = 0; k <= 9; k = k + 1) sb_self[k] <= 1'b0;
        end else begin
            sb_valid[0] <= s1_valid;
            sb_vmp[0]   <= s1_vmp;
            sb_mass[0]  <= s1_mass;
            sb_self[0]  <= s1_self;
            for (k = 1; k <= 14; k = k + 1) begin
                sb_valid[k] <= sb_valid[k-1];
                sb_vmp[k]   <= sb_vmp[k-1];
            end
            for (k = 1; k <= 8; k = k + 1) sb_mass[k] <= sb_mass[k-1];
            for (k = 1; k <= 9; k = k + 1) sb_self[k] <= sb_self[k-1];
        end
    end

    // Delay-align L(dx, dy, dz) from S2_out (T+4) to S4_out (T+11) = 7 cycles
    reg [16:0] dl_lx [0:6];
    reg [16:0] dl_ly [0:6];
    reg [16:0] dl_lz [0:6];
    always @(posedge clk) begin
        if (!rstn) begin
            for (k = 0; k < 7; k = k + 1) begin
                dl_lx[k] <= 17'd0;
                dl_ly[k] <= 17'd0;
                dl_lz[k] <= 17'd0;
            end
        end else begin
            dl_lx[0] <= s2_lx;
            dl_ly[0] <= s2_ly;
            dl_lz[0] <= s2_lz;
            for (k = 1; k < 7; k = k + 1) begin
                dl_lx[k] <= dl_lx[k-1];
                dl_ly[k] <= dl_ly[k-1];
                dl_lz[k] <= dl_lz[k-1];
            end
        end
    end

    // ------------------------------------------------------------------
    // S3a & S3b: Squaring (<<1) + 2-level Gaussian Log-Adder Tree (3 stages each)
    // ------------------------------------------------------------------
    wire [15:0] w_lx2 = {s2_lx[15], s2_lx[13:0], 1'b0}; // Q7.8 << 1
    wire [15:0] w_ly2 = {s2_ly[15], s2_ly[13:0], 1'b0};
    wire [15:0] w_lz2 = {s2_lz[15], s2_lz[13:0], 1'b0};

    wire [15:0] s3a_xy2, s3a_z2e2; // valid at T+7
    grape_log_add u_la_xy (.clk(clk), .rstn(rstn), .a_in(w_lx2), .b_in(w_ly2),    .sum_out(s3a_xy2));
    grape_log_add u_la_ze (.clk(clk), .rstn(rstn), .a_in(w_lz2), .b_in(eps2_log), .sum_out(s3a_z2e2));

    wire [15:0] s3b_rs2; // {nz, Q7.8} valid at T+10
    grape_log_add u_la_r2 (.clk(clk), .rstn(rstn), .a_in(s3a_xy2), .b_in(s3a_z2e2), .sum_out(s3b_rs2));

    // ------------------------------------------------------------------
    // S4: -3/2 power (L_rs_m3 = -(L_r + L_r>>1)) and -1/2 power (potential)
    //     valid at T+11
    // ------------------------------------------------------------------
    wire [15:0] w_lr     = {1'b0, s3b_rs2[14:0]};
    wire [15:0] w_lr_h   = ({1'b0, s3b_rs2[14:0]} + {15'd0, (s3b_rs2[1] & s3b_rs2[0])}) >> 1;
    wire [15:0] w_lr_3h  = w_lr + w_lr_h;
    wire signed [15:0] w_rs_m3 = -$signed(w_lr_3h);
    wire signed [15:0] w_rs_m1 = -$signed(w_lr_h);

    reg signed [15:0] s4_lc;
    reg signed [15:0] s4_lpot;
    reg               s4_nz;

    always @(posedge clk) begin
        if (!rstn) begin
            s4_lc   <= 16'sd0;
            s4_lpot <= 16'sd0;
            s4_nz   <= 1'b0;
        end else begin
            s4_lc   <= $signed(sb_mass[8]) + w_rs_m3;
            s4_lpot <= $signed(sb_mass[8]) + w_rs_m1;
            s4_nz   <= s3b_rs2[15];
        end
    end

    // ------------------------------------------------------------------
    // S5: Component force log synthesis + self-interaction zero-masking
    //     valid at T+12
    // ------------------------------------------------------------------
    reg               s5_sx, s5_sy, s5_sz;
    reg               s5_nzx, s5_nzy, s5_nzz, s5_nzp;
    reg signed [15:0] s5_lfx, s5_lfy, s5_lfz, s5_lpot;

    wire w_active = s4_nz & (~sb_self[9]);

    always @(posedge clk) begin
        if (!rstn) begin
            s5_sx   <= 1'b0; s5_sy   <= 1'b0; s5_sz   <= 1'b0;
            s5_nzx  <= 1'b0; s5_nzy  <= 1'b0; s5_nzz  <= 1'b0; s5_nzp <= 1'b0;
            s5_lfx  <= 16'sd0; s5_lfy <= 16'sd0; s5_lfz <= 16'sd0; s5_lpot <= 16'sd0;
        end else begin
            s5_sx   <= dl_lx[6][16];
            s5_sy   <= dl_ly[6][16];
            s5_sz   <= dl_lz[6][16];
            s5_nzx  <= w_active & dl_lx[6][15];
            s5_nzy  <= w_active & dl_ly[6][15];
            s5_nzz  <= w_active & dl_lz[6][15];
            s5_nzp  <= w_active;
            s5_lfx  <= s4_lc + $signed({1'b0, dl_lx[6][14:0]});
            s5_lfy  <= s4_lc + $signed({1'b0, dl_ly[6][14:0]});
            s5_lfz  <= s4_lc + $signed({1'b0, dl_lz[6][14:0]});
            s5_lpot <= s4_lpot;
        end
    end

    // ------------------------------------------------------------------
    // S6: 4x Log2Fix (4-stage latency -> valid at T+16)
    // ------------------------------------------------------------------
    wire [63:0] s6_fx, s6_fy, s6_fz, s6_pot;
    grape_log2fix u_l2f_x (.clk(clk), .rstn(rstn), .sign_in(s5_sx), .nz_in(s5_nzx), .log_in(s5_lfx),  .scale_shift(scale_shift), .fix_out(s6_fx));
    grape_log2fix u_l2f_y (.clk(clk), .rstn(rstn), .sign_in(s5_sy), .nz_in(s5_nzy), .log_in(s5_lfy),  .scale_shift(scale_shift), .fix_out(s6_fy));
    grape_log2fix u_l2f_z (.clk(clk), .rstn(rstn), .sign_in(s5_sz), .nz_in(s5_nzz), .log_in(s5_lfz),  .scale_shift(scale_shift), .fix_out(s6_fz));
    grape_log2fix u_l2f_p (.clk(clk), .rstn(rstn), .sign_in(1'b1),  .nz_in(s5_nzp), .log_in(s5_lpot), .scale_shift(scale_shift), .fix_out(s6_pot));

    // ------------------------------------------------------------------
    // S7a -> S7b -> S7c: 3-stage Pipelined RAM32M 64-bit 8-way VMP Accumulator
    //   S7a: Register RAM32M low-word read (breaks RAM32M->CARRY8->RAM32M loop)
    //   S7b: Low 32b Add + RAM32M write  AND  Register RAM32M high-word read
    //   S7c: High 32b Add + RAM32M write
    //   (* dont_touch = "true" *) on local vmp/valid prevents cross-pipe merging!
    // ------------------------------------------------------------------
    (* ram_style = "distributed" *) reg [31:0] acc_fx_lo [0:VMP_WAYS-1];
    (* ram_style = "distributed" *) reg [31:0] acc_fx_hi [0:VMP_WAYS-1];
    (* ram_style = "distributed" *) reg [31:0] acc_fy_lo [0:VMP_WAYS-1];
    (* ram_style = "distributed" *) reg [31:0] acc_fy_hi [0:VMP_WAYS-1];
    (* ram_style = "distributed" *) reg [31:0] acc_fz_lo [0:VMP_WAYS-1];
    (* ram_style = "distributed" *) reg [31:0] acc_fz_hi [0:VMP_WAYS-1];
    (* ram_style = "distributed" *) reg [31:0] acc_pt_lo [0:VMP_WAYS-1];
    (* ram_style = "distributed" *) reg [31:0] acc_pt_hi [0:VMP_WAYS-1];

    (* dont_touch = "true" *) reg                clr_busy;
    (* dont_touch = "true" *) reg [VMP_LOG2-1:0] clr_idx;

    // S7a registers (T+17)
    (* dont_touch = "true" *) reg                s7a_valid;
    (* dont_touch = "true" *) reg [VMP_LOG2-1:0] s7a_vmp;
    reg [31:0] s7a_rd_fx_lo, s7a_rd_fy_lo, s7a_rd_fz_lo, s7a_rd_pt_lo;
    reg [63:0] s7a_s6_fx,    s7a_s6_fy,    s7a_s6_fz,    s7a_s6_pt;

    // S7b registers (T+18)
    (* dont_touch = "true" *) reg                s7b_valid;
    (* dont_touch = "true" *) reg [VMP_LOG2-1:0] s7b_vmp;
    reg [31:0] s7b_rd_fx_hi, s7b_rd_fy_hi, s7b_rd_fz_hi, s7b_rd_pt_hi;
    reg [31:0] s7b_fx_hi_in, s7b_fy_hi_in, s7b_fz_hi_in, s7b_pt_hi_in;
    reg        s7b_fx_cy,    s7b_fy_cy,    s7b_fz_cy,    s7b_pt_cy;

    wire                w_s6_valid = sb_valid[14];
    wire [VMP_LOG2-1:0] w_s6_vmp   = sb_vmp[14];

    // Local per-pipe read addresses (idle readout shares same registered port)
    wire [VMP_LOG2-1:0] lo_raddr = w_s6_valid ? w_s6_vmp : acc_rd_addr;
    wire [VMP_LOG2-1:0] hi_raddr = s7a_valid  ? s7a_vmp  : acc_rd_addr;

    // Pure FF -> CARRY8 -> RAM32M adders (ZERO RAM32M read on critical path!)
    wire [32:0] w_fx_lo_sum = {1'b0, s7a_rd_fx_lo} + {1'b0, s7a_s6_fx[31:0]};
    wire [32:0] w_fy_lo_sum = {1'b0, s7a_rd_fy_lo} + {1'b0, s7a_s6_fy[31:0]};
    wire [32:0] w_fz_lo_sum = {1'b0, s7a_rd_fz_lo} + {1'b0, s7a_s6_fz[31:0]};
    wire [32:0] w_pt_lo_sum = {1'b0, s7a_rd_pt_lo} + {1'b0, s7a_s6_pt[31:0]};

    wire [31:0] w_fx_hi_sum = s7b_rd_fx_hi + s7b_fx_hi_in + {31'd0, s7b_fx_cy};
    wire [31:0] w_fy_hi_sum = s7b_rd_fy_hi + s7b_fy_hi_in + {31'd0, s7b_fy_cy};
    wire [31:0] w_fz_hi_sum = s7b_rd_fz_hi + s7b_fz_hi_in + {31'd0, s7b_fz_cy};
    wire [31:0] w_pt_hi_sum = s7b_rd_pt_hi + s7b_pt_hi_in + {31'd0, s7b_pt_cy};

    // Simple dual-port RAM32M write logic (no reset -> pure Distributed RAM)
    wire                lo_we    = clr_busy | s7a_valid;
    wire [VMP_LOG2-1:0] lo_waddr = clr_busy ? clr_idx : s7a_vmp;
    wire                hi_we    = clr_busy | s7b_valid;
    wire [VMP_LOG2-1:0] hi_waddr = clr_busy ? clr_idx : s7b_vmp;

    always @(posedge clk) begin
        if (lo_we) begin
            acc_fx_lo[lo_waddr] <= clr_busy ? 32'd0 : w_fx_lo_sum[31:0];
            acc_fy_lo[lo_waddr] <= clr_busy ? 32'd0 : w_fy_lo_sum[31:0];
            acc_fz_lo[lo_waddr] <= clr_busy ? 32'd0 : w_fz_lo_sum[31:0];
            acc_pt_lo[lo_waddr] <= clr_busy ? 32'd0 : w_pt_lo_sum[31:0];
        end
        if (hi_we) begin
            acc_fx_hi[hi_waddr] <= clr_busy ? 32'd0 : w_fx_hi_sum;
            acc_fy_hi[hi_waddr] <= clr_busy ? 32'd0 : w_fy_hi_sum;
            acc_fz_hi[hi_waddr] <= clr_busy ? 32'd0 : w_fz_hi_sum;
            acc_pt_hi[hi_waddr] <= clr_busy ? 32'd0 : w_pt_hi_sum;
        end
    end

    // Registered RAM32M reads + S7a/S7b/clear control
    always @(posedge clk) begin
        if (!rstn) begin
            clr_busy     <= 1'b0;
            clr_idx      <= {VMP_LOG2{1'b0}};
            s7a_valid    <= 1'b0;
            s7a_vmp      <= {VMP_LOG2{1'b0}};
            s7a_rd_fx_lo <= 32'd0; s7a_rd_fy_lo <= 32'd0;
            s7a_rd_fz_lo <= 32'd0; s7a_rd_pt_lo <= 32'd0;
            s7a_s6_fx    <= 64'd0; s7a_s6_fy    <= 64'd0;
            s7a_s6_fz    <= 64'd0; s7a_s6_pt    <= 64'd0;
            s7b_valid    <= 1'b0;
            s7b_vmp      <= {VMP_LOG2{1'b0}};
            s7b_rd_fx_hi <= 32'd0; s7b_rd_fy_hi <= 32'd0;
            s7b_rd_fz_hi <= 32'd0; s7b_rd_pt_hi <= 32'd0;
            s7b_fx_hi_in <= 32'd0; s7b_fy_hi_in <= 32'd0;
            s7b_fz_hi_in <= 32'd0; s7b_pt_hi_in <= 32'd0;
            s7b_fx_cy    <= 1'b0;  s7b_fy_cy    <= 1'b0;
            s7b_fz_cy    <= 1'b0;  s7b_pt_cy    <= 1'b0;
        end else begin
            // Always capture registered RAM32M reads (also drives idle readout!)
            s7a_rd_fx_lo <= acc_fx_lo[lo_raddr];
            s7a_rd_fy_lo <= acc_fy_lo[lo_raddr];
            s7a_rd_fz_lo <= acc_fz_lo[lo_raddr];
            s7a_rd_pt_lo <= acc_pt_lo[lo_raddr];

            s7b_rd_fx_hi <= acc_fx_hi[hi_raddr];
            s7b_rd_fy_hi <= acc_fy_hi[hi_raddr];
            s7b_rd_fz_hi <= acc_fz_hi[hi_raddr];
            s7b_rd_pt_hi <= acc_pt_hi[hi_raddr];

            if (acc_clr) begin
                clr_busy  <= 1'b1;
                clr_idx   <= {VMP_LOG2{1'b0}};
                s7a_valid <= 1'b0;
                s7b_valid <= 1'b0;
            end else begin
                if (clr_busy) begin
                    if (clr_idx == (VMP_WAYS - 1)) begin
                        clr_busy <= 1'b0;
                        clr_idx  <= {VMP_LOG2{1'b0}};
                    end else begin
                        clr_idx  <= clr_idx + {{(VMP_LOG2-1){1'b0}}, 1'b1};
                    end
                end

                // S7a capture
                s7a_valid <= w_s6_valid;
                s7a_vmp   <= w_s6_vmp;
                if (w_s6_valid) begin
                    s7a_s6_fx <= s6_fx;
                    s7a_s6_fy <= s6_fy;
                    s7a_s6_fz <= s6_fz;
                    s7a_s6_pt <= s6_pot;
                end

                // S7b capture
                s7b_valid <= s7a_valid;
                s7b_vmp   <= s7a_vmp;
                if (s7a_valid) begin
                    s7b_fx_cy    <= w_fx_lo_sum[32];
                    s7b_fy_cy    <= w_fy_lo_sum[32];
                    s7b_fz_cy    <= w_fz_lo_sum[32];
                    s7b_pt_cy    <= w_pt_lo_sum[32];
                    s7b_fx_hi_in <= s7a_s6_fx[63:32];
                    s7b_fy_hi_in <= s7a_s6_fy[63:32];
                    s7b_fz_hi_in <= s7a_s6_fz[63:32];
                    s7b_pt_hi_in <= s7a_s6_pt[63:32];
                end
            end
        end
    end

    // Registered readout outputs (1 cycle after acc_rd_addr when idle)
    assign acc_rd_fx  = {s7b_rd_fx_hi, s7a_rd_fx_lo};
    assign acc_rd_fy  = {s7b_rd_fy_hi, s7a_rd_fy_lo};
    assign acc_rd_fz  = {s7b_rd_fz_hi, s7a_rd_fz_lo};
    assign acc_rd_pot = {s7b_rd_pt_hi, s7a_rd_pt_lo};

endmodule

// ==============================================================================
// rtl/grape_log_add.v
//
// 3-stage pipelined Gaussian Log-Adder (300 MHz timing-hardened for xcku5p -1):
//   L(2^A + 2^B) = max(A, B) + Phi(|A - B|),  Phi(d) = log2(1 + 2^(-d))
//
// Inputs A, B: 16-bit unsigned {nz[1b], Q7.8[15b]} (non-negative log values).
// Stage 1: Parallel (a-b)/(b-a) subtract (1 CARRY8 level) + synchronous BRAM read
//          with RSTRAM decoupled (no reset/mux on s1_phi_raw).
// Stage 2: Dedicated BRAM output register (s2_phi_raw -> merged into RAMB18E2
//          DOA_REG=1, eliminating Synth 8-7052 and cutting Tcko to ~0.24 ns).
// Stage 3: Range-masked Q7.8 addition with saturation protection.
// ==============================================================================
`timescale 1ns / 1ps

module grape_log_add (
    input  wire        clk,
    input  wire        rstn,
    input  wire [15:0] a_in,     // {nz_a, u_a[14:0]} Q7.8
    input  wire [15:0] b_in,     // {nz_b, u_b[14:0]} Q7.8
    output reg  [15:0] sum_out   // {nz_o, u_o[14:0]} Q7.8
);
    `include "grape_luts.vh"

    wire        nz_a = a_in[15];
    wire        nz_b = b_in[15];
    wire [14:0] u_a  = a_in[14:0];
    wire [14:0] u_b  = b_in[14:0];

    // Parallel subtraction eliminates serialized compare -> subtract CARRY8 chain
    wire [15:0] d_ab   = {1'b0, u_a} - {1'b0, u_b};
    wire [15:0] d_ba   = {1'b0, u_b} - {1'b0, u_a};
    wire        a_ge_b = ~d_ab[15];

    wire [14:0] w_max  = (!nz_a) ? u_b :
                         (!nz_b) ? u_a :
                         (a_ge_b ? u_a : u_b);
    wire [14:0] w_diff = a_ge_b ? d_ab[14:0] : d_ba[14:0];
    wire        w_in_range = (nz_a & nz_b) & (w_diff[14:11] == 4'd0); // d < 8.0

    // Stage 1: Unmasked synchronous BRAM ROM read (RSTRAM=0 -> zero setup penalty)
    reg        s1_nz;
    reg        s1_in_range;
    reg [14:0] s1_max;
    reg [8:0]  s1_phi_raw;

    always @(posedge clk) begin
        s1_phi_raw <= lut_gauss_add(w_diff[10:0]);
    end

    always @(posedge clk) begin
        if (!rstn) begin
            s1_nz       <= 1'b0;
            s1_in_range <= 1'b0;
            s1_max      <= 15'd0;
        end else begin
            s1_nz       <= nz_a | nz_b;
            s1_in_range <= w_in_range;
            s1_max      <= w_max;
        end
    end

    // Stage 2: Dedicated BRAM output register (merges into RAMB18E2 DOA_REG=1)
    reg        s2_nz;
    reg        s2_in_range;
    reg [14:0] s2_max;
    reg [8:0]  s2_phi_raw;

    always @(posedge clk) begin
        s2_phi_raw <= s1_phi_raw;
    end

    always @(posedge clk) begin
        if (!rstn) begin
            s2_nz       <= 1'b0;
            s2_in_range <= 1'b0;
            s2_max      <= 15'd0;
        end else begin
            s2_nz       <= s1_nz;
            s2_in_range <= s1_in_range;
            s2_max      <= s1_max;
        end
    end

    // Stage 3: Final masked Q7.8 addition with saturation protection
    wire [8:0]  w_phi     = s2_in_range ? s2_phi_raw : 9'd0;
    wire [15:0] w_sum_ext = {1'b0, s2_max} + {7'd0, w_phi};
    wire [14:0] w_sum_sat = w_sum_ext[15] ? 15'h7FFF : w_sum_ext[14:0];

    always @(posedge clk) begin
        if (!rstn) begin
            sum_out <= 16'd0;
        end else begin
            sum_out <= s2_nz ? {1'b1, w_sum_sat} : 16'd0;
        end
    end

endmodule

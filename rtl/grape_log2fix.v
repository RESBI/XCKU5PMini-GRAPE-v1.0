// ==============================================================================
// rtl/grape_log2fix.v
//
// 4-stage pipelined signed-Q8.8 LNS -> 64-bit signed two's-complement converter
// (300 MHz timing-hardened for xcku5p-ffvb676-1-e).
//
// Stage 1 : Synchronous BRAM ROM lookup 2^m (Q1.9, [512..1023]) & shift calc.
// Stage 2 : Dedicated BRAM output register (merges into RAMB18E2 DOA_REG=1).
// Stage 3a: 64-bit barrel shift with underflow/overflow clamp.
// Stage 3b: Conditional 64-bit two's-complement negation.
// ==============================================================================
`timescale 1ns / 1ps

module grape_log2fix (
    input  wire        clk,
    input  wire        rstn,
    input  wire        sign_in,
    input  wire        nz_in,
    input  wire [15:0] log_in,      // signed Q8.8
    input  wire [5:0]  scale_shift, // global fixed-point shift
    output reg  [63:0] fix_out      // 64-bit signed two's complement
);
    `include "grape_luts.vh"

    // Stage 1: Synchronous BRAM ROM lookup 2^m (Q1.9, [512..1023]) & shift calc
    wire signed [8:0] w_exp   = {log_in[15], log_in[15:8]};
    wire signed [8:0] w_shift = w_exp + $signed({3'b000, scale_shift}) - 9'sd9;

    reg               s1_sign;
    reg               s1_nz;
    reg signed [8:0]  s1_shift;
    reg        [9:0]  s1_mant;

    always @(posedge clk) begin
        s1_mant <= lut_log2fix(log_in[7:0]);
    end

    always @(posedge clk) begin
        if (!rstn) begin
            s1_sign  <= 1'b0;
            s1_nz    <= 1'b0;
            s1_shift <= 9'sd0;
        end else begin
            s1_sign  <= sign_in;
            s1_nz    <= nz_in;
            s1_shift <= w_shift;
        end
    end

    // Stage 2: Dedicated BRAM output register (merges into RAMB18E2 DOA_REG=1)
    reg               s2_sign;
    reg               s2_nz;
    reg signed [8:0]  s2_shift;
    reg        [9:0]  s2_mant;

    always @(posedge clk) begin
        s2_mant <= s1_mant;
    end

    always @(posedge clk) begin
        if (!rstn) begin
            s2_sign  <= 1'b0;
            s2_nz    <= 1'b0;
            s2_shift <= 9'sd0;
        end else begin
            s2_sign  <= s1_sign;
            s2_nz    <= s1_nz;
            s2_shift <= s1_shift;
        end
    end

    // Stage 3a: 64-bit barrel shift with clamp (isolated from 64-bit negate)
    reg [63:0] w_mag;
    always @(*) begin
        if (!s2_nz || (s2_shift < -9'sd9)) begin
            w_mag = 64'd0;
        end else if (s2_shift >= 9'sd53) begin
            w_mag = 64'h3FFF_FFFF_FFFF_FFFF; // clamp to prevent accumulator wrap
        end else if (s2_shift >= 9'sd0) begin
            w_mag = {54'd0, s2_mant} << s2_shift[5:0];
        end else begin
            w_mag = {54'd0, s2_mant} >> (-s2_shift[3:0]);
        end
    end

    reg        s3_sign;
    reg [63:0] s3_mag;

    always @(posedge clk) begin
        if (!rstn) begin
            s3_sign <= 1'b0;
            s3_mag  <= 64'd0;
        end else begin
            s3_sign <= s2_sign;
            s3_mag  <= w_mag;
        end
    end

    // Stage 3b: Conditional 64-bit two's complement
    wire [63:0] w_signed = s3_sign ? (~s3_mag + 64'd1) : s3_mag;

    always @(posedge clk) begin
        if (!rstn) begin
            fix_out <= 64'd0;
        end else begin
            fix_out <= w_signed;
        end
    end

endmodule

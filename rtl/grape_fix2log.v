// ==============================================================================
// rtl/grape_fix2log.v
//
// 3-stage pipelined 32-bit signed two's-complement -> 17-bit LNS converter
// (300 MHz timing-hardened for xcku5p-ffvb676-1-e).
// Format: {s[1b], nz[1b], e[6:0], m[7:0]} where |x| = 2^(e + m/256), e in [0..31].
//
// Stage 1a: Sign extraction, 32-bit abs, and 32-bit LOD priority encoder.
// Stage 1b: 32-bit barrel shift -> 8-bit fraction (feeds RAMB18E2 ADDR).
// Stage 2 : Unbiased 256x8b LUT lookup (RAMB18E2 with DOA_REG=1) and pack.
// ==============================================================================
`timescale 1ns / 1ps

module grape_fix2log (
    input  wire        clk,
    input  wire        rstn,
    input  wire [31:0] din,      // 32-bit signed two's complement coordinate delta
    output reg  [16:0] dout      // {s, nz, e[6:0], m[7:0]}
);
    `include "grape_luts.vh"

    // Stage 1a: Sign, 32-bit abs, and LOD priority encoder
    wire        w_sign = din[31];
    wire [31:0] w_abs  = w_sign ? (~din + 32'd1) : din;
    wire        w_nz   = (w_abs != 32'd0);

    reg [4:0]  w_k;
    integer    b;
    always @(*) begin
        w_k = 5'd0;
        for (b = 0; b < 32; b = b + 1) begin
            if (w_abs[b])
                w_k = b[4:0];
        end
    end

    reg        s1a_sign;
    reg        s1a_nz;
    reg [4:0]  s1a_k;
    reg [31:0] s1a_abs;

    always @(posedge clk) begin
        if (!rstn) begin
            s1a_sign <= 1'b0;
            s1a_nz   <= 1'b0;
            s1a_k    <= 5'd0;
            s1a_abs  <= 32'd0;
        end else begin
            s1a_sign <= w_sign;
            s1a_nz   <= w_nz;
            s1a_k    <= w_k;
            s1a_abs  <= w_abs;
        end
    end

    // Stage 1b: 32-bit barrel shift (isolated from abs+LOD for 300 MHz timing)
    wire [31:0] w_norm = s1a_abs << (5'd31 - s1a_k);
    wire [7:0]  w_f8   = w_norm[30:23];

    reg        s1b_sign;
    reg        s1b_nz;
    reg [4:0]  s1b_k;
    reg [7:0]  s1b_f8;

    always @(posedge clk) begin
        if (!rstn) begin
            s1b_sign <= 1'b0;
            s1b_nz   <= 1'b0;
            s1b_k    <= 5'd0;
            s1b_f8   <= 8'd0;
        end else begin
            s1b_sign <= s1a_sign;
            s1b_nz   <= s1a_nz;
            s1b_k    <= s1a_k;
            s1b_f8   <= w_f8;
        end
    end

    // Stage 2: Unbiased 256x8b LUT lookup (RAMB18E2 DOA_REG=1) and pack
    wire [7:0] w_m = lut_fix2log(s1b_f8);

    always @(posedge clk) begin
        if (!rstn) begin
            dout <= 17'd0;
        end else begin
            dout <= s1b_nz ? {s1b_sign, 1'b1, 2'b00, s1b_k, w_m} : 17'd0;
        end
    end

endmodule

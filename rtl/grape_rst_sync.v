// ==============================================================================
// rtl/grape_rst_sync.v
//
// Fully synchronous 2-FF reset synchronizer for the compute clock domain.
// Inherited from the board-proven XCKU5P Mini Mandelbrot project.
// Scalar first-stage names (ext_s0, lock_s0) match constrs/grape.xdc false paths.
// ==============================================================================
`timescale 1ns / 1ps

module grape_rst_sync (
    input  wire clk,          // Compute clock (MMCM output: 300/250/200 MHz)
    input  wire pll_locked,   // clk_wiz locked (quasi-static)
    input  wire ext_rstn,     // XDMA axi_aresetn (quasi-static)
    output wire rstn
);

    (* ASYNC_REG = "TRUE" *) reg ext_s0, ext_s1;
    (* ASYNC_REG = "TRUE" *) reg lock_s0, lock_s1;
    reg [3:0] rst_cnt;

    always @(posedge clk) begin
        ext_s0  <= ext_rstn;    ext_s1  <= ext_s0;
        lock_s0 <= pll_locked;  lock_s1 <= lock_s0;
        if (!ext_s1 || !lock_s1)
            rst_cnt <= 4'd0;
        else if (rst_cnt != 4'hF)
            rst_cnt <= rst_cnt + 4'd1;
    end

    assign rstn = rst_cnt[3];

endmodule

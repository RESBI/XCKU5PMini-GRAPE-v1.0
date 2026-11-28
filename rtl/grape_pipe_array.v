// ==============================================================================
// rtl/grape_pipe_array.v
//
// Parameterized array of NUM_PIPES physical 17-bit LNS pipelines (default 64)
// with:
//   - Explicit 2-level (* dont_touch = "true" *) broadcast register tree for
//     j-stream, acc_clr, eps2_log, scale_shift, AND readout addresses (rd_vmp,
//     rd_pipe[2:0]) to eliminate all high-fanout nets on xcku5p-ffvb676-1-e.
//   - 4-cycle registered readout path:
//       C1: cluster rd_vmp/rd_sub reg -> C2: pipe RAM32M registered read ->
//       C3: local 8:1 cluster mux reg -> C4: root cluster mux reg.
// ==============================================================================
`timescale 1ns / 1ps

module grape_pipe_array #(
    parameter NUM_PIPES = 64,
    parameter VMP_WAYS  = 8,
    parameter VMP_LOG2  = 3,
    parameter PIPE_AW   = 7   // supports up to 128 pipes
) (
    input  wire                clk,
    input  wire                rstn,

    // Target i-particle load interface
    input  wire                i_wr_en,
    input  wire [PIPE_AW-1:0]  i_wr_pipe,
    input  wire [VMP_LOG2-1:0] i_wr_vmp,
    input  wire [31:0]         i_wr_x,
    input  wire [31:0]         i_wr_y,
    input  wire [31:0]         i_wr_z,

    // Result readout interface (4-cycle registered latency)
    input  wire                acc_clr,
    input  wire [PIPE_AW-1:0]  rd_pipe,
    input  wire [VMP_LOG2-1:0] rd_vmp,
    output reg  [63:0]         rd_fx,
    output reg  [63:0]         rd_fy,
    output reg  [63:0]         rd_fz,
    output reg  [63:0]         rd_pot,

    // Global parameters
    input  wire [15:0]         eps2_log,
    input  wire [5:0]          scale_shift,

    // Broadcast j-particle stream
    input  wire                j_valid,
    input  wire [VMP_LOG2-1:0] vmp_sel,
    input  wire [31:0]         j_x,
    input  wire [31:0]         j_y,
    input  wire [31:0]         j_z,
    input  wire [15:0]         j_mass_log
);

    localparam NUM_CLUSTERS = (NUM_PIPES + 7) / 8;

    // Level-1 root broadcast registers
    (* dont_touch = "true" *) reg                b1_valid;
    (* dont_touch = "true" *) reg [VMP_LOG2-1:0] b1_vmp;
    (* dont_touch = "true" *) reg [31:0]         b1_jx, b1_jy, b1_jz;
    (* dont_touch = "true" *) reg [15:0]         b1_jm;
    (* dont_touch = "true" *) reg                b1_acc_clr;
    (* dont_touch = "true" *) reg [15:0]         b1_eps2_log;
    (* dont_touch = "true" *) reg [5:0]          b1_scale_shift;

    always @(posedge clk) begin
        if (!rstn) begin
            b1_valid       <= 1'b0;
            b1_vmp         <= {VMP_LOG2{1'b0}};
            b1_jx          <= 32'd0;
            b1_jy          <= 32'd0;
            b1_jz          <= 32'd0;
            b1_jm          <= 16'd0;
            b1_acc_clr     <= 1'b0;
            b1_eps2_log    <= 16'h8000;
            b1_scale_shift <= 6'd32;
        end else begin
            b1_valid       <= j_valid;
            b1_vmp         <= vmp_sel;
            b1_jx          <= j_x;
            b1_jy          <= j_y;
            b1_jz          <= j_z;
            b1_jm          <= j_mass_log;
            b1_acc_clr     <= acc_clr;
            b1_eps2_log    <= eps2_log;
            b1_scale_shift <= scale_shift;
        end
    end

    // Cluster-level registered readout outputs
    reg [63:0] cl_rd_fx  [0:NUM_CLUSTERS-1];
    reg [63:0] cl_rd_fy  [0:NUM_CLUSTERS-1];
    reg [63:0] cl_rd_fz  [0:NUM_CLUSTERS-1];
    reg [63:0] cl_rd_pot [0:NUM_CLUSTERS-1];

    // Delay-align cluster select to Stage 3 (cl_rd_* valid at cycle 3)
    reg [PIPE_AW-4:0] rd_cl_sel_d1, rd_cl_sel_d2, rd_cl_sel_d3;

    genvar c, p;
    generate
        for (c = 0; c < NUM_CLUSTERS; c = c + 1) begin : gen_cluster
            (* dont_touch = "true" *) reg                cl_valid;
            (* dont_touch = "true" *) reg [VMP_LOG2-1:0] cl_vmp;
            (* dont_touch = "true" *) reg [31:0]         cl_jx, cl_jy, cl_jz;
            (* dont_touch = "true" *) reg [15:0]         cl_jm;
            (* dont_touch = "true" *) reg                cl_acc_clr;
            (* dont_touch = "true" *) reg [15:0]         cl_eps2_log;
            (* dont_touch = "true" *) reg [5:0]          cl_scale_shift;
            // Cluster-local readout address registers (eliminates high-fanout arr_rd_vmp!)
            (* dont_touch = "true" *) reg [VMP_LOG2-1:0] cl_rd_vmp;
            (* dont_touch = "true" *) reg [2:0]          cl_rd_sub_d1, cl_rd_sub_d2;

            always @(posedge clk) begin
                if (!rstn) begin
                    cl_valid       <= 1'b0;
                    cl_vmp         <= {VMP_LOG2{1'b0}};
                    cl_jx          <= 32'd0;
                    cl_jy          <= 32'd0;
                    cl_jz          <= 32'd0;
                    cl_jm          <= 16'd0;
                    cl_acc_clr     <= 1'b0;
                    cl_eps2_log    <= 16'h8000;
                    cl_scale_shift <= 6'd32;
                    cl_rd_vmp      <= {VMP_LOG2{1'b0}};
                    cl_rd_sub_d1   <= 3'd0;
                    cl_rd_sub_d2   <= 3'd0;
                end else begin
                    cl_valid       <= b1_valid;
                    cl_vmp         <= b1_vmp;
                    cl_jx          <= b1_jx;
                    cl_jy          <= b1_jy;
                    cl_jz          <= b1_jz;
                    cl_jm          <= b1_jm;
                    cl_acc_clr     <= b1_acc_clr;
                    cl_eps2_log    <= b1_eps2_log;
                    cl_scale_shift <= b1_scale_shift;
                    cl_rd_vmp      <= rd_vmp;
                    cl_rd_sub_d1   <= rd_pipe[2:0];
                    cl_rd_sub_d2   <= cl_rd_sub_d1;
                end
            end

            wire [63:0] lp_fx  [0:7];
            wire [63:0] lp_fy  [0:7];
            wire [63:0] lp_fz  [0:7];
            wire [63:0] lp_pot [0:7];

            for (p = 0; p < 8; p = p + 1) begin : gen_pipe
                localparam PID = c * 8 + p;
                if (PID < NUM_PIPES) begin : gen_inst
                    wire w_i_en = i_wr_en && (i_wr_pipe == PID[PIPE_AW-1:0]);
                    grape_lns_pipe #(
                        .VMP_WAYS (VMP_WAYS),
                        .VMP_LOG2 (VMP_LOG2)
                    ) u_pipe (
                        .clk         (clk),
                        .rstn        (rstn),
                        .i_wr_en     (w_i_en),
                        .i_wr_addr   (i_wr_vmp),
                        .i_wr_x      (i_wr_x),
                        .i_wr_y      (i_wr_y),
                        .i_wr_z      (i_wr_z),
                        .acc_clr     (cl_acc_clr),
                        .acc_rd_addr (cl_rd_vmp),
                        .acc_rd_fx   (lp_fx[p]),
                        .acc_rd_fy   (lp_fy[p]),
                        .acc_rd_fz   (lp_fz[p]),
                        .acc_rd_pot  (lp_pot[p]),
                        .eps2_log    (cl_eps2_log),
                        .scale_shift (cl_scale_shift),
                        .j_valid     (cl_valid),
                        .vmp_sel     (cl_vmp),
                        .j_x         (cl_jx),
                        .j_y         (cl_jy),
                        .j_z         (cl_jz),
                        .j_mass_log  (cl_jm)
                    );
                end else begin : gen_tie
                    assign lp_fx[p]  = 64'd0;
                    assign lp_fy[p]  = 64'd0;
                    assign lp_fz[p]  = 64'd0;
                    assign lp_pot[p] = 64'd0;
                end
            end

            // Local 8:1 cluster readout register (Cycle 3: reads FF-registered lp_*)
            always @(posedge clk) begin
                if (!rstn) begin
                    cl_rd_fx[c]  <= 64'd0;
                    cl_rd_fy[c]  <= 64'd0;
                    cl_rd_fz[c]  <= 64'd0;
                    cl_rd_pot[c] <= 64'd0;
                end else begin
                    cl_rd_fx[c]  <= lp_fx[cl_rd_sub_d2];
                    cl_rd_fy[c]  <= lp_fy[cl_rd_sub_d2];
                    cl_rd_fz[c]  <= lp_fz[cl_rd_sub_d2];
                    cl_rd_pot[c] <= lp_pot[cl_rd_sub_d2];
                end
            end
        end
    endgenerate

    // Root cluster readout mux (Cycle 4)
    always @(posedge clk) begin
        if (!rstn) begin
            rd_cl_sel_d1 <= {(PIPE_AW-3){1'b0}};
            rd_cl_sel_d2 <= {(PIPE_AW-3){1'b0}};
            rd_cl_sel_d3 <= {(PIPE_AW-3){1'b0}};
            rd_fx        <= 64'd0;
            rd_fy        <= 64'd0;
            rd_fz        <= 64'd0;
            rd_pot       <= 64'd0;
        end else begin
            rd_cl_sel_d1 <= rd_pipe[PIPE_AW-1:3];
            rd_cl_sel_d2 <= rd_cl_sel_d1;
            rd_cl_sel_d3 <= rd_cl_sel_d2;
            if (rd_cl_sel_d3 < NUM_CLUSTERS) begin
                rd_fx  <= cl_rd_fx[rd_cl_sel_d3];
                rd_fy  <= cl_rd_fy[rd_cl_sel_d3];
                rd_fz  <= cl_rd_fz[rd_cl_sel_d3];
                rd_pot <= cl_rd_pot[rd_cl_sel_d3];
            end else begin
                rd_fx  <= 64'd0;
                rd_fy  <= 64'd0;
                rd_fz  <= 64'd0;
                rd_pot <= 64'd0;
            end
        end
    end

endmodule

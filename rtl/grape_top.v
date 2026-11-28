// ==============================================================================
// rtl/grape_top.v
//
// Top-level compute subsystem for XCKU5P Mini PCIe Collisionless GRAPE.
// Designed as a Vivado BD Module Reference (matches mandelbrot_top.v pattern):
//   - S_AXI (AXI4-Lite 32-bit, separate-beat AW/W capture) -> BAR0 CSRs
//   - M_AXI (AXI4 128-bit Master, Read+Write) -> smartconnect_0 S01_AXI -> DDR4
//   - On-chip UltraRAM j-particle buffer (65536 x 128b = 1 MB)
//   - Parameterized 64/48/32/80-pipe x 8-way VMP 17-bit LNS array
//   - 2-stage registered parameter validation (defeats Pitfall #7 timing bug)
//   - Scalar 2-FF CDC synchronizers (calib_s0, lnk_s0, irq_ack_s0) for XDC
//   - Watchdog, cycle counter, XOR-16 checksum, MSI-X usr_irq_req/ack, LED
// ==============================================================================
`timescale 1ns / 1ps
`include "grape_config.vh"

module grape_top #(
    parameter NUM_PIPES  = `GRAPE_NUM_PIPES,
    parameter VMP_WAYS   = `GRAPE_VMP_WAYS,
    parameter VMP_LOG2   = `GRAPE_VMP_LOG2,
    parameter FREQ_MHZ   = `GRAPE_FREQ_MHZ,
    parameter PROFILE_ID = `GRAPE_PROFILE_ID,
    parameter JBUF_DEPTH = `GRAPE_JBUF_DEPTH,
    parameter JBUF_AW    = `GRAPE_JBUF_AW
) (
    input  wire         clk,            // Compute clock (300/250/200 MHz)
    input  wire         rstn,           // Sync reset in compute domain
    input  wire         irq_clk,        // XDMA axi_aclk (125 MHz)
    input  wire         irq_rstn,       // XDMA axi_aresetn

    // Status & LED
    input  wire         pcie_lnk_up,
    input  wire         ddr_calib_done,
    output wire         led,

    // XDMA User IRQ (125 MHz domain)
    output reg  [0:0]   usr_irq_req,
    input  wire [0:0]   usr_irq_ack,

    // AXI4-Lite Slave (BAR0 CSR registers, 12-bit address)
    input  wire [11:0]  s_axi_awaddr,
    input  wire         s_axi_awvalid,
    output wire         s_axi_awready,
    input  wire [31:0]  s_axi_wdata,
    input  wire [3:0]   s_axi_wstrb,
    input  wire         s_axi_wvalid,
    output wire         s_axi_wready,
    output reg  [1:0]   s_axi_bresp,
    output reg          s_axi_bvalid,
    input  wire         s_axi_bready,
    input  wire [11:0]  s_axi_araddr,
    input  wire         s_axi_arvalid,
    output wire         s_axi_arready,
    output reg  [31:0]  s_axi_rdata,
    output reg  [1:0]   s_axi_rresp,
    output reg          s_axi_rvalid,
    input  wire         s_axi_rready,

    // AXI4 128-bit Master (DDR4 particle read + force/pot write)
    output wire [31:0]  m_axi_araddr,
    output wire [7:0]   m_axi_arlen,
    output wire [2:0]   m_axi_arsize,
    output wire [1:0]   m_axi_arburst,
    output wire [3:0]   m_axi_arcache,
    output wire [2:0]   m_axi_arprot,
    output wire         m_axi_arvalid,
    input  wire         m_axi_arready,
    input  wire [127:0] m_axi_rdata,
    input  wire [1:0]   m_axi_rresp,
    input  wire         m_axi_rlast,
    input  wire         m_axi_rvalid,
    output wire         m_axi_rready,

    output wire [31:0]  m_axi_awaddr,
    output wire [7:0]   m_axi_awlen,
    output wire [2:0]   m_axi_awsize,
    output wire [1:0]   m_axi_awburst,
    output wire [3:0]   m_axi_awcache,
    output wire [2:0]   m_axi_awprot,
    output wire         m_axi_awvalid,
    input  wire         m_axi_awready,
    output wire [127:0] m_axi_wdata,
    output wire [15:0]  m_axi_wstrb,
    output wire         m_axi_wlast,
    output wire         m_axi_wvalid,
    input  wire         m_axi_wready,
    input  wire [1:0]   m_axi_bresp,
    input  wire         m_axi_bvalid,
    output wire         m_axi_bready
);

    localparam BATCH_I = NUM_PIPES * VMP_WAYS;
    localparam PIPE_AW = 7;

    // ------------------------------------------------------------------
    // 2-FF Scalar CDC Synchronizers (match constrs/grape.xdc false paths)
    // ------------------------------------------------------------------
    (* ASYNC_REG = "TRUE" *) reg calib_s0, calib_s1;
    (* ASYNC_REG = "TRUE" *) reg lnk_s0,   lnk_s1;
    (* ASYNC_REG = "TRUE" *) reg irq_ack_s0, irq_ack_s1;

    always @(posedge clk) begin
        if (!rstn) begin
            calib_s0   <= 1'b0; calib_s1   <= 1'b0;
            lnk_s0     <= 1'b0; lnk_s1     <= 1'b0;
            irq_ack_s0 <= 1'b0; irq_ack_s1 <= 1'b0;
        end else begin
            calib_s0   <= ddr_calib_done; calib_s1   <= calib_s0;
            lnk_s0     <= pcie_lnk_up;    lnk_s1     <= lnk_s0;
            irq_ack_s0 <= usr_irq_ack[0]; irq_ack_s1 <= irq_ack_s0;
        end
    end

    // ------------------------------------------------------------------
    // CSR Registers (BAR0)
    // ------------------------------------------------------------------
    localparam [31:0] REG_ID_VAL  = 32'h47525035; // "GRP5"
    localparam [31:0] REG_VER_VAL = 32'h00010000; // v1.0

    reg [31:0] r_scratch;
    reg        r_led_xor;
    reg        r_irq_en;
    reg        r_irq_req;      // held level in compute clk domain
    reg [31:0] r_irq_count;
    reg [31:0] r_uptime_ms;
    reg [19:0] r_ms_cnt;

    reg [31:0] r_n_i;
    reg [31:0] r_n_j;
    reg [31:0] r_ddr_i_base;
    reg [31:0] r_ddr_j_base;
    reg [31:0] r_ddr_out_base;
    reg [15:0] r_eps2_log;
    reg [5:0]  r_scale_shift;

    reg        r_busy;
    reg        r_done;
    reg [7:0]  r_err_code;     // 0=ok, 1=param, 2=axi_err, 3=busy, 4=no_calib, 5=abort
    reg [63:0] r_cycles;

    assign led = (lnk_s1 & calib_s1) ^ r_led_xor;

    // 2-FF sync of r_irq_req into 125 MHz irq_clk domain
    (* ASYNC_REG = "TRUE" *) reg irq_req_125_s0, irq_req_125_s1;
    always @(posedge irq_clk) begin
        if (!irq_rstn) begin
            irq_req_125_s0 <= 1'b0;
            irq_req_125_s1 <= 1'b0;
            usr_irq_req    <= 1'b0;
        end else begin
            irq_req_125_s0 <= r_irq_req;
            irq_req_125_s1 <= irq_req_125_s0;
            usr_irq_req    <= irq_req_125_s1;
        end
    end

    // Uptime millisecond counter
    localparam [19:0] CYCLES_PER_MS = FREQ_MHZ * 1000 - 1;
    always @(posedge clk) begin
        if (!rstn) begin
            r_ms_cnt    <= 20'd0;
            r_uptime_ms <= 32'd0;
        end else if (r_ms_cnt == CYCLES_PER_MS) begin
            r_ms_cnt    <= 20'd0;
            r_uptime_ms <= r_uptime_ms + 32'd1;
        end else begin
            r_ms_cnt <= r_ms_cnt + 20'd1;
        end
    end

    // ------------------------------------------------------------------
    // AXI4-Lite Slave (proven separate-beat AW / W capture)
    // ------------------------------------------------------------------
    reg        aw_captured, w_captured;
    reg [11:0] aw_addr_lat;
    reg [31:0] w_data_lat;

    assign s_axi_awready = !aw_captured && !s_axi_bvalid;
    assign s_axi_wready  = !w_captured  && !s_axi_bvalid;
    assign s_axi_arready = !s_axi_rvalid;

    reg cmd_start_pulse;
    reg cmd_abort_pulse;
    reg cmd_irq_trig;

    // 2-stage registered parameter validation (defeats Pitfall #7)
    reg r_param_bad_s1, r_param_bad;
    always @(posedge clk) begin
        if (!rstn) begin
            r_param_bad_s1 <= 1'b1;
            r_param_bad    <= 1'b1;
        end else begin
            r_param_bad_s1 <= (r_n_i == 32'd0) || (r_n_j == 32'd0) ||
                              (r_n_j > JBUF_DEPTH) ||
                              (r_ddr_i_base[3:0] != 4'd0) ||
                              (r_ddr_j_base[3:0] != 4'd0) ||
                              (r_ddr_out_base[4:0] != 5'd0) ||
                              (r_ddr_i_base[31:30] != 2'd0) ||
                              (r_ddr_j_base[31:30] != 2'd0) ||
                              (r_ddr_out_base[31:30] != 2'd0);
            r_param_bad    <= r_param_bad_s1;
        end
    end

    // ------------------------------------------------------------------
    // On-chip UltraRAM j-particle cache (JBUF_DEPTH x 128-bit = 1 MB)
    // ------------------------------------------------------------------
    (* ram_style = "ultra", cascade_height = 4 *) reg [127:0] jbuf_mem [0:JBUF_DEPTH-1];
    reg [JBUF_AW-1:0] jbuf_wr_addr;
    reg               jbuf_wr_en;
    reg [127:0]       jbuf_wr_data;
    reg [JBUF_AW-1:0] jbuf_rd_addr;
    reg [127:0]       jbuf_rd_s1;
    reg [127:0]       jbuf_rd_s2;
    reg [127:0]       jbuf_rd_data;

    // 3-stage pipelined UltraRAM read (absorbs OREG_A + cascade reg for 300 MHz)
    always @(posedge clk) begin
        if (jbuf_wr_en)
            jbuf_mem[jbuf_wr_addr] <= jbuf_wr_data;
        jbuf_rd_s1   <= jbuf_mem[jbuf_rd_addr];
        jbuf_rd_s2   <= jbuf_rd_s1;
        jbuf_rd_data <= jbuf_rd_s2;
    end

    // ------------------------------------------------------------------
    // AXI4 128-bit DMA Engine
    // ------------------------------------------------------------------
    reg         dma_rd_start;
    reg [31:0]  dma_rd_addr;
    reg [23:0]  dma_rd_beats;
    wire        dma_rd_busy, dma_rd_done, dma_rd_err;
    wire        dma_rd_valid;
    reg         dma_rd_ready;
    wire [127:0] dma_rd_data;

    reg         dma_wr_start;
    reg [31:0]  dma_wr_addr;
    reg [23:0]  dma_wr_beats;
    wire        dma_wr_busy, dma_wr_done, dma_wr_err;
    wire [23:0] dma_wr_committed;
    wire [15:0] dma_wr_checksum;
    reg         dma_wr_valid;
    wire        dma_wr_ready;
    reg [127:0] dma_wr_data;
    reg         fsm_abort;

    grape_axi_dma u_dma (
        .clk                (clk),
        .rstn               (rstn),
        .rd_start           (dma_rd_start),
        .rd_base_addr       (dma_rd_addr),
        .rd_total_beats     (dma_rd_beats),
        .abort_req          (fsm_abort),
        .rd_busy            (dma_rd_busy),
        .rd_done            (dma_rd_done),
        .rd_err             (dma_rd_err),
        .rd_data_valid      (dma_rd_valid),
        .rd_data_ready      (dma_rd_ready),
        .rd_data            (dma_rd_data),
        .wr_start           (dma_wr_start),
        .wr_base_addr       (dma_wr_addr),
        .wr_total_beats     (dma_wr_beats),
        .wr_busy            (dma_wr_busy),
        .wr_done            (dma_wr_done),
        .wr_err             (dma_wr_err),
        .wr_beats_committed (dma_wr_committed),
        .wr_checksum        (dma_wr_checksum),
        .wr_data_valid      (dma_wr_valid),
        .wr_data_ready      (dma_wr_ready),
        .wr_data            (dma_wr_data),
        .m_axi_araddr       (m_axi_araddr),
        .m_axi_arlen        (m_axi_arlen),
        .m_axi_arsize       (m_axi_arsize),
        .m_axi_arburst      (m_axi_arburst),
        .m_axi_arcache      (m_axi_arcache),
        .m_axi_arprot       (m_axi_arprot),
        .m_axi_arvalid      (m_axi_arvalid),
        .m_axi_arready      (m_axi_arready),
        .m_axi_rdata        (m_axi_rdata),
        .m_axi_rresp        (m_axi_rresp),
        .m_axi_rlast        (m_axi_rlast),
        .m_axi_rvalid       (m_axi_rvalid),
        .m_axi_rready       (m_axi_rready),
        .m_axi_awaddr       (m_axi_awaddr),
        .m_axi_awlen        (m_axi_awlen),
        .m_axi_awsize       (m_axi_awsize),
        .m_axi_awburst      (m_axi_awburst),
        .m_axi_awcache      (m_axi_awcache),
        .m_axi_awprot       (m_axi_awprot),
        .m_axi_awvalid      (m_axi_awvalid),
        .m_axi_awready      (m_axi_awready),
        .m_axi_wdata        (m_axi_wdata),
        .m_axi_wstrb        (m_axi_wstrb),
        .m_axi_wlast        (m_axi_wlast),
        .m_axi_wvalid       (m_axi_wvalid),
        .m_axi_wready       (m_axi_wready),
        .m_axi_bresp        (m_axi_bresp),
        .m_axi_bvalid       (m_axi_bvalid),
        .m_axi_bready       (m_axi_bready)
    );

    // ------------------------------------------------------------------
    // Multi-Pipeline LNS Array (NUM_PIPES x 8-way VMP)
    // ------------------------------------------------------------------
    reg                arr_i_wr_en;
    reg [PIPE_AW-1:0]  arr_i_wr_pipe;
    reg [VMP_LOG2-1:0] arr_i_wr_vmp;
    reg [31:0]         arr_i_wr_x, arr_i_wr_y, arr_i_wr_z;
    reg                arr_acc_clr;
    reg [PIPE_AW-1:0]  arr_rd_pipe;
    reg [VMP_LOG2-1:0] arr_rd_vmp;
    wire [63:0]        arr_rd_fx, arr_rd_fy, arr_rd_fz, arr_rd_pot;
    reg                arr_j_valid;
    reg [VMP_LOG2-1:0] arr_vmp_sel;
    reg [31:0]         arr_jx, arr_jy, arr_jz;
    reg [15:0]         arr_jm;

    grape_pipe_array #(
        .NUM_PIPES (NUM_PIPES),
        .VMP_WAYS  (VMP_WAYS),
        .VMP_LOG2  (VMP_LOG2),
        .PIPE_AW   (PIPE_AW)
    ) u_array (
        .clk         (clk),
        .rstn        (rstn),
        .i_wr_en     (arr_i_wr_en),
        .i_wr_pipe   (arr_i_wr_pipe),
        .i_wr_vmp    (arr_i_wr_vmp),
        .i_wr_x      (arr_i_wr_x),
        .i_wr_y      (arr_i_wr_y),
        .i_wr_z      (arr_i_wr_z),
        .acc_clr     (arr_acc_clr),
        .rd_pipe     (arr_rd_pipe),
        .rd_vmp      (arr_rd_vmp),
        .rd_fx       (arr_rd_fx),
        .rd_fy       (arr_rd_fy),
        .rd_fz       (arr_rd_fz),
        .rd_pot      (arr_rd_pot),
        .eps2_log    (r_eps2_log),
        .scale_shift (r_scale_shift),
        .j_valid     (arr_j_valid),
        .vmp_sel     (arr_vmp_sel),
        .j_x         (arr_jx),
        .j_y         (arr_jy),
        .j_z         (arr_jz),
        .j_mass_log  (arr_jm)
    );

    // ------------------------------------------------------------------
    // Main Batch Compute FSM
    //   1. LOAD_J: DMA read all N_J particles into on-chip UltraRAM
    //   2. For each batch of up to BATCH_I (= NUM_PIPES * 8) target i-particles:
    //      a) LOAD_I: DMA read batch_cnt i-particles into pipe regfiles
    //      b) RUN_COMP: stream all N_J particles x 8 VMP ways (1 cycle/way)
    //      c) DRAIN: wait 16 cycles for 2-level broadcast + 13-stage pipeline
    //      d) WRITE_OUT: DMA write 2*batch_cnt 128b beats (32B/particle) to DDR4
    // ------------------------------------------------------------------
    localparam ST_IDLE      = 3'd0,
               ST_LOAD_J    = 3'd1,
               ST_LOAD_I    = 3'd2,
               ST_RUN_COMP  = 3'd3,
               ST_DRAIN     = 3'd4,
               ST_WRITE_OUT = 3'd5,
               ST_ABORT_WT  = 3'd6;

    reg [2:0]  st;
    reg [31:0] i_offset;
    reg [15:0] cur_batch_n;
    reg [15:0] load_idx;
    reg [JBUF_AW-1:0] j_idx;
    reg [VMP_LOG2-1:0] vmp_cnt;
    reg [4:0]  drain_cnt;
    reg [15:0] out_idx;
    reg        out_half;    // 0 = {fy, fx}, 1 = {pot, fz}
    reg [2:0]  out_rd_wait; // 4-cycle latency of u_array cluster->pipe->mux readout

    wire [31:0] rem_i = r_n_i - i_offset;
    wire [15:0] next_batch_n = (rem_i > BATCH_I) ? BATCH_I[15:0] : rem_i[15:0];

    // AXI-Lite write handling + FSM control
    always @(posedge clk) begin
        if (!rstn) begin
            aw_captured     <= 1'b0;
            w_captured      <= 1'b0;
            aw_addr_lat     <= 12'd0;
            w_data_lat      <= 32'd0;
            s_axi_bvalid    <= 1'b0;
            s_axi_bresp     <= 2'b00;
            s_axi_rvalid    <= 1'b0;
            s_axi_rdata     <= 32'd0;
            s_axi_rresp     <= 2'b00;
            r_scratch       <= 32'd0;
            r_led_xor       <= 1'b0;
            r_irq_en        <= 1'b0;
            r_irq_req       <= 1'b0;
            r_irq_count     <= 32'd0;
            r_n_i           <= 32'd0;
            r_n_j           <= 32'd0;
            r_ddr_i_base    <= 32'd0;
            r_ddr_j_base    <= 32'd0;
            r_ddr_out_base  <= 32'd0;
            r_eps2_log      <= 16'h8000;
            r_scale_shift   <= 6'd32;
            cmd_start_pulse <= 1'b0;
            cmd_abort_pulse <= 1'b0;
            cmd_irq_trig    <= 1'b0;
        end else begin
            cmd_start_pulse <= 1'b0;
            cmd_abort_pulse <= 1'b0;
            cmd_irq_trig    <= 1'b0;

            if (s_axi_bvalid && s_axi_bready)
                s_axi_bvalid <= 1'b0;

            if (s_axi_awvalid && s_axi_awready) begin
                aw_captured <= 1'b1;
                aw_addr_lat <= s_axi_awaddr;
            end
            if (s_axi_wvalid && s_axi_wready) begin
                w_captured <= 1'b1;
                w_data_lat <= s_axi_wdata;
            end

            if ((aw_captured || (s_axi_awvalid && s_axi_awready)) &&
                (w_captured  || (s_axi_wvalid  && s_axi_wready))  &&
                !s_axi_bvalid) begin
                aw_captured  <= 1'b0;
                w_captured   <= 1'b0;
                s_axi_bvalid <= 1'b1;
                s_axi_bresp  <= 2'b00;
                case (aw_captured ? aw_addr_lat[7:2] : s_axi_awaddr[7:2])
                    6'h02: r_scratch      <= (w_captured ? w_data_lat : s_axi_wdata); // 0x08
                    6'h04: r_led_xor      <= (w_captured ? w_data_lat[0] : s_axi_wdata[0]); // 0x10
                    6'h05: begin                                                       // 0x14 IRQ
                        cmd_irq_trig <= (w_captured ? w_data_lat[0] : s_axi_wdata[0]);
                        r_irq_en     <= (w_captured ? w_data_lat[1] : s_axi_wdata[1]);
                    end
                    6'h08: begin                                                       // 0x20 CTRL
                        cmd_start_pulse <= (w_captured ? w_data_lat[0] : s_axi_wdata[0]);
                        cmd_abort_pulse <= (w_captured ? w_data_lat[1] : s_axi_wdata[1]);
                    end
                    6'h09: r_n_i          <= (w_captured ? w_data_lat : s_axi_wdata); // 0x24
                    6'h0A: r_n_j          <= (w_captured ? w_data_lat : s_axi_wdata); // 0x28
                    6'h0B: r_ddr_i_base   <= (w_captured ? w_data_lat : s_axi_wdata); // 0x2C
                    6'h0C: r_ddr_j_base   <= (w_captured ? w_data_lat : s_axi_wdata); // 0x30
                    6'h0D: r_ddr_out_base <= (w_captured ? w_data_lat : s_axi_wdata); // 0x34
                    6'h0E: r_eps2_log     <= (w_captured ? w_data_lat[15:0] : s_axi_wdata[15:0]); // 0x38
                    6'h0F: r_scale_shift  <= (w_captured ? w_data_lat[5:0]  : s_axi_wdata[5:0]);  // 0x3C
                    default: ;
                endcase
            end

            // IRQ handshake
            if (cmd_irq_trig || (r_irq_en && r_done && !r_busy))
                r_irq_req <= 1'b1;
            if (r_irq_req && irq_ack_s1) begin
                r_irq_req   <= 1'b0;
                r_irq_count <= r_irq_count + 32'd1;
            end

            // AXI-Lite Read channel
            if (s_axi_rvalid && s_axi_rready)
                s_axi_rvalid <= 1'b0;
            if (s_axi_arvalid && s_axi_arready) begin
                s_axi_rvalid <= 1'b1;
                s_axi_rresp  <= 2'b00;
                case (s_axi_araddr[7:2])
                    6'h00: s_axi_rdata <= REG_ID_VAL;                                  // 0x00 ID
                    6'h01: s_axi_rdata <= REG_VER_VAL;                                 // 0x04 VERSION
                    6'h02: s_axi_rdata <= r_scratch;                                   // 0x08 SCRATCH
                    6'h03: s_axi_rdata <= {16'd0, r_err_code, 2'd0,
                                           (dma_rd_err | dma_wr_err), dma_wr_busy,
                                           calib_s1, lnk_s1, r_busy, r_done};          // 0x0C STATUS
                    6'h04: s_axi_rdata <= {31'd0, r_led_xor};                          // 0x10 LED
                    6'h05: s_axi_rdata <= {30'd0, r_irq_en, r_irq_req};                // 0x14 IRQ
                    6'h06: s_axi_rdata <= r_uptime_ms;                                 // 0x18 UPTIME_MS
                    6'h07: s_axi_rdata <= r_irq_count;                                 // 0x1C IRQ_COUNT
                    6'h09: s_axi_rdata <= r_n_i;                                       // 0x24 N_I
                    6'h0A: s_axi_rdata <= r_n_j;                                       // 0x28 N_J
                    6'h0B: s_axi_rdata <= r_ddr_i_base;                                // 0x2C DDR_I_BASE
                    6'h0C: s_axi_rdata <= r_ddr_j_base;                                // 0x30 DDR_J_BASE
                    6'h0D: s_axi_rdata <= r_ddr_out_base;                              // 0x34 DDR_OUT_BASE
                    6'h0E: s_axi_rdata <= {16'd0, r_eps2_log};                         // 0x38 EPS2_LOG
                    6'h0F: s_axi_rdata <= {26'd0, r_scale_shift};                      // 0x3C SCALE_SHIFT
                    6'h10: s_axi_rdata <= {8'd0, dma_wr_committed};                    // 0x40 BEATS_WR
                    6'h11: s_axi_rdata <= {16'd0, dma_wr_checksum};                    // 0x44 CHECKSUM
                    6'h12: s_axi_rdata <= r_cycles[31:0];                              // 0x48 CYCLES_LO
                    6'h13: s_axi_rdata <= r_cycles[63:32];                             // 0x4C CYCLES_HI
                    6'h14: s_axi_rdata <= {PROFILE_ID[7:0], FREQ_MHZ[7:0],
                                           VMP_WAYS[7:0], NUM_PIPES[7:0]};             // 0x50 CAP
                    default: s_axi_rdata <= 32'd0;
                endcase
            end
        end
    end

    // Compute Controller FSM
    always @(posedge clk) begin
        if (!rstn) begin
            st           <= ST_IDLE;
            r_busy       <= 1'b0;
            r_done       <= 1'b0;
            r_err_code   <= 8'd0;
            r_cycles     <= 64'd0;
            fsm_abort    <= 1'b0;
            dma_rd_start <= 1'b0;
            dma_rd_addr  <= 32'd0;
            dma_rd_beats <= 24'd0;
            dma_rd_ready <= 1'b0;
            dma_wr_start <= 1'b0;
            dma_wr_addr  <= 32'd0;
            dma_wr_beats <= 24'd0;
            dma_wr_valid <= 1'b0;
            dma_wr_data  <= 128'd0;
            jbuf_wr_en   <= 1'b0;
            jbuf_wr_addr <= {JBUF_AW{1'b0}};
            jbuf_wr_data <= 128'd0;
            jbuf_rd_addr <= {JBUF_AW{1'b0}};
            arr_i_wr_en  <= 1'b0;
            arr_i_wr_pipe<= {PIPE_AW{1'b0}};
            arr_i_wr_vmp <= {VMP_LOG2{1'b0}};
            arr_i_wr_x   <= 32'd0; arr_i_wr_y <= 32'd0; arr_i_wr_z <= 32'd0;
            arr_acc_clr  <= 1'b0;
            arr_rd_pipe  <= {PIPE_AW{1'b0}};
            arr_rd_vmp   <= {VMP_LOG2{1'b0}};
            arr_j_valid  <= 1'b0;
            arr_vmp_sel  <= {VMP_LOG2{1'b0}};
            arr_jx <= 32'd0; arr_jy <= 32'd0; arr_jz <= 32'd0; arr_jm <= 16'd0;
            i_offset     <= 32'd0;
            cur_batch_n  <= 16'd0;
            load_idx     <= 16'd0;
            j_idx        <= {JBUF_AW{1'b0}};
            vmp_cnt      <= {VMP_LOG2{1'b0}};
            drain_cnt    <= 5'd0;
            out_idx      <= 16'd0;
            out_half     <= 1'b0;
            out_rd_wait  <= 3'd0;
        end else begin
            // Default 1-cycle pulses
            dma_rd_start <= 1'b0;
            dma_wr_start <= 1'b0;
            jbuf_wr_en   <= 1'b0;
            arr_i_wr_en  <= 1'b0;
            arr_acc_clr  <= 1'b0;
            arr_j_valid  <= 1'b0;
            fsm_abort    <= 1'b0;

            if (r_busy)
                r_cycles <= r_cycles + 64'd1;

            if (cmd_abort_pulse && r_busy) begin
                fsm_abort  <= 1'b1;
                r_err_code <= 8'd5;
                st         <= ST_ABORT_WT;
            end else case (st)
                ST_IDLE: begin
                    dma_rd_ready <= 1'b0;
                    dma_wr_valid <= 1'b0;
                    if (cmd_start_pulse) begin
                        r_done <= 1'b0;
                        if (!calib_s1) begin
                            r_err_code <= 8'd4;
                        end else if (r_param_bad) begin
                            r_err_code <= 8'd1;
                        end else begin
                            r_busy       <= 1'b1;
                            r_err_code   <= 8'd0;
                            r_cycles     <= 64'd0;
                            i_offset     <= 32'd0;
                            load_idx     <= 16'd0;
                            dma_rd_addr  <= r_ddr_j_base;
                            dma_rd_beats <= r_n_j[23:0];
                            dma_rd_start <= 1'b1;
                            dma_rd_ready <= 1'b1;
                            st           <= ST_LOAD_J;
                        end
                    end
                end

                ST_LOAD_J: begin
                    dma_rd_ready <= 1'b1;
                    if (dma_rd_valid) begin
                        jbuf_wr_en   <= 1'b1;
                        jbuf_wr_addr <= load_idx[JBUF_AW-1:0];
                        jbuf_wr_data <= dma_rd_data;
                        load_idx     <= load_idx + 16'd1;
                    end
                    if (dma_rd_done) begin
                        if (dma_rd_err) begin
                            r_err_code <= 8'd2;
                            r_busy     <= 1'b0;
                            r_done     <= 1'b1;
                            st         <= ST_IDLE;
                        end else begin
                            cur_batch_n  <= next_batch_n;
                            load_idx     <= 16'd0;
                            arr_acc_clr  <= 1'b1;
                            dma_rd_addr  <= r_ddr_i_base;
                            dma_rd_beats <= {8'd0, next_batch_n};
                            dma_rd_start <= 1'b1;
                            st           <= ST_LOAD_I;
                        end
                    end
                end

                ST_LOAD_I: begin
                    dma_rd_ready <= 1'b1;
                    if (dma_rd_valid) begin
                        arr_i_wr_en   <= 1'b1;
                        arr_i_wr_pipe <= load_idx[VMP_LOG2 + PIPE_AW - 1 : VMP_LOG2];
                        arr_i_wr_vmp  <= load_idx[VMP_LOG2-1:0];
                        arr_i_wr_x    <= dma_rd_data[31:0];
                        arr_i_wr_y    <= dma_rd_data[63:32];
                        arr_i_wr_z    <= dma_rd_data[95:64];
                        load_idx      <= load_idx + 16'd1;
                    end
                    if (dma_rd_done) begin
                        dma_rd_ready <= 1'b0;
                        j_idx        <= {JBUF_AW{1'b0}};
                        jbuf_rd_addr <= {JBUF_AW{1'b0}};
                        vmp_cnt      <= {VMP_LOG2{1'b0}};
                        drain_cnt    <= 5'd0;
                        st           <= ST_RUN_COMP;
                    end
                end

                ST_RUN_COMP: begin
                    // 3-cycle UltraRAM pipeline: 3 prime cycles, then prefetch at vmp_cnt == VMP_WAYS - 4
                    if (drain_cnt < 5'd3) begin
                        drain_cnt <= drain_cnt + 5'd1;
                    end else begin
                        arr_j_valid <= 1'b1;
                        arr_vmp_sel <= vmp_cnt;
                        arr_jx      <= jbuf_rd_data[31:0];
                        arr_jy      <= jbuf_rd_data[63:32];
                        arr_jz      <= jbuf_rd_data[95:64];
                        arr_jm      <= jbuf_rd_data[111:96];

                        if (vmp_cnt == (VMP_WAYS - 4)) begin
                            // Prefetch next j-particle 3 cycles early for 3-stage pipelined UltraRAM
                            if ({16'd0, j_idx} + 32'd1 < r_n_j)
                                jbuf_rd_addr <= j_idx + 16'd1;
                        end
                        if (vmp_cnt == (VMP_WAYS - 1)) begin
                            vmp_cnt <= {VMP_LOG2{1'b0}};
                            if ({16'd0, j_idx} + 32'd1 >= r_n_j) begin
                                drain_cnt <= 5'd0;
                                st        <= ST_DRAIN;
                            end else begin
                                j_idx <= j_idx + 16'd1;
                            end
                        end else begin
                            vmp_cnt <= vmp_cnt + 3'd1;
                        end
                    end
                end

                ST_DRAIN: begin
                    // Wait 22 cycles for 2-level broadcast + 16-cycle pipeline + margin
                    if (drain_cnt == 5'd26) begin
                        out_idx      <= 16'd0;
                        out_half     <= 1'b0;
                        out_rd_wait  <= 3'd4;
                        arr_rd_pipe  <= {PIPE_AW{1'b0}};
                        arr_rd_vmp   <= {VMP_LOG2{1'b0}};
                        dma_wr_addr  <= r_ddr_out_base + {i_offset[26:0], 5'd0};
                        dma_wr_beats <= {7'd0, cur_batch_n, 1'b0}; // 2 beats (32B) per i-particle
                        dma_wr_start <= 1'b1;
                        st           <= ST_WRITE_OUT;
                    end else begin
                        drain_cnt <= drain_cnt + 5'd1;
                    end
                end

                ST_WRITE_OUT: begin
                    if (dma_wr_valid && dma_wr_ready)
                        dma_wr_valid <= 1'b0;

                    if (out_rd_wait != 3'd0) begin
                        out_rd_wait <= out_rd_wait - 3'd1;
                    end else if (!dma_wr_valid || dma_wr_ready) begin
                        if (out_idx < cur_batch_n) begin
                            dma_wr_valid <= 1'b1;
                            if (!out_half) begin
                                dma_wr_data <= {arr_rd_fy, arr_rd_fx};
                                out_half    <= 1'b1;
                            end else begin
                                dma_wr_data <= {arr_rd_pot, arr_rd_fz};
                                out_half    <= 1'b0;
                                out_idx     <= out_idx + 16'd1;
                                arr_rd_pipe <= (out_idx + 16'd1) >> VMP_LOG2;
                                arr_rd_vmp  <= (out_idx + 16'd1) & (VMP_WAYS - 1);
                                out_rd_wait <= 3'd4;
                            end
                        end
                    end

                    if (dma_wr_done) begin
                        dma_wr_valid <= 1'b0;
                        if (dma_wr_err) begin
                            r_err_code <= 8'd2;
                            r_busy     <= 1'b0;
                            r_done     <= 1'b1;
                            st         <= ST_IDLE;
                        end else if (i_offset + {16'd0, cur_batch_n} >= r_n_i) begin
                            r_busy <= 1'b0;
                            r_done <= 1'b1;
                            st     <= ST_IDLE;
                        end else begin
                            i_offset     <= i_offset + {16'd0, cur_batch_n};
                            cur_batch_n  <= ((r_n_i - (i_offset + {16'd0, cur_batch_n})) > BATCH_I)
                                            ? BATCH_I[15:0]
                                            : (r_n_i - (i_offset + {16'd0, cur_batch_n}));
                            load_idx     <= 16'd0;
                            arr_acc_clr  <= 1'b1;
                            dma_rd_addr  <= r_ddr_i_base + ((i_offset + {16'd0, cur_batch_n}) << 4);
                            dma_rd_beats <= ((r_n_i - (i_offset + {16'd0, cur_batch_n})) > BATCH_I)
                                            ? BATCH_I[23:0]
                                            : (r_n_i - (i_offset + {16'd0, cur_batch_n}));
                            dma_rd_start <= 1'b1;
                            dma_rd_ready <= 1'b1;
                            st           <= ST_LOAD_I;
                        end
                    end
                end

                ST_ABORT_WT: begin
                    dma_rd_ready <= 1'b1;
                    dma_wr_valid <= 1'b0;
                    if (!dma_rd_busy && !dma_wr_busy) begin
                        r_busy <= 1'b0;
                        r_done <= 1'b1;
                        st     <= ST_IDLE;
                    end
                end

                default: st <= ST_IDLE;
            endcase
        end
    end

endmodule

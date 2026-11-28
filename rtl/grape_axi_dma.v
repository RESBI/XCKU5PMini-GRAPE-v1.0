// ==============================================================================
// rtl/grape_axi_dma.v
//
// Full-duplex 128-bit AXI4 Master DMA engine (Read + Write) for XCKU5P GRAPE.
//   - Burst size: up to 16 beats x 16B = 256B, strictly 4 KB boundary safe.
//   - Read channel: streams 128-bit beats (1 particle/beat) from DDR4 with
//     clean abort drain (never abandons an in-flight AR burst).
//   - Write channel: streams 128-bit beats (2 beats = 32B force/pot result)
//     to DDR4 with 2-entry skid buffer (zero 50%-throughput prefetch bubble)
//     and clean abort zero-fill so AXI interconnect never hangs.
//   - Captures RRESP/BRESP != OKAY as axi_err.
//   - Computes running XOR-16 checksum over all committed write beats.
// ==============================================================================
`timescale 1ns / 1ps

module grape_axi_dma (
    input  wire         clk,
    input  wire         rstn,

    // Read command interface (beat count = 16-byte beats)
    input  wire         rd_start,
    input  wire [31:0]  rd_base_addr,
    input  wire [23:0]  rd_total_beats,
    input  wire         abort_req,
    output reg          rd_busy,
    output reg          rd_done,
    output reg          rd_err,

    // Read stream output (valid/ready)
    output reg          rd_data_valid,
    input  wire         rd_data_ready,
    output reg  [127:0] rd_data,

    // Write command interface (beat count = 16-byte beats)
    input  wire         wr_start,
    input  wire [31:0]  wr_base_addr,
    input  wire [23:0]  wr_total_beats,
    output reg          wr_busy,
    output reg          wr_done,
    output reg          wr_err,
    output reg  [23:0]  wr_beats_committed,
    output reg  [15:0]  wr_checksum,

    // Write stream input (valid/ready)
    input  wire         wr_data_valid,
    output wire         wr_data_ready,
    input  wire [127:0] wr_data,

    // AXI4 128-bit Master Interface (connects to smartconnect_0 S01_AXI)
    output reg  [31:0]  m_axi_araddr,
    output reg  [7:0]   m_axi_arlen,
    output wire [2:0]   m_axi_arsize,
    output wire [1:0]   m_axi_arburst,
    output wire [3:0]   m_axi_arcache,
    output wire [2:0]   m_axi_arprot,
    output reg          m_axi_arvalid,
    input  wire         m_axi_arready,

    input  wire [127:0] m_axi_rdata,
    input  wire [1:0]   m_axi_rresp,
    input  wire         m_axi_rlast,
    input  wire         m_axi_rvalid,
    output wire         m_axi_rready,

    output reg  [31:0]  m_axi_awaddr,
    output reg  [7:0]   m_axi_awlen,
    output wire [2:0]   m_axi_awsize,
    output wire [1:0]   m_axi_awburst,
    output wire [3:0]   m_axi_awcache,
    output wire [2:0]   m_axi_awprot,
    output reg          m_axi_awvalid,
    input  wire         m_axi_awready,

    output reg  [127:0] m_axi_wdata,
    output wire [15:0]  m_axi_wstrb,
    output reg          m_axi_wlast,
    output reg          m_axi_wvalid,
    input  wire         m_axi_wready,

    input  wire [1:0]   m_axi_bresp,
    input  wire         m_axi_bvalid,
    output wire         m_axi_bready
);

    assign m_axi_arsize  = 3'b100; // 16 bytes/beat
    assign m_axi_arburst = 2'b01;  // INCR
    assign m_axi_arcache = 4'b0011;
    assign m_axi_arprot  = 3'b000;

    assign m_axi_awsize  = 3'b100; // 16 bytes/beat
    assign m_axi_awburst = 2'b01;  // INCR
    assign m_axi_awcache = 4'b0011;
    assign m_axi_awprot  = 3'b000;
    assign m_axi_wstrb   = 16'hFFFF;
    assign m_axi_bready  = 1'b1;

    // ------------------------------------------------------------------
    // READ ENGINE (16-beat max burst, 4KB boundary safe, clean abort drain)
    // ------------------------------------------------------------------
    localparam RD_IDLE = 2'd0, RD_AR = 2'd1, RD_DATA = 2'd2;
    reg [1:0]  rd_st;
    reg [31:0] rd_cur_addr;
    reg [23:0] rd_rem_beats;
    reg        rd_aborting;
    reg [7:0]  rd_burst_beats;

    // Bytes left to next 4KB boundary divided by 16B
    wire [8:0] rd_4kb_beats = 9'd256 - {1'b0, rd_cur_addr[11:4]};
    wire [8:0] rd_cap_16    = (rd_rem_beats > 24'd16) ? 9'd16 : rd_rem_beats[8:0];
    wire [8:0] rd_next_len  = (rd_cap_16 > rd_4kb_beats) ? rd_4kb_beats : rd_cap_16;

    // Accept R beats when output register is free or being consumed, OR while draining abort
    assign m_axi_rready = (rd_st == RD_DATA) && (rd_aborting || !rd_data_valid || rd_data_ready);

    always @(posedge clk) begin
        if (!rstn) begin
            rd_st          <= RD_IDLE;
            rd_busy        <= 1'b0;
            rd_done        <= 1'b0;
            rd_err         <= 1'b0;
            rd_cur_addr    <= 32'd0;
            rd_rem_beats   <= 24'd0;
            rd_aborting    <= 1'b0;
            rd_burst_beats <= 8'd0;
            m_axi_araddr   <= 32'd0;
            m_axi_arlen    <= 8'd0;
            m_axi_arvalid  <= 1'b0;
            rd_data_valid  <= 1'b0;
            rd_data        <= 128'd0;
        end else begin
            rd_done <= 1'b0;

            if (rd_data_valid && rd_data_ready)
                rd_data_valid <= 1'b0;

            if (rd_busy && abort_req)
                rd_aborting <= 1'b1;

            case (rd_st)
                RD_IDLE: begin
                    if (rd_start && (rd_total_beats != 24'd0)) begin
                        rd_busy      <= 1'b1;
                        rd_err       <= 1'b0;
                        rd_cur_addr  <= rd_base_addr;
                        rd_rem_beats <= rd_total_beats;
                        rd_aborting  <= 1'b0;
                        rd_st        <= RD_AR;
                    end else if (rd_start) begin
                        rd_done <= 1'b1;
                    end
                end

                RD_AR: begin
                    if (rd_aborting || (rd_rem_beats == 24'd0)) begin
                        if (!m_axi_arvalid) begin
                            rd_busy <= 1'b0;
                            rd_done <= 1'b1;
                            rd_st   <= RD_IDLE;
                        end
                    end else if (!m_axi_arvalid) begin
                        m_axi_araddr   <= rd_cur_addr;
                        m_axi_arlen    <= rd_next_len[7:0] - 8'd1;
                        rd_burst_beats <= rd_next_len[7:0];
                        m_axi_arvalid  <= 1'b1;
                    end

                    if (m_axi_arvalid && m_axi_arready) begin
                        m_axi_arvalid <= 1'b0;
                        rd_st         <= RD_DATA;
                    end
                end

                RD_DATA: begin
                    if (m_axi_rvalid && m_axi_rready) begin
                        if (m_axi_rresp != 2'b00)
                            rd_err <= 1'b1;
                        if (!rd_aborting) begin
                            rd_data_valid <= 1'b1;
                            rd_data       <= m_axi_rdata;
                        end
                        if (m_axi_rlast) begin
                            rd_cur_addr  <= rd_cur_addr + {20'd0, rd_burst_beats, 4'd0};
                            rd_rem_beats <= rd_rem_beats - {16'd0, rd_burst_beats};
                            rd_st        <= RD_AR;
                        end
                    end
                end

                default: rd_st <= RD_IDLE;
            endcase
        end
    end

    // ------------------------------------------------------------------
    // WRITE ENGINE (16-beat max burst, 4KB safe, 2-entry skid buffer, abort zero-fill)
    // ------------------------------------------------------------------
    localparam WR_IDLE = 2'd0, WR_AW = 2'd1, WR_DATA = 2'd2, WR_RESP = 2'd3;
    reg [1:0]  wr_st;
    reg [31:0] wr_cur_addr;
    reg [23:0] wr_rem_beats;
    reg        wr_aborting;
    reg [7:0]  wr_burst_beats;
    reg [7:0]  wr_beat_idx;

    // 1-slot skid buffer ahead of m_axi_wdata (eliminates 50% bubble on W stall)
    reg         skid_valid;
    reg [127:0] skid_data;

    wire [8:0] wr_4kb_beats = 9'd256 - {1'b0, wr_cur_addr[11:4]};
    wire [8:0] wr_cap_16    = (wr_rem_beats > 24'd16) ? 9'd16 : wr_rem_beats[8:0];
    wire [8:0] wr_next_len  = (wr_cap_16 > wr_4kb_beats) ? wr_4kb_beats : wr_cap_16;

    wire w_fire = m_axi_wvalid && m_axi_wready;
    assign wr_data_ready = (wr_st == WR_DATA) && !wr_aborting && !skid_valid;

    // XOR-16 fold of 128-bit beat
    function [15:0] xor16_128;
        input [127:0] d;
        begin
            xor16_128 = d[15:0] ^ d[31:16] ^ d[47:32] ^ d[63:48] ^
                        d[79:64] ^ d[95:80] ^ d[111:96] ^ d[127:112];
        end
    endfunction

    always @(posedge clk) begin
        if (!rstn) begin
            wr_st              <= WR_IDLE;
            wr_busy            <= 1'b0;
            wr_done            <= 1'b0;
            wr_err             <= 1'b0;
            wr_beats_committed <= 24'd0;
            wr_checksum        <= 16'd0;
            wr_cur_addr        <= 32'd0;
            wr_rem_beats       <= 24'd0;
            wr_aborting        <= 1'b0;
            wr_burst_beats     <= 8'd0;
            wr_beat_idx        <= 8'd0;
            skid_valid         <= 1'b0;
            skid_data          <= 128'd0;
            m_axi_awaddr       <= 32'd0;
            m_axi_awlen        <= 8'd0;
            m_axi_awvalid      <= 1'b0;
            m_axi_wdata        <= 128'd0;
            m_axi_wlast        <= 1'b0;
            m_axi_wvalid       <= 1'b0;
        end else begin
            wr_done <= 1'b0;
            if (wr_busy && abort_req)
                wr_aborting <= 1'b1;

            case (wr_st)
                WR_IDLE: begin
                    skid_valid <= 1'b0;
                    if (wr_start && (wr_total_beats != 24'd0)) begin
                        wr_busy            <= 1'b1;
                        wr_err             <= 1'b0;
                        wr_beats_committed <= 24'd0;
                        wr_checksum        <= 16'd0;
                        wr_cur_addr        <= wr_base_addr;
                        wr_rem_beats       <= wr_total_beats;
                        wr_aborting        <= 1'b0;
                        wr_st              <= WR_AW;
                    end else if (wr_start) begin
                        wr_done <= 1'b1;
                    end
                end

                WR_AW: begin
                    if (wr_aborting || (wr_rem_beats == 24'd0)) begin
                        if (!m_axi_awvalid) begin
                            wr_busy <= 1'b0;
                            wr_done <= 1'b1;
                            wr_st   <= WR_IDLE;
                        end
                    end else if (!m_axi_awvalid) begin
                        m_axi_awaddr   <= wr_cur_addr;
                        m_axi_awlen    <= wr_next_len[7:0] - 8'd1;
                        wr_burst_beats <= wr_next_len[7:0];
                        wr_beat_idx    <= 8'd0;
                        m_axi_awvalid  <= 1'b1;
                    end

                    if (m_axi_awvalid && m_axi_awready) begin
                        m_axi_awvalid <= 1'b0;
                        wr_st         <= WR_DATA;
                    end
                end

                WR_DATA: begin
                    // Capture upstream beat into skid slot if output is stalled
                    if (wr_data_valid && wr_data_ready) begin
                        if (!m_axi_wvalid || (w_fire && !m_axi_wlast)) begin
                            // Direct launch into m_axi_wdata
                            m_axi_wdata  <= wr_data;
                            m_axi_wvalid <= 1'b1;
                            m_axi_wlast  <= ((w_fire ? (wr_beat_idx + 8'd1) : wr_beat_idx) == (wr_burst_beats - 8'd1));
                        end else begin
                            // Hold in skid register (especially safe on w_fire && wlast!)
                            skid_valid <= 1'b1;
                            skid_data  <= wr_data;
                        end
                    end else if (wr_aborting && (!m_axi_wvalid || (w_fire && !m_axi_wlast))) begin
                        // Clean abort zero-fill to finish the active AXI burst legally
                        m_axi_wdata  <= 128'd0;
                        m_axi_wvalid <= 1'b1;
                        m_axi_wlast  <= ((w_fire ? (wr_beat_idx + 8'd1) : wr_beat_idx) == (wr_burst_beats - 8'd1));
                    end else if (skid_valid && (!m_axi_wvalid || (w_fire && !m_axi_wlast))) begin
                        m_axi_wdata  <= skid_data;
                        m_axi_wvalid <= 1'b1;
                        m_axi_wlast  <= ((w_fire ? (wr_beat_idx + 8'd1) : wr_beat_idx) == (wr_burst_beats - 8'd1));
                        skid_valid   <= 1'b0;
                    end else if (w_fire) begin
                        m_axi_wvalid <= 1'b0;
                        m_axi_wlast  <= 1'b0;
                    end

                    if (w_fire) begin
                        wr_beats_committed <= wr_beats_committed + 24'd1;
                        wr_checksum        <= wr_checksum ^ xor16_128(m_axi_wdata);
                        wr_beat_idx        <= wr_beat_idx + 8'd1;
                        if (m_axi_wlast) begin
                            m_axi_wvalid <= 1'b0;
                            m_axi_wlast  <= 1'b0;
                            wr_st        <= WR_RESP;
                        end
                    end
                end

                WR_RESP: begin
                    if (m_axi_bvalid && m_axi_bready) begin
                        if (m_axi_bresp != 2'b00)
                            wr_err <= 1'b1;
                        wr_cur_addr  <= wr_cur_addr + {20'd0, wr_burst_beats, 4'd0};
                        wr_rem_beats <= wr_rem_beats - {16'd0, wr_burst_beats};
                        wr_st        <= WR_AW;
                    end
                end

                default: wr_st <= WR_IDLE;
            endcase
        end
    end

endmodule

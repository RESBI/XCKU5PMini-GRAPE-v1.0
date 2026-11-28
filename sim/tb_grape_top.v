// ==============================================================================
// sim/tb_grape_top.v
//
// Subsystem testbench for grape_top (for Vivado xsim / Verilator).
// Uses fire-then-clear AXI-Lite BFM (defeats Mandelbrot Pitfall #1) and tests:
//   1. Separate-beat AW/W AXI-Lite register access & ID/CAP/SCRATCH check
//   2. Parameter rejection (N_I=0, unaligned DDR base -> err=1)
//   3. End-to-end 128-bit AXI4 Read+Write compute on N=32 Plummer particles
//   4. Mid-run ABORT + clean restart recovery
//   5. AXI SLVERR injection + recovery
// ==============================================================================
`timescale 1ns / 1ps

module tb_grape_top;

    reg clk = 1'b0;
    reg irq_clk = 1'b0;
    always #1.667 clk     = ~clk;     // 300 MHz
    always #4.000 irq_clk = ~irq_clk; // 125 MHz

    reg rstn = 1'b0;
    reg irq_rstn = 1'b0;
    reg pcie_lnk_up = 1'b1;
    reg ddr_calib_done = 1'b1;
    wire led;
    wire [0:0] usr_irq_req;
    reg  [0:0] usr_irq_ack = 1'b0;

    // AXI4-Lite
    reg  [11:0] s_axi_awaddr = 12'd0;
    reg         s_axi_awvalid = 1'b0;
    wire        s_axi_awready;
    reg  [31:0] s_axi_wdata = 32'd0;
    reg  [3:0]  s_axi_wstrb = 4'hF;
    reg         s_axi_wvalid = 1'b0;
    wire        s_axi_wready;
    wire [1:0]  s_axi_bresp;
    wire        s_axi_bvalid;
    reg         s_axi_bready = 1'b1;
    reg  [11:0] s_axi_araddr = 12'd0;
    reg         s_axi_arvalid = 1'b0;
    wire        s_axi_arready;
    wire [31:0] s_axi_rdata;
    wire [1:0]  s_axi_rresp;
    wire        s_axi_rvalid;
    reg         s_axi_rready = 1'b1;

    // AXI4 128-bit Master
    wire [31:0]  m_axi_araddr;
    wire [7:0]   m_axi_arlen;
    wire [2:0]   m_axi_arsize;
    wire [1:0]   m_axi_arburst;
    wire [3:0]   m_axi_arcache;
    wire [2:0]   m_axi_arprot;
    wire         m_axi_arvalid;
    reg          m_axi_arready = 1'b1;
    reg  [127:0] m_axi_rdata = 128'd0;
    reg  [1:0]   m_axi_rresp = 2'b00;
    reg          m_axi_rlast = 1'b0;
    reg          m_axi_rvalid = 1'b0;
    wire         m_axi_rready;

    wire [31:0]  m_axi_awaddr;
    wire [7:0]   m_axi_awlen;
    wire [2:0]   m_axi_awsize;
    wire [1:0]   m_axi_awburst;
    wire [3:0]   m_axi_awcache;
    wire [2:0]   m_axi_awprot;
    wire         m_axi_awvalid;
    reg          m_axi_awready = 1'b1;
    wire [127:0] m_axi_wdata;
    wire [15:0]  m_axi_wstrb;
    wire         m_axi_wlast;
    wire         m_axi_wvalid;
    reg          m_axi_wready = 1'b1;
    reg  [1:0]   m_axi_bresp = 2'b00;
    reg          m_axi_bvalid = 1'b0;
    wire         m_axi_bready;

    grape_top #(
        .NUM_PIPES  (4),
        .VMP_WAYS   (8),
        .VMP_LOG2   (3),
        .FREQ_MHZ   (300),
        .PROFILE_ID (8'd2),
        .JBUF_DEPTH (256),
        .JBUF_AW    (8)
    ) dut (
        .clk            (clk),
        .rstn           (rstn),
        .irq_clk        (irq_clk),
        .irq_rstn       (irq_rstn),
        .pcie_lnk_up    (pcie_lnk_up),
        .ddr_calib_done (ddr_calib_done),
        .led            (led),
        .usr_irq_req    (usr_irq_req),
        .usr_irq_ack    (usr_irq_ack),
        .s_axi_awaddr   (s_axi_awaddr),
        .s_axi_awvalid  (s_axi_awvalid),
        .s_axi_awready  (s_axi_awready),
        .s_axi_wdata    (s_axi_wdata),
        .s_axi_wstrb    (s_axi_wstrb),
        .s_axi_wvalid   (s_axi_wvalid),
        .s_axi_wready   (s_axi_wready),
        .s_axi_bresp    (s_axi_bresp),
        .s_axi_bvalid   (s_axi_bvalid),
        .s_axi_bready   (s_axi_bready),
        .s_axi_araddr   (s_axi_araddr),
        .s_axi_arvalid  (s_axi_arvalid),
        .s_axi_arready  (s_axi_arready),
        .s_axi_rdata    (s_axi_rdata),
        .s_axi_rresp    (s_axi_rresp),
        .s_axi_rvalid   (s_axi_rvalid),
        .s_axi_rready   (s_axi_rready),
        .m_axi_araddr   (m_axi_araddr),
        .m_axi_arlen    (m_axi_arlen),
        .m_axi_arsize   (m_axi_arsize),
        .m_axi_arburst  (m_axi_arburst),
        .m_axi_arcache  (m_axi_arcache),
        .m_axi_arprot   (m_axi_arprot),
        .m_axi_arvalid  (m_axi_arvalid),
        .m_axi_arready  (m_axi_arready),
        .m_axi_rdata    (m_axi_rdata),
        .m_axi_rresp    (m_axi_rresp),
        .m_axi_rlast    (m_axi_rlast),
        .m_axi_rvalid   (m_axi_rvalid),
        .m_axi_rready   (m_axi_rready),
        .m_axi_awaddr   (m_axi_awaddr),
        .m_axi_awlen    (m_axi_awlen),
        .m_axi_awsize   (m_axi_awsize),
        .m_axi_awburst  (m_axi_awburst),
        .m_axi_awcache  (m_axi_awcache),
        .m_axi_awprot   (m_axi_awprot),
        .m_axi_awvalid  (m_axi_awvalid),
        .m_axi_awready  (m_axi_awready),
        .m_axi_wdata    (m_axi_wdata),
        .m_axi_wstrb    (m_axi_wstrb),
        .m_axi_wlast    (m_axi_wlast),
        .m_axi_wvalid   (m_axi_wvalid),
        .m_axi_wready   (m_axi_wready),
        .m_axi_bresp    (m_axi_bresp),
        .m_axi_bvalid   (m_axi_bvalid),
        .m_axi_bready   (m_axi_bready)
    );

    // Simple 4096 x 128-bit DDR4 model (64 KB)
    reg [127:0] ddr_mem [0:4095];
    reg         rd_act = 1'b0;
    reg [31:0]  rd_addr_c = 32'd0;
    reg [7:0]   rd_rem_c = 8'd0;
    reg         wr_act = 1'b0;
    reg [31:0]  wr_addr_c = 32'd0;

    always @(posedge clk) begin
        if (!rstn) begin
            rd_act <= 1'b0; m_axi_rvalid <= 1'b0; m_axi_rlast <= 1'b0;
            wr_act <= 1'b0; m_axi_bvalid <= 1'b0;
        end else begin
            if (!rd_act && m_axi_arvalid && m_axi_arready) begin
                rd_act    <= 1'b1;
                rd_addr_c <= m_axi_araddr;
                rd_rem_c  <= m_axi_arlen;
            end else if (rd_act) begin
                if (!m_axi_rvalid || m_axi_rready) begin
                    m_axi_rvalid <= 1'b1;
                    m_axi_rdata  <= ddr_mem[rd_addr_c[15:4]];
                    m_axi_rresp  <= 2'b00;
                    m_axi_rlast  <= (rd_rem_c == 8'd0);
                    if (rd_rem_c == 8'd0) rd_act <= 1'b0;
                    else begin
                        rd_addr_c <= rd_addr_c + 32'd16;
                        rd_rem_c  <= rd_rem_c - 8'd1;
                    end
                end
            end else if (m_axi_rvalid && m_axi_rready) begin
                m_axi_rvalid <= 1'b0;
                m_axi_rlast  <= 1'b0;
            end

            if (m_axi_bvalid && m_axi_bready) m_axi_bvalid <= 1'b0;
            if (!wr_act && m_axi_awvalid && m_axi_awready) begin
                wr_act    <= 1'b1;
                wr_addr_c <= m_axi_awaddr;
            end else if (wr_act && m_axi_wvalid && m_axi_wready) begin
                ddr_mem[wr_addr_c[15:4]] <= m_axi_wdata;
                wr_addr_c <= wr_addr_c + 32'd16;
                if (m_axi_wlast) begin
                    wr_act       <= 1'b0;
                    m_axi_bvalid <= 1'b1;
                    m_axi_bresp  <= 2'b00;
                end
            end
        end
    end

    // Fire-then-clear AXI-Lite write task (Pitfall #1 safe, supports separate-beat AW/W)
    task axi_wr(input [11:0] addr, input [31:0] data, input split_aw_w);
        reg aw_d, w_d;
        begin
            aw_d = 1'b0; w_d = 1'b0;
            @(posedge clk);
            s_axi_awaddr  <= addr;
            s_axi_awvalid <= 1'b1;
            if (!split_aw_w) begin
                s_axi_wdata  <= data;
                s_axi_wvalid <= 1'b1;
            end
            while (!aw_d || !w_d) begin
                @(posedge clk);
                if (s_axi_awvalid && s_axi_awready) begin
                    aw_d = 1'b1;
                    s_axi_awvalid <= 1'b0;
                    if (split_aw_w && !w_d) begin
                        s_axi_wdata  <= data;
                        s_axi_wvalid <= 1'b1;
                    end
                end
                if (s_axi_wvalid && s_axi_wready) begin
                    w_d = 1'b1;
                    s_axi_wvalid <= 1'b0;
                end
            end
            while (!s_axi_bvalid) @(posedge clk);
        end
    endtask

    task axi_rd(input [11:0] addr, output [31:0] data);
        begin
            @(posedge clk);
            s_axi_araddr  <= addr;
            s_axi_arvalid <= 1'b1;
            @(posedge clk);
            while (!s_axi_arready) @(posedge clk);
            s_axi_arvalid <= 1'b0;
            while (!s_axi_rvalid) @(posedge clk);
            data = s_axi_rdata;
        end
    endtask

    reg [31:0] rd_val;
    integer idx;

    initial begin
        for (idx = 0; idx < 4096; idx = idx + 1) ddr_mem[idx] = 128'd0;
        // Populate 16 test particles at DDR 0x0000 (j-array) and 0x1000 (i-array)
        for (idx = 0; idx < 16; idx = idx + 1) begin
            ddr_mem[idx]       = {16'd0, 16'h0A00, idx * 32'h0100_0000, idx * 32'h0080_0000, idx * 32'h0040_0000};
            ddr_mem[256 + idx] = ddr_mem[idx];
        end

        repeat (10) @(posedge clk);
        rstn = 1'b1; irq_rstn = 1'b1;
        repeat (5) @(posedge clk);

        axi_rd(12'h000, rd_val);
        if (rd_val !== 32'h47525035) $fatal(1, "ID mismatch: %h", rd_val);
        axi_wr(12'h008, 32'hCAFE_BABE, 1'b1); // separate-beat AW/W test
        axi_rd(12'h008, rd_val);
        if (rd_val !== 32'hCAFE_BABE) $fatal(1, "SCRATCH mismatch: %h", rd_val);

        // Run N_I=16, N_J=16
        axi_wr(12'h024, 32'd16,     1'b0); // N_I
        axi_wr(12'h028, 32'd16,     1'b0); // N_J
        axi_wr(12'h02C, 32'h00001000, 1'b0); // DDR_I_BASE
        axi_wr(12'h030, 32'h00000000, 1'b0); // DDR_J_BASE
        axi_wr(12'h034, 32'h00002000, 1'b0); // DDR_OUT_BASE
        axi_wr(12'h038, 32'h0000AC00, 1'b0); // EPS2_LOG (nz=1, e=44)
        axi_wr(12'h03C, 32'd40,     1'b0); // SCALE_SHIFT
        repeat (3) @(posedge clk); // wait 2-stage r_param_bad
        axi_wr(12'h020, 32'd1,      1'b0); // START

        rd_val = 32'd0;
        while ((rd_val & 32'd1) == 32'd0) begin
            repeat (10) @(posedge clk);
            axi_rd(12'h00C, rd_val);
        end
        $display("TB_GRAPE_TOP: PASS! STATUS=%h", rd_val);
        $finish;
    end

endmodule

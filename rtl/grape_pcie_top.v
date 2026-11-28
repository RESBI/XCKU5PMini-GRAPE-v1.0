// ==============================================================================
// rtl/grape_pcie_top.v
//
// Board-level top module for XCKU5P Mini PCIe Collisionless GRAPE.
// Pinout is 100% identical to the board-proven XCKU5PMini-Mandelbrot-v1.0.
// ==============================================================================
`timescale 1ns / 1ps

module grape_pcie_top (
    // PCIe x4 (GTY quad 224)
    input  wire [0:0]  pcie_sys_clk_clk_p,   // 100 MHz GT reference (AB7)
    input  wire [0:0]  pcie_sys_clk_clk_n,
    input  wire        pcie_rstn,            // PERST# (J9, active low)
    input  wire [3:0]  pci_exp_rxn,
    input  wire [3:0]  pci_exp_rxp,
    output wire [3:0]  pci_exp_txn,
    output wire [3:0]  pci_exp_txp,

    // DDR4 reference clock (100 MHz differential, T25/U25)
    input  wire        sys_ddr_clk_clk_p,
    input  wire        sys_ddr_clk_clk_n,

    // DDR4 component pins (MT40A512M16HA-075E, 1 GB x16)
    output wire [16:0] c0_ddr4_adr,
    output wire [1:0]  c0_ddr4_ba,
    output wire [0:0]  c0_ddr4_bg,
    output wire [0:0]  c0_ddr4_ck_c,
    output wire [0:0]  c0_ddr4_ck_t,
    output wire [0:0]  c0_ddr4_cke,
    output wire [0:0]  c0_ddr4_cs_n,
    inout  wire [1:0]  c0_ddr4_dm_n,
    inout  wire [15:0] c0_ddr4_dq,
    inout  wire [1:0]  c0_ddr4_dqs_c,
    inout  wire [1:0]  c0_ddr4_dqs_t,
    output wire [0:0]  c0_ddr4_odt,
    output wire        c0_ddr4_reset_n,
    output wire        c0_ddr4_act_n,

    // Status LED (H9)
    output wire        led0
);

    wire user_lnk_up;
    wire ddr_calib_done;

    grape_bd_wrapper u_bd (
        .pcie_sys_clk_clk_p (pcie_sys_clk_clk_p),
        .pcie_sys_clk_clk_n (pcie_sys_clk_clk_n),
        .pcie_rstn          (pcie_rstn),
        .pci_exp_rxn        (pci_exp_rxn),
        .pci_exp_rxp        (pci_exp_rxp),
        .pci_exp_txn        (pci_exp_txn),
        .pci_exp_txp        (pci_exp_txp),
        .sys_ddr_clk_clk_p  (sys_ddr_clk_clk_p),
        .sys_ddr_clk_clk_n  (sys_ddr_clk_clk_n),
        .c0_ddr4_adr        (c0_ddr4_adr),
        .c0_ddr4_ba         (c0_ddr4_ba),
        .c0_ddr4_bg         (c0_ddr4_bg),
        .c0_ddr4_ck_c       (c0_ddr4_ck_c),
        .c0_ddr4_ck_t       (c0_ddr4_ck_t),
        .c0_ddr4_cke        (c0_ddr4_cke),
        .c0_ddr4_cs_n       (c0_ddr4_cs_n),
        .c0_ddr4_dm_n       (c0_ddr4_dm_n),
        .c0_ddr4_dq         (c0_ddr4_dq),
        .c0_ddr4_dqs_c      (c0_ddr4_dqs_c),
        .c0_ddr4_dqs_t      (c0_ddr4_dqs_t),
        .c0_ddr4_odt        (c0_ddr4_odt),
        .c0_ddr4_reset_n    (c0_ddr4_reset_n),
        .c0_ddr4_act_n      (c0_ddr4_act_n),
        .user_lnk_up        (user_lnk_up),
        .ddr_calib_done     (ddr_calib_done),
        .led0               (led0)
    );

    wire unused_ok = user_lnk_up & ddr_calib_done;

endmodule

# ==============================================================================
# XCKU5P Mini - PCIe x4 Collisionless GRAPE design constraints
#
# PCIe pins: identical to the proven clean PCIe project
#            (E:\Vibe\FPGA\XCKU5PMini-PCIeTesting\constrs\pcie_test.xdc)
# DDR4 pins: identical to the proven DDR test project
#            (E:\Vibe\FPGA\XCKU5PMini-DDRTesting\constrs\ddr_test.xdc),
#            originally taken from the board vendor reference design
#            (XCKU5P_PCIe_DDR4_ETH_aurora_12g\src\PCIe.xdc, GBK encoded)
# ==============================================================================

# ------------------------------------------------------------------------------
# PCIe 100 MHz reference clock (differential, GTY quad 224)
# ------------------------------------------------------------------------------
create_clock -period 10.000 -name sys_clk [get_ports pcie_sys_clk_clk_p]
set_property PACKAGE_PIN AB7 [get_ports pcie_sys_clk_clk_p]

# ------------------------------------------------------------------------------
# PCIe PERST# from slot (active LOW, ordinary I/O pin)
# ------------------------------------------------------------------------------
set_property -dict {PACKAGE_PIN J9 IOSTANDARD LVCMOS33} [get_ports pcie_rstn]

# ------------------------------------------------------------------------------
# PCIe x4 lanes (GT pads: _n side is implied by the differential pair)
# ------------------------------------------------------------------------------
set_property PACKAGE_PIN AB2 [get_ports {pci_exp_rxp[0]}]
set_property PACKAGE_PIN AD2 [get_ports {pci_exp_rxp[1]}]
set_property PACKAGE_PIN AE4 [get_ports {pci_exp_rxp[2]}]
set_property PACKAGE_PIN AF2 [get_ports {pci_exp_rxp[3]}]

set_property PACKAGE_PIN AC5 [get_ports {pci_exp_txp[0]}]
set_property PACKAGE_PIN AD7 [get_ports {pci_exp_txp[1]}]
set_property PACKAGE_PIN AE9 [get_ports {pci_exp_txp[2]}]
set_property PACKAGE_PIN AF7 [get_ports {pci_exp_txp[3]}]

# ------------------------------------------------------------------------------
# DDR4 100 MHz differential reference clock (board oscillator, bank 66)
# (period 9.996 ns matches the MIG InputClockPeriod 9996 ps)
# ------------------------------------------------------------------------------
create_clock -period 9.996 -name sys_ddr_clk [get_ports sys_ddr_clk_clk_p]
set_property -dict {PACKAGE_PIN T25 IOSTANDARD DIFF_SSTL12} [get_ports sys_ddr_clk_clk_p]
set_property -dict {PACKAGE_PIN U25 IOSTANDARD DIFF_SSTL12} [get_ports sys_ddr_clk_clk_n]

# ------------------------------------------------------------------------------
# DDR4 component MT40A512M16HA-075E (1 GB, x16), banks 65/66
# ------------------------------------------------------------------------------
# --------------------------- bank group -------------------------------
set_property PACKAGE_PIN E25 [get_ports {c0_ddr4_bg[0]}]
# --------------------------- ODT --------------------------------------
set_property PACKAGE_PIN M24 [get_ports {c0_ddr4_odt[0]}]
# --------------------------- address ----------------------------------
set_property PACKAGE_PIN F22 [get_ports {c0_ddr4_adr[0]}]
set_property PACKAGE_PIN K20 [get_ports {c0_ddr4_adr[1]}]
set_property PACKAGE_PIN C26 [get_ports {c0_ddr4_adr[2]}]
set_property PACKAGE_PIN K18 [get_ports {c0_ddr4_adr[3]}]
set_property PACKAGE_PIN K22 [get_ports {c0_ddr4_adr[4]}]
set_property PACKAGE_PIN L19 [get_ports {c0_ddr4_adr[5]}]
set_property PACKAGE_PIN D23 [get_ports {c0_ddr4_adr[6]}]
set_property PACKAGE_PIN J20 [get_ports {c0_ddr4_adr[7]}]
set_property PACKAGE_PIN C24 [get_ports {c0_ddr4_adr[8]}]
set_property PACKAGE_PIN J19 [get_ports {c0_ddr4_adr[9]}]
set_property PACKAGE_PIN L22 [get_ports {c0_ddr4_adr[10]}]
set_property PACKAGE_PIN B26 [get_ports {c0_ddr4_adr[11]}]
set_property PACKAGE_PIN M20 [get_ports {c0_ddr4_adr[12]}]
set_property PACKAGE_PIN D24 [get_ports {c0_ddr4_adr[13]}]
# ---------------------- WE / CAS / RAS (adr 14..16) -------------------
set_property PACKAGE_PIN F23 [get_ports {c0_ddr4_adr[14]}]
set_property PACKAGE_PIN L18 [get_ports {c0_ddr4_adr[15]}]
set_property PACKAGE_PIN L20 [get_ports {c0_ddr4_adr[16]}]
# --------------------------- strobes ----------------------------------
set_property PACKAGE_PIN W25 [get_ports {c0_ddr4_dqs_t[1]}]
set_property PACKAGE_PIN W26 [get_ports {c0_ddr4_dqs_c[1]}]
set_property PACKAGE_PIN V21 [get_ports {c0_ddr4_dqs_t[0]}]
set_property PACKAGE_PIN V22 [get_ports {c0_ddr4_dqs_c[0]}]
# --------------------------- data -------------------------------------
set_property PACKAGE_PIN U22 [get_ports {c0_ddr4_dq[0]}]
set_property PACKAGE_PIN W20 [get_ports {c0_ddr4_dq[1]}]
set_property PACKAGE_PIN U20 [get_ports {c0_ddr4_dq[2]}]
set_property PACKAGE_PIN W19 [get_ports {c0_ddr4_dq[3]}]
set_property PACKAGE_PIN U21 [get_ports {c0_ddr4_dq[4]}]
set_property PACKAGE_PIN T22 [get_ports {c0_ddr4_dq[5]}]
set_property PACKAGE_PIN T23 [get_ports {c0_ddr4_dq[6]}]
set_property PACKAGE_PIN T20 [get_ports {c0_ddr4_dq[7]}]
set_property PACKAGE_PIN AA24 [get_ports {c0_ddr4_dq[8]}]
set_property PACKAGE_PIN Y25 [get_ports {c0_ddr4_dq[9]}]
set_property PACKAGE_PIN V24 [get_ports {c0_ddr4_dq[10]}]
set_property PACKAGE_PIN Y26 [get_ports {c0_ddr4_dq[11]}]
set_property PACKAGE_PIN AA25 [get_ports {c0_ddr4_dq[12]}]
set_property PACKAGE_PIN W24 [get_ports {c0_ddr4_dq[13]}]
set_property PACKAGE_PIN W23 [get_ports {c0_ddr4_dq[14]}]
set_property PACKAGE_PIN V23 [get_ports {c0_ddr4_dq[15]}]
# --------------------------- chip select ------------------------------
set_property PACKAGE_PIN G22 [get_ports {c0_ddr4_cs_n[0]}]
# --------------------------- CK differential --------------------------
set_property PACKAGE_PIN G24 [get_ports {c0_ddr4_ck_t[0]}]
set_property PACKAGE_PIN G25 [get_ports {c0_ddr4_ck_c[0]}]
# --------------------------- CKE --------------------------------------
set_property PACKAGE_PIN K23 [get_ports {c0_ddr4_cke[0]}]
# --------------------------- RESET ------------------------------------
set_property -dict {PACKAGE_PIN D26 IOSTANDARD LVCMOS12 DRIVE 8} [get_ports c0_ddr4_reset_n]
# --------------------------- ACT --------------------------------------
set_property PACKAGE_PIN M21 [get_ports {c0_ddr4_act_n}]
# --------------------------- BA0 / BA1 --------------------------------
set_property PACKAGE_PIN E23 [get_ports {c0_ddr4_ba[0]}]
set_property PACKAGE_PIN H22 [get_ports {c0_ddr4_ba[1]}]
# --------------------------- data masks -------------------------------
set_property PACKAGE_PIN U19 [get_ports {c0_ddr4_dm_n[0]}]
set_property PACKAGE_PIN Y22 [get_ports {c0_ddr4_dm_n[1]}]

# --------------------------- IOSTANDARDs ------------------------------
set_property IOSTANDARD POD12_DCI [get_ports {c0_ddr4_dm_n[0]}]
set_property IOSTANDARD POD12_DCI [get_ports {c0_ddr4_dm_n[1]}]
set_property IOSTANDARD SSTL12_DCI [get_ports {c0_ddr4_odt[0]}]
set_property IOSTANDARD DIFF_POD12_DCI [get_ports {c0_ddr4_dqs_t[0]}]
set_property IOSTANDARD DIFF_POD12_DCI [get_ports {c0_ddr4_dqs_c[0]}]
set_property IOSTANDARD DIFF_POD12_DCI [get_ports {c0_ddr4_dqs_t[1]}]
set_property IOSTANDARD DIFF_POD12_DCI [get_ports {c0_ddr4_dqs_c[1]}]
set_property IOSTANDARD DIFF_SSTL12_DCI [get_ports {c0_ddr4_ck_t[0]}]
set_property IOSTANDARD DIFF_SSTL12_DCI [get_ports {c0_ddr4_ck_c[0]}]
set_property IOSTANDARD SSTL12_DCI [get_ports {c0_ddr4_act_n}]
set_property IOSTANDARD SSTL12_DCI [get_ports {c0_ddr4_ba[0]}]
set_property IOSTANDARD SSTL12_DCI [get_ports {c0_ddr4_ba[1]}]
set_property IOSTANDARD SSTL12_DCI [get_ports {c0_ddr4_bg[0]}]
set_property IOSTANDARD SSTL12_DCI [get_ports {c0_ddr4_cke[0]}]
set_property IOSTANDARD SSTL12_DCI [get_ports {c0_ddr4_cs_n[0]}]
set_property IOSTANDARD SSTL12_DCI [get_ports {c0_ddr4_adr[0]}]
set_property IOSTANDARD SSTL12_DCI [get_ports {c0_ddr4_adr[1]}]
set_property IOSTANDARD SSTL12_DCI [get_ports {c0_ddr4_adr[2]}]
set_property IOSTANDARD SSTL12_DCI [get_ports {c0_ddr4_adr[3]}]
set_property IOSTANDARD SSTL12_DCI [get_ports {c0_ddr4_adr[4]}]
set_property IOSTANDARD SSTL12_DCI [get_ports {c0_ddr4_adr[5]}]
set_property IOSTANDARD SSTL12_DCI [get_ports {c0_ddr4_adr[6]}]
set_property IOSTANDARD SSTL12_DCI [get_ports {c0_ddr4_adr[7]}]
set_property IOSTANDARD SSTL12_DCI [get_ports {c0_ddr4_adr[8]}]
set_property IOSTANDARD SSTL12_DCI [get_ports {c0_ddr4_adr[9]}]
set_property IOSTANDARD SSTL12_DCI [get_ports {c0_ddr4_adr[10]}]
set_property IOSTANDARD SSTL12_DCI [get_ports {c0_ddr4_adr[11]}]
set_property IOSTANDARD SSTL12_DCI [get_ports {c0_ddr4_adr[12]}]
set_property IOSTANDARD SSTL12_DCI [get_ports {c0_ddr4_adr[13]}]
set_property IOSTANDARD SSTL12_DCI [get_ports {c0_ddr4_adr[14]}]
set_property IOSTANDARD SSTL12_DCI [get_ports {c0_ddr4_adr[15]}]
set_property IOSTANDARD SSTL12_DCI [get_ports {c0_ddr4_adr[16]}]
set_property IOSTANDARD POD12_DCI [get_ports {c0_ddr4_dq[0]}]
set_property IOSTANDARD POD12_DCI [get_ports {c0_ddr4_dq[1]}]
set_property IOSTANDARD POD12_DCI [get_ports {c0_ddr4_dq[2]}]
set_property IOSTANDARD POD12_DCI [get_ports {c0_ddr4_dq[3]}]
set_property IOSTANDARD POD12_DCI [get_ports {c0_ddr4_dq[4]}]
set_property IOSTANDARD POD12_DCI [get_ports {c0_ddr4_dq[5]}]
set_property IOSTANDARD POD12_DCI [get_ports {c0_ddr4_dq[6]}]
set_property IOSTANDARD POD12_DCI [get_ports {c0_ddr4_dq[7]}]
set_property IOSTANDARD POD12_DCI [get_ports {c0_ddr4_dq[8]}]
set_property IOSTANDARD POD12_DCI [get_ports {c0_ddr4_dq[9]}]
set_property IOSTANDARD POD12_DCI [get_ports {c0_ddr4_dq[10]}]
set_property IOSTANDARD POD12_DCI [get_ports {c0_ddr4_dq[11]}]
set_property IOSTANDARD POD12_DCI [get_ports {c0_ddr4_dq[12]}]
set_property IOSTANDARD POD12_DCI [get_ports {c0_ddr4_dq[13]}]
set_property IOSTANDARD POD12_DCI [get_ports {c0_ddr4_dq[14]}]
set_property IOSTANDARD POD12_DCI [get_ports {c0_ddr4_dq[15]}]

# ------------------------------------------------------------------------------
# Quasi-static CDC crossings.
#
# The 200 MHz compute clock is MMCM-derived from the XDMA axi_aclk (125 MHz),
# so the two domains are phase-related and Vivado times every crossing at the
# tightest edge alignment (5 ns). The signals below are HELD LEVELS sampled
# by 2-FF synchronizers (interrupt request/acknowledge, resets, link/calib
# status, MMCM lock); meeting a 5 ns route on them is neither required nor
# always possible, so each first sync stage is cut explicitly.
#
# Sync-stage register names are scalars (calib_s0, lnk_s0, irq_req_s0, ...)
# so these filters cannot accidentally match a second sync stage.
# ------------------------------------------------------------------------------

# MIG calibration complete (cal clock domain) -> 200 MHz status/LED
set_false_path \
    -from [get_pins -hierarchical -filter {NAME =~ */u_ddr_cal_top/calDone*}] \
    -to   [get_cells -hierarchical -filter {NAME =~ *grape_0/inst/calib_s0*}]

# XDMA user_lnk_up -> 200 MHz status
set_false_path \
    -to [get_cells -hierarchical -filter {NAME =~ *grape_0/inst/lnk_s0*}]

# IRQ request (200 MHz) -> XDMA user clock domain; also covers the _replica
set_false_path \
    -from [get_cells -hierarchical -filter {NAME =~ *grape_0/inst/r_irq_req_reg*}]

# IRQ acknowledge (XDMA user clock domain) -> 200 MHz
set_false_path \
    -to [get_cells -hierarchical -filter {NAME =~ *grape_0/inst/irq_ack_s0*}]

# Compute-domain reset inputs: XDMA axi_aresetn and MMCM locked (both held
# levels, sampled by the fully-synchronous reset synchronizer)
set_false_path \
    -to [get_cells -hierarchical -filter {NAME =~ *rst_sync_0/inst/ext_s0*}]
set_false_path \
    -to [get_cells -hierarchical -filter {NAME =~ *rst_sync_0/inst/lock_s0*}]

# VREF for the SSTL12/POD12 inputs on banks 65/66 (VDDQ/2 = 0.6 V)
set_property INTERNAL_VREF 0.6 [get_iobanks 65]
set_property INTERNAL_VREF 0.6 [get_iobanks 66]

# ------------------------------------------------------------------------------
# Link/status LED (same pin the vendor demo used for Aurora_LED)
# LED = (PCIe link UP & DDR4 calibrated) XOR host LED register bit
# ------------------------------------------------------------------------------
set_property -dict {PACKAGE_PIN H9 IOSTANDARD LVCMOS33} [get_ports led0]

# ------------------------------------------------------------------------------
# QSPI flash configuration settings (only relevant if the bitstream is later
# written to the board's flash; harmless for JTAG programming)
# ------------------------------------------------------------------------------
set_property BITSTREAM.CONFIG.SPI_BUSWIDTH 4 [current_design]
set_property CONFIG_MODE SPIx4 [current_design]
set_property BITSTREAM.CONFIG.CONFIGRATE 51.0 [current_design]

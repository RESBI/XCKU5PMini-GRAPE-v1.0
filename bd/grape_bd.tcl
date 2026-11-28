# ==============================================================================
# bd/grape_bd.tcl
#
# Creates the block design "grape_bd" for the XCKU5P Mini PCIe GRAPE
# test design.
#
# Structure (XDMA/MIG/reset topology inherited verbatim from the proven
# E:\Vibe\FPGA\XCKU5PMini-DDRTesting project; compute subsystem and 200 MHz
# clocking new):
#
#   pcie_sys_clk (100M diff) --IBUFDSGTE--> xdma_0 sys_clk / sys_clk_gt
#   pcie_rstn  (PERST#, active low) ------> xdma_0 sys_rst_n
#
#   xdma_0 (DMA mode, Gen3 x4, AXI4 256-bit, 1 H2C + 1 C2H, MSI-X,
#           AXI-Lite master)
#     M_AXI      (AXI4 256b @axi_aclk 125MHz) --> smartconnect_0 S00
#     M_AXI_LITE (AXI4-Lite @125MHz)          --> smartconnect_1 S00
#     usr_irq_req/ack <-------------------------> grape_0
#
#   clk_wiz_0: MMCM, axi_aclk (125 MHz) -> clk200 (200 MHz)
#     (the reference design's direct-200MHz compute domain)
#
#   grape_0 (rtl/grape_top.v, module reference)
#     S_AXI (AXI4-Lite @clk200)  <-- smartconnect_1 M00
#     M_AXI (AXI4 64b @clk200)   --> smartconnect_0 S01
#
#   smartconnect_0 (2 SI / 1 MI / 3 clocks)
#     M00_AXI (128b @ui_clk) --> ddr4_0 C0_DDR4_S_AXI
#     (automatic CDC 125->ui and 200->ui, width 256->128 and 64->128)
#
#   smartconnect_1 (1 SI / 1 MI / 2 clocks) - control path CDC 125->200
#
#   ddr4_0 (MIG, MT40A512M16HA-075E 1GB x16 component, AXI 128-bit,
#           1200 MHz DRAM / 833 ps tCK, 100 MHz differential system clock)
#
#   Reset topology in the ui_clk domain (same as the vendor reference):
#     ddr4 c0_ddr4_ui_clk          --> proc_sys_reset_0/slowest_sync_clk
#     ddr4 c0_ddr4_ui_clk_sync_rst --> proc_sys_reset_0/ext_reset_in
#     xdma axi_aresetn --NOT-->      proc_sys_reset_0/auxiliary_reset
#     proc_sys_reset_0/peripheral_aresetn --> ddr4_0/c0_ddr4_aresetn
#
#   Compute-domain reset: grape_0 rstn = axi_aresetn synchronized into
#     clk200 (async assert / sync release, inside grape_top via the
#     grape_rst_sync wrapper) gated by the MMCM locked flag.
# ==============================================================================

proc create_grape_bd {{compute_freq_mhz 300.000}} {
    puts "BD: compute_freq=${compute_freq_mhz} MHz, ddr_osc=100 MHz (MIG InputClockPeriod=9996 ps)"

    # ------------------------------------------------------------------
    # Resolve VLNVs from the installed IP catalog
    # ------------------------------------------------------------------
    set vlnv_xdma  [lindex [get_ipdefs -all -filter {NAME == xdma}] end]
    set vlnv_util  [lindex [get_ipdefs -all -filter {NAME == util_ds_buf}] end]
    set vlnv_sc    [lindex [get_ipdefs -all -filter {NAME == smartconnect}] end]
    set vlnv_ddr4  [lindex [get_ipdefs -all -filter {NAME == ddr4}] end]
    set vlnv_psr   [lindex [get_ipdefs -all -filter {NAME == proc_sys_reset}] end]
    set vlnv_uvl   [lindex [get_ipdefs -all -filter {NAME == util_vector_logic}] end]
    set vlnv_xlc   [lindex [get_ipdefs -all -filter {NAME == xlconstant}] end]
    set vlnv_cwz   [lindex [get_ipdefs -all -filter {NAME == clk_wiz}] end]

    puts "BD: using xdma  $vlnv_xdma"
    puts "BD: using ddr4  $vlnv_ddr4"
    puts "BD: using sc    $vlnv_sc"
    puts "BD: using clkwiz $vlnv_cwz"

    create_bd_design "grape_bd"

    # ------------------------------------------------------------------
    # XDMA (PCIe Gen3 x4, DMA mode) - proven configuration
    # ------------------------------------------------------------------
    set xdma [create_bd_cell -type ip -vlnv $vlnv_xdma xdma_0]
    set_property -dict [list \
        CONFIG.functional_mode            {DMA} \
        CONFIG.pl_link_cap_max_link_width  {X4} \
        CONFIG.pl_link_cap_max_link_speed  {8.0_GT/s} \
        CONFIG.ref_clk_freq                {100_MHz} \
        CONFIG.axi_data_width              {256_bit} \
        CONFIG.axi_addr_width              {64} \
        CONFIG.axi_id_width                {4} \
        CONFIG.xdma_rnum_chnl              {1} \
        CONFIG.axilite_master_en           {true} \
        CONFIG.xdma_num_usr_irq            {1} \
        CONFIG.pf0_msi_enabled             {true} \
        CONFIG.pf0_msi_cap_multimsgcap     {1_vector} \
        CONFIG.pf0_msix_enabled            {true} \
    ] $xdma

    # ------------------------------------------------------------------
    # PCIe reference clock buffer
    # ------------------------------------------------------------------
    set dsbuf [create_bd_cell -type ip -vlnv $vlnv_util util_ds_buf_0]
    set_property -dict [list CONFIG.C_BUF_TYPE {IBUFDSGTE}] $dsbuf

    # ------------------------------------------------------------------
    # DDR4 MIG - configuration taken from the board vendor reference design
    # (identical to the proven DDR test project)
    # ------------------------------------------------------------------
    set ddr [create_bd_cell -type ip -vlnv $vlnv_ddr4 ddr4_0]
    set ddr_params [list \
        C0.DDR4_MemoryPart                   {MT40A512M16HA-075E} \
        C0.DDR4_MemoryType                   {Components} \
        C0.DDR4_TimePeriod                   {833} \
        C0.DDR4_DataWidth                    {16} \
        C0.DDR4_AxiSelection                 {true} \
        C0.DDR4_AxiDataWidth                 {128} \
        C0.DDR4_AxiAddressWidth              {30} \
        C0.DDR4_AxiIDWidth                   {4} \
        C0.DDR4_AxiArbitrationScheme         {RD_PRI_REG} \
        C0.DDR4_AxiNarrowBurst               {false} \
        C0.DDR4_InputClockPeriod             {9996} \
        System_Clock                         {Differential} \
        Reference_Clock                      {Differential} \
        C0.DDR4_OnDieTermination             {RZQ/6} \
        C0.DDR4_OutputDriverImpedenceControl {RZQ/7} \
        C0.DDR4_CasLatency                   {17} \
        C0.DDR4_CasWriteLatency              {12} \
        C0.DDR4_DataMask                     {DM_NO_DBI} \
        C0.DDR4_Slot                         {Single} \
        C0.DDR4_ChipSelect                   {true} \
        C0.DDR4_Mem_Add_Map                  {ROW_COLUMN_BANK} \
        C0.DDR4_AutoPrecharge                {false} \
        C0.DDR4_Ecc                          {false} \
        C0.DDR4_MCS_ECC                      {false} \
        C0.DDR4_BurstLength                  {8} \
        C0.DDR4_Ordering                     {Normal} \
        DCI_Cascade                          {false} \
        Debug_Signal                         {Disable} \
    ]
    set ddr_fail 0
    foreach {k v} $ddr_params {
        if {[catch {set_property CONFIG.$k $v $ddr} msg]} {
            puts "BD: WARNING - MIG param $k = $v not set: $msg"
            incr ddr_fail
        }
    }
    if {$ddr_fail > 0} {
        puts "BD: NOTE - $ddr_fail MIG parameter(s) not set; check the warnings above"
    }

    # ------------------------------------------------------------------
    # 200 MHz compute clock: MMCM from the XDMA axi_aclk (125 MHz)
    #   VCO = 125 * 8 = 1000 MHz, CLKOUT0 = 1000 / 5 = 200 MHz
    # ------------------------------------------------------------------
    set cwz [create_bd_cell -type ip -vlnv $vlnv_cwz clk_wiz_0]
    set_property -dict [list \
        CONFIG.PRIM_IN_FREQ              {125.000} \
        CONFIG.PRIM_SOURCE               {No_buffer} \
        CONFIG.CLKOUT1_REQUESTED_OUT_FREQ $compute_freq_mhz \
        CONFIG.USE_LOCKED                {true} \
        CONFIG.USE_RESET                 {false} \
    ] $cwz

    # ------------------------------------------------------------------
    # AXI fabric #0: XDMA + grape writer -> MIG (3 clock domains)
    # ------------------------------------------------------------------
    set sc0 [create_bd_cell -type ip -vlnv $vlnv_sc smartconnect_0]
    set_property -dict [list \
        CONFIG.NUM_SI   {2} \
        CONFIG.NUM_MI   {1} \
        CONFIG.NUM_CLKS {3} \
    ] $sc0

    # ------------------------------------------------------------------
    # AXI fabric #1: control path CDC, XDMA lite (125) -> regs (200)
    # ------------------------------------------------------------------
    set sc1 [create_bd_cell -type ip -vlnv $vlnv_sc smartconnect_1]
    set_property -dict [list \
        CONFIG.NUM_SI   {1} \
        CONFIG.NUM_MI   {1} \
        CONFIG.NUM_CLKS {2} \
    ] $sc1

    # ------------------------------------------------------------------
    # ui_clk domain reset (MIG AXI reset until calibration completes)
    # ------------------------------------------------------------------
    set psr [create_bd_cell -type ip -vlnv $vlnv_psr proc_sys_reset_0]
    set notg [create_bd_cell -type ip -vlnv $vlnv_uvl util_vector_logic_0]
    set_property -dict [list CONFIG.C_SIZE {1} CONFIG.C_OPERATION {not}] $notg
    set vcc [create_bd_cell -type ip -vlnv $vlnv_xlc vcc_1]
    set_property -dict [list CONFIG.CONST_VAL {1} CONFIG.CONST_WIDTH {1}] $vcc
    connect_bd_net [get_bd_pins vcc_1/dout] [get_bd_pins proc_sys_reset_0/dcm_locked]

    # ------------------------------------------------------------------
    # GRAPE subsystem (RTL module reference) + reset synchronizer
    # ------------------------------------------------------------------
    set mdl [create_bd_cell -type module -reference grape_top grape_0]

    # ------------------------------------------------------------------
    # External interfaces
    # ------------------------------------------------------------------
    # PCIe x4 GT pins
    create_bd_intf_port -mode Master -vlnv xilinx.com:interface:pcie_7x_mgt_rtl:1.0 pci_exp
    connect_bd_intf_net [get_bd_intf_ports pci_exp] [get_bd_intf_pins xdma_0/pcie_mgt]

    # PCIe 100 MHz reference clock
    create_bd_intf_port -mode Slave -vlnv xilinx.com:interface:diff_clock_rtl:1.0 pcie_sys_clk
    set_property CONFIG.FREQ_HZ 100000000 [get_bd_intf_ports pcie_sys_clk]
    connect_bd_intf_net [get_bd_intf_ports pcie_sys_clk] [get_bd_intf_pins util_ds_buf_0/CLK_IN_D]
    connect_bd_net [get_bd_pins util_ds_buf_0/IBUF_OUT]      [get_bd_pins xdma_0/sys_clk_gt]
    connect_bd_net [get_bd_pins util_ds_buf_0/IBUF_DS_ODIV2] [get_bd_pins xdma_0/sys_clk]

    # PERST# (active low) straight into XDMA
    set rst [create_bd_port -dir I -type rst pcie_rstn]
    set_property -dict [list CONFIG.POLARITY {ACTIVE_LOW}] $rst
    connect_bd_net [get_bd_ports pcie_rstn] [get_bd_pins xdma_0/sys_rst_n]

    # DDR4 100 MHz differential reference clock (board oscillator T25/U25)
    create_bd_intf_port -mode Slave -vlnv xilinx.com:interface:diff_clock_rtl:1.0 sys_ddr_clk
    set_property CONFIG.FREQ_HZ 100000000 [get_bd_intf_ports sys_ddr_clk]
    connect_bd_intf_net [get_bd_intf_ports sys_ddr_clk] [get_bd_intf_pins ddr4_0/C0_SYS_CLK]

    # DDR4 component pins
    create_bd_intf_port -mode Master -vlnv xilinx.com:interface:ddr4_rtl:1.0 c0_ddr4
    connect_bd_intf_net [get_bd_intf_ports c0_ddr4] [get_bd_intf_pins ddr4_0/C0_DDR4]

    # Status outputs
    create_bd_port -dir O user_lnk_up
    create_bd_port -dir O ddr_calib_done
    create_bd_port -dir O led0

    # ------------------------------------------------------------------
    # AXI wiring
    # ------------------------------------------------------------------
    connect_bd_intf_net [get_bd_intf_pins xdma_0/M_AXI]          [get_bd_intf_pins smartconnect_0/S00_AXI]
    connect_bd_intf_net [get_bd_intf_pins grape_0/M_AXI]    [get_bd_intf_pins smartconnect_0/S01_AXI]
    connect_bd_intf_net [get_bd_intf_pins smartconnect_0/M00_AXI] [get_bd_intf_pins ddr4_0/C0_DDR4_S_AXI]

    connect_bd_intf_net [get_bd_intf_pins xdma_0/M_AXI_LITE]    [get_bd_intf_pins smartconnect_1/S00_AXI]
    connect_bd_intf_net [get_bd_intf_pins smartconnect_1/M00_AXI] [get_bd_intf_pins grape_0/S_AXI]

    # ------------------------------------------------------------------
    # Clocks
    #   aclk  (125 MHz, XDMA axi_aclk)  : XDMA, smartconnect S00-side, lite
    #   aclk1 (MIG ui_clk ~300 MHz)     : MIG AXI side
    #   aclk2 (200 MHz, MMCM)           : grape subsystem
    # ------------------------------------------------------------------
    connect_bd_net [get_bd_pins xdma_0/axi_aclk] \
        [get_bd_pins smartconnect_0/aclk] \
        [get_bd_pins smartconnect_1/aclk] \
        [get_bd_pins clk_wiz_0/clk_in1] \
        [get_bd_pins grape_0/irq_clk]

    connect_bd_net [get_bd_pins ddr4_0/c0_ddr4_ui_clk] \
        [get_bd_pins smartconnect_0/aclk1] \
        [get_bd_pins proc_sys_reset_0/slowest_sync_clk]

    connect_bd_net [get_bd_pins clk_wiz_0/clk_out1] \
        [get_bd_pins smartconnect_0/aclk2] \
        [get_bd_pins smartconnect_1/aclk1] \
        [get_bd_pins grape_0/clk]

    # ------------------------------------------------------------------
    # Resets
    # ------------------------------------------------------------------
    connect_bd_net [get_bd_pins xdma_0/axi_aresetn] \
        [get_bd_pins smartconnect_0/aresetn] \
        [get_bd_pins smartconnect_1/aresetn] \
        [get_bd_pins util_vector_logic_0/Op1] \
        [get_bd_pins grape_0/irq_rstn]

    connect_bd_net [get_bd_pins ddr4_0/c0_ddr4_ui_clk_sync_rst] \
        [get_bd_pins proc_sys_reset_0/ext_reset_in]
    connect_bd_net [get_bd_pins proc_sys_reset_0/peripheral_aresetn] \
        [get_bd_pins ddr4_0/c0_ddr4_aresetn]
    # MIG sys_rst (active high, required): PCIe reset -> NOT -> DDR4 system
    # reset, same as the vendor reference design (MIG recalibrates after PERST)
    connect_bd_net [get_bd_pins util_vector_logic_0/Res] \
        [get_bd_pins ddr4_0/sys_rst]

    # Compute-domain reset: async assert from axi_aresetn, sync release in
    # clk200, gated by MMCM lock (wrapper module grape_rst_sync)
    set rstsync [create_bd_cell -type module -reference grape_rst_sync rst_sync_0]
    connect_bd_net [get_bd_pins clk_wiz_0/clk_out1]     [get_bd_pins rst_sync_0/clk]
    connect_bd_net [get_bd_pins clk_wiz_0/locked]       [get_bd_pins rst_sync_0/pll_locked]
    connect_bd_net [get_bd_pins xdma_0/axi_aresetn]     [get_bd_pins rst_sync_0/ext_rstn]
    connect_bd_net [get_bd_pins rst_sync_0/rstn]        [get_bd_pins grape_0/rstn]

    # ------------------------------------------------------------------
    # Status / interrupt
    # ------------------------------------------------------------------
    connect_bd_net [get_bd_pins xdma_0/user_lnk_up] \
        [get_bd_ports user_lnk_up] [get_bd_pins grape_0/pcie_lnk_up]
    connect_bd_net [get_bd_pins ddr4_0/c0_init_calib_complete] \
        [get_bd_ports ddr_calib_done] [get_bd_pins grape_0/ddr_calib_done]
    connect_bd_net [get_bd_pins grape_0/led] [get_bd_ports led0]

    connect_bd_net [get_bd_pins grape_0/usr_irq_req] [get_bd_pins xdma_0/usr_irq_req]
    connect_bd_net [get_bd_pins xdma_0/usr_irq_ack]     [get_bd_pins grape_0/usr_irq_ack]

    # ------------------------------------------------------------------
    # Validate and build the address map
    # ------------------------------------------------------------------
    validate_bd_design

    # DMA space: DDR4 at AXI 0x0000_0000, 1 GB (XDMA M_AXI + writer M_AXI)
    set mig_seg [get_bd_addr_segs ddr4_0/C0_DDR4_memory_map/C0_DDR4_window_block]
    if {[llength $mig_seg] == 0} {
        set mig_seg [get_bd_addr_segs ddr4_0/C0_DDR4_memory_map/*]
    }
    if {[llength $mig_seg] == 0} {
        # last resort: auto-assign everything, then verify below
        assign_bd_address
    } else {
        assign_bd_address -offset 0x00000000 -range 0x40000000 $mig_seg
    }

    # Register space: grape registers at M_AXI_LITE 0x0, 4 KB
    set mdl_seg [get_bd_addr_segs grape_0/S_AXI/*]
    if {[llength $mdl_seg] == 0} {
        set mdl_seg [get_bd_addr_segs grape_0/*]
    }
    if {[llength $mdl_seg] > 0} {
        assign_bd_address -offset 0x00000000 -range 0x00001000 $mdl_seg
    }

    validate_bd_design

    puts "BD: ================= address map ================="
    foreach seg [get_bd_addr_segs] {
        puts [format "BD:   %-60s offset=%-12s range=%s" $seg \
            [get_property OFFSET $seg] [get_property RANGE $seg]]
    }

    # report the clock-domain association of the smartconnect ports
    puts "BD: ============ smartconnect clock domains ============"
    foreach pin [concat \
            [get_bd_intf_pins -quiet smartconnect_0/S0*_AXI] \
            [get_bd_intf_pins -quiet smartconnect_0/M00_AXI] \
            [get_bd_intf_pins -quiet smartconnect_1/S00_AXI] \
            [get_bd_intf_pins -quiet smartconnect_1/M00_AXI]] {
        set dom ""
        catch {set dom [get_property CONFIG.CLK_DOMAIN $pin]}
        if {$dom eq ""} { set dom "(none)" }
        puts "BD:   $pin  CLK_DOMAIN=$dom"
    }

    save_bd_design
    puts "BD: grape_bd created successfully"
    return [current_bd_design]
}

# ==============================================================================
# scripts/program.tcl - program the bitstream over JTAG
#
# Usage: D:\Xilinx\Vivado\2024.2\bin\vivado.bat -mode batch -source scripts\program.tcl
#
# NOTE (inherited from the PCIe/DDR test projects): after a JTAG hot-load,
# Windows does NOT re-enumerate the PCIe device. Either hot-reboot Windows
# (FPGA keeps the JTAG design) or run `pnputil /scan-devices` as admin.
# ==============================================================================

set script_dir [file dirname [file normalize [info script]]]
set root_dir   [file normalize [file join $script_dir ..]]

set bitfile [file join $root_dir bitstreams grape_pcie_top.bit]
if {![file exists $bitfile]} {
    # fall back to the run directory
    set bitfile [file join $root_dir project grape grape.runs impl_1 grape_pcie_top.bit]
}
if {![file exists $bitfile]} {
    error "PROGRAM: bitstream not found"
}

open_hw_manager
connect_hw_server -url localhost:3121 -allow_non_jtag
current_hw_target [get_hw_targets]
open_hw_target

set dev [lindex [get_hw_devices] 0]
set_property PROBES.FILE {} $dev
set_property FULL_PROBES.FILE {} $dev
set_property PROGRAM.FILE $bitfile $dev

puts "PROGRAM: programming $bitfile"
program_hw_devices $dev

close_hw_target
puts "PROGRAM: done"
puts "PROGRAM: hot-reboot Windows (recommended) or run: pnputil /scan-devices"
exit

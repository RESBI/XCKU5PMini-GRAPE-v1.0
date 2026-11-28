# Profile selector (override via -tclargs MAX|EXTREME|BALANCED|SAFE)
set grape_profile "MAX"
if {$argc >= 1} { set grape_profile [lindex $argv 0] }
if {$grape_profile eq "EXTREME"} {
    set compute_freq_mhz 300.000
    set vdef "GRAPE_PROFILE_EXTREME"
} elseif {$grape_profile eq "BALANCED"} {
    set compute_freq_mhz 250.000
    set vdef "GRAPE_PROFILE_BALANCED"
} elseif {$grape_profile eq "SAFE"} {
    set compute_freq_mhz 200.000
    set vdef "GRAPE_PROFILE_SAFE"
} else {
    set compute_freq_mhz 300.000
    set vdef "GRAPE_PROFILE_MAX"
}
puts "BUILD: GRAPE profile = $grape_profile (compute = $compute_freq_mhz MHz, DDR osc = 100 MHz, define = $vdef)"

# ==============================================================================
# scripts/build.tcl - create the Vivado project and build the bitstream
#
# Usage: D:\Xilinx\Vivado\2024.2\bin\vivado.bat -mode batch -source scripts\build.tcl
# ==============================================================================

set script_dir [file dirname [file normalize [info script]]]
set root_dir   [file normalize [file join $script_dir ..]]

set prj_dir   [file join $root_dir project grape]
set part_name xcku5p-ffvb676-1-e

# ----------------------------------------------------------------------
# Reports directory
# ----------------------------------------------------------------------
set rpt_dir [file join $root_dir reports]
file mkdir $rpt_dir

# ----------------------------------------------------------------------
# Project
# ----------------------------------------------------------------------
if {[file exists $prj_dir]} {
    file delete -force $prj_dir
}
create_project -force grape $prj_dir -part $part_name

set_property target_language Verilog [current_project]

add_files -fileset sources_1 [glob -nocomplain [file join $root_dir rtl *.v]]
add_files -fileset sources_1 [glob -nocomplain [file join $root_dir rtl *.vh]]
set_property include_dirs [list [file join $root_dir rtl]] [current_fileset]
set_property verilog_define [list $vdef] [current_fileset]
add_files -fileset constrs_1 [file join $root_dir constrs grape.xdc]
update_compile_order -fileset sources_1

# ----------------------------------------------------------------------
# Block design (needs the RTL modules compiled for the module references)
# ----------------------------------------------------------------------
source [file join $root_dir bd grape_bd.tcl]
create_grape_bd

make_wrapper -files [get_files grape_bd.bd] -top -import
set_property top grape_pcie_top [current_fileset]
update_compile_order -fileset sources_1

# Also generate a .bin for optional QSPI flash programming
set_property STEPS.WRITE_BITSTREAM.ARGS.BIN_FILE true [get_runs impl_1]

# ----------------------------------------------------------------------
# Synthesis -> Implementation -> Bitstream
# (-jobs 1 for MIG & impl_1: prevents MIG PHY subprocess race/OOM on 16 GB RAM)
# ----------------------------------------------------------------------
puts "BUILD: starting synthesis at [clock format [clock seconds]]"
launch_runs synth_1 -jobs 1
wait_on_run synth_1
if {[get_property PROGRESS [get_runs synth_1]] ne "100%"} {
    error "BUILD: synthesis failed - see project/grape/grape.runs/synth_1/runme.log"
}
puts "BUILD: synthesis done at [clock format [clock seconds]]"

set_property strategy Performance_ExplorePostRoutePhysOpt [get_runs impl_1]
launch_runs impl_1 -to_step write_bitstream -jobs 1
wait_on_run impl_1
if {[get_property PROGRESS [get_runs impl_1]] ne "100%"} {
    error "BUILD: implementation failed - see project/grape/grape.runs/impl_1/runme.log"
}
puts "BUILD: implementation done at [clock format [clock seconds]]"

# ----------------------------------------------------------------------
# Reports
# ----------------------------------------------------------------------
open_run impl_1
report_utilization    -file [file join $rpt_dir utilization.rpt]
report_timing_summary -file [file join $rpt_dir timing_summary.rpt]
report_route_status   -file [file join $rpt_dir route_status.rpt]

set bitfile [file join $prj_dir grape.runs impl_1 grape_pcie_top.bit]
if {![file exists $bitfile]} {
    error "BUILD: bitstream file not found: $bitfile"
}

# copy the deliverables into bitstreams/
set bdir [file join $root_dir bitstreams]
file mkdir $bdir
file copy -force $bitfile [file join $bdir grape_pcie_top.bit]
set binfile [file join $prj_dir grape.runs impl_1 grape_pcie_top.bin]
if {[file exists $binfile]} {
    file copy -force $binfile [file join $bdir grape_pcie_top.bin]
}

puts "BUILD: SUCCESS"
puts "BUILD: bitstream = $bitfile"
puts "BUILD: WNS = [get_property SLACK [get_timing_paths -delay_type max -max_paths 1 -nworst 1]]"

exit

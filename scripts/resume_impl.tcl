# ==============================================================================
# scripts/resume_impl.tcl - resume implementation after the known spurious
# MIG PHY "regeneration & stitching failed" failure (DDR test project
# pitfall #12: the MIG PHY subprocess occasionally dies; a retry succeeds).
#
# Usage: D:\Xilinx\Vivado\2024.2\bin\vivado.bat -mode batch -source scripts\resume_impl.tcl
# ==============================================================================

set script_dir [file dirname [file normalize [info script]]]
set root_dir   [file normalize [file join $script_dir ..]]
set prj_dir    [file join $root_dir project grape]
set rpt_dir    [file join $root_dir reports]

open_project [file join $prj_dir grape.xpr]

# make sure synthesis is complete
if {[get_property PROGRESS [get_runs synth_1]] ne "100%"} {
    launch_runs synth_1 -jobs 2
    wait_on_run synth_1
    if {[get_property PROGRESS [get_runs synth_1]] ne "100%"} {
        error "RESUME: synthesis failed"
    }
}

reset_run impl_1
puts "RESUME: starting implementation at [clock format [clock seconds]]"
launch_runs impl_1 -to_step write_bitstream -jobs 1
wait_on_run impl_1
if {[get_property PROGRESS [get_runs impl_1]] ne "100%"} {
    error "RESUME: implementation failed - see project/grape/grape.runs/impl_1/runme.log"
}
puts "RESUME: implementation done at [clock format [clock seconds]]"

open_run impl_1
file mkdir $rpt_dir
report_utilization    -file [file join $rpt_dir utilization.rpt]
report_timing_summary -file [file join $rpt_dir timing_summary.rpt]
report_route_status   -file [file join $rpt_dir route_status.rpt]

set bitfile [file join $prj_dir grape.runs impl_1 grape_pcie_top.bit]
if {![file exists $bitfile]} {
    error "RESUME: bitstream file not found: $bitfile"
}
set bdir [file join $root_dir bitstreams]
file mkdir $bdir
file copy -force $bitfile [file join $bdir grape_pcie_top.bit]
set binfile [file join $prj_dir grape.runs impl_1 grape_pcie_top.bin]
if {[file exists $binfile]} {
    file copy -force $binfile [file join $bdir grape_pcie_top.bin]
}

puts "RESUME: SUCCESS"
puts "RESUME: bitstream = $bitfile"
puts "RESUME: WNS = [get_property SLACK [get_timing_paths -delay_type max -max_paths 1 -nworst 1]]"
exit

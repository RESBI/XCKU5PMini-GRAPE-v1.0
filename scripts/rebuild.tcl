# ==============================================================================
# scripts/rebuild.tcl - reset top-level synthesis + implementation and rebuild
# (OOC IP runs are cached and will not rerun).
#
# Usage: D:\Xilinx\Vivado\2024.2\bin\vivado.bat -mode batch -source scripts\rebuild.tcl
# ==============================================================================

set script_dir [file dirname [file normalize [info script]]]
set root_dir   [file normalize [file join $script_dir ..]]
set prj_dir    [file join $root_dir project grape]
set rpt_dir    [file join $root_dir reports]

open_project [file join $prj_dir grape.xpr]

# Reset the module-reference OOC runs too - they hold cached netlists of the
# RTL and do NOT always pick up source edits via reset_run synth_1 alone
# (bit us once: a 78 s "synthesis" reused the stale grape_0 netlist).
reset_run impl_1
reset_run synth_1
foreach ooc [get_runs -quiet *_synth_1 -filter {IS_SYNTHESIS}] {
    if {[string match "grape_bd_grape_0_0*" $ooc] ||
        [string match "grape_bd_rst_sync_0_0*" $ooc]} {
        puts "REBUILD: resetting module OOC run $ooc"
        reset_run $ooc
    }
}

puts "REBUILD: starting synthesis at [clock format [clock seconds]]"
launch_runs synth_1 -jobs 2
wait_on_run synth_1
# verify the module OOC run actually re-ran (guard against stale cache)
set mdl_run [get_runs -quiet grape_bd_grape_0_0_synth_1]
if {[llength $mdl_run]} {
    puts "REBUILD: grape_0 OOC run progress = [get_property PROGRESS $mdl_run], timestamp = [get_property STATS.TIMESTAMP $mdl_run]"
}
if {[get_property PROGRESS [get_runs synth_1]] ne "100%"} {
    error "REBUILD: synthesis failed - see project/grape/grape.runs/synth_1/runme.log"
}
puts "REBUILD: synthesis done at [clock format [clock seconds]]"

set_property strategy Performance_ExplorePostRoutePhysOpt [get_runs impl_1]
launch_runs impl_1 -to_step write_bitstream -jobs 1
wait_on_run impl_1
if {[get_property PROGRESS [get_runs impl_1]] ne "100%"} {
    error "REBUILD: implementation failed - see project/grape/grape.runs/impl_1/runme.log"
}
puts "REBUILD: implementation done at [clock format [clock seconds]]"

open_run impl_1
file mkdir $rpt_dir
report_utilization    -file [file join $rpt_dir utilization.rpt]
report_timing_summary -file [file join $rpt_dir timing_summary.rpt]
report_route_status   -file [file join $rpt_dir route_status.rpt]

set bitfile [file join $prj_dir grape.runs impl_1 grape_pcie_top.bit]
if {![file exists $bitfile]} {
    error "REBUILD: bitstream file not found: $bitfile"
}
set bdir [file join $root_dir bitstreams]
file mkdir $bdir
file copy -force $bitfile [file join $bdir grape_pcie_top.bit]
set binfile [file join $prj_dir grape.runs impl_1 grape_pcie_top.bin]
if {[file exists $binfile]} {
    file copy -force $binfile [file join $bdir grape_pcie_top.bin]
}

puts "REBUILD: SUCCESS"
puts "REBUILD: bitstream = $bitfile"
puts "REBUILD: WNS = [get_property SLACK [get_timing_paths -delay_type max -max_paths 1 -nworst 1]]"
exit

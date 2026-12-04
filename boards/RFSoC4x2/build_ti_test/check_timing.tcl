# -------------------------------------------------------------------------------------------------
# Copyright (C) 2023 Advanced Micro Devices, Inc
# SPDX-License-Identifier: MIT
# ---- ---- ---- ---- ---- ---- ---- ---- ---- ---- ---- ---- ---- ---- ---- ---- ---- ---- ---- --

set overlay_name [lindex $argv 0]
set design_name [lindex $argv 0]

# Post-route phys_opt runs after routing and writes its own report: the bitstream comes from that step,
# so use it when it exists and is at least as new as the routed one (else fall back to routed).
set impl_dir ./${overlay_name}/${overlay_name}.runs/impl_1
set rpt $impl_dir/ti_test_top_timing_summary_routed.rpt
set rpt_po $impl_dir/ti_test_top_timing_summary_postroute_physopted.rpt
if {[file exists $rpt_po] && (![file exists $rpt] || [file mtime $rpt_po] >= [file mtime $rpt])} { set rpt $rpt_po }
puts "Timing report: $rpt"
set fd [open $rpt r]
set timing_met 0
while { [gets $fd line] >= 0 } {
    if [string match {All user specified timing constraints are met.} $line]  { 
        set timing_met 1
        break
    }
}
if {$timing_met == 0} {
    puts "ERROR: ${overlay_name} bitstream generation does not meet timing."
    exit 1
}
puts "Timing constraints are met."

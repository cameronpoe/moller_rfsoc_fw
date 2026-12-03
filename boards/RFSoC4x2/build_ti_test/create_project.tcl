# Recreate the Vivado project ./ti_test from the files tracked in git.
# Run from this directory:  vivado -mode batch -notrace -source create_project.tcl

set_param board.repoPaths [list [file normalize ./board_files]]

create_project ti_test ./ti_test -part xczu48dr-ffvg1517-2-e
set_property board_part_repo_paths [file normalize ./board_files] [current_project]
set_property board_part realdigital.org:rfsoc4x2:part0:1.0 [current_project]

# Custom IP repository and sources
#set_property ip_repo_paths [file normalize ../../ip] [current_fileset]
#update_ip_catalog
add_files [glob rtl/*.v]

# JLab TI core: lives in the private rfsoc_tinode repo, never in this one
set TI_SRC [expr {[info exists ::env(TI_SRC)] ? $::env(TI_SRC) : [file normalize ~/cameron/rfsoc_tinode]}]
add_files [glob $TI_SRC/hdl/new/*.vhd $TI_SRC/hdl/new/common/vhdl/*.vhd $TI_SRC/hdl/new/tinode_wrapper.v]
foreach f [glob -nocomplain $TI_SRC/ip/*.tcl] { source $f }

add_files -fileset constrs_1 ti_test.xdc
add_files -fileset constrs_1 ti_test_timing.xdc
set_property USED_IN_SYNTHESIS false [get_files ti_test_timing.xdc]   ;# clock groups: implementation only
#add_files -fileset sim_1 [glob ../../tb/*.v]
#set_property top adc_mux_v2_tb [get_filesets sim_1]

# Standalone IP (written by export.tcl), then the block design
foreach f [glob -nocomplain ip/*.tcl] { source $f }
source bd/ti_test.tcl

add_files -norecurse [make_wrapper -files [get_files ti_test.bd] -top]
set_property top ti_test_top [current_fileset]

# Stamp the git hash into the bitstream USERID
set_property STEPS.WRITE_BITSTREAM.TCL.PRE [file normalize userid.tcl] [get_runs impl_1]

# Recover the high-fanout TI reset (RstPulsGen PreRst(7)) on the clk250->clk625 crossing by replication
set_property STEPS.PHYS_OPT_DESIGN.ARGS.DIRECTIVE AggressiveExplore [get_runs impl_1]
set_property STEPS.POST_ROUTE_PHYS_OPT_DESIGN.IS_ENABLED true [get_runs impl_1]
set_property STEPS.POST_ROUTE_PHYS_OPT_DESIGN.ARGS.DIRECTIVE AggressiveExplore [get_runs impl_1]

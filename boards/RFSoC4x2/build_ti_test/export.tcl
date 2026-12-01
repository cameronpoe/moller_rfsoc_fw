# Write the block design and standalone IP of ./ti_test back to tracked Tcl files.
# Run from this directory:  vivado -mode batch -notrace -source export.tcl

open_project ti_test/ti_test.xpr
open_bd_design [get_files ti_test.bd]
write_bd_tcl -force bd/ti_test.tcl
set TI_SRC [expr {[info exists ::env(TI_SRC)] ? $::env(TI_SRC) : [file normalize ~/cameron/rfsoc_tinode]}]
set ti_ips {}
foreach f [glob -nocomplain $TI_SRC/ip/*.tcl] { lappend ti_ips [file rootname [file tail $f]] }
foreach ip [get_ips -exclude_bd_ips] {
    set n [get_property NAME $ip]
    set dir [expr {$n in $ti_ips ? "$TI_SRC/ip" : "ip"}]
    write_ip_tcl -force $ip $dir/$n.tcl
}

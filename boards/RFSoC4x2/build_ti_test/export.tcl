# Write the block design and standalone IP of ./ti_test back to tracked Tcl files.
# Run from this directory:  vivado -mode batch -notrace -source export.tcl

open_project ti_test/ti_test.xpr
open_bd_design [get_files ti_test.bd]
write_bd_tcl -force bd/ti_test.tcl
foreach ip [get_ips -exclude_bd_ips] { write_ip_tcl -force $ip ip/[get_property NAME $ip].tcl }

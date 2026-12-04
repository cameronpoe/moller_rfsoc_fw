# Step 2a, one-time: widen vio_ti and add ila_rxm. Run in the Tcl console of the open ti_test project
# (it must already contain gty_ti (X0Y7) and gty_ti_tx (X0Y4)), then `make export`.
set_property -dict [list \
    CONFIG.C_NUM_PROBE_IN {21} CONFIG.C_NUM_PROBE_OUT {14} \
    CONFIG.C_PROBE_IN12_WIDTH {9}  CONFIG.C_PROBE_IN13_WIDTH {7}  CONFIG.C_PROBE_IN14_WIDTH {32} \
    CONFIG.C_PROBE_IN15_WIDTH {32} CONFIG.C_PROBE_IN16_WIDTH {32} CONFIG.C_PROBE_IN17_WIDTH {32} \
    CONFIG.C_PROBE_IN18_WIDTH {32} CONFIG.C_PROBE_IN19_WIDTH {16} CONFIG.C_PROBE_IN20_WIDTH {16} \
    CONFIG.C_PROBE_OUT7_WIDTH {1}  CONFIG.C_PROBE_OUT8_WIDTH {1}  CONFIG.C_PROBE_OUT9_WIDTH {4} \
    CONFIG.C_PROBE_OUT10_WIDTH {1} CONFIG.C_PROBE_OUT11_WIDTH {4} CONFIG.C_PROBE_OUT12_WIDTH {1} \
    CONFIG.C_PROBE_OUT13_WIDTH {16} \
] [get_ips vio_ti]

create_ip -name ila -vendor xilinx.com -library ip -version 6.2 -module_name ila_rxm
set_property -dict [list CONFIG.C_NUM_OF_PROBES {2} CONFIG.C_DATA_DEPTH {4096} \
    CONFIG.C_PROBE0_WIDTH {16} CONFIG.C_PROBE1_WIDTH {11}] [get_ips ila_rxm]

set ps_v [file normalize [get_property DIRECTORY [current_project]]/../rtl/mmcm_ps.v]
if {[llength [get_files -quiet */mmcm_ps.v]] == 0} { add_files $ps_v }
generate_target all [get_ips {vio_ti ila_rxm gty_ti gty_ti_tx}]
report_ip_status

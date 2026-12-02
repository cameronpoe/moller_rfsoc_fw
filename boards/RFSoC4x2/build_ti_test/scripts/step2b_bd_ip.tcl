# -------------------------------------------------------------------------------------------------
# One-time changes for step 2b (TI node). Run in the Tcl console with ti_test/ti_test.xpr open,
# then close the project and run `make export` (writes bd/ti_test.tcl and ip/*.tcl), and remove the
# old IP scripts from git (export does not delete them):
#   git rm ip/gty_trig.tcl ip/vio_ctrl.tcl ip/vio_raw.tcl ip/ila_rx.tcl ip/ila_raw.tcl
# After that this script is history: create_project.tcl rebuilds everything from bd/ and ip/.
# -------------------------------------------------------------------------------------------------

# ---- 1. Block design: AXI4-Lite master for the TI registers at 0x8001_0000 (HPM0_LPD, as on the
#         MOLLERADC: moller_ti.h MOLLER_TI_REG_BASE), plus a reset for it
open_bd_design [get_files ti_test.bd]
set ps [get_bd_cells zynq_ultra_ps_e_0]
set_property -dict [list CONFIG.PSU__USE__M_AXI_GP2 {1} CONFIG.PSU__MAXIGP2__DATA_WIDTH {32}] $ps
connect_bd_net [get_bd_pins zynq_ultra_ps_e_0/pl_clk0] [get_bd_pins zynq_ultra_ps_e_0/maxihpm0_lpd_aclk]

create_bd_cell -type ip -vlnv xilinx.com:ip:proc_sys_reset:5.0 rst_pl_clk0
connect_bd_net [get_bd_pins zynq_ultra_ps_e_0/pl_clk0]    [get_bd_pins rst_pl_clk0/slowest_sync_clk]
connect_bd_net [get_bd_pins zynq_ultra_ps_e_0/pl_resetn0] [get_bd_pins rst_pl_clk0/ext_reset_in]

create_bd_cell -type ip -vlnv xilinx.com:ip:smartconnect:1.0 sc_ti
set_property -dict [list CONFIG.NUM_SI {1} CONFIG.NUM_MI {1}] [get_bd_cells sc_ti]
connect_bd_intf_net [get_bd_intf_pins zynq_ultra_ps_e_0/M_AXI_HPM0_LPD] [get_bd_intf_pins sc_ti/S00_AXI]
connect_bd_net [get_bd_pins zynq_ultra_ps_e_0/pl_clk0]          [get_bd_pins sc_ti/aclk]
connect_bd_net [get_bd_pins rst_pl_clk0/interconnect_aresetn]   [get_bd_pins sc_ti/aresetn]

set m_axi_ti [create_bd_intf_port -mode Master -vlnv xilinx.com:interface:aximm_rtl:1.0 M_AXI_TI]
set_property -dict [list CONFIG.PROTOCOL {AXI4LITE} CONFIG.ADDR_WIDTH {32} CONFIG.DATA_WIDTH {32} \
    CONFIG.FREQ_HZ [get_property CONFIG.FREQ_HZ [get_bd_pins zynq_ultra_ps_e_0/pl_clk0]]] $m_axi_ti
connect_bd_intf_net [get_bd_intf_pins sc_ti/M00_AXI] $m_axi_ti
set_property CONFIG.ASSOCIATED_BUSIF {M_AXI_TI} [get_bd_ports pl_clk0]

create_bd_port -dir O -type rst axi_aresetn
connect_bd_net [get_bd_pins rst_pl_clk0/peripheral_aresetn] [get_bd_ports axi_aresetn]

assign_bd_address -target_address_space /zynq_ultra_ps_e_0/Data -offset 0x80010000 -range 64K \
    [get_bd_addr_segs M_AXI_TI/Reg]
# DDR row address count: 16 is right for 8 Gb x16 DDR4 (build_mts has 16; gty_test carried 17)
set_property CONFIG.PSU__DDRC__ROW_ADDR_COUNT {16} $ps
validate_bd_design
save_bd_design
# Check: the wrapper (make_wrapper, done by create_project) then has ports M_AXI_TI_awaddr ...
# M_AXI_TI_rready and axi_aresetn, as ti_test_top.v expects; Address Editor shows M_AXI_TI at
# 0x0000_8001_0000, 64K.

# ---- 2. Debug IP: remove the gty_test-era cores, create the TI ones
#     (get_files -of [get_ips X] returns nothing for create_ip IP in 2022.1; use IP_FILE = the .xci)
foreach ip {gty_trig vio_ctrl vio_raw ila_rx ila_raw} {
    if {[llength [get_ips -quiet $ip]]} { remove_files [get_property IP_FILE [get_ips $ip]] }
}

create_ip -name vio -vendor xilinx.com -library ip -version 3.0 -module_name vio_ti
set_property -dict [list \
    CONFIG.C_NUM_PROBE_IN {12} CONFIG.C_NUM_PROBE_OUT {7} CONFIG.C_EN_PROBE_IN_ACTIVITY {0} \
    CONFIG.C_PROBE_IN0_WIDTH {2}   CONFIG.C_PROBE_IN1_WIDTH {7}   CONFIG.C_PROBE_IN2_WIDTH {6} \
    CONFIG.C_PROBE_IN3_WIDTH {6}   CONFIG.C_PROBE_IN4_WIDTH {20}  CONFIG.C_PROBE_IN5_WIDTH {1} \
    CONFIG.C_PROBE_IN6_WIDTH {32}  CONFIG.C_PROBE_IN7_WIDTH {32}  CONFIG.C_PROBE_IN8_WIDTH {32} \
    CONFIG.C_PROBE_IN9_WIDTH {32}  CONFIG.C_PROBE_IN10_WIDTH {16} CONFIG.C_PROBE_IN11_WIDTH {16} \
    CONFIG.C_PROBE_OUT0_WIDTH {1}  CONFIG.C_PROBE_OUT1_WIDTH {1}  CONFIG.C_PROBE_OUT2_WIDTH {2} \
    CONFIG.C_PROBE_OUT3_WIDTH {1}  CONFIG.C_PROBE_OUT4_WIDTH {1}  CONFIG.C_PROBE_OUT5_WIDTH {1} \
    CONFIG.C_PROBE_OUT6_WIDTH {6} \
] [get_ips vio_ti]

create_ip -name ila -vendor xilinx.com -library ip -version 6.2 -module_name ila_sync
set_property -dict [list CONFIG.C_NUM_OF_PROBES {3} CONFIG.C_DATA_DEPTH {8192} \
    CONFIG.C_PROBE0_WIDTH {20} CONFIG.C_PROBE1_WIDTH {20} CONFIG.C_PROBE2_WIDTH {3}] [get_ips ila_sync]

create_ip -name ila -vendor xilinx.com -library ip -version 6.2 -module_name ila_ti
set_property -dict [list CONFIG.C_NUM_OF_PROBES {3} CONFIG.C_DATA_DEPTH {8192} \
    CONFIG.C_PROBE0_WIDTH {16} CONFIG.C_PROBE1_WIDTH {16} CONFIG.C_PROBE2_WIDTH {2}] [get_ips ila_ti]

create_ip -name ila -vendor xilinx.com -library ip -version 6.2 -module_name ila_c2h
set_property -dict [list CONFIG.C_NUM_OF_PROBES {2} CONFIG.C_DATA_DEPTH {4096} \
    CONFIG.C_PROBE0_WIDTH {64} CONFIG.C_PROBE1_WIDTH {3}] [get_ips ila_c2h]

generate_target all [get_ips {vio_ti ila_sync ila_ti ila_c2h}]
report_ip_status

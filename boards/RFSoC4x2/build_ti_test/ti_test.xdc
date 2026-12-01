# -------------------------------------------------------------------------------------------------
# ti_test.xdc: RFSoC4x2 as a TI slave (JLab TI node) on QSFP / GTY bank 128
# -------------------------------------------------------------------------------------------------

# -------------------------------------------------------------------------------------------------
# GTY reference clock: MGTREFCLK0_128, 156.25 MHz from Si5395 OUT9 (AC-coupled on the board)
# Only the _p pin is needed; Vivado places _n (AA34) automatically.
# -------------------------------------------------------------------------------------------------
set_property PACKAGE_PIN AA33 [get_ports gty_refclk_p]
create_clock -period 6.400 -name gty_refclk [get_ports gty_refclk_p]

# GTY serial pins (RX/TX of X0Y4..X0Y7) need no constraints here: the wizards' own XDCs
# (gty_ti inside the TI core: X0Y4 + X0Y7; gty_raw: X0Y5 + X0Y6) place the GT channels (LOC),
# and GT pins are fixed to their channel.

# -------------------------------------------------------------------------------------------------
# QSFP sideband (bank 66, 1.8 V, through the NVT2008 level shifter); pins from Real Digital 4x2_QSFP.xdc
# -------------------------------------------------------------------------------------------------
set_property PACKAGE_PIN AL21 [get_ports qsfp_resetl]   ;# out: drive 1 (not in reset)
set_property PACKAGE_PIN AN22 [get_ports qsfp_lpmode]   ;# out: drive 0 (high-power mode)
set_property PACKAGE_PIN AK22 [get_ports qsfp_modsell]  ;# out: drive 0 (module selected for I2C)
set_property PACKAGE_PIN AL22 [get_ports qsfp_modprsl]  ;# in:  0 = module present
set_property PACKAGE_PIN AM22 [get_ports qsfp_intl]     ;# in:  0 = module interrupt
set_property IOSTANDARD LVCMOS18 [get_ports qsfp_*]
set_property PULLUP TRUE [get_ports {qsfp_modprsl qsfp_intl}]  ;# open-drain from the module

# Static or slow signals: no timing relationship
set_false_path -to   [get_ports {qsfp_resetl qsfp_lpmode qsfp_modsell}]
set_false_path -from [get_ports {qsfp_modprsl qsfp_intl}]

# -------------------------------------------------------------------------------------------------
# Clocks
# -------------------------------------------------------------------------------------------------
# pl_clk0 (125 MHz) is constrained by the PS IP. The 31.25 MHz BUFGCE_DIV clock is derived from it
# automatically. The GT TXOUTCLK/RXOUTCLK clocks are derived automatically from gty_refclk; the MMCM
# and BUFGCE_DIV clocks (clk250, clk625) are derived from gty_raw's RX user clock.
#
# Our own logic crosses domains only through xpm_cdc_* / xpm_fifo_async. JLab's TI core does not:
# like JLab (mercury_xu1_timing.xdc: register clock, TICLK250/625 and the MGT clocks in asynchronous
# groups), the TI core's clock domains are declared asynchronous here. Groups:
#   PS:      pl_clk0 (+ clk_freerun)                       TI register clock (CLKReg), ClkPrg
#   TI:      gty_raw RX user clock, clk250, clk625         TI logic (from the clock lane)
#   TI RX:   gty_ti RX user clock (trigger lane, CLKRCVD)  TrgMGT1L RX side of fifoSyncDistr
#   TI TX:   gty_ti TX user clock                          TrgMGT1L TX side of fifoSyncDistr
# After synthesis, check with report_clocks / report_clock_interaction that every group is non-empty.
set clk_ps    [get_clocks -include_generated_clocks clk_pl_0]
set clk_ti    [get_clocks -of_objects [get_nets {raw_rx_usrclk2 clk250 clk625}]]
set clk_ti_rx [get_clocks -of_objects [get_nets ti_clkrcvd]]
set clk_ti_tx [get_clocks -of_objects [get_pins -hier -filter {NAME =~ */TI1_TRx0y14/gtwiz_userclk_tx_usrclk2_out[0]}]]
set_clock_groups -asynchronous -group $clk_ps -group $clk_ti -group $clk_ti_rx -group $clk_ti_tx

# -------------------------------------------------------------------------------------------------
# Bitstream (from mts.xdc)
# -------------------------------------------------------------------------------------------------
set_property BITSTREAM.GENERAL.COMPRESS TRUE [current_design]
set_property BITSTREAM.CONFIG.UNUSEDPIN PULLNONE [current_design]
set_property BITSTREAM.CONFIG.OVERTEMPSHUTDOWN ENABLE [current_design]
set_property BITSTREAM.CONFIG.USR_ACCESS TIMESTAMP [current_design]

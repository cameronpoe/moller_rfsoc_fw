# -------------------------------------------------------------------------------------------------
# ti_test_timing.xdc: clock groups for the JLab TI core. IMPLEMENTATION ONLY (USED_IN_SYNTHESIS false,
# set by create_project.tcl): during synthesis the PS clock and some of these nets don't exist yet,
# so the groups would come up empty (Vivado 12-4739). In the synthesized design all four resolve
# (checked 2026-12-02: clk_pl_0+clk_freerun / gty_raw rx_srcclk+mmcm_clk250+clk625 / gty_ti rx / gty_ti tx).
# -------------------------------------------------------------------------------------------------
# Our own logic crosses domains only through xpm_cdc_* / xpm_fifo_async. JLab's TI core does not:
# like JLab (mercury_xu1_timing.xdc: register clock, TICLK250/625 and the MGT clocks in asynchronous
# groups), the TI core's clock domains are declared asynchronous here. Groups:
#   PS:      pl_clk0 (+ clk_freerun)                       TI register clock (CLKReg), ClkPrg
#   TI:      gty_raw RX user clock, clk250, clk625         TI logic (from the clock lane)
#            + gtgrefclk (drives only GTGREFCLK and a frequency counter)
#   TI RX:   gty_ti RX user clock (trigger lane, CLKRCVD)  TrgMGT1L RX side of fifoSyncDistr
#   TI TX:   gty_ti_tx TX user clock (CPLL from gtgrefclk)  TrgMGT1L TX side of fifoSyncDistr
#            (locked to TI in frequency, but its phase is adjustable, so still treated as asynchronous)
# After synthesis, check with report_clocks / report_clock_interaction that every group is non-empty.
set clk_ps    [get_clocks -include_generated_clocks clk_pl_0]
set clk_ti    [get_clocks -of_objects [get_nets {raw_rx_usrclk2 clk250 clk625 gtgrefclk}]]
set clk_ti_rx [get_clocks -of_objects [get_nets ti_clkrcvd]]
set clk_ti_tx [get_clocks -of_objects [get_pins -hier -filter {NAME =~ */TI1_TX_CPLL/gtwiz_userclk_tx_usrclk2_out[0]}]]
set_clock_groups -asynchronous -group $clk_ps -group $clk_ti -group $clk_ti_rx -group $clk_ti_tx

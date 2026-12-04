`timescale 1ns / 1ps
// -------------------------------------------------------------------------------------------------
// ti_test_top: RFSoC4x2 as a TI slave (JLab TI node, step 2a: status TX locked to the master)
//
// QSFP lanes (GTY bank 128; see notes for the full map):
//   lane 1 trigger  : RX ch3 (X0Y7) -> gty_ti; status TX ch0 (X0Y4) -> gty_ti_tx (both in the TI core)
//   lane 4 FM       : TX ch3 (gty_ti, idle) + RX ch0 (gty_ti_tx, unused)
//   lane 2 clock    : RX ch1 (X0Y5)                            -> gty_raw slice 0
//   lane 3 SYNC     : RX ch2 (X0Y6)                            -> gty_raw slice 1 -> sync_sampler
//
// Clocks
//   pl_clk0         125 MHz  PS. AXI-Lite to the TI registers (CLKReg), VIO, frequency-counter gate.
//                            build_mts also runs its AXI control and DMA on pl_clk0.
//   clk_freerun     31.25    pl_clk0 / 4 (BUFGCE_DIV): GT reset controllers, TI ClkPrg (as JLab)
//   raw_rx_usrclk2  125      gty_raw RX user clock = recovered from the CLOCK lane (RX master X0Y5)
//   clk250          250      MMCM(raw_rx_usrclk2 x8 / 4) -> BUFGCE_DIV /1: TI CLK250
//   clk625          62.5     same MMCM output -> BUFGCE_DIV /4, CLR = tcsout[16]: TI CLK625
//                            (both mirror JLab system_top.sv; CLR lets the TI's CLKRESET align it)
//   gtgrefclk       125      same MMCM, CLKOUT1 (fine phase shift) -> BUFG -> gty_ti_tx GTGREFCLK
//   ti_txuclk       62.5     gty_ti_tx TX user clock (CPLL from gtgrefclk), status TX
//   ti_clkrcvd      62.5     trigger-lane recovered clock out of the TI core (RX monitors)
//
// Why CLK250 comes from the clock lane and not the trigger lane: TI software resets the trigger
// MGT (TI reset reg bit 10/22, e.g. tipusResetMGT), and TrgMGT1L releases that reset with logic
// clocked by Clk250/Clk625. A CLK250 recovered from the trigger GT would stop during the reset and
// the node would hang. On MOLLERADC the clock lane feeds the LMK, which JLab never resets; gty_raw
// plays that role here. Nothing in the TI core can reset gty_raw.
//
// Step 2a (status TX): the GTY refclk (Si5395) is not locked to the master, so the status TX has its
// own PLL (CPLL of X0Y4) fed from the fabric: clock lane -> MMCM -> gtgrefclk. UG578 describes
// GTGREFCLK as for test use (jitter). Its phase can be stepped (mmcm_ps, VIO vio_ps_target).
// vio_fake_master = 1 sends a 250 MHz clock pattern on both gty_raw TX lanes, so with the optical
// loopback plug the board recovers its own clock lane (and SYNC idle). Keep it 0 with a real master.
//
// Limitations of this build:
//   * sync_sampler's clock crossing latency may change by +-1 clk250 per reset.
//   * The TI C2H stream (block data) only goes to an ILA; s_axis_c2h_tready = ~vio_c2h_hold.
// -------------------------------------------------------------------------------------------------
module ti_test_top (
    // GTY reference clock (MGTREFCLK0_128, 156.25 MHz)
    input  wire       gty_refclk_p,
    input  wire       gty_refclk_n,
    // gty_ti_tx = [0] ch0 (X0Y4), gty_ti = [1] ch3 (X0Y7)
    input  wire [1:0] gtyrxp_in,      // [1] trigger from master, [0] lane 4 (unused)
    input  wire [1:0] gtyrxn_in,
    output wire [1:0] gtytxp_out,     // [0] status to master, [1] lane 4 (idle 0x50BC)
    output wire [1:0] gtytxn_out,
    // gty_raw serial pins: [0] = ch1 (X0Y5, clock lane), [1] = ch2 (X0Y6, SYNC lane)
    input  wire [1:0] raw_gtyrxp_in,
    input  wire [1:0] raw_gtyrxn_in,
    output wire [1:0] raw_gtytxp_out, // zeros, or the fake-master clock pattern
    output wire [1:0] raw_gtytxn_out,
    // QSFP sideband
    output wire       qsfp_resetl,
    output wire       qsfp_lpmode,
    output wire       qsfp_modsell,
    input  wire       qsfp_modprsl,
    input  wire       qsfp_intl
);

    // ---------------------------------------------------------------------------------------------
    // QSFP module control: out of reset, high-power mode, selected (for I2C)
    // ---------------------------------------------------------------------------------------------
    assign qsfp_resetl  = 1'b1;
    assign qsfp_lpmode  = 1'b0;
    assign qsfp_modsell = 1'b0;

    // ---------------------------------------------------------------------------------------------
    // PS block design: pl_clk0, resets, and an AXI4-Lite master (HPM0_LPD) for the TI registers
    // at 0x8001_0000, the address JLab's moller_ti.h uses.
    // ---------------------------------------------------------------------------------------------
    wire        pl_clk0;
    wire        pl_resetn0;
    wire        axi_aresetn;

    wire [31:0] ti_awaddr, ti_wdata, ti_araddr, ti_rdata;
    wire [2:0]  ti_awprot, ti_arprot;
    wire [3:0]  ti_wstrb;
    wire [1:0]  ti_bresp, ti_rresp;
    wire        ti_awvalid, ti_awready, ti_wvalid, ti_wready, ti_bvalid, ti_bready;
    wire        ti_arvalid, ti_arready, ti_rvalid, ti_rready;

    ti_test_wrapper u_ps (
        .pl_clk0          (pl_clk0),
        .pl_resetn0       (pl_resetn0),
        .axi_aresetn      (axi_aresetn),
        .M_AXI_TI_awaddr  (ti_awaddr),
        .M_AXI_TI_awprot  (ti_awprot),
        .M_AXI_TI_awvalid (ti_awvalid),
        .M_AXI_TI_awready (ti_awready),
        .M_AXI_TI_wdata   (ti_wdata),
        .M_AXI_TI_wstrb   (ti_wstrb),
        .M_AXI_TI_wvalid  (ti_wvalid),
        .M_AXI_TI_wready  (ti_wready),
        .M_AXI_TI_bresp   (ti_bresp),
        .M_AXI_TI_bvalid  (ti_bvalid),
        .M_AXI_TI_bready  (ti_bready),
        .M_AXI_TI_araddr  (ti_araddr),
        .M_AXI_TI_arprot  (ti_arprot),
        .M_AXI_TI_arvalid (ti_arvalid),
        .M_AXI_TI_arready (ti_arready),
        .M_AXI_TI_rdata   (ti_rdata),
        .M_AXI_TI_rresp   (ti_rresp),
        .M_AXI_TI_rvalid  (ti_rvalid),
        .M_AXI_TI_rready  (ti_rready)
    );

    // ---------------------------------------------------------------------------------------------
    // Free-running clock for the GT reset controllers and TI ClkPrg: 125 / 4 = 31.25 MHz,
    // plus a ~1 ms power-on reset
    // ---------------------------------------------------------------------------------------------
    wire clk_freerun;

    BUFGCE_DIV #(
        .BUFGCE_DIVIDE (4)
    ) u_freerun_div (
        .I   (pl_clk0),
        .CE  (1'b1),
        .CLR (1'b0),
        .O   (clk_freerun)
    );

    reg [15:0] por_cnt = 16'd0;
    reg        por     = 1'b1;
    always @(posedge clk_freerun) begin
        if (!por_cnt[15])
            por_cnt <= por_cnt + 16'd1;
        por <= ~por_cnt[15];            // high for 2^15 cycles = 1.05 ms after configuration
    end

    // ---------------------------------------------------------------------------------------------
    // GTY reference clock, shared by gty_ti (QPLL0, inside the TI core) and gty_raw (CPLLs)
    //   ODIV2 -> BUFG_GT -> refclk_fabric, only for the frequency counter
    // ---------------------------------------------------------------------------------------------
    wire refclk;
    wire refclk_odiv2;
    wire refclk_fabric;

    IBUFDS_GTE4 #(
        .REFCLK_EN_TX_PATH  (1'b0),
        .REFCLK_HROW_CK_SEL (2'b00),    // ODIV2 = O (156.25 MHz)
        .REFCLK_ICNTL_RX    (2'b00)
    ) u_refclk_ibuf (
        .I     (gty_refclk_p),
        .IB    (gty_refclk_n),
        .CEB   (1'b0),
        .O     (refclk),
        .ODIV2 (refclk_odiv2)
    );

    BUFG_GT u_refclk_bufg (
        .I       (refclk_odiv2),
        .CE      (1'b1),
        .CEMASK  (1'b0),
        .CLR     (1'b0),
        .CLRMASK (1'b0),
        .DIV     (3'd0),
        .O       (refclk_fabric)
    );

    // ---------------------------------------------------------------------------------------------
    // VIO controls (pl_clk0 domain; outputs reset to 0 on every bitstream load)
    // ---------------------------------------------------------------------------------------------
    wire       vio_raw_reset_all;    // full gty_raw reset (stops clk250 while it runs)
    wire       vio_raw_reset_rx;     // gty_raw RX datapath reset
    wire [1:0] vio_raw_rxcdrhold;    // keep 0 on slice 0: clk250 must follow the master
    wire       vio_mmcm_reset;
    wire       vio_c2h_hold;         // 1 = s_axis_c2h_tready low (TI block data held back)
    wire       vio_sync_align;       // rising edge = sync_sampler re-acquire
    wire [5:0] vio_raw_loopback;     // 3 bits per gty_raw slice (000 = normal)
    wire        vio_tx_reset;        // hold gty_ti_tx in reset
    wire        vio_fake_master;     // 1 = clock pattern on both gty_raw TX lanes (loopback plug only)
    wire [3:0]  vio_txprbssel;       // gty_ti_tx TX pattern (0 = data, 1 = PRBS-7)
    wire        vio_txprbsforceerr;  // rising edge = one forced PRBS error
    wire [3:0]  vio_rxprbssel;       // gty_ti RX checker (0 = off, 1 = PRBS-7)
    wire        vio_cnt_clr;         // clears the RX error counters and the PRBS checker
    wire [15:0] vio_ps_target;       // gtgrefclk phase, signed steps of 17.857 ps

    // ---------------------------------------------------------------------------------------------
    // gty_raw: clock lane (slice 0) and SYNC lane (slice 1), 2.5 Gb/s raw, 20 bits at 125 MHz.
    // Both RX slices are clocked by X0Y5's RXOUTCLKPMA (clock lane); slice 1 crosses into it through
    // its RX elastic buffer.
    // ---------------------------------------------------------------------------------------------
    wire        raw_tx_usrclk2, raw_rx_usrclk2;
    wire        raw_tx_active, raw_rx_active;
    wire        raw_cdr_stable, raw_tx_done, raw_rx_done;
    wire [39:0] raw_rxdata;
    wire [1:0]  raw_cplllock, raw_gtpowergood, raw_rxcdrlock;
    wire [1:0]  raw_rxpmaresetdone, raw_txpmaresetdone, raw_txprgdivresetdone;
    wire [1:0]  raw_rxprbserr, raw_rxprbslocked;
    wire [5:0]  raw_rxbufstatus;
    wire [3:0]  raw_txbufstatus;

    // Fake master: 1111100000 at 2.5 Gb/s = 250 MHz, on both lanes (default off = zeros)
    wire       fake_master;
    reg [39:0] raw_txdata = 40'd0;
    sync_bits #(.W (1)) u_s_fake (.clk (raw_tx_usrclk2), .d (vio_fake_master), .q (fake_master));
    always @(posedge raw_tx_usrclk2)
        raw_txdata <= fake_master ? {4{10'b1111100000}} : 40'd0;

    gty_raw u_gty_raw (
        // user clocking: hold each BUFG_GT in reset until that direction's PMA reset is done
        .gtwiz_userclk_tx_reset_in          (~&raw_txpmaresetdone),
        .gtwiz_userclk_tx_srcclk_out        (),
        .gtwiz_userclk_tx_usrclk_out        (),
        .gtwiz_userclk_tx_usrclk2_out       (raw_tx_usrclk2),
        .gtwiz_userclk_tx_active_out        (raw_tx_active),
        .gtwiz_userclk_rx_reset_in          (~&raw_rxpmaresetdone),
        .gtwiz_userclk_rx_srcclk_out        (),
        .gtwiz_userclk_rx_usrclk_out        (),
        .gtwiz_userclk_rx_usrclk2_out       (raw_rx_usrclk2),
        .gtwiz_userclk_rx_active_out        (raw_rx_active),

        // reset controller (it synchronizes these inputs internally)
        .gtwiz_reset_clk_freerun_in         (clk_freerun),
        .gtwiz_reset_all_in                 (por | vio_raw_reset_all | ~pl_resetn0),
        .gtwiz_reset_tx_pll_and_datapath_in (1'b0),
        .gtwiz_reset_tx_datapath_in         (1'b0),
        .gtwiz_reset_rx_pll_and_datapath_in (1'b0),
        .gtwiz_reset_rx_datapath_in         (vio_raw_reset_rx),
        .gtwiz_reset_rx_cdr_stable_out      (raw_cdr_stable),
        .gtwiz_reset_tx_done_out            (raw_tx_done),
        .gtwiz_reset_rx_done_out            (raw_rx_done),

        // data: TX of ch1/ch2 carries QSFP lanes 3/2 to the master, which ignores them
        .gtwiz_userdata_tx_in               (raw_txdata),
        .gtwiz_userdata_rx_out              (raw_rxdata),

        // CPLL reference and the CPLL calibration DRP clock (= free-run clock, as configured)
        .gtrefclk0_in                       ({2{refclk}}),
        .drpclk_in                          ({2{clk_freerun}}),
        .cplllock_out                       (raw_cplllock),

        // serial pins
        .gtyrxn_in                          (raw_gtyrxn_in),
        .gtyrxp_in                          (raw_gtyrxp_in),
        .gtytxn_out                         (raw_gtytxn_out),
        .gtytxp_out                         (raw_gtytxp_out),

        // controls (asynchronous in the GT)
        .loopback_in                        (vio_raw_loopback),
        .rxcdrhold_in                       (vio_raw_rxcdrhold),
        .rxpolarity_in                      (2'b00),
        .rxprbscntreset_in                  (2'b00),
        .rxprbssel_in                       (8'd0),
        .txpolarity_in                      (2'b00),
        .txprbsforceerr_in                  (2'b00),
        .txprbssel_in                       (8'd0),

        // status
        .gtpowergood_out                    (raw_gtpowergood),
        .rxbufstatus_out                    (raw_rxbufstatus),
        .rxcdrlock_out                      (raw_rxcdrlock),
        .rxpmaresetdone_out                 (raw_rxpmaresetdone),
        .rxprbserr_out                      (raw_rxprbserr),
        .rxprbslocked_out                   (raw_rxprbslocked),
        .txbufstatus_out                    (raw_txbufstatus),
        .txpmaresetdone_out                 (raw_txpmaresetdone),
        .txprgdivresetdone_out              (raw_txprgdivresetdone)
    );

    // ---------------------------------------------------------------------------------------------
    // TI clocks from the clock lane: MMCM 125 x 8 = 1000 MHz VCO, / 4 = 250 MHz, then two
    // BUFGCE_DIVs exactly as JLab's system_top.sv (CLK250 /1 to match CLK625's buffer delay;
    // CLK625 /4 with CLR = tcsout[16], the TI's divided-clock reset)
    // ---------------------------------------------------------------------------------------------
    wire        mmcm_clkfb, mmcm_clk250, mmcm_locked;
    wire        clk250, clk625;
    wire [16:1] tcsout, genoutp;

    // CLKOUT1 = 125 MHz for GTGREFCLK, with dynamic fine phase shift. CLKOUT0 (clk250) does not move.
    wire        mmcm_clk125, gtgrefclk;
    wire        psen, psincdec, psdone, ps_moving;
    wire [15:0] ps_pos;
    wire        mmcm_locked_pl;      // mmcm_locked in pl_clk0

    MMCME4_ADV #(
        .CLKIN1_PERIOD        (8.000),
        .DIVCLK_DIVIDE        (1),
        .CLKFBOUT_MULT_F      (8.000),
        .CLKOUT0_DIVIDE_F     (4.000),
        .CLKOUT1_DIVIDE       (8),
        .CLKOUT1_USE_FINE_PS  ("TRUE")
    ) u_mmcm (
        .CLKIN1   (raw_rx_usrclk2),
        .CLKIN2   (1'b0),
        .CLKINSEL (1'b1),
        .CLKFBIN  (mmcm_clkfb),
        .CLKFBOUT (mmcm_clkfb),
        .CLKFBOUTB(),
        .CLKOUT0  (mmcm_clk250),
        .CLKOUT0B (),
        .CLKOUT1  (mmcm_clk125),
        .CLKOUT1B (), .CLKOUT2 (), .CLKOUT2B (), .CLKOUT3 (), .CLKOUT3B (),
        .CLKOUT4  (), .CLKOUT5 (), .CLKOUT6 (),
        .PSCLK    (pl_clk0),
        .PSEN     (psen),
        .PSINCDEC (psincdec),
        .PSDONE   (psdone),
        .CDDCREQ  (1'b0), .CDDCDONE (),
        .DADDR    (7'd0), .DCLK (1'b0), .DEN (1'b0), .DI (16'd0), .DWE (1'b0), .DO (), .DRDY (),
        .CLKFBSTOPPED (), .CLKINSTOPPED (),
        .LOCKED   (mmcm_locked),
        .PWRDWN   (1'b0),
        .RST      (~raw_rx_active | vio_mmcm_reset)
    );

    BUFG u_gtgref_buf (.I (mmcm_clk125), .O (gtgrefclk));

    sync_bits #(.W (1)) u_s_lock (.clk (pl_clk0), .d (mmcm_locked), .q (mmcm_locked_pl));

    mmcm_ps #(.W (16)) u_mmcm_ps (
        .clk      (pl_clk0),
        .locked   (mmcm_locked_pl),
        .target   (vio_ps_target),
        .pos      (ps_pos),
        .moving   (ps_moving),
        .psen     (psen),
        .psincdec (psincdec),
        .psdone   (psdone)
    );

    // gty_ti_tx reset: until the MMCM has been locked for ~1 ms, again whenever it loses lock, or VIO
    wire        tx_hold_fr;          // request, clk_freerun domain
    reg  [15:0] tx_rst_cnt = 16'd0;
    reg         tx_rst     = 1'b1;
    sync_bits #(.W (1)) u_s_txhold (.clk (clk_freerun), .d (~mmcm_locked | vio_tx_reset), .q (tx_hold_fr));
    always @(posedge clk_freerun) begin
        if (tx_hold_fr | por)
            tx_rst_cnt <= 16'd0;
        else if (!tx_rst_cnt[15])
            tx_rst_cnt <= tx_rst_cnt + 16'd1;
        tx_rst <= ~tx_rst_cnt[15];
    end

    BUFGCE_DIV #(.BUFGCE_DIVIDE (1)) u_clk250_buf (
        .I (mmcm_clk250), .CE (1'b1), .CLR (1'b0),       .O (clk250));
    BUFGCE_DIV #(.BUFGCE_DIVIDE (4)) u_clk625_buf (
        .I (mmcm_clk250), .CE (1'b1), .CLR (tcsout[16]), .O (clk625));

    // ---------------------------------------------------------------------------------------------
    // SYNC lane receiver (replaces JLab's LVDS IBUFDS + ClkEdgeAvoid)
    // ---------------------------------------------------------------------------------------------
    wire        sync_bit, sync_ready;
    wire [19:0] sync_status;
    wire        ti_sync_align;       // TI reset register bit 11, pl_clk0 domain

    reg vio_sync_align_d = 1'b0;
    always @(posedge pl_clk0) vio_sync_align_d <= vio_sync_align;
    wire sync_align_req = ti_sync_align | (vio_sync_align & ~vio_sync_align_d);

    sync_sampler u_sync (
        .rx_clk    (raw_rx_usrclk2),
        .rx_rst    (~raw_rx_done),
        .rx_data   (raw_rxdata[39:20]),
        .reg_clk   (pl_clk0),
        .align_req (sync_align_req),
        .clk250    (clk250),
        .rst250    (~mmcm_locked),
        .sync_bit  (sync_bit),
        .ready     (sync_ready),
        .status    (sync_status)
    );

    // ---------------------------------------------------------------------------------------------
    // TI node (JLab TInode via tinode_wrapper; sources in the private rfsoc_tinode repo)
    // ---------------------------------------------------------------------------------------------
    wire        ti_clkrcvd, ti_txuclk;
    wire [7:0]  ti_txstat;           // {pwrgood, active, prgdivdone, pmadone, bberr, bbdone, txdone, cplllock}
    wire [31:0] ti_rxmon;            // bit map in TrgMGT1L.vhd

    // PRBS controls into their user clock domains (quasi-static)
    wire [3:0]  txprbssel, rxprbssel;
    wire        txfe, rx_cnt_clr;
    reg         txfe_d = 1'b0, txprbsferr = 1'b0;
    sync_bits #(.W (4)) u_s_txprbs (.clk (ti_txuclk),  .d (vio_txprbssel),      .q (txprbssel));
    sync_bits #(.W (1)) u_s_txfe   (.clk (ti_txuclk),  .d (vio_txprbsforceerr), .q (txfe));
    sync_bits #(.W (4)) u_s_rxprbs (.clk (ti_clkrcvd), .d (vio_rxprbssel),      .q (rxprbssel));
    sync_bits #(.W (1)) u_s_cntclr (.clk (ti_clkrcvd), .d (vio_cnt_clr),        .q (rx_cnt_clr));
    always @(posedge ti_txuclk) begin
        txfe_d     <= txfe;
        txprbsferr <= txfe & ~txfe_d;
    end
    wire [63:0] c2h_tdata;
    wire [7:0]  c2h_tkeep;
    wire        c2h_tvalid, c2h_tlast;
    wire        c2h_tready = ~vio_c2h_hold;
    wire [8:1]  ti_swm;              // driven inside TInode (SWM(8:7)); unused here

    tinode_wrapper u_ti (
        // trigger MGT (gty_ti inside TrgMGT1L)
        .TICLK            (refclk),
        .TI1RX_P          (gtyrxp_in[1]),   // ch3 RX: trigger lane
        .TI1RX_N          (gtyrxn_in[1]),
        .TI1TX_P          (gtytxp_out[0]),  // ch0 TX: status to the master
        .TI1TX_N          (gtytxn_out[0]),
        .TI1FMRX_P        (gtyrxp_in[0]),   // ch0 RX: lane 4, unused
        .TI1FMRX_N        (gtyrxn_in[0]),
        .TI1FMTX_P        (gtytxp_out[1]),  // ch3 TX: lane 4, idle
        .TI1FMTX_N        (gtytxn_out[1]),
        .CLKRCVD          (ti_clkrcvd),
        // status TX on CPLL / GTGREFCLK, monitors
        .TxGRefClk        (gtgrefclk),
        .TxRst            (tx_rst),
        .TxPrbsSel        (txprbssel),
        .TxPrbsFErr       (txprbsferr),
        .StTxUClk         (ti_txuclk),
        .TxStat           (ti_txstat),
        .RxPrbsSel        (rxprbssel),
        .RxPrbsCRst       (rx_cnt_clr),
        .RxMon            (ti_rxmon),
        // SYNC lane from sync_sampler
        .TI1SYNC_BIT      (sync_bit),
        .TI1SYNC_RDY      (sync_ready),
        .TI1SYNC_STAT     (sync_status),
        .TI1SYNC_ALIGN    (ti_sync_align),
        // TI logic clocks
        .CLK250           (clk250),
        .CLK625           (clk625),
        .CLKPrg           (clk_freerun),
        // decoded trigger / resets, and front-panel-equivalent inputs
        .GENOUTP          (genoutp),        // [2] = readout trigger
        .TCSOUT           (tcsout),         // [3] = SyncReset, [16] = CLK625 reset
        .GENINP           (16'd0),          // [1] = BUSY: none yet
        .SWM              (ti_swm),
        .LMK_locked       (mmcm_locked),    // our MMCM plays the LMK's role
        // interrupts: unused (software polls)
        .axi_aresetn      (axi_aresetn),
        .usr_irq_req      (),
        .usr_irq_ack      (),
        .msi_enable       (),
        // register interface
        .CLKReg           (pl_clk0),
        .m_axil_awaddr    (ti_awaddr),
        .m_axil_awprot    (ti_awprot),
        .m_axil_awvalid   (ti_awvalid),
        .m_axil_awready   (ti_awready),
        .m_axil_wdata     (ti_wdata),
        .m_axil_wstrb     (ti_wstrb),
        .m_axil_wvalid    (ti_wvalid),
        .m_axil_wready    (ti_wready),
        .m_axil_araddr    (ti_araddr),
        .m_axil_arprot    (ti_arprot),
        .m_axil_arvalid   (ti_arvalid),
        .m_axil_arready   (ti_arready),
        .m_axil_rdata     (ti_rdata),
        .m_axil_rresp     (ti_rresp),
        .m_axil_rvalid    (ti_rvalid),
        .m_axil_rready    (ti_rready),
        .m_axil_bresp     (ti_bresp),
        .m_axil_bvalid    (ti_bvalid),
        .m_axil_bready    (ti_bready),
        // block data stream (CLKReg domain): to the ILA only, for now
        .s_axis_c2h_tdata (c2h_tdata),
        .s_axis_c2h_tlast (c2h_tlast),
        .s_axis_c2h_tvalid(c2h_tvalid),
        .s_axis_c2h_tready(c2h_tready),
        .s_axis_c2h_tkeep (c2h_tkeep),
        .m_axis_h2c_tdata (64'd0),
        .m_axis_h2c_tlast (1'b0),
        .m_axis_h2c_tvalid(1'b0),
        .m_axis_h2c_tready(),
        .m_axis_h2c_tkeep (8'd0)
    );

    // ---------------------------------------------------------------------------------------------
    // Frequency counters: counts per 1 s gate of pl_clk0 (125,000,000 cycles) = Hz
    // ---------------------------------------------------------------------------------------------
    wire [31:0] f_refclk, f_rawrx, f_clk250, f_clkrcvd, f_gtgref, f_txusr;

    freq_counter #(.GATE (125000000)) u_f_refclk  (.ref_clk (pl_clk0), .meas_clk (refclk_fabric),  .freq (f_refclk));
    freq_counter #(.GATE (125000000)) u_f_rawrx   (.ref_clk (pl_clk0), .meas_clk (raw_rx_usrclk2), .freq (f_rawrx));
    freq_counter #(.GATE (125000000)) u_f_clk250  (.ref_clk (pl_clk0), .meas_clk (clk250),         .freq (f_clk250));
    freq_counter #(.GATE (125000000)) u_f_clkrcvd (.ref_clk (pl_clk0), .meas_clk (ti_clkrcvd),     .freq (f_clkrcvd));

    freq_counter #(.GATE (125000000)) u_f_gtgref  (.ref_clk (pl_clk0), .meas_clk (gtgrefclk),      .freq (f_gtgref));
    freq_counter #(.GATE (125000000)) u_f_txusr   (.ref_clk (pl_clk0), .meas_clk (ti_txuclk),      .freq (f_txusr));

    // ---------------------------------------------------------------------------------------------
    // Trigger RX monitor counters (ti_clkrcvd domain). With the loopback plug this RX sees our own
    // status TX. err_8b10b: words with a disparity or not-in-table error (meaningless during PRBS);
    // err_prbs: cycles with RXPRBSERR; rx_status: words without K characters (status words).
    // Clear (vio_cnt_clr 1 -> 0) after any reset or mode change.
    // ---------------------------------------------------------------------------------------------
    reg  [31:0] c_8b10b = 32'd0, c_prbs = 32'd0, c_status = 32'd0;
    always @(posedge ti_clkrcvd) begin
        if (rx_cnt_clr) begin
            c_8b10b  <= 32'd0;
            c_prbs   <= 32'd0;
            c_status <= 32'd0;
        end else begin
            if (|ti_rxmon[21:18])      c_8b10b  <= c_8b10b  + 32'd1;
            if (ti_rxmon[24])          c_prbs   <= c_prbs   + 32'd1;
            if (ti_rxmon[17:16] == 0)  c_status <= c_status + 32'd1;
        end
    end
    wire [31:0] err_8b10b, err_prbs, rx_status;
    xpm_cdc_gray #(.DEST_SYNC_FF (4), .REG_OUTPUT (1), .WIDTH (32)) u_c_8b10b (
        .src_clk (ti_clkrcvd), .src_in_bin (c_8b10b),  .dest_clk (pl_clk0), .dest_out_bin (err_8b10b));
    xpm_cdc_gray #(.DEST_SYNC_FF (4), .REG_OUTPUT (1), .WIDTH (32)) u_c_prbs (
        .src_clk (ti_clkrcvd), .src_in_bin (c_prbs),   .dest_clk (pl_clk0), .dest_out_bin (err_prbs));
    xpm_cdc_gray #(.DEST_SYNC_FF (4), .REG_OUTPUT (1), .WIDTH (32)) u_c_status (
        .src_clk (ti_clkrcvd), .src_in_bin (c_status), .dest_clk (pl_clk0), .dest_out_bin (rx_status));

    // ---------------------------------------------------------------------------------------------
    // Status into pl_clk0 (quasi-static; for the VIO only)
    // ---------------------------------------------------------------------------------------------
    wire [1:0]  s_qsfp;       // {intl, modprsl} (both active low)
    wire [6:0]  s_clk;        // {mmcm_locked, raw_rx_active, raw_tx_active, raw_cdr_stable,
                              //  raw_rx_done, raw_tx_done, raw_cplllock both}
    wire [5:0]  s_raw_pg;     // {raw_gtpowergood[1:0], raw_rxpmaresetdone[1:0], raw_txpmaresetdone[1:0]}
    wire [5:0]  s_raw_rxbuf;  // raw_rxbufstatus: [2:0] slice 0 (clock), [5:3] slice 1 (SYNC)
    wire [19:0] s_sync;       // sync_sampler status (see sync_sampler.v)
    wire        s_sync_rdy;
    wire [15:0] s_genoutp, s_tcsout;

    sync_bits #(.W (2))  u_s_qsfp  (.clk (pl_clk0), .d ({qsfp_intl, qsfp_modprsl}), .q (s_qsfp));
    sync_bits #(.W (7))  u_s_clk   (.clk (pl_clk0),
        .d ({mmcm_locked, raw_rx_active, raw_tx_active, raw_cdr_stable, raw_rx_done, raw_tx_done,
             &raw_cplllock}), .q (s_clk));
    sync_bits #(.W (6))  u_s_pg    (.clk (pl_clk0),
        .d ({raw_gtpowergood, raw_rxpmaresetdone, raw_txpmaresetdone}), .q (s_raw_pg));
    sync_bits #(.W (6))  u_s_rxbuf (.clk (pl_clk0), .d (raw_rxbufstatus), .q (s_raw_rxbuf));
    sync_bits #(.W (21)) u_s_sync  (.clk (pl_clk0), .d ({sync_ready, sync_status}),
                                    .q ({s_sync_rdy, s_sync}));
    wire [8:0]  s_tx;         // {ps_moving, pwrgood, active, prgdivdone, pmadone, bberr, bbdone, txdone, cplllock}
    wire [6:0]  s_rx;         // {bberr, bbdone, qpll0lock, rxdone, cdrlock, aligned, prbslocked}
    wire [7:0]  s_txstat;     // ti_txstat
    reg         cpll_d = 1'b0;
    reg  [15:0] tx_unlocks = 16'd0;   // CPLL lock losses since vio_cnt_clr
    sync_bits #(.W (8))  u_s_tx    (.clk (pl_clk0), .d (ti_txstat), .q (s_txstat));
    sync_bits #(.W (7))  u_s_rx    (.clk (pl_clk0), .d (ti_rxmon[31:25]), .q (s_rx));
    assign s_tx = {ps_moving, s_txstat};
    always @(posedge pl_clk0) begin
        cpll_d <= s_txstat[0];
        if (vio_cnt_clr)
            tx_unlocks <= 16'd0;
        else if (cpll_d & ~s_txstat[0])
            tx_unlocks <= tx_unlocks + 16'd1;
    end
    sync_bits #(.W (32)) u_s_ti    (.clk (pl_clk0), .d ({genoutp, tcsout}), .q ({s_genoutp, s_tcsout}));

    // ---------------------------------------------------------------------------------------------
    // Debug cores (create with the IP Tcl in the notes, then make export)
    // ---------------------------------------------------------------------------------------------
    vio_ti u_vio (
        .clk        (pl_clk0),
        .probe_in0  (s_qsfp),
        .probe_in1  (s_clk),
        .probe_in2  (s_raw_pg),
        .probe_in3  (s_raw_rxbuf),
        .probe_in4  (s_sync),
        .probe_in5  (s_sync_rdy),
        .probe_in6  (f_refclk),
        .probe_in7  (f_rawrx),
        .probe_in8  (f_clk250),
        .probe_in9  (f_clkrcvd),
        .probe_in10 (s_genoutp),
        .probe_in11 (s_tcsout),
        .probe_in12 (s_tx),               // good = 0x0F7 (bberr 0, not moving)
        .probe_in13 (s_rx),               // good = 0x3E, 0x3F with PRBS locked
        .probe_in14 (f_gtgref),
        .probe_in15 (f_txusr),
        .probe_in16 (err_8b10b),
        .probe_in17 (err_prbs),
        .probe_in18 (rx_status),
        .probe_in19 (ps_pos),
        .probe_in20 (tx_unlocks),
        .probe_out0 (vio_raw_reset_all),
        .probe_out1 (vio_raw_reset_rx),
        .probe_out2 (vio_raw_rxcdrhold),
        .probe_out3 (vio_mmcm_reset),
        .probe_out4 (vio_c2h_hold),
        .probe_out5 (vio_sync_align),
        .probe_out6 (vio_raw_loopback),
        .probe_out7 (vio_tx_reset),
        .probe_out8 (vio_fake_master),
        .probe_out9 (vio_txprbssel),
        .probe_out10 (vio_txprbsforceerr),
        .probe_out11 (vio_rxprbssel),
        .probe_out12 (vio_cnt_clr),
        .probe_out13 (vio_ps_target)
    );

    // SYNC and clock lanes as received (same view as the stage 2 captures)
    ila_sync u_ila_sync (
        .clk    (raw_rx_usrclk2),
        .probe0 (raw_rxdata[19:0]),       // slice 0: clock lane
        .probe1 (raw_rxdata[39:20]),      // slice 1: SYNC lane
        .probe2 (raw_rxbufstatus[5:3])    // slice 1 elastic buffer status
    );

    // TI outputs on the TI clock
    ila_ti u_ila_ti (
        .clk    (clk250),
        .probe0 (genoutp),                // [2] readout trigger
        .probe1 (tcsout),                 // [3] SyncReset
        .probe2 ({sync_ready, sync_bit})
    );

    // Trigger RX words as received (from the master, or our own status TX through the plug)
    ila_rxm u_ila_rxm (
        .clk    (ti_clkrcvd),
        .probe0 (ti_rxmon[15:0]),
        .probe1 (ti_rxmon[26:16])         // {aligned, prbslocked, prbserr, comma, nit, disp, K}
    );

    // TI block data stream
    ila_c2h u_ila_c2h (
        .clk    (pl_clk0),
        .probe0 (c2h_tdata),
        .probe1 ({c2h_tvalid, c2h_tready, c2h_tlast})
    );

endmodule


// -------------------------------------------------------------------------------------------------
// Frequency counter: meas_clk cycles per GATE cycles of ref_clk (Gray-code crossing)
// -------------------------------------------------------------------------------------------------
module freq_counter #(
    parameter integer GATE = 125000000
) (
    input  wire        ref_clk,
    input  wire        meas_clk,
    output reg  [31:0] freq = 32'd0
);
    reg  [31:0] meas_cnt = 32'd0;
    always @(posedge meas_clk)
        meas_cnt <= meas_cnt + 32'd1;

    wire [31:0] meas_sync;
    xpm_cdc_gray #(
        .DEST_SYNC_FF (4),
        .REG_OUTPUT   (1),
        .WIDTH        (32)
    ) u_cdc (
        .src_clk      (meas_clk),
        .src_in_bin   (meas_cnt),
        .dest_clk     (ref_clk),
        .dest_out_bin (meas_sync)
    );

    reg [31:0] gate = 32'd0;
    reg [31:0] last = 32'd0;
    always @(posedge ref_clk) begin
        if (gate == GATE - 1) begin
            gate <= 32'd0;
            freq <= meas_sync - last;
            last <= meas_sync;
        end else begin
            gate <= gate + 32'd1;
        end
    end
endmodule


// -------------------------------------------------------------------------------------------------
// Bit-wise synchronizer for asynchronous or quasi-static status bits
// -------------------------------------------------------------------------------------------------
module sync_bits #(
    parameter integer W = 1
) (
    input  wire         clk,
    input  wire [W-1:0] d,
    output wire [W-1:0] q
);
    xpm_cdc_array_single #(
        .DEST_SYNC_FF  (4),
        .SRC_INPUT_REG (0),
        .WIDTH         (W)
    ) u_sync (
        .src_clk  (1'b0),
        .src_in   (d),
        .dest_clk (clk),
        .dest_out (q)
    );
endmodule

`timescale 1ns / 1ps
// -----------------------------------------------------------------------------
// sync_sampler: TI SYNC-lane receiver for the RFSoC4x2.
//
// Replaces JLab's IBUFDS + ClkEdgeAvoid (IDELAYE3) front end in TCSsyncNode.
// On the RFSoC4x2 the SYNC fiber lane reaches only a GTY (gty_raw slice 1,
// ch2 RX), which oversamples the 250 Mb/s Manchester line at 2.5 Gb/s:
// 20 samples per 125 MHz word = two 4 ns bit cells of 10 samples, bit 0 first.
//
// What it does (the same contract as ClkEdgeAvoid):
//   * finds the rising edge of the idle pattern (idle = Manchester '1's,
//     a 250 MHz square wave) and samples once per 4 ns cell in the middle
//     of the half that is HIGH during idle, so idle reads '1' (this also does
//     ClkEdgeAvoid's SigInvert job);
//   * delivers one bit per clk250 cycle, for JLab's SyncDecode;
//   * reports ready.
// Differences from JLab, because the GTY clock is not locked to the master
// (see notes): the phase keeps being tracked while the line is idle, and the
// lock is re-acquired after the line comes back from a static stretch with
// the edge somewhere else.
//
// Phase tracking (rx_clk domain, cell A of each word only):
//   A cell is "idle" if it has exactly one rising and one falling edge.
//   Its rising-edge position e is compared with the locked position e_lock
//   (circular difference d, 0..9): on (d=0), late (d=1,2), early (d=8,9),
//   far (d=3..7). Over a window of WIN idle cells:
//     far   > WIN/2 -> lost: restart acquisition at the current e
//     early > WIN/2 -> e_lock - 1
//     late  > WIN/2 -> e_lock + 1
//     on   >= WIN/2 -> locked (ready)
//   Non-idle cells (SYNC frames, static levels) are ignored, and e_lock only
//   changes on an idle cell, so the sample point never moves inside a frame.
//   Sample point s = e_lock + 2 (mod 10).
//
// Mute guard: after MUTE_BAD words without an on-phase idle cell (a static
// stretch: the master resets itself after SyncReset/Download), the output is
// forced to idle '1' until MUTE_GOOD words of on-phase idle return. The
// receiver's recovery from such a stretch produces junk that can look like
// a valid frame (stage-2 captures contain a false code D = Reset there).
// A real frame follows idle and has at most ~6 off-phase words, so it is
// never muted.
//
// Clock crossing: a free-running async FIFO (2 bits per 125 MHz word in,
// 2 bits per two clk250 cycles out). Both clocks come from the master, so
// it neither fills nor drains. If it ever does: on full the write side drops
// pairs; on empty the read side stops and restarts at half full. Both are
// counted in status.
// The crossing latency is fixed only until the next reset (±1 clk250).
//
// Not ready, or FIFO not running: sync_bit = 1 (idle), so SyncDecode
// (which needs 1111 0 cccc 1111) cannot see a false frame.
// -----------------------------------------------------------------------------
module sync_sampler #(
    parameter integer WIN        = 256,  // idle cells per tracking window (<= 511)
    parameter integer FIFO_DEPTH = 16,   // async FIFO depth (2-bit entries), power of 2, >= 16
    parameter integer MUTE_BAD   = 16,   // words without on-phase idle before muting (< 64)
    parameter integer MUTE_GOOD  = 64    // on-phase idle words before unmuting (< 128)
) (
    // gty_raw slice 1 RX (SYNC lane)
    input  wire        rx_clk,     // RX user clock, 125 MHz
    input  wire        rx_rst,     // high = hold in reset (e.g. ~rx_done); any clock domain
    input  wire [19:0] rx_data,    // raw samples, bit 0 = earliest

    // TI register clock: re-acquire request (TI reset register bit 11, VmeRst(11))
    input  wire        reg_clk,
    input  wire        align_req,  // reg_clk domain pulse

    // TI core 250 MHz clock domain
    input  wire        clk250,
    input  wire        rst250,     // high = hold in reset; any clock domain
    output reg         sync_bit,   // one SYNC bit per clk250 cycle, idle = 1
    output wire        ready,      // phase locked and FIFO running
    output wire [19:0] status      // quasi-static; see the assign at the end
);

    // =========================================================================
    // rx_clk domain
    // =========================================================================
    wire rx_rst_s;
    xpm_cdc_async_rst #(.DEST_SYNC_FF(4), .RST_ACTIVE_HIGH(1)) u_rx_rst (
        .src_arst(rx_rst), .dest_clk(rx_clk), .dest_arst(rx_rst_s));

    wire align_rx;
    xpm_cdc_pulse #(.DEST_SYNC_FF(4), .REG_OUTPUT(1), .RST_USED(0)) u_align (
        .src_clk(reg_clk), .src_pulse(align_req), .src_rst(1'b0),
        .dest_clk(rx_clk), .dest_pulse(align_rx), .dest_rst(1'b0));

    // ---- stage 0: register the word, keep the last sample of the previous one
    reg [19:0] d0;
    reg        prev19;
    always @(posedge rx_clk) begin
        d0     <= rx_data;
        prev19 <= d0[19];
    end

    // ---- edge analysis of cell A (samples d0[9:0], preceded by prev19)
    wire [10:0] ca   = {d0[9:0], prev19};        // ca[0] = sample before the cell
    wire [9:0]  rise = ca[10:1] & ~ca[9:0];      // rise[k]: 0 -> 1 at sample k
    wire [9:0]  fall = ~ca[10:1] & ca[9:0];

    function [3:0] popcnt10(input [9:0] v);
        integer i;
        begin
            popcnt10 = 4'd0;
            for (i = 0; i < 10; i = i + 1) popcnt10 = popcnt10 + {3'd0, v[i]};
        end
    endfunction

    function [3:0] first_one10(input [9:0] v);
        integer i;
        begin
            first_one10 = 4'd0;
            for (i = 9; i >= 0; i = i - 1) if (v[i]) first_one10 = i[3:0];
        end
    endfunction

    // ---- stage 1: per-word results
    reg       idle1;
    reg [3:0] e1;
    reg [1:0] pair1;   // {cell B sample, cell A sample}, cell A first in time
    reg [3:0] s;       // sample point 0..9
    always @(posedge rx_clk) begin
        idle1 <= (popcnt10(rise) == 4'd1) && (popcnt10(fall) == 4'd1);
        e1    <= first_one10(rise);
        pair1 <= {d0[5'd10 + {1'b0, s}], d0[{1'b0, s}]};
    end

    // ---- stage 2: phase tracker
    localparam integer CW   = 9;                 // counter width (WIN <= 511)
    localparam [31:0]   HALF_I = WIN / 2;
    localparam [31:0]   LAST_I = WIN - 1;
    localparam [CW-1:0] HALF = HALF_I[CW-1:0];
    localparam [CW-1:0] LAST = LAST_I[CW-1:0];

    reg          locked;      // phase locked (rx domain)
    reg          have_cand;   // e_lock holds a candidate
    reg [3:0]    e_lock;
    reg [CW-1:0] n_win, c_on, c_early, c_late, c_far;
    reg [4:0]    reacq_cnt;   // number of (re)acquisitions, saturating

    // circular difference e1 - e_lock, 0..9
    wire [4:0] d_raw = {1'b0, e1} + 5'd10 - {1'b0, e_lock};
    wire [3:0] d     = (d_raw >= 5'd10) ? d_raw[3:0] - 4'd10 : d_raw[3:0];
    wire is_on    = (d == 4'd0);
    wire is_late  = (d == 4'd1) || (d == 4'd2);
    wire is_early = (d == 4'd8) || (d == 4'd9);
    wire is_far   = !(is_on || is_late || is_early);

    function [3:0] inc10(input [3:0] v); inc10 = (v == 4'd9) ? 4'd0 : v + 4'd1; endfunction
    function [3:0] dec10(input [3:0] v); dec10 = (v == 4'd0) ? 4'd9 : v - 4'd1; endfunction

    task clear_counts;
        begin
            n_win <= 0; c_on <= 0; c_early <= 0; c_late <= 0; c_far <= 0;
        end
    endtask

    always @(posedge rx_clk) begin
        if (rx_rst_s || align_rx) begin
            locked    <= 1'b0;
            have_cand <= 1'b0;
            e_lock    <= 4'd0;
            clear_counts;
            if (align_rx && reacq_cnt != 5'h1F) reacq_cnt <= reacq_cnt + 5'd1;
            if (rx_rst_s) reacq_cnt <= 5'd0;
        end else if (idle1) begin
            if (!have_cand) begin
                // first idle cell: take its edge as the candidate
                have_cand <= 1'b1;
                e_lock    <= e1;
                clear_counts;
            end else if (n_win == LAST) begin
                // end of window: decide (this cell is not counted)
                clear_counts;
                if (c_far > HALF) begin
                    locked <= 1'b0;
                    e_lock <= e1;
                    if (reacq_cnt != 5'h1F) reacq_cnt <= reacq_cnt + 5'd1;
                end else if (c_early > HALF) begin
                    e_lock <= dec10(e_lock);
                end else if (c_late > HALF) begin
                    e_lock <= inc10(e_lock);
                end else if (c_on >= HALF) begin
                    locked <= 1'b1;
                end
            end else begin
                n_win   <= n_win + 1'b1;
                c_on    <= c_on    + {{(CW-1){1'b0}}, is_on};
                c_late  <= c_late  + {{(CW-1){1'b0}}, is_late};
                c_early <= c_early + {{(CW-1){1'b0}}, is_early};
                c_far   <= c_far   + {{(CW-1){1'b0}}, is_far};
            end
        end
    end

    // sample point: middle of the high half of idle
    always @(posedge rx_clk) begin
        s <= (e_lock >= 4'd8) ? e_lock - 4'd8 : e_lock + 4'd2;
    end

    // ---- mute guard
    reg [5:0] bad_run;
    reg [6:0] good_run;
    reg       mute;
    reg [1:0] pair2;
    wire on_phase = idle1 && have_cand && !is_far;
    localparam [31:0] GOOD_LAST_I = MUTE_GOOD - 1;
    localparam [31:0] BAD_LAST_I  = MUTE_BAD - 1;
    localparam [6:0]  GOOD_LAST = GOOD_LAST_I[6:0];
    localparam [5:0]  BAD_LAST  = BAD_LAST_I[5:0];
    always @(posedge rx_clk) begin
        if (rx_rst_s || align_rx) begin
            bad_run <= 6'd0; good_run <= 7'd0; mute <= 1'b1;
        end else if (on_phase) begin
            bad_run <= 6'd0;
            if (good_run != 7'h7F) good_run <= good_run + 7'd1;
            if (good_run == GOOD_LAST) mute <= 1'b0;
        end else begin
            good_run <= 7'd0;
            if (bad_run != 6'h3F) bad_run <= bad_run + 6'd1;
            if (bad_run == BAD_LAST) mute <= 1'b1;
        end
        pair2 <= mute ? 2'b11 : pair1;
    end

    // ---- into the FIFO: one 2-bit pair per word
    wire wr_rst_busy, full;
    reg  fifo_rst;  // rx_clk domain, as xpm_fifo_async requires
    reg [1:0] ovf_cnt;  // pairs dropped because the FIFO was full, saturating
    always @(posedge rx_clk) begin
        fifo_rst <= rx_rst_s;
        if (rx_rst_s) ovf_cnt <= 2'd0;
        else if (full && !wr_rst_busy && ovf_cnt != 2'd3) ovf_cnt <= ovf_cnt + 2'd1;
    end

    // =========================================================================
    // async FIFO rx_clk -> clk250
    // =========================================================================
    localparam integer CNTW = $clog2(FIFO_DEPTH) + 1;
    wire [1:0]      dout;
    wire            empty, rd_rst_busy;
    wire [CNTW-1:0] rd_count;
    reg             rd_en;

    xpm_fifo_async #(
        .FIFO_MEMORY_TYPE    ("distributed"),
        .FIFO_WRITE_DEPTH    (FIFO_DEPTH),
        .WRITE_DATA_WIDTH    (2),
        .READ_DATA_WIDTH     (2),
        .READ_MODE           ("fwft"),
        .FIFO_READ_LATENCY   (0),
        .RD_DATA_COUNT_WIDTH (CNTW),
        .USE_ADV_FEATURES    ("0400"),    // rd_data_count only
        .CDC_SYNC_STAGES     (2),
        .RELATED_CLOCKS      (0)
    ) u_fifo (
        .rst           (fifo_rst),
        .wr_clk        (rx_clk),
        .wr_en         (!wr_rst_busy && !full && !fifo_rst),
        .din           (pair2),
        .full          (full),
        .wr_rst_busy   (wr_rst_busy),
        .rd_clk        (clk250),
        .rd_en         (rd_en),
        .dout          (dout),
        .empty         (empty),
        .rd_data_count (rd_count),
        .rd_rst_busy   (rd_rst_busy),
        .sleep(1'b0), .injectsbiterr(1'b0), .injectdbiterr(1'b0),
        .overflow(), .prog_full(), .wr_data_count(), .almost_full(), .wr_ack(),
        .underflow(), .prog_empty(), .almost_empty(), .data_valid(),
        .sbiterr(), .dbiterr()
    );

    // =========================================================================
    // clk250 domain
    // =========================================================================
    wire rst250_s;
    xpm_cdc_async_rst #(.DEST_SYNC_FF(4), .RST_ACTIVE_HIGH(1)) u_250_rst (
        .src_arst(rst250), .dest_clk(clk250), .dest_arst(rst250_s));

    wire locked250;
    xpm_cdc_single #(.DEST_SYNC_FF(4), .SRC_INPUT_REG(0)) u_lock (
        .src_clk(1'b0), .src_in(locked), .dest_clk(clk250), .dest_out(locked250));

    localparam [31:0]     START_I   = FIFO_DEPTH / 2;
    localparam [CNTW-1:0] START_LVL = START_I[CNTW-1:0];  // start reading when this full

    reg       t;          // 0: take a new pair this cycle, 1: second bit
    reg       running;    // FIFO read side running
    reg [1:0] pair_r;
    reg [1:0] unf_cnt;    // FIFO underflows (restarts), saturating

    // one pair per two clk250 cycles
    always @(*) rd_en = running && !t && !empty && !rd_rst_busy;

    always @(posedge clk250) begin
        if (rst250_s) begin
            t        <= 1'b0;
            running  <= 1'b0;
            pair_r   <= 2'b11;
            unf_cnt  <= 2'd0;
            sync_bit <= 1'b1;
        end else begin
            t <= ~t;
            if (!running) begin
                // start on a pair boundary once the FIFO is half full
                if (!t && !rd_rst_busy && rd_count >= START_LVL) running <= 1'b1;
            end else if (!t) begin
                if (empty) begin
                    running <= 1'b0;                        // drained: refill
                    if (unf_cnt != 2'd3) unf_cnt <= unf_cnt + 2'd1;
                end else begin
                    pair_r <= dout;
                end
            end

            // bit order: pair[0] (cell A) then pair[1] (cell B)
            if (!(running && locked250))
                sync_bit <= 1'b1;
            else
                sync_bit <= t ? pair_r[0] : pair_r[1];
        end
    end

    assign ready = running && locked250;

    // status (for TCSsyncNode AlignCnt -> SyncRead(19:0), TI register 0xA4 area)
    // Quasi-static values for software; bits may be caught mid-change (debug only).
    wire [16:0] rx_stat = {ovf_cnt, reacq_cnt, mute, locked, s, e_lock};
    wire [16:0] rx_stat250;
    xpm_cdc_array_single #(.DEST_SYNC_FF(4), .WIDTH(17), .SRC_INPUT_REG(0)) u_stat (
        .src_clk(1'b0), .src_in(rx_stat), .dest_clk(clk250), .dest_out(rx_stat250));

    // status[3:0]   e_lock: locked rising-edge position, 0..9
    // status[7:4]   s: sample point, 0..9
    // status[8]     phase locked
    // status[9]     FIFO running
    // status[10]    output muted (recovering from a static stretch)
    // status[15:11] (re)acquisition count, saturating
    // status[17:16] FIFO underflows (read side restarted), saturating
    // status[19:18] FIFO overflow drops (write side), saturating
    assign status = {rx_stat250[16:15], unf_cnt, rx_stat250[14:9], running, rx_stat250[8], rx_stat250[7:0]};

endmodule

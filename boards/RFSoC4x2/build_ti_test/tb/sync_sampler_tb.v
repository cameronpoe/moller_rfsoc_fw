`timescale 1ns / 1ps
// Replay testbench for sync_sampler: raw SYNC-lane words captured from the
// TIpcieUS master (ILA, stage 2) -> sync_sampler -> JLab SyncDecode.
// Prints every decoded SYNC code with its capture word index.
//   +MEM=<file>   one 20-bit binary word per line, MSB first (bit 0 = earliest sample)
//   +NWORDS=<n>   number of words in the file
//   +PRE=<n>      idle words fed before the capture (default 0)
//   +ALIGN=<n>    pulse align_req before word n (default: never)
module sync_sampler_tb;
    reg rx_clk = 0, clk250 = 0, clk625 = 0, reg_clk = 0;
    always #4.000 rx_clk  = ~rx_clk;            // 125 MHz
    // 250 MHz, arbitrary phase. +HALF250PS=<ps> changes the half period to test FIFO slips.
    integer half250 = 2000;
    initial begin
        if ($value$plusargs("HALF250PS=%d", half250)) $display("clk250 half period %0d ps", half250);
        #1.3 forever #(half250 / 1000.0) clk250 = ~clk250;
    end
    always #5.000 reg_clk = ~reg_clk;           // 100 MHz
    reg [1:0] div = 0;
    always @(posedge clk250) begin div <= div + 1; if (div[0]) clk625 <= ~clk625; end

    reg        rx_rst = 1, rst250 = 1, align_req = 0;
    reg [19:0] rx_data = 20'b00000111110000011111;
    wire       sync_bit, ready;
    wire [19:0] status;

    sync_sampler #(.WIN(256)) dut (
        .rx_clk(rx_clk), .rx_rst(rx_rst), .rx_data(rx_data),
        .reg_clk(reg_clk), .align_req(align_req),
        .clk250(clk250), .rst250(rst250),
        .sync_bit(sync_bit), .ready(ready), .status(status));

    wire        pulse_rst, read_start, write_start, valid;
    wire [15:0] sync_rst;
    wire [3:0]  sync_mon;
    SyncDecode dec (
        .Clock(clk250), .ClkSlow(clk625), .SyncIn(sync_bit), .SyncDly(8'd0),
        .Reset(pulse_rst), .ReadStart(read_start), .WriteStart(write_start),
        .ValidCode(valid), .SyncRst(sync_rst), .SyncMon(sync_mon));

    reg [19:0] mem [0:65535];
    integer nwords, pre, align_at, i, w;
    reg [1023:0] hexfile;  // file of 20-bit binary words (MSB first, as in the ILA CSV)
    initial begin
        if (!$value$plusargs("MEM=%s", hexfile)) begin $display("need +MEM"); $finish; end
        if (!$value$plusargs("NWORDS=%d", nwords)) nwords = 8192;
        if (!$value$plusargs("PRE=%d", pre)) pre = 0;
        if (!$value$plusargs("ALIGN=%d", align_at)) align_at = 32'h7fffffff;  // never
        $readmemb(hexfile, mem);
        w = -pre;
        #100 rx_rst = 0; rst250 = 0;
        for (i = 0; i < pre + nwords + 64; i = i + 1) begin
            @(posedge rx_clk);
            if (w == align_at) begin
                @(posedge reg_clk) align_req <= 1; @(posedge reg_clk) align_req <= 0;
            end
            if (w >= 0 && w < nwords) rx_data <= mem[w];
            else rx_data <= (w < 0) ? mem[0] : mem[nwords-1];  // idle filler, same phase as the capture
            w = w + 1;
        end
        $display("END  ready=%0d e_lock=%0d s=%0d locked=%0d running=%0d reacq=%0d mute=%0d unf=%0d ovf=%0d",
                 ready, status[3:0], status[7:4], status[8], status[9], status[15:11], status[10], status[17:16], status[19:18]);
        $finish;
    end

    // SyncMon updates one clk250 after ValidCode: print it then
    reg valid_d = 0;
    always @(posedge clk250) begin
        valid_d <= valid;
        if (valid_d) $display("CODE %h  at ~word %0d  (t=%0t)  ready=%0d", sync_mon, w, $time, ready);
    end

    reg ready_d = 0, locked_d = 0, mute_d = 1; reg [3:0] e_d = 15;
    always @(posedge clk250) begin
        ready_d <= ready; locked_d <= status[8]; e_d <= status[3:0]; mute_d <= status[10];
        if (status[10] != mute_d) $display("     mute -> %0d at ~word %0d", status[10], w);
        if (ready != ready_d) $display("     ready -> %0d at ~word %0d (e_lock=%0d s=%0d reacq=%0d)",
                                       ready, w, status[3:0], status[7:4], status[15:11]);
        else if (ready && status[3:0] != e_d) $display("     e_lock %0d -> %0d at ~word %0d", e_d, status[3:0], w);
    end
endmodule

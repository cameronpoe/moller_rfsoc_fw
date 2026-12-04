`timescale 1ns / 1ps
// -------------------------------------------------------------------------------------------------
// mmcm_ps: steps an MMCM's dynamic (fine) phase shift until `pos` equals `target`.
//   One step = 1/56 of a VCO period (17.857 ps at 1 GHz). 448 steps = one 125 MHz period (8 ns);
//   896 steps = one 62.5 MHz word (16 ns). PSDONE gates each step (about 12 psclk cycles).
//   When the MMCM loses lock its phase returns to 0, so pos is cleared and the target re-applied.
// -------------------------------------------------------------------------------------------------
module mmcm_ps #(
    parameter integer W   = 16,
    parameter integer GAP = 64          // psclk cycles between steps, so the PLL downstream can follow
) (
    input  wire                clk,     // PSCLK
    input  wire                locked,  // MMCM locked, synchronous to clk
    input  wire signed [W-1:0] target,
    output reg  signed [W-1:0] pos = 0,
    output wire                moving,
    output reg                 psen = 1'b0,
    output reg                 psincdec = 1'b0,
    input  wire                psdone
);
    reg        busy = 1'b0;             // step issued, waiting for PSDONE
    reg [15:0] gap  = 16'd0;

    assign moving = busy | (pos != target);

    always @(posedge clk) begin
        psen <= 1'b0;
        if (!locked) begin
            pos  <= 0;
            busy <= 1'b0;
            gap  <= GAP[15:0];
        end else if (busy) begin
            if (psdone) begin
                busy <= 1'b0;
                gap  <= GAP[15:0];
                pos  <= psincdec ? pos + 1'b1 : pos - 1'b1;
            end
        end else if (gap != 0) begin
            gap <= gap - 1'b1;
        end else if (pos != target) begin
            psen     <= 1'b1;
            psincdec <= (target > pos);
            busy     <= 1'b1;
        end
    end
endmodule

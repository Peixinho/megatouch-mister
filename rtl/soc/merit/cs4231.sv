//
// Crystal CS4231 / AD1848-compatible codec (Mode 1 subset) for the Megatouch XL
//
// Ports (base 0x224 on the Megatouch):
//   +0  index      bits 3:0 register index, bit5 TRD, bit6 MCE, bit7 INIT (always reads 0: ready)
//   +1  data       indirect registers I0..I15
//   +2  status     bit0 INT (any write clears it)
//   +3  PIO data   (not implemented)
//
// Implemented: register file, playback through 8-bit DMA (8/16-bit linear, mono/stereo),
// sample rate from I8, playback count I14/I15 with interrupt (I10 bit1 IEN), DAC mute and
// coarse attenuation (I6/I7). Capture, PIO transfers and mu-law/A-law are not implemented.
//
// This source file is free software: you can redistribute it and/or modify
// it under the terms of the GNU General Public License as published
// by the Free Software Foundation, either version 3 of the License, or
// (at your option) any later version.
//

module cs4231
(
	input             clk,
	input             reset,
	input      [27:0] clock_rate,      // clk frequency in Hz

	input       [1:0] io_address,
	input             io_read,
	input             io_write,
	input       [7:0] io_writedata,
	output reg  [7:0] io_readdata,

	output            dma_req,
	input             dma_ack,
	input       [7:0] dma_readdata,

	output            irq,

	output reg [15:0] sample_l,
	output reg [15:0] sample_r,
	output reg        sample_stb,      // one clock after sample_l/r take a new played sample
	output     [15:0] sample_rate      // current playback rate in Hz
);

reg  [7:0] r[0:15];
reg  [3:0] idx  = 0;
reg        mce  = 0;
reg        trd  = 0;
reg        int_flag = 0;

wire       pen      = r[9][0];
wire       ppio     = r[9][6];
reg        halted   = 0;                // TRD: playback paused at the count interrupt
wire       play     = pen & ~ppio & ~halted;
wire       stereo   = r[8][4];
wire [1:0] fmt      = r[8][6:5];       // 00 8-bit unsigned, 01 u-law, 10 16-bit signed, 11 A-law
wire       bits16   = (fmt == 2'b10);
wire [2:0] bps      = (bits16 ? 3'd2 : 3'd1) << stereo;

assign irq = int_flag & r[10][1];

// sample rate
reg [15:0] rate;
always @(*) begin
	case({r[8][0], r[8][3:1]})
		4'b0_000: rate = 8000;   4'b0_001: rate = 16000;
		4'b0_010: rate = 27420;  4'b0_011: rate = 32000;
		4'b0_100: rate = 32000;  4'b0_101: rate = 32000;  // reserved
		4'b0_110: rate = 48000;  4'b0_111: rate = 9600;
		4'b1_000: rate = 5512;   4'b1_001: rate = 11025;
		4'b1_010: rate = 18900;  4'b1_011: rate = 22050;
		4'b1_100: rate = 37800;  4'b1_101: rate = 44100;
		4'b1_110: rate = 33075;  4'b1_111: rate = 6615;
	endcase
end

reg [27:0] acc = 0;
reg        tick = 0;
always @(posedge clk) begin
	tick <= 0;
	if(reset || !play) acc <= 0;
	else if(acc + rate >= clock_rate) begin
		acc  <= acc + rate - clock_rate;
		tick <= 1;
	end
	else acc <= acc + rate;
end

// register interface
always @(posedge clk) begin
	if(io_read) begin
		case(io_address)
			0: io_readdata <= {1'b0, mce, trd, 1'b0, idx};
			1: io_readdata <= (idx == 4'd11) ? {2'b00, 1'b0, 5'b00000} :   // ACI=0, no overrange/errors
			                  (idx == 4'd12) ? {r[12][7:4], 4'hA} :        // chip ID
			                                   r[idx];
			2: io_readdata <= {7'd0, int_flag};
			3: io_readdata <= 8'h80;
		endcase
	end
end

// playback
reg [15:0] cnt   = 0;
reg  [2:0] need  = 0;                  // bytes still to fetch for the current sample
reg  [2:0] got   = 0;
reg [31:0] frame = 0;

assign dma_req = play & (need != 0);

integer i;
always @(posedge clk) begin
	if(reset) begin
		for(i = 0; i < 16; i = i + 1) r[i] <= 8'h00;
		idx <= 0; mce <= 0; trd <= 0; int_flag <= 0;
		cnt <= 0; need <= 0; got <= 0; halted <= 0;
	end
	else begin
		if(io_write) begin
			case(io_address)
				0: {mce, trd, idx} <= {io_writedata[6], io_writedata[5], io_writedata[3:0]};
				1: begin
					if(idx != 4'd11) r[idx] <= io_writedata;
					if(idx == 4'd14) cnt <= {io_writedata, r[15]};
					if(idx == 4'd15) cnt <= {r[14], io_writedata};
				end
				2: begin int_flag <= 0; halted <= 0; end
				default: ;
			endcase
		end


		if(!play) need <= 0;
		else if(tick) begin
			need <= bps;
			got  <= 0;
			if(cnt == 0) begin
				cnt <= {r[14], r[15]};
				if(r[10][1]) begin
					int_flag <= 1;
					if(trd) halted <= 1;
				end
			end
			else cnt <= cnt - 1'd1;
		end
		else if(dma_ack && need != 0) begin
			frame[{got, 3'b000} +: 8] <= dma_readdata;
			got  <= got + 1'd1;
			need <= need - 1'd1;
		end
	end
end

// sample assembly when the last byte of a frame arrives
wire        frame_done = play && dma_ack && need == 3'd1;
wire [31:0] fr = frame;
reg  [15:0] raw_l, raw_r;
always @(*) begin
	// fr holds bytes 0..got-1; the byte arriving now is dma_readdata at position got
	case({bits16, stereo})
		2'b00: begin raw_l = {~dma_readdata[7], dma_readdata[6:0], 8'h00}; raw_r = raw_l; end
		2'b01: begin raw_l = {~fr[7], fr[6:0], 8'h00}; raw_r = {~dma_readdata[7], dma_readdata[6:0], 8'h00}; end
		2'b10: begin raw_l = {dma_readdata, fr[7:0]}; raw_r = raw_l; end
		2'b11: begin raw_l = fr[15:0]; raw_r = {dma_readdata, fr[23:16]}; end
	endcase
end

function [15:0] att;
	input [15:0] s;
	input  [7:0] ctl;                 // bit7 mute, bits 5:0 attenuation in 1.5 dB steps
	begin
		att = ctl[7] ? 16'd0 : ($signed(s) >>> ctl[5:2]);
	end
endfunction

assign sample_rate = rate;

always @(posedge clk) sample_stb <= !reset && frame_done;

always @(posedge clk) begin
	if(reset || !play) begin
		sample_l <= 0;
		sample_r <= 0;
	end
	else if(frame_done) begin
		if(fmt[0]) begin              // companded formats not implemented: silence
			sample_l <= 0;
			sample_r <= 0;
		end
		else begin
			sample_l <= att(raw_l, r[6]);
			sample_r <= att(raw_r, r[7]);
		end
	end
end

endmodule

//
// Pointer source for the emulated MicroTouch screen.
//
// Produces an absolute 14-bit position (0..16383, origin top-left) and a touch flag
// in the `clk` domain from either:
//   - the MiSTer mouse (relative motion accumulated, left button = touch), or
//   - an absolute analog source (left analog X/Y as delivered by MiSTer for
//     touchscreens / lightguns / sticks, button 1 = touch).
//
// Mouse packets arrive from clk_sys with a toggle strobe; they are taken over with a
// synchronised toggle, so the data is stable when sampled. Analog values are only
// accepted when two consecutive samples agree.
//
// This source file is free software: you can redistribute it and/or modify
// it under the terms of the GNU General Public License as published
// by the Free Software Foundation, either version 3 of the License, or
// (at your option) any later version.
//

module touch_pointer
(
	input             clk,
	input             reset,

	input             use_analog,      // 0 = mouse, 1 = analog + button

	input      [24:0] ps2_mouse,       // hps_io format: [24] strobe, [23:16] dy, [15:8] dx, [7:0] flags/buttons
	input      [15:0] analog,          // [7:0] X, [15:8] Y, signed -128..127
	input             analog_button,

	output reg [13:0] x = 14'd8192,
	output reg [13:0] y = 14'd8192,
	output reg        touch = 0
);

localparam [13:0] MAXC = 14'd16383;
localparam        MOUSE_SHIFT = 4;      // 16 position units per mouse count (~0.6 px at 640 wide)

// ---- mouse: synchronise the strobe, then take the (stable) packet
reg  [2:0] strobe_s = 0;
always @(posedge clk) strobe_s <= {strobe_s[1:0], ps2_mouse[24]};
wire mouse_event = strobe_s[2] ^ strobe_s[1];

// ---- analog: two-sample agreement filter
reg [15:0] an_s1 = 0, an_s2 = 0;
reg  [2:0] btn_s = 0;
always @(posedge clk) begin
	an_s1 <= analog;
	an_s2 <= an_s1;
	btn_s <= {btn_s[1:0], analog_button};
end

function automatic [13:0] clamp_add(input [13:0] pos, input signed [9:0] delta);
	reg signed [16:0] sum;
	begin
		sum = $signed({3'b000, pos}) + ($signed(delta) <<< MOUSE_SHIFT);
		if (sum < 0)                       clamp_add = 14'd0;
		else if (sum > $signed({3'b000, MAXC})) clamp_add = MAXC;
		else                               clamp_add = sum[13:0];
	end
endfunction

always @(posedge clk) begin
	reg signed [9:0] dx, dy;

	if (reset) begin
		x     <= 14'd8192;
		y     <= 14'd8192;
		touch <= 0;
	end
	else if (use_analog) begin
		if (an_s1 == an_s2) begin
			// signed -128..127 -> 0..16383 (X left->right, Y top->bottom)
			x <= {an_s2[7]  ^ 1'b1, an_s2[6:0],  6'd0} | {8'd0, {6{an_s2[7:0]  == 8'h7F}}};
			y <= {an_s2[15] ^ 1'b1, an_s2[14:8], 6'd0} | {8'd0, {6{an_s2[15:8] == 8'h7F}}};
		end
		touch <= btn_s[2];
	end
	else if (mouse_event) begin
		dx = {{2{ps2_mouse[4]}}, ps2_mouse[15:8]};        // 9-bit two's complement, sign in flags
		dy = {{2{ps2_mouse[5]}}, ps2_mouse[23:16]};
		x     <= clamp_add(x, dx);
		y     <= clamp_add(y, -dy);                       // PS/2 Y is positive upwards
		touch <= ps2_mouse[0];
	end
end

endmodule

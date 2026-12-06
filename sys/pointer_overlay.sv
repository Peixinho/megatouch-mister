//
// Pointer overlay for the scaled HDMI output.
//
// Draws an arrow pointer at an absolute position (0..16383 in X and Y over the
// scaled image) on top of the scaler output, before the OSD. The image window
// (hmin..hmax, vmin..vmax, in output pixels relative to the active area) comes
// from sys_top, so borders, aspect ratio and integer scaling are followed.
// The arrow is drawn 1x, 2x or 3x depending on the output height. While the
// pointer is pressed the arrow is drawn yellow instead of white.
//
// Position, press and enable may come from any clock domain; they are taken
// over once per frame (at the start of vsync) after a two-stage synchroniser.
//
// This source file is free software: you can redistribute it and/or modify
// it under the terms of the GNU General Public License as published
// by the Free Software Foundation, either version 3 of the License, or
// (at your option) any later version.
//

module pointer_overlay
(
	input             clk,

	input             enable,
	input             press,
	input      [13:0] x,
	input      [13:0] y,

	input      [11:0] hmin,
	input      [11:0] hmax,
	input      [11:0] vmin,
	input      [11:0] vmax,

	input      [23:0] din,
	input             hs_in,
	input             vs_in,
	input             de_in,

	output reg [23:0] dout,
	output reg        hs_out,
	output reg        vs_out,
	output reg        de_out
);

// 12 x 19 arrow, 2 bits per pixel: 0 transparent, 1 outline (black), 2 fill
function [23:0] arrow_row(input [4:0] r);
	case (r)
		 0: arrow_row = 24'b01_00_00_00_00_00_00_00_00_00_00_00;
		 1: arrow_row = 24'b01_01_00_00_00_00_00_00_00_00_00_00;
		 2: arrow_row = 24'b01_10_01_00_00_00_00_00_00_00_00_00;
		 3: arrow_row = 24'b01_10_10_01_00_00_00_00_00_00_00_00;
		 4: arrow_row = 24'b01_10_10_10_01_00_00_00_00_00_00_00;
		 5: arrow_row = 24'b01_10_10_10_10_01_00_00_00_00_00_00;
		 6: arrow_row = 24'b01_10_10_10_10_10_01_00_00_00_00_00;
		 7: arrow_row = 24'b01_10_10_10_10_10_10_01_00_00_00_00;
		 8: arrow_row = 24'b01_10_10_10_10_10_10_10_01_00_00_00;
		 9: arrow_row = 24'b01_10_10_10_10_10_10_10_10_01_00_00;
		10: arrow_row = 24'b01_10_10_10_10_10_10_10_10_10_01_00;
		11: arrow_row = 24'b01_10_10_10_10_10_10_01_01_01_01_01;
		12: arrow_row = 24'b01_10_10_10_01_10_10_01_00_00_00_00;
		13: arrow_row = 24'b01_10_10_01_00_01_10_10_01_00_00_00;
		14: arrow_row = 24'b01_10_01_00_00_01_10_10_01_00_00_00;
		15: arrow_row = 24'b01_01_00_00_00_00_01_10_10_01_00_00;
		16: arrow_row = 24'b01_00_00_00_00_00_01_10_10_01_00_00;
		17: arrow_row = 24'b00_00_00_00_00_00_00_01_10_01_00_00;
		18: arrow_row = 24'b00_00_00_00_00_00_00_01_01_00_00_00;
		default: arrow_row = 24'd0;
	endcase
endfunction

// ---- synchronisers
reg  [1:0] en_s, pr_s;
reg [13:0] x_s1, x_s2, y_s1, y_s2;
reg [11:0] hmin_s, hmax_s, vmin_s, vmax_s;
always @(posedge clk) begin
	en_s <= {en_s[0], enable};
	pr_s <= {pr_s[0], press};
	x_s1 <= x;  x_s2 <= x_s1;
	y_s1 <= y;  y_s2 <= y_s1;
	hmin_s <= hmin; hmax_s <= hmax;
	vmin_s <= vmin; vmax_s <= vmax;
end

// ---- per-frame position in output pixels
reg [11:0] px, py;
reg  [1:0] scale;                       // 0: 1x, 1: 2x, 2: 3x
reg        show, pressed;
reg        old_vs;

// window size and the scaled position are registered (they only change between frames),
// so the multiplies do not share a clock with the add at vsync
reg  [11:0] win_w, win_h;
reg  [25:0] mx, my;
always @(posedge clk) begin
	win_w <= hmax_s - hmin_s + 1'd1;
	win_h <= vmax_s - vmin_s + 1'd1;
	mx    <= x_s2 * win_w;
	my    <= y_s2 * win_h;
end

always @(posedge clk) begin
	old_vs <= vs_in;
	if (vs_in & ~old_vs) begin
		px      <= hmin_s + mx[25:14];
		py      <= vmin_s + my[25:14];
		show    <= en_s[1] && (hmax_s > hmin_s) && (vmax_s > vmin_s);
		pressed <= pr_s[1];
		scale   <= (win_h >= 12'd1350) ? 2'd2 : (win_h >= 12'd700) ? 2'd1 : 2'd0;
	end
end

// ---- raster position inside the active area
reg [11:0] hcnt, vcnt;
reg        old_de;
always @(posedge clk) begin
	old_de <= de_in;
	if (de_in) hcnt <= hcnt + 1'd1;
	else       hcnt <= 0;
	if (old_de & ~de_in) vcnt <= vcnt + 1'd1;
	if (vs_in & ~old_vs) vcnt <= 0;
end

// ---- sprite lookup, pipelined over 3 clocks (the HDMI pixel clock is up to 148.5 MHz)
// The arrow is at most 36 x 57 output pixels, so only the low 6 bits of the offset matter once
// the in-range checks pass; that keeps the divide-by-3 small.
wire [12:0] dxs = {1'b0, hcnt} - {1'b0, px};
wire [12:0] dys = {1'b0, vcnt} - {1'b0, py};

// stage 1: offsets and range checks
reg  [5:0] dx1, dy1;
reg        hit1;
reg [23:0] din1;
reg        hs1, vs1, de1;
always @(posedge clk) begin
	dx1  <= dxs[5:0];
	dy1  <= dys[5:0];
	hit1 <= show && de_in &&
	        ~dxs[12] && dxs[11:0] < (scale == 2 ? 12'd36 : scale == 1 ? 12'd24 : 12'd12) &&
	        ~dys[12] && dys[11:0] < (scale == 2 ? 12'd57 : scale == 1 ? 12'd38 : 12'd19);
	din1 <= din; hs1 <= hs_in; vs1 <= vs_in; de1 <= de_in;
end

// stage 2: sprite column/row
function [4:0] div_scale(input [5:0] v, input [1:0] s);
	div_scale = (s == 2) ? v / 6'd3 : (s == 1) ? {1'b0, v[5:1]} : v[4:0];
endfunction

reg  [4:0] col2, row2;
reg        hit2;
reg [23:0] din2;
reg        hs2, vs2, de2;
always @(posedge clk) begin
	col2 <= div_scale(dx1, scale);
	row2 <= div_scale(dy1, scale);
	hit2 <= hit1;
	din2 <= din1; hs2 <= hs1; vs2 <= vs1; de2 <= de1;
end

// stage 3: arrow bitmap
wire [23:0] rbits = arrow_row(row2);
reg   [1:0] pix3;
reg  [23:0] din3;
reg         hs3, vs3, de3;
always @(posedge clk) begin
	pix3 <= hit2 ? rbits[23 - {col2, 1'b0} -: 2] : 2'd0;
	din3 <= din2; hs3 <= hs2; vs3 <= vs2; de3 <= de2;
end

// output
always @(posedge clk) begin
	hs_out <= hs3;
	vs_out <= vs3;
	de_out <= de3;
	case (pix3)
		2'd1:    dout <= 24'h000000;
		2'd2:    dout <= pressed ? 24'hFFE000 : 24'hFFFFFF;
		default: dout <= din3;
	endcase
end

endmodule

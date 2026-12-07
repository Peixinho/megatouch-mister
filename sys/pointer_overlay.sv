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

// ---- sprite lookup, pipelined over 4 clocks (the HDMI pixel clock is up to 148.5 MHz)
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

// v / 3 for 0..63 as a table: a single LUT level per bit (a divider chain is too slow at 148.5 MHz)
function [4:0] div3(input [5:0] v);
	case (v)
		 0: div3 = 5'd0;
		 1: div3 = 5'd0;
		 2: div3 = 5'd0;
		 3: div3 = 5'd1;
		 4: div3 = 5'd1;
		 5: div3 = 5'd1;
		 6: div3 = 5'd2;
		 7: div3 = 5'd2;
		 8: div3 = 5'd2;
		 9: div3 = 5'd3;
		10: div3 = 5'd3;
		11: div3 = 5'd3;
		12: div3 = 5'd4;
		13: div3 = 5'd4;
		14: div3 = 5'd4;
		15: div3 = 5'd5;
		16: div3 = 5'd5;
		17: div3 = 5'd5;
		18: div3 = 5'd6;
		19: div3 = 5'd6;
		20: div3 = 5'd6;
		21: div3 = 5'd7;
		22: div3 = 5'd7;
		23: div3 = 5'd7;
		24: div3 = 5'd8;
		25: div3 = 5'd8;
		26: div3 = 5'd8;
		27: div3 = 5'd9;
		28: div3 = 5'd9;
		29: div3 = 5'd9;
		30: div3 = 5'd10;
		31: div3 = 5'd10;
		32: div3 = 5'd10;
		33: div3 = 5'd11;
		34: div3 = 5'd11;
		35: div3 = 5'd11;
		36: div3 = 5'd12;
		37: div3 = 5'd12;
		38: div3 = 5'd12;
		39: div3 = 5'd13;
		40: div3 = 5'd13;
		41: div3 = 5'd13;
		42: div3 = 5'd14;
		43: div3 = 5'd14;
		44: div3 = 5'd14;
		45: div3 = 5'd15;
		46: div3 = 5'd15;
		47: div3 = 5'd15;
		48: div3 = 5'd16;
		49: div3 = 5'd16;
		50: div3 = 5'd16;
		51: div3 = 5'd17;
		52: div3 = 5'd17;
		53: div3 = 5'd17;
		54: div3 = 5'd18;
		55: div3 = 5'd18;
		56: div3 = 5'd18;
		57: div3 = 5'd19;
		58: div3 = 5'd19;
		59: div3 = 5'd19;
		60: div3 = 5'd20;
		61: div3 = 5'd20;
		62: div3 = 5'd20;
		63: div3 = 5'd21;
	endcase
endfunction

// stage 2: divide by 3 on its own (only needed for the 3x arrow)
reg  [4:0] dx3, dy3;
reg  [5:0] dx2, dy2;
reg        hit2;
reg [23:0] din2;
reg        hs2, vs2, de2;
always @(posedge clk) begin
	dx3  <= div3(dx1);
	dy3  <= div3(dy1);
	dx2  <= dx1;
	dy2  <= dy1;
	hit2 <= hit1;
	din2 <= din1; hs2 <= hs1; vs2 <= vs1; de2 <= de1;
end

// stage 3: sprite column/row for the current scale
reg  [4:0] col3, row3;
reg        hit3;
reg [23:0] din3;
reg        hs3, vs3, de3;
always @(posedge clk) begin
	col3 <= (scale == 2) ? dx3 : (scale == 1) ? dx2[5:1] : dx2[4:0];
	row3 <= (scale == 2) ? dy3 : (scale == 1) ? dy2[5:1] : dy2[4:0];
	hit3 <= hit2;
	din3 <= din2; hs3 <= hs2; vs3 <= vs2; de3 <= de2;
end

// stage 4: arrow bitmap
wire [23:0] rbits = arrow_row(row3);
reg   [1:0] pix4;
reg  [23:0] din4;
reg         hs4, vs4, de4;
always @(posedge clk) begin
	pix4 <= hit3 ? rbits[23 - {col3, 1'b0} -: 2] : 2'd0;
	din4 <= din3; hs4 <= hs3; vs4 <= vs3; de4 <= de3;
end

// output
always @(posedge clk) begin
	hs_out <= hs4;
	vs_out <= vs4;
	de_out <= de4;
	case (pix4)
		2'd1:    dout <= 24'h000000;
		2'd2:    dout <= pressed ? 24'hFFE000 : 24'hFFFFFF;
		default: dout <= din4;
	endcase
end

endmodule

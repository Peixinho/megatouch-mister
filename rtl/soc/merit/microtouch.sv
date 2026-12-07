//
// MicroTouch serial touchscreen controller (as used by Megatouch XL on COM1)
//
// Behavioural model of the controller's serial protocol, matching MAME's
// microtouch device:
//   - commands are <SOH> text <CR>; every command is acknowledged with <SOH>'0'<CR>
//     except OI (identity: <SOH>Q10100<CR>) and OS (status: <SOH> 0x40 0x40|reset<<5 <CR>)
//   - FT selects "format tablet", MS stream mode, MP point mode, MI inactive, R reset
//   - format tablet report: flag (0xC8 touching / 0x88 lift-off), X lo7, X hi7, Y lo7, Y hi7
//     coordinates are 14-bit, Y counts from the bottom of the screen
//   - reports are generated at ~835 Hz while touched (limited by the 9600 baud link)
//
// Only the tablet format is implemented (the game selects it with FT); FD/FH are
// acknowledged but report nothing.
//
// CX (calibrate extended, used by the MicroTouch DOSTOUCH driver, e.g. Megatouch XL Titanium):
// acknowledged with <SOH>0<CR>, then <SOH>1<CR> on lift-off of the lower-left and of the
// upper-right target touch (MicroTouch Touch Controllers Reference Guide, "Calibrate Extended").
// No touch reports are sent meanwhile; R cancels. The scaling is left unchanged: the MiSTer
// pointer already gives exact screen coordinates.
//
// This source file is free software: you can redistribute it and/or modify
// it under the terms of the GNU General Public License as published
// by the Free Software Foundation, either version 3 of the License, or
// (at your option) any later version.
//

module microtouch #(parameter CLK_HZ = 60_000_000, parameter BAUD = 9600)
(
	input             clk,
	input             reset,

	input             rxd,        // from the PC's UART TX
	output reg        txd = 1,    // to the PC's UART RX

	input             touch,      // touching the screen
	input      [13:0] x,          // 0 = left edge, 16383 = right edge
	input      [13:0] y           // 0 = top edge,  16383 = bottom edge
);

localparam BIT_CLKS  = CLK_HZ / BAUD;
localparam TICK_CLKS = CLK_HZ / 835;

localparam [7:0] SOH = 8'h01, CR = 8'h0D;

//------------------------------------------------------------------ receiver

reg  [1:0] rx_sync = 2'b11;
always @(posedge clk) rx_sync <= {rx_sync[0], rxd};
wire rx = rx_sync[1];

reg [15:0] rx_cnt    = 0;
reg  [3:0] rx_bit    = 0;
reg  [7:0] rx_shift;
reg        rx_busy   = 0;
reg        rx_strobe = 0;
reg  [7:0] rx_byte;

always @(posedge clk) begin
	rx_strobe <= 0;
	if (reset) begin
		rx_busy <= 0;
	end
	else if (~rx_busy) begin
		if (~rx) begin
			rx_busy <= 1;
			rx_cnt  <= BIT_CLKS[15:0] / 16'd2;   // sample mid-bit
			rx_bit  <= 0;
		end
	end
	else if (rx_cnt != 0) begin
		rx_cnt <= rx_cnt - 1'd1;
	end
	else begin
		rx_cnt <= BIT_CLKS[15:0] - 1'd1;
		rx_bit <= rx_bit + 1'd1;
		if (rx_bit == 0) begin
			if (rx) rx_busy <= 0;                 // false start bit
		end
		else if (rx_bit <= 8) begin
			rx_shift <= {rx, rx_shift[7:1]};
		end
		else begin
			rx_busy <= 0;
			if (rx) begin                          // valid stop bit
				rx_strobe <= 1;
				rx_byte   <= rx_shift;
			end
		end
	end
end

//------------------------------------------------------------------ transmit queue

reg  [7:0] txq[0:15];
reg  [3:0] txq_wr = 0, txq_rd = 0;
wire       txq_empty = (txq_wr == txq_rd);

reg        tx_busy = 0;
reg [15:0] tx_cnt  = 0;
reg  [3:0] tx_bit  = 0;
reg  [9:0] tx_shift;

always @(posedge clk) begin
	if (reset) begin
		tx_busy <= 0;
		txd     <= 1;
	end
	else if (~tx_busy) begin
		txd <= 1;
		if (~txq_empty) begin
			tx_shift <= {1'b1, txq[txq_rd], 1'b0};
			tx_busy  <= 1;
			tx_bit   <= 0;
			tx_cnt   <= 0;
		end
	end
	else if (tx_cnt != 0) begin
		tx_cnt <= tx_cnt - 1'd1;
	end
	else begin
		txd      <= tx_shift[0];
		tx_shift <= {1'b1, tx_shift[9:1]};
		tx_cnt   <= BIT_CLKS[15:0] - 1'd1;
		tx_bit   <= tx_bit + 1'd1;
		if (tx_bit == 10) tx_busy <= 0;
	end
end

//------------------------------------------------------------------ protocol

localparam [1:0] MODE_INACTIVE = 0, MODE_STREAM = 1, MODE_POINT = 2;
localparam [1:0] FMT_UNKNOWN = 0, FMT_TABLET = 1, FMT_OTHER = 2;

reg  [7:0] cmd[0:15];
reg  [4:0] cmd_len    = 0;
reg  [1:0] mode       = 0;
reg  [1:0] format     = 0;
reg        reset_done = 0;
reg        last_touch = 0;
reg [13:0] last_x, last_y;
reg  [1:0] calib      = 0;       // CX in progress: number of targets still to touch
reg        calib_lift = 0;       // lift-off seen during CX, answer pending

reg [19:0] tick_cnt = 0;
reg        tick     = 0;

reg  [7:0] resp[0:7];
reg  [3:0] resp_len = 0;
reg  [3:0] resp_pos = 0;

// sample touch inputs (they come from another clock domain and change slowly)
reg  [2:0] touch_s = 0;
reg [13:0] x_s, y_s, x_s2, y_s2;
always @(posedge clk) begin
	touch_s <= {touch_s[1:0], touch};
	x_s  <= x;  x_s2 <= x_s;
	y_s  <= y;  y_s2 <= y_s;
end
wire        touching = touch_s[2];
wire [13:0] cur_x    = x_s2;
wire [13:0] cur_y    = 14'd16383 - y_s2;     // controller reports Y from the bottom
reg         touching_d = 0;

always @(posedge clk) begin
	reg [3:0] n;
	reg       queued;

	tick <= 0;
	tick_cnt <= tick_cnt + 1'd1;
	if (tick_cnt >= TICK_CLKS[19:0] - 1'd1) begin
		tick_cnt <= 0;
		tick     <= 1;
	end

	if (tx_busy == 0 && ~txq_empty) txq_rd <= txq_rd + 1'd1;  // byte moved into the shifter

	touching_d <= touching;

	if (reset) begin
		cmd_len    <= 0;
		mode       <= MODE_INACTIVE;
		format     <= FMT_UNKNOWN;
		reset_done <= 0;
		last_touch <= 0;
		calib      <= 0;
		calib_lift <= 0;
		resp_len   <= 0;
		resp_pos   <= 0;
		txq_wr     <= 0;
		txq_rd     <= 0;
	end
	else begin
		// push one pending response byte per clock
		if (resp_pos != resp_len && (txq_wr + 1'd1) != txq_rd) begin
			txq[txq_wr] <= resp[resp_pos];
			txq_wr      <= txq_wr + 1'd1;
			resp_pos    <= resp_pos + 1'd1;
		end
		else if (resp_pos == resp_len && resp_len != 0) begin
			resp_len <= 0;
			resp_pos <= 0;
		end

		queued = 0;

		if (rx_strobe) begin
			if (rx_byte == SOH) begin
				cmd_len <= 0;                      // start of a new command
			end
			else if (rx_byte == CR) begin
				cmd_len <= 0;
				// default answer: acknowledge
				resp[0] <= SOH; resp[1] <= 8'h30; resp[2] <= CR;
				resp_len <= 4'd3; resp_pos <= 0;
				queued = 1;

				if (cmd_len == 2 && cmd[0] == "M" && cmd[1] == "S") mode <= MODE_STREAM;
				if (cmd_len == 2 && cmd[0] == "M" && cmd[1] == "I") mode <= MODE_INACTIVE;
				if (cmd_len == 2 && cmd[0] == "M" && cmd[1] == "P") mode <= MODE_POINT;
				if (cmd_len == 2 && cmd[0] == "F" && cmd[1] == "T") format <= FMT_TABLET;
				if (cmd_len == 2 && cmd[0] == "F" && (cmd[1] == "D" || cmd[1] == "H")) format <= FMT_OTHER;
				if (cmd_len == 2 && cmd[0] == "C" && cmd[1] == "X") begin
					calib      <= 2'd2;
					calib_lift <= 0;
				end
				if (cmd_len == 1 && cmd[0] == "R") begin
					calib      <= 0;
					reset_done <= 1;
					txq_wr     <= txq_rd;          // drop anything not yet sent
				end
				if (cmd_len == 2 && cmd[0] == "O" && cmd[1] == "I") begin
					resp[0] <= SOH; resp[1] <= "Q"; resp[2] <= "1"; resp[3] <= "0";
					resp[4] <= "1"; resp[5] <= "0"; resp[6] <= "0"; resp[7] <= CR;
					resp_len <= 4'd8;
				end
				if (cmd_len == 2 && cmd[0] == "O" && cmd[1] == "S") begin
					resp[0] <= SOH; resp[1] <= 8'h40; resp[2] <= {2'b01, reset_done, 5'd0}; resp[3] <= CR;
					resp_len <= 4'd4;
				end
			end
			else if (cmd_len < 16) begin
				cmd[cmd_len[3:0]] <= rx_byte;
				cmd_len <= cmd_len + 1'd1;
			end
		end

		// calibration target registered on lift-off
		if (calib != 0 && touching_d && ~touching) calib_lift <= 1;
		if (~queued && resp_len == 0 && calib != 0) begin
			if (calib_lift) begin
				resp[0] <= SOH; resp[1] <= 8'h31; resp[2] <= CR;
				resp_len   <= 4'd3; resp_pos <= 0;
				calib      <= calib - 1'd1;
				calib_lift <= 0;
			end
			last_touch <= 0;
		end
		// touch reports (only when no command response is pending and the queue has room)
		else if (~queued && resp_len == 0 && txq_empty && reset_done && format == FMT_TABLET) begin
			if ((mode == MODE_STREAM && tick && touching) ||
			    (mode == MODE_POINT && touching && ~touching_d)) begin
				resp[0] <= 8'hC8;
				resp[1] <= {1'b0, cur_x[6:0]};  resp[2] <= {1'b0, cur_x[13:7]};
				resp[3] <= {1'b0, cur_y[6:0]};  resp[4] <= {1'b0, cur_y[13:7]};
				resp_len   <= 4'd5;
				resp_pos   <= 0;
				last_touch <= 1;
				last_x     <= cur_x;
				last_y     <= cur_y;
			end
			else if (mode == MODE_STREAM && tick && ~touching && last_touch) begin
				resp[0] <= 8'h88;
				resp[1] <= {1'b0, last_x[6:0]}; resp[2] <= {1'b0, last_x[13:7]};
				resp[3] <= {1'b0, last_y[6:0]}; resp[4] <= {1'b0, last_y[13:7]};
				resp_len   <= 4'd5;
				resp_pos   <= 0;
				last_touch <= 0;
			end
		end
	end
end

endmodule

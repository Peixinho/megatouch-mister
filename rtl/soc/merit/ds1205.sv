//
// DS1205 "MultiKey" secure memory dongle (Megatouch XL security key)
//
// Behavioural model written against the protocol as observed in MAME's ds1205
// device: 24-bit command, 64-bit identification readout, 64-bit password
// compare, then secure memory (384 bits) or scratchpad (512 bits) readout.
// All transfers are LSB first. Data is presented while CLK is low and
// sampled on the rising edge of CLK.
//
// Key image layout (192 bytes, same as MAME "multikey" region):
//   page n (n = 0..2) at n*64: ident[8], security_match[8], secure_memory[48]
//
// This source file is free software: you can redistribute it and/or modify
// it under the terms of the GNU General Public License as published
// by the Free Software Foundation, either version 3 of the License, or
// (at your option) any later version.
//

module ds1205
(
	input            clk,
	input            reset,

	// dongle pins (levels, as written by the CPU)
	input            rst_pin,
	input            clk_pin,
	input            dq_in,
	output           dq_out,      // 1 = driving high; 0 = driving low or high impedance

	// key image load port
	input            key_wr,
	input      [7:0] key_addr,
	input      [7:0] key_data
);

localparam CMD_GET_SCRATCHPAD = 8'h69;
localparam CMD_SET_DATA       = 8'h99;
localparam CMD_GET_DATA       = 8'h66;
localparam CMD_SET_SECURITY   = 8'h5A;

localparam [3:0]
	S_STOP          = 0,
	S_PROTOCOL      = 1,
	S_READ_IDENT    = 2,
	S_WRITE_IDENT   = 3,
	S_WRITE_COMPARE = 4,
	S_WRITE_MATCH   = 5,
	S_READ_DATA     = 6,
	S_READ_SCRATCH  = 7,
	S_GARBLED       = 8;

// 192 bytes kept in block RAM as eight 1-bit lanes (one per bit position), so the
// byte writes from the loader and the single-bit writes of SET_SECURITY need no
// read-modify-write. The protocol is bit-banged by software (thousands of clocks
// per bit), so the one-clock read latency of the registered read is invisible.
reg  [7:0] rd_byte;

reg  [3:0] state;
reg  [8:0] bitn;
reg [23:0] command;
reg        mismatch;
reg        dqr;        // value driven when not high-Z
reg        dqz;        // high impedance
reg        rst_l, clk_l;
reg [15:0] lfsr = 16'hACE1;

wire [7:0] cmd0 = command[7:0];
wire [7:0] cmd1 = command[15:8];
wire [7:0] cmd2 = command[23:16];
wire [1:0] page = cmd1[7:6];

assign dq_out = ~dqz & dqr;

// byte addresses for the current bit within the selected page
wire [7:0] ident_addr  = {page, 6'd0} + {5'd0, bitn[5:3]};
wire [7:0] match_addr  = {page, 6'd0} + 8'd8  + {5'd0, bitn[5:3]};
wire [7:0] secure_addr = {page, 6'd0} + 8'd16 + {2'd0, bitn[8:3]};

// one read address, chosen by the state the next pin edge will be handled in
wire [7:0] rd_addr = (state == S_READ_DATA)                               ? secure_addr :
                     (state == S_WRITE_COMPARE || state == S_WRITE_MATCH) ? match_addr  :
                                                                            ident_addr;
reg  [2:0] rd_bit;
always @(posedge clk) rd_bit <= bitn[2:0];
wire cur_bit    = rd_byte[rd_bit];
wire ident_bit  = cur_bit;
wire match_bit  = cur_bit;
wire secure_bit = cur_bit;

// writes: whole bytes from the loader, single bits from SET_SECURITY
reg        bw_en;
reg  [7:0] bw_addr;
reg  [2:0] bw_bit;
reg        bw_val;
genvar g;
generate
	for (g = 0; g < 8; g = g + 1) begin : lanes
		reg lane[0:191];
		// single write port (loader byte or protocol bit) so it maps to block RAM
		wire       we = key_wr | (bw_en && bw_bit == g);
		wire [7:0] wa = key_wr ? key_addr : bw_addr;
		wire       wd = key_wr ? key_data[g] : bw_val;
		always @(posedge clk) begin
			if (we) lane[wa] <= wd;
			rd_byte[g] <= lane[rd_addr];
		end
	end
endgenerate

always @(posedge clk) begin
	reg [23:0] cmd_n;
	reg        mm_n;

	lfsr <= {lfsr[14:0], lfsr[15] ^ lfsr[13] ^ lfsr[12] ^ lfsr[10]};

	bw_en <= 1'b0;

	if (reset) begin
		state <= S_STOP;
		bitn  <= 0;
		dqz   <= 1;
		dqr   <= 0;
		rst_l <= 0;
		clk_l <= 0;
	end
	else begin
		rst_l <= rst_pin;
		clk_l <= clk_pin;

		if (rst_pin != rst_l) begin
			bitn <= 0;
			if (rst_pin) state <= S_PROTOCOL;
			else begin
				state <= S_STOP;
				dqz   <= 1;
			end
		end
		else if (clk_pin != clk_l) begin
			if (clk_pin) dqz <= 1;

			case (state)
				S_PROTOCOL:
					if (clk_pin) begin
						cmd_n = command;
						cmd_n[bitn[4:0]] = dq_in;
						command <= cmd_n;
						bitn <= bitn + 1'd1;
						if (bitn == 23) begin
							bitn <= 0;
							if (cmd_n[7:0] == CMD_GET_SCRATCHPAD && cmd_n[15:14] == 2'b11 && cmd_n[15:8] == ~cmd_n[23:16])
								state <= S_READ_SCRATCH;
							else if (cmd_n[7:0] == CMD_GET_DATA && cmd_n[15:14] != 2'b11 && cmd_n[13:8] >= 6'h10 && cmd_n[15:8] == ~cmd_n[23:16])
								state <= S_READ_IDENT;
							else if (cmd_n[7:0] == CMD_SET_SECURITY && cmd_n[15:14] != 2'b11 && cmd_n[13:8] == 6'h00 && cmd_n[15:8] == ~cmd_n[23:16])
								state <= S_READ_IDENT;
							else
								state <= S_STOP;
						end
					end

				S_READ_IDENT:
					if (~clk_pin) begin
						dqz <= 0;
						dqr <= ident_bit;
					end
					else begin
						bitn <= bitn + 1'd1;
						if (bitn == 63) begin
							bitn     <= 0;
							mismatch <= 0;
							state    <= S_WRITE_COMPARE;
						end
					end

				S_WRITE_COMPARE:
					if (clk_pin) begin
						mm_n = mismatch | (dq_in != match_bit);
						mismatch <= mm_n;
						bitn <= bitn + 1'd1;
						if (bitn == 63) begin
							bitn <= 0;
							if (mm_n) state <= S_GARBLED;
							else if (cmd0 == CMD_GET_DATA)       state <= S_READ_DATA;
							else if (cmd0 == CMD_GET_SCRATCHPAD) state <= S_READ_SCRATCH;
							else if (cmd0 == CMD_SET_SECURITY)   state <= S_WRITE_IDENT;
						end
					end

				S_READ_DATA:
					if (~clk_pin) begin
						dqz <= 0;
						dqr <= secure_bit;
					end
					else begin
						bitn <= bitn + 1'd1;
						if (bitn == 383) begin
							bitn  <= 0;
							state <= S_STOP;
						end
					end

				S_READ_SCRATCH:
					// scratchpad is never written by this model; it reads as zero
					if (~clk_pin) begin
						dqz <= 0;
						dqr <= 0;
					end
					else begin
						bitn <= bitn + 1'd1;
						if (bitn == 511) begin
							bitn  <= 0;
							state <= S_STOP;
						end
					end

				S_WRITE_IDENT:
					if (clk_pin) begin
						bw_en <= 1'b1; bw_addr <= ident_addr; bw_bit <= bitn[2:0]; bw_val <= dq_in;
						bitn <= bitn + 1'd1;
						if (bitn == 63) begin
							bitn  <= 0;
							state <= S_WRITE_MATCH;
						end
					end

				S_WRITE_MATCH:
					if (clk_pin) begin
						bw_en <= 1'b1; bw_addr <= match_addr; bw_bit <= bitn[2:0]; bw_val <= dq_in;
						bitn <= bitn + 1'd1;
						if (bitn == 63) begin
							bitn  <= 0;
							state <= S_STOP;
						end
					end

				S_GARBLED:
					begin
						if (~clk_pin && cmd0 == CMD_GET_DATA) begin
							dqz  <= 0;
							dqr  <= lfsr[0];
							bitn <= bitn + 1'd1;
							if (bitn == 63) begin bitn <= 0; state <= S_STOP; end
						end
						else if (clk_pin && cmd0 == CMD_SET_DATA) begin
							bitn <= bitn + 1'd1;
							if (bitn == 63) begin bitn <= 0; state <= S_STOP; end
						end
					end

				default: ;
			endcase
		end
	end
end

wire _unused = &{1'b0, cmd2};

endmodule

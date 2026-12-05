//
// Merit Megatouch XL ISA I/O card (I/O-port side)
//
// Port map (0x220-0x22F window; 0x224-0x227 is the CS4231 codec, not here):
//   0x228-0x22B  R   unknown, reads 0xFF
//   0x22C        R   coin / service inputs
//                      bit0 Setup (active low)     bit1 Calibrate (active low)
//                      bit2..5 Coin 1..4 (active high)  bit6..7 read as 1
//   0x22D        R   DS1205 DQ: 0xFF when the key drives 1, 0xDF otherwise
//                W   DS1205 pins: bit6 RST, bit5 DQ, bit4 CLK
//   0x22F        W   bank select for the 64KB window at D0000 (bits 4:0)
//                      banks 0..15  = 1MB I/O board ROM
//                      banks 16..23 = 512KB flash (AMD 29F040)
//
// This source file is free software: you can redistribute it and/or modify
// it under the terms of the GNU General Public License as published
// by the Free Software Foundation, either version 3 of the License, or
// (at your option) any later version.
//

module merit_io
(
	input            clk,
	input            reset,

	input      [3:0] io_address,   // low nibble of 0x22x
	input            io_read,
	input            io_write,
	input      [7:0] io_writedata,
	output reg [7:0] io_readdata,

	// cabinet inputs, active high
	input            btn_setup,
	input            btn_calibrate,
	input      [3:0] coin,

	output reg [4:0] bank,

	// DS1205 key image load port
	input            key_wr,
	input      [7:0] key_addr,
	input      [7:0] key_data
);

reg key_rst, key_clk, key_dq;
wire key_dq_out;

ds1205 multikey
(
	.clk      (clk),
	.reset    (reset),
	.rst_pin  (key_rst),
	.clk_pin  (key_clk),
	.dq_in    (key_dq),
	.dq_out   (key_dq_out),
	.key_wr   (key_wr),
	.key_addr (key_addr),
	.key_data (key_data)
);

wire [7:0] coin_byte = {2'b11, coin, ~btn_calibrate, ~btn_setup};

always @(posedge clk) begin
	if (reset) begin
		bank    <= 5'd0;
		key_rst <= 0;
		key_clk <= 0;
		key_dq  <= 0;
	end
	else if (io_write) begin
		case (io_address)
			4'hD: {key_rst, key_dq, key_clk} <= {io_writedata[6], io_writedata[5], io_writedata[4]};
			4'hF: bank <= io_writedata[4:0];
			default: ;
		endcase
	end
end

always @(posedge clk) begin
	case (io_address)
		4'hC:    io_readdata <= coin_byte;
		4'hD:    io_readdata <= key_dq_out ? 8'hFF : 8'hDF;
		default: io_readdata <= 8'hFF;
	endcase
end

wire _unused = &{1'b0, io_read};

endmodule

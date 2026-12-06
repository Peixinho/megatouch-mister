//
// Loader for the Megatouch XL ROM bundle (OSD "Load Megatouch ROM", ioctl index MERIT_INDEX)
//
// Bundle layout (built by tools/make_megatouch_rom.py):
//   0x000000-0x0FFFFF  I/O board ROM (sa3014)       -> DDR banks 0..15
//   0x100000-0x17FFFF  flash image (29F040, 0xFF)   -> DDR banks 16..23
//   0x180000-0x1800BF  DS1205 key image (192 bytes)  -> key RAM
//
// DDR destination: byte 0xFC00000 + offset inside ao486's DDR window, i.e.
// 64-bit word address 0x1F80000 + offset/8 (matches l2_cache merit_seg).
//
// This source file is free software: you can redistribute it and/or modify
// it under the terms of the GNU General Public License as published
// by the Free Software Foundation, either version 3 of the License, or
// (at your option) any later version.
//

module merit_loader
(
	input             clk,

	input             ioctl_download,
	input             ioctl_wr,
	input      [26:0] ioctl_addr,
	input      [15:0] ioctl_dout,
	output reg        ioctl_wait = 0,

	output            active,        // owns DDR, keep the PC in reset

	output reg [24:0] ddr_addr,
	output reg [63:0] ddr_din,
	output reg  [7:0] ddr_be,
	output reg        ddr_we = 0,
	input             ddr_busy,

	output reg        key_wr = 0,
	output reg  [7:0] key_addr,
	output reg  [7:0] key_data
);

localparam [24:0] DDR_BASE = 25'h1F80000;

reg        pending   = 0;
reg  [1:0] key_phase = 0;
reg [15:0] key_word;

assign active = ioctl_download | pending | ddr_we | |key_phase;

always @(posedge clk) begin
	key_wr <= 0;

	if (~ddr_busy) ddr_we <= 0;

	// second byte of a key word
	if (key_phase == 2'd1) begin
		key_wr    <= 1;
		key_addr  <= key_addr + 1'd1;
		key_data  <= key_word[15:8];
		key_phase <= 0;
		ioctl_wait <= 0;
	end

	if (ioctl_download & ioctl_wr) begin
		if (ioctl_addr >= 27'h100000 && ioctl_addr < 27'h180000) begin
			// flash part of the bundle: skipped, the flash lives in the save area (l2_cache)
		end
		else if (ioctl_addr < 27'h100000) begin
			ddr_addr <= DDR_BASE + {4'd0, ioctl_addr[23:3]};
			ddr_din  <= {4{ioctl_dout}};
			ddr_be   <= 8'b11 << {ioctl_addr[2:1], 1'b0};
			pending  <= 1;
			ioctl_wait <= 1;
		end
		else if (ioctl_addr < 27'h1800C0) begin
			key_wr    <= 1;
			key_addr  <= ioctl_addr[7:0];
			key_data  <= ioctl_dout[7:0];
			key_word  <= ioctl_dout;
			key_phase <= 2'd1;
			ioctl_wait <= 1;
		end
	end

	if (pending & ~ddr_we & ~ddr_busy) begin
		ddr_we     <= 1;
		pending    <= 0;
	end

	// release the HPS once the DDR write has been accepted
	if (ioctl_wait & ~pending & ~(ddr_we & ddr_busy) & ~|key_phase & ~(ioctl_download & ioctl_wr)) ioctl_wait <= 0;
end

endmodule


module l2_cache #(parameter ADDRBITS = 24)
(
	input         CLK,
	input         RESET,

	input         DISABLE,

	// CPU bus, master, 32bit
	input  [29:0] CPU_ADDR,
	input  [31:0] CPU_DIN,
	output [31:0] CPU_DOUT,
	output        CPU_DOUT_READY,
	input   [3:0] CPU_BE,
	input   [3:0] CPU_BURSTCNT,
	output        CPU_BUSY,
	input         CPU_RD,
	input         CPU_WE,

	// DDR3 RAM, slave, 64bit
	output [ADDRBITS:0] DDRAM_ADDR,
	output [63:0] DDRAM_DIN,
	input  [63:0] DDRAM_DOUT,
	input         DDRAM_DOUT_READY,
	output  [7:0] DDRAM_BE,
	output  [7:0] DDRAM_BURSTCNT,
	input         DDRAM_BUSY,
	output        DDRAM_RD,
	output        DDRAM_WE,

	// VGA bus, slave, 8bit
	output [16:0] VGA_ADDR,
	input   [7:0] VGA_DIN,
	output  [7:0] VGA_DOUT,
	input   [2:0] VGA_MODE,
	output        VGA_RD,
	output        VGA_WE,

	input   [5:0] VGA_WR_SEG,
	input   [5:0] VGA_RD_SEG,
	input         VGA_FB_EN,

	input         uma_ram,

	// Merit Megatouch XL I/O card: bank shown in the 64KB window at 0xD0000
	input   [4:0] merit_bank,

	input         remote_en,        // OSD "Tablet remote"
	input  [63:0] remote_fb,        // framebuffer description, copied to the header (word 2)
	input         pal_we,           // VGA DAC palette write (also copied for the remote)
	input   [7:0] pal_a,
	input  [17:0] pal_d,            // {R, G, B}, 6 bits each
	input         aud_stb,          // codec played a sample (aud_l/aud_r valid)
	input  [15:0] aud_l,
	input  [15:0] aud_r,
	input  [15:0] aud_rate,

	// debug trap: who writes zero over the timer vector (INT 08h at 0:20h)?
	input  [31:0] dbg_eip,
	input  [31:0] dbg_cs_base,
	input         dbg_pg,
	input         dbg_dma,
	input  [23:0] dbg_dma_address,

	// event log: CPU exceptions (hardware faults, not IRQs or INT n)
	input         ev_exc,
	input  [31:0] ev_exc_eip,
	input  [31:0] ev_exc_info,      // {src[4:0], push_error, soft_int, soft_int_ib, vector[7:0], error_code[15:0]}
	input         ev_fpu_busy,
	input  [31:0] ev_cr2
);


// cache settings
localparam LINES         = 128;
localparam LINESIZE      = 8;
localparam ASSOCIATIVITY = 2;   // Megatouch: 2-way to make room for the x87 FPU	

// cache control
localparam ASSO_BITS     = $clog2(ASSOCIATIVITY);
localparam LINESIZE_BITS = $clog2(LINESIZE);
localparam LINE_BITS     = $clog2(LINES);
localparam RAMSIZEBITS   = $clog2(LINESIZE * LINES);

localparam LINEMASKLSB   = $clog2(LINESIZE);
localparam LINEMASKMSB   = LINEMASKLSB + $clog2(LINES) - 1;

reg    [ASSOCIATIVITY-1:0]      tags_dirty_in;
reg    [ASSOCIATIVITY-1:0]      tags_dirty_out;
wire   [ADDRBITS-RAMSIZEBITS:0] tags_read[0:ASSOCIATIVITY-1];
reg                             update_tag_we;
reg    [LINE_BITS-1:0]          update_tag_addr;

reg    [ASSO_BITS-1:0] LRU_in [0:ASSOCIATIVITY-1];
reg    [ASSO_BITS-1:0] LRU_out[0:ASSOCIATIVITY-1];
reg                             LRU_we;
reg    [LINE_BITS-1:0]          LRU_addr;

localparam [3:0]
   START         = 0,
	IDLE          = 1,
	WRITEONE      = 2,
	READONE       = 3,
	FILLCACHE     = 4,
	READCACHE_OUT = 5,
	VGAREAD       = 6,
	VGAWAIT       = 7,
	VGABYTECHECK  = 8,
	VGAWRITE      = 9,
	ERASE         = 10,
	DBGWRITE      = 11,
	AUDWRITE      = 12,
	PALWRITE      = 13;

// memory
wire              [31:0] readdata_cache[0:ASSOCIATIVITY-1];
reg      [ASSO_BITS-1:0] cache_mux;

reg    [RAMSIZEBITS-1:0] memory_addr_b;
reg               [63:0] memory_datain;
reg  [0:ASSOCIATIVITY-1] memory_we;
reg                [7:0] memory_be;
reg  [LINESIZE_BITS-1:0] fillcount;

reg   [3:0] state;

reg  [ADDRBITS:0] read_addr;
reg         [3:0] burst_left;

reg         force_fetch;
reg         force_next;

reg         data64_high;

// internal mux
reg         ram_dout_ready;
reg   [7:0] ram_burstcnt;
reg [ADDRBITS:0] ram_addr;
reg         ram_rd;
reg  [63:0] ram_din;
reg   [7:0] ram_be;
reg         ram_we;

reg         shr_rgn_en;
reg         read_behind;

// AMD 29F040 flash of the Megatouch I/O card (banks 16..23 of the D0000 window)
reg   [2:0] flash_cyc;
reg         flash_id;           // autoselect mode: reads return manufacturer/device ID
reg         flash_armed;        // next write to the flash is program data
reg         read_id;
reg  [ADDRBITS:0] erase_base;
reg  [16:0] erase_cnt, erase_end;
reg  [63:0] erase_data;
reg         inv_rd;

reg         vga_ram;
reg  [31:0] vga_data;
reg  [31:0] vga_data_r;
reg   [3:0] vga_be;
reg   [2:0] vga_bcnt;
reg   [1:0] vga_ba;
reg         vga_wr;
reg         vga_re;
reg  [14:0] vga_wa;
reg   [1:0] vga_mask;
reg   [1:0] vga_cmp;
reg  [31:0] vga_next_data;
reg   [3:0] vga_next_be;
reg         vgabusy;

reg  [29:0] CPU_ADDR_1;
reg  [31:0] CPU_DIN_1;
reg         CPU_WE_1;

reg         RESET_1;
reg         RESET_2;

assign DDRAM_BURSTCNT = ram_burstcnt;
assign DDRAM_ADDR     = ram_addr;
assign DDRAM_RD       = ram_rd;
assign DDRAM_DIN      = ram_din;
assign DDRAM_BE       = ram_be;
assign DDRAM_WE       = ram_we;

assign CPU_BUSY       = (state == IDLE) ? DDRAM_BUSY : (vgabusy | ram_we);
assign CPU_DOUT       = vga_ram ? vga_data_r : (readdata_cache[cache_mux] ^ {32{inv_rd}});
assign CPU_DOUT_READY = ram_dout_ready;

assign VGA_DOUT       = vga_data[7:0];
assign VGA_WE         = vga_wr & vga_be[0];
assign VGA_RD         = vga_re & vga_be[0];
assign VGA_ADDR       = {vga_wa, vga_ba};

always @(posedge CLK) begin
	case (VGA_MODE)
		3'b100:		// 128K
			begin
				vga_mask <= 2'b00;
				vga_cmp  <= 2'b00;
			end
		
		3'b101:		// lower 64K
			begin
				vga_mask <= 2'b10;
				vga_cmp  <= 2'b00;
			end
		
		3'b110:		// 3rd 32K
			begin
				vga_mask <= 2'b11;
				vga_cmp  <= 2'b10;
			end
		
		3'b111:		// top 32K
			begin
				vga_mask <= 2'b11;
				vga_cmp  <= 2'b11;
			end
		
		default :	// disable VGA RAM
			begin
				vga_mask <= 2'b00;
				vga_cmp  <= 2'b11;
			end
	endcase
end

// Below 256MB, except the top 8MB: that area holds the VGA framebuffer (248-252MB) and the
// Megatouch I/O board ROM/flash image (252MB+). The PC is only told about 248MB, but a memory
// manager probing or clearing high memory must not be able to overwrite these.
wire ram_rgn = !CPU_ADDR[29:ADDRBITS+2] && !(&CPU_ADDR[ADDRBITS+1:ADDRBITS-3]);
wire rom_rgn = uma_ram ? (CPU_ADDR[ADDRBITS+1:14] == 'hC) || (CPU_ADDR[ADDRBITS+1:14] == 'hF)  // = 0xC0000-0xCFFFF (VGA-ROM), 0xD0000-0xEFFFF (UMA RAM), 0xF0000-0xFFFFF (BIOS-ROM)
                       : (CPU_ADDR[ADDRBITS+1:16] == 'h3);                                     // = 0xC0000-0xFFFFF (VGA-ROM...BIOS-ROM) (UMA RAM disabled)
wire vga_rgn = (CPU_ADDR[ADDRBITS+1:15] == 'h5)  && ((CPU_ADDR[14:13] & vga_mask) == vga_cmp); // = 0xA0000-0xBFFFF (VGA: exact region depends on VGA_MODE)
wire shr_rgn = (CPU_ADDR[ADDRBITS+1:11] == 'h67) && shr_rgn_en;                                // = 0xCE000-0xCFFFF (used by shared folder)
wire nvr_rgn = (CPU_ADDR[ADDRBITS+1:13] == 'h19);                                              // = 0xC8000-0xCFFFF (Merit I/O card battery-backed RAM, writable)
wire mrt_rgn = (CPU_ADDR[ADDRBITS+1:14] == 'hD);                                               // = 0xD0000-0xDFFFF (Merit I/O card banked ROM/flash window, read-only)

// Merit ROM/flash image lives in DDR at byte 0xFC00000 + bank*64KB (above the VGA framebuffer at 0xF800000-0xFBFFFFF,
// outside the CPU-visible RAM)
// Save area (persisted by the MiSTer save-state mechanism, CONF_STR SS3FD00000:90000), byte offsets in DDR:
//   0xFD00000 header (save counter, size), 0xFD08000 NVRAM (32KB), 0xFD10000 flash (512KB).
// It is stored inverted so that an all-zero area (no save file yet) reads as erased (0xFF).
wire [11:0] merit_seg = merit_bank[4] ? (12'hFD1 + merit_bank[2:0]) : {7'b1111110, merit_bank};
localparam [12:0] NVR_SEG = 13'h1FA1;
localparam [24:0] SAV_HDR = 25'h1FA0000;
// Only the header and NVRAM are written to the save file (64KB): the firmware writes it with O_SYNC in its
// main loop, and a 576KB write blocked it for 2-4 s, long enough for the DOS CD driver to fail (Critical Error).
// The flash stays in DDR for the session; the game rebuilds it from the CD at boot.
localparam [31:0] SAV_DWORDS = 32'h00003FFE;   // file size 0x10000 = (dwords + 2) * 4

// flash command decoding: byte lane, data and the low 15 address bits of a CPU write
wire        fl_bank = merit_bank[4];
// The command write is latched first (flc_*) and decoded on the next idle clock: decoding it
// straight from the CPU bus put the whole CPU address/byte-enable cone in front of the erase
// registers and limited clk_sys.
reg         flc_pend;
reg   [3:0] flc_be;
reg  [31:0] flc_din;
reg  [12:0] flc_addr;
reg  [11:0] flc_seg;
reg         erase_req, erase_chip;
reg  [11:0] erase_seg;
wire  [1:0] fl_lane = flc_be[0] ? 2'd0 : flc_be[1] ? 2'd1 : flc_be[2] ? 2'd2 : 2'd3;
wire  [7:0] fl_data = flc_din >> {fl_lane, 3'b000};
wire [14:0] fl_a15  = {flc_addr, fl_lane};
wire        fl_unl1 = (fl_data == 8'hAA) && (fl_a15 == 15'h5555);
wire        fl_unl2 = (fl_data == 8'h55) && (fl_a15 == 15'h2AAA);
wire        sav_rgn = nvr_rgn | (mrt_rgn & fl_bank);

// ask the firmware to write the save file: some seconds after the last NVRAM change (or ~1 min if writes
// keep coming), but not more than once every ~5 min (each save stalls the firmware and shows an OSD message)
reg         sav_dirty;
reg         sav_req;
reg  [31:0] sav_cnt = 0;
reg  [26:0] sav_idle;
reg  [30:0] sav_age;
reg  [32:0] sav_gap = {33{1'b1}};
wire        sav_start = (state == IDLE) && !DDRAM_BUSY && !CPU_RD && !CPU_WE && sav_req;
always @(posedge CLK) begin
	if (RESET) begin
		sav_dirty <= 1'b0;
		sav_req   <= 1'b0;
	end
	else begin
		if (~&sav_idle) sav_idle <= sav_idle + 1'd1;
		if (~&sav_age)  sav_age  <= sav_age  + 1'd1;
		if (~&sav_gap)  sav_gap  <= sav_gap  + 1'd1;
		if (sav_dirty && &sav_gap && (&sav_idle || &sav_age)) sav_req <= 1'b1;
		if (state == IDLE && !DDRAM_BUSY && CPU_WE && ram_rgn && nvr_rgn) begin
			if (!sav_dirty) sav_age <= 0;
			sav_dirty <= 1'b1;
			sav_idle  <= 0;
		end
		if (sav_start) begin
			sav_req   <= 1'b0;
			sav_dirty <= 1'b0;
			sav_cnt   <= sav_cnt + 1'd1;
			sav_gap   <= 0;
		end
	end
end

wire [7:0] be64 = CPU_ADDR[0] ? {CPU_BE, 4'h0} : {4'h0, CPU_BE};


`ifdef MEGATOUCH_TRAP
// ---- debug trap (written to DDR byte 0xFF80000, outside the PC RAM)
// word 0: magic 'TRAP' + number of writes seen after the trap, word 1: {cs_base, eip}, word 2: flags,
// word 3: {data, 2'b0, addr}, words 4..19: last 8 writes before (and including) the trap: {eip}, {flags, addr}
localparam [24:0] DBG_BASE = 25'h1FF0000;
wire        dbg_wr  = (state == IDLE) && !DDRAM_BUSY && CPU_WE;
wire [31:0] dbg_bm  = {{8{CPU_BE[3]}}, {8{CPU_BE[2]}}, {8{CPU_BE[1]}}, {8{CPU_BE[0]}}};
reg         dbg_trapped = 0, dbg_dumped = 0;
reg  [31:0] dbg_t_eip, dbg_t_cs, dbg_t_data, dbg_after;
reg  [29:0] dbg_t_addr;
reg   [3:0] dbg_t_be;
reg         dbg_t_pg, dbg_t_dma;
reg  [23:0] dbg_t_dmaa;
reg  [31:0] dbg_h_eip [0:7];
reg  [35:0] dbg_h_inf [0:7];      // {dma, be[3:0], ...addr}
reg   [4:0] dbg_idx;
integer     dbg_k;
always @(posedge CLK) begin
	if (RESET) begin
		dbg_trapped <= 0;
		dbg_after   <= 0;
	end
	else if (dbg_wr) begin
		if (!dbg_trapped) begin
			for (dbg_k = 7; dbg_k > 0; dbg_k = dbg_k - 1) begin
				dbg_h_eip[dbg_k] <= dbg_h_eip[dbg_k-1];
				dbg_h_inf[dbg_k] <= dbg_h_inf[dbg_k-1];
			end
			dbg_h_eip[0] <= dbg_eip;
			dbg_h_inf[0] <= {1'b0, dbg_dma, CPU_BE, CPU_ADDR};
			if (CPU_ADDR == 30'h8 && CPU_BE != 4'h0 && (CPU_DIN & dbg_bm) == 32'd0) begin
				dbg_trapped <= 1;
				dbg_t_eip   <= dbg_eip;
				dbg_t_cs    <= dbg_cs_base;
				dbg_t_pg    <= dbg_pg;
				dbg_t_dma   <= dbg_dma;
				dbg_t_dmaa  <= dbg_dma_address;
				dbg_t_addr  <= CPU_ADDR;
				dbg_t_data  <= CPU_DIN;
				dbg_t_be    <= CPU_BE;
			end
		end
		else if (~&dbg_after) dbg_after <= dbg_after + 1'd1;
	end
end

reg [63:0] dbg_word;
always @(*) begin
	case (dbg_idx)
		0: dbg_word = {dbg_after, 32'h50415254};
		1: dbg_word = {dbg_t_cs, dbg_t_eip};
		2: dbg_word = {8'd0, dbg_t_dmaa, 24'd0, 2'b00, dbg_t_pg, dbg_t_dma, dbg_t_be};
		3: dbg_word = {dbg_t_data, 2'b00, dbg_t_addr};
		default: dbg_word = (dbg_idx[0]) ? {28'd0, dbg_h_inf[(dbg_idx-5'd4)>>1]} : {32'd0, dbg_h_eip[(dbg_idx-5'd4)>>1]};
	endcase
end
`elsif MEGATOUCH_EVLOG
// ---- exception event log in DDR (byte 0xFF80000 = HPS phys 0x3FF80000)
// word 0: {drops[15:0], 'EV', count[31:0]} (written after every entry)
// entry n at words 4 + 4*(n % 4096): {info, eip}, {fpu_busy, timestamp[30:0], cs_base}, {32'd0, cr2}, {32'd0, n}
// info = {src[4:0], push_error, soft_int, soft_int_ib, vector[7:0], error_code[15:0]}
// cr2 is sampled when the entry is written (a few clocks after the exception).
localparam [24:0] DBG_BASE = 25'h1FF0000;
localparam  [4:0] DBG_N    = 5'd5;
reg  [31:0] ev_ts = 0;
reg [127:0] ev_q;
reg         ev_v = 0;
reg  [31:0] ev_count = 0;
reg  [15:0] ev_drop = 0;
reg         dbg_dumped = 1'b0;
reg   [4:0] dbg_idx;
wire        dbg_trapped = ev_v;
wire        ev_pop = (state == DBGWRITE) && !DDRAM_BUSY && (dbg_idx == DBG_N);
always @(posedge CLK) begin
	ev_ts <= ev_ts + 1'd1;
	if (RESET) begin
		ev_v     <= 1'b0;
		ev_count <= 32'd0;
		ev_drop  <= 16'd0;
	end
	else begin
		if (ev_pop) begin
			ev_v     <= 1'b0;
			ev_count <= ev_count + 1'd1;
		end
		if (ev_exc) begin
			if (!ev_v || ev_pop) begin
				ev_v <= 1'b1;
				ev_q <= {ev_fpu_busy, ev_ts[30:0], dbg_cs_base, ev_exc_info, ev_exc_eip};
			end
			else if (~&ev_drop) ev_drop <= ev_drop + 1'd1;
		end
	end
end
wire [24:0] ev_slot = DBG_BASE + 25'd4 + {11'd0, ev_count[11:0], 2'b00};
reg  [63:0] dbg_word;
reg  [24:0] dbg_addr;
always @(*) begin
	case (dbg_idx)
		0: begin dbg_word = ev_q[63:0];              dbg_addr = ev_slot; end
		1: begin dbg_word = ev_q[127:64];            dbg_addr = ev_slot + 25'd1; end
		2: begin dbg_word = {32'd0, ev_cr2};         dbg_addr = ev_slot + 25'd2; end
		3: begin dbg_word = {32'd0, ev_count};       dbg_addr = ev_slot + 25'd3; end
		default: begin dbg_word = {ev_drop, 16'h4556, ev_count + 1'd1}; dbg_addr = DBG_BASE; end
	endcase
end
`else
wire dbg_trapped = 1'b0;
reg  dbg_dumped  = 1'b0;
reg  [4:0] dbg_idx;
wire [63:0] dbg_word = 64'd0;
localparam [24:0] DBG_BASE = 25'h1FF0000;
`endif
`ifndef MEGATOUCH_EVLOG
localparam  [4:0] DBG_N    = 5'd20;
wire [24:0] dbg_addr = DBG_BASE + dbg_idx;
`endif

// ---- tablet remote audio tap, read by the ARM (HPS phys 0x3FE00000):
//   byte 0xFE00000 ring of 16384 64-bit words, each two stereo samples {r1, l1, r0, l0} (16-bit signed)
//   byte 0xFE20000 header word 0: {'MTAU', words written (monotonic, ring index = count % 16384)}
//   byte 0xFE20008 header word 1: {heartbeat[23:0], flags[7:0] (bit0 remote on), dropped[15:0], rate[15:0]}
//   byte 0xFE20010 header word 2: {fb_en, 4'd0, fb_fmt[2:0] (011 8bpp, 100 16bpp), height[11:0], width[11:0],
//                                  fb_base[31:0] (HPS address of the displayed picture)}
//   byte 0xFE20018 header word 3: {'MPAL', palette copies completed}
//   byte 0xFE21000 VGA palette, 256 x 32-bit {14'd0, R6, G6, B6}; rewritten after every change of the DAC
//                  (one 64-bit word per free memory slot), the count in word 3 goes up when a copy is done
// Data is written before the header, so everything up to the count is valid. With the remote off only
// the header is written (heartbeat, ~every 19 ms at 56 MHz) so the ARM service can see the switch.
localparam [24:0] AUD_RING = 25'h1FC0000;
localparam [24:0] AUD_HDR  = 25'h1FC4000;
reg  [31:0] aud_half;
reg         aud_odd = 1'b0;
reg  [63:0] aud_word;
reg         aud_pend = 1'b0, aud_data = 1'b0;
reg  [31:0] aud_count = 0;
reg  [15:0] aud_drop = 0;
reg  [23:0] aud_hb = 0;
reg  [19:0] aud_tmr = 0;
reg   [2:0] aud_idx;
wire        aud_start = (state == IDLE) && !DDRAM_BUSY && !CPU_RD && !CPU_WE && aud_pend &&
                        !sav_start && !erase_req && !flc_pend && !(dbg_trapped && !dbg_dumped);
wire        aud_done  = (state == AUDWRITE) && !DDRAM_BUSY && (aud_idx == 3'd4);
always @(posedge CLK) begin
	aud_tmr <= aud_tmr + 1'd1;
	if (aud_done) begin
		aud_pend <= 1'b0;
		if (aud_data) aud_count <= aud_count + 1'd1;
	end
	if (aud_stb && remote_en) begin
		aud_odd <= ~aud_odd;
		if (!aud_odd) aud_half <= {aud_r, aud_l};
		else if (aud_pend && !aud_done) aud_drop <= aud_drop + 1'd1;
		else begin
			aud_word <= {aud_r, aud_l, aud_half};
			aud_data <= 1'b1;
			aud_pend <= 1'b1;
			aud_tmr  <= 0;
		end
	end
	else if (&aud_tmr && !aud_pend) begin           // heartbeat: header only
		aud_data <= 1'b0;
		aud_pend <= 1'b1;
		aud_hb   <= aud_hb + 1'd1;
	end
end

// palette copy for the remote: entries in two RAMs (even/odd) so that one 64-bit word = two entries
localparam [24:0] PAL_TAB = 25'h1FC4200;
localparam [24:0] PAL_HDR = 25'h1FC4003;
reg  [17:0] pal_even [0:127];
reg  [17:0] pal_odd  [0:127];
reg  [17:0] pal_eq, pal_oq;
reg         pal_dirty = 1'b0, pal_busy = 1'b0;
reg   [7:0] pal_step;                // 0..127: table words, 128: header
reg  [31:0] pal_seq = 0;
reg         pal_ph;
reg         remote_en_d = 1'b0;
always @(posedge CLK) begin
	if (pal_we & ~pal_a[0]) pal_even[pal_a[7:1]] <= pal_d;
	if (pal_we &  pal_a[0]) pal_odd [pal_a[7:1]] <= pal_d;
	pal_eq <= pal_even[pal_step[6:0]];
	pal_oq <= pal_odd [pal_step[6:0]];
end
wire        pal_start = (state == IDLE) && !DDRAM_BUSY && !CPU_RD && !CPU_WE && pal_busy && !aud_pend &&
                        !sav_start && !erase_req && !flc_pend && !(dbg_trapped && !dbg_dumped);
wire        pal_done  = (state == PALWRITE) && !DDRAM_BUSY && pal_ph;
always @(posedge CLK) begin
	remote_en_d <= remote_en;
	if ((pal_we || (remote_en && !remote_en_d)) && remote_en) pal_dirty <= 1'b1;   // also on switching it on
	if (!pal_busy && pal_dirty && !pal_we) begin
		pal_busy  <= 1'b1;
		pal_dirty <= 1'b0;
		pal_step  <= 8'd0;
	end
	if (pal_done) begin
		if (pal_step == 8'd128) begin
			pal_busy <= 1'b0;
			pal_seq  <= pal_seq + 1'd1;
		end
		else pal_step <= pal_step + 1'd1;
	end
end

always @(posedge CLK) begin
	reg [ASSO_BITS:0] i;
	reg [ASSO_BITS-1:0] match;
	
	ram_dout_ready <= 1'b0;
	memory_we      <= {ASSOCIATIVITY{1'b0}};
	
	RESET_1 <= RESET;
	RESET_2 <= RESET_1;

	if (RESET_1 && ~RESET_2) begin
		state           <= START;
		update_tag_addr <= {LINE_BITS{1'b0}};
		update_tag_we   <= 1'b1;
		tags_dirty_in   <= {ASSOCIATIVITY{1'b1}};
		shr_rgn_en      <= 1'b0;
		vgabusy         <= 1'b0;
		flash_cyc       <= 3'd0;
		flash_id        <= 1'b0;
		flash_armed     <= 1'b0;
		flc_pend        <= 1'b0;
		erase_req       <= 1'b0;
		dbg_dumped      <= 1'b0;
	end
	else begin
		
		if (~DDRAM_BUSY) begin
			ram_rd <= 1'b0;
			ram_we <= 1'b0;
		end

		// LRU update after read
		LRU_we <= ram_dout_ready && ~LRU_we;
		for (i = 0; i < ASSOCIATIVITY; i = i + 1'd1) begin
			LRU_in[i] <= LRU_out[i];
			if (cache_mux == i[ASSO_BITS-1:0]) begin
				match     = LRU_out[i];
				LRU_in[i] <= {ASSO_BITS{1'b0}};
			end
		end
		for (i = 0; i < ASSOCIATIVITY; i = i + 1'd1) begin
			if (LRU_out[i] < match) begin
				LRU_in[i] <= LRU_out[i] + 1'd1;
			end
		end

		if (CPU_WE_1 && (CPU_ADDR_1 == 'h33800) && (CPU_DIN_1[15:0] == 'hA345)) shr_rgn_en <= 1'b1;
		
		case (state)
			
			START:
				begin
					update_tag_addr <= update_tag_addr + 1'd1;

					for (i = 0; i < ASSOCIATIVITY; i = i + 1'd1) begin
						LRU_in[i]    <= i[ASSO_BITS-1:0]; 
					end
					LRU_addr        <= update_tag_addr;
					LRU_we          <= 1'b1; 

					if (update_tag_addr == {LINE_BITS{1'b1}}) begin
						state         <= IDLE;
						update_tag_we <= 1'b0;
						vgabusy       <= 1'b0;   // end of a flash erase
					end
				end

			IDLE:
				begin
					vga_wr <= 1'b0;
					vga_re <= 1'b0;
					if (!DDRAM_BUSY) begin
						
						// for timing purposes, most registers are assigned without region checks
						CPU_ADDR_1    <= CPU_ADDR;
						CPU_DIN_1     <= CPU_DIN;
						CPU_WE_1      <= CPU_WE;

						ram_addr      <= CPU_ADDR[ADDRBITS+1:1];
						ram_burstcnt  <= 8'h01;
						read_addr     <= CPU_ADDR[ADDRBITS+1:1];
						burst_left    <= CPU_BURSTCNT;
						data64_high   <= CPU_ADDR[0];

						vga_wa        <= CPU_ADDR[14:0];
						vga_bcnt      <= 3;
						vga_next_data <= CPU_DIN;
						vga_next_be   <= CPU_BE;
						vga_ba        <= 2'b00;
						vga_be        <= CPU_BE;

						ram_din       <= {CPU_DIN, CPU_DIN} ^ {64{sav_rgn}};
						ram_be        <= be64;

						memory_datain <= {CPU_DIN, CPU_DIN} ^ {64{sav_rgn}};
						memory_be     <= be64;
						memory_addr_b <= CPU_ADDR[RAMSIZEBITS:1];

						read_behind   <= ~ram_rgn;
						read_id       <= mrt_rgn & fl_bank & flash_id;
						inv_rd        <= sav_rgn;
						force_fetch   <= shr_rgn | DISABLE;
						force_next    <= shr_rgn | DISABLE;

						if (CPU_RD) begin
							state     <= READONE;
							if (vga_rgn & ram_rgn) begin
								if(VGA_FB_EN) begin
									ram_addr[24:13]  <= {6'b111110, VGA_RD_SEG};
									read_addr[24:13] <= {6'b111110, VGA_RD_SEG};
								end
								else begin
									vga_re  <= 1'b1;
									state   <= VGAWAIT;
								end
							end
							else if (mrt_rgn & ram_rgn) begin
								ram_addr[24:13]  <= merit_seg;
								read_addr[24:13] <= merit_seg;
							end
							else if (nvr_rgn & ram_rgn) begin
								ram_addr[24:12]  <= NVR_SEG;
								read_addr[24:12] <= NVR_SEG;
							end
						end
						else if (CPU_WE & ((~rom_rgn & ~mrt_rgn) | shr_rgn | nvr_rgn | (mrt_rgn & fl_bank & flash_armed)) & ram_rgn) begin
							if (mrt_rgn) begin                  // flash program: write into the image
								ram_addr[24:13]  <= merit_seg;
								read_addr[24:13] <= merit_seg;
							end
							if (nvr_rgn) begin
								ram_addr[24:12]  <= NVR_SEG;
								read_addr[24:12] <= NVR_SEG;
							end
							if (vga_rgn) begin
								if(VGA_FB_EN) begin
									ram_addr[24:13]  <= {6'b111110, VGA_WR_SEG};
									read_addr[24:13] <= {6'b111110, VGA_WR_SEG};
									ram_we  <= 1'b1;
									state   <= WRITEONE;
								end
								else begin
									vgabusy <= 1'b1;
									state   <= VGABYTECHECK;
								end
							end
							else begin
								ram_we  <= 1'b1;
								state   <= WRITEONE;
							end
						end

						if (dbg_trapped && !dbg_dumped && !CPU_RD && !CPU_WE && !sav_start) begin
							dbg_dumped <= 1'b1;
							dbg_idx    <= 5'd0;
							vgabusy    <= 1'b1;
							state      <= DBGWRITE;
						end

						if (pal_start) begin                 // tablet remote palette: one table word or the header
							pal_ph  <= 1'b0;
							vgabusy <= 1'b1;
							state   <= PALWRITE;
						end

						if (aud_start) begin                 // tablet remote audio: sample word and header
							aud_idx <= aud_data ? 3'd0 : 3'd1;
							vgabusy <= 1'b1;
							state   <= AUDWRITE;
						end

						if (sav_start) begin                 // save header: new counter makes the firmware write the file
							erase_base <= SAV_HDR;
							erase_data <= {SAV_DWORDS, sav_cnt + 1'd1};
							erase_end  <= 17'd1;
							erase_cnt  <= 17'd0;
							vgabusy    <= 1'b1;
							state      <= ERASE;
						end

						// 29F040 command sequences (writes into banks 16..23 that are not program data):
						// decode the command latched on an earlier clock
						if (flc_pend) begin
							flc_pend <= 1'b0;
							if (fl_data == 8'hF0) begin                        // reset / read array
								flash_cyc <= 3'd0;
								flash_id  <= 1'b0;
							end
							else case (flash_cyc)
								0: flash_cyc <= fl_unl1 ? 3'd1 : 3'd0;
								1: flash_cyc <= fl_unl2 ? 3'd2 : 3'd0;
								2: begin
									flash_cyc <= 3'd0;
									if (fl_a15 == 15'h5555) begin
										if (fl_data == 8'h90) flash_id    <= 1'b1;  // autoselect
										if (fl_data == 8'hA0) flash_armed <= 1'b1;  // program
										if (fl_data == 8'h80) flash_cyc   <= 3'd3;  // erase setup
									end
								end
								3: flash_cyc <= fl_unl1 ? 3'd4 : 3'd0;
								4: flash_cyc <= fl_unl2 ? 3'd5 : 3'd0;
								5: begin
									flash_cyc <= 3'd0;
									if (fl_data == 8'h30) begin                // sector erase: the 64KB bank
										erase_req  <= 1'b1;
										erase_chip <= 1'b0;
										erase_seg  <= flc_seg;
									end
									else if (fl_data == 8'h10 && fl_a15 == 15'h5555) begin  // chip erase
										erase_req  <= 1'b1;
										erase_chip <= 1'b1;
									end
								end
								default: flash_cyc <= 3'd0;
							endcase
						end

						// a new command write: latch it (program data goes to RAM above)
						if (CPU_WE & mrt_rgn & fl_bank & ram_rgn) begin
							flash_armed <= 1'b0;
							if (~flash_armed) begin
								flc_pend <= 1'b1;
								flc_be   <= CPU_BE;
								flc_din  <= CPU_DIN;
								flc_addr <= CPU_ADDR[12:0];
								flc_seg  <= merit_seg;
							end
						end

						// start a requested erase once no CPU access is waiting
						if (erase_req && !flc_pend && !CPU_RD && !CPU_WE && !sav_start) begin
							erase_req  <= 1'b0;
							erase_base <= erase_chip ? {12'hFD1, 13'd0} : {erase_seg, 13'd0};
							erase_data <= 64'd0;
							erase_end  <= erase_chip ? 17'd65536 : 17'd8192;
							erase_cnt  <= 17'd0;
							vgabusy    <= 1'b1;
							state      <= ERASE;
						end
					end
				end
			
			WRITEONE:
				begin
					state <= IDLE;
					for (i = 0; i < ASSOCIATIVITY; i = i + 1'd1) begin
						if (~tags_dirty_out[i]) begin
							if (tags_read[i] == read_addr[ADDRBITS:RAMSIZEBITS]) memory_we[i] <= 1'b1;
						end
					end
				end
			
			READONE:
				begin
					vga_ram         <= read_behind | read_id;		// use fake vga response for reading behind available ram
					vga_data_r      <= read_id ? 32'h0000A401 : 32'd0;  // 29F040 autoselect: AMD (01), Am29F040 (A4)
					state           <= FILLCACHE;
					ram_rd          <= 1'b1;
					ram_addr        <= {read_addr[ADDRBITS:LINESIZE_BITS], {LINESIZE_BITS{1'b0}}};
					ram_be          <= 8'h00;
					ram_burstcnt    <= LINESIZE[7:0];
					fillcount       <= 0;
					memory_addr_b   <= {read_addr[RAMSIZEBITS - 1:LINESIZE_BITS], {LINESIZE_BITS{1'b0}}};
					tags_dirty_in   <= tags_dirty_out;
					update_tag_addr <= read_addr[LINEMASKMSB:LINEMASKLSB];
					update_tag_we   <= 1'b0;
					LRU_addr        <= read_addr[LINEMASKMSB:LINEMASKLSB];

					if (force_fetch) force_next <= ~force_next;

					if (~force_next) begin
						for (i = 0; i < ASSOCIATIVITY; i = i + 1'd1) begin
							if (~tags_dirty_out[i]) begin
								if (tags_read[i] == read_addr[ADDRBITS:RAMSIZEBITS]) begin
									ram_rd         <= 1'b0;
									cache_mux      <= i[ASSO_BITS-1:0];
									ram_dout_ready <= 1'b1;
									if (burst_left > 1) begin
										state       <= READONE;
										burst_left  <= burst_left - 1'd1;
										data64_high <= ~data64_high;
										if (data64_high) read_addr <= read_addr + 1'd1;
									end
									else begin
										state <= IDLE;
									end
								end
							end
						end
					end
					else begin
						tags_dirty_in <= {ASSOCIATIVITY{1'b1}};
						update_tag_we <= 1'b1;
					end
				end
			
			FILLCACHE:
				begin
					for (i = 0; i < ASSOCIATIVITY; i = i + 1'd1) begin
						if (LRU_out[i] == {ASSO_BITS{1'b1}} ) cache_mux <= i[ASSO_BITS-1:0]; 
					end

					if (DDRAM_DOUT_READY) begin
						memory_datain        <= DDRAM_DOUT;
						memory_we[cache_mux] <= 1'b1;
						memory_be            <= 8'hFF;

						tags_dirty_in[cache_mux] <= 1'b0;

						if (fillcount > 0) memory_addr_b <= memory_addr_b + 1'd1;
						if (fillcount < LINESIZE - 1) fillcount <= fillcount + 1'd1;
						else begin 
							state         <= READCACHE_OUT;
							update_tag_we <= 1'b1;
						end
					end
				end
			
			VGAWAIT:
				state <= VGAREAD;
			
			VGAREAD:
				begin
					vga_ram  <= 1'b1;
					vga_bcnt <= vga_bcnt - 1'd1;
					vga_be   <= {1'b0, vga_be[3:1]};
					vga_ba   <= vga_ba + 1'd1;
					vga_data <= {VGA_DIN, vga_data[31:8]};
					state    <= VGAWAIT;

					if (!vga_bcnt) begin
						ram_dout_ready <= 1'b1;
						vga_data_r     <= {VGA_DIN, vga_data[31:8]};
						if (burst_left > 1) begin
							vga_wa      <= vga_wa + 1'd1;
							vga_ba      <= 2'b00;
							vga_bcnt    <= 3;
							vga_be      <= 4'b1111;
							burst_left  <= burst_left - 1'd1;
						end
						else begin
							state <= IDLE;
						end
					end
				end
			
			VGABYTECHECK:
				begin
					state  <= VGAWRITE;
					vga_wr <= 1'b1;
					if (!vga_next_be[2:0]) begin
						vga_data <= {24'h000000, vga_next_data[31:24]};
						vga_be   <= {3'b000, vga_next_be[3]};
						vga_ba   <= 2'b11;
					end
					else if (!vga_next_be[1:0]) begin
						vga_data <= {16'h0000, vga_next_data[31:16]};
						vga_be   <= {2'b00, vga_next_be[3:2]};
						vga_ba   <= 2'b10;
					end
					else if (!vga_next_be[0]) begin
						vga_data <= {8'h00, vga_next_data[31:8]};
						vga_be   <= {1'b0, vga_next_be[3:1]};
						vga_ba   <= 2'b01;
					end
					else begin
						vga_data <= vga_next_data;
						vga_be   <= vga_next_be;
						vga_ba   <= 2'b00;
					end
				end

			VGAWRITE:
				begin
					vga_bcnt   <= vga_bcnt - 1'd1;
					vga_be     <= {1'b0, vga_be[3:1]};
					vga_ba     <= vga_ba + 1'd1;
					vga_data   <= {8'h00, vga_data[31:8]};
					if (!vga_be[3:1]) begin
						state   <= IDLE;
						vgabusy <= 1'b0;
					end
				end

			// fill a flash sector (or the whole chip) with 0xFF, then invalidate the cache via START
			DBGWRITE:
				if (!DDRAM_BUSY) begin
					if (dbg_idx == DBG_N) begin
						state   <= IDLE;
						vgabusy <= 1'b0;
`ifdef MEGATOUCH_EVLOG
						dbg_dumped <= 1'b0;              // ready for the next entry
`endif
					end
					else begin
						ram_addr     <= dbg_addr;
						ram_din      <= dbg_word;
						ram_be       <= 8'hFF;
						ram_burstcnt <= 8'h01;
						ram_we       <= 1'b1;
						dbg_idx      <= dbg_idx + 1'd1;
					end
				end

			PALWRITE:
				if (!DDRAM_BUSY) begin
					if (pal_ph) begin
						state   <= IDLE;
						vgabusy <= 1'b0;
					end
					else begin
						ram_addr     <= (pal_step == 8'd128) ? PAL_HDR : (PAL_TAB + pal_step[6:0]);
						ram_din      <= (pal_step == 8'd128) ? {32'h4C41504D, pal_seq + 1'd1} :
						                                       {14'd0, pal_oq, 14'd0, pal_eq};
						ram_be       <= 8'hFF;
						ram_burstcnt <= 8'h01;
						ram_we       <= 1'b1;
						pal_ph       <= 1'b1;
					end
				end

			AUDWRITE:
				if (!DDRAM_BUSY) begin
					if (aud_idx == 3'd4) begin
						state   <= IDLE;
						vgabusy <= 1'b0;
					end
					else begin
						ram_addr     <= (aud_idx == 3'd0) ? (AUD_RING + aud_count[13:0]) : (AUD_HDR + aud_idx - 1'd1);
						ram_din      <= (aud_idx == 3'd0) ? aud_word :
						                (aud_idx == 3'd1) ? {32'h5541544D, aud_count + aud_data} :
						                (aud_idx == 3'd2) ? {aud_hb, 7'd0, remote_en, aud_drop, aud_rate} :
						                                    remote_fb;
						ram_be       <= 8'hFF;
						ram_burstcnt <= 8'h01;
						ram_we       <= 1'b1;
						aud_idx      <= aud_idx + 1'd1;
					end
				end

			ERASE:
				if (!DDRAM_BUSY) begin
					if (erase_cnt == erase_end) begin
						state           <= START;
						update_tag_addr <= {LINE_BITS{1'b0}};
						update_tag_we   <= 1'b1;
						tags_dirty_in   <= {ASSOCIATIVITY{1'b1}};
					end
					else begin
						ram_addr     <= erase_base + erase_cnt;
						ram_din      <= erase_data;
						ram_be       <= 8'hFF;
						ram_burstcnt <= 8'h01;
						ram_we       <= 1'b1;
						erase_cnt    <= erase_cnt + 1'd1;
					end
				end

			READCACHE_OUT:
				begin
					state         <= READONE;
					update_tag_we <= 1'b0;
				end
		endcase
	end
end

altdpram #(
	.indata_aclr("OFF"),
	.indata_reg("INCLOCK"),
	.intended_device_family("Cyclone V"),
	.lpm_type("altdpram"),
	.outdata_aclr("OFF"),
	.outdata_reg("UNREGISTERED"),
	.ram_block_type("MLAB"),
	.rdaddress_aclr("OFF"),
	.rdaddress_reg("UNREGISTERED"),
	.rdcontrol_aclr("OFF"),
	.rdcontrol_reg("UNREGISTERED"),
	.read_during_write_mode_mixed_ports("CONSTRAINED_DONT_CARE"),
	.width(ASSOCIATIVITY),
	.widthad(LINE_BITS),
	.width_byteena(1),
	.wraddress_aclr("OFF"),
	.wraddress_reg("INCLOCK"),
	.wrcontrol_aclr("OFF"),
	.wrcontrol_reg("INCLOCK")
)
dirtyram (
	.inclock(CLK),
	.outclock(CLK),
	
	.data(tags_dirty_in),
	.rdaddress(read_addr[LINEMASKMSB:LINEMASKLSB]),
	.wraddress(update_tag_addr),
	.wren(update_tag_we),
	.q(tags_dirty_out)
);

generate
	genvar i;
	for (i = 0; i < ASSOCIATIVITY; i = i + 1) begin : gcache
		altdpram #(
			.indata_aclr("OFF"),
			.indata_reg("INCLOCK"),
			.intended_device_family("Cyclone V"),
			.lpm_type("altdpram"),
			.outdata_aclr("OFF"),
			.outdata_reg("UNREGISTERED"),
			.ram_block_type("MLAB"),
			.rdaddress_aclr("OFF"),
			.rdaddress_reg("UNREGISTERED"),
			.rdcontrol_aclr("OFF"),
			.rdcontrol_reg("UNREGISTERED"),
			.read_during_write_mode_mixed_ports("CONSTRAINED_DONT_CARE"),
			.width(ADDRBITS - RAMSIZEBITS + 1),
			.widthad(LINE_BITS),
			.width_byteena(1),
			.wraddress_aclr("OFF"),
			.wraddress_reg("INCLOCK"),
			.wrcontrol_aclr("OFF"),
			.wrcontrol_reg("INCLOCK")
		)
		tagram (
			.inclock(CLK),
			.outclock(CLK),
			
			.data(read_addr[ADDRBITS:RAMSIZEBITS]),
			.rdaddress(read_addr[LINEMASKMSB:LINEMASKLSB]),
			.wraddress(read_addr[LINEMASKMSB:LINEMASKLSB]),
			.wren((state == READCACHE_OUT) && (cache_mux == i)),
			.q(tags_read[i])
		);

		altdpram #(
			.indata_aclr("OFF"),
			.indata_reg("INCLOCK"),
			.intended_device_family("Cyclone V"),
			.lpm_type("altdpram"),
			.outdata_aclr("OFF"),
			.outdata_reg("UNREGISTERED"),
			.ram_block_type("MLAB"),
			.rdaddress_aclr("OFF"),
			.rdaddress_reg("UNREGISTERED"),
			.rdcontrol_aclr("OFF"),
			.rdcontrol_reg("UNREGISTERED"),
			.read_during_write_mode_mixed_ports("CONSTRAINED_DONT_CARE"),
			.width(ASSO_BITS),
			.widthad(LINE_BITS),
			.width_byteena(1),
			.wraddress_aclr("OFF"),
			.wraddress_reg("INCLOCK"),
			.wrcontrol_aclr("OFF"),
			.wrcontrol_reg("INCLOCK")
		)
		LRUram (
			.inclock(CLK),
			.outclock(CLK),
			
			.data(LRU_in[i]),
			.rdaddress(LRU_addr),
			.wraddress(LRU_addr),
			.wren(LRU_we),
			.q(LRU_out[i])
		);
		
		altsyncram #(
			.address_aclr_b("NONE"),
			.address_reg_b("CLOCK0"),
			.byte_size(8),
			.clock_enable_input_a("BYPASS"),
			.clock_enable_input_b("BYPASS"),
			.clock_enable_output_b("BYPASS"),
			.intended_device_family("Cyclone V"),
			.lpm_type("altsyncram"),
			.numwords_a(2**RAMSIZEBITS),
			.numwords_b(2**(RAMSIZEBITS+1)),
			.operation_mode("DUAL_PORT"),
			.outdata_aclr_b("NONE"),
			.outdata_reg_b("UNREGISTERED"),
			.power_up_uninitialized("FALSE"),
			.read_during_write_mode_mixed_ports("DONT_CARE"),
			.widthad_a(RAMSIZEBITS),
			.widthad_b(RAMSIZEBITS+1),
			.width_a(64),
			.width_b(32),
			.width_byteena_a(8)
		)
		ram (
			.clock0 (CLK),

			.address_a(memory_addr_b),
			.byteena_a(memory_be),
			.data_a(memory_datain),
			.wren_a(memory_we[i]),

			.address_b({read_addr[RAMSIZEBITS - 1:0], data64_high}),
			.q_b(readdata_cache[i]),

			.aclr0(1'b0),
			.aclr1(1'b0),
			.addressstall_a(1'b0),
			.addressstall_b(1'b0),
			.byteena_b(1'b1),
			.clock1(1'b1),
			.clocken0(1'b1),
			.clocken1(1'b1),
			.clocken2(1'b1),
			.clocken3(1'b1),
			.data_b(32'b0),
			.eccstatus(),
			.q_a(),
			.rden_a(1'b1),
			.rden_b(1'b1),
			.wren_b(1'b0)
		);
	end
endgenerate 

endmodule

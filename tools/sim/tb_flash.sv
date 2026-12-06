`timescale 1ns/1ps
module tb;
reg clk=0; always #5 clk=~clk;
reg reset=0;
reg [29:0] addr; reg [31:0] din; reg [3:0] be; reg rd=0, we=0; reg [3:0] bc=1;
wire [31:0] dout; wire dready, busy;
wire [24:0] daddr; wire [63:0] ddin; wire [7:0] dbe, dbc; wire drd, dwe;
reg  [63:0] ddout; reg ddready=0; reg dbusy=0;
reg [4:0] bank = 5'd16;

l2_cache #(.ADDRBITS(24)) dut(.CLK(clk), .RESET(reset), .DISABLE(1'b0),
  .CPU_ADDR(addr), .CPU_DIN(din), .CPU_DOUT(dout), .CPU_DOUT_READY(dready), .CPU_BE(be), .CPU_BURSTCNT(bc),
  .CPU_BUSY(busy), .CPU_RD(rd), .CPU_WE(we),
  .DDRAM_ADDR(daddr), .DDRAM_DIN(ddin), .DDRAM_DOUT(ddout), .DDRAM_DOUT_READY(ddready), .DDRAM_BE(dbe),
  .DDRAM_BURSTCNT(dbc), .DDRAM_BUSY(dbusy), .DDRAM_RD(drd), .DDRAM_WE(dwe),
  .VGA_ADDR(), .VGA_DIN(8'h00), .VGA_DOUT(), .VGA_MODE(3'd0), .VGA_RD(), .VGA_WE(),
  .VGA_WR_SEG(6'd0), .VGA_RD_SEG(6'd0), .VGA_FB_EN(1'b0), .uma_ram(1'b0), .merit_bank(bank),
  .dbg_eip(32'h00C0FFEE), .dbg_cs_base(32'h00010000), .dbg_pg(1'b0), .dbg_dma(1'b0), .dbg_dma_address(24'h0));

// ---- DDR model: sparse 64-bit words, default = pattern, random busy
reg [63:0] mem [0:(1<<20)-1]; reg memv [0:(1<<20)-1];
integer q; initial for (q=0;q<(1<<20);q=q+1) memv[q]=0;
function [63:0] rdw(input [24:0] a); rdw = memv[a[19:0]] ? mem[a[19:0]] : {7'h55, a, 7'h2A, a}; endfunction
task automatic setw(input [24:0] a, input [63:0] d); begin mem[a[19:0]] = d; memv[a[19:0]] = 1; end endtask
integer rd_left=0; reg [24:0] rd_a; integer seed=1; integer writes=0;
always @(posedge clk) begin
  ddready <= 0;
  dbusy <= ($random(seed) & 7) == 0;
  if (!dbusy && dwe) begin
    reg [63:0] o; integer j; o = rdw(daddr);
    for (j=0;j<8;j=j+1) if (dbe[j]) o[j*8 +: 8] = ddin[j*8 +: 8];
    setw(daddr, o); writes = writes + 1;
  end
  if (!dbusy && drd && rd_left==0) begin rd_left = dbc; rd_a = daddr; end
  else if (rd_left>0) begin ddout <= rdw(rd_a); ddready <= 1; rd_a = rd_a + 1; rd_left = rd_left - 1; end
end

// ---- CPU side helpers (byte address in, like the game)
task automatic wr8(input [31:0] a, input [7:0] d);
  begin

    @(posedge clk); addr <= a[31:2]; be <= 4'b1 << a[1:0]; din <= {4{d}}; we <= 1;
    @(posedge clk); while (busy) @(posedge clk); we <= 0;
    repeat(3) @(posedge clk); while (busy) @(posedge clk);
  end
endtask
task automatic rd32(input [31:0] a, output [31:0] d);
  begin

    @(posedge clk); addr <= a[31:2]; be <= 4'hF; rd <= 1; bc <= 1;
    @(posedge clk); while (busy) @(posedge clk); rd <= 0;
    while (!dready) @(posedge clk); d = dout;
    repeat(2) @(posedge clk);
  end
endtask
task automatic fcmd(input [7:0] c);
  begin wr8(32'hD5555, 8'hAA); wr8(32'hD2AAA, 8'h55); wr8(32'hD5555, c); end
endtask

integer errors=0; reg [31:0] v; integer k, bad;
localparam [24:0] B16 = 25'h1FA2000, B17 = 25'h1FA4000, NVR = 25'h1FA1000, HDR = 25'h1FA0000;  // 64-bit word addresses
task automatic check(input [31:0] got, input [31:0] exp, input [8*40-1:0] what);
  begin if (got !== exp) begin errors=errors+1; $display("FAIL %0s: got %08X expected %08X", what, got, exp); end
        else $display("ok   %0s: %08X", what, got); end
endtask
initial begin
  repeat(5) @(posedge clk); reset = 1; repeat(5) @(posedge clk); reset = 0; repeat(400) @(posedge clk);   // START sweep
  // flash image pre-filled with 0xFF like the loader does (banks 16,17 first words)
  // save area as left by the firmware without a save file: zeros (stored inverted = erased)
  for (k=0;k<8192;k=k+1) begin setw(B16+k, 0); setw(B17+k, 0); end
  for (k=0;k<4096;k=k+1) setw(NVR+k, 0);
  setw(HDR, 64'h00000000FFFFFFFF);
  $display("start done, state=%0d", dut.state);
  // normal RAM still works
  wr8(32'h1000, 8'h5A); rd32(32'h1000, v); check(v & 32'hFF, 32'h5A, "RAM byte write/read");
  // top 8MB blocked
  wr8(32'h0F900000, 8'h77); rd32(32'h0F900000, v); check(v, 32'h0, "top 8MB reads 0, write dropped");
  // autoselect
  fcmd(8'h90); rd32(32'hD0000, v); check(v, 32'h0000A401, "autoselect ID");
  wr8(32'hD5555, 8'hF0); rd32(32'hD0000, v); check(v, 32'hFFFFFFFF, "after reset: array FF");
  // command writes must not modify the image
  check(rdw(B16 + (32'h5555>>3)), 0, "unlock writes left image intact");
  // program bytes 0..3
  fcmd(8'hA0); wr8(32'hD0000, 8'h20);
  fcmd(8'hA0); wr8(32'hD0001, 8'h01);
  fcmd(8'hA0); wr8(32'hD0002, 8'h00);
  fcmd(8'hA0); wr8(32'hD0003, 8'h00);
  rd32(32'hD0000, v); check(v, 32'h00000120, "programmed dword read back");
  check(rdw(B16) & 64'hFFFFFFFF, 64'hFFFFFEDF, "programmed dword in DDR (inverted)");
  // program in bank 17 too
  bank = 17; fcmd(8'hA0); wr8(32'hD0010, 8'h42); rd32(32'hD0010, v); check(v, 32'hFFFFFF42, "bank 17 program");
  // sector erase of bank 16 (cached line must not survive)
  bank = 16; rd32(32'hD0000, v);
  fcmd(8'h80); wr8(32'hD5555, 8'hAA); wr8(32'hD2AAA, 8'h55); wr8(32'hD0000, 8'h30);
  rd32(32'hD0000, v); check(v, 32'hFFFFFFFF, "after sector erase (cached line)");
  bad=0; for (k=0;k<8192;k=k+1) if (rdw(B16+k) !== 0) bad=bad+1;
  check(bad, 0, "bank 16 all FF in DDR");
  bank = 17; rd32(32'hD0010, v); check(v, 32'hFFFFFF42, "bank 17 untouched by sector erase");
  // RAM still fine after erase
  rd32(32'h1000, v); check(v & 32'hFF, 32'h5A, "RAM after erase");
  // NVRAM: blank reads FF, writes land in the save area, not in PC RAM
  rd32(32'hC8010, v); check(v, 32'hFFFFFFFF, "blank NVRAM reads FF");
  wr8(32'hC8011, 8'h77); rd32(32'hC8010, v); check(v, 32'hFFFF77FF, "NVRAM byte write/read");
  check(rdw(NVR + 2) & 64'hFFFFFFFF, 64'h00008800, "NVRAM byte in save area (inverted)");
  check(memv[(32'hC8010>>3)], 0, "PC RAM at C8010 untouched");
  check(rdw(HDR), 64'h00000000FFFFFFFF, "no header write before idle timeout");
  // save request after the idle time: header gets counter 1 and the size
  @(negedge clk); dut.sav_idle = 27'h7FFFF00; repeat(600) @(posedge clk);
  check(rdw(HDR) >> 32, 32'h00003FFE, "header size");
  check(rdw(HDR) & 64'hFFFFFFFF, 1, "header counter");
  rd32(32'hC8010, v); check(v, 32'hFFFF77FF, "NVRAM after header write");
  // debug trap: a zero write over INT 08h is recorded in DDR at word 0x1FF0000
  wr8(32'h100, 8'h11);

  wr8(32'h20, 8'h00); repeat(100) @(posedge clk);
  check(rdw(25'h1FF0000) & 64'hFFFFFFFF, 64'h50415254, "trap magic");
  check(rdw(25'h1FF0001), 64'h00010000_00C0FFEE, "trap cs/eip");
  check(rdw(25'h1FF0003) & 64'h3FFFFFFF, 64'h8, "trap address");
  check(rdw(25'h1FF0005) & 64'h3FFFFFFF, 64'h8, "history[0] address");
  check(rdw(25'h1FF0007) & 64'h3FFFFFFF, 64'h40, "history[1] address");
  rd32(32'h1000, v); check(v & 32'hFF, 32'h5A, "RAM after trap dump");
  if (errors) $display("FAIL: %0d errors", errors); else $display("PASS (%0d DDR writes)", writes);
  $finish;
end
initial begin #200000000 $display("TIMEOUT"); $finish; end
endmodule

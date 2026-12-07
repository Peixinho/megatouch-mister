// Tablet remote audio tap in l2_cache: samples from the codec end up in the DDR ring, header follows.
// iverilog -g2012 -o /tmp/tb_audio tools/sim/tb_audio.sv tools/sim/altera_stubs.sv rtl/cache/l2_cache.v && vvp /tmp/tb_audio
`timescale 1ns/1ps
module tb;
reg clk=0; always #5 clk=~clk;
reg reset=0;
reg [29:0] addr=0; reg [31:0] din=0; reg [3:0] be=4'hF; reg rd=0, we=0;
wire [31:0] dout; wire dready, busy;
wire [24:0] daddr; wire [63:0] ddin; wire [7:0] dbe, dbc; wire drd, dwe;
reg  [63:0] ddout=0; reg ddready=0; reg dbusy=0;
reg  remote_en=1, aud_stb=0; reg [15:0] aud_l=0, aud_r=0;
reg  pal_we=0; reg [7:0] pal_a=0; reg [17:0] pal_d=0;

l2_cache #(.ADDRBITS(24)) dut(.CLK(clk), .RESET(reset), .DISABLE(1'b0),
  .CPU_ADDR(addr), .CPU_DIN(din), .CPU_DOUT(dout), .CPU_DOUT_READY(dready), .CPU_BE(be), .CPU_BURSTCNT(4'd1),
  .CPU_BUSY(busy), .CPU_RD(rd), .CPU_WE(we),
  .DDRAM_ADDR(daddr), .DDRAM_DIN(ddin), .DDRAM_DOUT(ddout), .DDRAM_DOUT_READY(ddready), .DDRAM_BE(dbe),
  .DDRAM_BURSTCNT(dbc), .DDRAM_BUSY(dbusy), .DDRAM_RD(drd), .DDRAM_WE(dwe),
  .VGA_ADDR(), .VGA_DIN(8'h00), .VGA_DOUT(), .VGA_MODE(3'd0), .VGA_RD(), .VGA_WE(),
  .VGA_WR_SEG(6'd0), .VGA_RD_SEG(6'd0), .VGA_FB_EN(1'b0), .uma_ram(1'b0), .merit_bank(5'd0),
  .remote_en(remote_en), .remote_fb(64'h8401E02803F80_0000),
  .pal_we(pal_we), .pal_a(pal_a), .pal_d(pal_d), .aud_stb(aud_stb), .aud_l(aud_l), .aud_r(aud_r), .aud_rate(16'd22050),
  .dbg_eip(32'h0), .dbg_cs_base(32'h0), .dbg_pg(1'b0), .dbg_dma(1'b0), .dbg_dma_address(24'h0));

reg [63:0] ring [0:16383]; reg [63:0] hdr0=0, hdr1=0, hdr2=0, hdr3=0; reg [63:0] ptab [0:127]; integer seed=7, nw=0;
always @(posedge clk) begin
  ddready <= 0;
  if (drd && !dbusy) ddready <= 1;          // reads answered with zeros (cache fills at start)
  dbusy <= ($random(seed) & 3) == 0;
  if (!dbusy && dwe) begin
    if (daddr >= 25'h1FC0000 && daddr < 25'h1FC4000) ring[daddr - 25'h1FC0000] = ddin;
    else if (daddr == 25'h1FC4000) hdr0 = ddin;
    else if (daddr == 25'h1FC4001) hdr1 = ddin;
    else if (daddr == 25'h1FC4002) hdr2 = ddin;
    else if (daddr == 25'h1FC4003) hdr3 = ddin;
    else if (daddr >= 25'h1FC4200 && daddr < 25'h1FC4280) ptab[daddr - 25'h1FC4200] = ddin;
    else begin $display("FAIL unexpected write %h", daddr); $finish; end
    nw = nw + 1;
  end
end

integer k, errs=0; reg [31:0] cnt;
initial begin
  repeat (5) @(posedge clk); reset = 1; repeat (5) @(posedge clk); reset = 0;
  repeat (2000) @(posedge clk);
  // 1000 stereo samples, one every 200 clocks; a full palette load (3 OUTs per entry) in the middle
  fork
    for (k = 0; k < 1000; k = k + 1) begin
      @(posedge clk); aud_l <= k; aud_r <= 16'h8000 | k; aud_stb <= 1;
      @(posedge clk); aud_stb <= 0;
      repeat (198) @(posedge clk);
    end
    begin : palload
      integer e;
      repeat (30000) @(posedge clk);
      for (e = 0; e < 256; e = e + 1) begin
        @(posedge clk); pal_a <= e; pal_d <= {6'(e), 6'(e ^ 6'h2A), 6'(63 - e)}; pal_we <= 1;
        @(posedge clk); pal_we <= 0;
        repeat (20) @(posedge clk);
      end
    end
  join
  repeat (500) @(posedge clk);
  cnt = hdr0[31:0];
  if (hdr0[63:32] != 32'h5541544D) begin $display("FAIL magic %h", hdr0); errs=errs+1; end
  if (cnt != 500) begin $display("FAIL count %0d", cnt); errs=errs+1; end
  if (hdr3[63:32] != 32'h4C41504D || hdr3[31:0] < 1) begin $display("FAIL hdr3 %h", hdr3); errs=errs+1; end
  for (k = 0; k < 256; k = k + 1)
    if (((k & 1) ? ptab[k/2][49:32] : ptab[k/2][17:0]) != {6'(k), 6'(k ^ 6'h2A), 6'(63 - k)}) begin
      if (errs < 5) $display("FAIL pal[%0d] = %h", k, ptab[k/2]); errs = errs + 1;
    end
  if (hdr2 != 64'h8401E02803F80_0000) begin $display("FAIL hdr2 %h", hdr2); errs=errs+1; end
  if (hdr1[15:0] != 22050 || hdr1[32] != 1'b1 || hdr1[31:16] != 0) begin $display("FAIL hdr1 %h", hdr1); errs=errs+1; end
  for (k = 0; k < 500; k = k + 1)
    if (ring[k] != {16'h8000 | 16'(2*k+1), 16'(2*k+1), 16'h8000 | 16'(2*k), 16'(2*k)}) begin
      if (errs < 5) $display("FAIL ring[%0d] = %h", k, ring[k]); errs = errs + 1;
    end
  // remote off: no more data, heartbeat shows the flag off
  remote_en = 0;
  for (k = 0; k < 10; k = k + 1) begin @(posedge clk); aud_stb <= 1; @(posedge clk); aud_stb <= 0; end
  repeat (1100000) @(posedge clk);
  if (hdr0[31:0] != 500) begin $display("FAIL count changed while off: %0d", hdr0[31:0]); errs=errs+1; end
  if (hdr1[32] != 1'b0 || hdr1[63:40] == 0) begin $display("FAIL heartbeat %h", hdr1); errs=errs+1; end
  if (errs) $display("FAILED %0d", errs);
  else $display("PASS (%0d DDR writes, heartbeat %0d)", nw, hdr1[63:40]);
  $finish;
end
endmodule

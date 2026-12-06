`timescale 1ns/1ps
module tb;
reg clk=0; always #5 clk=~clk;
reg hs=0, vs=0, de=0; reg [23:0] din=24'h202020;
wire [23:0] dout; wire hso, vso, deo;
pointer_overlay dut(.clk(clk), .enable(1'b1), .press(1'b0), .x(14'd8192), .y(14'd8192),
  .hmin(12'd240), .hmax(12'd1679), .vmin(12'd0), .vmax(12'd1079),
  .din(din), .hs_in(hs), .vs_in(vs), .de_in(de), .dout(dout), .hs_out(hso), .vs_out(vso), .de_out(deo));
integer f, l, p, white, black, minx, miny, maxx, maxy;
initial begin
  white=0; black=0; minx=9999; miny=9999; maxx=0; maxy=0;
  for (f=0; f<3; f=f+1) begin
    vs=1; repeat(20) @(posedge clk); vs=0; repeat(20) @(posedge clk);
    for (l=0; l<1080; l=l+1) begin
      for (p=0; p<1920; p=p+1) begin
        de=1; @(posedge clk); #1;
        if (f==2 && deo) begin
          if (dout==24'hFFFFFF) begin white=white+1; end
          if (dout==24'h000000) begin black=black+1; end
          if (dout!=24'h202020 && p>0) begin
            if (p-1<minx) minx=p-1; if (p-1>maxx) maxx=p-1; if (l<miny) miny=l; if (l>maxy) maxy=l; end
        end
      end
      de=0; repeat(8) @(posedge clk);
    end
  end
  $display("white %0d black %0d  box x %0d..%0d y %0d..%0d (expect hot spot 960,540, 2x scale)", white, black, minx, maxx, miny, maxy);
  $finish;
end
endmodule

// behavioural stand-ins for the Altera memories used by l2_cache (simulation only)
module altdpram #(parameter width=1, widthad=1, indata_aclr="", indata_reg="", intended_device_family="",
  lpm_type="", outdata_aclr="", outdata_reg="", ram_block_type="", rdaddress_aclr="", rdaddress_reg="",
  rdcontrol_aclr="", rdcontrol_reg="", read_during_write_mode_mixed_ports="", width_byteena=1,
  wraddress_aclr="", wraddress_reg="", wrcontrol_aclr="", wrcontrol_reg="", lpm_hint="")
( input inclock, input outclock, input [width-1:0] data, input [widthad-1:0] rdaddress, input [widthad-1:0] wraddress,
  input wren, output [width-1:0] q, input aclr, input byteena, input inclocken, input outclocken, input rdaddressstall,
  input rden, input wraddressstall);
  reg [width-1:0] m [0:(1<<widthad)-1];
  integer k; initial for (k=0;k<(1<<widthad);k=k+1) m[k]=0;
  always @(posedge inclock) if (wren) m[wraddress] <= data;
  assign q = m[rdaddress];
endmodule

module altsyncram #(parameter widthad_a=1, width_a=1, widthad_b=1, width_b=1, address_aclr_b="", address_reg_b="",
  clock_enable_input_a="", clock_enable_input_b="", clock_enable_output_b="", intended_device_family="",
  lpm_type="", numwords_a=0, numwords_b=0, operation_mode="", outdata_aclr_b="", outdata_reg_b="",
  power_up_uninitialized="", read_during_write_mode_mixed_ports="", width_byteena_a=1, byte_size=8, ram_block_type="")
( input clock0, input [widthad_a-1:0] address_a, input [width_byteena_a-1:0] byteena_a, input [width_a-1:0] data_a,
  input wren_a, input [widthad_b-1:0] address_b, output [width_b-1:0] q_b,
  input aclr0, input aclr1, input addressstall_a, input addressstall_b, input byteena_b, input clock1,
  input clocken0, input clocken1, input clocken2, input clocken3, input [width_b-1:0] data_b, output eccstatus,
  output [width_a-1:0] q_a, input rden_a, input rden_b, input wren_b);
  reg [63:0] m [0:(1<<widthad_a)-1];
  reg [widthad_b-1:0] ab;
  integer k, j; initial for (k=0;k<(1<<widthad_a);k=k+1) m[k]=0;
  always @(posedge clock0) begin
    if (wren_a) for (j=0;j<8;j=j+1) if (byteena_a[j]) m[address_a][j*8 +: 8] <= data_a[j*8 +: 8];
    ab <= address_b;
  end
  wire [63:0] w = m[ab[widthad_b-1:1]];
  assign q_b = ab[0] ? w[63:32] : w[31:0];
endmodule

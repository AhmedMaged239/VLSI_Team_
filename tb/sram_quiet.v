// sram_quiet.v -- simulation-only helper: turns off the per-access messages of the PDK SRAM models
// inside the kit testbench (tb_conv_accel.dut), so long system runs are not slowed down by printing
// millions of "Reading/Writing" lines.  Compiled as a second root module:
//     iverilog ... -s tb_conv_accel -s sram_quiet ... tb/sram_quiet.v
// It changes nothing else (the kit testbench file itself is not modified).
module sram_quiet;
  defparam tb_conv_accel.dut.g_img[0].u_img.VERBOSE = 0;
  defparam tb_conv_accel.dut.g_img[1].u_img.VERBOSE = 0;
  defparam tb_conv_accel.dut.g_img[2].u_img.VERBOSE = 0;
  defparam tb_conv_accel.dut.g_img[3].u_img.VERBOSE = 0;
  defparam tb_conv_accel.dut.u_aux.VERBOSE = 0;
endmodule

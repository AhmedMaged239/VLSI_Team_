// sram_quiet_overlapped.v -- simulation-only helper for the OVERLAPPED version (rtl/files_overlapped.f):
// turns off the per-access messages of the PDK SRAM models, like tb/sram_quiet.v does for the base design.
// The overlapped version has two AUX macros (u_aux_out, u_aux_kernel) instead of u_aux.
// Compiled as a second root module:  iverilog ... -s tb_conv_accel -s sram_quiet_overlapped ...
// It changes nothing else (the kit testbench file itself is not modified).
module sram_quiet_overlapped;
  defparam tb_conv_accel.dut.g_img[0].u_img.VERBOSE = 0;
  defparam tb_conv_accel.dut.g_img[1].u_img.VERBOSE = 0;
  defparam tb_conv_accel.dut.g_img[2].u_img.VERBOSE = 0;
  defparam tb_conv_accel.dut.g_img[3].u_img.VERBOSE = 0;
  defparam tb_conv_accel.dut.u_aux_out.VERBOSE = 0;
  defparam tb_conv_accel.dut.u_aux_kernel.VERBOSE = 0;
endmodule

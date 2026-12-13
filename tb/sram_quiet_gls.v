// sram_quiet_gls.v -- simulation-only helper for GATE-LEVEL simulation: turns off the per-access
// messages of the PDK SRAM models, like tb/sram_quiet.v does for RTL simulation.
// In the LibreLane netlist the generate instances are flattened into escaped names
// (\g_img[0].u_img ), so the hierarchical paths differ from the RTL ones.
// Compiled as a second root module:  iverilog ... -s tb_conv_accel -s sram_quiet_gls ... tb/sram_quiet_gls.v
// It changes nothing else (the kit testbench file itself is not modified).
module sram_quiet_gls;
  defparam tb_conv_accel.dut.\g_img[0].u_img .VERBOSE = 0;
  defparam tb_conv_accel.dut.\g_img[1].u_img .VERBOSE = 0;
  defparam tb_conv_accel.dut.\g_img[2].u_img .VERBOSE = 0;
  defparam tb_conv_accel.dut.\g_img[3].u_img .VERBOSE = 0;
  defparam tb_conv_accel.dut.u_aux.VERBOSE = 0;
endmodule

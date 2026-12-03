// perf_monitor.v -- simulation-only performance monitor for the kit testbench (tb_conv_accel).
// Compiled as an extra root module (like tb/sram_quiet.v); it only READS signals by hierarchical
// name, it drives nothing, so the testbench and the RTL are unchanged:
//     iverilog ... -s tb_conv_accel -s sram_quiet -s perf_monitor ... tb/perf_monitor.v
//
// For every job (from the accept edge to the done pulse) each clock cycle is put in ONE bucket:
//   compute  : the controller issues a window step (the systolic array is working)
//   wait_in  : the next tile cannot start: its image rows (or the kernel) are not in SRAM yet
//   wait_out : the next tile cannot start: its Shared-Buffer half (ping-pong) still holds a band
//              that the Output Side has not sent yet
//   tail     : every tile is issued; the array drains and the last output words are sent
// plus two extra counters over the whole job:
//   out_block: cycles with out_valid=1 and out_ready=0 (the receiver is stalling us)
//   in_last  : the cycle (from accept) of the last input word of the job
// At each done one line is printed:
//   PERF job <j> cycles <c> compute <..> wait_in <..> wait_out <..> tail <..> out_block <..> in_last <..> tiles <..>
// Verilog-2005.
`timescale 1ns/1ps
module perf_monitor;
  wire clk        = tb_conv_accel.clk;
  wire accept     = tb_conv_accel.dut.u_controller.job_accept;
  wire running    = tb_conv_accel.dut.u_controller.job_running;
  wire issue      = tb_conv_accel.dut.u_controller.issue_step;
  wire start_tile = tb_conv_accel.dut.u_controller.start_tile;
  wire all_issued = tb_conv_accel.dut.u_controller.all_tiles_issued;
  wire rows_rdy   = tb_conv_accel.dut.u_controller.rows_ready;
  wire half_free  = tb_conv_accel.dut.u_controller.buffer_half_free;
  wire done       = tb_conv_accel.done;

  integer job = 0, cyc = 0, n_comp = 0, n_win = 0, n_wout = 0, n_tail = 0, n_blk = 0, in_last = 0, tiles = 0;
  reg     active = 1'b0;

  always @(posedge clk) begin
    if (accept === 1'b1) begin
      active = 1'b1;
      cyc = 0; n_comp = 0; n_win = 0; n_wout = 0; n_tail = 0; n_blk = 0; in_last = 0; tiles = 0;
    end else if (active) begin
      cyc = cyc + 1;
      if (running === 1'b1) begin
        if (issue === 1'b1)            n_comp = n_comp + 1;
        else if (all_issued === 1'b1)  n_tail = n_tail + 1;
        else if (rows_rdy !== 1'b1)    n_win  = n_win + 1;
        else if (half_free !== 1'b1)   n_wout = n_wout + 1;
        if (issue === 1'b1 && start_tile === 1'b1) tiles = tiles + 1;
      end
      if (tb_conv_accel.out_valid === 1'b1 && tb_conv_accel.out_ready !== 1'b1) n_blk = n_blk + 1;
      if (tb_conv_accel.in_valid === 1'b1 && tb_conv_accel.in_ready === 1'b1) in_last = cyc;
      if (done === 1'b1) begin
        $display("PERF job %0d cycles %0d compute %0d wait_in %0d wait_out %0d tail %0d out_block %0d in_last %0d tiles %0d",
                 job, cyc, n_comp, n_win, n_wout, n_tail, n_blk, in_last, tiles);
        job    = job + 1;
        active = 1'b0;
      end
    end
  end
endmodule

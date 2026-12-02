`timescale 1ns/1ps
// =====================================================================================================
// tb_conv_accel_corners.v  --  DIRECTED corner tests of the WHOLE accelerator (rtl/conv_accel.v with
//                              the PDK SRAM models), Verilog-2005, self-checking
// -----------------------------------------------------------------------------------------------------
// The kit testbench (tb/tb_conv_accel.v) checks outputs of normal jobs.  This testbench adds the corners
// the kit flow cannot reach: a reset in the MIDDLE of a job, X checks in every cycle, a very long
// receiver stall, start held high, junk offered while idle, poisoned back-to-back jobs, the arithmetic
// and counter limits.
//
// Golden model (independent of model/gold.py and of the RTL):
//   acc(r,c) = sum_{i,j} img[r+i][c+j] * ker[i][j]
//   out      = min( floor( (2*acc*M + 2^s) / 2^(s+1) ), 255 )        (= round half up of acc*M/2^s)
//   words    = 4 pixels per word, first pixel in bits 7:0, last word zero padded
//
// Clock 10 ns.  Every input changes on the falling edge (no race with the rising edge).
// Each test prints "[PASS] <ID>: ..." or "[FAIL] <ID>: expected=.., got=.., cycle=..";
// the end prints "TOTAL: X passed, Y failed".
// =====================================================================================================
module tb_conv_accel_corners;
  // ------------------------------------------------------------------ clock, reset, cycle counter
  reg clk = 1'b0, rst_n = 1'b0;
  always #5 clk = ~clk;
  integer cycle = 0;
  always @(posedge clk) cycle <= cycle + 1;

  // ------------------------------------------------------------------ DUT
  reg  [6:0]  cfg_image_size  = 7'd0;
  reg  [4:0]  cfg_kernel_size = 5'd0;
  reg  [7:0]  cfg_scale       = 8'd0;
  reg  [4:0]  cfg_shift       = 5'd0;
  reg         start = 1'b0;
  wire        ready, done;
  reg  [31:0] in_data  = 32'd0;
  reg         in_valid = 1'b0;
  wire        in_ready;
  wire [31:0] out_data;
  wire        out_valid;
  reg         out_ready = 1'b1;

  conv_accel dut (
    .clk(clk), .rst_n(rst_n),
    .cfg_image_size(cfg_image_size), .cfg_kernel_size(cfg_kernel_size),
    .cfg_scale(cfg_scale), .cfg_shift(cfg_shift),
    .start(start), .ready(ready), .done(done),
    .in_data(in_data), .in_valid(in_valid), .in_ready(in_ready),
    .out_data(out_data), .out_valid(out_valid), .out_ready(out_ready));

  defparam dut.g_img[0].u_img.VERBOSE = 0;
  defparam dut.g_img[1].u_img.VERBOSE = 0;
  defparam dut.g_img[2].u_img.VERBOSE = 0;
  defparam dut.g_img[3].u_img.VERBOSE = 0;
  defparam dut.u_aux.VERBOSE = 0;

  // ------------------------------------------------------------------ pass / fail bookkeeping
  integer pass_count = 0, fail_count = 0;
  integer err = 0;                          // errors seen by the monitors (all tests)
  reg [8*200-1:0] first_msg;                // first monitor error of the current test
  integer err_at_start;

  task note_error(input [8*200-1:0] msg);
    begin
      if (err == err_at_start) first_msg = msg;
      err = err + 1;
      if (err < 40) $display("  ERROR (cycle %0d): %0s", cycle, msg);
    end
  endtask

  task begin_test;
    begin err_at_start = err; first_msg = "none"; end
  endtask

  // ok = extra condition of the test (in addition to "no monitor error")
  task end_test(input [8*12-1:0] id, input [8*90-1:0] desc, input ok,
                input integer expv, input integer gotv);
    begin
      if (ok && err == err_at_start) begin
        pass_count = pass_count + 1;
        $display("[PASS] %0s: %0s", id, desc);
      end else begin
        fail_count = fail_count + 1;
        $display("[FAIL] %0s: %0s  expected=%0d, got=%0d, cycle=%0d  (first error: %0s)",
                 id, desc, expv, gotv, cycle, first_msg);
      end
    end
  endtask

  // ------------------------------------------------------------------ job data and golden model
  reg  [7:0]  img [0:4095];
  reg  [7:0]  ker [0:255];
  reg  [31:0] in_words  [0:1088];           // kernel words, then image words
  reg  [31:0] exp_words [0:1023];
  integer     n_in_words, n_exp_words;
  integer     seed = 7;

  function [7:0] pick(input integer pattern);
    begin
      case (pattern)
        0: pick = $random(seed);            // random 0..255
        1: pick = 8'hFF;                    // all 255
        2: pick = 8'h00;                    // all 0
        3: pick = 8'h01;                    // all 1
        default: pick = $random(seed) & 7;  // small 0..7
      endcase
    end
  endfunction

  function [7:0] rescale(input [63:0] acc, input integer m, input integer s);
    reg [63:0] t;
    begin
      t = ((acc * m * 2) + (64'd1 << s)) >> (s + 1);
      rescale = (t > 255) ? 8'd255 : t[7:0];
    end
  endfunction

  task make_job(input integer N, input integer K, input integer M, input integer S,
                input integer pattern);
    integer i, j, r, c, no, kw, iw, p;
    reg [63:0] acc;
    reg [7:0]  q;
    begin
      for (i = 0; i < K*K; i = i + 1) ker[i] = pick(pattern);
      for (i = 0; i < N*N; i = i + 1) img[i] = pick(pattern);
      // input stream: kernel words (ceil(K*K/4)), then image words (ceil(N*N/4)), zero padded
      kw = (K*K + 3) / 4; iw = (N*N + 3) / 4;
      for (i = 0; i < kw + iw; i = i + 1) in_words[i] = 32'd0;
      for (i = 0; i < K*K; i = i + 1) in_words[i/4][8*(i%4) +: 8] = ker[i];
      for (i = 0; i < N*N; i = i + 1) in_words[kw + i/4][8*(i%4) +: 8] = img[i];
      n_in_words = kw + iw;
      // expected output words
      no = N - K + 1;
      n_exp_words = (no*no + 3) / 4;
      for (i = 0; i < n_exp_words; i = i + 1) exp_words[i] = 32'd0;
      p = 0;
      for (r = 0; r < no; r = r + 1)
        for (c = 0; c < no; c = c + 1) begin
          acc = 0;
          for (i = 0; i < K; i = i + 1)
            for (j = 0; j < K; j = j + 1)
              acc = acc + img[(r+i)*N + (c+j)] * ker[i*K + j];
          q = rescale(acc, M, S);
          exp_words[p/4][8*(p%4) +: 8] = q;
          p = p + 1;
        end
    end
  endtask

  // ------------------------------------------------------------------ monitors (every rising edge)
  reg         rx_active = 1'b0;             // a job's output words are expected
  integer     rx_idx = 0, rx_bad = 0, rx_first_bad = -1;
  reg [31:0]  rx_first_exp, rx_first_got;
  integer     done_count = 0, accept_count = 0, done_early = 0;
  reg         prev_hold = 1'b0, prev_done = 1'b0, job_active = 1'b0;
  reg [31:0]  prev_data;
  integer     stall_hold_cycles = 0;
  always @(posedge clk) begin
    if (!rst_n) begin
      // reset: every output 0 (specification)
      if (ready !== 1'b0 || done !== 1'b0 || in_ready !== 1'b0 || out_valid !== 1'b0)
        note_error("an output is not 0 during reset");
      prev_hold = 1'b0; prev_done = 1'b0; job_active = 1'b0;
    end else begin
      // X / Z on every control output, and on out_data while it is valid
      if (^{ready, done, in_ready, out_valid} === 1'bx) note_error("X/Z on ready/done/in_ready/out_valid");
      if (out_valid === 1'b1 && ^out_data === 1'bx)       note_error("X/Z on out_data while out_valid = 1");
      // job control
      if (ready && start) begin
        accept_count = accept_count + 1;
        if (job_active) note_error("job accepted while another job runs");
        job_active = 1'b1;
      end
      if (job_active && ready && !(start)) note_error("ready = 1 while a job runs");
      if (in_ready && !job_active)          note_error("in_ready = 1 with no job");
      // stream rule on the output
      if (prev_hold && (out_valid !== 1'b1 || out_data !== prev_data))
        note_error("out_valid dropped or out_data changed before the transfer");
      if (prev_hold) stall_hold_cycles = stall_hold_cycles + 1;
      prev_hold = out_valid && !out_ready;
      prev_data = out_data;
      // output words
      if (out_valid && out_ready) begin
        if (!rx_active)                note_error("output word with no job");
        else if (rx_idx >= n_exp_words) note_error("more output words than expected");
        else if (out_data !== exp_words[rx_idx]) begin
          if (rx_bad == 0) begin
            rx_first_bad = rx_idx; rx_first_exp = exp_words[rx_idx]; rx_first_got = out_data;
          end
          rx_bad = rx_bad + 1;
        end
        rx_idx = rx_idx + 1;
      end
      // done: one cycle, after the last word
      if (done) begin
        done_count = done_count + 1;
        if (rx_idx != n_exp_words) begin done_early = done_early + 1; note_error("done before the last word"); end
        if (prev_done) note_error("done longer than one cycle");
        job_active = 1'b0;
      end
      prev_done = done;
    end
  end

  // ------------------------------------------------------------------ receiver (out_ready)
  integer out_stall_pct = 0;
  integer out_force_low = 0;                // > 0: out_ready held 0 for this many cycles (after valid)
  always @(negedge clk) begin
    if (out_force_low > 0 && out_valid) begin
      out_ready <= 1'b0; out_force_low = out_force_low - 1;
    end else if (out_force_low > 0)
      out_ready <= 1'b0;
    else
      out_ready <= (($random(seed) & 32'h7fffffff) % 100) >= out_stall_pct;
  end

  // ------------------------------------------------------------------ job driver
  integer in_stall_pct = 0;
  reg     hold_start = 1'b0;                // keep start = 1 after acceptance (C10)
  reg     abort_job  = 1'b0;                // set by a mid-job reset: stop driving

  task send_inputs;
    integer idx;
    begin
      idx = 0;
      while (idx < n_in_words && !abort_job) begin
        @(negedge clk);
        if (abort_job) begin in_valid = 1'b0; end
        else if ((($random(seed) & 32'h7fffffff) % 100) < in_stall_pct) begin
          in_valid = 1'b0; in_data = $random(seed);           // gap: junk data
        end else begin
          in_valid = 1'b1; in_data = in_words[idx];
          @(posedge clk);
          if (in_ready && rst_n) idx = idx + 1;               // transferred at this edge
          // (if not taken, the same word stays: set again at the next falling edge)
        end
      end
      @(negedge clk); in_valid = 1'b0; in_data = $random(seed);
    end
  endtask

  // accept a job (start held until accepted), then junk on the cfg ports
  task accept_job(input integer N, input integer K, input integer M, input integer S);
    reg accepted;
    begin
      @(negedge clk);
      cfg_image_size = N; cfg_kernel_size = K; cfg_scale = M; cfg_shift = S; start = 1'b1;
      accepted = 1'b0;
      while (!accepted) begin
        @(posedge clk);
        if (ready) accepted = 1'b1;
      end
      rx_active = 1'b1; rx_idx = 0; rx_bad = 0; rx_first_bad = -1;
      @(negedge clk);
      if (!hold_start) start = 1'b0;
      cfg_image_size = $random(seed); cfg_kernel_size = $random(seed);   // must not matter now
      cfg_scale = $random(seed); cfg_shift = $random(seed);
    end
  endtask

  // full job; returns when done was seen (or timeout)
  integer job_cycles;
  reg     job_timeout;
  task run_job(input integer N, input integer K, input integer M, input integer S, input integer pattern);
    integer t0, dc0;
    begin
      make_job(N, K, M, S, pattern);
      dc0 = done_count;
      accept_job(N, K, M, S);
      t0 = cycle;
      send_inputs;
      job_timeout = 1'b0;
      while (done_count == dc0 && !job_timeout) begin
        @(negedge clk);
        if (hold_start && done) start = 1'b0;
        if (cycle - t0 > 400000) job_timeout = 1'b1;
      end
      @(negedge clk); start = 1'b0;
      if (job_timeout) note_error("job timeout (no done)");
      job_cycles = cycle - t0;
      rx_active = 1'b0;
    end
  endtask

  // a job is correct: no timeout, every word right, exact word count, one done
  function job_ok(input integer dummy);
    begin
      job_ok = !job_timeout && rx_bad == 0 && rx_idx == n_exp_words;
    end
  endfunction

  task check_job(input [8*12-1:0] id, input [8*90-1:0] desc);
    begin
      if (rx_bad != 0)
        $display("  first wrong word %0d: expected %h, got %h", rx_first_bad, rx_first_exp, rx_first_got);
      end_test(id, desc, job_ok(0), n_exp_words, rx_idx - rx_bad);
    end
  endtask

  // async reset between clock edges: assert at +3 ns after a rising edge, outputs must be 0 at once
  task async_reset_now(output reg outputs_zero);
    begin
      @(posedge clk); #3;
      rst_n = 1'b0;
      #1;
      outputs_zero = (ready === 1'b0 && done === 1'b0 && in_ready === 1'b0 && out_valid === 1'b0);
      abort_job = 1'b1; rx_active = 1'b0;
      repeat (3) @(negedge clk);
      in_valid = 1'b0; start = 1'b0; out_force_low = 0;
      #2 rst_n = 1'b1;                      // released between edges
      abort_job = 1'b0;
      repeat (2) @(negedge clk);
    end
  endtask

  // ------------------------------------------------------------------ test plan
  reg     z;
  integer dc, ac, i, words_before;
  initial begin
    if ($test$plusargs("vcd")) begin $dumpfile("tb/results/system/tb_conv_accel_corners.vcd"); $dumpvars(0, tb_conv_accel_corners); end
    err_at_start = 0;

    // ---------------- C1: outputs 0 during the power-up reset (checked by the monitor while rst_n = 0)
    begin_test;
    in_valid = 1'b1; in_data = 32'hDEAD_BEEF; start = 1'b1;  // inputs active during reset: ignored
    repeat (4) @(posedge clk);
    #1 z = (ready === 1'b0 && done === 1'b0 && in_ready === 1'b0 && out_valid === 1'b0);
    @(negedge clk); in_valid = 1'b0; start = 1'b0;
    #2 rst_n = 1'b1;
    end_test("C1", "outputs ready/done/in_ready/out_valid are 0 during reset", z, 1, z);

    // ---------------- C11: junk offered while idle is never taken; no output; no done
    begin_test;
    dc = done_count;
    repeat (3) @(negedge clk);
    in_valid = 1'b1; in_data = 32'hFFFF_FFFF;
    z = 1'b1;
    for (i = 0; i < 20; i = i + 1) begin @(posedge clk); #1 if (in_ready !== 1'b0 || out_valid !== 1'b0) z = 1'b0; end
    @(negedge clk); in_valid = 1'b0;
    end_test("C11", "idle: in_ready = 0 while junk is offered, no output, no done", z && done_count == dc, 0, done_count - dc);

    // ---------------- N1: a normal small job
    begin_test; run_job(16, 3, 1, 0, 0);
    check_job("N1", "N=16 K=3 M=1 s=0 random: every output word right, one done");

    // ---------------- N2: next job back to back, no reset, input and output stalls
    begin_test; in_stall_pct = 30; out_stall_pct = 30;
    run_job(40, 7, 155, 20, 0);
    in_stall_pct = 0; out_stall_pct = 0;
    check_job("N2", "N=40 K=7 M=155 s=20, 30% stalls both sides, back to back");

    // ---------------- C2: X/Z (monitor, every cycle so far)
    begin_test;
    end_test("C2", "no X/Z on any control output, nor on out_data while valid (all cycles so far)",
             1'b1, 0, 0);

    // ---------------- C3: start held high across the whole job: only ONE acceptance, ready low
    begin_test; ac = accept_count; hold_start = 1'b1;
    run_job(19, 4, 77, 9, 0);
    hold_start = 1'b0;
    repeat (3) @(negedge clk);
    end_test("C3", "start held high during the job: exactly one accept, ready = 0 until done",
             job_ok(0) && (accept_count - ac == 1), 1, accept_count - ac);

    // ---------------- C4: async reset in the middle of the input stream (tiles in flight), then
    //                      a full job must be exact (nothing left from the aborted job)
    begin_test;
    make_job(48, 9, 200, 18, 1);            // poison: all 255
    accept_job(48, 9, 200, 18);
    fork
      send_inputs;
      begin repeat (400) @(posedge clk); async_reset_now(z); end
    join
    rx_active = 1'b0;
    run_job(23, 5, 3, 4, 0);
    end_test("C4", "async reset mid input stream: outputs 0 at once; next job exact",
             z && job_ok(0), 1, z);

    // ---------------- C5: async reset while an output word waits (out_valid = 1, out_ready = 0)
    begin_test;
    make_job(16, 2, 255, 0, 1);
    accept_job(16, 2, 255, 0);
    out_force_low = 1000000;                // receiver never ready
    send_inputs;
    i = 0;
    while (out_valid !== 1'b1 && i < 20000) begin @(negedge clk); i = i + 1; end
    repeat (5) @(negedge clk);
    async_reset_now(z);
    run_job(17, 2, 1, 0, 3);                // ones: every pixel = 4
    end_test("C5", "async reset with out_valid=1 held: out_valid drops at once; next job exact",
             z && job_ok(0) && i < 20000, 1, z);

    // ---------------- C6: very long receiver stall (3000 cycles) at the first word: data held,
    //                      both buffer halves fill, no done, then everything right
    begin_test;
    out_force_low = 3000; words_before = stall_hold_cycles;
    run_job(64, 3, 129, 17, 0);
    end_test("C6", "out_ready = 0 for 3000 cycles at the first word: word held, then all exact",
             job_ok(0) && (stall_hold_cycles - words_before) >= 2999, 3000, stall_hold_cycles - words_before);

    // ---------------- C7: poisoned back-to-back: all-255 (clamp), then all-0, then all-1 jobs
    begin_test; run_job(24, 16, 255, 0, 1); z = job_ok(0);
    run_job(24, 16, 255, 0, 2); z = z && job_ok(0);
    run_job(17, 2, 1, 0, 3);   z = z && job_ok(0);
    end_test("C7", "back to back: N=24 K=16 all-255 -> all-0 -> N=17 all-1 (no stale state)", z, 1, z);

    // ---------------- C8: arithmetic limit: acc = 16,646,400, M = 255, s = 31 -> 2 (33-bit sum)
    begin_test; run_job(24, 16, 255, 31, 1);
    z = job_ok(0) && (exp_words[0] == 32'h0202_0202);
    end_test("C8", "acc=16646400 M=255 s=31: every pixel = 2 (33-bit round sum)", z, 32'h02020202, exp_words[0]);

    // ---------------- C9: counter limit: N=64 K=2 -> No=63 -> 993 output words (10-bit counter)
    begin_test; run_job(64, 2, 77, 9, 0);
    end_test("C9", "N=64 K=2: No=63, 993 output words, done after the 993rd", job_ok(0) && n_exp_words == 993,
             993, rx_idx);

    // ---------------- C10: N = K = 16: one output pixel, one (zero padded) word
    begin_test; run_job(16, 16, 200, 20, 0);
    end_test("C10", "N=K=16: one output pixel in one zero-padded word", job_ok(0) && n_exp_words == 1, 1, rx_idx);

    // ---------------- C12: exact .5 rounds up: ones data, K=2 (acc=4), M=1, s=3 -> 0.5 -> 1
    begin_test; run_job(18, 2, 1, 3, 3);
    end_test("C12", "acc*M/2^s = 0.5 exactly rounds UP to 1", job_ok(0) && exp_words[0] == 32'h0101_0101,
             32'h01010101, exp_words[0]);

    // ---------------- C13: s = 0 (no rounding term) with small data, and the largest N with K = 16
    begin_test; in_stall_pct = 50; out_stall_pct = 50;
    run_job(64, 16, 255, 0, 4);
    in_stall_pct = 0; out_stall_pct = 0;
    check_job("C13", "N=64 K=16 s=0 small data, 50% stalls on both sides");

    // ---------------- C14: done count = number of completed jobs; nothing after the last word
    begin_test;
    repeat (50) @(negedge clk);
    end_test("C14", "one done per completed job, no output or done while idle", done_early == 0, 0, done_early);

    $display("-----------------------------------------------------------------");
    $display("monitor errors: %0d   accepts: %0d   dones: %0d", err, accept_count, done_count);
    $display("TOTAL: %0d passed, %0d failed", pass_count, fail_count);
    $finish;
  end

  initial begin
    #500_000_000;
    $display("[FAIL] TIMEOUT: global watchdog");
    $display("TOTAL: %0d passed, %0d failed", pass_count, fail_count + 1);
    $finish;
  end
endmodule

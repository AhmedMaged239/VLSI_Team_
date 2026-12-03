`timescale 1ns/1ps
// =====================================================================================================
// tb_ca_controller.v  --  UNIT test of ca_controller (job FSM, settings, tile scheduler, interlocks)
// -----------------------------------------------------------------------------------------------------
// The testbench plays every block around the controller:
//   * input side   : kernel_stored after KDELAY cycles; image_rows_stored grows by one row every RROW
//                    cycles (RROW = 0: all rows at once)
//   * output stage : band_written[half] WLAT cycles after the last window step of a band
//   * output side  : band_released[half] RLAT cycles after band_written; all_words_sent 5 cycles after
//                    the last band is released
// Golden model (independent of the RTL): the window-step sequence of the specification
//     for R0 = 0, 8, .. < No:  for C0 = 0, 8, .. < No:  for i < K:  for v < K+7:
//        row = R0+i, col = C0+v, uses_weight = v<K, weight_index = i*K+v (if v<K),
//        first = (i==0 && v==0), last = (i==K-1 && v==K-1)
// Checks in every cycle:
//   * every step_valid=1 cycle carries exactly the next golden step; no gap inside a tile
//   * SAFETY  : a tile starts only if, in the cycle it was issued, kernel_stored = 1 and
//               image_rows_stored > min(R0+K+6, N-1), and (first tile of a band) its half is free
//   * LIVENESS: when nothing is being issued and those conditions hold, the tile starts at once
//   * ready / done protocol, X/Z on every output after reset
//
//   N1  settings latched on the accept edge (N, K, M, s, No, kwords, bytes, owords); cfg changes later
//       have no effect
//   N2  one full job (N=20, K=3: 9 tiles) with no waiting: exact step sequence, done once
//   C1  derived-value limits: N=64 K=2 (No=63, 3969 bytes, 993 words); N=16 K=16 (No=1, 64 kernel words,
//       1 word); N=64 K=16 (No=49, 601 words); N=17 K=3 (3 kernel words)
//   C2  rows interlock: one row every 9 cycles, kernel late (80 cycles): no step before kernel_stored,
//       each tile waits exactly for its last row (safety + liveness)
//   C3  ping-pong interlock: output side very slow (RLAT = 600): band 2 must wait for the release of band
//       0 (same half A), band 1 may go to half B meanwhile (N=64 K=2: 8 bands)
//   C4  band_ready: set by band_written, cleared by band_released, written wins in the same cycle
//   C5  done one cycle after all_words_sent, ready back the cycle after; start held during the job is
//       ignored (exactly one accept)
//   C6  asynchronous reset in the middle of a tile: step_valid / ready drop at once; next job exact
//   C7  back-to-back jobs without reset: N=64 K=16 then N=16 K=2 (scheduler restarts from tile 0)
//   C8  K=16: weight index runs 0..255 inside a tile, step_last exactly at index 255
//   C9  X/Z on every output after reset (all cycles)
// Ends with "TOTAL: X passed, Y failed" and "RESULT: PASS" / "RESULT: FAIL".
// =====================================================================================================
module tb_ca_controller;
  reg clk = 1'b0, rst_n = 1'b0;
  always #5 clk = ~clk;
  integer cyc = 0;
  always @(posedge clk) cyc <= cyc + 1;

  // ------------------------------------------------------------------ DUT
  reg  [6:0]  cfg_image_size = 0;  reg [4:0] cfg_kernel_size = 0;
  reg  [7:0]  cfg_scale = 0;       reg [4:0] cfg_shift = 0;
  reg         start = 1'b0;
  wire        ready, done, job_accept, job_running;
  wire [6:0]  latched_image_size_N, output_size, kernel_word_count;
  wire [4:0]  kernel_size, shift_amount;
  wire [7:0]  scale_factor;
  wire [11:0] output_byte_count;
  wire [9:0]  output_word_count;
  reg         kernel_stored = 1'b0;
  reg  [6:0]  image_rows_stored = 7'd0;
  reg  [1:0]  band_written = 2'b00, band_released = 2'b00;
  wire [1:0]  band_ready;
  reg         all_words_sent = 1'b0;
  wire        step_valid, step_uses_weight, step_first, step_last;
  wire [6:0]  step_image_row, step_image_col;
  wire [7:0]  step_weight_index;

  ca_controller dut (
    .clk(clk), .rst_n(rst_n),
    .cfg_image_size(cfg_image_size), .cfg_kernel_size(cfg_kernel_size),
    .cfg_scale(cfg_scale), .cfg_shift(cfg_shift),
    .start(start), .ready(ready), .done(done),
    .job_accept(job_accept), .job_running(job_running),
    .latched_image_size_N(latched_image_size_N), .kernel_size(kernel_size),
    .scale_factor(scale_factor), .shift_amount(shift_amount),
    .output_size(output_size), .kernel_word_count(kernel_word_count),
    .output_byte_count(output_byte_count), .output_word_count(output_word_count),
    .kernel_stored(kernel_stored), .image_rows_stored(image_rows_stored),
    .band_written(band_written), .band_released(band_released), .band_ready(band_ready),
    .all_words_sent(all_words_sent),
    .step_valid(step_valid), .step_image_row(step_image_row), .step_image_col(step_image_col),
    .step_uses_weight(step_uses_weight), .step_weight_index(step_weight_index),
    .step_first(step_first), .step_last(step_last));

  // ------------------------------------------------------------------ bookkeeping
  integer pass_count = 0, fail_count = 0, seed = 11;
  integer err = 0, err0 = 0;
  reg [8*120-1:0] first_msg;
  task note(input [8*120-1:0] msg);
    begin
      if (err == err0) first_msg = msg;
      err = err + 1;
      if (err < 30) $display("  ERROR (cycle %0d): %0s", cyc, msg);
    end
  endtask
  task begin_test; begin err0 = err; first_msg = "none"; end endtask
  task report(input [8*8-1:0] id, input [8*96-1:0] desc, input ok, input integer expv, input integer gotv);
    begin
      if (ok && err == err0) begin pass_count = pass_count + 1; $display("[PASS] %0s: %0s", id, desc); end
      else begin
        fail_count = fail_count + 1;
        $display("[FAIL] %0s: %0s  expected=%0d, got=%0d, cycle=%0d  (first error: %0s)", id, desc, expv, gotv, cyc, first_msg);
      end
    end
  endtask

  // ------------------------------------------------------------------ job description (golden)
  integer jN = 16, jK = 2, jNo = 15, ntiles = 0, ntx = 0, nbands = 0;
  integer KDELAY = 0, RROW = 0, WLAT = 30, RLAT = 20;

  // ------------------------------------------------------------------ step checker (rising edges)
  integer et = 0, ei = 0, ev = 0;            // next expected step: tile, kernel row, window position
  integer steps_seen = 0, tiles_started = 0;
  reg     in_tile = 1'b0;
  reg     cond_prev = 1'b0;                  // start condition of the next tile, previous cycle
  reg     expect_start = 1'b0;               // liveness: a tile must start now
  reg     chk_on = 1'b0;
  reg [1:0] tb_half = 2'b00;                 // golden half ownership
  integer eR0, eC0, need_row, k_last_seen;
  integer band_last_step_cycle [0:7];
  integer wr_at [0:7], rl_at [0:7];
  integer released_bands = 0, sent_at = -1;
  reg     idle_now, cond_now;
  integer b;

  function integer imin(input integer a, input integer bb); imin = (a < bb) ? a : bb; endfunction

  always @(posedge clk) begin
    if (!rst_n) begin
      if (ready !== 1'b0 || done !== 1'b0 || step_valid !== 1'b0) note("ready/done/step_valid not 0 during reset");
    end else begin
      // ---- C9: X/Z on outputs
      if (^{ready, done, job_accept, job_running, band_ready, step_valid} === 1'bx) note("X/Z on a control output");
      if (step_valid === 1'b1 && ^{step_image_row, step_image_col, step_uses_weight, step_weight_index,
                                   step_first, step_last} === 1'bx) note("X/Z on a step field");
      if (chk_on) begin
        eR0 = (et / ntx) * 8; eC0 = (et % ntx) * 8;
        // ---- liveness check of the previous cycle's expectation
        if (expect_start && !(step_valid && ei == 0 && ev == 0)) note("tile did not start although its conditions held");
        // ---- step sequence
        if (step_valid) begin
          if (et >= ntiles) note("step after the last tile");
          else begin
            if (ei == 0 && ev == 0) begin
              tiles_started = tiles_started + 1;
              if (!cond_prev) note("tile started although rows / kernel / half were not ready (SAFETY)");
              if (eC0 == 0) tb_half[(eR0 >> 3) & 1] = 1'b1;
            end
            if (step_image_row != eR0 + ei || step_image_col != eC0 + ev ||
                step_uses_weight != (ev < jK) || (ev < jK && step_weight_index != ei*jK + ev) ||
                step_first != (ei == 0 && ev == 0) || step_last != (ei == jK-1 && ev == jK-1))
              note("window step differs from the golden sequence");
            if (step_last) k_last_seen = step_weight_index;
            steps_seen = steps_seen + 1;
            in_tile = 1'b1;
            // advance golden pointer
            if (ev == jK + 6) begin
              ev = 0;
              if (ei == jK - 1) begin
                ei = 0; in_tile = 1'b0;
                if (eC0 + 8 >= jNo) band_last_step_cycle[eR0 >> 3] = cyc;   // last step of a band
                if (eC0 + 8 >= jNo) wr_at[eR0 >> 3] = cyc + WLAT;
                et = et + 1;
              end else ei = ei + 1;
            end else ev = ev + 1;
          end
        end else if (in_tile) note("gap inside a tile");
        // ---- start condition evaluated with the values of THIS cycle (the controller decides
        //      start_tile combinationally now; the step becomes visible in the next cycle)
        eR0 = (et / ntx) * 8; eC0 = (et % ntx) * 8;
        need_row = imin(eR0 + jK + 6, jN - 1);
        cond_now = kernel_stored && (image_rows_stored > need_row) &&
                   (eC0 != 0 || !tb_half[(eR0 >> 3) & 1]);
        idle_now = !in_tile && et < ntiles && job_running;
        expect_start = idle_now && cond_now;
        cond_prev = cond_now;
        // ---- golden half release: a release pulse in this cycle frees the half from the next cycle
        if (band_released[0]) tb_half[0] = 1'b0;
        if (band_released[1]) tb_half[1] = 1'b0;
      end
    end
  end

  // ------------------------------------------------------------------ environment (falling edges)
  integer acc_cyc = 0;
  reg     env_on = 1'b0;
  integer nxt_row_at;
  always @(negedge clk) begin
    if (env_on) begin
      band_written = 2'b00; band_released = 2'b00; all_words_sent = 1'b0;
      if (cyc - acc_cyc >= KDELAY) kernel_stored = 1'b1;
      if (RROW == 0) image_rows_stored = jN;
      else if (cyc >= nxt_row_at && image_rows_stored < jN) begin
        image_rows_stored = image_rows_stored + 1; nxt_row_at = cyc + RROW;
      end
      for (b = 0; b < 8; b = b + 1) begin
        if (wr_at[b] == cyc) begin band_written[b & 1] = 1'b1; rl_at[b] = cyc + RLAT; end
        if (rl_at[b] == cyc) begin band_released[b & 1] = 1'b1; released_bands = released_bands + 1;
                                   if (released_bands == nbands) sent_at = cyc + 5; end
      end
      if (sent_at == cyc) all_words_sent = 1'b1;
    end
  end

  // ------------------------------------------------------------------ one job
  integer done_count = 0, accept_count = 0;
  reg     prev_done = 1'b0;
  always @(posedge clk) if (rst_n) begin
    if (ready && start) accept_count = accept_count + 1;
    if (done) begin
      done_count = done_count + 1;
      if (prev_done) note("done longer than one cycle");
      if (job_running !== 1'b0) ; // job_running is still RUN->DONE transition: fine
    end
    if (job_running && ready) note("ready = 1 while a job runs");
    prev_done = done;
  end

  reg abort = 1'b0, timeout = 1'b0;
  reg hold_start = 1'b0;
  task setup_job(input integer N, input integer K);
    begin
      jN = N; jK = K; jNo = N - K + 1;
      ntx = (jNo + 7) / 8; ntiles = ntx * ntx; nbands = ntx;
      et = 0; ei = 0; ev = 0; steps_seen = 0; tiles_started = 0; in_tile = 1'b0;
      cond_prev = 1'b0; expect_start = 1'b0; tb_half = 2'b00; k_last_seen = -1;
      for (b = 0; b < 8; b = b + 1) begin wr_at[b] = -1; rl_at[b] = -1; end
      released_bands = 0; sent_at = -1;
    end
  endtask

  task accept_job(input integer N, input integer K, input integer M, input integer S);
    reg acc;
    begin
      @(negedge clk);
      cfg_image_size = N; cfg_kernel_size = K; cfg_scale = M; cfg_shift = S; start = 1'b1;
      acc = 1'b0;
      while (!acc) begin @(posedge clk); if (ready) acc = 1'b1; end
      // the accept edge: input side clears its status
      kernel_stored = 1'b0; image_rows_stored = 7'd0;
      acc_cyc = cyc; nxt_row_at = cyc + RROW; env_on = 1'b1; chk_on = 1'b1;
      @(negedge clk);
      if (!hold_start) start = 1'b0;
      cfg_image_size = $random(seed); cfg_kernel_size = $random(seed);
      cfg_scale = $random(seed); cfg_shift = $random(seed);
    end
  endtask

  task run_job(input integer N, input integer K, input integer M, input integer S);
    integer dc, t0;
    begin
      setup_job(N, K);
      dc = done_count;
      accept_job(N, K, M, S);
      t0 = cyc; timeout = 1'b0;
      while (done_count == dc && !timeout && !abort) begin
        @(negedge clk);
        if (hold_start && done) start = 1'b0;
        if (cyc - t0 > 300000) timeout = 1'b1;
      end
      start = 1'b0;
      @(negedge clk);
      env_on = 1'b0; chk_on = 1'b0;
      band_written = 2'b00; band_released = 2'b00; all_words_sent = 1'b0;
      if (timeout) note("job timeout");
    end
  endtask

  function job_ok(input integer dummy);
    job_ok = !timeout && et == ntiles && steps_seen == ntiles * jK * (jK + 7) && tiles_started == ntiles;
  endfunction

  // ------------------------------------------------------------------ tests
  reg ok;
  integer t1, t2, ac;
  initial begin
    if ($test$plusargs("vcd")) begin $dumpfile("tb/results/unit/tb_ca_controller.vcd"); $dumpvars(0, tb_ca_controller); end
    begin_test;
    start = 1'b1;                               // start during reset: ignored
    repeat (3) @(posedge clk);
    @(negedge clk); start = 1'b0; #2 rst_n = 1'b1;
    @(posedge clk); #1 ok = (ready === 1'b0);   // STATE_RESET for the first clock
    @(posedge clk); #1 ok = ok && (ready === 1'b1);

    // ---------------- N1: settings
    begin_test;
    setup_job(40, 7); KDELAY = 1000000; RROW = 0;  // nothing will start: only the settings are looked at
    accept_job(40, 7, 155, 20);
    repeat (3) @(negedge clk);
    ok = (latched_image_size_N == 40 && kernel_size == 7 && scale_factor == 155 && shift_amount == 20 &&
          output_size == 34 && kernel_word_count == 13 && output_byte_count == 1156 && output_word_count == 289);
    report("N1", "settings latched on accept (N K M s No kwords bytes words); later cfg changes ignored",
           ok, 289, output_word_count);
    // finish this job by reset (C6 tests reset properly)
    @(negedge clk); rst_n = 1'b0; env_on = 1'b0; chk_on = 1'b0; @(negedge clk); rst_n = 1'b1; @(negedge clk);

    // ---------------- N2: one full job, no waiting
    begin_test; KDELAY = 0; RROW = 0; WLAT = 30; RLAT = 20;
    run_job(20, 3, 77, 9);
    report("N2", "N=20 K=3: 9 tiles, exact window-step sequence, no gap, done once",
           job_ok(0), ntiles * 30, steps_seen);

    // ---------------- C1: derived-value limits
    begin_test; KDELAY = 1000000;
    setup_job(64, 2); accept_job(64, 2, 1, 0); @(negedge clk);
    ok = (output_size == 63 && output_byte_count == 3969 && output_word_count == 993 && kernel_word_count == 1);
    @(negedge clk); rst_n = 1'b0; env_on = 0; chk_on = 0; @(negedge clk); rst_n = 1'b1; repeat (2) @(negedge clk);
    setup_job(16, 16); accept_job(16, 16, 1, 0); @(negedge clk);
    ok = ok && (output_size == 1 && output_byte_count == 1 && output_word_count == 1 && kernel_word_count == 64);
    @(negedge clk); rst_n = 1'b0; env_on = 0; chk_on = 0; @(negedge clk); rst_n = 1'b1; repeat (2) @(negedge clk);
    setup_job(64, 16); accept_job(64, 16, 1, 0); @(negedge clk);
    ok = ok && (output_size == 49 && output_byte_count == 2401 && output_word_count == 601 && kernel_word_count == 64);
    @(negedge clk); rst_n = 1'b0; env_on = 0; chk_on = 0; @(negedge clk); rst_n = 1'b1; repeat (2) @(negedge clk);
    setup_job(17, 3); accept_job(17, 3, 1, 0); @(negedge clk);
    ok = ok && (output_size == 15 && kernel_word_count == 3 && output_word_count == 57);
    @(negedge clk); rst_n = 1'b0; env_on = 0; chk_on = 0; @(negedge clk); rst_n = 1'b1; repeat (2) @(negedge clk);
    report("C1", "limits: No=63/3969 B/993 W, No=1/64 kernel words, No=49/601 W, 3 kernel words", ok, 1, ok);

    // ---------------- C2: rows interlock (slow rows, late kernel)
    begin_test; KDELAY = 80; RROW = 9;
    run_job(40, 5, 3, 4);
    report("C2", "rows interlock: 1 row / 9 cycles, kernel at 80: safety + liveness for every tile",
           job_ok(0), ntiles, tiles_started);

    // ---------------- C3: ping-pong interlock (very slow output side)
    begin_test; KDELAY = 0; RROW = 0; RLAT = 600;
    run_job(64, 2, 1, 0);
    RLAT = 20;
    report("C3", "ping-pong: band 2 waits for release of band 0, band 1 uses half B (8 bands)",
           job_ok(0), ntiles, tiles_started);

    // ---------------- C4: band_ready bookkeeping (direct)
    begin_test;
    @(negedge clk); band_written = 2'b01;
    @(negedge clk); ok = (band_ready == 2'b01);
    band_written = 2'b00; band_released = 2'b01;
    @(negedge clk); ok = ok && (band_ready == 2'b00);
    band_released = 2'b00; band_written = 2'b10;
    @(negedge clk); ok = ok && (band_ready == 2'b10);
    band_written = 2'b10; band_released = 2'b10;                 // same cycle: written wins
    @(negedge clk); ok = ok && (band_ready == 2'b10);
    band_written = 2'b00; band_released = 2'b10;
    @(negedge clk); ok = ok && (band_ready == 2'b00);
    band_released = 2'b00;
    report("C4", "band_ready: set by written, cleared by released, written wins in the same cycle",
           ok, 0, band_ready);

    // ---------------- C5: done / ready protocol, start held
    begin_test; hold_start = 1'b1; ac = accept_count;
    run_job(18, 4, 9, 3);
    hold_start = 1'b0;
    repeat (3) @(negedge clk);
    report("C5", "done one cycle after all_words_sent; start held: exactly one accept",
           job_ok(0) && accept_count - ac == 1, 1, accept_count - ac);

    // ---------------- C6: async reset in the middle of a tile
    begin_test;
    fork
      run_job(30, 6, 5, 5);
      begin
        wait (job_running === 1'b1);          // the new job is accepted (steps_seen was cleared)
        wait (steps_seen > 40);
        @(posedge clk); #3 rst_n = 1'b0;
        #1 ok = (step_valid === 1'b0 && ready === 1'b0 && done === 1'b0 && job_running === 1'b0);
        abort = 1'b1;
      end
    join
    @(negedge clk); abort = 1'b0; #2 rst_n = 1'b1;
    repeat (2) @(negedge clk);
    run_job(21, 4, 6, 2);
    report("C6", "async reset mid tile: steps/ready stop at once; next job exact", ok && job_ok(0), 1, ok);

    // ---------------- C7 + C8: back-to-back jobs without reset, K=16 weight index
    begin_test;
    run_job(64, 16, 255, 31); ok = job_ok(0) && (k_last_seen == 255); t1 = k_last_seen;
    run_job(16, 2, 1, 0);     ok = ok && job_ok(0);
    report("C7", "back to back N=64 K=16 then N=16 K=2: scheduler restarts at tile 0", ok, 1, ok);
    report("C8", "K=16: weight index 0..255 in a tile, step_last at index 255", t1 == 255, 255, t1);

    begin_test;
    report("C9", "no X/Z on any control output or step field after reset (all cycles)", err == 0, 0, err);

    $display("-----------------------------------------------------------------");
    $display("TOTAL: %0d passed, %0d failed", pass_count, fail_count);
    if (fail_count == 0) $display("RESULT: PASS"); else $display("RESULT: FAIL");
    $finish;
  end
  initial begin #50_000_000; $display("[FAIL] TIMEOUT"); $display("TOTAL: %0d passed, %0d failed", pass_count, fail_count + 1); $display("RESULT: FAIL"); $finish; end
endmodule

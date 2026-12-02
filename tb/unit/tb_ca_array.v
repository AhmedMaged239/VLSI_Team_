`timescale 1ns/1ps
// =====================================================================================================
// tb_ca_array.v  --  UNIT test of ca_array (8 x 8 output-stationary systolic array, 64 x ca_pe, with
//                    the downward hold-then-shift drain)
// -----------------------------------------------------------------------------------------------------
// The testbench plays the loader EXACTLY as the timing contract of ca_loader.v describes it, from a
// timeline of window steps (one per cycle, the controller's order: for i < K, for v < K+7):
//     cycle c, lane r pixel  = pixel of step c-1-r, image row (step row + r), column (step column)
//     cycle c, weight / valid / first / last = step c-8  (only steps with v < K carry a weight)
// Golden model: plain convolution, independent of the array internals:
//     PE(r, c) of a tile = sum_{i,u} W[i][u] * I[r+i][c+u]
// Drain contract (ca_array.v): s_L = timeline index of the tile's last step; exit k (k = 0..7) is
// array row 7-k, on result_row in cycle s_L + 17 + 2k with result_row_valid = 1.
//
//   N1  one K=3 random tile: 8 exits, row 7 first, exact values, exact cycles
//   N2  one K=16 all-255 tile: every PE = 16,646,400 (24-bit maximum)
//   C1  six K=2 tiles back to back (18 cycles apart: the closest the controller can issue them):
//       the drain of tile t overlaps the MACs of tile t+1; row_shift gating must protect them
//   C2  K=2 tiles with gaps of 1..6 idle cycles (finish7 lands at every drain phase)
//   C3  X on every pixel lane and on the weight while valid = 0 (between tiles): sums never X
//   C4  asynchronous reset in the middle of a drain: result_row_valid drops at once, no stray exit
//       afterwards; the next tile is exact
//   C5  all-255 tile then all-0 tile back to back: no stale sum survives (first restarts the sum)
//   C6  idle after reset: result_row_valid = 0 (never X), no exit without a tile
//   C7  mixed sizes back to back: K=5, K=2, K=7, K=3 (tile lengths 60, 18, 98, 30)
// Ends with "TOTAL: X passed, Y failed" and "RESULT: PASS" / "RESULT: FAIL".
// =====================================================================================================
module tb_ca_array;
  reg clk = 1'b0, rst_n = 1'b0;
  always #5 clk = ~clk;

  reg  [7:0]   weight_to_array = 8'd0;
  reg          weight_valid = 1'b0, weight_first = 1'b0, weight_last = 1'b0;
  reg  [63:0]  pixels_to_array = 64'd0;
  wire [191:0] result_row;
  wire         result_row_valid;

  ca_array dut (.clk(clk), .rst_n(rst_n),
                .weight_to_array(weight_to_array), .weight_valid(weight_valid),
                .weight_first(weight_first), .weight_last(weight_last),
                .pixels_to_array(pixels_to_array),
                .result_row(result_row), .result_row_valid(result_row_valid));

  // ------------------------------------------------------------------ bookkeeping
  integer pass_count = 0, fail_count = 0, seed = 5;
  task report(input [8*8-1:0] id, input [8*90-1:0] desc, input ok, input integer expv, input integer gotv);
    begin
      if (ok) begin pass_count = pass_count + 1; $display("[PASS] %0s: %0s", id, desc); end
      else begin
        fail_count = fail_count + 1;
        $display("[FAIL] %0s: %0s  expected=%0d, got=%0d, cycle=%0d", id, desc, expv, gotv, tl_c);
      end
    end
  endtask

  // ------------------------------------------------------------------ tiles and timeline
  localparam MAXT = 8, MAXS = 4096;
  reg  [7:0]  img [0:MAXT*576-1];             // per tile: a 24 x 24 image window (enough for K <= 16)
  reg  [7:0]  ker [0:MAXT*256-1];
  integer     expv [0:MAXT*64-1];             // golden PE sums
  integer     tile_last [0:MAXT-1];           // timeline index of the tile's last step
  integer     ntiles = 0, nsteps = 0;
  reg         st_v [0:MAXS-1], st_wv [0:MAXS-1], st_f [0:MAXS-1], st_l [0:MAXS-1];
  integer     st_y [0:MAXS-1], st_x [0:MAXS-1], st_k [0:MAXS-1], st_t [0:MAXS-1];
  reg         pad_x = 1'b0;                   // C3: X instead of 0 on the data while not valid

  function [7:0] pick(input integer pattern);
    begin
      case (pattern) 0: pick = $random(seed); 1: pick = 8'hFF; 2: pick = 8'h00; default: pick = 8'h01; endcase
    end
  endfunction

  task clear_timeline;
    begin ntiles = 0; nsteps = 0; end
  endtask

  task add_tile(input integer K, input integer gap, input integer pattern);
    integer i, u, v, r, c, t, acc;
    begin
      t = ntiles; ntiles = ntiles + 1;
      for (i = 0; i < 576; i = i + 1) img[t*576 + i] = pick(pattern);
      for (i = 0; i < K*K; i = i + 1) ker[t*256 + i] = pick(pattern);
      for (r = 0; r < 8; r = r + 1)
        for (c = 0; c < 8; c = c + 1) begin
          acc = 0;
          for (i = 0; i < K; i = i + 1)
            for (u = 0; u < K; u = u + 1)
              acc = acc + img[t*576 + (r+i)*24 + (c+u)] * ker[t*256 + i*K + u];
          expv[t*64 + r*8 + c] = acc;
        end
      for (i = 0; i < gap; i = i + 1) begin st_v[nsteps] = 1'b0; nsteps = nsteps + 1; end
      for (i = 0; i < K; i = i + 1)
        for (v = 0; v < K + 7; v = v + 1) begin
          st_v[nsteps] = 1'b1; st_t[nsteps] = t; st_y[nsteps] = i; st_x[nsteps] = v;
          st_wv[nsteps] = (v < K); st_k[nsteps] = i*K + v;
          st_f[nsteps]  = (i == 0 && v == 0); st_l[nsteps] = (i == K-1 && v == K-1);
          if (i == K-1 && v == K-1) tile_last[t] = nsteps;
          nsteps = nsteps + 1;
        end
    end
  endtask

  // ------------------------------------------------------------------ loader stand-in (falling edges)
  integer tl_c = -1000;                        // timeline cycle of the current inputs
  reg     tl_run = 1'b0;
  integer ln, s, y, x;
  always @(negedge clk) begin
    if (tl_run) tl_c = tl_c + 1;
    for (ln = 0; ln < 8; ln = ln + 1) begin
      s = tl_c - 1 - ln;
      if (tl_run && s >= 0 && s < nsteps && st_v[s]) begin
        y = st_y[s] + ln; x = st_x[s];
        pixels_to_array[8*ln +: 8] = (y < 24 && x < 24) ? img[st_t[s]*576 + y*24 + x] : 8'd0;
      end else
        pixels_to_array[8*ln +: 8] = pad_x ? 8'bx : 8'd0;
    end
    s = tl_c - 8;
    if (tl_run && s >= 0 && s < nsteps && st_v[s] && st_wv[s]) begin
      weight_to_array = ker[st_t[s]*256 + st_k[s]];
      weight_valid = 1'b1; weight_first = st_f[s]; weight_last = st_l[s];
    end else begin
      weight_to_array = pad_x ? 8'bx : 8'd0;
      weight_valid = 1'b0; weight_first = 1'b0; weight_last = 1'b0;
    end
  end

  // ------------------------------------------------------------------ exit monitor (rising edges)
  integer ex_t = 0, ex_k = 0, ex_bad = 0, ex_badcyc = 0, ex_extra = 0, ex_x = 0, cc, row;
  integer first_bad_exp = 0, first_bad_got = 0;
  reg     mon_on = 1'b0;
  always @(posedge clk) begin
    if (rst_n && mon_on) begin
      if (result_row_valid === 1'bx) ex_x = ex_x + 1;
      if (result_row_valid === 1'b1) begin
        if (ex_t >= ntiles) ex_extra = ex_extra + 1;
        else begin
          if (tl_c != tile_last[ex_t] + 17 + 2*ex_k) ex_badcyc = ex_badcyc + 1;
          row = 7 - ex_k;
          for (cc = 0; cc < 8; cc = cc + 1)
            if (result_row[24*cc +: 24] !== expv[ex_t*64 + row*8 + cc]) begin
              if (ex_bad == 0) begin first_bad_exp = expv[ex_t*64 + row*8 + cc]; first_bad_got = result_row[24*cc +: 24]; end
              ex_bad = ex_bad + 1;
            end
          ex_k = ex_k + 1;
          if (ex_k == 8) begin ex_k = 0; ex_t = ex_t + 1; end
        end
      end
    end
  end

  task start_monitor;
    begin ex_t = 0; ex_k = 0; ex_bad = 0; ex_badcyc = 0; ex_extra = 0; ex_x = 0; mon_on = 1'b1; end
  endtask

  // run the timeline to the end plus the last drain
  task run_timeline;
    begin
      start_monitor;
      @(posedge clk); tl_c = -1; tl_run = 1'b1;
      while (tl_c < nsteps + 40) @(posedge clk);
      tl_run = 1'b0; tl_c = -1000;
      repeat (3) @(posedge clk);
    end
  endtask

  function timeline_ok(input integer dummy);
    timeline_ok = (ex_t == ntiles && ex_k == 0 && ex_bad == 0 && ex_badcyc == 0 && ex_extra == 0 && ex_x == 0);
  endfunction

  task report_timeline(input [8*8-1:0] id, input [8*90-1:0] desc);
    begin
      if (ex_bad) $display("  wrong sums: %0d (first: expected %0d, got %0d)", ex_bad, first_bad_exp, first_bad_got);
      if (ex_badcyc) $display("  exits at a wrong cycle: %0d", ex_badcyc);
      report(id, desc, timeline_ok(0), ntiles * 8, ex_t * 8 + ex_k);
    end
  endtask

  // ------------------------------------------------------------------ tests
  integer i, k;
  reg ok;
  initial begin
    if ($test$plusargs("vcd")) begin $dumpfile("tb/results/unit/tb_ca_array.vcd"); $dumpvars(0, tb_ca_array); end
    repeat (2) @(posedge clk);
    #1 ok = (result_row_valid === 1'b0);
    @(negedge clk); #2 rst_n = 1'b1;

    // C6: idle after reset
    start_monitor;
    for (i = 0; i < 50; i = i + 1) begin @(posedge clk); #1 if (result_row_valid !== 1'b0) ok = 1'b0; end
    report("C6", "result_row_valid 0 during reset and while idle (never X, no exit without a tile)",
           ok && ex_extra == 0 && ex_x == 0, 0, ex_extra);

    clear_timeline; add_tile(3, 2, 0); run_timeline;
    report_timeline("N1", "one K=3 tile: row 7 first, exits 2 cycles apart at s_L+17+2k, exact sums");

    clear_timeline; add_tile(16, 0, 1); run_timeline;
    report_timeline("N2", "one K=16 all-255 tile: every PE = 16,646,400");

    clear_timeline; for (k = 0; k < 6; k = k + 1) add_tile(2, 0, 0); run_timeline;
    report_timeline("C1", "six K=2 tiles back to back (18 cycles apart): drain overlaps next tile");

    clear_timeline; for (k = 1; k <= 6; k = k + 1) add_tile(2, k, 0); run_timeline;
    report_timeline("C2", "K=2 tiles with 1..6 idle cycles between: every drain phase");

    pad_x = 1'b1;
    clear_timeline; add_tile(4, 5, 0); add_tile(3, 9, 0); add_tile(2, 3, 0); run_timeline;
    pad_x = 1'b0;
    report_timeline("C3", "X on all lanes and weight while valid = 0: sums exact, never X");

    // C4: reset during the drain of a tile
    clear_timeline; add_tile(3, 0, 0);
    start_monitor;
    @(posedge clk); tl_c = -1; tl_run = 1'b1;
    while (tl_c < tile_last[0] + 20) @(posedge clk);       // 1-2 exits are out, the drain is running
    #3 rst_n = 1'b0;                                        // between edges
    #1 ok = (result_row_valid === 1'b0) && (ex_k >= 1) && (ex_k < 8);
    tl_run = 1'b0; tl_c = -1000; mon_on = 1'b0;
    @(negedge clk); #2 rst_n = 1'b1;
    start_monitor;  ntiles = 0;                             // no exit is expected now
    repeat (30) @(posedge clk);
    ok = ok && (ex_extra == 0);
    clear_timeline; add_tile(5, 0, 0); run_timeline;
    report("C4", "async reset mid drain: valid drops at once, no stray exits, next tile exact",
           ok && timeline_ok(0), 1, ok);

    clear_timeline; add_tile(5, 0, 1); add_tile(5, 0, 2); add_tile(5, 0, 3); run_timeline;
    report_timeline("C5", "all-255 -> all-0 -> all-1 tiles back to back: no stale sum");

    clear_timeline; add_tile(5, 0, 0); add_tile(2, 0, 0); add_tile(7, 0, 0); add_tile(3, 0, 0); run_timeline;
    report_timeline("C7", "mixed K=5, K=2, K=7, K=3 tiles back to back");

    $display("-----------------------------------------------------------------");
    $display("TOTAL: %0d passed, %0d failed", pass_count, fail_count);
    if (fail_count == 0) $display("RESULT: PASS"); else $display("RESULT: FAIL");
    $finish;
  end
  initial begin #5_000_000; $display("[FAIL] TIMEOUT"); $display("TOTAL: %0d passed, %0d failed", pass_count, fail_count + 1); $display("RESULT: FAIL"); $finish; end
endmodule

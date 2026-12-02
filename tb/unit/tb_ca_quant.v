// =====================================================================================================
// tb_ca_quant.v  --  unit test of ca_quant (one rescaling unit, 2-stage pipeline)
// -----------------------------------------------------------------------------------------------------
// Plays the output stage: a new sum on acc in every cycle (back to back), M and s constant while sums
// are in the pipeline, X on acc while nothing is sent.  Checks that q, exactly 2 cycles after each sum,
// equals out = min(round(acc x M / 2^s), 255) as computed by model/gold.py: <case>.vec is made by
// gen_quant_test.py (exact halves, the clamp edges, s = 0 and s = 31, the 33-bit sum).
//
//   vvp -n tb_ca_quant.vvp +case=<path without extension>      (reads .cfg .vec)
// Ends with "RESULT: PASS" or "RESULT: FAIL".
// =====================================================================================================
`timescale 1ns/1ps
module tb_ca_quant;
  reg clk = 1'b0;
  always #5 clk = ~clk;

  // ---------------------------------------------------------------- DUT
  reg  [23:0] acc = 24'bx;
  reg  [7:0]  m = 8'd1;
  reg  [4:0]  s = 5'd0;
  wire [7:0]  q;

  ca_quant u_quant (.clk(clk), .acc(acc), .m(m), .s(s), .q(q));

  // ---------------------------------------------------------------- the sums in flight
  // *1 = on the DUT input now, *2 = one cycle older, *3 = two cycles older: its result is on q
  reg        v1 = 1'b0, v2 = 1'b0, v3 = 1'b0;
  reg [7:0]  e1, e2, e3;
  reg [23:0] a1, a2, a3;
  integer    nchk = 0, errs = 0, ngroups = 0;
  always @(posedge clk) begin
    if (v3) begin
      nchk = nchk + 1;
      if (q !== e3) begin
        errs = errs + 1;
        if (errs < 20) $display("ERROR M=%0d s=%0d acc=%0d: q=%0d, expected %0d", m, s, a3, q, e3);
      end
    end
    v3 <= v2; e3 <= e2; a3 <= a2;
    v2 <= v1; e2 <= e1; a2 <= a1;
  end

  // ---------------------------------------------------------------- run
  reg [8*512-1:0] cname, fn;
  integer fd, rr, nvec, i, vm, vs;
  reg [23:0] vacc;
  reg [7:0]  vexp;

  initial begin
    if ($test$plusargs("corners")) begin run_corners; $finish; end      // added corner tests (end of file)
    if (!$value$plusargs("case=%s", cname)) begin $display("ERROR: +case=<path> missing"); $finish; end
    if ($test$plusargs("vcd")) begin $dumpfile("tb_ca_quant.vcd"); $dumpvars(0, tb_ca_quant); end
    $sformat(fn, "%0s.cfg", cname); fd = $fopen(fn, "r");
    if (fd == 0) begin $display("ERROR: cannot open %0s", fn); $finish; end
    rr = $fscanf(fd, "%d", nvec); $fclose(fd);
    $sformat(fn, "%0s.vec", cname); fd = $fopen(fn, "r");
    if (fd == 0) begin $display("ERROR: cannot open %0s", fn); $finish; end
    repeat (3) @(posedge clk);
    for (i = 0; i < nvec; i = i + 1) begin
      rr = $fscanf(fd, "%d %d %h %h", vm, vs, vacc, vexp);
      if (rr != 4) begin $display("ERROR: vector %0d cannot be read", i); $display("RESULT: FAIL"); $finish; end
      @(negedge clk);
      if (i == 0 || vm[7:0] !== m || vs[4:0] !== s) begin
        v1 = 1'b0; acc = 24'bx;                       // empty the pipeline, then change M and s
        repeat (3) @(negedge clk);
        m = vm; s = vs; ngroups = ngroups + 1;
      end
      acc = vacc; a1 = vacc; e1 = vexp; v1 = 1'b1;
    end
    $fclose(fd);
    @(negedge clk); v1 = 1'b0; acc = 24'bx;
    repeat (5) @(posedge clk);
    if (nchk != nvec || nvec == 0) begin
      errs = errs + 1; $display("ERROR: %0d results checked, expected %0d", nchk, nvec);
    end
    $display("%0d vectors, %0d (M, s) groups, %0d errors", nchk, ngroups, errs);
    if (errs == 0) $display("RESULT: PASS"); else $display("RESULT: FAIL");
    $finish;
  end

  initial begin #50000000; $display("ERROR: timeout"); $display("RESULT: FAIL"); $finish; end
  // =====================================================================================================
  // ADDED CORNER TESTS  (run with +corners;  sh scripts/sim/run_tb_quant.sh runs them after the cases)
  // -----------------------------------------------------------------------------------------------------
  // Golden model inside the testbench (independent of model/gold.py and of the RTL formula):
  //     q = min( floor( (2*acc*M + 2^s) / 2^(s+1) ), 255 )         (64-bit arithmetic)
  // The sums go through the same pipeline checker as the cases above (q compared 2 cycles later).
  //   C1  acc = 16,646,400 (largest legal sum), M = 255, s = 31 -> 2: acc*M + 2^30 needs 33 bits
  //   C2  s = 0 (no rounding term): acc*M = 254 / 255 / 256 / 65,535 -> 254 / 255 / 255 / 255 (clamp)
  //   C3  exact .5 for every s = 1..31 (M = 1, acc = 2^(s-1) * odd): must round UP; and just below .5
  //       (acc = 2^(s-1) - 1) must round DOWN
  //   C4  exhaustive (M, s) grid: every M = 1..255 x every s = 0..31 at acc = 0, 1, 16,646,400,
  //       2^(s-1) and 0xFFFFFF (the largest 24-bit value: acc*M + rnd uses all 33 bits)
  //   C5  back-to-back stream alternating 0 / 16,646,400 / 1 / 0xFFFFFF with M = 255, s = 16: a new sum
  //       every cycle, q exactly 2 cycles later (no stage skew, nothing kept from the previous sum)
  //   C6  q is never X/Z for a valid sum (part of every check: !== compares X as a mismatch)
  // =====================================================================================================
  integer pass_count = 0, fail_count = 0;
  localparam [23:0] ACC_MAX = 24'd16646400;

  function [7:0] qgold(input [23:0] a, input [7:0] mm, input [4:0] ss);
    reg [63:0] t;
    begin
      t = ((64'd2 * a * mm) + (64'd1 << ss)) >> (ss + 1);
      qgold = (t > 64'd255) ? 8'hFF : t[7:0];
    end
  endfunction

  task qsend(input [23:0] a, input [7:0] mm, input [4:0] ss);
    begin
      @(negedge clk);
      if (mm !== m || ss !== s) begin                 // M and s are job constants: empty the pipe first
        v1 = 1'b0; acc = 24'bx;
        repeat (3) @(negedge clk);
        m = mm; s = ss;
      end
      acc = a; a1 = a; e1 = qgold(a, mm, ss); v1 = 1'b1;
    end
  endtask

  task qflush;
    begin @(negedge clk); v1 = 1'b0; acc = 24'bx; repeat (4) @(posedge clk); end
  endtask

  task qreport(input [8*8-1:0] id, input [8*96-1:0] desc, input integer e0, input integer n0, input integer nexp);
    begin
      if (errs == e0 && nchk - n0 == nexp) begin
        pass_count = pass_count + 1; $display("[PASS] %0s: %0s  (%0d sums)", id, desc, nchk - n0);
      end else begin
        fail_count = fail_count + 1;
        $display("[FAIL] %0s: %0s  expected=%0d, got=%0d, cycle=%0t  (wrong results: %0d)",
                 id, desc, nexp, nchk - n0, $time / 10000, errs - e0);
      end
    end
  endtask

  integer ce, cn, cm, cs, cx, codd;
  task run_corners;
    begin
      $display("tb_ca_quant: corner tests");
      repeat (3) @(posedge clk);
      // C1
      ce = errs; cn = nchk;
      if (qgold(ACC_MAX, 8'd255, 5'd31) != 8'd2) $display("  testbench golden model error (C1)");
      qsend(ACC_MAX, 8'd255, 5'd31); qflush;
      qreport("C1", "acc=16,646,400 M=255 s=31 -> 2 (33-bit round sum)", ce, cn, 1);
      // C2
      ce = errs; cn = nchk;
      qsend(24'd254, 8'd1, 5'd0); qsend(24'd255, 8'd1, 5'd0); qsend(24'd256, 8'd1, 5'd0);
      qsend(24'd0, 8'd1, 5'd0);   qsend(24'd257, 8'd255, 5'd0); qsend(24'd1, 8'd255, 5'd0);
      qsend(24'd2, 8'd128, 5'd0); qsend(24'd1, 8'd254, 5'd0);   qflush;
      qreport("C2", "s=0 (no rounding term): values 254/255 and clamp at 256 and above", ce, cn, 8);
      // C3
      ce = errs; cn = nchk; cx = 0;
      for (cs = 1; cs < 32; cs = cs + 1) begin
        for (codd = 1; codd <= 7; codd = codd + 2)
          if ((codd << (cs - 1)) < (1 << 24)) begin qsend(codd << (cs - 1), 8'd1, cs); cx = cx + 1; end
        if (cs >= 2) begin qsend((1 << (cs - 1)) - 1, 8'd1, cs); cx = cx + 1; end
      end
      qflush;
      qreport("C3", "exact .5 rounds UP for every s=1..31; just below .5 rounds DOWN", ce, cn, cx);
      // C4
      ce = errs; cn = nchk; cx = 0;
      for (cm = 1; cm < 256; cm = cm + 1)
        for (cs = 0; cs < 32; cs = cs + 1) begin
          qsend(24'd0, cm, cs); qsend(24'd1, cm, cs); qsend(ACC_MAX, cm, cs); qsend(24'hFFFFFF, cm, cs);
          cx = cx + 4;
          if (cs > 0 && cs <= 24) begin qsend(1 << (cs - 1), cm, cs); cx = cx + 1; end
        end
      qflush;
      qreport("C4", "exhaustive grid: every M=1..255 x s=0..31 at acc 0, 1, max, 2^(s-1), 0xFFFFFF", ce, cn, cx);
      // C5
      ce = errs; cn = nchk;
      for (cx = 0; cx < 64; cx = cx + 1)
        case (cx % 4)
          0: qsend(24'd0, 8'd255, 5'd16);
          1: qsend(ACC_MAX, 8'd255, 5'd16);
          2: qsend(24'd1, 8'd255, 5'd16);
          default: qsend(24'hFFFFFF, 8'd255, 5'd16);
        endcase
      qflush;
      qreport("C5", "back-to-back extremes, one sum per cycle, q exactly 2 cycles later", ce, cn, 64);
      // C6
      qreport("C6", "q never X/Z for a valid sum (all corner sums)", errs, nchk, 0);
      $display("-----------------------------------------------------------------");
      $display("TOTAL: %0d passed, %0d failed", pass_count, fail_count);
      if (fail_count == 0) $display("RESULT: PASS"); else $display("RESULT: FAIL");
    end
  endtask
endmodule

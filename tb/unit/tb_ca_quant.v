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
endmodule

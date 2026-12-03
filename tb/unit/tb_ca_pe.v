`timescale 1ns/1ps
// =====================================================================================================
// tb_ca_pe.v  --  UNIT test of ca_pe (one processing element of the 8 x 8 output-stationary array)
// -----------------------------------------------------------------------------------------------------
// The testbench plays the PE above (weight / valid / first / last / result_in), the PE on the right
// (pixel) and the drain controller (shift).  Inputs change on the falling edge.
// Golden model: the expected sum of a tile is computed by the testbench from the (weight, pixel) pairs
// it sends (sum since the MAC marked first), independently of the RTL.
// Timing contract (from ca_pe.v): an input pair sent in cycle t is registered at edge E(t+1); the MAC
// uses the registered values, so acc / result change at edge E(t+2).
//
//   N1  one 3x3 tile (9 MACs): result = sum, appears exactly 2 edges after the last MAC
//   N2  two tiles back to back (first of tile 2 right after last of tile 1): no clear cycle needed
//   C1  256 MACs of 255 x 255 = 16,646,400 (the 24-bit maximum, K = 16): no overflow
//   C2  valid = 0 bubbles inside a tile, with X on weight / pixel: the sum is unchanged, never X
//   C3  finish and shift in the same cycle: the PE's own finished sum wins
//   C4  shift without finish: result_out takes result_in;  no shift: result_out holds
//   C5  asynchronous reset in the middle of a tile (between edges): valid/first/last drop at once;
//       the next tile after reset is exact
//   C6  after reset release: valid/first/last are 0 (not X) and an idle PE never changes its result
//   C7  pass-through: weight/pixel/valid/first/last out = the inputs of the previous cycle (every cycle)
//   C8  first and last on the same MAC: result = that single product (the sum restarts from 0)
// Ends with "TOTAL: X passed, Y failed" and "RESULT: PASS" / "RESULT: FAIL".
// =====================================================================================================
module tb_ca_pe;
  reg clk = 1'b0, rst_n = 1'b0;
  always #5 clk = ~clk;
  integer cycle = 0;
  always @(posedge clk) cycle <= cycle + 1;

  reg  [7:0]  weight_in = 8'd0, pixel_in = 8'd0;
  reg         valid_in = 1'b0, first_in = 1'b0, last_in = 1'b0, shift = 1'b0;
  reg  [23:0] result_in = 24'd0;
  wire [7:0]  weight_out, pixel_out;
  wire        valid_out, first_out, last_out;
  wire [23:0] result_out;

  ca_pe dut (.clk(clk), .rst_n(rst_n),
             .weight_in(weight_in), .valid_in(valid_in), .first_in(first_in), .last_in(last_in),
             .pixel_in(pixel_in), .result_in(result_in), .shift(shift),
             .weight_out(weight_out), .valid_out(valid_out), .first_out(first_out), .last_out(last_out),
             .pixel_out(pixel_out), .result_out(result_out));

  // ------------------------------------------------------------------ bookkeeping
  integer pass_count = 0, fail_count = 0, seed = 3;
  task report(input [8*8-1:0] id, input [8*90-1:0] desc, input ok, input integer expv, input integer gotv);
    begin
      if (ok) begin pass_count = pass_count + 1; $display("[PASS] %0s: %0s", id, desc); end
      else begin
        fail_count = fail_count + 1;
        $display("[FAIL] %0s: %0s  expected=%0d, got=%0d, cycle=%0d", id, desc, expv, gotv, cycle);
      end
    end
  endtask

  // ------------------------------------------------------------------ C7 monitor: pass-through
  reg [7:0] pw, pp; reg pv, pf, pl, armed = 1'b0;
  integer passthru_err = 0;
  always @(posedge clk) begin
    #1;
    if (rst_n && armed) begin
      if (weight_out !== pw || pixel_out !== pp || valid_out !== pv || first_out !== pf || last_out !== pl)
        passthru_err = passthru_err + 1;
    end
  end
  always @(posedge clk) begin       // inputs as sampled by this edge
    pw <= weight_in; pp <= pixel_in; pv <= valid_in; pf <= first_in; pl <= last_in;
    armed <= rst_n;
  end

  // ------------------------------------------------------------------ drivers
  reg [31:0] gold;                  // golden running sum
  task mac(input [7:0] w, input [7:0] p, input f, input l);
    begin
      @(negedge clk);
      weight_in = w; pixel_in = p; valid_in = 1'b1; first_in = f; last_in = l;
      if (f) gold = 0;
      gold = gold + w * p;
    end
  endtask
  task bubble;                      // valid = 0, junk (X) on the data
    begin
      @(negedge clk);
      weight_in = 8'bx; pixel_in = 8'bx; valid_in = 1'b0; first_in = 1'bx; last_in = 1'bx;
    end
  endtask
  task idle;
    begin
      @(negedge clk);
      weight_in = $random(seed); pixel_in = $random(seed); valid_in = 1'b0; first_in = 1'b0; last_in = 1'b0;
    end
  endtask

  // ------------------------------------------------------------------ tests
  integer i, k;
  reg ok;
  reg [23:0] r_before, held;
  reg [31:0] g1;
  initial begin
    if ($test$plusargs("vcd")) begin $dumpfile("tb/results/unit/tb_ca_pe.vcd"); $dumpvars(0, tb_ca_pe); end
    repeat (2) @(posedge clk);
    // C6 part 1: outputs during reset
    #1 ok = (valid_out === 1'b0 && first_out === 1'b0 && last_out === 1'b0);
    @(negedge clk); #2 rst_n = 1'b1;
    // C6: after release, idle cycles, control outputs 0 (not X)
    for (i = 0; i < 5; i = i + 1) begin idle; #1 if (^{valid_out, first_out, last_out} === 1'bx || valid_out) ok = 1'b0; end
    report("C6", "control outputs 0 during reset and not X after release (idle PE)", ok, 0, valid_out);

    // N1: one 3x3 tile
    for (k = 0; k < 9; k = k + 1) mac($random(seed), $random(seed), k == 0, k == 8);
    r_before = result_out;
    @(posedge clk); #1 ok = (result_out === r_before);   // E(t+1): pair registered, result not yet
    idle;
    @(posedge clk); #1 ok = ok && (result_out === gold[23:0]);   // E(t+2): the finished sum
    report("N1", "3x3 tile: result = golden sum, exactly 2 edges after the last MAC", ok, gold, result_out);

    // N2: two tiles back to back
    for (k = 0; k < 4; k = k + 1) mac($random(seed), $random(seed), k == 0, k == 3);
    g1 = gold;
    for (k = 0; k < 4; k = k + 1) mac($random(seed), $random(seed), k == 0, k == 3);
    // tile-1 result appears 2 edges after its last MAC = during the second tile
    idle; @(posedge clk); #1;
    report("N2", "two tiles back to back: second sum restarts at first (no clear cycle)",
           result_out === gold[23:0] && g1 != gold, gold, result_out);

    // C1: 256 MACs of 255*255
    for (k = 0; k < 256; k = k + 1) mac(8'hFF, 8'hFF, k == 0, k == 255);
    idle; @(posedge clk); #1;
    report("C1", "256 x 255 x 255 = 16,646,400 (24-bit maximum, no overflow)",
           result_out === 24'd16646400 && gold == 16646400, 16646400, result_out);

    // C2: bubbles with X data inside a tile
    gold = 0;
    mac(8'd10, 8'd20, 1'b1, 1'b0);
    bubble; bubble;
    mac(8'd3, 8'd7, 1'b0, 1'b0);
    bubble;
    mac(8'd255, 8'd2, 1'b0, 1'b1);
    idle; @(posedge clk); #1;
    report("C2", "valid=0 bubbles with X data inside a tile: sum unchanged, no X",
           result_out === gold[23:0] && ^result_out !== 1'bx, gold, result_out);

    // C3: finish and shift in the same cycle -> own sum wins
    gold = 0;
    mac(8'd5, 8'd5, 1'b1, 1'b0);
    mac(8'd6, 8'd6, 1'b0, 1'b1);                 // last MAC driven now (cycle t)
    @(negedge clk);                              // cycle t+1: the MAC finishes at the next edge
    valid_in = 1'b0; first_in = 1'b0; last_in = 1'b0;
    shift = 1'b1; result_in = 24'hABCDEF;        // ... and a shift arrives in the same cycle
    @(posedge clk); #1;
    report("C3", "finish and shift in the same cycle: the PE's own sum wins",
           result_out === gold[23:0], gold, result_out);
    @(negedge clk); shift = 1'b0;

    // C4: shift alone takes result_in; no shift holds
    @(negedge clk); shift = 1'b1; result_in = 24'h123456;
    @(posedge clk); #1 ok = (result_out === 24'h123456);
    @(negedge clk); shift = 1'b0; result_in = 24'h654321; held = result_out;
    repeat (3) @(posedge clk); #1 ok = ok && (result_out === held);
    report("C4", "shift without finish takes result_in; without shift the result holds",
           ok, 24'h123456, result_out);

    // C5: async reset mid tile
    for (k = 0; k < 5; k = k + 1) mac($random(seed), $random(seed), k == 0, 1'b0);
    @(posedge clk); #3 rst_n = 1'b0;             // between edges
    #1 ok = (valid_out === 1'b0 && first_out === 1'b0 && last_out === 1'b0);
    @(negedge clk); valid_in = 1'b0; first_in = 1'b0; last_in = 1'b0;
    #2 rst_n = 1'b1;
    for (k = 0; k < 9; k = k + 1) mac($random(seed), $random(seed), k == 0, k == 8);
    idle; @(posedge clk); #1;
    report("C5", "async reset mid tile: control drops at once; next tile exact",
           ok && result_out === gold[23:0], gold, result_out);

    // C8: first and last on the same MAC
    mac(8'd200, 8'd201, 1'b1, 1'b1);
    idle; @(posedge clk); #1;
    report("C8", "first and last on one MAC: result = the single product 40,200",
           result_out === 24'd40200, 40200, result_out);

    // C7: pass-through monitor over the whole run
    idle; idle;
    report("C7", "weight/pixel/valid/first/last out = previous-cycle inputs, every cycle",
           passthru_err == 0, 0, passthru_err);

    $display("-----------------------------------------------------------------");
    $display("TOTAL: %0d passed, %0d failed", pass_count, fail_count);
    if (fail_count == 0) $display("RESULT: PASS"); else $display("RESULT: FAIL");
    $finish;
  end
  initial begin #2_000_000; $display("[FAIL] TIMEOUT"); $display("TOTAL: %0d passed, %0d failed", pass_count, fail_count + 1); $display("RESULT: FAIL"); $finish; end
endmodule

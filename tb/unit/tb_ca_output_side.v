// =====================================================================================================
// tb_ca_output_side.v  --  unit test of ca_output_side and a simple AUX model
// -----------------------------------------------------------------------------------------------------
// Plays the controller (accept, run, no, owords; band_ready is set when a band is written and cleared
// by band_free), the output stage (writes one band at a time into a free half, after a random delay of
// 0 .. GAP cycles; the bytes past the end of a row are junk), the weight fetcher (takes AUX port 1 in
// BUSY % of the cycles) and the receiver (out_ready = 0 in STALL % of the cycles).  AUX read data lives
// one cycle (X when there is no read) and a released half is cleared to X.  Every case runs TWICE,
// back to back, without reset.
// Checks, in every cycle:
//   * output words equal the gold words (<case>.out, last word zero padded), exactly ceil(no^2/4)
//   * stream rule: out_valid and out_data do not change while out_ready = 0
//   * reads: only while run = 1, of a ready band, never while p1_busy, addresses in row order
//   * band_free: for the right half, in exactly the cycle after the last read of a band
//   * all_sent: exactly in the cycle of the last transfer
//   * outputs 0 during reset; nothing happens after the last word; number of reads and releases
//
//   vvp -n tb_ca_output_side.vvp +case=<path without extension> [+seed=<n>]   (reads .cfg .pix .out)
// Ends with "RESULT: PASS" or "RESULT: FAIL".
// =====================================================================================================
`timescale 1ns/1ps
module tb_ca_output_side;
  reg clk = 1'b0, rst_n = 1'b0;
  always #5 clk = ~clk;

  // ---------------------------------------------------------------- test data
  reg [8*512-1:0] cname, fn;
  integer No, M, S, GAP, STALL, BUSY, nbands, wpr, nwords, fd, rr, seed;
  reg [7:0]  pix  [0:4095];                 // gold output pixels, row-major
  reg [31:0] expw [0:1023];                 // gold output words

  // ---------------------------------------------------------------- DUT signals
  reg         accept = 1'b0, run = 1'b0;
  reg  [6:0]  no = 7'd0;
  reg  [9:0]  owords = 10'd0;
  reg  [1:0]  band_ready = 2'b00;
  wire        rd_en;
  wire [8:0]  rd_addr;
  reg  [31:0] rd_data;
  reg         p1_busy = 1'b0;
  wire [31:0] out_data;
  wire        out_valid;
  reg         out_ready = 1'b0;
  wire [1:0]  band_free;
  wire        all_sent;

  ca_output_side u_side (
    .clk(clk), .rst_n(rst_n), .accept(accept), .run(run), .no(no), .owords(owords),
    .band_ready(band_ready),
    .rd_en(rd_en), .rd_addr(rd_addr), .rd_data(rd_data), .p1_busy(p1_busy),
    .out_data(out_data), .out_valid(out_valid), .out_ready(out_ready),
    .band_free(band_free), .all_sent(all_sent));

  // ---------------------------------------------------------------- weight fetcher and receiver
  always @(posedge clk) begin
    p1_busy   <= ({$random(seed)} % 100) < BUSY;
    out_ready <= ({$random(seed)} % 100) >= STALL;
  end

  // ---------------------------------------------------------------- stand-in output stage + controller
  reg         go = 1'b0, wr_en = 1'b0;
  reg  [8:0]  wr_addr = 9'd0;
  reg  [31:0] wr_data = 32'd0;
  reg  [1:0]  half_in_use = 2'b00, set_ready = 2'b00;
  integer wband = 0, wrow = 0, wword = 0, wstate = 0, wcnt = 0, whalf, wb, wcol;
  always @(posedge clk) begin
    wr_en <= 1'b0; set_ready <= 2'b00;
    if (!rst_n || accept) begin
      band_ready <= 2'b00; half_in_use <= 2'b00;
      wband = 0; wstate = 0;
    end else begin
      band_ready  <= (band_ready | set_ready) & ~band_free;
      half_in_use <= half_in_use & ~band_free;
      whalf = wband % 2;
      if (go && wband < nbands) begin
        case (wstate)
          0: if (!half_in_use[whalf]) begin               // claim the half
               half_in_use[whalf] <= 1'b1;
               wcnt = {$random(seed)} % (GAP + 1);
               wrow = 8*wband; wword = 0; wstate = 1;
             end
          1: if (wcnt > 0) wcnt = wcnt - 1; else wstate = 2;
          2: begin                                        // one word per cycle
               wr_en   <= 1'b1;
               wr_addr <= 64 + 128*whalf + (wrow % 8)*16 + wword;
               for (wb = 0; wb < 4; wb = wb + 1) begin
                 wcol = 4*wword + wb;
                 if (wcol < No) wr_data[8*wb +: 8] <= pix[wrow*No + wcol];
                 else           wr_data[8*wb +: 8] <= $random(seed);   // junk past the row end
               end
               wword = wword + 1;
               if (wword == wpr) begin
                 wword = 0; wrow = wrow + 1;
                 if (wrow == 8*wband + 8 || wrow == No) wstate = 3;
               end
             end
          3: wstate = 4;                                  // the last write enters the SRAM now
          4: begin set_ready[whalf] <= 1'b1; wband = wband + 1; wstate = 0; end
        endcase
      end
    end
  end

  // ---------------------------------------------------------------- AUX model
  reg [31:0] aux [0:511];
  integer w;
  always @(posedge clk) begin               // read data appears after the edge, lives one cycle
    if (wr_en) aux[wr_addr] <= wr_data;
    if (band_free[0] === 1'b1) for (w = 64;  w < 192; w = w + 1) aux[w] <= 32'bx;
    if (band_free[1] === 1'b1) for (w = 192; w < 320; w = w + 1) aux[w] <= 32'bx;
    if (p1_busy)             rd_data <= $random(seed);    // a weight word, not ours
    else if (rd_en === 1'b1) rd_data <= aux[rd_addr];
    else                     rd_data <= 32'bx;
  end

  // ---------------------------------------------------------------- checker
  integer cyc = 0, nrd = 0, nout = 0, nfree = 0, nsent = 0, errs = 0;
  integer y, eaddr, endrow;
  reg  [1:0]  x_free = 2'b00, nx_free;
  reg         held = 1'b0;
  reg  [31:0] held_data;

  task err(input [8*80-1:0] msg);
    begin
      errs = errs + 1;
      if (errs < 20) $display("ERROR cycle %0d (word %0d, read %0d): %0s", cyc, nout, nrd, msg);
    end
  endtask

  always @(posedge clk) begin
    cyc = cyc + 1;
    if (!rst_n) begin
      if (cyc > 1 && (out_valid !== 1'b0 || rd_en !== 1'b0 || band_free !== 2'b00 || all_sent !== 1'b0))
        err("an output is not 0 during reset");
    end else begin
      if (^{out_valid, rd_en, band_free, all_sent} === 1'bx) err("a control output is X");
      // ---- band release: expected from the read of the previous cycle
      if (band_free !== x_free) err("band_free wrong (value or cycle)");
      if (band_free === 2'b01 || band_free === 2'b10) nfree = nfree + 1;
      nx_free = 2'b00;
      // ---- reads
      if (rd_en === 1'b1) begin
        if (!run)                   err("read while run = 0");
        else if (nrd >= No * wpr)   err("too many reads");
        else begin
          y = nrd / wpr;
          eaddr = 64 + 128*((y/8) % 2) + (y % 8)*16 + (nrd % wpr);
          if (rd_addr !== eaddr[8:0]) begin
            err("wrong read address");
            if (errs < 20) $display("      address %0d, expected %0d", rd_addr, eaddr);
          end
          if (band_ready[(y/8) % 2] !== 1'b1) err("read of a band that is not ready");
          if (p1_busy)                        err("read while p1_busy");
          endrow = ((nrd % wpr) == wpr - 1) && ((y % 8) == 7 || y == No - 1);
          if (endrow) nx_free = ((y/8) % 2) ? 2'b10 : 2'b01;
          nrd = nrd + 1;
        end
      end
      x_free = nx_free;
      // ---- stream rule
      if (held && (out_valid !== 1'b1 || out_data !== held_data)) err("out_valid / out_data changed while stalled");
      held      = (out_valid === 1'b1 && !out_ready);
      held_data = out_data;
      // ---- output words
      if (out_valid === 1'b1 && out_ready) begin
        if (nout >= nwords) err("extra output word");
        else begin
          if (out_data !== expw[nout]) begin
            err("wrong output word");
            if (errs < 20) $display("      got %h, expected %h", out_data, expw[nout]);
          end
          if (all_sent !== (nout == nwords - 1)) err("all_sent not exactly with the last word");
        end
        nout = nout + 1;
      end else if (all_sent !== 1'b0) err("all_sent without a transfer");
      if (all_sent === 1'b1) nsent = nsent + 1;
    end
  end

  // ---------------------------------------------------------------- run
  integer pass, i, t, seed0;

  initial begin
    if (!$value$plusargs("case=%s", cname)) begin $display("ERROR: +case=<path> missing"); $finish; end
    if (!$value$plusargs("seed=%d", seed)) seed = 1;
    seed0 = seed;
    if ($test$plusargs("vcd")) begin $dumpfile("tb_ca_output_side.vcd"); $dumpvars(0, tb_ca_output_side); end
    $sformat(fn, "%0s.cfg", cname); fd = $fopen(fn, "r");
    if (fd == 0) begin $display("ERROR: cannot open %0s", fn); $finish; end
    rr = $fscanf(fd, "%d %d %d %d %d %d", No, M, S, GAP, STALL, BUSY); $fclose(fd);
    nbands = (No + 7) / 8; wpr = (No + 3) / 4; nwords = (No*No + 3) / 4;
    $sformat(fn, "%0s.pix", cname); $readmemh(fn, pix, 0, No*No - 1);
    $sformat(fn, "%0s.out", cname); $readmemh(fn, expw, 0, nwords - 1);
    #27 rst_n = 1'b1;
    for (pass = 0; pass < 2; pass = pass + 1) begin
      @(negedge clk);
      nrd = 0; nout = 0; nfree = 0; nsent = 0;
      for (i = 0; i < 512; i = i + 1) aux[i] = 32'bx;
      @(posedge clk); accept <= 1'b1;
      @(posedge clk); accept <= 1'b0; run <= 1'b1; no <= No; owords <= nwords;
      go = 1'b1;
      t = 0;
      while (nsent == 0 && t < 500000) begin @(negedge clk); t = t + 1; end
      if (nsent == 0) begin
        err("timeout: no all_sent"); $display("RESULT: FAIL"); $finish;
      end
      @(posedge clk); run <= 1'b0; go = 1'b0;
      repeat (20) @(posedge clk);               // nothing may happen after the last word
      if (nout != nwords)    err("wrong number of output words");
      if (nrd != No * wpr)   err("wrong number of reads");
      if (nfree != nbands)   err("wrong number of band_free pulses");
      if (nsent != 1)        err("all_sent did not pulse exactly once");
      $display("pass %0d: %0d words, %0d reads, %0d bands, %0d cycles", pass + 1, nout, nrd, nfree, t);
    end
    $display("No=%0d delay<=%0d stall=%0d%% busy=%0d%% seed=%0d: %0d errors", No, GAP, STALL, BUSY, seed0, errs);
    if (errs == 0) $display("RESULT: PASS"); else $display("RESULT: FAIL");
    $finish;
  end

  initial begin #50000000; $display("ERROR: timeout"); $display("RESULT: FAIL"); $finish; end   // 5 M cycles
endmodule

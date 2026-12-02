// =====================================================================================================
// tb_output_path.v  --  INTEGRATION test of the output path:
//                       ca_output_stage (with ca_quant) -> AUX model -> ca_output_side
// -----------------------------------------------------------------------------------------------------
// The two blocks are wired to each other through one AUX memory (port 0 written by the stage, port 1
// read by the side).  conv_accel.v is not used: it does not instantiate these blocks yet.
// The testbench plays:
//   * the CONTROLLER     : accept, run, no / owords / M / s; the two-half tracker: a half is in use from
//                          the first tile of its band until band_free; band_ready is set by
//                          band_done_set and cleared by band_free
//   * the ARRAY          : rows of 8 sums, exits of a tile 2 cycles apart, GAP extra cycles between
//                          tiles; the first tile of a band waits until its half is free
//   * the WEIGHT FETCHER : takes AUX port 1 in BUSY % of the cycles
//   * the receiver       : out_ready = 0 in STALL % of the cycles
// AUX read data lives one cycle (X when there is no read); a released half is cleared to X.
// Every case runs TWICE, back to back, without reset.
// Checks: output words against model/gold.py (<case>.out), word count, stream rule, all_sent exactly
// with the last word, no write into a half that holds an unread band or outside the output halves, no
// read of a band that is not ready or while p1_busy, no read and write of one address in one cycle
// (undefined in the SRAM macro), band_done_set / band_free once per band with halves A, B, A, ...,
// outputs 0 during reset, nothing after the last word.
//
//   vvp -n tb_output_path.vvp +case=<path without extension> [+seed=<n>]      (reads .cfg .acc .out)
// Ends with "RESULT: PASS" or "RESULT: FAIL".
// =====================================================================================================
`timescale 1ns/1ps
module tb_output_path;
  reg clk = 1'b0, rst_n = 1'b0;
  always #5 clk = ~clk;

  // ---------------------------------------------------------------- test data
  reg [8*512-1:0] cname, fn;
  integer No, M, S, GAP, STALL, BUSY, nt, ntiles, nbands, wpr, nwords, fd, rr, seed;
  reg [23:0] accv [0:4095];                 // 8 values per exit, 8 exits per tile
  reg [31:0] expw [0:1023];                 // gold output words

  // ---------------------------------------------------------------- DUT signals
  reg          accept = 1'b0, run = 1'b0;
  reg  [6:0]   no = 7'd0;
  reg  [9:0]   owords = 10'd0;
  reg  [7:0]   m = 8'd0;
  reg  [4:0]   s = 5'd0;
  reg  [191:0] top_res = 192'bx;
  reg          top_rv = 1'b0;
  wire         aux_we;
  wire [8:0]   aux_waddr;
  wire [31:0]  aux_wdata;
  wire [3:0]   aux_wmask;
  wire [1:0]   band_done_set;
  reg  [1:0]   band_ready = 2'b00;
  wire         rd_en;
  wire [8:0]   rd_addr;
  reg  [31:0]  rd_data;
  reg          p1_busy = 1'b0;
  wire [31:0]  out_data;
  wire         out_valid;
  reg          out_ready = 1'b0;
  wire [1:0]   band_free;
  wire         all_sent;

  ca_output_stage u_stage (
    .clk(clk), .rst_n(rst_n), .accept(accept), .no(no), .m(m), .s(s),
    .top_res(top_res), .top_rv(top_rv),
    .aux_we(aux_we), .aux_waddr(aux_waddr), .aux_wdata(aux_wdata), .aux_wmask(aux_wmask),
    .band_done_set(band_done_set));

  ca_output_side u_side (
    .clk(clk), .rst_n(rst_n), .accept(accept), .run(run), .no(no), .owords(owords),
    .band_ready(band_ready),
    .rd_en(rd_en), .rd_addr(rd_addr), .rd_data(rd_data), .p1_busy(p1_busy),
    .out_data(out_data), .out_valid(out_valid), .out_ready(out_ready),
    .band_free(band_free), .all_sent(all_sent));

  // ---------------------------------------------------------------- AUX model
  reg [31:0] aux [0:511];
  integer w, bb;
  always @(posedge clk) begin               // read data appears after the edge, lives one cycle
    if (aux_we === 1'b1)
      for (bb = 0; bb < 4; bb = bb + 1)
        if (aux_wmask[bb]) aux[aux_waddr][8*bb +: 8] <= aux_wdata[8*bb +: 8];
    if (band_free[0] === 1'b1) for (w = 64;  w < 192; w = w + 1) aux[w] <= 32'bx;
    if (band_free[1] === 1'b1) for (w = 192; w < 320; w = w + 1) aux[w] <= 32'bx;
    if (p1_busy)             rd_data <= $random(seed);    // a weight word, not ours
    else if (rd_en === 1'b1) rd_data <= aux[rd_addr];
    else                     rd_data <= 32'bx;
  end

  // ---------------------------------------------------------------- weight fetcher and receiver
  always @(posedge clk) begin
    p1_busy   <= ({$random(seed)} % 100) < BUSY;
    out_ready <= ({$random(seed)} % 100) >= STALL;
  end

  // ---------------------------------------------------------------- stand-in controller + array
  reg        go = 1'b0;
  reg  [1:0] half_in_use = 2'b00;
  integer gt = 0, gr = 0, gcnt = 0, gc, gband, nwaits = 0;
  always @(posedge clk) begin
    top_rv <= 1'b0; top_res <= 192'bx;      // default: no exit
    if (!rst_n || accept) begin
      band_ready <= 2'b00; half_in_use <= 2'b00;
      gt = 0; gr = 0; gcnt = 0;
    end else begin
      band_ready  <= (band_ready | band_done_set) & ~band_free;
      half_in_use <= half_in_use & ~band_free;
      if (go && gt < ntiles) begin
        gband = (gt / nt) % 2;
        if (gcnt > 0) gcnt = gcnt - 1;
        else if (gr == 0 && (gt % nt) == 0 && half_in_use[gband])
          nwaits = nwaits + 1;              // first tile of a band: its half is still busy
        else begin
          if (gr == 0 && (gt % nt) == 0) half_in_use[gband] <= 1'b1;
          top_rv <= 1'b1;
          for (gc = 0; gc < 8; gc = gc + 1) top_res[24*gc +: 24] <= accv[(gt*8 + gr)*8 + gc];
          gcnt = 1;
          gr = gr + 1;
          if (gr == 8) begin gr = 0; gt = gt + 1; gcnt = 1 + GAP; end
        end
      end
    end
  end

  // ---------------------------------------------------------------- checker
  integer cyc = 0, nrd = 0, nout = 0, ndone = 0, nfree = 0, nsent = 0, errs = 0;
  integer y, wh;
  reg        held = 1'b0;
  reg [31:0] held_data;

  task err(input [8*80-1:0] msg);
    begin
      errs = errs + 1;
      if (errs < 20) $display("ERROR cycle %0d (word %0d): %0s", cyc, nout, msg);
    end
  endtask

  always @(posedge clk) begin
    cyc = cyc + 1;
    if (!rst_n) begin
      if (cyc > 1 && (aux_we !== 1'b0 || band_done_set !== 2'b00 || rd_en !== 1'b0 ||
                      out_valid !== 1'b0 || band_free !== 2'b00 || all_sent !== 1'b0))
        err("an output is not 0 during reset");
    end else begin
      if (^{aux_we, band_done_set, rd_en, out_valid, band_free, all_sent} === 1'bx) err("a control output is X");
      // ---- AUX writes
      if (aux_we === 1'b1) begin
        if (aux_waddr < 64 || aux_waddr >= 320) err("write outside the two output halves");
        wh = (aux_waddr >= 192);
        if (band_ready[wh] !== 1'b0) err("write into a half that holds an unread band");
        if (half_in_use[wh] !== 1'b1) err("write into a half that no tile has claimed");
        if (rd_en === 1'b1 && rd_addr === aux_waddr) err("read and write of one AUX address in one cycle");
      end
      // ---- AUX reads
      if (rd_en === 1'b1) begin
        y = nrd / wpr;
        if (!run) err("read while run = 0");
        if (band_ready[(y/8) % 2] !== 1'b1) err("read of a band that is not ready");
        if (p1_busy) err("read while p1_busy");
        nrd = nrd + 1;
      end
      // ---- band pulses
      if (band_done_set !== 2'b00) begin
        if (band_done_set !== (2'b01 << (ndone % 2))) err("band_done_set: wrong half");
        ndone = ndone + 1;
      end
      if (band_free !== 2'b00) begin
        if (band_free !== (2'b01 << (nfree % 2))) err("band_free: wrong half");
        if (nfree >= ndone) err("band_free before its band_done_set");
        nfree = nfree + 1;
      end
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
    if ($test$plusargs("vcd")) begin $dumpfile("tb_output_path.vcd"); $dumpvars(0, tb_output_path); end
    $sformat(fn, "%0s.cfg", cname); fd = $fopen(fn, "r");
    if (fd == 0) begin $display("ERROR: cannot open %0s", fn); $finish; end
    rr = $fscanf(fd, "%d %d %d %d %d %d", No, M, S, GAP, STALL, BUSY); $fclose(fd);
    nt = (No + 7) / 8; ntiles = nt * nt; nbands = nt;
    wpr = (No + 3) / 4; nwords = (No*No + 3) / 4;
    $sformat(fn, "%0s.acc", cname); $readmemh(fn, accv, 0, ntiles*64 - 1);
    $sformat(fn, "%0s.out", cname); $readmemh(fn, expw, 0, nwords - 1);
    #27 rst_n = 1'b1;
    for (pass = 0; pass < 2; pass = pass + 1) begin
      @(negedge clk);
      nrd = 0; nout = 0; ndone = 0; nfree = 0; nsent = 0; nwaits = 0;
      for (i = 0; i < 512; i = i + 1) aux[i] = 32'bx;
      @(posedge clk); accept <= 1'b1; no <= 7'bx; owords <= 10'bx; m <= 8'bx; s <= 5'bx;
      @(posedge clk); accept <= 1'b0; run <= 1'b1; no <= No; owords <= nwords; m <= M; s <= S;
      go = 1'b1;
      t = 0;
      while (nsent == 0 && t < 500000) begin @(negedge clk); t = t + 1; end
      if (nsent == 0) begin
        err("timeout: no all_sent"); $display("RESULT: FAIL"); $finish;
      end
      @(posedge clk); run <= 1'b0; go = 1'b0;
      repeat (20) @(posedge clk);               // nothing may happen after the last word
      if (gt != ntiles)      err("all_sent before every tile left the array");
      if (nout != nwords)    err("wrong number of output words");
      if (nrd != No * wpr)   err("wrong number of reads");
      if (ndone != nbands)   err("wrong number of band_done_set pulses");
      if (nfree != nbands)   err("wrong number of band_free pulses");
      if (nsent != 1)        err("all_sent did not pulse exactly once");
      $display("pass %0d: %0d words, %0d bands, %0d cycles, array waited %0d cycles for a free half",
               pass + 1, nout, nfree, t, nwaits);
    end
    $display("No=%0d M=%0d s=%0d gap=%0d stall=%0d%% busy=%0d%% seed=%0d: %0d errors",
             No, M, S, GAP, STALL, BUSY, seed0, errs);
    if (errs == 0) $display("RESULT: PASS"); else $display("RESULT: FAIL");
    $finish;
  end

  initial begin #50000000; $display("ERROR: timeout"); $display("RESULT: FAIL"); $finish; end   // 5 M cycles
endmodule

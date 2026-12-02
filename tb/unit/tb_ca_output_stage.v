// =====================================================================================================
// tb_ca_output_stage.v  --  unit test of ca_output_stage (with ca_quant) and a simple AUX model
// -----------------------------------------------------------------------------------------------------
// Plays the controller (accept, then no / M / s) and the array: the sums of each tile, one row of 8 per
// exit, exits of one tile 2 cycles apart, GAP extra idle cycles between tiles (GAP = 0: an exit every
// 2 cycles for the whole job), X on top_res while top_rv = 0.  Every case runs TWICE, back to back,
// without reset: accept alone must clear the tile walk.
// Checks, in every cycle:
//   * AUX port: the two words of an exit are written exactly 2 and 3 cycles after it, at the right
//     address, with the right byte mask and pixels (gold, <case>.pix); no write in any other cycle,
//     none when the whole word lies outside the output
//   * band_done_set: one pulse, for the right half, 4 cycles after the last exit of a band (the cycle
//     after the band's last write slot); 0 in every other cycle
//   * at that pulse, every pixel of the band is in the AUX memory (the half is then cleared to X, so
//     the next band in it must write everything again)
//   * outputs 0 during reset; number of exits, writes and band pulses
//
// (.cfg is "No M S GAP STALL BUSY"; this testbench does not use STALL and BUSY.)
//
//   vvp -n tb_ca_output_stage.vvp +case=<path without extension>      (reads .cfg .acc .pix)
// Ends with "RESULT: PASS" or "RESULT: FAIL".
// =====================================================================================================
`timescale 1ns/1ps
module tb_ca_output_stage;
  reg clk = 1'b0, rst_n = 1'b0;
  always #5 clk = ~clk;

  // ---------------------------------------------------------------- test data
  reg [8*512-1:0] cname, fn;
  integer No, M, S, GAP, STALL, BUSY, nt, ntiles, nbands, fd, rr;
  reg [23:0] accv [0:4095];                 // 8 values per exit, 8 exits per tile
  reg [7:0]  pix  [0:4095];                 // gold output pixels, row-major

  // ---------------------------------------------------------------- DUT signals
  reg          accept = 1'b0;
  reg  [6:0]   no = 7'd0;
  reg  [7:0]   m = 8'd0;
  reg  [4:0]   s = 5'd0;
  reg  [191:0] top_res = 192'bx;
  reg          top_rv = 1'b0;
  wire         aux_we;
  wire [8:0]   aux_waddr;
  wire [31:0]  aux_wdata;
  wire [3:0]   aux_wmask;
  wire [1:0]   band_done_set;

  ca_output_stage u_stage (
    .clk(clk), .rst_n(rst_n), .accept(accept), .no(no), .m(m), .s(s),
    .top_res(top_res), .top_rv(top_rv),
    .aux_we(aux_we), .aux_waddr(aux_waddr), .aux_wdata(aux_wdata), .aux_wmask(aux_wmask),
    .band_done_set(band_done_set));

  // ---------------------------------------------------------------- AUX model (port 0, byte mask)
  reg [31:0] aux [0:511];
  integer bb;
  always @(posedge clk)
    if (aux_we === 1'b1)
      for (bb = 0; bb < 4; bb = bb + 1)
        if (aux_wmask[bb]) aux[aux_waddr][8*bb +: 8] <= aux_wdata[8*bb +: 8];

  // ---------------------------------------------------------------- stand-in array (drain exits)
  reg     go = 1'b0, gen_done = 1'b0;
  integer gt = 0, gr = 0, gcnt = 0, gc;
  always @(posedge clk) begin
    top_rv <= 1'b0; top_res <= 192'bx;      // default: no exit
    if (go && !gen_done) begin
      if (gcnt > 0) gcnt = gcnt - 1;
      else begin
        top_rv <= 1'b1;
        for (gc = 0; gc < 8; gc = gc + 1) top_res[24*gc +: 24] <= accv[(gt*8 + gr)*8 + gc];
        gcnt = 1;
        gr = gr + 1;
        if (gr == 8) begin                  // tile finished
          gr = 0; gt = gt + 1; gcnt = 1 + GAP;
          if (gt == ntiles) gen_done = 1'b1;
        end
      end
    end
  end

  // ---------------------------------------------------------------- checker
  // expected events, in a ring indexed by cycle number
  reg        x_we   [0:7];
  reg [8:0]  x_addr [0:7];
  reg [3:0]  x_mask [0:7];
  reg [31:0] x_data [0:7];
  reg [1:0]  x_band [0:7];
  integer    x_row0 [0:7];                  // first output row of the band that ends

  integer cyc = 0, nex = 0, nwr = 0, nbd = 0, errs = 0;
  integer slot, tile, R0, C0, row, col, half, b, ns, y, x, hbase, w;
  reg [3:0]  mk;
  reg [31:0] dw, word;

  task err(input [8*80-1:0] msg);
    begin
      errs = errs + 1;
      if (errs < 20) $display("ERROR cycle %0d (exit %0d): %0s", cyc, nex, msg);
    end
  endtask

  task clear_ring;
    integer i;
    begin
      for (i = 0; i < 8; i = i + 1) begin
        x_we[i] = 1'b0; x_band[i] = 2'b00; x_addr[i] = 9'd0; x_mask[i] = 4'd0; x_data[i] = 32'd0;
        x_row0[i] = 0;
      end
    end
  endtask

  always @(posedge clk) begin
    cyc = cyc + 1;
    slot = cyc % 8;
    if (!rst_n) begin
      if (cyc > 1 && (aux_we !== 1'b0 || band_done_set !== 2'b00)) err("an output is not 0 during reset");
    end else begin
      // ---- AUX write port
      if (aux_we !== x_we[slot]) begin
        if (x_we[slot]) err("expected AUX write is missing");
        else            err("AUX write in a cycle that must have none");
      end else if (aux_we) begin
        nwr = nwr + 1;
        if (aux_waddr !== x_addr[slot]) begin
          err("wrong AUX write address");
          if (errs < 20) $display("      address %0d, expected %0d", aux_waddr, x_addr[slot]);
        end
        if (aux_wmask !== x_mask[slot]) begin
          err("wrong AUX byte mask");
          if (errs < 20) $display("      mask %b, expected %b", aux_wmask, x_mask[slot]);
        end
        for (b = 0; b < 4; b = b + 1)
          if (x_mask[slot][b] && aux_wdata[8*b +: 8] !== x_data[slot][8*b +: 8]) begin
            err("wrong pixel written");
            if (errs < 20) $display("      byte %0d: got %0d, expected %0d", b, aux_wdata[8*b +: 8],
                                    x_data[slot][8*b +: 8]);
          end
      end
      // ---- band complete
      if (band_done_set !== x_band[slot]) err("band_done_set wrong (value or cycle)");
      if (x_band[slot] != 2'b00) begin
        nbd = nbd + 1;
        hbase = x_band[slot][1] ? 192 : 64;
        for (y = x_row0[slot]; y < x_row0[slot] + 8 && y < No; y = y + 1)
          for (x = 0; x < No; x = x + 1) begin
            word = aux[hbase + (y % 8)*16 + x/4];
            if (word[8*(x % 4) +: 8] !== pix[y*No + x]) err("band done, but a pixel of it is not in AUX");
          end
        for (w = 0; w < 128; w = w + 1) aux[hbase + w] <= 32'bx;
      end
      x_we[slot] = 1'b0; x_band[slot] = 2'b00;
      // ---- an exit in this cycle: schedule what must follow
      if (top_rv === 1'b1) begin
        tile = nex / 8;
        R0 = (tile / nt) * 8; C0 = (tile % nt) * 8;
        row = R0 + 7 - (nex % 8);          // downward drain: exit k is tile row 7-k
        for (half = 0; half < 2; half = half + 1) begin
          mk = 4'd0; dw = 32'd0;
          for (b = 0; b < 4; b = b + 1) begin
            col = C0 + 4*half + b;
            if (row < No && col < No) begin mk[b] = 1'b1; dw[8*b +: 8] = pix[row*No + col]; end
          end
          ns = (cyc + 2 + half) % 8;
          x_we[ns]   = (mk != 4'd0);
          x_mask[ns] = mk;
          x_data[ns] = dw;
          x_addr[ns] = 64 + 128*((R0/8) % 2) + (7 - (nex % 8))*16 + (C0/4) + half;
        end
        if ((nex % 8) == 7 && (tile % nt) == nt - 1) begin
          ns = (cyc + 4) % 8;
          x_band[ns] = ((R0/8) % 2) ? 2'b10 : 2'b01;
          x_row0[ns] = R0;
        end
        nex = nex + 1;
      end
    end
  end

  // ---------------------------------------------------------------- run
  integer pass, i, nwords;

  initial begin
    if (!$value$plusargs("case=%s", cname)) begin $display("ERROR: +case=<path> missing"); $finish; end
    if ($test$plusargs("vcd")) begin $dumpfile("tb_ca_output_stage.vcd"); $dumpvars(0, tb_ca_output_stage); end
    $sformat(fn, "%0s.cfg", cname); fd = $fopen(fn, "r");
    if (fd == 0) begin $display("ERROR: cannot open %0s", fn); $finish; end
    rr = $fscanf(fd, "%d %d %d %d %d %d", No, M, S, GAP, STALL, BUSY); $fclose(fd);
    nt = (No + 7) / 8; ntiles = nt * nt; nbands = nt;
    nwords = No * ((No + 3) / 4);
    $sformat(fn, "%0s.acc", cname); $readmemh(fn, accv, 0, ntiles*64 - 1);
    $sformat(fn, "%0s.pix", cname); $readmemh(fn, pix, 0, No*No - 1);
    clear_ring;
    #27 rst_n = 1'b1;
    for (pass = 0; pass < 2; pass = pass + 1) begin
      @(negedge clk);
      nex = 0; nwr = 0; nbd = 0; gt = 0; gr = 0; gcnt = 0; gen_done = 1'b0;
      for (i = 0; i < 512; i = i + 1) aux[i] = 32'bx;
      @(posedge clk); accept <= 1'b1; no <= 7'bx; m <= 8'bx; s <= 5'bx;
      @(posedge clk); accept <= 1'b0; no <= No; m <= M; s <= S;
      repeat (3) @(posedge clk);
      go = 1'b1;
      wait (gen_done);
      repeat (20) @(posedge clk);               // let the last row drain
      go = 1'b0;
      if (nex != ntiles * 8) err("wrong number of exits");
      if (nwr != nwords)     err("wrong number of AUX writes");
      if (nbd != nbands)     err("wrong number of band_done_set pulses");
      $display("pass %0d: %0d exits, %0d AUX writes, %0d bands", pass + 1, nex, nwr, nbd);
    end
    $display("No=%0d M=%0d s=%0d gap=%0d: %0d tiles, %0d errors", No, M, S, GAP, ntiles, errs);
    if (errs == 0) $display("RESULT: PASS"); else $display("RESULT: FAIL");
    $finish;
  end

  initial begin #50000000; $display("ERROR: timeout"); $display("RESULT: FAIL"); $finish; end   // 5 M cycles
endmodule

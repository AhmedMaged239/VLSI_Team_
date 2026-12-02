// =====================================================================================================
// tb_loader_array.v  --  unit test of ca_loader + ca_array (with ca_pe) and simple SRAM models
// -----------------------------------------------------------------------------------------------------
// Plays the controller (a stand-in descriptor generator: the Section 4 equations, with a programmable
// gap between tiles and garbage on the step fields while step_valid = 0) and the SRAMs (the image
// banks and AUX, one-cycle read latency, output forced to X when no read: catches stale-data reads).
// Checks every sum that leaves the bottom of the array (row 7 first, then 6 ... 0) against <case>.exp (made by gen_loader_test.py
// from model/gold.py): value of every valid output pixel, 8 exits per tile, exits of one tile 2 cycles
// apart.  Don't-care positions (outside the output) are ffffffff in the .exp file.
//
//   vvp -n tb_loader_array.vvp +case=<path without extension>      (reads .cfg .img .ker .exp)
// Ends with "RESULT: PASS" or "RESULT: FAIL".
// =====================================================================================================
`timescale 1ns/1ps
module tb_loader_array;
  reg clk = 1'b0, rst_n = 1'b0;
  always #5 clk = ~clk;

  // ---------------------------------------------------------------- test data
  reg [8*512-1:0] cname, fn;
  integer N, K, GAP, No, ntiles, fd, rr;
  reg [7:0]  img [0:4095];
  reg [7:0]  ker [0:255];
  reg [31:0] expv [0:4095];                 // 8 values per exit, 8 exits per tile

  // ---------------------------------------------------------------- DUT signals
  reg         step_valid = 0, step_uses_weight = 0, step_first = 0, step_last = 0;
  reg  [6:0]  step_image_row = 0, step_image_col = 0;
  reg  [7:0]  step_weight_index = 0;
  reg  [6:0]  latched_image_size_N = 0;
  wire [3:0]  loader_port1_read_enable, loader_port0_read_enable;
  wire [31:0] loader_port1_read_address, loader_port0_read_address;
  reg  [127:0] image_bank_port1_read_data, image_bank_port0_read_data;
  wire        weight_read_enable;
  wire [5:0]  weight_read_address;
  reg  [31:0] aux_port1_read_data;
  wire [7:0]  weight_to_array;
  wire        weight_valid, weight_first, weight_last;
  wire [63:0] pixels_to_array;
  wire [191:0] result_row;
  wire        result_row_valid;

  ca_loader u_loader (
    .clk(clk), .rst_n(rst_n),
    .step_valid(step_valid), .step_image_row(step_image_row), .step_image_col(step_image_col),
    .step_uses_weight(step_uses_weight), .step_weight_index(step_weight_index),
    .step_first(step_first), .step_last(step_last),
    .latched_image_size_N(latched_image_size_N),
    .loader_port1_read_enable(loader_port1_read_enable), .loader_port1_read_address(loader_port1_read_address),
    .loader_port0_read_enable(loader_port0_read_enable), .loader_port0_read_address(loader_port0_read_address),
    .image_bank_port1_read_data(image_bank_port1_read_data),
    .image_bank_port0_read_data(image_bank_port0_read_data),
    .weight_read_enable(weight_read_enable), .weight_read_address(weight_read_address),
    .aux_port1_read_data(aux_port1_read_data),
    .weight_to_array(weight_to_array), .weight_valid(weight_valid),
    .weight_first(weight_first), .weight_last(weight_last), .pixels_to_array(pixels_to_array));

  ca_array u_array (
    .clk(clk), .rst_n(rst_n),
    .weight_to_array(weight_to_array), .weight_valid(weight_valid),
    .weight_first(weight_first), .weight_last(weight_last),
    .pixels_to_array(pixels_to_array),
    .result_row(result_row), .result_row_valid(result_row_valid));

  // ---------------------------------------------------------------- SRAM models
  reg [31:0] mem [0:1023];                  // image banks: bank b word a at b*256 + a
  reg [31:0] aux [0:63];                    // kernel words
  integer bb;
  always @(posedge clk) begin               // read data appears after the edge, lives one cycle
    for (bb = 0; bb < 4; bb = bb + 1) begin
      if (loader_port1_read_enable[bb]) image_bank_port1_read_data[32*bb +: 32] <= mem[bb*256 + loader_port1_read_address[8*bb +: 8]];
      else                              image_bank_port1_read_data[32*bb +: 32] <= 32'bx;
      if (loader_port0_read_enable[bb]) image_bank_port0_read_data[32*bb +: 32] <= mem[bb*256 + loader_port0_read_address[8*bb +: 8]];
      else                              image_bank_port0_read_data[32*bb +: 32] <= 32'bx;
    end
    if (weight_read_enable) aux_port1_read_data <= aux[weight_read_address];
    else                    aux_port1_read_data <= 32'bx;
  end

  // ---------------------------------------------------------------- stand-in descriptor generator
  reg     go = 1'b0, gen_done = 1'b0;
  integer R0 = 0, C0 = 0, gi = 0, gv = 0, gcnt = 0;
  always @(posedge clk) begin
    // default: an idle slot with garbage on the fields (the loader must ignore it)
    step_valid <= 1'b0; step_image_row <= 7'h55; step_image_col <= 7'h2a; step_uses_weight <= 1'b1;
    step_weight_index <= 8'ha5; step_first <= 1'b1; step_last <= 1'b1;
    if (go && !gen_done) begin
      if (gcnt > 0) gcnt = gcnt - 1;
      else begin
        step_valid        <= 1'b1;
        step_image_row    <= R0 + gi;
        step_image_col    <= C0 + gv;
        step_uses_weight  <= (gv < K);
        step_weight_index <= (gv < K) ? (gi * K + gv) : 8'ha5;
        step_first        <= (gi == 0 && gv == 0);
        step_last         <= (gi == K - 1 && gv == K - 1);
        gv = gv + 1;
        if (gv == K + 7) begin
          gv = 0; gi = gi + 1;
          if (gi == K) begin                       // tile finished
            gi = 0; C0 = C0 + 8;
            if (C0 >= No) begin C0 = 0; R0 = R0 + 8; end
            if (R0 >= No) gen_done = 1'b1;
            else          gcnt = GAP;              // gap only between tiles
          end
        end
      end
    end
  end

  // ---------------------------------------------------------------- checker on the array output
  integer cyc = 0, nex = 0, errs = 0, last_exit = -100, c, y, x, idx, k;
  reg [31:0] ev;
  reg [23:0] got;
  reg [31:0] tmp;
  always @(posedge clk) begin
    cyc = cyc + 1;
    if (rst_n && result_row_valid) begin
      if ((nex % 8) != 0 && (cyc - last_exit) != 2) begin
        errs = errs + 1; $display("ERROR exit %0d: %0d cycles after the previous exit, expected 2", nex, cyc - last_exit);
      end
      last_exit = cyc;
      for (c = 0; c < 8; c = c + 1) begin
        ev  = expv[nex*8 + c];
        got = result_row[24*c +: 24];
        if (ev != 32'hffffffff && got !== ev[23:0]) begin
          errs = errs + 1;
          if (errs < 20) $display("ERROR exit %0d (tile %0d, row %0d) col %0d: got %0d, expected %0d", nex, nex/8, nex%8, c, got, ev[23:0]);
        end
      end
      nex = nex + 1;
    end
  end

  // ---------------------------------------------------------------- run
  initial begin
    if (!$value$plusargs("case=%s", cname)) begin $display("ERROR: +case=<path> missing"); $finish; end
    if ($test$plusargs("vcd")) begin $dumpfile("tb_loader_array.vcd"); $dumpvars(0, tb_loader_array); end
    $sformat(fn, "%0s.cfg", cname); fd = $fopen(fn, "r");
    if (fd == 0) begin $display("ERROR: cannot open %0s", fn); $finish; end
    rr = $fscanf(fd, "%d %d %d", N, K, GAP); $fclose(fd);
    No = N - K + 1; ntiles = ((No + 7) / 8) * ((No + 7) / 8);
    $sformat(fn, "%0s.img", cname); $readmemh(fn, img);
    $sformat(fn, "%0s.ker", cname); $readmemh(fn, ker);
    $sformat(fn, "%0s.exp", cname); $readmemh(fn, expv);
    for (idx = 0; idx < 1024; idx = idx + 1) mem[idx] = 32'd0;
    for (idx = 0; idx < 64;   idx = idx + 1) aux[idx] = 32'd0;
    for (y = 0; y < N; y = y + 1)
      for (x = 0; x < N; x = x + 1) begin       // same bank / address / byte map as the input side
        idx = (((y + (y >> 2)) & 3) * 256) + (((y >> 2) << 4) | (x >> 2));
        tmp = mem[idx]; tmp[8*(x & 3) +: 8] = img[y*N + x]; mem[idx] = tmp;
      end
    for (k = 0; k < K*K; k = k + 1) begin
      tmp = aux[k >> 2]; tmp[8*(k & 3) +: 8] = ker[k]; aux[k >> 2] = tmp;
    end
    latched_image_size_N = N;
    #27 rst_n = 1'b1;
    repeat (3) @(posedge clk);
    go = 1'b1;
    wait (gen_done);
    repeat (60) @(posedge clk);                 // let the last tile drain
    if (nex != ntiles * 8) begin
      errs = errs + 1; $display("ERROR: %0d exits seen, expected %0d", nex, ntiles * 8);
    end
    $display("N=%0d K=%0d gap=%0d: %0d tiles, %0d exits, %0d errors", N, K, GAP, ntiles, nex, errs);
    if (errs == 0) $display("RESULT: PASS"); else $display("RESULT: FAIL");
    $finish;
  end

  initial begin #50000000; $display("ERROR: timeout"); $display("RESULT: FAIL"); $finish; end   // 5 M cycles
endmodule
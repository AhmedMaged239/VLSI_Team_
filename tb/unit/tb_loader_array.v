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
  reg     corner_mode = 1'b0;                       // ADDED: the corner tests drive the steps themselves
  reg     go = 1'b0, gen_done = 1'b0;
  integer R0 = 0, C0 = 0, gi = 0, gv = 0, gcnt = 0;
  always @(posedge clk) if (!corner_mode) begin     // (ADDED: off while the corner tests drive the steps)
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
    if (rst_n && result_row_valid && !corner_mode) begin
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
    if ($test$plusargs("corners")) begin run_corners; $finish; end      // added corner tests (end of file)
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
  // =====================================================================================================
  // ADDED CORNER TESTS of ca_loader  (run with +corners;  sh scripts/sim/run_tb_loader_array.sh runs them
  // after the cases).  The testbench drives hand-made window steps (one per cycle, on the falling edge)
  // instead of the stand-in generator, and keeps a scoreboard built from the timing contract:
  //     step in cycle t  ->  lane r pixel in cycle t+r+1 = img[y+r][x] (0 outside the image / invalid)
  //                      ->  weight in cycle t+8 = ker[k] (valid / first / last only if uses_weight)
  // The SRAM models above give X on every cycle without a read (a lane using stale data shows up).
  //   C1  two lanes on ONE bank in one cycle (step A = (y=0, x=0) at t, step B = (y=1, x=8) at t+4:
  //       lane 4 of A and lane 0 of B both read bank 1 at t+4): lowest lane (0) gets port 1 at address
  //       0x02, the next lane (4) gets port 0 at address 0x10; both pixels right
  //   C2  pixels outside the image (N = 20, rows 20..23 and column 20): no read for those lanes and the
  //       lane sends 0 although the SRAM output is X
  //   C3  step_valid = 0 for 30 cycles with garbage on every step field: no image read, no AUX read,
  //       weight_valid = 0, every lane sends 0
  //   C4  K = 16 weight indices 252..255: exactly one AUX read at address 63 (the last kernel word), then
  //       bytes 0..3 on 4 consecutive cycles; first/last flags travel with the weight
  //   C5  word reuse: 8 steps x = 0..7 on one row: each lane reads only at x = 0 and x = 4 (2 reads per
  //       lane, 16 in total), the other pixels come from the lane's word register
  //   C6  asynchronous reset in the middle of a stream (step_valid dropped with it, as the controller
  //       does): every read enable and weight_valid drop at once; the stream after reset is exact
  // =====================================================================================================
  integer     pass_count = 0, fail_count = 0, cerr = 0;
  reg  [7:0]  cimg [0:4095];                     // 64 x 64 corner image (bank map is independent of N)
  reg  [7:0]  cker [0:255];
  reg         sb_v [0:511];  reg [7:0] sb_p [0:511];          // lane r, cycle c: index r*64 + c%64
  reg         sw_v [0:63];   reg [7:0] sw_w [0:63];  reg sw_f [0:63]; reg sw_l [0:63];   // weight
  reg         sw_e [0:63];                       // a weight slot is scheduled (valid or not)
  integer     ccyc = 0, ci, cr, cslot, crd_img = 0, crd_aux = 0, cN = 64;
  integer     tgt_cycle = -1;                    // C1: cycle whose port allocation is captured
  reg  [3:0]  cap_p1_en, cap_p0_en;
  reg  [31:0] cap_p1_addr, cap_p0_addr;
  integer     aux_rd_cycle = -1, aux_rd_addr = -1;

  always @(posedge clk) if (corner_mode && rst_n) begin
    // pixel lanes
    for (cr = 0; cr < 8; cr = cr + 1) begin
      cslot = cr*64 + (ccyc % 64);
      if (sb_v[cslot]) begin
        if (pixels_to_array[8*cr +: 8] !== sb_p[cslot]) begin
          cerr = cerr + 1;
          if (cerr < 15) $display("  ERROR cycle %0d lane %0d: pixel %h, expected %h", ccyc, cr, pixels_to_array[8*cr +: 8], sb_p[cslot]);
        end
        sb_v[cslot] = 1'b0;
      end
    end
    // weight
    cslot = ccyc % 64;
    if (sw_e[cslot]) begin
      if (weight_valid !== sw_v[cslot] ||
          (sw_v[cslot] && (weight_to_array !== sw_w[cslot] || weight_first !== sw_f[cslot] || weight_last !== sw_l[cslot]))) begin
        cerr = cerr + 1;
        if (cerr < 15) $display("  ERROR cycle %0d: weight %h v%b f%b l%b, expected %h v%b f%b l%b", ccyc, weight_to_array,
                                weight_valid, weight_first, weight_last, sw_w[cslot], sw_v[cslot], sw_f[cslot], sw_l[cslot]);
      end
      sw_e[cslot] = 1'b0;
    end
    // read counters and captures
    for (cr = 0; cr < 4; cr = cr + 1)
      crd_img = crd_img + loader_port1_read_enable[cr] + loader_port0_read_enable[cr];
    if (weight_read_enable) begin crd_aux = crd_aux + 1; aux_rd_cycle = ccyc; aux_rd_addr = weight_read_address; end
    if (ccyc == tgt_cycle) begin
      cap_p1_en = loader_port1_read_enable; cap_p0_en = loader_port0_read_enable;
      cap_p1_addr = loader_port1_read_address; cap_p0_addr = loader_port0_read_address;
    end
    ccyc = ccyc + 1;
  end

  // one window step in this cycle (driven on the falling edge) + its scoreboard entries
  task cstep(input v, input integer y, input integer x, input uw, input integer k, input f, input l);
    begin
      @(negedge clk);
      step_valid = v; step_image_row = y; step_image_col = x; step_uses_weight = uw;
      step_weight_index = k; step_first = f; step_last = l;
      for (cr = 0; cr < 8; cr = cr + 1) begin
        cslot = cr*64 + ((ccyc + cr + 1) % 64);
        sb_v[cslot] = 1'b1;
        sb_p[cslot] = (v && (y + cr) < cN && x < cN) ? cimg[(y + cr)*64 + x] : 8'd0;
      end
      cslot = (ccyc + 8) % 64;
      sw_e[cslot] = 1'b1; sw_v[cslot] = v && uw; sw_w[cslot] = cker[k & 255];
      sw_f[cslot] = v && uw && f; sw_l[cslot] = v && uw && l;
    end
  endtask

  task cidle(input integer n);                    // invalid steps with garbage fields
    integer j;
    begin for (j = 0; j < n; j = j + 1) cstep(1'b0, $random & 127, $random & 127, 1'b1, $random & 255, 1'b1, 1'b1); end
  endtask

  task creport(input [8*8-1:0] id, input [8*100-1:0] desc, input ok, input integer expv, input integer gotv);
    begin
      if (ok) begin pass_count = pass_count + 1; $display("[PASS] %0s: %0s", id, desc); end
      else begin fail_count = fail_count + 1; $display("[FAIL] %0s: %0s  expected=%0d, got=%0d, cycle=%0d", id, desc, expv, gotv, ccyc); end
    end
  endtask

  integer e0, r0, a0, ct, cx;
  reg     cok;
  task run_corners;
    begin
      $display("tb_loader_array: corner tests (ca_loader + ca_array)");
      corner_mode = 1'b1;
      for (ci = 0; ci < 512; ci = ci + 1) sb_v[ci] = 1'b0;
      for (ci = 0; ci < 64; ci = ci + 1) sw_e[ci] = 1'b0;
      for (ci = 0; ci < 4096; ci = ci + 1) cimg[ci] = $random;
      for (ci = 0; ci < 256; ci = ci + 1) cker[ci] = $random;
      for (ci = 0; ci < 1024; ci = ci + 1) mem[ci] = 32'd0;
      for (y = 0; y < 64; y = y + 1)
        for (x = 0; x < 64; x = x + 1) begin
          idx = (((y + (y >> 2)) & 3) * 256) + (((y >> 2) << 4) | (x >> 2));
          tmp = mem[idx]; tmp[8*(x & 3) +: 8] = cimg[y*64 + x]; mem[idx] = tmp;
        end
      for (k = 0; k < 64; k = k + 1) aux[k] = {cker[4*k+3], cker[4*k+2], cker[4*k+1], cker[4*k]};
      cN = 64; latched_image_size_N = 64;
      #27 rst_n = 1'b1;
      cidle(12);

      // C1
      e0 = cerr;
      @(negedge clk); tgt_cycle = ccyc + 4;     // the next cstep is in cycle ccyc (A), B 4 cycles later
      // (the falling edge above belongs to cycle ccyc; the cstep below waits for the next one)
      tgt_cycle = ccyc + 1 + 4;
      cstep(1'b1, 0, 0, 1'b0, 0, 1'b0, 1'b0);   // A at cycle t
      cidle(3);
      cstep(1'b1, 1, 8, 1'b0, 0, 1'b0, 1'b0);   // B at cycle t+4
      cidle(14);
      cok = (cap_p1_en == 4'b0010 && cap_p0_en == 4'b0010 &&
             cap_p1_addr[15:8] == 8'h02 && cap_p0_addr[15:8] == 8'h10);
      creport("C1", "2 lanes on bank 1 in one cycle: lane 0 -> port 1 (addr 0x02), lane 4 -> port 0 (addr 0x10)",
              cok && cerr == e0, 2, cap_p1_en[1] + cap_p0_en[1]);

      // C2
      e0 = cerr; cN = 20; latched_image_size_N = 20;
      r0 = crd_img;
      cstep(1'b1, 16, 16, 1'b0, 0, 1'b0, 1'b0);  // rows 16..23: lanes 0..3 inside, 4..7 outside
      cstep(1'b1, 16, 20, 1'b0, 0, 1'b0, 1'b0);  // column 20 = N: every lane outside
      cidle(14);
      creport("C2", "N=20: lanes outside the image do not read and send 0 (SRAM output is X)",
              cerr == e0 && crd_img - r0 == 4, 4, crd_img - r0);
      cN = 64; latched_image_size_N = 64;

      // C3
      e0 = cerr; r0 = crd_img; a0 = crd_aux;
      cidle(30);
      cidle(10);
      creport("C3", "step_valid=0 + garbage fields for 40 cycles: no reads, weight_valid=0, pixels 0",
              cerr == e0 && crd_img == r0 && crd_aux == a0, 0, (crd_img - r0) + (crd_aux - a0));

      // C4
      e0 = cerr; a0 = crd_aux; aux_rd_addr = -1;
      ct = ccyc + 1;
      cstep(1'b1, 0, 0, 1'b1, 252, 1'b0, 1'b0);
      cstep(1'b1, 0, 1, 1'b1, 253, 1'b0, 1'b0);
      cstep(1'b1, 0, 2, 1'b1, 254, 1'b0, 1'b0);
      cstep(1'b1, 0, 3, 1'b1, 255, 1'b0, 1'b1);  // last weight of a K=16 tile
      cidle(14);
      creport("C4", "K=16 indices 252..255: one AUX read at address 63, bytes 0..3, last flag on 255",
              cerr == e0 && crd_aux - a0 == 1 && aux_rd_addr == 63 && aux_rd_cycle == ct + 7,
              63, aux_rd_addr);

      // C5
      e0 = cerr; r0 = crd_img;
      for (cx = 0; cx < 8; cx = cx + 1) cstep(1'b1, 8, 24 + cx, 1'b0, 0, 1'b0, 1'b0);
      cidle(14);
      creport("C5", "8 steps x=24..31: 2 reads per lane (x=24, x=28), 16 in total, pixels from the word register",
              cerr == e0 && crd_img - r0 == 16, 16, crd_img - r0);

      // C6
      e0 = cerr;
      for (cx = 0; cx < 6; cx = cx + 1) cstep(1'b1, 4, cx, 1'b1, cx, cx == 0, 1'b0);
      @(posedge clk); #3;
      rst_n = 1'b0; step_valid = 1'b0;           // the controller's step_valid is reset with it
      #1 cok = (loader_port1_read_enable === 4'd0 && loader_port0_read_enable === 4'd0 &&
                weight_read_enable === 1'b0 && weight_valid === 1'b0 && pixels_to_array === 64'd0);
      for (ci = 0; ci < 512; ci = ci + 1) sb_v[ci] = 1'b0;     // nothing is expected from the aborted stream
      for (ci = 0; ci < 64; ci = ci + 1) sw_e[ci] = 1'b0;
      @(negedge clk); #2 rst_n = 1'b1;
      cidle(10);
      for (cx = 0; cx < 9; cx = cx + 1) cstep(1'b1, 40, 32 + cx, cx < 4, cx, cx == 0, cx == 3);
      cidle(14);
      creport("C6", "async reset mid stream: read enables / weight_valid / pixels 0 at once; next stream exact",
              cok && cerr == e0, 1, cok);

      $display("-----------------------------------------------------------------");
      $display("TOTAL: %0d passed, %0d failed", pass_count, fail_count);
      if (fail_count == 0) $display("RESULT: PASS"); else $display("RESULT: FAIL");
    end
  endtask
endmodule

// =====================================================================================================
// tb_array_output.v -- integration test: ca_loader -> ca_array (64 x ca_pe) -> ca_output_stage -> AUX
//                      -> ca_output_side -> out stream, checked word by word against the gold model.
// -----------------------------------------------------------------------------------------------------
// Everything between the SRAMs and out_data is the real RTL.  The testbench plays only:
//   * the SRAMs: image banks (preloaded with the input-side map) and AUX (kernel words, output halves,
//     one write port + one read port; the loader's weight read has priority over the output side),
//     one-cycle read latency, read data X when nothing was read;
//   * the CONTROLLER: accept / run, one window step per cycle (Section 4 equations, GAP idle cycles
//     between tiles, garbage on the step fields while step_valid = 0), the ping-pong interlock (the
//     first tile of a band waits until its AUX half is free), band_ready / band_free bookkeeping;
//   * the consumer: out_ready low in STALL % of the cycles.
// Checks: every out_data word (gold <case>.out); out_valid/out_data held while out_ready = 0; all_sent
// pulses exactly once, in the cycle of the last word; AUX writes only inside the output halves and
// never into a half that holds an unread band or that no tile has claimed; no extra words.
//   vvp -n tb_array_output.vvp +case=<path without extension> [+seed=<n>] [+vcd]
// Ends with "RESULT: PASS" or "RESULT: FAIL".
// =====================================================================================================
`timescale 1ns/1ps
module tb_array_output;
  reg clk = 1'b0, rst_n = 1'b0;
  always #5 clk = ~clk;

  // ---------------------------------------------------------------- test data
  reg [8*512-1:0] cname, fn;
  integer N, K, M, S, GAP, STALL, No, owords, fd, rr, rseed;
  reg [7:0]  img  [0:4095];
  reg [7:0]  ker  [0:255];
  reg [31:0] expw [0:1023];

  // ---------------------------------------------------------------- signals
  reg         step_valid = 0, step_uses_weight = 0, step_first = 0, step_last = 0;
  reg  [6:0]  step_image_row = 0, step_image_col = 0;
  reg  [7:0]  step_weight_index = 0;
  reg  [6:0]  latched_image_size_N = 0;
  wire [3:0]  loader_port1_read_enable, loader_port0_read_enable;
  wire [31:0] loader_port1_read_address, loader_port0_read_address;
  reg  [127:0] image_bank_port1_read_data, image_bank_port0_read_data;
  wire        weight_read_enable;
  wire [5:0]  weight_read_address;
  reg  [31:0] aux_dout1;
  wire [7:0]  weight_to_array;
  wire        weight_valid, weight_first, weight_last;
  wire [63:0] pixels_to_array;
  wire [191:0] result_row;
  wire        result_row_valid;

  reg         accept = 1'b0, run = 1'b0;
  reg  [6:0]  no = 7'd0;
  reg  [9:0]  owords_r = 10'd0;
  reg  [7:0]  m_r = 8'd0;
  reg  [4:0]  s_r = 5'd0;
  wire        aux_we;
  wire [8:0]  aux_waddr;
  wire [31:0] aux_wdata;
  wire [3:0]  aux_wmask;
  wire [1:0]  band_done_set, band_free;
  reg  [1:0]  band_ready = 2'b00, half_in_use = 2'b00;
  wire        side_rd_en;
  wire [8:0]  side_rd_addr;
  wire [31:0] out_data;
  wire        out_valid, all_sent;
  reg         out_ready = 1'b0;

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
    .aux_port1_read_data(aux_dout1),
    .weight_to_array(weight_to_array), .weight_valid(weight_valid),
    .weight_first(weight_first), .weight_last(weight_last), .pixels_to_array(pixels_to_array));

  ca_array u_array (
    .clk(clk), .rst_n(rst_n),
    .weight_to_array(weight_to_array), .weight_valid(weight_valid),
    .weight_first(weight_first), .weight_last(weight_last),
    .pixels_to_array(pixels_to_array),
    .result_row(result_row), .result_row_valid(result_row_valid));

  ca_output_stage u_stage (
    .clk(clk), .rst_n(rst_n), .accept(accept), .no(no), .m(m_r), .s(s_r),
    .top_res(result_row), .top_rv(result_row_valid),
    .aux_we(aux_we), .aux_waddr(aux_waddr), .aux_wdata(aux_wdata), .aux_wmask(aux_wmask),
    .band_done_set(band_done_set));

  ca_output_side u_side (
    .clk(clk), .rst_n(rst_n), .accept(accept), .run(run), .no(no), .owords(owords_r),
    .band_ready(band_ready),
    .rd_en(side_rd_en), .rd_addr(side_rd_addr), .rd_data(aux_dout1), .p1_busy(weight_read_enable),
    .out_data(out_data), .out_valid(out_valid), .out_ready(out_ready),
    .band_free(band_free), .all_sent(all_sent));

  // ---------------------------------------------------------------- SRAM models
  reg [31:0] mem [0:1023];                  // image banks: bank b word a at b*256 + a
  reg [31:0] aux [0:511];                   // kernel 0..63, half A 64..191, half B 192..319
  integer bb, wb;
  reg [31:0] wt;
  always @(posedge clk) begin
    for (bb = 0; bb < 4; bb = bb + 1) begin
      if (loader_port1_read_enable[bb]) image_bank_port1_read_data[32*bb +: 32] <= mem[bb*256 + loader_port1_read_address[8*bb +: 8]];
      else                              image_bank_port1_read_data[32*bb +: 32] <= 32'bx;
      if (loader_port0_read_enable[bb]) image_bank_port0_read_data[32*bb +: 32] <= mem[bb*256 + loader_port0_read_address[8*bb +: 8]];
      else                              image_bank_port0_read_data[32*bb +: 32] <= 32'bx;
    end
    // AUX port 1: the weight fetcher wins (the output side already stays away when p1_busy = 1)
    if (weight_read_enable)  aux_dout1 <= aux[{3'b000, weight_read_address}];
    else if (side_rd_en)     aux_dout1 <= aux[side_rd_addr];
    else                     aux_dout1 <= 32'bx;
    // AUX port 0: masked write from the output stage
    if (aux_we) begin
      wt = aux[aux_waddr];
      for (wb = 0; wb < 4; wb = wb + 1) if (aux_wmask[wb]) wt[8*wb +: 8] = aux_wdata[8*wb +: 8];
      aux[aux_waddr] <= wt;
    end
  end

  // ---------------------------------------------------------------- controller stand-in
  reg     go = 1'b0, gen_done = 1'b0;
  integer R0 = 0, C0 = 0, gi = 0, gv = 0, gcnt = 0;
  always @(posedge clk) begin
    // half bookkeeping (non-blocking: the DUT reads band_ready in the same edge)
    if (!rst_n || accept) begin
      band_ready <= 2'b00; half_in_use <= 2'b00;
    end else begin
      if (band_done_set[0]) band_ready[0] <= 1'b1;
      if (band_done_set[1]) band_ready[1] <= 1'b1;
      if (band_free[0]) begin band_ready[0] <= 1'b0; half_in_use[0] <= 1'b0; end
      if (band_free[1]) begin band_ready[1] <= 1'b0; half_in_use[1] <= 1'b0; end
    end
    // default: an idle slot with garbage on the fields (the loader must ignore it)
    step_valid <= 1'b0; step_image_row <= 7'h55; step_image_col <= 7'h2a; step_uses_weight <= 1'b1;
    step_weight_index <= 8'ha5; step_first <= 1'b1; step_last <= 1'b1;
    if (go && !gen_done) begin
      if (gcnt > 0) gcnt = gcnt - 1;
      else if (gi == 0 && gv == 0 && C0 == 0 && half_in_use[(R0 / 8) % 2]) begin
        // ping-pong interlock: the half of this band still holds an older band -> wait
      end else begin
        if (gi == 0 && gv == 0 && C0 == 0) half_in_use[(R0 / 8) % 2] <= 1'b1;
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
          if (gi == K) begin                         // tile finished
            gi = 0; C0 = C0 + 8;
            if (C0 >= No) begin C0 = 0; R0 = R0 + 8; end
            if (R0 >= No) gen_done = 1'b1;
            else          gcnt = GAP;                // gap only between tiles
          end
        end
      end
    end
  end

  // ---------------------------------------------------------------- consumer (random stalls)
  always @(posedge clk) out_ready <= ((($random(rseed) & 32'h7fffffff) % 100) >= STALL);

  // ---------------------------------------------------------------- checkers
  integer cyc = 0, nw = 0, errs = 0, nsent = 0, wh;
  reg        prev_hold = 1'b0;
  reg [31:0] prev_d = 32'd0;
  task err; input [8*80-1:0] msg; begin
    errs = errs + 1; if (errs < 20) $display("ERROR (cycle %0d): %0s", cyc, msg);
  end endtask

  always @(posedge clk) begin
    cyc = cyc + 1;
    if (rst_n) begin
      // output stream: held while stalled
      if (prev_hold && !(out_valid === 1'b1 && out_data === prev_d)) err("out_valid / out_data changed while out_ready = 0");
      prev_hold = (out_valid === 1'b1) && (out_ready !== 1'b1);
      prev_d    = out_data;
      if (out_valid === 1'b1 && out_ready === 1'b1) begin
        if (nw >= owords) err("more output words than expected");
        else if (out_data !== expw[nw]) begin
          errs = errs + 1;
          if (errs < 20) $display("ERROR word %0d: got %08x, expected %08x", nw, out_data, expw[nw]);
        end
        if (nw == owords - 1 && all_sent !== 1'b1) err("all_sent missing with the last word");
        nw = nw + 1;
      end
      if (all_sent === 1'b1) begin
        nsent = nsent + 1;
        if (!(out_valid === 1'b1 && out_ready === 1'b1 && nw == owords)) err("all_sent not with the last word");
      end
      // AUX write protocol
      if (aux_we === 1'b1) begin
        wh = (aux_waddr >= 192) ? 1 : 0;
        if (aux_waddr < 64 || aux_waddr >= 320) err("AUX write outside the two output halves");
        else begin
          if (band_ready[wh] !== 1'b0)  err("write into a half that holds an unread band");
          if (half_in_use[wh] !== 1'b1) err("write into a half that no tile has claimed");
        end
      end
    end
  end

  // ---------------------------------------------------------------- run
  integer idx, y, x, k;
  reg [31:0] tmp;
  initial begin
    rseed = 1;
    if (!$value$plusargs("case=%s", cname)) begin $display("ERROR: +case=<path> missing"); $finish; end
    if ($value$plusargs("seed=%d", rseed)) ;
    if ($test$plusargs("vcd")) begin $dumpfile("tb_array_output.vcd"); $dumpvars(0, tb_array_output); end
    $sformat(fn, "%0s.cfg", cname); fd = $fopen(fn, "r");
    if (fd == 0) begin $display("ERROR: cannot open %0s", fn); $finish; end
    rr = $fscanf(fd, "%d %d %d %d %d %d %d %d", N, K, M, S, GAP, STALL, No, owords); $fclose(fd);
    $sformat(fn, "%0s.img", cname); $readmemh(fn, img);
    $sformat(fn, "%0s.ker", cname); $readmemh(fn, ker);
    $sformat(fn, "%0s.out", cname); $readmemh(fn, expw);
    for (idx = 0; idx < 1024; idx = idx + 1) mem[idx] = 32'd0;
    for (idx = 0; idx < 512;  idx = idx + 1) aux[idx] = (idx < 64) ? 32'd0 : 32'bx;   // output halves start unknown
    for (y = 0; y < N; y = y + 1)
      for (x = 0; x < N; x = x + 1) begin           // same bank / address / byte map as the input side
        idx = (((y + (y >> 2)) & 3) * 256) + (((y >> 2) << 4) | (x >> 2));
        tmp = mem[idx]; tmp[8*(x & 3) +: 8] = img[y*N + x]; mem[idx] = tmp;
      end
    for (k = 0; k < K*K; k = k + 1) begin
      tmp = aux[k >> 2]; tmp[8*(k & 3) +: 8] = ker[k]; aux[k >> 2] = tmp;
    end
    latched_image_size_N = N; no = No; owords_r = owords; m_r = M; s_r = S;
    #27 rst_n = 1'b1;
    repeat (3) @(posedge clk);
    accept <= 1'b1;
    @(posedge clk); accept <= 1'b0; run <= 1'b1; go = 1'b1;
    wait (nw >= owords && nsent >= 1);
    repeat (50) @(posedge clk);                    // nothing more may follow
    if (nw != owords)  begin errs = errs + 1; $display("ERROR: %0d words seen, expected %0d", nw, owords); end
    if (nsent != 1)    begin errs = errs + 1; $display("ERROR: all_sent pulsed %0d times", nsent); end
    if (out_valid === 1'b1 && out_ready === 1'b1) begin errs = errs + 1; $display("ERROR: extra word after the last"); end
    $display("N=%0d K=%0d M=%0d s=%0d gap=%0d stall=%0d%%: %0d words, %0d cycles, %0d errors", N, K, M, S, GAP, STALL, nw, cyc, errs);
    if (errs == 0) $display("RESULT: PASS"); else $display("RESULT: FAIL");
    $finish;
  end

  initial begin #200000000; $display("ERROR: timeout (%0d of %0d words)", nw, owords); $display("RESULT: FAIL"); $finish; end
endmodule

// conv_accel.v - top module of the convolution accelerator (Course Project)
//
// Interface stub: the port list below is fixed and is checked automatically.
// Port names, directions and widths must not change. The body is written by the team.
//
// Port meanings: see the Specification in the project handout.
//
// -----------------------------------------------------------------------------------------------------
// FULL INTEGRATION: controller + input side + loader + 8x8 array + output stage + output side + SRAMs
//
//   in_data --> ca_input_side --> IMG0..3 port 0 (writes)          kernel --> AUX port 0 (writes)
//                                      |                                          |
//   ca_controller --window steps--> ca_loader <-- IMG0..3 port 1 (+ port 0 2nd read), AUX port 1 (weights)
//                                      |
//                                  ca_array (64 x ca_pe) --rows of 8 sums--> ca_output_stage (4 x ca_quant)
//                                                                                 |  AUX port 0 (bands)
//                                                                            ca_output_side <-- AUX port 1
//                                                                                 |
//                                                                     out_data / out_valid / out_ready
//
// SRAM (6 KB of the 8 KB limit; instance names must match config/config.json):
//   g_img[0..3].u_img : sky130_sram_1kbyte_1rw1r_32x256_8   image row y in bank (y+2(y>>2))&3,
//                                                            word (y>>2)*16 + (x>>2), byte x&3
//   u_aux             : sky130_sram_2kbyte_1rw1r_32x512_8   kernel words 0..63, output band halves
//                                                            A (64..191) and B (192..319)
// Port use:
//   image bank port 0 : input-side writes, or the loader's second read of that bank (the loader has
//                       priority: its read enable is the input side's p0_busy, so the input side waits)
//   image bank port 1 : loader reads
//   AUX port 0        : kernel writes (kernel phase) or output-stage writes (never at the same time:
//                       no tile starts before kernel_stored, so no output word exists before that)
//   AUX port 1        : weight reads (priority: the array cannot pause) or output-side reads (the
//                       output side gets p1_busy = weight read enable and waits)
// Macro power pins (vccd1 / vssd1) are connected by the flow (PDN_MACRO_CONNECTIONS in config.json).
// -----------------------------------------------------------------------------------------------------

module conv_accel (
  input         clk,              // clock, rising edge
  input         rst_n,            // asynchronous, active-low reset

  input  [6:0]  cfg_image_size,   // N
  input  [4:0]  cfg_kernel_size,  // K
  input  [7:0]  cfg_scale,        // M
  input  [4:0]  cfg_shift,        // s

  input         start,            // requests a job; held until accepted
  output        ready,            // a new job can be accepted
  output        done,             // one-cycle pulse after the last output word of a job

  input  [31:0] in_data,          // input word: 4 pixels, first pixel in bits 7:0
  input         in_valid,
  output        in_ready,

  output [31:0] out_data,         // output word: 4 pixels, first pixel in bits 7:0
  output        out_valid,
  input         out_ready
);
  // ================================================================ job settings / status wires
  wire         job_accept;              // one-cycle pulse: a job is accepted
  wire         job_running;             // a job is in progress
  wire [6:0]   latched_image_size_N;    // N
  wire [4:0]   kernel_size;             // K
  wire [7:0]   scale_factor;            // M
  wire [4:0]   shift_amount;            // s
  wire [6:0]   output_size;             // N - K + 1
  wire [6:0]   kernel_word_count;       // ceil(K*K/4)
  wire [11:0]  output_byte_count;       // output_size^2 (not used by the blocks; kept for debug)
  wire [9:0]   output_word_count;       // ceil(output_size^2/4)
  wire [6:0]   image_rows_stored;       // input side: complete image rows in SRAM
  wire         kernel_stored;           // input side: every kernel word in AUX
  wire [1:0]   band_written;            // output stage: band finished in half A/B (pulse)
  wire [1:0]   band_released;           // output side: half A/B read out (pulse)
  wire [1:0]   band_ready;              // controller: half A/B holds a band to send
  wire         all_words_sent;          // output side: last output word transferred

  // step (controller -> loader): two pixel streams (chain A, chain B) + one weight
  wire         a_valid, a_packed, b_valid, b_packed;   // packed: C2 one-row last band
  wire [6:0]   a_row, a_col, b_row, b_col;
  wire         w_valid, w_first, w_last, w_chain;
  wire [7:0]   w_index;

  // ================================================================ controller
  ca_controller u_controller (
    .clk(clk), .rst_n(rst_n),
    .cfg_image_size(cfg_image_size), .cfg_kernel_size(cfg_kernel_size),
    .cfg_scale(cfg_scale), .cfg_shift(cfg_shift),
    .start(start), .ready(ready), .done(done),
    .job_accept(job_accept), .job_running(job_running),
    .latched_image_size_N(latched_image_size_N), .kernel_size(kernel_size),
    .scale_factor(scale_factor), .shift_amount(shift_amount),
    .output_size(output_size), .kernel_word_count(kernel_word_count),
    .output_byte_count(output_byte_count), .output_word_count(output_word_count),
    .kernel_stored(kernel_stored), .image_rows_stored(image_rows_stored),
    .band_written(band_written), .band_released(band_released), .band_ready(band_ready),
    .all_words_sent(all_words_sent),
    .a_valid(a_valid), .a_row(a_row), .a_col(a_col), .a_packed(a_packed),
    .b_valid(b_valid), .b_row(b_row), .b_col(b_col), .b_packed(b_packed),
    .w_valid(w_valid), .w_index(w_index), .w_first(w_first), .w_last(w_last), .w_chain(w_chain)
  );

  // ================================================================ SRAM-side wires
  // loader -> image banks
  wire [3:0]   loader_port0_read_enable;    // second read of bank b on port 0 (= p0_busy)
  wire [31:0]  loader_port0_read_address;   // 4 x 8 bits, bank b at [8b +: 8]
  wire [3:0]   loader_port1_read_enable;    // read of bank b on port 1
  wire [31:0]  loader_port1_read_address;
  // weight fetcher (loader) and output side -> AUX port 1
  wire         weight_read_enable;
  wire [5:0]   weight_read_address;
  wire         output_side_read_enable;
  wire [8:0]   output_side_read_address;
  wire         aux_port1_read_enable  = weight_read_enable | output_side_read_enable;
  wire [8:0]   aux_port1_read_address = weight_read_enable ? {3'd0, weight_read_address}
                                                           : output_side_read_address;
  // output stage -> AUX port 0
  wire         output_stage_write_enable;
  wire [8:0]   output_stage_write_address;
  wire [31:0]  output_stage_write_data;
  wire [3:0]   output_stage_write_mask;
  // SRAM read data
  wire [127:0] image_bank_port0_read_data;   // 4 x 32 bits, bank b at [32b +: 32]
  wire [127:0] image_bank_port1_read_data;
  wire [31:0]  aux_port0_read_data;          // never used (port 0 only writes)
  wire [31:0]  aux_port1_read_data;

  // ================================================================ input side
  wire [3:0]   input_side_image_write_enable;    // bank b written this cycle
  wire [31:0]  input_side_image_write_address;   // 4 x 8 bits, bank b at [8b +: 8]
  wire [127:0] input_side_image_write_data;      // 4 x 32 bits
  wire [15:0]  input_side_image_write_mask;      // 4 x 4 bits (byte enables)
  wire         input_side_kernel_write_enable;
  wire [5:0]   input_side_kernel_write_address;  // AUX word 0, 1, 2 ...
  wire [31:0]  input_side_kernel_write_data;

  ca_input_side u_in (
    .clk(clk), .rst_n(rst_n),
    .accept(job_accept), .run(job_running),
    .cfg_n(latched_image_size_N), .kwords(kernel_word_count),
    .in_data(in_data), .in_valid(in_valid), .in_ready(in_ready),
    .p0_busy(loader_port0_read_enable),
    .img_we(input_side_image_write_enable), .img_waddr(input_side_image_write_address),
    .img_wdata(input_side_image_write_data), .img_wmask(input_side_image_write_mask),
    .aux_we(input_side_kernel_write_enable), .aux_waddr(input_side_kernel_write_address),
    .aux_wdata(input_side_kernel_write_data),
    .rows_done(image_rows_stored), .kernel_done(kernel_stored)
  );

  // ================================================================ loader (array feeder)
  wire [7:0]   weight_to_array;
  wire         weight_valid, weight_first, weight_last, weight_chain;
  wire [63:0]  pixels_to_array;        // chain A
  wire [63:0]  pixels_b_to_array;      // chain B
  wire         pixels_active;          // POWER (v11): loader -> array pixel clock window

  ca_loader u_loader (
    .clk(clk), .rst_n(rst_n),
    .a_valid(a_valid), .a_row(a_row), .a_col(a_col), .a_packed(a_packed),
    .b_valid(b_valid), .b_row(b_row), .b_col(b_col), .b_packed(b_packed),
    .w_valid(w_valid), .w_index(w_index), .w_first(w_first), .w_last(w_last), .w_chain(w_chain),
    .latched_image_size_N(latched_image_size_N),
    .loader_port1_read_enable(loader_port1_read_enable), .loader_port1_read_address(loader_port1_read_address),
    .loader_port0_read_enable(loader_port0_read_enable), .loader_port0_read_address(loader_port0_read_address),
    .image_bank_port1_read_data(image_bank_port1_read_data),
    .image_bank_port0_read_data(image_bank_port0_read_data),
    .weight_read_enable(weight_read_enable), .weight_read_address(weight_read_address),
    .aux_port1_read_data(aux_port1_read_data),
    .weight_to_array(weight_to_array), .weight_valid(weight_valid),
    .weight_first(weight_first), .weight_last(weight_last), .weight_chain(weight_chain),
    .pixels_to_array(pixels_to_array), .pixels_b_to_array(pixels_b_to_array),
    .pixels_active(pixels_active)
  );

  // ================================================================ 8 x 8 systolic array
  wire [191:0] result_row;
  wire         result_row_valid;

  ca_array u_array (
    .clk(clk), .rst_n(rst_n),
    .weight_to_array(weight_to_array), .weight_valid(weight_valid),
    .weight_first(weight_first), .weight_last(weight_last), .weight_chain(weight_chain),
    .pixels_to_array(pixels_to_array), .pixels_b_to_array(pixels_b_to_array),
    .pixels_active(pixels_active),
    .result_row(result_row), .result_row_valid(result_row_valid)
  );

  // ================================================================ output stage (rescale + pack)
  ca_output_stage u_out_stage (
    .clk(clk), .rst_n(rst_n), .accept(job_accept),
    .no(output_size), .m(scale_factor), .s(shift_amount),
    .top_res(result_row), .top_rv(result_row_valid),
    .aux_we(output_stage_write_enable), .aux_waddr(output_stage_write_address),
    .aux_wdata(output_stage_write_data), .aux_wmask(output_stage_write_mask),
    .band_done_set(band_written)
  );

  // ================================================================ output side (stream out)
  ca_output_side u_out_side (
    .clk(clk), .rst_n(rst_n), .accept(job_accept), .run(job_running),
    .no(output_size), .owords(output_word_count), .band_ready(band_ready),
    .rd_en(output_side_read_enable), .rd_addr(output_side_read_address),
    .rd_data(aux_port1_read_data), .p1_busy(weight_read_enable),
    .out_data(out_data), .out_valid(out_valid), .out_ready(out_ready),
    .band_free(band_released), .all_sent(all_words_sent)
  );

  // ================================================================ image banks IMG0..3
  genvar bank;
  generate
    for (bank = 0; bank < 4; bank = bank + 1) begin : g_img
      // POWER (v11): each SRAM port clock runs only in the cycles that port is used (enable = !csb)
      wire clk_img0, clk_img1;
      ca_icg u_icg_img0 (.clk(clk), .en(input_side_image_write_enable[bank] | loader_port0_read_enable[bank]),
                         .gclk(clk_img0));
      ca_icg u_icg_img1 (.clk(clk), .en(loader_port1_read_enable[bank]), .gclk(clk_img1));
      sky130_sram_1kbyte_1rw1r_32x256_8 u_img (
        // port 0: input-side write, or the loader's second read (the input side never writes a bank
        // whose port 0 the loader uses, because that read enable is its p0_busy)
        .clk0  (clk_img0),
        .csb0  (~(input_side_image_write_enable[bank] | loader_port0_read_enable[bank])),
        .web0  (~input_side_image_write_enable[bank]),
        .wmask0(input_side_image_write_mask[4*bank +: 4]),
        .addr0 (input_side_image_write_enable[bank] ? input_side_image_write_address[8*bank +: 8]
                                                    : loader_port0_read_address[8*bank +: 8]),
        .din0  (input_side_image_write_data[32*bank +: 32]),
        .dout0 (image_bank_port0_read_data[32*bank +: 32]),
        // port 1: loader reads
        .clk1  (clk_img1),
        .csb1  (~loader_port1_read_enable[bank]),
        .addr1 (loader_port1_read_address[8*bank +: 8]),
        .dout1 (image_bank_port1_read_data[32*bank +: 32])
      );
    end
  endgenerate

  // ================================================================ AUX (kernel + output band halves)
  wire clk_aux0, clk_aux1;
  ca_icg u_icg_aux0 (.clk(clk), .en(input_side_kernel_write_enable | output_stage_write_enable), .gclk(clk_aux0));
  ca_icg u_icg_aux1 (.clk(clk), .en(aux_port1_read_enable), .gclk(clk_aux1));
  sky130_sram_2kbyte_1rw1r_32x512_8 u_aux (
    // port 0: kernel writes (kernel phase) or output-stage writes; only ever writes
    .clk0  (clk_aux0),
    .csb0  (~(input_side_kernel_write_enable | output_stage_write_enable)),
    .web0  (1'b0),
    .wmask0(input_side_kernel_write_enable ? 4'hF : output_stage_write_mask),
    .addr0 (input_side_kernel_write_enable ? {3'd0, input_side_kernel_write_address}
                                           : output_stage_write_address),
    .din0  (input_side_kernel_write_enable ? input_side_kernel_write_data : output_stage_write_data),
    .dout0 (aux_port0_read_data),
    // port 1: weight reads (priority) / output-side reads
    .clk1  (clk_aux1),
    .csb1  (~aux_port1_read_enable),
    .addr1 (aux_port1_read_address),
    .dout1 (aux_port1_read_data)
  );

endmodule

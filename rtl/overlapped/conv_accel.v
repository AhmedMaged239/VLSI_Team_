// conv_accel.v - top module of the convolution accelerator (Course Project)
//
// Interface stub: the port list below is fixed and is checked automatically.
// Port names, directions and widths must not change. The body is written by the team.
//
// -----------------------------------------------------------------------------------------------------
// Overlapped-jobs version (bonus; file list rtl/files_overlapped.f): overlapped jobs on the two-chain core,
// with the AUX memory split in two macros, so the output path and the kernel path never share an SRAM port:
//   AUX_OUT    (2 KB) : output band halves + column-tile results   -- output stage writes, output side reads
//   AUX_KERNEL (1 KB) : the kernels of the two jobs in flight       -- input side writes, loader reads
//
//   * up to two jobs in flight: job n+1 is accepted (ready = 1) as soon as the input side has taken job n's
//     last word, while job n still computes and streams out;
//   * kernel-row streams alternate between two pixel chains (A, B), so a tile costs about K*P cycles
//     instead of K*(K+7);
//   * packed last band (pk tile): when No mod 8 = 1 the last band is ONE output row; one tile computes
//     the whole row (PE(r,c) -> O[No-1][8r+c]);
//   * column tile (cm tile): when No mod 8 = 1 the last tile column is ONE output column (CL = No-1).
//     If it is faster (ca_controller.v section 5) that column is computed for ALL bands by one transposed
//     tile at the end of band 0 (PE(r,q) -> O[8r+q][No-1]), and the later bands skip their last tile.
//     The column tile is used ONLY for exactly one leftover column; other remainders use short tiles.
//
//   in_data --> ca_input_side --> IMG0..3 port 0 (rows recycled behind job n's band, row_floor)
//                    |
//                    +--> kernel words --> AUX_KERNEL port 0 (kernel slot of the job)
//   ca_controller (2 config slots, in_tag / sched_tag / out_tag) --window steps--> ca_loader
//   ca_loader (image reads, weight reads from AUX_KERNEL port 1) --> ca_array (systolic drain shift)
//   ca_array --> ca_output_stage --> AUX_OUT port 0 (band words, column-store words)
//   AUX_OUT port 1 --> ca_output_side --> out_data / out_valid
//
// SRAM (7 KB of the 8 KB limit; instance names match config/config_overlapped.json):
//   g_img[0..3].u_img : sky130_sram_1kbyte_1rw1r_32x256_8   image row y in bank (y+2*(y>>2))&3,
//                                                            word (y>>2)*16 + (x>>2), byte x&3
//   u_aux_out         : sky130_sram_2kbyte_1rw1r_32x512_8   output band half 0      = words   0..127
//                                                            output band half 1      = words 128..255
//                                                            (band row r, word w at 128*half + 16*r + w)
//                                                            column store of tag 0   = words 256..271
//                                                            column store of tag 1   = words 272..287
//                                                            (O[y][No-1] at word y/4, byte y%4)
//                                                            words 288..511 unused
//   u_aux_kernel      : sky130_sram_1kbyte_1rw1r_32x256_8   kernel slot of job tag 0 = words  0..63
//                                                            kernel slot of job tag 1 = words 64..127
//                                                            (row-major K x K bytes, 4 per word)
//                                                            words 128..255 unused
// Port use (every AUX port has exactly one user, so no AUX access ever waits):
//   image bank port 0 : input-side (masked) writes, or the loader's second read (loader first: p0_busy)
//   image bank port 1 : loader reads
//   AUX_OUT port 0    : output-stage writes          AUX_OUT port 1    : output-side reads
//   AUX_KERNEL port 0 : input-side kernel writes     AUX_KERNEL port 1 : loader weight reads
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
  // ================================================================ job bookkeeping wires
  // per-slot settings are packed: slot 0 in the low bits, slot 1 in the high bits
  wire         job_accept;
  wire         in_tag, out_tag, out_job_running;
  wire [13:0]  slot_image_size, slot_output_size;
  wire [15:0]  slot_scale;
  wire [9:0]   slot_shift;
  wire [1:0]   slot_uses_column_tile;     // bit t: job of slot t computes its last column with a cm tile
  wire [19:0]  slot_output_words;
  wire [6:0]   input_kernel_words;
  wire         input_side_idle;
  wire [6:0]   row_floor;
  wire [6:0]   image_rows_stored;
  wire         kernel_stored;
  wire [1:0]   band_written, band_released, band_ready;
  wire         all_words_sent;

  // step bus (controller -> loader): job and mode, stream A, stream B, weight
  wire         step_tag, step_packed_row, step_column_tile;
  wire         a_valid, b_valid;
  wire [6:0]   a_row, a_col, b_row, b_col;
  wire         w_valid, w_first, w_last, w_chain;
  wire [7:0]   w_idx;

  // ================================================================ controller
  ca_controller u_controller (
    .clk(clk), .rst_n(rst_n),
    .cfg_image_size(cfg_image_size), .cfg_kernel_size(cfg_kernel_size),
    .cfg_scale(cfg_scale), .cfg_shift(cfg_shift),
    .start(start), .ready(ready), .done(done),
    .job_accept(job_accept), .in_tag(in_tag), .out_tag(out_tag), .out_job_running(out_job_running),
    .slot_image_size(slot_image_size), .slot_scale(slot_scale), .slot_shift(slot_shift),
    .slot_output_size(slot_output_size), .slot_uses_column_tile(slot_uses_column_tile),
    .slot_output_words(slot_output_words),
    .input_kernel_words(input_kernel_words),
    .input_side_idle(input_side_idle), .kernel_stored(kernel_stored),
    .image_rows_stored(image_rows_stored),
    .row_floor(row_floor),
    .band_written(band_written), .band_released(band_released), .band_ready(band_ready),
    .all_words_sent(all_words_sent),
    .step_tag(step_tag), .step_packed_row(step_packed_row), .step_column_tile(step_column_tile),
    .a_valid(a_valid), .a_row(a_row), .a_col(a_col),
    .b_valid(b_valid), .b_row(b_row), .b_col(b_col),
    .w_valid(w_valid), .w_first(w_first), .w_last(w_last), .w_chain(w_chain), .w_idx(w_idx)
  );

  // settings of the input job and of the output job
  wire [6:0]   input_image_size    = in_tag  ? slot_image_size[13:7]    : slot_image_size[6:0];
  wire [6:0]   output_size_of_out  = out_tag ? slot_output_size[13:7]   : slot_output_size[6:0];
  wire [9:0]   output_words_of_out = out_tag ? slot_output_words[19:10] : slot_output_words[9:0];
  wire         column_tile_of_out  = slot_uses_column_tile[out_tag];

  // ================================================================ SRAM-side wires
  // image banks
  wire [3:0]   loader_port0_read_enable;
  wire [31:0]  loader_port0_read_address;
  wire [3:0]   loader_port1_read_enable;
  wire [31:0]  loader_port1_read_address;
  wire [127:0] image_bank_port0_read_data;
  wire [127:0] image_bank_port1_read_data;
  // AUX_OUT (band halves + column stores)
  wire         output_stage_write_enable;
  wire [8:0]   output_stage_write_address;
  wire [3:0]   output_stage_write_mask;
  wire [31:0]  output_stage_write_data;
  wire         output_side_read_enable;
  wire [8:0]   output_side_read_address;
  wire [31:0]  aux_out_port0_read_data;          // never used (port 0 only writes)
  wire [31:0]  aux_out_port1_read_data;
  // AUX_KERNEL (kernel slots)
  wire         weight_read_enable;
  wire [7:0]   weight_read_address;
  wire [31:0]  aux_kernel_port0_read_data;       // never used (port 0 only writes)
  wire [31:0]  aux_kernel_port1_read_data;

  // ================================================================ input side
  wire [3:0]   input_side_image_write_enable;
  wire [31:0]  input_side_image_write_address;
  wire [127:0] input_side_image_write_data;
  wire [15:0]  input_side_image_write_mask;      // 4 x 4 bits (byte enables)
  wire         input_side_kernel_write_enable;
  wire [7:0]   input_side_kernel_write_address;
  wire [31:0]  input_side_kernel_write_data;

  ca_input_side u_in (
    .clk(clk), .rst_n(rst_n),
    .accept(job_accept), .image_size(input_image_size), .kernel_words(input_kernel_words),
    .kernel_slot(in_tag),
    .row_floor(row_floor), .input_side_idle(input_side_idle),
    .in_data(in_data), .in_valid(in_valid), .in_ready(in_ready),
    .p0_busy(loader_port0_read_enable),
    .img_we(input_side_image_write_enable), .img_waddr(input_side_image_write_address),
    .img_wdata(input_side_image_write_data), .img_wmask(input_side_image_write_mask),
    .kernel_write_enable(input_side_kernel_write_enable),
    .kernel_write_address(input_side_kernel_write_address),
    .kernel_write_data(input_side_kernel_write_data),
    .rows_done(image_rows_stored), .kernel_done(kernel_stored)
  );

  // ================================================================ loader (array feeder)
  wire [7:0]   weight_to_array;
  wire         weight_valid, weight_first, weight_last, weight_chain;
  wire [63:0]  pixels_to_array, pixels_b_to_array;

  ca_loader u_loader (
    .clk(clk), .rst_n(rst_n),
    .step_tag(step_tag), .step_packed_row(step_packed_row), .step_column_tile(step_column_tile),
    .a_valid(a_valid), .a_row(a_row), .a_col(a_col),
    .b_valid(b_valid), .b_row(b_row), .b_col(b_col),
    .w_valid(w_valid), .w_first(w_first), .w_last(w_last), .w_chain(w_chain), .w_idx(w_idx),
    .slot_image_size(slot_image_size),
    .loader_port1_read_enable(loader_port1_read_enable), .loader_port1_read_address(loader_port1_read_address),
    .loader_port0_read_enable(loader_port0_read_enable), .loader_port0_read_address(loader_port0_read_address),
    .image_bank_port1_read_data(image_bank_port1_read_data),
    .image_bank_port0_read_data(image_bank_port0_read_data),
    .weight_read_enable(weight_read_enable), .weight_read_address(weight_read_address),
    .kernel_read_data(aux_kernel_port1_read_data),
    .weight_to_array(weight_to_array), .weight_valid(weight_valid),
    .weight_first(weight_first), .weight_last(weight_last), .weight_chain(weight_chain),
    .pixels_to_array(pixels_to_array), .pixels_b_to_array(pixels_b_to_array)
  );

  // ================================================================ 8 x 8 systolic array
  wire [191:0] result_row;
  wire         result_row_valid;

  ca_array u_array (
    .clk(clk), .rst_n(rst_n),
    .weight_to_array(weight_to_array), .weight_valid(weight_valid),
    .weight_first(weight_first), .weight_last(weight_last), .weight_chain(weight_chain),
    .pixels_to_array(pixels_to_array), .pixels_b_to_array(pixels_b_to_array),
    .result_row(result_row), .result_row_valid(result_row_valid)
  );

  // ================================================================ output stage (rescale + pack)
  ca_output_stage u_out_stage (
    .clk(clk), .rst_n(rst_n),
    .slot_output_size(slot_output_size), .slot_uses_column_tile(slot_uses_column_tile),
    .slot_scale(slot_scale), .slot_shift(slot_shift),
    .result_row(result_row), .result_row_valid(result_row_valid),
    .write_enable(output_stage_write_enable), .write_address(output_stage_write_address),
    .write_mask(output_stage_write_mask), .write_data(output_stage_write_data),
    .band_done_set(band_written)
  );

  // ================================================================ output side (stream out)
  ca_output_side u_out_side (
    .clk(clk), .rst_n(rst_n), .job_running(out_job_running),
    .tag(out_tag), .output_size(output_size_of_out), .output_words(output_words_of_out),
    .uses_column_tile(column_tile_of_out), .band_ready(band_ready),
    .read_enable(output_side_read_enable), .read_address(output_side_read_address),
    .read_data_raw(aux_out_port1_read_data),
    .out_data(out_data), .out_valid(out_valid), .out_ready(out_ready),
    .band_free(band_released), .all_sent(all_words_sent)
  );

  // ================================================================ image banks IMG0..3
  genvar bank;
  generate
    for (bank = 0; bank < 4; bank = bank + 1) begin : g_img
      sky130_sram_1kbyte_1rw1r_32x256_8 u_img (
        .clk0  (clk),
        .csb0  (~(input_side_image_write_enable[bank] | loader_port0_read_enable[bank])),
        .web0  (~input_side_image_write_enable[bank]),
        .wmask0(input_side_image_write_mask[4*bank +: 4]),
        .addr0 (input_side_image_write_enable[bank] ? input_side_image_write_address[8*bank +: 8]
                                                    : loader_port0_read_address[8*bank +: 8]),
        .din0  (input_side_image_write_data[32*bank +: 32]),
        .dout0 (image_bank_port0_read_data[32*bank +: 32]),
        .clk1  (clk),
        .csb1  (~loader_port1_read_enable[bank]),
        .addr1 (loader_port1_read_address[8*bank +: 8]),
        .dout1 (image_bank_port1_read_data[32*bank +: 32])
      );
    end
  endgenerate

  // ================================================================ AUX_OUT (band halves + column stores)
  // port 0: output-stage writes only;  port 1: output-side reads only
  sky130_sram_2kbyte_1rw1r_32x512_8 u_aux_out (
    .clk0  (clk),
    .csb0  (~output_stage_write_enable),
    .web0  (1'b0),
    .wmask0(output_stage_write_mask),
    .addr0 (output_stage_write_address),
    .din0  (output_stage_write_data),
    .dout0 (aux_out_port0_read_data),
    .clk1  (clk),
    .csb1  (~output_side_read_enable),
    .addr1 (output_side_read_address),
    .dout1 (aux_out_port1_read_data)
  );

  // ================================================================ AUX_KERNEL (kernel slots of both jobs)
  // port 0: input-side kernel writes only;  port 1: loader weight reads only
  sky130_sram_1kbyte_1rw1r_32x256_8 u_aux_kernel (
    .clk0  (clk),
    .csb0  (~input_side_kernel_write_enable),
    .web0  (1'b0),
    .wmask0(4'hF),
    .addr0 (input_side_kernel_write_address),
    .din0  (input_side_kernel_write_data),
    .dout0 (aux_kernel_port0_read_data),
    .clk1  (clk),
    .csb1  (~weight_read_enable),
    .addr1 (weight_read_address),
    .dout1 (aux_kernel_port1_read_data)
  );

endmodule

// FROZEN COPY of rtl/conv_accel.v at integration stage 1 (temporary controller + input side + SRAMs).
// Used ONLY by scripts/sim/run_tb_input_path.sh (tb/integration/tb_input_path.v forces the loader wires
// and expects done when the input is stored).  The real top is rtl/conv_accel.v.
// conv_accel.v - top module of the convolution accelerator (Course Project)
//
// Interface stub: the port list below is fixed and is checked automatically.
// Port names, directions and widths must not change. The body is written by the team.
//
// Port meanings: see the Specification in the project handout.
//
// -----------------------------------------------------------------------------------------------------
// INTEGRATION STAGE 1: input side + SRAM macros only
//
//   in_data --> ca_input_side --> image banks IMG0..3, port 0 (writes)     kernel --> AUX, port 0 (writes)
//                                 image banks IMG0..3, port 1 (loader reads)        AUX, port 1 (weight reads)
//
//   Job control comes from controller_temp (rtl/controller_temp.v): a TEMPORARY controller, for
//   testing only, that ends a job when the input is stored.  No loader, array or output path yet: every
//   signal those blocks will drive is a named wire tied to 0 below ("blocks not built yet"); the
//   integration testbench drives them with force:
//     * loader     -> image banks: loader_port0_read_*, loader_port1_read_*
//     * weights / output side    : aux_port1_read_*
//     * output stage -> AUX      : output_stage_write_*
//   out_data and out_valid are 0 until the output path exists.
//
// SRAM (6 KB of the 8 KB limit; instance names must match config/config.json):
//   g_img[0..3].u_img : sky130_sram_1kbyte_1rw1r_32x256_8   image row y in bank (y+(y>>2))&3,
//                                                            word (y>>2)*16 + (x>>2), byte x&3
//   u_aux             : sky130_sram_2kbyte_1rw1r_32x512_8   kernel words 0..63 (output bands later)
// Port use:
//   image bank port 0 : input-side writes, or the loader's second read of that bank (the loader has
//                       priority: its read enable is the input side's p0_busy, so the input side waits)
//   image bank port 1 : loader reads
//   AUX port 0        : kernel writes (kernel phase), output-stage writes later (never at the same time)
//   AUX port 1        : weight reads and output-side reads (later)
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
  // ================================================================ job control (TEMPORARY, for testing)
  wire         job_accept;              // one-cycle pulse: a job is accepted (clears the input side)
  wire         job_running;             // a job is in progress: input words may be taken
  wire [6:0]   latched_image_size_N;    // N, latched on the accept edge
  wire [6:0]   kernel_word_count;       // ceil(K*K/4), latched on the accept edge
  wire [6:0]   image_rows_stored;       // from the input side: image rows completely written
  wire         kernel_stored;           // from the input side: every kernel word written

  controller_temp u_ctrl (
    .clk(clk), .rst_n(rst_n),
    .cfg_image_size(cfg_image_size), .cfg_kernel_size(cfg_kernel_size),
    .start(start), .ready(ready), .done(done),
    .job_accept(job_accept), .job_running(job_running),
    .latched_image_size_N(latched_image_size_N), .kernel_word_count(kernel_word_count),
    .image_rows_stored(image_rows_stored), .kernel_stored(kernel_stored)
  );

  // ================================================================ blocks not built yet: tied off
  // loader -> image banks
  wire [3:0]   loader_port0_read_enable  = 4'd0;    // second read of bank b on port 0 (= p0_busy)
  wire [31:0]  loader_port0_read_address = 32'd0;   // 4 x 8 bits, bank b at [8b +: 8]
  wire [3:0]   loader_port1_read_enable  = 4'd0;    // read of bank b on port 1
  wire [31:0]  loader_port1_read_address = 32'd0;
  // weight fetcher / output side -> AUX port 1
  wire         aux_port1_read_enable  = 1'b0;
  wire [8:0]   aux_port1_read_address = 9'd0;
  // output stage -> AUX port 0
  wire         output_stage_write_enable  = 1'b0;
  wire [8:0]   output_stage_write_address = 9'd0;
  wire [31:0]  output_stage_write_data    = 32'd0;
  wire [3:0]   output_stage_write_mask    = 4'd0;
  // SRAM read data, for the loader / output side when they are built
  wire [127:0] image_bank_port0_read_data;   // 4 x 32 bits, bank b at [32b +: 32]
  wire [127:0] image_bank_port1_read_data;
  wire [31:0]  aux_port0_read_data;
  wire [31:0]  aux_port1_read_data;
  // top-level outputs of the blocks not built yet
  assign out_data  = 32'd0;
  assign out_valid = 1'b0;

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

  // ================================================================ image banks IMG0..3
  genvar bank;
  generate
    for (bank = 0; bank < 4; bank = bank + 1) begin : g_img
      sky130_sram_1kbyte_1rw1r_32x256_8 u_img (
        // port 0: input-side write, or the loader's second read (the input side never writes a bank
        // whose port 0 the loader uses, because that read enable is its p0_busy)
        .clk0  (clk),
        .csb0  (~(input_side_image_write_enable[bank] | loader_port0_read_enable[bank])),
        .web0  (~input_side_image_write_enable[bank]),
        .wmask0(input_side_image_write_mask[4*bank +: 4]),
        .addr0 (input_side_image_write_enable[bank] ? input_side_image_write_address[8*bank +: 8]
                                                    : loader_port0_read_address[8*bank +: 8]),
        .din0  (input_side_image_write_data[32*bank +: 32]),
        .dout0 (image_bank_port0_read_data[32*bank +: 32]),
        // port 1: loader reads
        .clk1  (clk),
        .csb1  (~loader_port1_read_enable[bank]),
        .addr1 (loader_port1_read_address[8*bank +: 8]),
        .dout1 (image_bank_port1_read_data[32*bank +: 32])
      );
    end
  endgenerate

  // ================================================================ AUX (kernel; output bands later)
  sky130_sram_2kbyte_1rw1r_32x512_8 u_aux (
    // port 0: kernel writes (kernel phase) or output-stage writes (later); only ever writes
    .clk0  (clk),
    .csb0  (~(input_side_kernel_write_enable | output_stage_write_enable)),
    .web0  (1'b0),
    .wmask0(input_side_kernel_write_enable ? 4'hF : output_stage_write_mask),
    .addr0 (input_side_kernel_write_enable ? {3'd0, input_side_kernel_write_address}
                                           : output_stage_write_address),
    .din0  (input_side_kernel_write_enable ? input_side_kernel_write_data : output_stage_write_data),
    .dout0 (aux_port0_read_data),
    // port 1: weight reads / output-side reads (later)
    .clk1  (clk),
    .csb1  (~aux_port1_read_enable),
    .addr1 (aux_port1_read_address),
    .dout1 (aux_port1_read_data)
  );

endmodule

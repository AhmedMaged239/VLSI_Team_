// ============================================================================
// Module: conv_accel  (TOP — port names/widths MUST match the spec table)
// Style:  Verilog-2005
// ============================================================================
module conv_accel (
    input  wire        clk,
    input  wire        rst_n,

    input  wire [6:0]  cfg_image_size,
    input  wire [4:0]  cfg_kernel_size,
    input  wire [7:0]  cfg_scale,
    input  wire [4:0]  cfg_shift,

    input  wire        start,
    output wire        ready,
    output wire        done,

    input  wire [31:0] in_data,
    input  wire        in_valid,
    output wire        in_ready,

    output wire [31:0] out_data,
    output wire        out_valid,
    input  wire        out_ready
);

    wire [6:0]  latched_N;
    wire [4:0]  latched_K;
    wire [7:0]  latched_M;
    wire [4:0]  latched_s;

    wire        job_start_pulse;
    wire        rx_all_done;
    wire        last_word_transferred;
    wire        out_side_ready;
    wire        weight_shift_en;
    wire [3:0]  active_cols;
    wire        pipe_stall;

    wire        mem_wr_ready;
    wire        in_byte_valid;
    wire [7:0]  in_byte_data;
    wire        in_is_kernel;

    wire        sa_sum_valid;
    wire [23:0] sa_sum_out;

    wire        scaled_valid;
    wire [7:0]  scaled_pixel;

    controller u_controller (
        .clk                   (clk),
        .rst_n                 (rst_n),
        .cfg_image_size        (cfg_image_size),
        .cfg_kernel_size       (cfg_kernel_size),
        .cfg_scale             (cfg_scale),
        .cfg_shift             (cfg_shift),
        .start                 (start),
        .ready                 (ready),
        .done                  (done),
        .latched_N             (latched_N),
        .latched_K             (latched_K),
        .latched_M             (latched_M),
        .latched_s             (latched_s),
        .job_start_pulse       (job_start_pulse),
        .rx_all_done           (rx_all_done),
        .last_word_transferred (last_word_transferred),
        .out_side_ready        (out_side_ready),
        .weight_shift_en       (weight_shift_en),
        .active_cols           (active_cols),
        .pipe_stall            (pipe_stall)
    );

    input_side u_input_side (
        .clk             (clk),
        .rst_n           (rst_n),
        .job_start       (job_start_pulse),
        .cfg_image_size  (latched_N),
        .cfg_kernel_size (latched_K),
        .in_data         (in_data),
        .in_valid        (in_valid),
        .in_ready        (in_ready),
        .mem_ready       (mem_wr_ready),
        .out_byte_valid  (in_byte_valid),
        .out_byte_data   (in_byte_data),
        .out_is_kernel   (in_is_kernel),
        .rx_all_done     (rx_all_done)
    );

    mem_subsystem u_mem_subsystem (
        .clk               (clk),
        .rst_n             (rst_n),
        .wr_valid          (in_byte_valid),
        .wr_is_kernel      (in_is_kernel),
        .wr_byte_addr      (12'd0),
        .wr_byte_data      (in_byte_data),
        .wr_ready          (mem_wr_ready),
        .kern_rd_en        (1'b0),
        .kern_rd_byte_addr (8'd0),
        .kern_rd_data      (),
        .img_rd_en         (1'b0),
        .img_rd_byte_addr  (12'd0),
        .img_rd_data       (),
        .psum_rd_en        (1'b0),
        .psum_rd_idx       (6'd0),
        .psum_rd_data      (),
        .psum_wr_en        (1'b0),
        .psum_wr_idx       (6'd0),
        .psum_wr_data      (24'd0)
    );

    systolic_array u_systolic_array (
        .clk             (clk),
        .rst_n           (rst_n),
        .stall           (pipe_stall),
        .weight_shift_en (weight_shift_en),
        .w_top_flat      (64'd0),
        .act_valid_left  (8'd0),
        .act_left_flat   (64'd0),
        .active_cols     (active_cols),
        .sum_valid       (sa_sum_valid),
        .sum_out         (sa_sum_out)
    );

    output_stage u_output_stage (
        .clk       (clk),
        .rst_n     (rst_n),
        .stall     (pipe_stall),
        .cfg_scale (latched_M),
        .cfg_shift (latched_s),
        .in_valid  (sa_sum_valid),
        .acc_in    (sa_sum_out),
        .out_valid (scaled_valid),
        .pixel_out (scaled_pixel)
    );

    output_side u_output_side (
        .clk                   (clk),
        .rst_n                 (rst_n),
        .job_start             (job_start_pulse),
        .cfg_image_size        (latched_N),
        .cfg_kernel_size       (latched_K),
        .in_pixel_valid        (scaled_valid),
        .in_pixel_data         (scaled_pixel),
        .in_pixel_ready        (out_side_ready),
        .out_data              (out_data),
        .out_valid             (out_valid),
        .out_ready             (out_ready),
        .last_word_transferred (last_word_transferred)
    );

endmodule

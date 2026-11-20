// ============================================================================
// Module: controller
// Style:  Verilog-2005
//
// Base design: ready=1 only in IDLE. Latch cfg_* on start && ready.
// Pulse done for exactly 1 cycle after last output word transfers.
// Internal phase order / tiling / stall policy are design choices.
// ============================================================================
module controller (
    input  wire        clk,
    input  wire        rst_n,

    input  wire [6:0]  cfg_image_size,
    input  wire [4:0]  cfg_kernel_size,
    input  wire [7:0]  cfg_scale,
    input  wire [4:0]  cfg_shift,
    input  wire        start,
    output wire        ready,
    output reg         done,

    output reg  [6:0]  latched_N,
    output reg  [4:0]  latched_K,
    output reg  [7:0]  latched_M,
    output reg  [4:0]  latched_s,

    output wire        job_start_pulse,
    input  wire        rx_all_done,
    input  wire        last_word_transferred,
    input  wire        out_side_ready,

    output reg         weight_shift_en,
    output reg  [3:0]  active_cols,
    output wire        pipe_stall
);

    localparam [2:0] ST_IDLE         = 3'd0;
    localparam [2:0] ST_STREAM_IN    = 3'd1;
    localparam [2:0] ST_LOAD_WEIGHTS = 3'd2;
    localparam [2:0] ST_COMPUTE_ROW  = 3'd3;
    localparam [2:0] ST_DRAIN        = 3'd4;
    localparam [2:0] ST_DONE         = 3'd5;

    reg [2:0] state;

    // Spec: while rst_n is low, ready must be 0 (even though the FSM sits in IDLE).
    assign ready = rst_n && (state == ST_IDLE);
    assign job_start_pulse = start && ready;
    assign pipe_stall = !out_side_ready;

    // TODO: tile_r, tile_c, out_row, out_col, w_load_cnt, skew counters.

    always @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            state           <= ST_IDLE;
            done            <= 1'b0;
            latched_N       <= 7'd16;
            latched_K       <= 5'd2;
            latched_M       <= 8'd1;
            latched_s       <= 5'd0;
            weight_shift_en <= 1'b0;
            active_cols     <= 4'd8;
        end else begin
            done            <= 1'b0;
            weight_shift_en <= 1'b0;

            case (state)
                ST_IDLE: begin
                    if (job_start_pulse) begin
                        latched_N <= cfg_image_size;
                        latched_K <= cfg_kernel_size;
                        latched_M <= cfg_scale;
                        latched_s <= cfg_shift;
                        state     <= ST_STREAM_IN;
                    end
                end

                ST_STREAM_IN: begin
                    if (rx_all_done) begin
                        state <= ST_LOAD_WEIGHTS;
                    end
                end

                ST_LOAD_WEIGHTS: begin
                    // TODO: 8 cycles of vertical weight shift for current 8x8 tile
                    state <= ST_COMPUTE_ROW;
                end

                ST_COMPUTE_ROW: begin
                    // TODO: skewed pixel feed, K>8 multi-pass accumulate
                    state <= ST_DRAIN;
                end

                ST_DRAIN: begin
                    if (last_word_transferred) begin
                        state <= ST_DONE;
                    end
                end

                ST_DONE: begin
                    done  <= 1'b1;
                    state <= ST_IDLE;
                end

                default: state <= ST_IDLE;
            endcase
        end
    end

endmodule

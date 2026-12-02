// =====================================================================================================
// ca_controller.v  --  the control unit of conv_accel
// -----------------------------------------------------------------------------------------------------
// Same logic and same cycle timing as the original ca_controller; only the names and comments changed.
//
// The controller does four things:
//   1. Job state machine        STATE_RESET -> STATE_IDLE -> STATE_RUN -> STATE_DONE -> STATE_IDLE
//   2. Job settings             N, K, M, s copied on the accept edge + derived values computed once
//   3. Tile scheduler           one "window step" per cycle for the Array Feeder (lane-0 timing)
//   4. Two interlocks           a tile starts only when (a) its image rows and the kernel are stored and
//                               (b) the first tile of a band finds its Shared Buffer half free
//
// Job state machine (a new job is accepted only while idle):
//   STATE_RESET --(first clock after reset)--> STATE_IDLE
//   STATE_IDLE  --(start = 1: job_accept)----> STATE_RUN     (settings latched on this edge)
//   STATE_RUN   --(all_words_sent)-----------> STATE_DONE    (done = 1 for this one cycle)
//   STATE_DONE  --(next clock)---------------> STATE_IDLE
//   ready = 1 only in STATE_IDLE, so ready stays 0 while rst_n is low (specification).
//
// Tile scheduler: for each tile (tile_row_origin, tile_col_origin), columns 0, 8, 16 ... then the next row:
//     for kernel_row = 0 .. K-1
//       for window_pos = 0 .. K+6           (K+7 positions: K weights + 7 cycles of systolic skew)
//          step_image_row    = tile_row_origin + kernel_row
//          step_image_col    = tile_col_origin + window_pos
//          step_uses_weight  = (window_pos < K)
//          step_weight_index = kernel_row*K + window_pos   (a running count of the weight steps)
//   One kernel row = K+7 cycles, one tile = K*(K+7) cycles, with no gap inside a tile.
//   Gaps are inserted only BETWEEN tiles (when an interlock is not met), so every lane and the weight
//   stream are delayed by the same amount and the systolic alignment is never broken.
//
// Interlocks, checked before a tile starts (start_tile):
//   (a) rows:      image_rows_stored > last_row_needed = min(tile_row_origin + K + 6, N - 1)
//                  and kernel_stored = 1
//   (b) ping-pong: the first tile of a band (tile_col_origin = 0) needs half_in_use[band half] = 0,
//                  band half = tile_row_origin[3] (bands 0, 2, 4, 6 -> half A; 1, 3, 5, 7 -> half B)
// =====================================================================================================
module ca_controller (
    input  wire        clk,
    input  wire        rst_n,

    // ---------------- top-level configuration and job control (names fixed by the specification)
    input  wire [6:0]  cfg_image_size,          // N
    input  wire [4:0]  cfg_kernel_size,         // K
    input  wire [7:0]  cfg_scale,               // M
    input  wire [4:0]  cfg_shift,               // s
    input  wire        start,
    output wire        ready,
    output reg         done,

    // ---------------- job settings bus (to every block)
    output wire        job_accept,              // one-cycle pulse on the accept edge
    output wire        job_running,             // 1 while a job is running
    output reg  [6:0]  latched_image_size_N,    // N
    output reg  [4:0]  kernel_size,             // K
    output reg  [7:0]  scale_factor,            // M
    output reg  [4:0]  shift_amount,            // s
    output reg  [6:0]  output_size,             // N - K + 1
    output reg  [6:0]  kernel_word_count,       // ceil(K*K/4)
    output reg  [11:0] output_byte_count,       // output_size^2
    output reg  [9:0]  output_word_count,       // ceil(output_size^2/4)

    // ---------------- status from the other blocks
    input  wire        kernel_stored,           // Input Side: all kernel words are in the Shared Buffer
    input  wire [6:0]  image_rows_stored,       // Input Side: complete image rows in SRAM
    input  wire [1:0]  band_written,            // Output Stage: the band in half A/B is finished (pulse)
    input  wire [1:0]  band_released,           // Output Side: half A/B has been read out (pulse)
    output reg  [1:0]  band_ready,              // to the Output Side: half A/B holds a band to send
    input  wire        all_words_sent,          // Output Side: last output word accepted

    // ---------------- window step for the Array Feeder (lane-0 timing, registered)
    output reg         step_valid,
    output reg  [6:0]  step_image_row,
    output reg  [6:0]  step_image_col,
    output reg         step_uses_weight,
    output reg  [7:0]  step_weight_index,
    output reg         step_first,              // first step of a tile: PEs start a new sum
    output reg         step_last                // last weight step of a tile: PE sums are final
);
    // =================================================================================================
    // 1. Job state machine
    // =================================================================================================
    localparam STATE_RESET = 2'd0,
               STATE_IDLE  = 2'd1,
               STATE_RUN   = 2'd2,
               STATE_DONE  = 2'd3;
    reg [1:0] job_state;

    assign ready       = (job_state == STATE_IDLE);
    assign job_accept  = ready && start;
    assign job_running = (job_state == STATE_RUN);

    // derived values, computed from the cfg ports and stored on the accept edge
    wire [6:0]  next_output_size  = cfg_image_size - {2'd0, cfg_kernel_size} + 7'd1;   // N - K + 1
    wire [9:0]  next_kernel_area  = cfg_kernel_size * cfg_kernel_size;                  // K*K
    wire [11:0] next_output_bytes = next_output_size * next_output_size;                // output_size^2

    // =================================================================================================
    // 3. Tile scheduler state
    // =================================================================================================
    reg  [6:0] tile_row_origin;      // first output row of the current tile  (0, 8, 16, ...)
    reg  [6:0] tile_col_origin;      // first output column of the current tile (0, 8, 16, ...)
    reg  [4:0] kernel_row;           // 0 .. K-1
    reg  [4:0] window_pos;           // 0 .. K+6
    reg  [7:0] weight_index;         // kernel_row*K + window_pos, counted on the weight steps
    reg        tile_active;          // a tile is being issued
    reg        all_tiles_issued;     // every tile of the job has been issued
    reg  [1:0] half_in_use;          // Shared Buffer half A/B owned by a band not yet read out

    // =================================================================================================
    // 4. Interlocks
    // =================================================================================================
    // last image row the tile reads (clipped to the image)
    wire [6:0] last_row_needed =
        ((tile_row_origin + {2'd0, kernel_size} + 7'd6) > (latched_image_size_N - 7'd1))
            ? (latched_image_size_N - 7'd1)
            : (tile_row_origin + {2'd0, kernel_size} + 7'd6);

    wire band_half        = tile_row_origin[3];                     // 0 = half A, 1 = half B
    wire rows_ready       = kernel_stored && (image_rows_stored > last_row_needed);
    wire buffer_half_free = (tile_col_origin != 7'd0) || !half_in_use[band_half];

    wire start_tile       = !tile_active && !all_tiles_issued && rows_ready && buffer_half_free;
    wire issue_step       = job_running && (tile_active || start_tile);  // a step goes out this cycle
    wire last_window_pos  = (window_pos == kernel_size + 5'd6);
    wire last_kernel_row  = (kernel_row == kernel_size - 5'd1);

    always @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            job_state <= STATE_RESET;
            done      <= 1'b0;
            latched_image_size_N <= 7'd0;  kernel_size  <= 5'd0;  scale_factor <= 8'd0;  shift_amount <= 5'd0;
            output_size <= 7'd0;  kernel_word_count <= 7'd0;  output_byte_count <= 12'd0;  output_word_count <= 10'd0;
            tile_row_origin <= 7'd0;  tile_col_origin <= 7'd0;  kernel_row <= 5'd0;  window_pos <= 5'd0;
            weight_index    <= 8'd0;  tile_active     <= 1'b0;  all_tiles_issued <= 1'b0;
            half_in_use <= 2'b00;  band_ready <= 2'b00;
            step_valid <= 1'b0;  step_image_row <= 7'd0;  step_image_col <= 7'd0;  step_uses_weight <= 1'b0;
            step_weight_index <= 8'd0;  step_first <= 1'b0;  step_last <= 1'b0;
        end else begin
            done <= 1'b0;                                               // done is a one-cycle pulse

            // ------------------------------------------------ 1 + 2. job state machine and settings
            case (job_state)
                STATE_RESET: job_state <= STATE_IDLE;
                STATE_IDLE:  if (start) begin                           // = job_accept
                                 job_state            <= STATE_RUN;
                                 latched_image_size_N <= cfg_image_size;
                                 kernel_size          <= cfg_kernel_size;
                                 scale_factor         <= cfg_scale;
                                 shift_amount         <= cfg_shift;
                                 output_size          <= next_output_size;
                                 kernel_word_count    <= (next_kernel_area[8:0] + 9'd3) >> 2;   // ceil(K*K/4)
                                 output_byte_count    <= next_output_bytes;
                                 output_word_count    <= (next_output_bytes + 12'd3) >> 2;      // ceil(bytes/4)
                                 // a new job starts with a clean scheduler and empty buffer halves
                                 tile_row_origin <= 7'd0;  tile_col_origin <= 7'd0;
                                 kernel_row      <= 5'd0;  window_pos      <= 5'd0;  weight_index <= 8'd0;
                                 tile_active     <= 1'b0;  all_tiles_issued <= 1'b0;
                                 half_in_use     <= 2'b00; band_ready       <= 2'b00;
                             end
                STATE_RUN:   if (all_words_sent) begin
                                 job_state <= STATE_DONE;
                                 done      <= 1'b1;
                             end
                STATE_DONE:  job_state <= STATE_IDLE;
            endcase

            // ------------------------------------------------ 3. window step output (registered)
            step_valid        <= issue_step;
            step_image_row    <= tile_row_origin + {2'd0, kernel_row};
            step_image_col    <= tile_col_origin + {2'd0, window_pos};
            step_uses_weight  <= (window_pos < kernel_size);
            step_weight_index <= weight_index;
            step_first        <= (kernel_row == 5'd0) && (window_pos == 5'd0);
            step_last         <= last_kernel_row && (window_pos == kernel_size - 5'd1);

            // ------------------------------------------------ 3. scheduler advance
            if (issue_step) begin
                if (start_tile) begin
                    tile_active <= 1'b1;
                    if (tile_col_origin == 7'd0)
                        half_in_use[band_half] <= 1'b1;                 // this band now owns its half
                end
                weight_index <= weight_index + ((window_pos < kernel_size) ? 8'd1 : 8'd0);
                if (last_window_pos) begin
                    window_pos <= 5'd0;
                    if (last_kernel_row) begin                          // tile finished
                        kernel_row   <= 5'd0;
                        weight_index <= 8'd0;
                        tile_active  <= 1'b0;
                        if (tile_col_origin + 7'd8 >= output_size) begin   // last tile of this band
                            tile_col_origin <= 7'd0;
                            tile_row_origin <= tile_row_origin + 7'd8;
                            if (tile_row_origin + 7'd8 >= output_size)
                                all_tiles_issued <= 1'b1;               // last band done
                        end else
                            tile_col_origin <= tile_col_origin + 7'd8;
                    end else
                        kernel_row <= kernel_row + 5'd1;
                end else
                    window_pos <= window_pos + 5'd1;
            end

            // ------------------------------------------------ 4. ping-pong bookkeeping
            // released: the half is free again and no longer holds a band to send
            if (band_released[0]) begin half_in_use[0] <= 1'b0; band_ready[0] <= 1'b0; end
            if (band_released[1]) begin half_in_use[1] <= 1'b0; band_ready[1] <= 1'b0; end
            // written: the half now holds a finished band (wins over a release in the same cycle)
            if (band_written[0]) band_ready[0] <= 1'b1;
            if (band_written[1]) band_ready[1] <= 1'b1;
        end
    end
endmodule

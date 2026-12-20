// =====================================================================================================
// ca_controller.v  --  the control unit of conv_accel
// -----------------------------------------------------------------------------------------------------
// PPA changes: C1 (per-kernel-row interlock), C2 (packed one-row last band), C3 (short last-column
// tiles) and TWO PIXEL CHAINS (two kernel rows in the array at once).  All are described below.
//
// The controller does four things:
//   1. Job state machine        STATE_RESET -> STATE_IDLE -> STATE_RUN -> STATE_DONE -> STATE_IDLE
//   2. Job settings             N, K, M, s copied on the accept edge + derived values computed once
//   3. Stream scheduler         one step per cycle for the Array Feeder (lane-0 timing), built from two
//                               stream slots (chain A, chain B)
//   4. Interlocks               rows / kernel stored, band half free, and the stream-gap rules
//
// Job state machine (a new job is accepted only while idle):
//   STATE_RESET --(first clock after reset)--> STATE_IDLE
//   STATE_IDLE  --(start = 1: job_accept)----> STATE_RUN     (settings latched on this edge)
//   STATE_RUN   --(all_words_sent)-----------> STATE_DONE    (done = 1 for this one cycle)
//   STATE_DONE  --(next clock)---------------> STATE_IDLE
//   ready = 1 only in STATE_IDLE, so ready stays 0 while rst_n is low (specification).
//
// STREAMS.  Tiles (R0, C0) are walked as before: C0 = 0, 8, 16 ... then R0 += 8.  Kernel row i of a tile
//   is one STREAM: positions v = 0 .. last_pos (K+7 normally, fewer in a C3 tile), one per cycle:
//          row = R0 + i,  col = C0 + v,  weight W[i][v] (index i*K + v) when v < K
//   A stream is put into a stream slot (slot 0 = chain A, slot 1 = chain B, alternating) and the slot
//   steps v by one every cycle until last_pos.  The step bus is built every cycle from both slots.
//   With one chain a kernel row had to wait until the previous one had sent all K+7 positions; with two
//   chains it starts P cycles after the previous one, P = even(max(K, ceil((K+7)/2))):
//        K   2-5  6-8  9  10  11  12  13  14  15  16
//        P    6    8  10  10  12  12  14  14  16  16
//   so a tile takes about K*P cycles instead of K*(K+7).
//
// RULES for issuing the next stream (gap = cycles since the previous stream was issued):
//   I1  gap >= P (P >= K): the previous stream's K weights are done; one weight lane, at most one
//       stream carries a weight in any cycle (the weight's chain bit picks the pixel in the PE).
//   I2  the stream's slot (chain) is free: its previous stream has sent its last position (2P >= K+7).
//   I4  the LAST stream of a tile starts >= 16 cycles after the previous tile's last stream: the last
//       MACs of two tiles are then >= 16 cycles apart, which the downward drain needs.
//   I7  gap = P (mod 4), or gap >= K+14 (the previous streams have finished all their reads).
//       Together with the bank map (y + 2*(y>>2)) & 3 this keeps every image bank at <= 2 reads per
//       cycle (exhaustive count over every N, K, tile shape and allowed gap).
//   rows (C1): image_rows_stored > min(R0 + i + 7, N - 1) (packed: R0 + i) and kernel_stored.
//   half (ping-pong): the first stream of a band needs its Shared Buffer half free,
//       band half = R0[3] (bands 0, 2, 4, ... -> half A; 1, 3, 5, ... -> half B).
//   All rules are ANDed; a stream that waits only delays itself and later streams, never a stream
//   already issued, so the systolic alignment is never broken.
//
// SHORT LAST-COLUMN TILES (C3): in the last tile of a band only c = ((no-1) mod 8) + 1 columns are real
//   outputs, so a stream of that tile needs positions 0 .. K+c-2 only (never fewer than 8):
//      last_pos = max(K - 1 + extra, 7),  extra = (no-1) mod 8 for a last-column tile, 7 otherwise.
//   A short stream reads in a subset of the cycles of a full one, so I7 still holds.
//
// PACKED LAST BAND (C2): when no mod 8 = 1 and no > 1, the last band is the single output row no-1.
//   It is computed by ONE tile: every lane reads image row R0 + i and lane r starts at column 8r, so
//   array row r produces output columns 8r .. 8r+7 of row no-1.  In a packed stream lanes r and r+4 read
//   one bank in the same cycle, so packed streams do not overlap other streams' reads:
//     * the first packed stream waits until no stream has been active for 7 cycles (quiet == 7)
//     * a later packed stream waits until the previous one has sent all K+7 positions (gap >= K+7)
//   Two neighbouring packed streams then read image rows y and y+1, always different banks.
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

    // ---------------- step for the Array Feeder (lane-0 timing, registered)
    output reg         a_valid,                 // chain A stream: valid, lane-0 row, column, packed
    output reg  [6:0]  a_row,
    output reg  [6:0]  a_col,
    output reg         a_packed,
    output reg         b_valid,                 // chain B stream
    output reg  [6:0]  b_row,
    output reg  [6:0]  b_col,
    output reg         b_packed,
    output reg         w_valid,                 // weight: valid, index i*K+v, first / last MAC, chain
    output reg  [7:0]  w_index,
    output reg         w_first,
    output reg         w_last,
    output reg         w_chain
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
    wire [4:0]  next_period       = (cfg_kernel_size <= 5'd5) ? 5'd6 :                  // K 2..5
                                    (cfg_kernel_size <= 5'd8) ? 5'd8 :                  // K 6..8
                                    cfg_kernel_size + {4'd0, cfg_kernel_size[0]};       // K 9..16: K made even

    reg  [4:0] period;               // P
    reg  [4:0] k_plus_14;            // K + 14: a gap this long means no read overlap (I7)
    reg  [4:0] k_plus_7;             // K + 7: length of a packed stream

    // =================================================================================================
    // 3. Stream scheduler state
    // =================================================================================================
    // next stream to issue
    reg  [6:0] tile_row_origin;      // R0 of the next stream (0, 8, 16, ...)
    reg  [6:0] tile_col_origin;      // C0 of the next stream (0, 8, 16, ...)
    reg  [4:0] kernel_row;           // i of the next stream, 0 .. K-1
    reg  [7:0] weight_base;          // i*K
    reg        all_tiles_issued;     // every stream of the job has been issued
    reg        next_chain;           // slot of the next stream (0 = A, 1 = B)
    reg  [1:0] half_in_use;          // Shared Buffer half A/B owned by a band not yet read out
    reg  [4:0] gap_cnt;              // cycles since the last stream was issued (saturates at 31)
    reg  [4:0] last_cnt;             // cycles since the last stream of a tile was issued (saturates)
    reg  [2:0] quiet;                // cycles without an active stream (saturates at 7)

    // stream slot 0 (chain A) and slot 1 (chain B)
    reg        s0_act,    s1_act;    // the slot holds a stream
    reg  [4:0] s0_v,      s1_v;      // position v of this cycle
    reg  [4:0] s0_lp,     s1_lp;     // last position of the stream
    reg  [6:0] s0_row,    s1_row;    // R0 + i
    reg  [6:0] s0_c0,     s1_c0;     // C0
    reg  [7:0] s0_wb,     s1_wb;     // i*K
    reg        s0_first,  s1_first;  // i = 0
    reg        s0_lastk,  s1_lastk;  // i = K-1
    reg        s0_packed, s1_packed; // C2 packed stream

    // =================================================================================================
    // 4. Interlocks and stream shape (all for the NEXT stream)
    // =================================================================================================
    // TIMING (v2): the shape of the NEXT stream depends only on the next-stream state (tile origins,
    // kernel_row) and the job settings, which change only on an issue or a job accept.  Two issues are
    // always >= P >= 6 cycles apart (packed: >= K+7 or 7 quiet cycles), so the shape is computed here
    // combinationally (c_*) and REGISTERED (n_*); n_valid blocks an issue in the one cycle right after a
    // change, while the registers catch up.  This takes the adders / compares out of the issue path.
    wire c_packed   = (output_size[2:0] == 3'd1) && (output_size != 7'd1)
                    && (tile_row_origin == output_size - 7'd1);
    wire c_last_col = (tile_col_origin + 7'd8 >= output_size) || c_packed;
    wire [7:0] c_row_need_raw = {1'b0, tile_row_origin} + {3'd0, kernel_row} + (c_packed ? 8'd0 : 8'd7);
    wire [6:0] c_last_row     = latched_image_size_N - 7'd1;
    wire [6:0] c_row_need     = (c_row_need_raw > {1'b0, c_last_row}) ? c_last_row : c_row_need_raw[6:0];
    wire [4:0] c_extra_pos    = (c_last_col && !c_packed) ? {2'd0, output_size[2:0] - 3'd1} : 5'd7;
    wire [4:0] c_end_pos      = kernel_size - 5'd1 + c_extra_pos;

    reg        n_valid;              // the n_* registers match the current next-stream state
    reg        packed_tile;          // C2: the next stream belongs to the packed one-row last band
    reg        last_col_tile;        // C3: ... to the last tile of its band
    reg  [6:0] row_need;             // C1: last image row the stream reads
    reg  [4:0] last_pos;             // C3: last window position of the stream
    reg        last_kernel_row;      // i = K-1
    reg        band_start;           // first stream of a band (i = 0, C0 = 0)
    reg        last_band;            // R0 + 8 >= output_size: this band is the last one
    reg  [6:0] row_base;             // R0 + i

    wire       row_ok           = kernel_stored && (image_rows_stored > row_need);
    // ping-pong: the first stream of a band needs its half free
    wire       band_half        = tile_row_origin[3];                  // 0 = half A, 1 = half B
    wire       buffer_half_free = !band_start || !half_in_use[band_half];

    // I2: the slot of the next stream is free (empty, or sending its last position this cycle)
    wire s0_free   = !s0_act || (s0_v == s0_lp);
    wire s1_free   = !s1_act || (s1_v == s1_lp);
    wire slot_free = next_chain ? s1_free : s0_free;

    // I4: drain spacing between tile ends
    wire i4_ok     = !last_kernel_row || (last_cnt >= 5'd16);

    // I1 + I7, or the packed rules (C2)
    wire gap_ok    = packed_tile ? ((kernel_row == 5'd0) ? (quiet == 3'd7) : (gap_cnt >= k_plus_7))
                                 : ((gap_cnt >= period) &&
                                    ((gap_cnt[1:0] == period[1:0]) || (gap_cnt >= k_plus_14)));

    wire issue      = job_running && !all_tiles_issued && n_valid && slot_free && row_ok && buffer_half_free
                    && i4_ok && gap_ok;                             // a new stream is issued
    wire start_tile = issue && (kernel_row == 5'd0);                // ... and it starts a tile
    wire issue_step = s0_act || s1_act || issue;                    // the array is being fed (monitor)

    always @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            n_valid <= 1'b0;  packed_tile <= 1'b0;  last_col_tile <= 1'b0;  row_need <= 7'd0;
            last_pos <= 5'd7;  last_kernel_row <= 1'b0;  band_start <= 1'b0;  last_band <= 1'b0;
            row_base <= 7'd0;
        end else begin
            n_valid         <= !(issue || (job_state == STATE_IDLE && start));
            packed_tile     <= c_packed;
            last_col_tile   <= c_last_col;
            row_need        <= c_row_need;
            last_pos        <= (c_end_pos < 5'd7) ? 5'd7 : c_end_pos;
            last_kernel_row <= (kernel_row == kernel_size - 5'd1);
            band_start      <= (kernel_row == 5'd0) && (tile_col_origin == 7'd0);
            last_band       <= (tile_row_origin + 7'd8 >= output_size);
            row_base        <= tile_row_origin + {2'd0, kernel_row};
        end
    end

    // step bus from the slots: weights of at most one slot (I1)
    wire wa = s0_act && (s0_v < kernel_size);
    wire wb = s1_act && (s1_v < kernel_size);

    always @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            job_state <= STATE_RESET;
            done      <= 1'b0;
            tile_row_origin <= 7'd0;  tile_col_origin <= 7'd0;  kernel_row <= 5'd0;  weight_base <= 8'd0;
            all_tiles_issued <= 1'b0;  next_chain <= 1'b0;  half_in_use <= 2'b00;  band_ready <= 2'b00;
            gap_cnt <= 5'd31;  last_cnt <= 5'd31;  quiet <= 3'd7;
            s0_act <= 1'b0;  s0_v <= 5'd0;  s0_lp <= 5'd0;  s0_row <= 7'd0;  s0_c0 <= 7'd0;  s0_wb <= 8'd0;
            s0_first <= 1'b0;  s0_lastk <= 1'b0;  s0_packed <= 1'b0;
            s1_act <= 1'b0;  s1_v <= 5'd0;  s1_lp <= 5'd0;  s1_row <= 7'd0;  s1_c0 <= 7'd0;  s1_wb <= 8'd0;
            s1_first <= 1'b0;  s1_lastk <= 1'b0;  s1_packed <= 1'b0;
            a_valid <= 1'b0;  a_row <= 7'd0;  a_col <= 7'd0;  a_packed <= 1'b0;
            b_valid <= 1'b0;  b_row <= 7'd0;  b_col <= 7'd0;  b_packed <= 1'b0;
            w_valid <= 1'b0;  w_index <= 8'd0;  w_first <= 1'b0;  w_last <= 1'b0;  w_chain <= 1'b0;
        end else begin
            done <= 1'b0;                                               // done is a one-cycle pulse

            // ------------------------------------------------ 1 + 2. job state machine and settings
            case (job_state)
                STATE_RESET: job_state <= STATE_IDLE;
                STATE_IDLE:  if (start) begin                           // = job_accept
                                 job_state            <= STATE_RUN;
                                 // a new job starts with a clean scheduler and empty buffer halves
                                 tile_row_origin <= 7'd0;  tile_col_origin <= 7'd0;
                                 kernel_row      <= 5'd0;  weight_base     <= 8'd0;
                                 all_tiles_issued <= 1'b0; next_chain      <= 1'b0;
                                 half_in_use     <= 2'b00; band_ready       <= 2'b00;
                                 gap_cnt <= 5'd31;  last_cnt <= 5'd31;  quiet <= 3'd7;
                             end
                STATE_RUN:   if (all_words_sent) begin
                                 job_state <= STATE_DONE;
                                 done      <= 1'b1;
                             end
                STATE_DONE:  job_state <= STATE_IDLE;
            endcase

            // ------------------------------------------------ 3. step bus (registered, from the slots)
            a_valid  <= s0_act;
            a_row    <= s0_row;
            a_col    <= s0_c0 + {2'd0, s0_v};
            a_packed <= s0_act && s0_packed;
            b_valid  <= s1_act;
            b_row    <= s1_row;
            b_col    <= s1_c0 + {2'd0, s1_v};
            b_packed <= s1_act && s1_packed;
            w_valid  <= wa || wb;
            w_chain  <= wb;
            w_index  <= wb ? (s1_wb + {3'd0, s1_v}) : (s0_wb + {3'd0, s0_v});
            w_first  <= wb ? (s1_first && (s1_v == 5'd0))
                           : (wa && s0_first && (s0_v == 5'd0));
            w_last   <= wb ? (s1_lastk && (s1_v == kernel_size - 5'd1))
                           : (wa && s0_lastk && (s0_v == kernel_size - 5'd1));

            // ------------------------------------------------ 3. stream slots advance
            if (s0_act) begin
                if (s0_v == s0_lp) s0_act <= 1'b0;
                else               s0_v   <= s0_v + 5'd1;
            end
            if (s1_act) begin
                if (s1_v == s1_lp) s1_act <= 1'b0;
                else               s1_v   <= s1_v + 5'd1;
            end

            // ------------------------------------------------ gap counters
            if (issue)                  gap_cnt <= 5'd1;
            else if (gap_cnt != 5'd31)  gap_cnt <= gap_cnt + 5'd1;
            if (issue && last_kernel_row) last_cnt <= 5'd1;
            else if (last_cnt != 5'd31)   last_cnt <= last_cnt + 5'd1;
            if (s0_act || s1_act)       quiet <= 3'd0;
            else if (quiet != 3'd7)     quiet <= quiet + 3'd1;

            // ------------------------------------------------ 3. issue: load the next stream into its slot
            if (issue) begin
                if (!next_chain) begin
                    s0_act <= 1'b1;  s0_v <= 5'd0;  s0_lp <= last_pos;
                    s0_row <= row_base;  s0_c0 <= tile_col_origin;
                    s0_wb  <= weight_base;
                    s0_first <= (kernel_row == 5'd0);  s0_lastk <= last_kernel_row;  s0_packed <= packed_tile;
                end else begin
                    s1_act <= 1'b1;  s1_v <= 5'd0;  s1_lp <= last_pos;
                    s1_row <= row_base;  s1_c0 <= tile_col_origin;
                    s1_wb  <= weight_base;
                    s1_first <= (kernel_row == 5'd0);  s1_lastk <= last_kernel_row;  s1_packed <= packed_tile;
                end
                next_chain <= !next_chain;
                if (band_start)
                    half_in_use[band_half] <= 1'b1;                     // this band now owns its half

                // advance to the next stream: i, then C0 += 8, then R0 += 8
                if (last_kernel_row) begin                              // tile finished
                    kernel_row  <= 5'd0;
                    weight_base <= 8'd0;
                    if (last_col_tile) begin                            // last tile of this band
                        tile_col_origin <= 7'd0;
                        tile_row_origin <= tile_row_origin + 7'd8;
                        if (last_band)
                            all_tiles_issued <= 1'b1;                   // last band done
                    end else
                        tile_col_origin <= tile_col_origin + 7'd8;
                end else begin
                    kernel_row  <= kernel_row + 5'd1;
                    weight_base <= weight_base + {3'd0, kernel_size};
                end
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

    // POWER (v5g): the job settings are written only at job_accept (= start in STATE_IDLE), so they sit
    // on their own gated clock (no hold muxes, no clock toggles while a job runs).
    wire clk_jcfg;
    ca_icg u_icg_jcfg (.clk(clk), .en(job_accept), .gclk(clk_jcfg));
    always @(posedge clk_jcfg or negedge rst_n) begin
        if (!rst_n) begin
            latched_image_size_N <= 7'd0;  kernel_size  <= 5'd0;  scale_factor <= 8'd0;  shift_amount <= 5'd0;
            output_size <= 7'd0;  kernel_word_count <= 7'd0;  output_byte_count <= 12'd0;  output_word_count <= 10'd0;
            period <= 5'd6;  k_plus_14 <= 5'd16;  k_plus_7 <= 5'd9;
        end else begin
            latched_image_size_N <= cfg_image_size;
            kernel_size          <= cfg_kernel_size;
            scale_factor         <= cfg_scale;
            shift_amount         <= cfg_shift;
            output_size          <= next_output_size;
            kernel_word_count    <= (next_kernel_area[8:0] + 9'd3) >> 2;   // ceil(K*K/4)
            output_byte_count    <= next_output_bytes;
            output_word_count    <= (next_output_bytes + 12'd3) >> 2;      // ceil(bytes/4)
            period               <= next_period;
            k_plus_14            <= cfg_kernel_size + 5'd14;
            k_plus_7             <= cfg_kernel_size + 5'd7;
        end
    end

    // ================================================================ simulation-only checks
    // synopsys translate_off
    always @(posedge clk) begin
        if (rst_n && wa && wb)
            $display("ca_controller ERROR: two streams carry a weight in one cycle (t=%0t)", $time);
        if (rst_n && issue && !packed_tile && gap_cnt < period)
            $display("ca_controller ERROR: I1 stream gap %0d < P %0d (t=%0t)", gap_cnt, period, $time);
    end
    // synopsys translate_on
endmodule

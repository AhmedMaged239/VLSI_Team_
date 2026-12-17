// =====================================================================================================
// ca_controller.v  --  control unit, overlapped version: TWO-CHAIN STREAM SCHEDULER + OVERLAPPED JOBS
//                                                     + PACKED ROW / COLUMN TILES
// -----------------------------------------------------------------------------------------------------
// 1. Jobs: two configuration slots, selected by 1-bit tags.
//      in_tag    = job whose words the input side takes (the newest accepted job)
//      sched_tag = job whose streams the scheduler issues
//      out_tag   = job the output side streams out
//    ready = boot && slot ~in_tag is free && input side idle  (job n+1 is accepted while job n computes).
//
// 2. Tile modes.  The outputs are cut into 8x8 tiles (R0, C0), band by band (a band = 8 output rows).
//    The last band and the last tile column may be only partly filled:
//      normal : PE(r,c) computes O[R0+r][C0+c].     stream i: lane r reads row R0+i+r, columns C0+v
//      pk     : (packed row) No mod 8 = 1, so the last band is ONE output row (R0 = No-1).  One tile
//               computes the whole row: PE(r,c) computes O[R0][8r+c].   stream i: lane r reads row R0+i,
//               columns 8r+v.  Used for every K.
//      cm     : (column tile) No mod 8 = 1, so the last tile column is ONE output column (CL = No-1).
//               If the plan (section 5) chooses it, that one column is computed for ALL bands by one
//               TRANSPOSED tile: PE(r,q) computes O[8r+q][CL].   stream j: lane r reads column CL+j, rows
//               8r+v, and the weights of stream j are the kernel COLUMN j (W[0..K-1][j]).
//               The cm tile runs at the end of band 0 (after its normal tiles), when the whole image is
//               stored; the later bands skip their last tile.  The results wait in the job's column store
//               in AUX_OUT (words 256 + 16*tag ..) until the output side reaches each row.
//               The cm tile is used ONLY when exactly one column is left over (No mod 8 = 1); there is a
//               single column store per job and no cm support for 2..7 leftover columns.
//      short  : (C3) the last tile of a band with c = No mod 8 = 1..7 valid columns, not packed, K >= 4,
//               when the job does not use the cm tile (always for c = 2..7; for c = 1 when the plan did
//               not choose cm).  Output column q needs pixels v = q .. q+K-1 only, so a stream stops after
//               L = max(8, K+c-1) positions instead of K+7 (pixels that would only reach unused columns are
//               not sent), and its chain is free earlier: the streams of the tile are spaced P' (sp_of)
//               instead of P.  The unused columns compute garbage, masked by the output stage.
//
// 3. Kernel-row STREAMS.  One stream = K+7 window positions v = 0 .. K+6 (short tile: L positions);
//    positions v < K carry a weight.
//    Streams alternate between pixel chain A (stream slot 0) and chain B (stream slot 1).  A stream starts
//    (issue) when all of these hold:
//      chain  the stream slot of its chain is free (or in its last position)
//      gap    cycles since the previous stream start (saturates at 31):
//               first stream of a job, or of a tile in another mode : >= K+14 (all earlier reads finished)
//               cm tile                                             : = S, or >= K+14
//                                     (S = 14 for K <= 5, 15 for K 6..9, 21 for K 10..13, 22 for K 14..16)
//               short tile                                          : >= P' and (= P' mod 4, or >= K+14)
//                                     (P' = K, except K=4: 4 (c<=5) / 6;  K=5: 5 (c<=4) / 6;  K=6: 6;
//                                      K+1 for K=7 c=7, K=9 c>=5, K=11 c=7)
//               K = 3                                               : 6 (kernel row 1) / 5 (rows 0, 2), or >= 11
//               other K                                             : >= P and (= P mod 4, or >= K+14)
//             with P = roundup_even(max(K, ceil((K+7)/2))).  These are the gaps that keep every image bank
//             at <= 2 reads per cycle (checked exhaustively; ca_loader reports a violation in simulation)
//      rows   kernel stored and the image rows this stream reads are stored
//      half   last stream of a band's first tile: the band's AUX_OUT half is free (the tile's results are
//             written only after this stream, so its earlier streams need not wait)
//      drain  last stream of a tile: >= 16 cycles after the previous tile's last stream (the array drains
//             one tile at a time, ca_array.v)
//    Streams of two jobs, or of two modes, never overlap (gap >= K+14), so K, tag and mode are single
//    registers (stream_kernel_size, stream_tag, stream_packed_row, stream_column_tile) and not per slot;
//    step_* is the same, aligned with the registered step bus.
//
// 4. row_floor: the older job still reads rows >= min(row base of its active streams, band origin of its
//    next stream; 0 for a cm tile).  The input side may write rows below the minimum of that over the last
//    16..32 cycles (the loader still reads up to 7 cycles after a step).
//
// 5. Column plan (cm tile or short tiles), only for c = No mod 8 = 1, in two steps.
//    B = ceil(No/8) bands, Ts = cycles of one short tile (16 for K <= 3, else K*P').
//    a) 2 cycles after accept: short tiles cost B*Ts cycles, the cm tile costs K*S cycles.
//       uses_column_tile = 1 when c = 1, B >= 2 and the cm tile is shorter; else 0.
//       The job is not scheduled before its kernel is stored, so the flag is final before its first stream.
//    b) When band 0 reaches its last tile column (the last stream of the tile before it is issued): cm
//       needs the WHOLE image (unlike the other tiles, which start on their first rows).  If the image is
//       not completely stored yet, uses_column_tile is cleared and the job continues with short tiles, so
//       cm never makes the array wait for input.  The output stage and output side use the flag only after
//       this point (band 0's last tile is written and read later), so they always see the final value.
// =====================================================================================================
module ca_controller (
    input  wire        clk,
    input  wire        rst_n,
    input  wire [6:0]  cfg_image_size,
    input  wire [4:0]  cfg_kernel_size,
    input  wire [7:0]  cfg_scale,
    input  wire [4:0]  cfg_shift,
    input  wire        start,
    output wire        ready,
    output reg         done,
    // job bookkeeping (per-slot settings packed: slot 0 low bits, slot 1 high bits)
    output wire        job_accept,
    output reg         in_tag, //the slot (0/1) of the newest job, the one being read in.
    output reg         out_tag, //the slot of the job being sent out. Read by the output side to know the tag of the kernel to be written in the AUX_KERNEL
    output wire        out_job_running, //the output job's slot holds a job.
    output wire [13:0] slot_image_size,        // N, 7 bits per slot
    output wire [15:0] slot_scale,             // M, 8 bits per slot
    output wire [9:0]  slot_shift,             // s, 5 bits per slot
    output wire [13:0] slot_output_size,       // No = N-K+1, 7 bits per slot
    output wire [1:0]  slot_uses_column_tile,  // 1 bit per slot: column No-1 computed by a cm tile
    output wire [19:0] slot_output_words,      // ceil(No*No/4) output words, 10 bits per slot
    output reg  [6:0]  input_kernel_words,     // ceil(K*K/4) of the input job
    // status
    input  wire        input_side_idle,
    input  wire        kernel_stored,
    input  wire [6:0]  image_rows_stored,
    output reg  [6:0]  row_floor,
    input  wire [1:0]  band_written,
    input  wire [1:0]  band_released,
    output reg  [1:0]  band_ready,
    input  wire        all_words_sent,
    // step bus to the loader (registered): stream A, stream B, weight; step_* = job / mode of the step
    output reg         step_tag, step_packed_row, step_column_tile, // job slot (0/1), packed-row (pk), column-tile (cm)
    output reg         a_valid,
    output reg  [6:0]  a_row, a_col,
    output reg         b_valid,
    output reg  [6:0]  b_row, b_col,
    output reg         w_valid, w_first, w_last, w_chain,
    output reg  [7:0]  w_idx                   // kernel index of the weight (row-major: u*K + j)
);
    // =================================================================================================
    // 1. configuration slots
    // =================================================================================================
    // two copies of each setting
    reg  [6:0] slot_image_size_q    [0:1];
    reg  [4:0] slot_kernel_size_q   [0:1];
    reg  [7:0] slot_scale_q         [0:1];
    reg  [4:0] slot_shift_q         [0:1];
    reg  [6:0] slot_output_size_q   [0:1];     // No = N - K + 1 (output width/height per slot)
    reg        slot_column_tile_q   [0:1];     // 1 = use transposed cm tile for last cols (else normal/C3)
    reg  [9:0] slot_output_words_q  [0:1];     // ceil(No*No / 4) total 32-bit output words per slot
    // Join the two copies into the output buses (slot 1 on the left, so it ends up in the high bits).
    assign slot_output_words     = {slot_output_words_q[1], slot_output_words_q[0]};
    assign slot_image_size       = {slot_image_size_q[1],   slot_image_size_q[0]};
    assign slot_scale            = {slot_scale_q[1],        slot_scale_q[0]};
    assign slot_shift            = {slot_shift_q[1],        slot_shift_q[0]};
    assign slot_output_size      = {slot_output_size_q[1],  slot_output_size_q[0]};
    assign slot_uses_column_tile = {slot_column_tile_q[1],  slot_column_tile_q[0]};

    wire [6:0]  new_output_size  = cfg_image_size - {2'd0, cfg_kernel_size} + 7'd1; //N-K+1
    wire [9:0]  new_kernel_area  = cfg_kernel_size * cfg_kernel_size; //K*K
    wire [9:0]  new_kernel_area_plus3 = new_kernel_area + 10'd3;           // for ceil(K*K/4)
    wire [11:0] new_output_pixels = new_output_size * new_output_size;//No*No

    // function that computes the minimum safe cycle gap
    // used for two chaining so guarntee safe spacing between the two jobs so that the second job start
    // after the first job start at least P cycles.
    // P = roundup_even(max(K, ceil((K+7)/2))):  K 2..5 -> 6, 6..8 -> 8, 9..10 -> 10, ... 15..16 -> 16
    function [4:0] p_of;
        input [4:0] k;
        begin
            if (k <= 5'd5)      p_of = 5'd6;
            else if (k <= 5'd8) p_of = 5'd8;
            else                p_of = k + {4'd0, k[0]};
        end
    endfunction
    // S = spacing of the streams of a cm tile (the closest that keeps <= 2 reads per image bank)
    function [4:0] s_of;
        input [4:0] k;
        begin
            if (k <= 5'd5)       s_of = 5'd14;
            else if (k <= 5'd9)  s_of = 5'd15;
            else if (k <= 5'd13) s_of = 5'd21;
            else                 s_of = 5'd22;
        end
    endfunction
    // P' = spacing of the streams of a short tile (C3), c valid columns: the closest that keeps <= 2 reads
    // per image bank, also next to normal tiles (checked exhaustively); never below K or (L+1)/2
    function [4:0] sp_of;
        input [4:0] k;
        input [2:0] c;
        begin
            if (k == 5'd4)                                  sp_of = (c <= 3'd5) ? 5'd4 : 5'd6;
            else if (k == 5'd5)                             sp_of = (c <= 3'd4) ? 5'd5 : 5'd6;
            else if ((k == 5'd7  && c == 3'd7) || (k == 5'd9 && c >= 3'd5) ||
                     (k == 5'd11 && c == 3'd7))              sp_of = k + 5'd1;
            else                                            sp_of = k;
        end
    endfunction

    // =================================================================================================
    // 2. job bookkeeping
    // =================================================================================================
    reg        boot;
    reg  [1:0] slot_valid;          // slot holds a job that has not left the chip
    reg  [1:0] slot_pending;        // slot's job still has streams to issue
    reg        sched_tag;
    wire       accept_tag = ~in_tag;                     // a new job goes to the other slot
    assign ready           = boot && !slot_valid[accept_tag] && input_side_idle;
    assign job_accept      = ready && start;
    assign out_job_running = slot_valid[out_tag];

    // settings of the scheduled job
    wire [6:0] sched_image_size  = slot_image_size_q[sched_tag];
    wire [4:0] sched_kernel_size = slot_kernel_size_q[sched_tag];
    wire [6:0] sched_output_size = slot_output_size_q[sched_tag];
    wire       sched_column_job  = slot_column_tile_q[sched_tag];
    wire [2:0] sched_last_cols   = sched_output_size[2:0];             // valid columns of the last tile
    wire [4:0] sched_p           = p_of(sched_kernel_size);
    wire [4:0] sched_s           = s_of(sched_kernel_size);
    wire [4:0] sched_short_p     = sp_of(sched_kernel_size, sched_last_cols);

    // =================================================================================================
    // 5a. column plan of the job just accepted (slot in_tag), 2 pipeline stages (5b: see the issue block)
    // =================================================================================================
    wire [4:0]  plan_in_kernel_size = slot_kernel_size_q[in_tag];
    wire [6:0]  plan_in_output_size = slot_output_size_q[in_tag];
    wire [2:0]  plan_in_last_cols   = plan_in_output_size[2:0];
    wire [9:0]  plan_in_short_cost  = plan_in_kernel_size * sp_of(plan_in_kernel_size, plan_in_last_cols);
    reg         plan_stage1, plan_stage2, plan_tag;
    reg  [8:0]  plan_short_tile_cycles;  // cycles of one short (last-column) tile
    reg  [4:0]  plan_kernel_size;
    reg  [3:0]  plan_bands;              // ceil(No/8)
    reg  [4:0]  plan_cm_spacing;         // S
    reg         plan_one_column;         // No mod 8 = 1
    wire [12:0] plan_short_total = plan_bands * plan_short_tile_cycles;   // last tile column, short tiles
    wire [9:0]  plan_cm_total    = plan_kernel_size * plan_cm_spacing;    // one cm tile (K streams)
    wire        plan_use_cm      = plan_one_column && (plan_bands >= 4'd2)
                                   && ({3'd0, plan_cm_total} < plan_short_total);

    // =================================================================================================
    // 3. stream scheduler
    // =================================================================================================
    reg  [6:0] next_r0, next_c0;      // next stream: tile origin (R0, C0)
    reg  [4:0] next_i;                // next stream: kernel row (cm: kernel column)
    reg        next_chain;            // stream slot of the next stream (0 = A, 1 = B)
    reg  [4:0] gap_cnt;               // cycles since the last stream start (saturating)
    reg  [4:0] last_cnt;              // cycles since the last "last kernel row" stream start (saturating)
    reg        first_of_job;          // the next stream is the first of its job
    reg        sched_half;            // AUX_OUT band half of the band being scheduled
    reg  [1:0] half_in_use;           // half h is claimed by a band (released when the output side read it)

    // job and mode of the streams in the slots
    reg  [4:0] stream_kernel_size;
    reg        stream_tag, stream_packed_row, stream_column_tile;
    // stream slots: [0] = chain A, [1] = chain B
    reg        stream_active    [0:1];
    reg  [4:0] stream_pos       [0:1];    // window position v
    reg  [4:0] stream_pos_end   [0:1];    // last position: K+6, or L-1 in a short tile
    reg  [6:0] stream_row       [0:1];    // R0 + i (lane 0);  cm: j (kernel column)
    reg  [6:0] stream_c0        [0:1];    // C0;  cm: CL
    reg        stream_first_row [0:1];    // i == 0
    reg        stream_last_row  [0:1];    // i == K-1

    // ---- tile walk: mode of the next tile, last tile of the band, last band of the job
    wire next_is_packed_row  = (sched_output_size[2:0] == 3'd1) && (next_r0[6:3] == sched_output_size[6:3]);
    wire next_is_column_tile = sched_column_job && (next_r0 == 7'd0)
                               && (next_c0[6:3] == sched_output_size[6:3]);        // band 0, C0 = CL
    wire [7:0] c0_after = {1'b0, next_c0} + 8'd8;
    // last tile of the band:  pk band / cm tile: the only (resp. last) tile;  later bands of a cm job: the
    // tile before CL;  otherwise the tile at the last tile column
    wire band_last_tile = next_is_packed_row || next_is_column_tile ||
                          ((sched_column_job && (next_r0 != 7'd0)) ? (c0_after[6:3] == sched_output_size[6:3])
                                                                   : (c0_after >= {1'b0, sched_output_size}));
    wire job_last_band  = ({1'b0, next_r0} + 8'd8 >= {1'b0, sched_output_size});
    // C3: last tile of the band with c = 1..7 valid columns (not packed, job without cm, K >= 4)
    wire next_is_short  = !sched_column_job && !next_is_packed_row && (sched_last_cols != 3'd0)
                          && (sched_kernel_size >= 5'd4) && (c0_after >= {1'b0, sched_output_size});
    wire [4:0] short_last_pos = sched_kernel_size + {2'd0, sched_last_cols} - 5'd2;   // L-1 = K+c-2
    wire [4:0] next_pos_end   = next_is_short ? ((short_last_pos < 5'd7) ? 5'd7 : short_last_pos)
                                              : (sched_kernel_size + 5'd6);
    // 5b: band 0 moves on to its last tile column now; cm only if the whole image is already stored
    wire to_column_tile   = sched_column_job && (next_r0 == 7'd0) && !next_is_column_tile
                            && (c0_after[6:3] == sched_output_size[6:3]);
    wire image_complete   = (sched_tag != in_tag) || (image_rows_stored >= sched_image_size);
    wire last_row_of_tile = (next_i == sched_kernel_size - 5'd1);

    // ---- issue conditions
    wire [6:0] last_image_row = sched_image_size - 7'd1;
    wire [7:0] row_need_raw   = {1'b0, next_r0} + {3'd0, next_i} + 8'd7;        // row read by lane 7 = highest row
    wire [6:0] row_need       = (next_is_column_tile || (row_need_raw > {1'b0, last_image_row}))
                                ? last_image_row : row_need_raw[6:0];
    wire rows_ok    = (sched_tag != in_tag) || (kernel_stored && (image_rows_stored > row_need));
    wire half_claim = last_row_of_tile && (next_c0 == 7'd0);                  // this stream completes results
    wire half_ok    = !(half_claim && half_in_use[sched_half]);
    wire drain_ok   = !(last_row_of_tile && (last_cnt < 5'd16));

    wire mode_new  = (next_is_packed_row != stream_packed_row) || (next_is_column_tile != stream_column_tile);
    wire gap_far   = ({1'b0, gap_cnt} >= {1'b0, stream_kernel_size} + 6'd14);  // previous stream: reads done
    wire gap_k3    = (gap_cnt == ((next_i == 5'd1) ? 5'd6 : 5'd5)) || (gap_cnt >= 5'd11);
    wire gap_p     = (gap_cnt >= sched_p) && ((gap_cnt[1:0] == sched_p[1:0]) || gap_far);
    wire gap_short = (gap_cnt >= sched_short_p) && ((gap_cnt[1:0] == sched_short_p[1:0]) || gap_far);
    wire gap_ok    = (first_of_job || mode_new)  ? gap_far
                   : next_is_column_tile         ? ((gap_cnt == sched_s) || gap_far)
                   : next_is_short               ? gap_short
                   : (sched_kernel_size == 5'd3) ? gap_k3
                                                 : gap_p;
    wire chain_free = !stream_active[next_chain] || (stream_pos[next_chain] == stream_pos_end[next_chain]);
    wire issue      = slot_pending[sched_tag] && chain_free && rows_ok && half_ok && drain_ok && gap_ok;

    // ---- weight field from the stream slot with v < K (at most one: every gap is >= K)
    wire weight_from_a = stream_active[0] && (stream_pos[0] < stream_kernel_size);
    wire weight_from_b = stream_active[1] && (stream_pos[1] < stream_kernel_size);
    wire weight_slot   = weight_from_b;
    wire [4:0] weight_pos = stream_pos[weight_slot];
    // kernel index of the weight.  Normal and pk tiles read the kernel in order (+1).  A cm tile reads it
    // column by column: stream j uses W[u][j] = u*K + j, so the index steps by K and, after the last weight
    // of a stream, restarts at the next column j + 1.
    reg  [7:0] weight_index;          // index of the next weight
    reg  [4:0] weight_kernel_col;     // cm: kernel column of the current stream
    wire       weight_any  = weight_from_a || weight_from_b;
    wire       weight_last_of_stream = weight_any && (weight_pos == stream_kernel_size - 5'd1);

    // =================================================================================================
    // 4. row floor
    // =================================================================================================
    wire       older_tag   = ~in_tag;
    wire       streams_old = (stream_tag == older_tag);
    wire [6:0] floor_a = (stream_active[0] && streams_old) ? (stream_column_tile ? 7'd0 : stream_row[0]) : 7'd127;
    wire [6:0] floor_b = (stream_active[1] && streams_old) ? (stream_column_tile ? 7'd0 : stream_row[1]) : 7'd127;
    // future streams of the older job: the next tile of the band restarts at kernel row 0, so the band
    // origin next_r0 (not next_r0 + next_i) is the lowest row it will still read (a cm tile is in band 0)
    wire [6:0] floor_next = (slot_pending[older_tag] && sched_tag == older_tag) ? next_r0 : 7'd127;
    wire [6:0] floor_ab   = (floor_a < floor_b) ? floor_a : floor_b;
    wire [6:0] floor_live = (floor_ab < floor_next) ? floor_ab : floor_next;
    reg  [3:0] floor_epoch_cnt;
    reg  [6:0] floor_min_this_epoch, floor_min_last_epoch;
    wire [6:0] floor_min_this_live = (floor_live < floor_min_this_epoch) ? floor_live : floor_min_this_epoch;
    wire [6:0] floor_min_all       = (floor_min_this_live < floor_min_last_epoch) ? floor_min_this_live
                                                                                  : floor_min_last_epoch;

    integer t;
    always @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            boot <= 1'b0; done <= 1'b0;
            in_tag <= 1'b1; out_tag <= 1'b0; sched_tag <= 1'b0;
            slot_valid <= 2'b00; slot_pending <= 2'b00; input_kernel_words <= 7'd0;
            plan_stage1 <= 1'b0; plan_stage2 <= 1'b0; plan_tag <= 1'b0; plan_short_tile_cycles <= 9'd0;
            plan_kernel_size <= 5'd0; plan_bands <= 4'd0; plan_cm_spacing <= 5'd0; plan_one_column <= 1'b0;
            for (t = 0; t < 2; t = t + 1) begin
                slot_image_size_q[t] <= 7'd0; slot_kernel_size_q[t] <= 5'd0; slot_scale_q[t] <= 8'd0;
                slot_shift_q[t] <= 5'd0; slot_output_size_q[t] <= 7'd0; slot_column_tile_q[t] <= 1'b0;
                slot_output_words_q[t] <= 10'd0;
                stream_active[t] <= 1'b0; stream_pos[t] <= 5'd0; stream_pos_end[t] <= 5'd0;
                stream_row[t] <= 7'd0; stream_c0[t] <= 7'd0;
                stream_first_row[t] <= 1'b0; stream_last_row[t] <= 1'b0;
            end
            stream_kernel_size <= 5'd0; stream_tag <= 1'b0; stream_packed_row <= 1'b0; stream_column_tile <= 1'b0;
            step_tag <= 1'b0; step_packed_row <= 1'b0; step_column_tile <= 1'b0;
            next_r0 <= 7'd0; next_c0 <= 7'd0; next_i <= 5'd0; next_chain <= 1'b0;
            gap_cnt <= 5'd31; last_cnt <= 5'd31; first_of_job <= 1'b1;
            sched_half <= 1'b0; half_in_use <= 2'b00; band_ready <= 2'b00;
            a_valid <= 1'b0; a_row <= 7'd0; a_col <= 7'd0;
            b_valid <= 1'b0; b_row <= 7'd0; b_col <= 7'd0;
            w_valid <= 1'b0; w_first <= 1'b0; w_last <= 1'b0; w_chain <= 1'b0; w_idx <= 8'd0;
            weight_index <= 8'd0; weight_kernel_col <= 5'd0;
            floor_epoch_cnt <= 4'd0; floor_min_this_epoch <= 7'd127; floor_min_last_epoch <= 7'd127;
            row_floor <= 7'd127;
        end else begin
            boot <= 1'b1;

            // ------------------------------------------------ accept
            if (job_accept) begin
                slot_image_size_q[accept_tag]   <= cfg_image_size;
                slot_kernel_size_q[accept_tag]  <= cfg_kernel_size;
                slot_scale_q[accept_tag]        <= cfg_scale;
                slot_shift_q[accept_tag]        <= cfg_shift;
                slot_output_size_q[accept_tag]  <= new_output_size;
                slot_column_tile_q[accept_tag]  <= 1'b0;                          // decided by the plan
                slot_output_words_q[accept_tag] <= (new_output_pixels + 12'd3) >> 2;   // ceil(No*No/4)
                input_kernel_words              <= new_kernel_area_plus3[8:2];        // ceil(K*K/4)
                slot_valid[accept_tag]          <= 1'b1;
                slot_pending[accept_tag]        <= 1'b1;
                in_tag                          <= accept_tag;
            end

            // ------------------------------------------------ column plan (section 5a)
            plan_stage1 <= job_accept;
            plan_stage2 <= plan_stage1;
            if (plan_stage1) begin                         // in_tag is the job just accepted
                plan_tag               <= in_tag;
                plan_short_tile_cycles <= (plan_in_kernel_size <= 5'd3) ? 9'd16 : plan_in_short_cost[8:0];
                plan_kernel_size       <= plan_in_kernel_size;
                plan_bands             <= {1'b0, plan_in_output_size[6:3]} + {3'd0, (plan_in_last_cols != 3'd0)};
                plan_cm_spacing        <= s_of(plan_in_kernel_size);
                plan_one_column        <= (plan_in_last_cols == 3'd1);
            end
            if (plan_stage2) slot_column_tile_q[plan_tag] <= plan_use_cm;

            // ------------------------------------------------ done
            done <= all_words_sent;
            if (all_words_sent) begin
                slot_valid[out_tag] <= 1'b0;
                out_tag             <= ~out_tag;
            end

            // ------------------------------------------------ step bus (registered from the stream slots)
            // cm: the stream walks DOWN column CL + j, so v counts rows and stream_row (= j) selects the column
            step_tag         <= stream_tag;
            step_packed_row  <= stream_packed_row;
            step_column_tile <= stream_column_tile;
            a_valid <= stream_active[0];
            a_row   <= stream_column_tile ? {2'd0, stream_pos[0]} : stream_row[0];
            a_col   <= stream_c0[0] + (stream_column_tile ? stream_row[0] : {2'd0, stream_pos[0]});
            b_valid <= stream_active[1];
            b_row   <= stream_column_tile ? {2'd0, stream_pos[1]} : stream_row[1];
            b_col   <= stream_c0[1] + (stream_column_tile ? stream_row[1] : {2'd0, stream_pos[1]});
            w_valid <= weight_any;
            w_chain <= weight_slot;
            w_first <= weight_any && stream_first_row[weight_slot] && (weight_pos == 5'd0);
            w_last  <= weight_last_of_stream && stream_last_row[weight_slot];
            w_idx   <= weight_index;
            if (weight_any) begin
                if (weight_last_of_stream && stream_last_row[weight_slot]) begin   // tile done: next at W[0][0]
                    weight_index <= 8'd0; weight_kernel_col <= 5'd0;
                end else if (!stream_column_tile)
                    weight_index <= weight_index + 8'd1;
                else if (weight_last_of_stream) begin      // cm: next stream = next kernel column
                    weight_index <= {3'd0, weight_kernel_col} + 8'd1; weight_kernel_col <= weight_kernel_col + 5'd1;
                end else
                    weight_index <= weight_index + {3'd0, stream_kernel_size};
            end

            // ------------------------------------------------ stream slot advance (one position per cycle)
            for (t = 0; t < 2; t = t + 1) begin
                if (stream_active[t]) begin
                    if (stream_pos[t] == stream_pos_end[t]) stream_active[t] <= 1'b0;
                    stream_pos[t] <= stream_pos[t] + 5'd1;
                end
            end

            // ------------------------------------------------ gap counters
            if (gap_cnt != 5'd31)  gap_cnt  <= gap_cnt + 5'd1;
            if (last_cnt != 5'd31) last_cnt <= last_cnt + 5'd1;

            // ------------------------------------------------ issue a stream
            if (issue) begin
                stream_active[next_chain]    <= 1'b1;
                stream_pos[next_chain]       <= 5'd0;
                stream_pos_end[next_chain]   <= next_pos_end;
                stream_row[next_chain]       <= next_r0 + {2'd0, next_i};
                stream_c0[next_chain]        <= next_c0;
                stream_first_row[next_chain] <= (next_i == 5'd0);
                stream_last_row[next_chain]  <= last_row_of_tile;
                stream_kernel_size <= sched_kernel_size;
                stream_tag         <= sched_tag;
                stream_packed_row  <= next_is_packed_row;
                stream_column_tile <= next_is_column_tile;
                next_chain   <= ~next_chain;
                gap_cnt      <= 5'd1;
                first_of_job <= 1'b0;
                if (last_row_of_tile) last_cnt <= 5'd1;
                if (half_claim) half_in_use[sched_half] <= 1'b1;
                // advance (next_i, next_c0, next_r0)
                if (last_row_of_tile) begin
                    next_i <= 5'd0;
                    if (band_last_tile) begin
                        next_c0    <= 7'd0;
                        sched_half <= ~sched_half;
                        if (job_last_band) begin
                            next_r0                 <= 7'd0;
                            slot_pending[sched_tag] <= 1'b0;
                            sched_tag               <= ~sched_tag;
                            first_of_job            <= 1'b1;
                        end else
                            next_r0 <= next_r0 + 7'd8;
                    end else begin
                        next_c0 <= c0_after[6:0];
                        if (to_column_tile && !image_complete)
                            slot_column_tile_q[sched_tag] <= 1'b0;   // 5b: image not complete -> short tiles
                    end
                end else
                    next_i <= next_i + 5'd1;
            end

            // ------------------------------------------------ band-half (ping-pong) bookkeeping
            if (band_released[0]) begin half_in_use[0] <= 1'b0; band_ready[0] <= 1'b0; end
            if (band_released[1]) begin half_in_use[1] <= 1'b0; band_ready[1] <= 1'b0; end
            if (band_written[0]) band_ready[0] <= 1'b1;
            if (band_written[1]) band_ready[1] <= 1'b1;

            // ------------------------------------------------ row floor (min over the last 16..32 cycles)
            floor_epoch_cnt <= floor_epoch_cnt + 4'd1;
            if (floor_epoch_cnt == 4'd15) begin
                floor_min_last_epoch <= floor_min_this_live;
                floor_min_this_epoch <= floor_live;
            end else
                floor_min_this_epoch <= floor_min_this_live;
            row_floor <= floor_min_all;
        end
    end

    // ================================================================ simulation-only checks
    // synopsys translate_off
    always @(posedge clk) begin
        if (rst_n && weight_from_a && weight_from_b)
            $display("ca_controller ERROR: two weights in one cycle (t=%0t)", $time);
        if (rst_n && issue && (stream_tag != sched_tag || mode_new) && (stream_active[0] || stream_active[1]))
            $display("ca_controller ERROR: streams of two jobs or modes overlap (t=%0t)", $time);
    end
    // synopsys translate_on
endmodule

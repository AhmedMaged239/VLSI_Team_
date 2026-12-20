// =====================================================================================================
// ca_input_side.v  --  input stream (valid/ready, 4 pixels per word) -> SRAM writes
// -----------------------------------------------------------------------------------------------------
// TIMING OF ONE IMAGE WORD: from calculation to the SRAM array
//   A word is calculated in the cycle it is on in_data, stored in the queue at the next rising edge,
//   sampled by the SRAM at the rising edge after that, and written into the array at the falling edge
//   that follows: 1.5 cycles from transfer to memory.  It repeats every cycle, so one word per cycle
//   goes in.  Cycle t = rising edge E(t) to E(t+1).  The testbench changes inputs on falling edges;
//   the SRAM registers its inputs on the rising edge and writes the array on the next falling edge.
//
//   When                  | What happens                                             | Word
//   ----------------------+----------------------------------------------------------+-----------------
//   middle of cycle t     | testbench puts A on in_data, in_valid = 1                | A
//   (falling edge)        |                                                          |
//   rest of cycle t       | comb: byte walk (B4) calculates flush0/1(A) and next_*;  | A calculated
//                         | from the queue registers: iss, qclear -> in_ready = 1,   |
//                         | xfer = 1                                                 |
//   edge E(t+1)           | seq: q0/q1 <= flush(A), assemblyReg/Row/Col <= next_*;   | A in the queue
//                         | testbench sees in_valid && in_ready: A is transferred    |
//   just after E(t+1)     | comb from the new q0/q1: iss0/iss1 (with this cycle's    | A on SRAM pins
//                         | p0_busy), then the drivers (B3) put A's we/addr/data/    |
//                         | wmask on IMG port 0                                      |
//   middle of cycle t+1   | testbench puts B on in_data; byte walk calculates        | B calculated
//                         | flush(B)                                                 |
//   edge E(t+2)           | SRAM samples A's write (port 0 inputs registered inside  | A sampled,
//                         | the macro); same edge: q0/q1 <= flush(B) (xfer);         | B in the queue
//                         | if A is a RowEnd entry, rows_done + 1                    |
//   falling edge, t+2     | A is written into the SRAM array                         | A in memory
//   just after E(t+2)     | B's write signals are on the pins                        | B on SRAM pins
//   edge E(t+3)           | SRAM samples B's write                                   | B sampled
//   falling edge, t+3     | B is written into the SRAM array                         | B in memory
//
//   edge:        E(t)          E(t+1)         E(t+2)         E(t+3)
//   in_data :  -------< A >----------< B >----------< C >-------
//   walk    :         calc A         calc B         calc C
//   q0      :  ...............| flush A      | flush B      | flush C
//   SRAM pins: ...............| write A      | write B      |
//   SRAM    :                 sampled: ----- A ------------ B
//   array   :                                    A (negedge)    B (negedge)
//
//   If an entry cannot write (p0_busy, or both entries in one bank) it stays in the queue, its
//   "SRAM samples" edge moves later, and in_ready = 0 keeps the next word waiting on in_data.
// -----------------------------------------------------------------------------------------------------
//   in_data --> [B2 handshake]  in_ready / xfer: is a word taken this cycle?
//                     |
//               kernel word? --yes--> [B5 kernel path] --> AUX write (next cycle) --> kernel_done
//                     |
//                     no (image word)
//                     v
//               [B4 byte walk]  <-- current state: assemblyReg_*, RowOfPixel/ColOfPixel, image_done
//                     |
//                     +-- flush0 / flush1 (0, 1 or 2 finished SRAM words) --> [B7 write queue q0/q1]
//                     +-- next_* (new state) ------------------------------> [B6 image state regs]
//                                                              (B6 and B7 load only when xfer = 1)
//   [B7 write queue] --> [B1 issue decision]  iss0 / iss1: is port 0 of the bank free (p0_busy)?
//                                |
//                                v
//                        [B3 write drivers] --> IMG0..3 port 0 (we, addr, data, wmask)
//                                |
//                                v  a row-end write issued
//                        [B8 rows_done + 1] --> controller can start the tiles that need this row
//
// Blocks:  combinational: B1 write-issue decision, B2 input handshake, B3 SRAM write drivers,
//                         B4 byte walk (computes the next state)
//          sequential:    one always block, with commented parts B5 kernel path, B6 image state,
//                         B7 write queue, B8 rows_done
// -----------------------------------------------------------------------------------------------------
// Per job the stream carries ceil(K*K/4) kernel words, then ceil(N*N/4) image words.
//
// KERNEL words are stored unchanged in AUX words 0.. (weight k = i*K+j sits in word k>>2, byte k&3).
//
// IMAGE pixels are re-aligned so that every image row starts on a new SRAM word:
//      pixel (y, x)  ->  bank  = (y + 2*(y>>2)) & 3               (swizzled: rows y and y+4 differ)
//                        addr  = (y>>2)*16 + (x>>2)  = {y[5:2], x[5:2]}
//                        byte  = x & 3   (wmask bit x&3)
// When N is not a multiple of 4, one stream word can hold the end of row y and the start of row y+1,
// and a row's words start at odd byte positions.  A 32-bit ASSEMBLY register collects bytes until the
// SRAM word is complete (x&3 == 3) or the row ends (x == N-1); then it is FLUSHED as one masked write.
// One stream word produces at most 2 flushes (rows have >= 16 pixels, so at most one row end per word).
//
// Writes use port 0 of the image banks.  The loader has priority on port 0 (it uses it for the rare
// second read of a bank in one cycle, p0_busy).  Pending writes wait in a 2-entry queue; in_ready is
// high only when the queue empties in this cycle, so a stream word is never lost.  Example (N=19):
// stream word 18 = row 3, x=15..18 completes word 3 AND ends the row -> 2 writes to bank 3 ->
// in_ready drops for one cycle.  N=64 never stalls (every stream word is exactly one aligned SRAM word).
//
// rows_done counts image rows whose last word has been written (the controller starts a tile only when
// all rows it needs are complete).  kernel_done goes high after the last kernel word is written.
// =====================================================================================================
module ca_input_side (
    input  wire         clk, 
    input  wire         rst_n,
    input  wire         accept,      // (controller)job accepted this cycle: clear all counters
    input  wire         run,         // (controller)job is running (stream words may be accepted)
    input  wire [6:0]   cfg_n,       // (controller) N (latched by the controller, valid from the cycle after accept)
    // input  wire [6:0]   acc_n,       // N straight from the cfg port, used only on the accept edge
    input  wire [6:0]   kwords,      // (controller) number of kernel words ceil(K*K/4)
    // input stream
    input  wire [31:0]  in_data,  // from top level ports
    input  wire         in_valid, // from top level ports 
    output wire         in_ready,
    // image banks, port 0 write side (one write per bank per cycle)
    input  wire [3:0]   p0_busy,    // loader is using port 0 of bank b this cycle
                                    // loader read from the two ports of the bank  
    output reg  [3:0]   img_we,
    output reg  [31:0]  img_waddr,   // 4 x 8 bits, bank b at [8b +: 8]
    output reg  [127:0] img_wdata,   // 4 x 32 bits
    output reg  [15:0]  img_wmask,   // 4 x 4 bits
    // AUX port 0 write side (kernel words)
    output reg          aux_we,
    output reg  [5:0]   aux_waddr,
    output reg  [31:0]  aux_wdata,
    // status for the controller
    output reg  [6:0]   rows_done,
    output reg          kernel_done
);
    // ================================================================ state registers (current values)
    // ---------------------------------------------------------------- counters
    reg  [6:0]  kcount;       // kernel words accepted
    reg         image_done;   // the last image pixel (N-1, N-1) has been taken: no more image words
    reg  [6:0]  RowOfPixel, ColOfPixel;       // (row, column) of the next image pixel
    wire        kphase = (kcount != kwords);  // flag that we are in kernel loading stage

    // ---------------------------------------------------------------- assembly register
    // hold the sram word while it is being filled until it is ready to be written 
    // waited for next cycle pixels
    reg         assemblyReg_v;          // holds at least one byte
    reg  [1:0]  assemblyReg_bank;       // index of the sram bank (0..3)
    reg  [7:0]  assemblyReg_addr;       // sram address
    reg  [31:0] assemblyReg_data;       // data to be written
    reg  [3:0]  assemblyReg_mask;       // mask for the data

    // ---------------------------------------------------------------- 2-entry write queue
    // entry = {RowEnd, mask[3:0], data[31:0], addr[7:0], bank[1:0]}  (47 bits) + valid
    // Queue of two elements that holds the data to be written to the sram 
    // 
    reg         q0_valid, q1_valid; // if the queue element has a valid entry
    reg  [46:0] q0, q1;     // queue elements 
    wire [1:0]  q0_bank = q0[1:0];  //  bank of the queue element q0
    wire [1:0]  q1_bank = q1[1:0];  //  bank of the queue element q1

    // ================================================================ B1: write-issue decision
    // Which queue entries are written to SRAM THIS cycle.
    // issue: port 0 of the bank must be free; only one write per bank per cycle (q0 first)
    wire iss0 = q0_valid && !p0_busy[q0_bank]; // if q0 is valid and bank is not busy i can issue q0 
    wire iss1 = q1_valid && !p0_busy[q1_bank] && !(q0_valid && (q0_bank == q1_bank)); // if q1 is valid and bank is not busy and q0 is not in the same bank 
    wire qclear = (!q0_valid || iss0) && (!q1_valid || iss1); //// each slot: empty, or leaving now

    // ================================================================ B2: input handshake
    // Decides whether a stream word can be taken this cycle (valid/ready rule of the handout).
    assign in_ready = run                              // (1) a job is running
               && (kphase || !image_done)          // (2) this job still has input words to take
               && qclear;                          // (3) there is room for the word
    wire   xfer     = in_valid && in_ready;            // a word is actually transferred this edge

    // ================================================================ B3: SRAM write drivers
    // drive the bank write ports from the issuing entries
    integer b;
    always @(*) begin
        img_we = 4'd0; img_waddr = 32'd0; img_wdata = 128'd0; img_wmask = 16'd0;
        for (b = 0; b < 4; b = b + 1) begin
            if (iss0 && q0_bank == b) begin
                img_we[b] = 1'b1;
                img_waddr[8*b +: 8]  = q0[9:2];
                img_wdata[32*b +: 32] = q0[41:10];
                img_wmask[4*b +: 4]  = q0[45:42];
            end else if (iss1 && q1_bank == b) begin
                img_we[b] = 1'b1;
                img_waddr[8*b +: 8]  = q1[9:2];
                img_wdata[32*b +: 32] = q1[41:10];
                img_wmask[4*b +: 4]  = q1[45:42];
            end
        end
    end
    // ================================================================ B4: byte walk of one image word
    // Walk the 4 pixels (bytes) of in_data in order, updating a copy of the assembly register and
    // producing up to 2 flushed SRAM writes (flush0 first, then flush1).
    // Purely combinational: it only computes what WOULD happen if this word is taken; the sequential
    // part copies the next_* values into the real registers only on a transfer (xfer).
    //
    // next_* = working copies, updated pixel by pixel inside the loop (blocking '=' assignments, so each
    //          loop iteration sees the result of the previous one, like a small program).
    reg         next_assemblyReg_v;      // assembly register holds at least one byte after this pixel
    reg  [1:0]  next_assemblyReg_bank;   // bank of the word being assembled
    reg  [7:0]  next_assemblyReg_addr;   // address of the word being assembled
    reg  [31:0] next_assemblyReg_data;   // bytes collected so far
    reg  [3:0]  next_assemblyReg_mask;   // which bytes are filled (becomes the SRAM wmask)
    reg  [6:0]  next_RowOfPixel;         // (row, column) of the pixel being placed / the next pixel
    reg  [6:0]  next_ColOfPixel;
    reg         next_image_done;         // the last image pixel is placed (by this word or before)
    // flushed words produced by this stream word, same 47-bit format as a queue entry:
    //   {RowEnd, mask[3:0], data[31:0], addr[7:0], bank[1:0]}
    reg         flush0_valid, flush1_valid;
    reg  [46:0] flush0, flush1;
    reg  [1:0]  pixel_bank;              // bank that the current pixel belongs to
    reg  [7:0]  pixel_addr;              // word address that the current pixel belongs to
    integer     byteIdx;                 // which of the 4 bytes of in_data is being placed (0..3)

    // TIMING (v2): the old walk compared a serially incremented column with cfg_n - 1 for every byte,
    // so the path ran latched N -> subtract -> 4 x (compare, 7-bit increment, mux) -> queue.  Here every
    // per-byte value is computed in parallel from registers:
    //   nm1           = N - 1, registered (N is latched one cycle after accept; the first image word
    //                   comes at least one kernel word later, so nm1 is valid in time)
    //   col_plus[i]   = ColOfPixel + i,  row_end[i] = (col_plus[i] == nm1)
    //   at most one row end per stream word (rows have >= 16 pixels): after it, byte i sits at column
    //   i - wpos - 1 of row RowOfPixel + 1.
    // The result is identical, cycle for cycle, to the old walk.
    reg  [6:0]  nm1;                     // N - 1 (registered)
    reg  [6:0]  col_plus [0:3];          // ColOfPixel + i
    reg  [3:0]  row_end;                 // byte i closes the row (if no row ended earlier in this word)
    wire        last_row  = (RowOfPixel == nm1);
    wire [6:0]  row_inc   = RowOfPixel + 7'd1;
    wire [1:0]  bank_cur  = RowOfPixel[1:0] + {RowOfPixel[2], 1'b0};
    wire [1:0]  bank_next = row_inc[1:0]    + {row_inc[2], 1'b0};
    reg         wrapped;                 // a row ended at an earlier byte of this word
    reg  [1:0]  wpos;                    // byte index of that row end
    reg  [6:0]  cur_col;                 // column of the pixel in byte i
    reg  [6:0]  cur_row;                 // row of the pixel in byte i
    reg         cur_end;                 // the pixel in byte i is the last of its row
    reg  [2:0]  ntaken;                  // pixels placed by this word

    always @(posedge clk) nm1 <= cfg_n - 7'd1;

    integer pi;
    always @(*) begin
        for (pi = 0; pi < 4; pi = pi + 1) begin
            col_plus[pi] = ColOfPixel + pi[6:0];
            row_end[pi]  = (col_plus[pi] == nm1);
        end
    end

    always @(*) begin
        // start from the current register values (the state before this stream word)
        next_assemblyReg_v    = assemblyReg_v;
        next_assemblyReg_bank = assemblyReg_bank;
        next_assemblyReg_addr = assemblyReg_addr;
        next_assemblyReg_data = assemblyReg_data;
        next_assemblyReg_mask = assemblyReg_mask;
        next_image_done       = image_done;
        flush0_valid = 1'b0; flush1_valid = 1'b0; flush0 = 47'd0; flush1 = 47'd0;
        pixel_bank = 2'd0; pixel_addr = 8'd0;
        wrapped = 1'b0; wpos = 2'd0; ntaken = 3'd0;
        cur_col = 7'd0; cur_row = 7'd0; cur_end = 1'b0;

        for (byteIdx = 0; byteIdx < 4; byteIdx = byteIdx + 1) begin
            if (!next_image_done) begin
                // position of this pixel (parallel values, selected by "a row ended earlier")
                if (!wrapped) begin
                    cur_col    = col_plus[byteIdx];
                    cur_row    = RowOfPixel;
                    cur_end    = row_end[byteIdx];
                    pixel_bank = bank_cur;
                end else begin
                    cur_col    = byteIdx[6:0] - {5'd0, wpos} - 7'd1;
                    cur_row    = row_inc;
                    cur_end    = 1'b0;
                    pixel_bank = bank_next;
                end
                pixel_addr = {cur_row[5:2], cur_col[5:2]};
                ntaken     = ntaken + 3'd1;

                // assembly register empty: this pixel opens a new SRAM word at its bank/address
                if (!next_assemblyReg_v) begin
                    next_assemblyReg_v    = 1'b1;
                    next_assemblyReg_bank = pixel_bank;
                    next_assemblyReg_addr = pixel_addr;
                    next_assemblyReg_data = 32'd0;
                    next_assemblyReg_mask = 4'd0;
                end

                // put the pixel into byte (x & 3) of the word and mark that byte as filled
                next_assemblyReg_data[8*cur_col[1:0] +: 8] = in_data[8*byteIdx +: 8];
                next_assemblyReg_mask[cur_col[1:0]]        = 1'b1;

                // flush when the word is full (x & 3 == 3) or the row ends (x == N-1)
                if (cur_col[1:0] == 2'd3 || cur_end) begin
                    if (!flush0_valid) begin
                        flush0_valid = 1'b1;
                        flush0 = {cur_end, next_assemblyReg_mask,
                                  next_assemblyReg_data, next_assemblyReg_addr, next_assemblyReg_bank};
                    end else begin
                        flush1_valid = 1'b1;
                        flush1 = {cur_end, next_assemblyReg_mask,
                                  next_assemblyReg_data, next_assemblyReg_addr, next_assemblyReg_bank};
                    end
                    next_assemblyReg_v = 1'b0;
                end

                // last pixel of the image (row N-1, column N-1): the bytes after it are padding
                if (cur_end && last_row)
                    next_image_done = 1'b1;

                if (cur_end) begin
                    wrapped = 1'b1;
                    wpos    = byteIdx[1:0];
                end
            end
        end
    end

    // next pixel position after this word
    always @(*) begin
        if (wrapped) begin
            next_RowOfPixel = row_inc;
            next_ColOfPixel = (next_image_done && !image_done) ? 7'd0 : {5'd0, 2'd3 - wpos};
        end else begin
            next_RowOfPixel = RowOfPixel;
            next_ColOfPixel = ColOfPixel + {4'd0, ntaken};
        end
    end

    // ================================================================ sequential part (B5 .. B8)
    // One always block holds every register of the input side.  It has three branches:
    //   1. power-up reset   2. accept: clear for a new job   3. normal per-cycle update (parts B5 .. B8)
    always @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            // ---------------------------------------------------- 1. power-up reset: everything to 0
            kcount <= 7'd0; image_done <= 1'b0; RowOfPixel <= 7'd0; ColOfPixel <= 7'd0;   // counters
            assemblyReg_v <= 1'b0; assemblyReg_bank <= 2'd0; assemblyReg_addr <= 8'd0;   // assembly register
            assemblyReg_data <= 32'd0; assemblyReg_mask <= 4'd0;
            q0_valid <= 1'b0; q1_valid <= 1'b0; q0 <= 47'd0; q1 <= 47'd0;               // write queue
            aux_we <= 1'b0; aux_waddr <= 6'd0; aux_wdata <= 32'd0;                       // AUX write port
            rows_done <= 7'd0; kernel_done <= 1'b0;                                       // status
        end else if (accept) begin
            // ---------------------------------------------------- 2. accept: start a new job
            // clear the counters and empty the assembly register and the queue, so nothing from the
            // previous job can change this one (data/addr fields need no clear: their valid bits are 0)
            kcount <= 7'd0; image_done <= 1'b0; RowOfPixel <= 7'd0; ColOfPixel <= 7'd0;
            assemblyReg_v <= 1'b0;
            q0_valid <= 1'b0; q1_valid <= 1'b0;
            aux_we <= 1'b0;
            rows_done <= 7'd0; kernel_done <= 1'b0;
        end else begin
            // ---------------------------------------------------- 3. normal update

            // ======== B5: kernel path
            // Kernel words need no re-alignment: each accepted kernel word is written unchanged to AUX
            // word kcount one cycle later (registered write port; no conflict, the output stage is idle).
            aux_we    <= xfer && kphase;                 // write next cycle, only for kernel words
            aux_waddr <= kcount[5:0];                    // AUX word 0, 1, 2, ...
            aux_wdata <= in_data;                        // the word as it came (4 weights)
            // the last kernel word is being written now.  For K = 16, kwords = 64: kwords[5:0] - 1
            // wraps to 63 in 6 bits, which is the right last address.
            if (aux_we && (aux_waddr == kwords[5:0] - 6'd1))
                kernel_done <= 1'b1;
            if (xfer && kphase)
                kcount <= kcount + 7'd1;                 // one more kernel word received

            // ======== B8: rows_done
            // check end of row     
            // A row is complete when its row-end write issues (visible to readers from the next cycle).
            if ((iss0 && q0[46]) || (iss1 && q1[46])) // row end pixel (46-bit) -> rows_done
                rows_done <= rows_done + 7'd1;

            // ======== B6 + B7: image state and write queue
            // get and store image word in queue
            if (xfer && !kphase) begin
                // an image word is taken this edge:
                // B7: the queue is empty after this cycle's issues (that is what in_ready means),
                //     so the new flushes from the byte walk (B4) are loaded into it
                q0_valid <= flush0_valid; q0 <= flush0;
                q1_valid <= flush1_valid; q1 <= flush1;
                // B6: the next_* values from the byte walk become the current state
                assemblyReg_v    <= next_assemblyReg_v;
                assemblyReg_bank <= next_assemblyReg_bank;
                assemblyReg_addr <= next_assemblyReg_addr;
                assemblyReg_data <= next_assemblyReg_data;
                assemblyReg_mask <= next_assemblyReg_mask;
                RowOfPixel <= next_RowOfPixel; ColOfPixel <= next_ColOfPixel; image_done <= next_image_done;
            end else begin
                // no image word taken: the next_* results are discarded (B6 keeps its state);
                // B7 keeps the entries that did not issue yet, oldest first
                if (q0_valid && !iss0) begin
                    q1_valid <= q1_valid && !iss1;          // q0 stays; q1 stays unless it issued
                end else begin
                    q0_valid <= q1_valid && !iss1; q0 <= q1; // q0 issued (or empty): q1 moves up
                    q1_valid <= 1'b0;
                end
            end
        end
    end
endmodule

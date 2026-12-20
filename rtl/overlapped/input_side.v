// =====================================================================================================
// input_side.v  --  ca_input_side, overlapped version: kernel words -> AUX_KERNEL (1 KB), image bytes -> 4 image banks
// -----------------------------------------------------------------------------------------------------
// Packing: byte walk B4, assembly register, masked writes, 2-entry write queue, in_ready only when the
// queue empties this cycle.  For the pipelined (overlapped) jobs:
// * active      : set on accept, cleared when every word of the job is taken AND written
//                 (input_side_idle = !active lets the controller accept the next job: overlap starts here)
// * kernel slot : kernel words go to AUX_KERNEL words 0..63 (tag 0) or 64..127 (tag 1), so job n+1's
//                 kernel never overwrites the kernel job n still uses.  The input side is the only writer
//                 of AUX_KERNEL (port 0), so a kernel word never waits for the port.
// * row_floor   : an image word is taken only when the rows it can touch (y, y+1; N >= 16 so 4 pixels span
//                 at most 2 rows) are below row_floor: the older job no longer reads them.
// Change for the two chains: bank map (y + 2*(y>>2)) & 3 (base design: (y + (y>>2)) & 3).
//
// Per job the stream carries ceil(K*K/4) kernel words, then ceil(N*N/4) image words.
//   pixel (y, x)  ->  bank = (y + 2*(y>>2)) & 3,  addr = {y[5:2], x[5:2]},  byte = x & 3 (wmask bit)
// Every image row starts on a new SRAM word.  A 32-bit ASSEMBLY register collects bytes until the SRAM word
// is complete (x&3 == 3) or the row ends (x == N-1); then it is FLUSHED as one masked write.  One stream
// word produces at most 2 flushes (rows have >= 16 pixels, so at most one row end per word).
// Writes use port 0 of the image banks; the loader has priority (p0_busy).  rows_done counts image rows
// whose last word has been written; kernel_done goes high after the last kernel word is written.
// =====================================================================================================
module ca_input_side (
    input  wire         clk,
    input  wire         rst_n,
    input  wire         accept,        // new job accepted this cycle (it becomes the input job)
    input  wire [6:0]   image_size,    // N of the input job
    input  wire [6:0]   kernel_words,  // ceil(K*K/4) of the input job
    input  wire         kernel_slot,   // tag of the input job (selects its kernel slot)
    input  wire [6:0]   row_floor,     // rows < row_floor may be written
    output wire         input_side_idle, // no job words left to take and nothing left to write
    // input stream
    input  wire [31:0]  in_data,
    input  wire         in_valid,
    output wire         in_ready,
    // image banks, port 0 write side (one write per bank per cycle)
    input  wire [3:0]   p0_busy,       // loader is using port 0 of bank b this cycle
    output reg  [3:0]   img_we,
    output reg  [31:0]  img_waddr,     // 4 x 8 bits, bank b at [8b +: 8]
    output reg  [127:0] img_wdata,     // 4 x 32 bits
    output reg  [15:0]  img_wmask,     // 4 x 4 bits
    // AUX_KERNEL port 0 write side (kernel words)
    output reg          kernel_write_enable,
    output reg  [7:0]   kernel_write_address,
    output reg  [31:0]  kernel_write_data,
    // status for the controller (input job)
    output reg  [6:0]   rows_done,     // image rows completely written
    output reg          kernel_done    // every kernel word written
);
    // ================================================================ state registers
    reg         active;                       // the input job still has words to take or writes to issue
    reg  [6:0]  kernel_words_taken;           // kernel words accepted
    reg         image_done;                   // the last image pixel has been taken
    reg  [6:0]  RowOfPixel, ColOfPixel;       // (row, column) of the next image pixel
    wire        kernel_phase = (kernel_words_taken != kernel_words);  // the stream still carries kernel words

    // assembly register: the SRAM word being filled
    reg         assemblyReg_v;
    reg  [1:0]  assemblyReg_bank;
    reg  [7:0]  assemblyReg_addr;
    reg  [31:0] assemblyReg_data;
    reg  [3:0]  assemblyReg_mask;

    // 2-entry write queue: entry = {RowEnd, mask[3:0], data[31:0], addr[7:0], bank[1:0]}  (47 bits) + valid
    reg         q0_valid, q1_valid;
    reg  [46:0] q0, q1;
    wire [1:0]  q0_bank = q0[1:0];
    wire [1:0]  q1_bank = q1[1:0];

    // ================================================================ B1: write-issue decision
    wire iss0   = q0_valid && !p0_busy[q0_bank];
    wire iss1   = q1_valid && !p0_busy[q1_bank] && !(q0_valid && (q0_bank == q1_bank));
    wire qclear = (!q0_valid || iss0) && (!q1_valid || iss1);    // each slot: empty, or leaving now

    // ================================================================ B2: input handshake
    wire   row_ok   = ({1'b0, RowOfPixel} + 8'd1) < {1'b0, row_floor};
    assign in_ready = active && qclear && (kernel_phase || (!image_done && row_ok));
    wire   xfer     = in_valid && in_ready;
    assign input_side_idle = !active;

    // ================================================================ B3: SRAM write drivers
    integer b;
    always @(*) begin
        img_we = 4'd0; img_waddr = 32'd0; img_wdata = 128'd0; img_wmask = 16'd0;
        for (b = 0; b < 4; b = b + 1) begin
            if (iss0 && q0_bank == b) begin
                img_we[b] = 1'b1;
                img_waddr[8*b +: 8]   = q0[9:2];
                img_wdata[32*b +: 32] = q0[41:10];
                img_wmask[4*b +: 4]   = q0[45:42];
            end else if (iss1 && q1_bank == b) begin
                img_we[b] = 1'b1;
                img_waddr[8*b +: 8]   = q1[9:2];
                img_wdata[32*b +: 32] = q1[41:10];
                img_wmask[4*b +: 4]   = q1[45:42];
            end
        end
    end

    // ================================================================ B4: byte walk of one image word
    reg         next_assemblyReg_v;
    reg  [1:0]  next_assemblyReg_bank;
    reg  [7:0]  next_assemblyReg_addr;
    reg  [31:0] next_assemblyReg_data;
    reg  [3:0]  next_assemblyReg_mask;
    reg  [6:0]  next_RowOfPixel;
    reg  [6:0]  next_ColOfPixel;
    reg         next_image_done;
    reg         flush0_valid, flush1_valid;
    reg  [46:0] flush0, flush1;
    reg  [1:0]  pixel_bank;
    reg  [7:0]  pixel_addr;
    integer     byteIdx;
    always @(*) begin
        next_assemblyReg_v    = assemblyReg_v;
        next_assemblyReg_bank = assemblyReg_bank;
        next_assemblyReg_addr = assemblyReg_addr;
        next_assemblyReg_data = assemblyReg_data;
        next_assemblyReg_mask = assemblyReg_mask;
        next_RowOfPixel       = RowOfPixel;
        next_ColOfPixel       = ColOfPixel;
        next_image_done       = image_done;
        flush0_valid = 1'b0; flush1_valid = 1'b0; flush0 = 47'd0; flush1 = 47'd0;
        pixel_bank = 2'd0; pixel_addr = 8'd0;

        for (byteIdx = 0; byteIdx < 4; byteIdx = byteIdx + 1) begin
            if (!next_image_done) begin
                pixel_bank = next_RowOfPixel[1:0] + {next_RowOfPixel[2], 1'b0};   // (y + 2*(y>>2)) & 3
                pixel_addr = {next_RowOfPixel[5:2], next_ColOfPixel[5:2]};       // (y>>2)*16 + (x>>2)

                if (!next_assemblyReg_v) begin
                    next_assemblyReg_v    = 1'b1;
                    next_assemblyReg_bank = pixel_bank;
                    next_assemblyReg_addr = pixel_addr;
                    next_assemblyReg_data = 32'd0;
                    next_assemblyReg_mask = 4'd0;
                end

                next_assemblyReg_data[8*next_ColOfPixel[1:0] +: 8] = in_data[8*byteIdx +: 8];
                next_assemblyReg_mask[next_ColOfPixel[1:0]]        = 1'b1;

                if (next_ColOfPixel[1:0] == 2'd3 || next_ColOfPixel == image_size - 7'd1) begin
                    if (!flush0_valid) begin
                        flush0_valid = 1'b1;
                        flush0 = {(next_ColOfPixel == image_size - 7'd1), next_assemblyReg_mask,
                                  next_assemblyReg_data, next_assemblyReg_addr, next_assemblyReg_bank};
                    end else begin
                        flush1_valid = 1'b1;
                        flush1 = {(next_ColOfPixel == image_size - 7'd1), next_assemblyReg_mask,
                                  next_assemblyReg_data, next_assemblyReg_addr, next_assemblyReg_bank};
                    end
                    next_assemblyReg_v = 1'b0;
                end

                if (next_ColOfPixel == image_size - 7'd1 && next_RowOfPixel == image_size - 7'd1)
                    next_image_done = 1'b1;

                if (next_ColOfPixel == image_size - 7'd1) begin
                    next_ColOfPixel = 7'd0;
                    next_RowOfPixel = next_RowOfPixel + 7'd1;
                end else
                    next_ColOfPixel = next_ColOfPixel + 7'd1;
            end
        end
    end

    // ================================================================ sequential part (B5 .. B8)
    always @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            active <= 1'b0;
            kernel_words_taken <= 7'd0; image_done <= 1'b0; RowOfPixel <= 7'd0; ColOfPixel <= 7'd0;
            assemblyReg_v <= 1'b0; assemblyReg_bank <= 2'd0; assemblyReg_addr <= 8'd0;
            assemblyReg_data <= 32'd0; assemblyReg_mask <= 4'd0;
            q0_valid <= 1'b0; q1_valid <= 1'b0; q0 <= 47'd0; q1 <= 47'd0;
            kernel_write_enable <= 1'b0; kernel_write_address <= 8'd0; kernel_write_data <= 32'd0;
            rows_done <= 7'd0; kernel_done <= 1'b0;
        end else if (accept) begin
            // the previous input job is complete (accept needs input_side_idle)
            active <= 1'b1;
            kernel_words_taken <= 7'd0; image_done <= 1'b0; RowOfPixel <= 7'd0; ColOfPixel <= 7'd0;
            assemblyReg_v <= 1'b0;
            q0_valid <= 1'b0; q1_valid <= 1'b0;
            kernel_write_enable <= 1'b0;
            rows_done <= 7'd0; kernel_done <= 1'b0;
        end else begin
            // job finished: every image word taken (the kernel words come first) and the queue empty
            if (image_done && !q0_valid && !q1_valid) active <= 1'b0;

            // ======== B5: kernel path (write one cycle after the transfer, into the job's kernel slot)
            kernel_write_enable  <= xfer && kernel_phase;
            kernel_write_address <= {1'b0, kernel_slot, kernel_words_taken[5:0]};    // 64*tag + word
            kernel_write_data    <= in_data;
            if (kernel_write_enable && (kernel_write_address[5:0] == kernel_words[5:0] - 6'd1))
                kernel_done <= 1'b1;
            if (xfer && kernel_phase)
                kernel_words_taken <= kernel_words_taken + 7'd1;

            // ======== B8: rows_done
            if ((iss0 && q0[46]) || (iss1 && q1[46]))
                rows_done <= rows_done + 7'd1;

            // ======== B6 + B7: image state and write queue
            if (xfer && !kernel_phase) begin
                q0_valid <= flush0_valid; q0 <= flush0;
                q1_valid <= flush1_valid; q1 <= flush1;
                assemblyReg_v    <= next_assemblyReg_v;
                assemblyReg_bank <= next_assemblyReg_bank;
                assemblyReg_addr <= next_assemblyReg_addr;
                assemblyReg_data <= next_assemblyReg_data;
                assemblyReg_mask <= next_assemblyReg_mask;
                RowOfPixel <= next_RowOfPixel; ColOfPixel <= next_ColOfPixel; image_done <= next_image_done;
            end else begin
                if (q0_valid && !iss0) begin
                    q1_valid <= q1_valid && !iss1;
                end else begin
                    q0_valid <= q1_valid && !iss1; q0 <= q1;
                    q1_valid <= 1'b0;
                end
            end
        end
    end
endmodule

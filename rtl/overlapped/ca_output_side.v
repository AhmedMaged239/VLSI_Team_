// =====================================================================================================
// ca_output_side.v  --  band halves + column store (AUX_OUT) -> row-major output stream
// -----------------------------------------------------------------------------------------------------
// The side serves the jobs in order.  output_size / output_words / uses_column_tile are the settings of
// the out_tag job (the controller moves out_tag on all_sent).
//
// Read generator: walks the output row by row (read_row = y), word by word (read_word = w, 4 pixels each,
// ceil(No/4) words per row), from the band half that holds the row's band.
//   * read_half: band half being read; it toggles after the last read of each band (across job
//     boundaries), in step with the controller's sched_half and the output stage's write_half.
//   * every read goes to AUX_OUT port 1, which only this side uses: a read never waits for a port.
//   * column-tile job (uses_column_tile = 1, so No mod 8 = 1): the LAST word of each row holds a single
//     pixel, O[y][No-1].  That pixel is not in the band half; it is in the job's column store in AUX_OUT,
//     at word 256 + 16*tag + y/4, byte y%4.  The side reads that word instead (1 byte, moved to byte 0).
//     The last row of the job is a packed row (pk tile, No mod 8 = 1), so its last pixel is in the band
//     half as usual.
//   * A read is issued only when the band half is complete (band_ready) and the aligner has room.
// Byte aligner: the words of a row carry 4 pixels except the last one (No mod 4 pixels when No mod 4 != 0);
//   the aligner packs these bytes into continuous 4-pixel output words (rows are not word aligned in the
//   output stream).  out_data / out_valid form the output register (holds while out_ready = 0).
// Word counter: the job's last output word is word output_words-1 (all_sent); the counter restarts at
//   all_sent for the next job.
// =====================================================================================================
module ca_output_side (
    input  wire        clk,
    input  wire        rst_n,
    input  wire        job_running,        // the out_tag job exists
    input  wire        tag,                // out_tag
    input  wire [6:0]  output_size,        // No = N-K+1 of the out_tag job
    input  wire [9:0]  output_words,       // ceil(No^2/4) of the out_tag job
    input  wire        uses_column_tile,   // the out_tag job has its column No-1 in the column store
    input  wire [1:0]  band_ready,         // half h holds a finished band (level)
    // AUX_OUT port 1 (band words and column-store words)
    output wire        read_enable,
    output wire [8:0]  read_address,
    input  wire [31:0] read_data_raw,      // valid the cycle after the read
    // output stream
    output reg  [31:0] out_data,
    output reg         out_valid,
    input  wire        out_ready,
    // to controller
    output reg  [1:0]  band_free,          // half h has been read completely (one-cycle pulse on bit h)
    output wire        all_sent            // the job's last output word leaves this cycle
);
    // ---------------- read generator ----------------------------------------
    reg  [6:0] read_row;                                    // y
    reg  [3:0] read_word;                                   // w (word inside the row)
    reg        read_done;                                   // every word of the job has been read
    reg        read_half;

    wire [6:0] last_index       = output_size - 7'd1;
    wire       last_word_of_row = (read_word == last_index[5:2]);   // words per row = ceil(No/4) <= 16
    wire       last_row         = (read_row == last_index);
    wire       packed_row       = (output_size[2:0] == 3'd1) & last_row;   // the pk tile's row
    wire       column_word      = uses_column_tile & last_word_of_row & ~packed_row;
    wire       band_last_read   = last_word_of_row & ((read_row[2:0] == 3'd7) | last_row);
    wire [1:0] pixels_in_last_word = output_size[1:0];       // No mod 4 (0 means 4)
    wire [2:0] pixels_this_read = column_word ? 3'd1
                                : (last_word_of_row && pixels_in_last_word != 2'd0) ? {1'b0, pixels_in_last_word}
                                : 3'd4;

    // read in flight (its data is on the SRAM output next cycle)
    reg        read_valid_1, read_last_of_job_1;
    reg  [2:0] read_pixels_1;
    reg  [1:0] read_byte_select_1;                          // byte that moves to byte 0

    // aligner state
    reg  [63:0] align_buffer;
    reg  [3:0]  align_count;                                // bytes waiting in align_buffer
    reg         job_ending;                                 // the job's last read has arrived
    wire [2:0]  arriving_pixels = read_valid_1 ? read_pixels_1 : 3'd0;

    wire room         = ({1'b0, align_count} + {2'b0, arriving_pixels}) <= 5'd4;
    assign read_enable  = job_running & ~read_done & band_ready[read_half] & room;
    // band half: 128*half + 16*(row in band) + word;  column store: 256 + 16*tag + y/4
    assign read_address = column_word ? {4'b1000, tag, read_row[5:2]}
                                      : (read_half ? 9'd128 : 9'd0) + {2'b00, read_row[2:0], 4'b0000}
                                        + {5'b0, read_word};

    // word counter: the job's last word is word output_words-1
    reg  [9:0] words_sent;
    wire       transfer = out_valid & out_ready;
    assign all_sent = job_running & transfer & ({1'b0, words_sent} + 11'd1 == {1'b0, output_words});

    always @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            read_row <= 7'd0; read_word <= 4'd0; read_done <= 1'b0; read_half <= 1'b0;
            read_valid_1 <= 1'b0; read_last_of_job_1 <= 1'b0;
            read_pixels_1 <= 3'd0; read_byte_select_1 <= 2'd0;
            band_free <= 2'b00;
        end else begin
            read_valid_1       <= read_enable;
            read_pixels_1      <= pixels_this_read;
            read_byte_select_1 <= column_word ? read_row[1:0] : 2'd0;
            read_last_of_job_1 <= last_word_of_row & last_row;
            band_free <= (read_enable & band_last_read) ? (read_half ? 2'b10 : 2'b01) : 2'b00;
            if (read_enable & band_last_read) read_half <= ~read_half;
            if (all_sent) begin                             // job left the chip: restart for the next one
                read_row <= 7'd0; read_word <= 4'd0; read_done <= 1'b0;
            end else if (read_enable) begin
                if (last_word_of_row) begin
                    read_word <= 4'd0;
                    read_row  <= read_row + 7'd1;
                    if (last_row) read_done <= 1'b1;
                end else
                    read_word <= read_word + 4'd1;
            end
        end
    end

    // ---------------- byte aligner ------------------------------------------
    wire [31:0] read_data    = {read_data_raw[31:8], read_data_raw[8*read_byte_select_1 +: 8]};
    wire [31:0] keep_mask     = (read_pixels_1 == 3'd4) ? 32'hFFFFFFFF
                                                        : (32'hFFFFFFFF >> (8 * (3'd4 - read_pixels_1)));
    wire [31:0] arriving_bytes= read_valid_1 ? (read_data & keep_mask) : 32'd0;
    wire [63:0] combined      = align_buffer | ({32'd0, arriving_bytes} << {align_count, 3'b000});
    wire [4:0]  available     = {1'b0, align_count} + {2'b0, arriving_pixels};
    wire        end_of_job    = job_ending | (read_valid_1 & read_last_of_job_1);
    wire        word_ready    = (available >= 5'd4) | (end_of_job & (available != 5'd0));
    wire        load_output   = word_ready & (~out_valid | out_ready);

    always @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            align_buffer <= 64'd0; align_count <= 4'd0; job_ending <= 1'b0;
            out_data <= 32'd0; out_valid <= 1'b0; words_sent <= 10'd0;
        end else begin
            if (all_sent)                                job_ending <= 1'b0;
            else if (read_valid_1 & read_last_of_job_1)  job_ending <= 1'b1;
            if (all_sent)      words_sent <= 10'd0;          // job left the chip: count the next one
            else if (transfer) words_sent <= words_sent + 10'd1;
            if (load_output) begin
                out_data     <= combined[31:0];
                out_valid    <= 1'b1;
                align_buffer <= {32'd0, combined[63:32]};
                align_count  <= (available >= 5'd4) ? (available[3:0] - 4'd4) : 4'd0;
            end else begin
                if (out_ready) out_valid <= 1'b0;
                align_buffer <= combined;
                align_count  <= available[3:0];
            end
        end
    end
endmodule

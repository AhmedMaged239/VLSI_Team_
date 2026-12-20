// =====================================================================================================
// ca_output_stage.v  --  rescale + pack result rows, write them to AUX_OUT (band halves / column store)
// -----------------------------------------------------------------------------------------------------
// The array hands over one row of 8 sums every 2 cycles (result_row_valid); exit k of a tile is array
// row 7-k.  Each row is processed as two halves of 4 sums:
//   cycle s0   columns 0..3 (result_row_valid), next cycle columns 4..7 (second_half_valid)
//              -> 4 x ca_quant stage 1 (multiply by M)
//   cycle p1   ca_quant stage 2 (round, shift by s, clamp)
//   cycle p2   SRAM write: address, byte mask and write enable come from the p2 position registers
//
// Tile walk (walk_tag, walk_band_row8, walk_tile_col8, walk_array_row_count): the same tile order as the
// controller's scheduler (ca_controller.v section 2), so the output stage needs no information from it.
// It advances after the second half of each array row.  Tile modes and where each sum goes:
//   normal tile : array row r, column c -> O[R0+r][C0+c]   AUX_OUT band half, word 16*r + C0/4 + half
//   pk tile     : array row r, column c -> O[R0][8r+c]     AUX_OUT band half, word 16*0 + 2r + half
//   cm tile     : array row r, column c -> O[8r+c][No-1]   AUX_OUT column store, word 2r + half
//                 (only in band 0, after its normal tiles; only for jobs with No mod 8 = 1 whose plan chose
//                  the column tile: then the later bands have one tile less, they stop before C0 = No-1)
// AUX_OUT map (this module is the only writer, on port 0, so a write never waits):
//   band half h          : words 128*h .. 128*h + 127 (row r of the band, word w at 128*h + 16*r + w)
//   column store of tag g: words 256 + 16*g .. 256 + 16*g + 15 (O[y][No-1]: word y/4, byte y%4)
// write_half: the band half being written; it toggles after the last write of each band (across jobs).
// =====================================================================================================
module ca_output_stage (
    input  wire         clk,
    input  wire         rst_n,
    input  wire [13:0]  slot_output_size,      // No = N-K+1 of slot 0 [6:0] / slot 1 [13:7]
    input  wire [1:0]   slot_uses_column_tile, // bit t: job of slot t computes column No-1 with a cm tile
    input  wire [15:0]  slot_scale,            // M of slot 0 [7:0] / slot 1 [15:8]
    input  wire [9:0]   slot_shift,            // s of slot 0 [4:0] / slot 1 [9:5]
    input  wire [191:0] result_row,            // 8 sums of 24 bits, array column c at [24c +: 24]
    input  wire         result_row_valid,
    // AUX_OUT port 0 (band halves and column stores)
    output wire         write_enable,
    output wire [8:0]   write_address,
    output wire [3:0]   write_mask,           // byte enables
    output wire [31:0]  write_data,           // 4 quantised pixels
    // to controller: band half h is complete (one-cycle pulse on bit h)
    output reg  [1:0]   band_done_set
);
    // ---------------- tile walk of the walk_tag job (band row and tile column in units of 8) ----
    reg        walk_tag;                       // job whose results arrive now
    reg  [3:0] walk_band_row8, walk_tile_col8; // R0/8, C0/8 of the tile
    reg  [2:0] walk_array_row_count;           // array rows of the tile already received (exit order)
    reg        second_half_valid;              // this cycle carries columns 4..7 of the row
    wire [6:0] walk_output_size  = walk_tag ? slot_output_size[13:7] : slot_output_size[6:0];
    wire       walk_column_job   = slot_uses_column_tile[walk_tag];
    wire       walk_one_row_band = (walk_output_size[2:0] == 3'd1);     // No mod 8 = 1: last band = 1 row
    // last tile row / column index: ceil(No/8) - 1
    wire [3:0] walk_last_index   = walk_output_size[6:3] - {3'd0, (walk_output_size[2:0] == 3'd0)};
    wire       walk_is_packed_row  = walk_one_row_band && (walk_band_row8 == walk_output_size[6:3]);
    wire       walk_is_column_tile = walk_column_job && (walk_band_row8 == 4'd0)
                                     && (walk_tile_col8 == walk_output_size[6:3]);
    // last tile of the band:
    //   pk band / cm tile          : the only (resp. last) tile
    //   later bands of a cm job    : the tile before C0 = No-1 (that column was done by the cm tile)
    //   otherwise                  : the tile at the last tile column
    wire       walk_last_tile_of_band = walk_is_packed_row || walk_is_column_tile ||
                                        ((walk_column_job && (walk_band_row8 != 4'd0))
                                            ? (walk_tile_col8 + 4'd1 == walk_last_index)
                                            : (walk_tile_col8 == walk_last_index));
    wire       walk_last_band = (walk_band_row8 == walk_last_index);

    always @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            walk_tag <= 1'b0; walk_band_row8 <= 4'd0; walk_tile_col8 <= 4'd0;
            walk_array_row_count <= 3'd0; second_half_valid <= 1'b0;
        end else begin
            second_half_valid <= result_row_valid;
            if (second_half_valid) begin
                walk_array_row_count <= walk_array_row_count + 3'd1;
                if (walk_array_row_count == 3'd7) begin                        // tile complete
                    if (walk_last_tile_of_band) begin
                        walk_tile_col8 <= 4'd0;
                        walk_band_row8 <= walk_last_band ? 4'd0 : walk_band_row8 + 4'd1;
                        if (walk_last_band) walk_tag <= ~walk_tag;             // next job
                    end else
                        walk_tile_col8 <= walk_tile_col8 + 4'd1;
                end
            end
        end
    end

    // ---------------- s0: one half row per cycle ----------------------------
    reg  [95:0] second_half_data;
    always @(posedge clk) if (result_row_valid) second_half_data <= result_row[191:96];
    wire [95:0] s0_sums = second_half_valid ? second_half_data : result_row[95:0];

    // ---------------- position pipeline (aligned with the 2 quantiser stages) ----------------
    // exit k of the tile is array row 7-k, so the array row is ~walk_array_row_count
    reg        p1_valid, p1_half, p1_tag, p1_packed_row, p1_column_tile, p1_band_end;
    reg  [3:0] p1_band_row8, p1_tile_col8;
    reg  [2:0] p1_array_row;
    reg        p2_valid, p2_half, p2_tag, p2_packed_row, p2_column_tile, p2_band_end;
    reg  [3:0] p2_band_row8, p2_tile_col8;
    reg  [2:0] p2_array_row;
    always @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin p1_valid <= 1'b0; p2_valid <= 1'b0; end
        else        begin p1_valid <= result_row_valid | second_half_valid; p2_valid <= p1_valid; end
    end
    always @(posedge clk) begin
        p1_half        <= second_half_valid;
        p1_tag         <= walk_tag;
        p1_packed_row  <= walk_is_packed_row;
        p1_column_tile <= walk_is_column_tile;
        p1_band_row8   <= walk_band_row8;
        p1_tile_col8   <= walk_tile_col8;
        p1_array_row   <= ~walk_array_row_count;
        p1_band_end    <= second_half_valid && (walk_array_row_count == 3'd7) && walk_last_tile_of_band;
        p2_half        <= p1_half;
        p2_tag         <= p1_tag;
        p2_packed_row  <= p1_packed_row;
        p2_column_tile <= p1_column_tile;
        p2_band_row8   <= p1_band_row8;
        p2_tile_col8   <= p1_tile_col8;
        p2_array_row   <= p1_array_row;
        p2_band_end    <= p1_band_end;
    end

    // ---------------- 4 quantisers: M of the s0 job (stage 1), s of the p1 job (stage 2) ----
    wire [7:0]  scale_s0 = walk_tag ? slot_scale[15:8] : slot_scale[7:0];
    wire [4:0]  shift_p1 = p1_tag   ? slot_shift[9:5]  : slot_shift[4:0];
    genvar gi;
    generate
        for (gi = 0; gi < 4; gi = gi + 1) begin : g_q
            ca_quant u_q (
                .clk(clk),
                .acc(s0_sums[24*gi +: 24]),
                .m(scale_s0), .s(shift_p1),
                .q(write_data[8*gi +: 8])
            );
        end
    endgenerate

    // ---------------- band word: position, byte mask, address (stage p2) ----------------
    reg        write_half;                                           // band half being written
    wire [6:0] p2_output_size = p2_tag ? slot_output_size[13:7] : slot_output_size[6:0];
    wire [2:0] p2_row_in_band = p2_packed_row ? 3'd0 : p2_array_row;
    wire [3:0] p2_col8        = p2_packed_row ? {1'b0, p2_array_row} : p2_tile_col8;   // output column / 8
    wire       p2_row_inside  = ({p2_band_row8, p2_row_in_band} < p2_output_size);
    wire [3:0] p2_byte_inside;                                       // output column inside the image
    genvar gm;
    generate
        for (gm = 0; gm < 4; gm = gm + 1) begin : g_mask
            localparam [1:0] BYTE = gm;
            assign p2_byte_inside[gm] = p2_row_inside && ({p2_col8, p2_half, BYTE} < p2_output_size);
        end
    endgenerate
    // band half: 128*half + 16*row + 2*col8 + half   (2*col8 + half = output column / 4)
    wire [8:0] band_word_address   = (write_half ? 9'd128 : 9'd0)
                                   + {2'b00, p2_row_in_band, 4'b0000}
                                   + {4'b0000, p2_col8, p2_half};
    // column store: array row r, half h holds O[8r+4h .. 8r+4h+3][No-1] = word 2r+h, all 4 bytes
    // (rows >= No are garbage, they are never read)
    wire [8:0] column_word_address = {4'b1000, p2_tag, p2_array_row, p2_half};   // 256 + 16*tag + 2r + h

    assign write_mask    = p2_column_tile ? 4'hF : p2_byte_inside;
    assign write_enable  = p2_valid & (|write_mask);
    assign write_address = p2_column_tile ? column_word_address : band_word_address;

    // ---------------- band complete: one cycle after the band's last write ----
    wire band_end = p2_valid & p2_band_end;
    always @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            band_done_set <= 2'b00; write_half <= 1'b0;
        end else begin
            band_done_set <= band_end ? (write_half ? 2'b10 : 2'b01) : 2'b00;
            if (band_end) write_half <= ~write_half;
        end
    end
endmodule

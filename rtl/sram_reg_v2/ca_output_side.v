// ---------------------------------------------------------------------------
// ca_output_side : AUX band buffers -> continuous row-major output stream
//
//  * read generator: one AUX port-1 read per cycle, row by row, word by word,
//    only when the band is complete, the weight fetcher is not using port 1
//    and the aligner has room.
//  * byte aligner (8 bytes): appends the valid bytes of every word behind the
//    waiting bytes (rows follow each other with no gap); a word is formed as
//    soon as 4 bytes exist (arriving bytes are bypassed), the last word is
//    zero padded.
//  * output register obeys valid/ready: out_data/out_valid hold while
//    out_valid=1 and out_ready=0.
//  * band_free[h] pulses the cycle after the last read of a band (its bytes
//    are already in the aligner); all_sent pulses in the cycle in which the
//    last output word is transferred.
// ---------------------------------------------------------------------------
module ca_output_side (
    input  wire        clk,
    input  wire        rst_n,
    input  wire        accept,
    input  wire        run,
    input  wire [6:0]  no,            // N-K+1
    input  wire [9:0]  owords,        // ceil(no^2/4)
    input  wire [1:0]  band_ready,    // half h holds a finished band (level)
    // AUX port 1
    output wire        rd_en,
    output wire [8:0]  rd_addr,
    input  wire [31:0] rd_data,       // valid the cycle after the read
    input  wire        p1_busy,       // weight fetcher owns port 1 this cycle
    // output stream
    output reg  [31:0] out_data,
    output reg         out_valid,
    input  wire        out_ready,
    // to controller
    output reg  [1:0]  band_free,
    output wire        all_sent
);
    // ---------------- read generator ----------------------------------------
    reg  [6:0] y;                     // output row
    reg  [3:0] w;                     // word inside the row
    reg        rd_done;               // every word has been read

    wire [7:0] wpr_full = ({1'b0, no} + 8'd3) >> 2;     // words per row (<=16)
    wire       last_w   = ({4'b0, w} == (wpr_full - 8'd1));
    wire       last_y   = (y == (no - 7'd1));
    wire       band_last_word = last_w & ((y[2:0] == 3'd7) | last_y);
    wire [1:0] rem      = no[1:0];
    wire [2:0] nb_this  = (last_w && rem != 2'd0) ? {1'b0, rem} : 3'd4;

    // in-flight read (data arrives next cycle)
    reg        rd_v1, rd_last1;
    reg  [2:0] rd_nb1;

    // aligner state
    reg  [63:0] abuf;                 // bytes zero above cnt
    reg  [3:0]  cnt;
    reg         ending;
    wire [2:0]  arr_n = rd_v1 ? rd_nb1 : 3'd0;

    wire room = ({1'b0, cnt} + {2'b0, arr_n}) <= 5'd4;
    assign rd_en   = run & ~rd_done & band_ready[y[3]] & ~p1_busy & room;
    assign rd_addr = 9'd64 + (y[3] ? 9'd128 : 9'd0) + {2'b00, y[2:0], 4'b0000} + {5'b0, w};

    always @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            y <= 7'd0; w <= 4'd0; rd_done <= 1'b0;
            rd_v1 <= 1'b0; rd_last1 <= 1'b0; rd_nb1 <= 3'd0;
            band_free <= 2'b00;
        end else if (accept) begin
            y <= 7'd0; w <= 4'd0; rd_done <= 1'b0;
            rd_v1 <= 1'b0; rd_last1 <= 1'b0; rd_nb1 <= 3'd0;
            band_free <= 2'b00;
        end else begin
            rd_v1     <= rd_en;
            rd_nb1    <= nb_this;
            rd_last1  <= last_w & last_y;
            band_free <= (rd_en & band_last_word) ? (y[3] ? 2'b10 : 2'b01) : 2'b00;
            if (rd_en) begin
                if (last_w) begin
                    w <= 4'd0;
                    y <= y + 7'd1;
                    if (last_y) rd_done <= 1'b1;
                end else
                    w <= w + 4'd1;
            end
        end
    end

    // ---------------- byte aligner ------------------------------------------
    wire [31:0] bmask   = (rd_nb1 == 3'd4) ? 32'hFFFFFFFF : (32'hFFFFFFFF >> (8 * (3'd4 - rd_nb1)));
    wire [31:0] arr_b   = rd_v1 ? (rd_data & bmask) : 32'd0;
    wire [63:0] comb    = abuf | ({32'd0, arr_b} << {cnt, 3'b000});
    wire [4:0]  avail   = {1'b0, cnt} + {2'b0, arr_n};
    wire        end_eff = ending | (rd_v1 & rd_last1);
    wire        form    = (avail >= 5'd4) | (end_eff & (avail != 5'd0));
    wire        take    = form & (~out_valid | out_ready);

    always @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            abuf <= 64'd0; cnt <= 4'd0; ending <= 1'b0;
            out_data <= 32'd0; out_valid <= 1'b0;
        end else if (accept) begin
            abuf <= 64'd0; cnt <= 4'd0; ending <= 1'b0;
            out_data <= 32'd0; out_valid <= 1'b0;
        end else begin
            if (rd_v1 & rd_last1) ending <= 1'b1;
            if (take) begin
                out_data  <= comb[31:0];
                out_valid <= 1'b1;
                abuf      <= {32'd0, comb[63:32]};
                cnt       <= (avail >= 5'd4) ? (avail[3:0] - 4'd4) : 4'd0;
            end else begin
                if (out_ready) out_valid <= 1'b0;
                abuf <= comb;
                cnt  <= avail[3:0];
            end
        end
    end

    // ---------------- word counter / all_sent -------------------------------
    reg [9:0] wcount;
    wire      xfer = out_valid & out_ready;
    assign all_sent = run & xfer & ({1'b0, wcount} + 11'd1 == {1'b0, owords});

    always @(posedge clk or negedge rst_n) begin
        if (!rst_n)      wcount <= 10'd0;
        else if (accept) wcount <= 10'd0;
        else if (xfer)   wcount <= wcount + 10'd1;
    end
endmodule

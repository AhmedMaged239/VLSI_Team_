// ---------------------------------------------------------------------------
// ca_output_stage : array top row -> 4 quantisers -> packed AUX writes
//
//  * top_rv pulses once per tile row (8 sums, 24 bit each, column c at
//    top_res[24c+23:24c]); exits are >= 2 cycles apart, in tile-issue order.
//  * cycle t   : columns 0-3 enter the quantisers
//    cycle t+1 : columns 4-7 (from the hold register) enter
//  * words are written to AUX port 0 at t+2 and t+3 (straight from the
//    stage-2 registers).
//  * the array drains DOWNWARD: the first exit of a tile is array row 7, the last is row 0, so the
//    exit counter cur_rit (0..7) maps to tile row 7 - cur_rit (= ~cur_rit for 3 bits).
//  * tile position is tracked here with the same walk as the controller
//    (C0 += 8 while C0 < No, then R0 += 8); no tags travel in the array.
//  * band_done_set[h] pulses one cycle AFTER the last write of a band, so the
//    data is already in the SRAM when the output side starts to read.
//  * PACKED last band (C2: no mod 8 = 1, no > 1, R0 = no-1): the band is ONE tile;
//    array row r holds output row R0, columns 8r .. 8r+7.  Exit k is array row 7-k,
//    so its tile row is 0 and its column origin is 8*(7-k) = {~rit, 000}.  The packed
//    tile is also the last tile of its band in the tile walk.
// ---------------------------------------------------------------------------
module ca_output_stage (
    input  wire         clk,
    input  wire         rst_n,
    input  wire         accept,          // clears the tile walk
    input  wire [6:0]   no,              // N-K+1
    input  wire [7:0]   m,
    input  wire [4:0]   s,
    input  wire [191:0] top_res,
    input  wire         top_rv,
    // AUX port 0 (write)
    output wire         aux_we,
    output wire [8:0]   aux_waddr,
    output wire [31:0]  aux_wdata,
    output wire [3:0]   aux_wmask,
    // to controller
    output reg  [1:0]   band_done_set
);
    // ---------------- tile walk (position of the row exiting now) ----------
    reg [6:0] cur_r0, cur_c0;
    reg [2:0] cur_rit;
    wire [7:0] cur_c0_next = {1'b0, cur_c0} + 8'd8;
    wire       cur_packed   = (no[2:0] == 3'd1) && (no != 7'd1) && (cur_r0 == no - 7'd1);   // C2
    wire       cur_last_col = cur_packed || (cur_c0_next >= {1'b0, no});

    always @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            cur_r0 <= 7'd0; cur_c0 <= 7'd0; cur_rit <= 3'd0;
        end else if (accept) begin
            cur_r0 <= 7'd0; cur_c0 <= 7'd0; cur_rit <= 3'd0;
        end else if (top_rv) begin
            if (cur_rit == 3'd7) begin
                cur_rit <= 3'd0;
                if (cur_last_col) begin
                    cur_c0 <= 7'd0;
                    cur_r0 <= cur_r0 + 7'd8;
                end else
                    cur_c0 <= cur_c0 + 7'd8;
            end else
                cur_rit <= cur_rit + 3'd1;
        end
    end

    // ---------------- stage 0: split row in two halves ----------------------
    reg        hold_v;
    reg [95:0] hold_data;
    reg [6:0]  hold_r0, hold_c0;
    reg [2:0]  hold_rit;

    always @(posedge clk or negedge rst_n) begin
        if (!rst_n)      hold_v <= 1'b0;
        else if (accept) hold_v <= 1'b0;
        else             hold_v <= top_rv;
    end
    wire clk_hold;                                          // POWER (v5g): ICG instead of a hold mux
    ca_icg u_icg_hold (.clk(clk), .en(top_rv), .gclk(clk_hold));
    always @(posedge clk_hold) begin
        begin
            hold_data <= top_res[191:96];
            hold_r0   <= cur_r0;
            hold_c0   <= cur_c0;
            hold_rit  <= cur_rit;
        end
    end

    wire        s0_v    = top_rv | hold_v;
    wire        s0_half = hold_v;
    // TIMING (v3): hold_v selected all 96 data bits of the 4 quantisers (one flop, fan-out ~100, then
    // the 24x8 multiplier).  Each quantiser lane now has its own copy of hold_v ((* keep *) so synthesis
    // does not merge the identical copies back into one flop).
    reg  [3:0]  hold_vq;
    (* keep *)
    always @(posedge clk or negedge rst_n) begin
        if (!rst_n)      hold_vq <= 4'b0000;
        else if (accept) hold_vq <= 4'b0000;
        else             hold_vq <= {4{top_rv}};
    end
    wire [95:0] s0_data;
    genvar li;
    generate
        for (li = 0; li < 4; li = li + 1) begin : g_s0
            assign s0_data[24*li +: 24] = hold_vq[li] ? hold_data[24*li +: 24] : top_res[24*li +: 24];
        end
    endgenerate
    wire [6:0]  s0_r0   = hold_v ? hold_r0  : cur_r0;
    wire [6:0]  s0_c0   = hold_v ? hold_c0  : cur_c0;
    wire [2:0]  s0_rit  = hold_v ? hold_rit : cur_rit;

    reg        p1_v, p1_half, p2_v, p2_half;
    reg [6:0]  p1_r0, p1_c0, p2_r0, p2_c0;
    reg [2:0]  p1_rit, p2_rit;
    // POWER (v5g): M / s are latched by the controller at the accept edge; the quantisers copy them in
    // the next cycle only (cfg_ld), and their stages / the position pipeline only when a value moves.
    reg cfg_ld;
    always @(posedge clk or negedge rst_n)
        if (!rst_n) cfg_ld <= 1'b0;
        else        cfg_ld <= accept;

    // ---------------- 4 quantisers (2 stages) -------------------------------
    wire [31:0] qword;
    genvar gi;
    generate
        for (gi = 0; gi < 4; gi = gi + 1) begin : g_q
            ca_quant u_q (
                .clk(clk),
                .acc(s0_data[24*gi +: 24]),
                .m(m), .s(s),
                .en_cfg(cfg_ld), .en1(s0_v), .en2(p1_v),
                .q(qword[8*gi +: 8])
            );
        end
    endgenerate

    // ---------------- position pipeline (aligned with the 2 stages) ---------

    always @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            p1_v <= 1'b0; p2_v <= 1'b0;
        end else if (accept) begin
            p1_v <= 1'b0; p2_v <= 1'b0;
        end else begin
            p1_v <= s0_v;
            p2_v <= p1_v;
        end
    end
    wire clk_p1, clk_p2;
    ca_icg u_icg_p1 (.clk(clk), .en(s0_v), .gclk(clk_p1));
    ca_icg u_icg_p2 (.clk(clk), .en(p1_v), .gclk(clk_p2));
    always @(posedge clk_p1) begin p1_half <= s0_half; p1_r0 <= s0_r0; p1_c0 <= s0_c0; p1_rit <= s0_rit; end
    always @(posedge clk_p2) begin p2_half <= p1_half; p2_r0 <= p1_r0; p2_c0 <= p1_c0; p2_rit <= p1_rit; end

    // ---------------- word packer / address / mask (stage 2) ----------------
    // C2: packed tile -> tile row 0, column origin 8*(7-k); otherwise tile row 7-k, column origin C0
    wire       p2_packed = (no[2:0] == 3'd1) && (no != 7'd1) && (p2_r0 == no - 7'd1);
    wire [2:0] p2_trow = p2_packed ? 3'd0 : ~p2_rit;   // exit k is tile row 7-k (downward drain)
    wire [6:0] p2_c    = p2_packed ? {1'b0, ~p2_rit, 3'b000} : p2_c0;
    wire [6:0] row    = p2_r0 | {4'b0000, p2_trow};    // R0 is a multiple of 8
    wire       row_ok = ({1'b0, row} < {1'b0, no});
    wire [7:0] cbase  = {1'b0, p2_c} + (p2_half ? 8'd4 : 8'd0);

    wire [3:0] mask;
    genvar gm;
    generate
        for (gm = 0; gm < 4; gm = gm + 1) begin : g_mask
            assign mask[gm] = row_ok & ((cbase + gm) < {1'b0, no});
        end
    endgenerate

    assign aux_wdata = qword;                           // {pix3,pix2,pix1,pix0}
    assign aux_wmask = mask;
    assign aux_we    = p2_v & (|mask);
    // 64 + 128*(band&1) + (row&7)*16 + C0/4 + half
    assign aux_waddr = 9'd64
                     + (p2_r0[3] ? 9'd128 : 9'd0)
                     + {2'b00, p2_trow, 4'b0000}
                     + {4'b0000, p2_c[6:2]}
                     + {8'b0, p2_half};

    // ---------------- band complete -----------------------------------------
    wire last_col2 = p2_packed || ({1'b0, p2_c0} + 8'd8 >= {1'b0, no});
    wire band_end  = p2_v & p2_half & (p2_rit == 3'd7) & last_col2;

    always @(posedge clk or negedge rst_n) begin
        if (!rst_n)      band_done_set <= 2'b00;
        else if (accept) band_done_set <= 2'b00;
        else             band_done_set <= band_end ? (p2_r0[3] ? 2'b10 : 2'b01) : 2'b00;
    end
endmodule

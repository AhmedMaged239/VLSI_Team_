// =====================================================================================================
// ca_loader.v  --  Array Feeder: window steps -> 2 x 8 skewed pixel lanes + 1 weight stream
// -----------------------------------------------------------------------------------------------------
// TWO PIXEL CHAINS.  The controller sends ONE step per cycle with three fields (lane-0 timing):
//      stream A : pixel I[a_row][a_col] for chain A (a_valid, a_packed)
//      stream B : pixel I[b_row][b_col] for chain B (b_valid, b_packed)
//      weight   : W[w_index] with its first / last bits and the chain its pixel is on (w_chain)
// One "stream" is one kernel row of one tile; streams alternate between the chains, so two kernel rows
// can be in the array at once.  At most one stream carries a weight in a cycle (controller rule I1).
//
// The whole step is delayed through a chain: stage 0 = the step now, stage k = the step k cycles old
// (registered, stages 1..7).
//      chain A lane r (requester r)     works on stage r, field A : row = a_row + r, column = a_col
//      chain B lane r (requester 8 + r) works on stage r, field B : row = b_row + r, column = b_col
//      weight path works on stage 7     : lane 0's pixel v and weight u = v meet 7 hops later
// Both chains use exactly the timing of the one-chain design, so the pixel / weight alignment of every
// stream is unchanged: PE(r, c) multiplies W[i][u] with I[R0+r+i][C0+c+u] on the stream's chain.
//
// CYCLE TIMING of a step that arrives in cycle t (SRAM read data is valid ONE cycle only):
//      cycle t + r      lane r : decide the read and the bank port                         (comb from stage r)
//      cycle t + r + 1  lane r : (bank, address) on the SRAM pins, from registers (D2)
//      cycle t + r + 2  lane r : the word is on the SRAM output; captured raw at the next edge
//      cycle t + r + 3  lane r : select bank / port / byte from the captured word; pixel to the array
//      cycle t + 7      weight : decide the AUX read of word (k >> 2) when k & 3 == 0     (comb from stage 7)
//      cycle t + 8      weight : AUX read request on the pins, from registers (W1)
//      cycle t + 9      weight : the word is on the AUX output; captured at the next edge
//      cycle t + 10     weight : select byte (k & 3); weight_to_array / valid / first / last / chain
// Pixel lanes and weight path are both 2 cycles later than in the unregistered version, so they stay
// aligned and the array sees exactly the same values (a job takes 2 cycles longer).
//
// TIMING (v3): why the two register stages
//   * SRAM capture: the SRAM drives its read data after the FALLING edge, so a path from the SRAM output
//     gets only half a cycle.  It used to carry long wires to all 16 lanes plus the bank / port / byte
//     multiplexers (run cgtd_18: worst path of the chip, effective period = CP/2 + 7 ns).  Now the raw
//     word goes straight into a register; the multiplexers and the long wires run in the next, full cycle.
//   * D2: loader_port0_read_enable is the input side's p0_busy, which reaches the in_ready output (output
//     delay 20 % of the period).  Computed combinationally it made in_ready the second-worst path
//     (cgtd_18: effective period = 0.2 CP + 12 ns).  Now every SRAM request comes from a flip-flop.
//
// PIXEL LANE (pixel (y, x)):
//   * outside the image (y >= N or x >= N) or field not valid: no read, the lane sends 0 (such pixels
//     only feed output pixels that are discarded)
//   * x & 3 == 0: a new 32-bit word is needed: read it.  The word is kept in a 32-bit lane register
//     for the next 3 pixels, so only one read per 4 pixels.  Windows start word-aligned (C0 % 8 == 0).
//   * bank = (y + 2*(y >> 2)) & 3, word address = {y[5:2], x[5:2]}, byte = x & 3 (same map as the input side)
//   * PACKED field (C2, the one-row last band): every lane reads the SAME image row y = row and lane r
//     reads column x = col + 8r, so array row r computes output columns 8r .. 8r+7 of that row.
//
// BANK PORT ALLOCATION: up to 16 lanes may want a word in the same cycle.  The bank map together with the
//   controller's stream-gap rule (I7) keeps it at <= 2 lanes per bank (exhaustive count over every N, K,
//   tile shape and allowed gap; and the simulation-only check at the end of this file).
//   Lowest requester -> port 1, next requester -> port 0, as log-depth one-hot logic (not a counting
//   loop), registered (D2) before it reaches the SRAM pins and the input side's p0_busy.
//
// WEIGHT FETCHER: the weight index runs 0 .. K*K-1 across the kernel rows of a tile and restarts at 0
//   for the next tile, so a new AUX word is needed exactly when k & 3 == 0; other bytes come from the
//   32-bit weight word register.  weight_read_* must win AUX port 1 over the output side (the array
//   cannot pause); in conv_accel: aux_port1_read_enable = weight_read_enable | (output-side read).
//
// Flip-flops: chain 7 x 44 = 308, D2 requests 72 + lane bookkeeping 112, SRAM capture 256 + 8,
//   D3 lane bookkeeping 112, lanes 16 x (32 word + 7 control) = 624, weight 26 + 39 = 65.  Total 1,557.
// =====================================================================================================
module ca_loader (
    input  wire         clk,
    input  wire         rst_n,
    // ---- step from the controller (one per cycle)
    input  wire         a_valid,               // chain A stream
    input  wire [6:0]   a_row,                 //   R0 + i (row for lane 0)
    input  wire [6:0]   a_col,                 //   C0 + v (column for every lane)
    input  wire         a_packed,              //   C2: lane r reads row + 0, column + 8r
    input  wire         b_valid,               // chain B stream
    input  wire [6:0]   b_row,
    input  wire [6:0]   b_col,
    input  wire         b_packed,
    input  wire         w_valid,               // a weight this cycle
    input  wire [7:0]   w_index,               //   i*K + v (running count, 0 .. K*K-1)
    input  wire         w_first,               //   first MAC of the tile
    input  wire         w_last,                //   last MAC of the tile
    input  wire         w_chain,               //   0: chain A, 1: chain B
    input  wire [6:0]   latched_image_size_N,  // N of the current job
    // ---- image banks IMG0..3: read requests (bank b at [8b +: 8] / [b], registered), data back one cycle later
    output reg  [3:0]   loader_port1_read_enable,
    output reg  [31:0]  loader_port1_read_address,
    output reg  [3:0]   loader_port0_read_enable,   // also the input side's p0_busy
    output reg  [31:0]  loader_port0_read_address,
    input  wire [127:0] image_bank_port1_read_data, // bank b at [32b +: 32], valid the cycle after the read
    input  wire [127:0] image_bank_port0_read_data,
    // ---- AUX port 1: weight words
    output wire         weight_read_enable,
    output wire [5:0]   weight_read_address,
    input  wire [31:0]  aux_port1_read_data,        // valid the cycle after the read
    // ---- to the array
    output wire [7:0]   weight_to_array,
    output wire         weight_valid,
    output wire         weight_first,
    output wire         weight_last,
    output wire         weight_chain,
    output wire [63:0]  pixels_to_array,            // chain A, lane r at bits 8r+7 .. 8r
    output wire [63:0]  pixels_b_to_array           // chain B, lane r at bits 8r+7 .. 8r
);
    // ================================================================ step delay chain
    // step = {stream A [43:28], stream B [27:12], weight [11:0]}                           (44 bits)
    //   stream field (16 bits) = {packed [15], valid [14], row [13:7], col [6:0]}
    //   weight field (12 bits) = {valid [11], index [10:3], first [2], last [1], chain [0]}
    wire [43:0]  step_pack = {a_packed, a_valid, a_row, a_col,
                              b_packed, b_valid, b_row, b_col,
                              w_valid, w_index, w_first, w_last, w_chain};
    reg  [307:0] chain_q;                           // stages 1..7: stage k at [44(k-1) +: 44]
    wire [351:0] stage_w = {chain_q, step_pack};    // stage k at [44k +: 44], stage 0 = step now

    always @(posedge clk or negedge rst_n) begin
        if (!rst_n) chain_q <= 308'd0;
        else        chain_q <= {chain_q[263:0], step_pack};
    end

    // ================================================================ lane decisions (combinational)
    // Requester q = 0..7: chain A lane q;  q = 8..15: chain B lane q-8.  Lane r uses stage r.
    reg [15:0]  l_ok;       // pixel inside the image and field valid (otherwise the lane sends 0)
    reg [15:0]  l_need;     // a new SRAM word must be read this cycle
    reg [31:0]  l_bank;     // 2 bits per requester
    reg [127:0] l_addr;     // 8 bits per requester
    reg [31:0]  l_sel;      // byte select = x & 3, 2 bits per requester
    reg [15:0]  fd;
    reg [6:0]   row, col;
    integer     q, r;
    always @(*) begin
        l_ok = 16'd0; l_need = 16'd0; l_bank = 32'd0; l_addr = 128'd0; l_sel = 32'd0;
        fd = 16'd0; row = 7'd0; col = 7'd0;
        for (q = 0; q < 16; q = q + 1) begin
            r   = q % 8;
            fd  = (q < 8) ? stage_w[44*r + 28 +: 16] : stage_w[44*r + 12 +: 16];
            // normal: lane r reads row + r, same column; packed (fd[15]): same row, column + 8r
            row = fd[13:7] + (fd[15] ? 7'd0 : r);   // image row of lane r (can pass N-1 on bottom tiles)
            col = fd[6:0]  + (fd[15] ? 8 * r : 0);  // image column (can pass N-1 on right tiles; <= 78)
            l_ok[q]            = fd[14] && (row < latched_image_size_N) && (col < latched_image_size_N);
            l_need[q]          = l_ok[q] && (col[1:0] == 2'd0);
            l_bank[2*q +: 2]   = row[1:0] + {row[2], 1'b0};           // (y + 2*(y>>2)) & 3
            l_addr[8*q +: 8]   = {row[5:2], col[5:2]};                // (y>>2)*16 + (x>>2)
            l_sel[2*q +: 2]    = col[1:0];
        end
    end

    // ================================================================ bank port allocation (combinational)
    // Lowest requester of a bank -> port 1, second-lowest -> port 0 (a third cannot happen; the
    // simulation-only check at the end reports it).  Written as one-hot prefix logic (log depth) instead
    // of a counting loop: loader_port0_read_enable is the input side's p0_busy, which feeds in_ready (an
    // output port with a 5 ns output delay).  A 16-step counting chain here was the worst setup path of
    // run c2chain_d (-0.19 ns).  The function is the same as the counting loop for every input.
    //   req    : requesters that need a word from bank b this cycle
    //   first  : the lowest of req                    -> port 1
    //   rest   : req without first (two or more req)  -> port 0 is used exactly when rest != 0
    //   second : the lowest of rest                   -> port 0
    reg [15:0] l_p0;        // requester q got port 0
    reg [15:0] req, first, rest, second;
    reg [3:0]  a_p1_en, a_p0_en;        // allocation result (registered below, D2)
    reg [31:0] a_p1_addr, a_p0_addr;
    integer    b, p;
    always @(*) begin
        a_p1_en = 4'd0;  a_p1_addr = 32'd0;
        a_p0_en = 4'd0;  a_p0_addr = 32'd0;
        l_p0 = 16'd0;
        req = 16'd0; first = 16'd0; rest = 16'd0; second = 16'd0;
        for (b = 0; b < 4; b = b + 1) begin
            for (p = 0; p < 16; p = p + 1)
                req[p] = l_need[p] && (l_bank[2*p +: 2] == b);
            // requester p is the lowest if no requester below it is set (mask of bits 0 .. p-1)
            for (p = 0; p < 16; p = p + 1)
                first[p] = req[p] && !(|(req & ((16'd1 << p) - 16'd1)));
            rest = req & ~first;
            for (p = 0; p < 16; p = p + 1)
                second[p] = rest[p] && !(|(rest & ((16'd1 << p) - 16'd1)));
            a_p1_en[b] = |req;
            a_p0_en[b] = |rest;
            // one-hot select: AND-OR of the addresses (at most one bit of first / second is set)
            for (p = 0; p < 16; p = p + 1) begin
                a_p1_addr[8*b +: 8] = a_p1_addr[8*b +: 8] | ({8{first[p]}}  & l_addr[8*p +: 8]);
                a_p0_addr[8*b +: 8] = a_p0_addr[8*b +: 8] | ({8{second[p]}} & l_addr[8*p +: 8]);
            end
            l_p0 = l_p0 | second;
        end
    end

    // ================================================================ D2: registered SRAM requests
    // The SRAM pins (and the input side's p0_busy) are driven straight from these flip-flops.  The lane
    // bookkeeping moves along with them (d2_*), and once more (d3_*) to meet the captured SRAM word.
    reg [15:0] d2_ok, d2_need, d2_p0;
    reg [31:0] d2_bank, d2_sel;
    always @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            loader_port1_read_enable <= 4'd0;  loader_port0_read_enable <= 4'd0;
            d2_ok <= 16'd0;  d2_need <= 16'd0;  d2_p0 <= 16'd0;
        end else begin
            loader_port1_read_enable <= a_p1_en;  loader_port0_read_enable <= a_p0_en;
            d2_ok <= l_ok;  d2_need <= l_need;  d2_p0 <= l_p0;
        end
    end
    always @(posedge clk) begin
        loader_port1_read_address <= a_p1_addr;  loader_port0_read_address <= a_p0_addr;
        d2_bank <= l_bank;  d2_sel <= l_sel;
    end

    // ================================================================ SRAM output capture
    // The raw 32-bit words of every bank and port are registered at the rising edge after they appear
    // (only the half-cycle wire from the macro to this register remains).  A word is captured only when
    // that bank port was read (p*_rd_q), so the registers can be clock-gated; the lanes use a captured
    // word only in the cycle right after a read of it (fetch_q), so the held value is never used stale.
    reg [3:0]   p1_rd_q, p0_rd_q;       // bank b was read last cycle: its word is on the SRAM output now
    reg [127:0] img_p1_q, img_p0_q;     // captured words, bank b at [32b +: 32]
    reg [15:0]  d3_ok, d3_need, d3_p0;
    reg [31:0]  d3_bank, d3_sel;
    integer     cbk;
    always @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            p1_rd_q <= 4'd0;  p0_rd_q <= 4'd0;
            d3_ok <= 16'd0;  d3_need <= 16'd0;  d3_p0 <= 16'd0;
        end else begin
            p1_rd_q <= loader_port1_read_enable;  p0_rd_q <= loader_port0_read_enable;
            d3_ok <= d2_ok;  d3_need <= d2_need;  d3_p0 <= d2_p0;
        end
    end
    always @(posedge clk) begin
        d3_bank <= d2_bank;  d3_sel <= d2_sel;
        for (cbk = 0; cbk < 4; cbk = cbk + 1) begin
            if (p1_rd_q[cbk]) img_p1_q[32*cbk +: 32] <= image_bank_port1_read_data[32*cbk +: 32];
            if (p0_rd_q[cbk]) img_p0_q[32*cbk +: 32] <= image_bank_port0_read_data[32*cbk +: 32];
        end
    end

    // ================================================================ 16 pixel lanes (data side)
    // Lane bookkeeping (from D3) registered in the capture cycle, used in the next cycle together with the
    // captured SRAM word.
    wire [127:0] lane_pixels;                       // requester q at [8q +: 8]
    assign pixels_to_array   = lane_pixels[63:0];
    assign pixels_b_to_array = lane_pixels[127:64];

    genvar g;
    generate
        for (g = 0; g < 16; g = g + 1) begin : g_lane
            reg         fetch_q;        // a word was read: it is in the capture register now
            reg         port0_q;        // ... through port 0 (else port 1)
            reg  [1:0]  bank_q;
            reg         ok_q;           // pixel inside the image
            reg  [1:0]  sel_q;          // byte of the word (x & 3)
            reg  [31:0] word_q;         // the lane's own copy of its current word

            wire [31:0] d1     = img_p1_q[32*bank_q +: 32];
            wire [31:0] d0     = img_p0_q[32*bank_q +: 32];
            wire [31:0] fresh  = port0_q ? d0 : d1;
            wire [31:0] word   = fetch_q ? fresh : word_q;

            assign lane_pixels[8*g +: 8] = ok_q ? word[8*sel_q +: 8] : 8'd0;

            always @(posedge clk or negedge rst_n) begin
                if (!rst_n) begin
                    fetch_q <= 1'b0; port0_q <= 1'b0; bank_q <= 2'd0; ok_q <= 1'b0; sel_q <= 2'd0;
                end else begin
                    fetch_q <= d3_need[g];
                    port0_q <= d3_p0[g];
                    bank_q  <= d3_bank[2*g +: 2];
                    ok_q    <= d3_ok[g];
                    sel_q   <= d3_sel[2*g +: 2];
                end
            end
            always @(posedge clk) begin
                if (fetch_q) word_q <= fresh;       // keep the word for the next 3 pixels
            end
        end
    endgenerate

    // ================================================================ weight fetcher (stage 7)
    wire [11:0] dw      = stage_w[44*7 +: 12];
    wire        w_step  = dw[11];                           // a weight in this step
    wire        w_need  = w_step && (dw[4:3] == 2'd0);      // k & 3 == 0: new AUX word

    // W1 (same stage as D2): the AUX read request comes from flip-flops; W2: the word is on the AUX output
    reg  [12:0] w1_q, w2_q;                                 // {need, step, index[7:0], first, last, chain}
    always @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin w1_q <= 13'd0;  w2_q <= 13'd0; end
        else        begin w1_q <= {w_need, dw};  w2_q <= w1_q; end
    end
    assign weight_read_enable  = w1_q[12];
    assign weight_read_address = w1_q[12] ? w1_q[10:5] : 6'd0;    // k >> 2

    // The AUX word is captured straight into the weight word register (no multiplexer in the
    // half-cycle path); it is used from the next cycle on, together with the weight controls.
    reg         wvalid_q, wfirst_q, wlast_q, wchain_q;
    reg  [1:0]  wsel_q;
    reg  [31:0] wword_q;

    always @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            wvalid_q <= 1'b0; wfirst_q <= 1'b0; wlast_q <= 1'b0; wchain_q <= 1'b0;
            wsel_q   <= 2'd0;
        end else begin
            wvalid_q <= w2_q[11];
            wfirst_q <= w2_q[11] && w2_q[2];
            wlast_q  <= w2_q[11] && w2_q[1];
            wchain_q <= w2_q[11] && w2_q[0];
            wsel_q   <= w2_q[4:3];                          // k & 3
        end
    end
    always @(posedge clk) begin
        if (w2_q[12]) wword_q <= aux_port1_read_data;       // the word read last cycle
    end

    assign weight_to_array = wvalid_q ? wword_q[8*wsel_q +: 8] : 8'd0;
    assign weight_valid    = wvalid_q;
    assign weight_first    = wfirst_q;
    assign weight_last     = wlast_q;
    assign weight_chain    = wchain_q;

    // ================================================================ simulation-only check
    // A third requester on one bank in one cycle would silently lose a read: report it loudly.
    // synopsys translate_off
    integer cb, cr, cn;
    always @(posedge clk) begin
        if (rst_n) begin
            for (cb = 0; cb < 4; cb = cb + 1) begin
                cn = 0;
                for (cr = 0; cr < 16; cr = cr + 1)
                    if (l_need[cr] && (l_bank[2*cr +: 2] == cb)) cn = cn + 1;
                if (cn > 2) $display("ca_loader ERROR: %0d lanes read bank %0d in one cycle (t=%0t)", cn, cb, $time);
            end
        end
    end
    // synopsys translate_on
endmodule

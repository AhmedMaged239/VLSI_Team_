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
//      cycle t + r      lane r : decide the read, present (bank, address) to the SRAM      (comb from stage r)
//      cycle t + r + 1  lane r : the word is on the SRAM output; select byte (x & 3); pixel to the array
//      cycle t + 7      weight : read AUX word (k >> 2) when k & 3 == 0                    (comb from stage 7)
//      cycle t + 8      weight : select byte (k & 3); weight_to_array / valid / first / last / chain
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
//   loop): loader_port0_read_enable is also the input side's p0_busy, which reaches in_ready.
//
// WEIGHT FETCHER: the weight index runs 0 .. K*K-1 across the kernel rows of a tile and restarts at 0
//   for the next tile, so a new AUX word is needed exactly when k & 3 == 0; other bytes come from the
//   32-bit weight word register.  weight_read_* must win AUX port 1 over the output side (the array
//   cannot pause); in conv_accel: aux_port1_read_enable = weight_read_enable | (output-side read).
//
// Flip-flops: chain 7 x 44 = 308, lanes 16 x (32 word + 7 control) = 624, weight 32 + 7 = 39.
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
    // ---- image banks IMG0..3: read requests (bank b at [8b +: 8] / [b]), data back one cycle later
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
    output wire [63:0]  pixels_b_to_array,          // chain B, lane r at bits 8r+7 .. 8r
    output wire         pixels_active               // POWER (v11): pixels may be moving in the array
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

    // POWER (v11): activity window for the array's pixel registers.  A step with any valid field opens
    // a 63-cycle window; a step's pixels enter the array >= 4 cycles later and its last MAC (row 7,
    // pixel 7 hops old) is < 30 cycles later, so every pixel that a MAC uses moved with the clock on.
    reg [5:0] act_cnt;
    always @(posedge clk or negedge rst_n) begin
        if (!rst_n)                          act_cnt <= 6'd0;
        else if (a_valid | b_valid | w_valid) act_cnt <= 6'd63;
        else if (act_cnt != 6'd0)            act_cnt <= act_cnt - 6'd1;
    end
    assign pixels_active = (act_cnt != 6'd0);

    // POWER (v11): the whole loader pipeline (step chain, lane decisions, SRAM requests, lane and weight
    // bookkeeping) is clocked only while a step is in it: a step now, or inside the 63-cycle window.
    // The pipeline is < 20 cycles deep, so when the window closes every valid bit in it is already 0.
    wire clk_ld;
    ca_icg u_icg_ld (.clk(clk), .en(a_valid | b_valid | w_valid | pixels_active), .gclk(clk_ld));

    always @(posedge clk_ld or negedge rst_n) begin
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

    // ================================================================ D1: registered lane decisions
    // TIMING PIPELINE.  The decisions above start at latched_image_size_N (16 compares) and the
    // allocation below is a 16-wide prefix: together they were the worst path of the chip (they reach
    // the SRAM pins, p0_busy and in_ready).  Two register stages split it:
    //   D1 = lane decisions,  D2 = SRAM requests (enables / addresses) and the lane bookkeeping.
    // Every pixel lane AND the weight path are delayed by the same 2 cycles, so the pixel / weight
    // alignment in the array is unchanged; a job only takes 2 cycles longer.
    reg [15:0]  d1_ok, d1_need;
    reg [31:0]  d1_bank, d1_sel;
    reg [127:0] d1_addr;
    always @(posedge clk_ld or negedge rst_n) begin
        if (!rst_n) begin d1_ok <= 16'd0; d1_need <= 16'd0; end
        else        begin d1_ok <= l_ok;  d1_need <= l_need; end
    end
    always @(posedge clk_ld) begin
        d1_bank <= l_bank; d1_sel <= l_sel; d1_addr <= l_addr;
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
    reg [3:0]  a_p1_en, a_p0_en;
    reg [31:0] a_p1_addr, a_p0_addr;
    integer    b, p;
    always @(*) begin
        a_p1_en = 4'd0;  a_p1_addr = 32'd0;
        a_p0_en = 4'd0;  a_p0_addr = 32'd0;
        l_p0 = 16'd0;
        req = 16'd0; first = 16'd0; rest = 16'd0; second = 16'd0;
        for (b = 0; b < 4; b = b + 1) begin
            for (p = 0; p < 16; p = p + 1)
                req[p] = d1_need[p] && (d1_bank[2*p +: 2] == b);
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
                a_p1_addr[8*b +: 8] = a_p1_addr[8*b +: 8] | ({8{first[p]}}  & d1_addr[8*p +: 8]);
                a_p0_addr[8*b +: 8] = a_p0_addr[8*b +: 8] | ({8{second[p]}} & d1_addr[8*p +: 8]);
            end
            l_p0 = l_p0 | second;
        end
    end

    // ================================================================ D2: registered SRAM requests
    // loader_port0_read_enable (= the input side's p0_busy) is now a flip-flop output.
    reg [15:0] d2_ok, d2_need, d2_p0;
    reg [31:0] d2_bank, d2_sel;
    always @(posedge clk_ld or negedge rst_n) begin
        if (!rst_n) begin
            loader_port1_read_enable <= 4'd0; loader_port0_read_enable <= 4'd0;
            d2_ok <= 16'd0; d2_need <= 16'd0; d2_p0 <= 16'd0;
        end else begin
            loader_port1_read_enable <= a_p1_en; loader_port0_read_enable <= a_p0_en;
            d2_ok <= d1_ok; d2_need <= d1_need; d2_p0 <= l_p0;
        end
    end
    always @(posedge clk_ld) begin
        loader_port1_read_address <= a_p1_addr; loader_port0_read_address <= a_p0_addr;
        d2_bank <= d1_bank; d2_sel <= d1_sel;
    end

    // ================================================================ SRAM output capture (idea B)
    // The SRAM drives its read data after the FALLING edge and holds it only until just after the next
    // rising edge, so that path gets half a cycle.  It used to carry the long wires to all 16 lanes plus
    // the bank / port / byte muxes.  Now the raw words go straight into registers (one per SRAM output
    // bit, placed next to the macro); the muxes and the long wires run in the NEXT cycle, a full cycle.
    // Cost: one more cycle for every lane and for the weight path (they stay aligned).
    wire [127:0] img_p1_q, img_p0_q;    // image banks, port 1 / port 0 (bank b at [32b +: 32])
    // POWER (v11): each bank/port capture register is clocked only after a read of that port.
    // The read enable is a register: the SRAM samples it at the END of the cycle it is high, the word
    // comes after the next falling edge and is captured one rising edge later -> gate with the enable
    // delayed by one cycle.
    reg [3:0] rd1_q, rd0_q;
    always @(posedge clk_ld or negedge rst_n) begin
        if (!rst_n) begin rd1_q <= 4'd0; rd0_q <= 4'd0; end
        else        begin rd1_q <= loader_port1_read_enable; rd0_q <= loader_port0_read_enable; end
    end
    genvar cb_g;
    generate
        for (cb_g = 0; cb_g < 4; cb_g = cb_g + 1) begin : g_cap
            wire clk_c1, clk_c0;
            ca_icg u_icg_c1 (.clk(clk), .en(rd1_q[cb_g]), .gclk(clk_c1));
            ca_icg u_icg_c0 (.clk(clk), .en(rd0_q[cb_g]), .gclk(clk_c0));
            reg [31:0] cap1_q, cap0_q;      // one register per bank and port (one driver each)
            always @(posedge clk_c1) cap1_q <= image_bank_port1_read_data[32*cb_g +: 32];
            always @(posedge clk_c0) cap0_q <= image_bank_port0_read_data[32*cb_g +: 32];
            assign img_p1_q[32*cb_g +: 32] = cap1_q;
            assign img_p0_q[32*cb_g +: 32] = cap0_q;
        end
    endgenerate
    // lane bookkeeping one more cycle late (D3), to meet the registered word
    reg [15:0] d3_ok, d3_need, d3_p0;
    reg [31:0] d3_bank, d3_sel;
    always @(posedge clk_ld or negedge rst_n) begin
        if (!rst_n) begin d3_ok <= 16'd0; d3_need <= 16'd0; d3_p0 <= 16'd0; end
        else        begin d3_ok <= d2_ok; d3_need <= d2_need; d3_p0 <= d2_p0; end
    end
    always @(posedge clk_ld) begin
        d3_bank <= d2_bank; d3_sel <= d2_sel;
    end

    // ================================================================ 16 pixel lanes (data side)
    // Registered in the read cycle, used in the next cycle together with the SRAM output.
    wire [127:0] lane_pixels;                       // requester q at [8q +: 8]
    assign pixels_to_array   = lane_pixels[63:0];
    assign pixels_b_to_array = lane_pixels[127:64];

    genvar g;
    generate
        for (g = 0; g < 16; g = g + 1) begin : g_lane
            reg         fetch_q;        // a word was read last cycle: it is on the SRAM output now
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

            always @(posedge clk_ld or negedge rst_n) begin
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
            // POWER (v11): the 32 word flops are clocked only when a new word arrives (ICG, no hold mux)
            wire clk_word;
            ca_icg u_icg_word (.clk(clk), .en(fetch_q), .gclk(clk_word));
            always @(posedge clk_word) word_q <= fresh;   // keep the word for the next 3 pixels
        end
    endgenerate

    // ================================================================ weight fetcher (stage 7)
    wire [11:0] dw      = stage_w[44*7 +: 12];
    wire        w_step  = dw[11];                           // a weight in this step
    wire        w_need  = w_step && (dw[4:3] == 2'd0);      // k & 3 == 0: new AUX word

    // W1, W2: the same 2-cycle delay as the pixel lanes (D1, D2)
    reg  [12:0] w1_q, w2_q;                                 // {need, step, index, first, last, chain}
    always @(posedge clk_ld or negedge rst_n) begin
        if (!rst_n) begin w1_q <= 13'd0; w2_q <= 13'd0; end
        else        begin w1_q <= {w_need, dw}; w2_q <= w1_q; end
    end
    wire        w2_need = w2_q[12];
    wire        w2_step = w2_q[11];
    wire [7:0]  w2_idx  = w2_q[10:3];

    assign weight_read_enable  = w2_need;
    assign weight_read_address = w2_need ? w2_idx[7:2] : 6'd0;  // k >> 2

    // AUX read data captured on the rising edge (idea B), the weight controls one more cycle late (W3)
    reg  [31:0] aux_q;
    reg  [12:0] w3_q;
    // POWER (v11): captured only after a weight read (the AUX samples w2_need at the end of its cycle,
    // the word is captured one edge later: enable = w2_need one cycle late = w3_need)
    wire clk_auxq;
    ca_icg u_icg_auxq (.clk(clk), .en(w3_q[12]), .gclk(clk_auxq));
    always @(posedge clk_auxq) aux_q <= aux_port1_read_data;
    always @(posedge clk_ld or negedge rst_n) begin
        if (!rst_n) w3_q <= 13'd0;
        else        w3_q <= w2_q;
    end
    wire        w3_need = w3_q[12];
    wire        w3_step = w3_q[11];
    wire [7:0]  w3_idx  = w3_q[10:3];

    reg         wfetch_q, wvalid_q, wfirst_q, wlast_q, wchain_q;
    reg  [1:0]  wsel_q;
    reg  [31:0] wword_q;
    wire [31:0] wword = wfetch_q ? aux_q : wword_q;

    always @(posedge clk_ld or negedge rst_n) begin
        if (!rst_n) begin
            wfetch_q <= 1'b0; wvalid_q <= 1'b0; wfirst_q <= 1'b0; wlast_q <= 1'b0; wchain_q <= 1'b0;
            wsel_q   <= 2'd0;
        end else begin
            wfetch_q <= w3_need;
            wvalid_q <= w3_step;
            wfirst_q <= w3_step && w3_q[2];
            wlast_q  <= w3_step && w3_q[1];
            wchain_q <= w3_step && w3_q[0];
            wsel_q   <= w3_idx[1:0];                        // k & 3
        end
    end
    wire clk_wword;                                         // POWER (v11): ICG instead of a hold mux
    ca_icg u_icg_wword (.clk(clk), .en(wfetch_q), .gclk(clk_wword));
    always @(posedge clk_wword) wword_q <= aux_q;

    assign weight_to_array = wvalid_q ? wword[8*wsel_q +: 8] : 8'd0;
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
                    if (d1_need[cr] && (d1_bank[2*cr +: 2] == cb)) cn = cn + 1;
                if (cn > 2) $display("ca_loader ERROR: %0d lanes read bank %0d in one cycle (t=%0t)", cn, cb, $time);
            end
        end
    end
    // synopsys translate_on
endmodule

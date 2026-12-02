// =====================================================================================================
// ca_loader.v  --  Array Feeder: window steps -> 8 skewed pixel lanes + 1 weight stream
// -----------------------------------------------------------------------------------------------------
// The controller sends ONE descriptor (a "window step") per cycle, describing what lane 0 needs now:
//      pixel I[step_image_row][step_image_col]  and, if step_uses_weight, weight W[step_weight_index].
// Instead of 8 separate skew shift registers, the whole descriptor is delayed through a chain:
//      stage 0 = the step now, stage k = the step k cycles old (registered, stages 1..7)
//      lane r      works on stage r  : row = step_image_row + r, column = step_image_col
//      weight path works on stage 7  : lane 0's pixel v and weight u = v meet 7 hops later
//
// CYCLE TIMING of one descriptor that arrives in cycle t (SRAM read data is valid ONE cycle only):
//      cycle t + r      lane r : decide the read, present (bank, address) to the SRAM      (comb from stage r)
//      cycle t + r + 1  lane r : the word is on the SRAM output; select byte (x & 3); pixels_to_array[r]
//      cycle t + 7      weight : read AUX word (k >> 2) when k & 3 == 0                    (comb from stage 7)
//      cycle t + 8      weight : select byte (k & 3); weight_to_array / valid / first / last
//   Pixels and weight are consumed by the array registers at the edge that ends those cycles.
//   Consequence (checked against the Python model): PE(r, c) multiplies W[i][u] with I[R0+r+i][C0+c+u].
//
// PIXEL LANE r (pixel (y, x) = (step_image_row + r, step_image_col)):
//   * outside the image (y >= N or x >= N) or step not valid: no read, the lane sends 0 (such pixels
//     only feed output pixels that are discarded)
//   * x & 3 == 0: a new 32-bit word is needed: read it.  The word is kept in a 32-bit lane register
//     for the next 3 pixels, so only one read per 4 pixels.  Windows start word-aligned (C0 % 8 == 0).
//   * bank = (y + (y >> 2)) & 3, word address = {y[5:2], x[5:2]}, byte = x & 3 (same map as the input side)
//
// BANK PORT ALLOCATION: up to 8 lanes may want a word in the same cycle.  With the swizzled bank map
//   at most 2 lanes hit one bank (checked for every N, K and tile gap with the Python model, and by the
//   simulation-only check at the end of this file).  Lowest lane -> port 1, next lane -> port 0.
//   loader_port0_read_enable is also the input side's p0_busy: it makes the input side wait.
//
// WEIGHT FETCHER: the weight index runs 0 .. K*K-1 across the kernel rows of a tile and restarts at 0
//   for the next tile, so a new AUX word is needed exactly when k & 3 == 0; other bytes come from the
//   32-bit weight word register.  weight_read_* must win AUX port 1 over the output side (the array
//   cannot pause); in conv_accel: aux_port1_read_enable = weight_read_enable | (output-side read).
//
// Flip-flops: chain 7 x 26 = 182, lanes 8 x (32 word + 7 control) = 312, weight 32 + 6 = 38.
// =====================================================================================================
module ca_loader (
    input  wire         clk,
    input  wire         rst_n,
    // ---- window step from the controller (one per cycle)
    input  wire         step_valid,
    input  wire [6:0]   step_image_row,        // R0 + i       (row for lane 0)
    input  wire [6:0]   step_image_col,        // C0 + v       (column for every lane)
    input  wire         step_uses_weight,      // v < K
    input  wire [7:0]   step_weight_index,     // i*K + v      (running count, 0 .. K*K-1)
    input  wire         step_first,            // first MAC of the tile
    input  wire         step_last,             // last MAC of the tile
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
    output wire [63:0]  pixels_to_array             // lane r at bits 8r+7 .. 8r
);
    // ================================================================ descriptor delay chain
    // descriptor = {valid, row[6:0], col[6:0], uses_weight, weight_index[7:0], first, last}  (26 bits)
    //               [25]   [24:18]  [17:11]    [10]         [9:2]               [1]    [0]
    wire [25:0]  step_pack = {step_valid, step_image_row, step_image_col, step_uses_weight,
                              step_weight_index, step_first, step_last};
    reg  [181:0] chain_q;                           // stages 1..7: stage k at [26(k-1) +: 26]
    wire [207:0] stage_w = {chain_q, step_pack};    // stage k at [26k +: 26], stage 0 = step now

    always @(posedge clk or negedge rst_n) begin
        if (!rst_n) chain_q <= 182'd0;
        else        chain_q <= {chain_q[155:0], step_pack};
    end

    // ================================================================ lane decisions (combinational)
    // For every lane r, from stage r: is the pixel inside the image, is a word needed, where is it.
    reg [7:0]  l_ok;        // pixel inside the image and step valid (otherwise the lane sends 0)
    reg [7:0]  l_need;      // a new SRAM word must be read this cycle
    reg [15:0] l_bank;      // 2 bits per lane
    reg [63:0] l_addr;      // 8 bits per lane
    reg [15:0] l_sel;       // byte select = x & 3, 2 bits per lane
    reg [25:0] dd;
    reg [6:0]  row, col;
    integer    r;
    always @(*) begin
        l_ok = 8'd0; l_need = 8'd0; l_bank = 16'd0; l_addr = 64'd0; l_sel = 16'd0;
        dd = 26'd0; row = 7'd0; col = 7'd0;
        for (r = 0; r < 8; r = r + 1) begin
            dd  = stage_w[26*r +: 26];
            row = dd[24:18] + r;                    // image row of lane r (can pass N-1 on bottom tiles)
            col = dd[17:11];                        // image column (can pass N-1 on right tiles)
            l_ok[r]            = dd[25] && (row < latched_image_size_N) && (col < latched_image_size_N);
            l_need[r]          = l_ok[r] && (col[1:0] == 2'd0);
            l_bank[2*r +: 2]   = row[1:0] + row[3:2];                 // (y + (y>>2)) & 3
            l_addr[8*r +: 8]   = {row[5:2], col[5:2]};                // (y>>2)*16 + (x>>2)
            l_sel[2*r +: 2]    = col[1:0];
        end
    end

    // ================================================================ bank port allocation (combinational)
    // lowest requesting lane of a bank -> port 1, the next one -> port 0 (a third cannot happen)
    reg [7:0] l_p0;         // lane r got port 0
    reg [1:0] cnt;
    integer   b, q;
    always @(*) begin
        loader_port1_read_enable  = 4'd0;  loader_port1_read_address = 32'd0;
        loader_port0_read_enable  = 4'd0;  loader_port0_read_address = 32'd0;
        l_p0 = 8'd0;
        cnt  = 2'd0;
        for (b = 0; b < 4; b = b + 1) begin
            cnt = 2'd0;
            for (q = 0; q < 8; q = q + 1) begin
                if (l_need[q] && (l_bank[2*q +: 2] == b)) begin
                    if (cnt == 2'd0) begin
                        loader_port1_read_enable[b]        = 1'b1;
                        loader_port1_read_address[8*b +: 8] = l_addr[8*q +: 8];
                    end else if (cnt == 2'd1) begin
                        loader_port0_read_enable[b]        = 1'b1;
                        loader_port0_read_address[8*b +: 8] = l_addr[8*q +: 8];
                        l_p0[q]                            = 1'b1;
                    end
                    if (cnt != 2'd3) cnt = cnt + 2'd1;
                end
            end
        end
    end

    // ================================================================ 8 pixel lanes (data side)
    // Registered in the read cycle, used in the next cycle together with the SRAM output.
    genvar g;
    generate
        for (g = 0; g < 8; g = g + 1) begin : g_lane
            reg         fetch_q;        // a word was read last cycle: it is on the SRAM output now
            reg         port0_q;        // ... through port 0 (else port 1)
            reg  [1:0]  bank_q;
            reg         ok_q;           // pixel inside the image
            reg  [1:0]  sel_q;          // byte of the word (x & 3)
            reg  [31:0] word_q;         // the lane's own copy of its current word

            wire [31:0] d1     = image_bank_port1_read_data[32*bank_q +: 32];
            wire [31:0] d0     = image_bank_port0_read_data[32*bank_q +: 32];
            wire [31:0] fresh  = port0_q ? d0 : d1;
            wire [31:0] word   = fetch_q ? fresh : word_q;

            assign pixels_to_array[8*g +: 8] = ok_q ? word[8*sel_q +: 8] : 8'd0;

            always @(posedge clk or negedge rst_n) begin
                if (!rst_n) begin
                    fetch_q <= 1'b0; port0_q <= 1'b0; bank_q <= 2'd0; ok_q <= 1'b0; sel_q <= 2'd0;
                end else begin
                    fetch_q <= l_need[g];
                    port0_q <= l_p0[g];
                    bank_q  <= l_bank[2*g +: 2];
                    ok_q    <= l_ok[g];
                    sel_q   <= l_sel[2*g +: 2];
                end
            end
            always @(posedge clk) begin
                if (fetch_q) word_q <= fresh;       // keep the word for the next 3 pixels
            end
        end
    endgenerate

    // ================================================================ weight fetcher (stage 7)
    wire [25:0] dw      = stage_w[26*7 +: 26];
    wire        w_step  = dw[25] && dw[10];                 // valid step that carries a weight
    wire        w_need  = w_step && (dw[3:2] == 2'd0);      // k & 3 == 0: new AUX word

    assign weight_read_enable  = w_need;
    assign weight_read_address = w_need ? dw[9:4] : 6'd0;   // k >> 2

    reg         wfetch_q, wvalid_q, wfirst_q, wlast_q;
    reg  [1:0]  wsel_q;
    reg  [31:0] wword_q;
    wire [31:0] wword = wfetch_q ? aux_port1_read_data : wword_q;

    always @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            wfetch_q <= 1'b0; wvalid_q <= 1'b0; wfirst_q <= 1'b0; wlast_q <= 1'b0; wsel_q <= 2'd0;
        end else begin
            wfetch_q <= w_need;
            wvalid_q <= w_step;
            wfirst_q <= w_step && dw[1];
            wlast_q  <= w_step && dw[0];
            wsel_q   <= dw[3:2];                            // k & 3
        end
    end
    always @(posedge clk) begin
        if (wfetch_q) wword_q <= aux_port1_read_data;
    end

    assign weight_to_array = wvalid_q ? wword[8*wsel_q +: 8] : 8'd0;
    assign weight_valid    = wvalid_q;
    assign weight_first    = wfirst_q;
    assign weight_last     = wlast_q;

    // ================================================================ simulation-only check
    // A third lane on one bank in one cycle would silently lose a read: report it loudly.
    // synopsys translate_off
    integer cb, cr, cn;
    always @(posedge clk) begin
        if (rst_n) begin
            for (cb = 0; cb < 4; cb = cb + 1) begin
                cn = 0;
                for (cr = 0; cr < 8; cr = cr + 1)
                    if (l_need[cr] && (l_bank[2*cr +: 2] == cb)) cn = cn + 1;
                if (cn > 2) $display("ca_loader ERROR: %0d lanes read bank %0d in one cycle (t=%0t)", cn, cb, $time);
            end
        end
    end
    // synopsys translate_on
endmodule

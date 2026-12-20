// =====================================================================================================
// ca_loader.v  --  Array Feeder, overlapped version: TWO PIXEL CHAINS (A, B) + packed-tile modes, base timing
// -----------------------------------------------------------------------------------------------------
// The controller sends one step per cycle with three fields:
//   stream A {valid, row, col}                 -> 8 lane units of chain A -> pixels_to_array   (PE(r,7) A)
//   stream B {valid, row, col}                 -> 8 lane units of chain B -> pixels_b_to_array (PE(r,7) B)
//   weight   {valid, first, last, chain, idx}  -> weight_to_array + bits (row 0)
// step_tag / step_packed_row / step_column_tile are the job and the tile mode of ALL steps in the delay
// chain: the controller leaves >= K+14 cycles between streams of different jobs or modes, so the chain is
// empty when they change.
//
// Timing: the whole step is delayed through a chain, stage k = the step k cycles old.
//   cycle t + r      lane r of A and B: decide the read, present (bank, address) to the SRAM  (comb, stage r)
//   cycle t + r + 1  lane r: the word is on the SRAM output; select byte (x & 3) -> PE(r,7)
//   cycle t + 7      weight: read AUX_KERNEL word (kernel slot base + idx >> 2)  (comb, stage 7)
//   cycle t + 8      weight: select byte idx & 3 -> row 0
//
// Pixel of lane r (row, col = position carried by the step):
//   normal tile : (row+r, col)       lane r feeds output row R0+r
//   pk tile     : (row, col+8r)      lane r feeds output columns 8r .. 8r+7 of the one-row band
//   cm tile     : (row+8r, col)      the stream walks DOWN column col; lane r feeds output rows 8r .. 8r+7
// Bank map: bank = (y + 2*(y>>2)) & 3 (two chains);  word = {y[5:2], x[5:2]};  byte = x[1:0].
// A lane reads a new word every 4 columns; in cm mode (it walks down a column) every cycle.
// Outside the image (y >= N or x >= N) or step not valid: no read, the lane sends 0.
// Port allocation: 16 requesters (A lanes 0..7, B lanes 0..7); per bank the first gets port 1, the second
// port 0 (then the input side waits: p0_busy).  The controller's gaps guarantee <= 2 per bank.
//
// Weights: the index comes with the step (ca_controller).  Normal and pk tiles read the kernel in order, so
// a new AUX_KERNEL word is needed when idx & 3 == 0; a cm tile reads it column by column (idx steps by K),
// so it reads a word for every weight.  Kernel slot of the job: AUX_KERNEL words 0..63 (tag 0) or 64..127
// (tag 1).  The loader is the only reader of AUX_KERNEL (port 1), so a weight read never waits.
// =====================================================================================================
module ca_loader (
    input  wire         clk,
    input  wire         rst_n,
    input  wire         step_tag,           // job of the steps in the chain
    input  wire         step_packed_row,    // the steps belong to a pk tile
    input  wire         step_column_tile,   // the steps belong to a cm (transposed column) tile
    input  wire         a_valid,
    input  wire [6:0]   a_row, a_col,
    input  wire         b_valid,
    input  wire [6:0]   b_row, b_col,
    input  wire         w_valid, w_first, w_last, w_chain,
    input  wire [7:0]   w_idx,
    input  wire [13:0]  slot_image_size,    // N of slot 0 [6:0] / slot 1 [13:7]
    // image banks IMG0..3: read requests (bank b at [8b +: 8] / [b]), data back one cycle later
    output reg  [3:0]   loader_port1_read_enable,
    output reg  [31:0]  loader_port1_read_address,
    output reg  [3:0]   loader_port0_read_enable,   // also the input side's p0_busy
    output reg  [31:0]  loader_port0_read_address,
    input  wire [127:0] image_bank_port1_read_data,
    input  wire [127:0] image_bank_port0_read_data,
    // AUX_KERNEL port 1
    output wire         weight_read_enable,
    output wire [7:0]   weight_read_address,
    input  wire [31:0]  kernel_read_data,
    // to the array
    output wire [7:0]   weight_to_array,
    output wire         weight_valid,
    output wire         weight_first,
    output wire         weight_last,
    output wire         weight_chain,
    output wire [63:0]  pixels_to_array,
    output wire [63:0]  pixels_b_to_array
);
    // ================================================================ step delay chain
    // step = {a_valid, a_row, a_col, b_valid, b_row, b_col, w_valid, w_first, w_last, w_chain, w_idx}  (42 bits)
    //          [41]    [40:34] [33:27]  [26]   [25:19] [18:12]  [11]     [10]    [9]      [8]    [7:0]
    wire [41:0]  step_pack = {a_valid, a_row, a_col, b_valid, b_row, b_col,
                              w_valid, w_first, w_last, w_chain, w_idx};
    reg  [293:0] chain_q;                           // stages 1..7: stage k at [42(k-1) +: 42]
    wire [335:0] stage_w = {chain_q, step_pack};    // stage k at [42k +: 42], stage 0 = step now

    always @(posedge clk or negedge rst_n) begin
        if (!rst_n) chain_q <= 294'd0;
        else        chain_q <= {chain_q[251:0], step_pack};
    end

    // ================================================================ lane decisions (combinational)
    // requester q = 0..7: chain A lane q;  q = 8..15: chain B lane q-8
    wire [6:0]   step_image_size = step_tag ? slot_image_size[13:7] : slot_image_size[6:0];  // N of the job
    reg  [15:0]  l_ok;          // pixel inside the image and step valid (otherwise the lane sends 0)
    reg  [15:0]  l_need;        // a new SRAM word must be read this cycle
    reg  [31:0]  l_bank;        // 2 bits per lane
    reg  [127:0] l_addr;        // 8 bits per lane
    reg  [31:0]  l_sel;         // byte select = x & 3, 2 bits per lane
    reg  [41:0]  lane_step;     // the step seen by lane r (stage r of the chain)
    reg  [6:0]   row, col, lane_index;
    reg          stream_valid;
    integer      r, ch;
    always @(*) begin
        l_ok = 16'd0; l_need = 16'd0; l_bank = 32'd0; l_addr = 128'd0; l_sel = 32'd0;
        lane_step = 42'd0; row = 7'd0; col = 7'd0; stream_valid = 1'b0; lane_index = 7'd0;
        for (ch = 0; ch < 2; ch = ch + 1) begin
            for (r = 0; r < 8; r = r + 1) begin
                lane_index = r;
                lane_step = stage_w[42*r +: 42];
                if (ch == 0) begin stream_valid = lane_step[41]; row = lane_step[40:34]; col = lane_step[33:27]; end
                else         begin stream_valid = lane_step[26]; row = lane_step[25:19]; col = lane_step[18:12]; end
                row = row + (step_column_tile ? {lane_index[3:0], 3'b000} : step_packed_row ? 7'd0 : lane_index);
                col = col + (step_packed_row ? {lane_index[3:0], 3'b000} : 7'd0);
                l_ok[8*ch+r]            = stream_valid && (row < step_image_size) && (col < step_image_size);
                l_need[8*ch+r]          = l_ok[8*ch+r] && (step_column_tile || (col[1:0] == 2'd0));
                l_bank[2*(8*ch+r) +: 2] = row[1:0] + {row[2], 1'b0};      // (y + 2*(y>>2)) & 3
                l_addr[8*(8*ch+r) +: 8] = {row[5:2], col[5:2]};           // (y>>2)*16 + (x>>2)
                l_sel[2*(8*ch+r) +: 2]  = col[1:0];
            end
        end
    end

    // ================================================================ bank port allocation (combinational)
    // lowest requester of a bank -> port 1, the next one -> port 0 (a third cannot happen)
    reg [15:0] l_p0;            // requester q got port 0
    reg [1:0]  cnt;
    integer    b, q;
    always @(*) begin
        loader_port1_read_enable  = 4'd0;  loader_port1_read_address = 32'd0;
        loader_port0_read_enable  = 4'd0;  loader_port0_read_address = 32'd0;
        l_p0 = 16'd0;
        cnt  = 2'd0;
        for (b = 0; b < 4; b = b + 1) begin
            cnt = 2'd0;
            for (q = 0; q < 16; q = q + 1) begin
                if (l_need[q] && (l_bank[2*q +: 2] == b)) begin
                    if (cnt == 2'd0) begin
                        loader_port1_read_enable[b]         = 1'b1;
                        loader_port1_read_address[8*b +: 8] = l_addr[8*q +: 8];
                    end else if (cnt == 2'd1) begin
                        loader_port0_read_enable[b]         = 1'b1;
                        loader_port0_read_address[8*b +: 8] = l_addr[8*q +: 8];
                        l_p0[q]                             = 1'b1;
                    end
                    if (cnt != 2'd3) cnt = cnt + 2'd1;
                end
            end
        end
    end

    // ================================================================ 16 lane units (data side)
    // Registered in the read cycle, used in the next cycle together with the SRAM output.
    wire [127:0] pix_all;
    genvar g;
    generate
        for (g = 0; g < 16; g = g + 1) begin : g_lane
            reg         fetch_q;        // a word was read last cycle: it is on the SRAM output now
            reg         port0_q;        // ... through port 0 (else port 1)
            reg  [1:0]  bank_q;
            reg         ok_q;           // pixel inside the image
            reg  [1:0]  sel_q;          // byte of the word (x & 3)
            reg  [31:0] word_q;         // the lane's own copy of its current word

            wire [31:0] d1    = image_bank_port1_read_data[32*bank_q +: 32];
            wire [31:0] d0    = image_bank_port0_read_data[32*bank_q +: 32];
            wire [31:0] fresh = port0_q ? d0 : d1;
            wire [31:0] word  = fetch_q ? fresh : word_q;

            assign pix_all[8*g +: 8] = ok_q ? word[8*sel_q +: 8] : 8'd0;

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
    assign pixels_to_array   = pix_all[63:0];
    assign pixels_b_to_array = pix_all[127:64];

    // ================================================================ weight fetcher (stage 7)
    wire [41:0] dw     = stage_w[42*7 +: 42];
    wire        w_step = dw[11];                                  // valid step that carries a weight
    wire [7:0]  widx   = dw[7:0];
    wire        w_need = w_step && (step_column_tile || (widx[1:0] == 2'd0));

    assign weight_read_enable  = w_need;
    assign weight_read_address = {1'b0, step_tag, widx[7:2]};        // kernel slot: 64*tag + idx/4

    reg         wfetch_q, wvalid_q, wfirst_q, wlast_q, wchain_q;
    reg  [1:0]  wsel_q;
    reg  [31:0] wword_q;
    wire [31:0] wword = wfetch_q ? kernel_read_data : wword_q;

    always @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            wfetch_q <= 1'b0; wvalid_q <= 1'b0; wfirst_q <= 1'b0; wlast_q <= 1'b0; wchain_q <= 1'b0;
            wsel_q <= 2'd0;
        end else begin
            wfetch_q <= w_need;
            wvalid_q <= w_step;
            wfirst_q <= w_step && dw[10];
            wlast_q  <= w_step && dw[9];
            wchain_q <= dw[8];
            wsel_q   <= widx[1:0];                                // k & 3
        end
    end
    always @(posedge clk) begin
        if (wfetch_q) wword_q <= kernel_read_data;
    end

    assign weight_to_array = wvalid_q ? wword[8*wsel_q +: 8] : 8'd0;
    assign weight_valid    = wvalid_q;
    assign weight_first    = wfirst_q;
    assign weight_last     = wlast_q;
    assign weight_chain    = wchain_q;

    // ================================================================ simulation-only check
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

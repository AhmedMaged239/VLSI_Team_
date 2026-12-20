// =====================================================================================================
// ca_array.v  --  8 x 8 output-stationary systolic array (64 x ca_pe) with a downward drain
// -----------------------------------------------------------------------------------------------------
//                 weight_to_array / weight_valid / weight_first / weight_last  (same value to all 8 columns)
//                     |          |                              |
//                  PE(0,0) <- PE(0,1) <- ... <- PE(0,7) <- pixels_to_array[ 7: 0]   lane 0
//                     |          |                              |
//                  PE(1,0) <- PE(1,1) <- ... <- PE(1,7) <- pixels_to_array[15: 8]   lane 1
//                    ...                                                            ...
//                  PE(7,0) <- PE(7,1) <- ... <- PE(7,7) <- pixels_to_array[63:56]   lane 7
//                     |          |                              |
//                 result_row (row 7's result registers) + result_row_valid
//     weights move DOWN, pixels move LEFT, finished sums also move DOWN (hold, then shift).
//
// TWO PIXEL CHAINS: every PE has a chain-A and a chain-B pixel register.  pixels_to_array feeds chain A,
//   pixels_b_to_array feeds chain B (lane r -> PE(r, 7) of each chain); both move left one PE per cycle.
//   weight_chain travels down with the weight and tells each PE which chain to multiply with.
//
// MAC timing (cycle numbers relative to the cycle in which the loader presents the weight / pixel):
//   PE(r, c) meets weight W[i][u] and pixel I[R0+r+i][C0+c+u] when the loader has skewed row r by r
//   cycles (ca_loader does this).  Row r finishes r cycles after row 0 (its last MAC is in cycle T + r).
//
// DOWNWARD DRAIN (hold, then shift)  --  T = cycle of row 0's last MAC, c7 = T + 7 = last MAC of row 7
//   1. every PE parks its finished sum in its result register and HOLDS it
//   2. row 7 finishes last: its result is on result_row in cycle c7 + 1  -> exit 0 (array row 7)
//   3. a drain controller, started by row 7's 'last' bit, then gives 7 shift pulses, in cycles
//      c7+2, c7+4, ... c7+14.  A shift makes a row take the result of the row ABOVE it, so the next
//      array row arrives at row 7 two cycles after the previous one:
//         exit k (k = 0 .. 7) is array row 7-k, on result_row in cycle c7 + 1 + 2k, result_row_valid = 1
//   4. shift pulse s (s = 1 .. 7) is given only to rows >= s: rows above that no longer hold old
//      sums must not shift, because they may already hold the NEXT tile's sums (tiles are only
//      18 cycles apart for K = 2).  Row 0 never shifts (nothing above it).
//   The last MACs of two tiles must be >= 16 cycles apart (the controller's rule I4 keeps this).
//   result_row must be taken in the cycle result_row_valid = 1 (no handshake).
//
// Buses are flat vectors indexed by PE number i = r * 8 + c (Verilog-2005 has no array ports).
// =====================================================================================================
module ca_array (
    input  wire         clk,
    input  wire         rst_n,
    // top edge (from ca_loader)
    input  wire [7:0]   weight_to_array,
    input  wire         weight_valid,
    input  wire         weight_first,
    input  wire         weight_last,
    input  wire         weight_chain,       // 0: chain A, 1: chain B
    // right edge (from ca_loader): lane r at bits 8r+7 .. 8r
    input  wire [63:0]  pixels_to_array,    // chain A
    input  wire [63:0]  pixels_b_to_array,  // chain B
    input  wire         pixels_active,      // POWER (v11): pixel registers clocked only in this window
    // bottom edge outputs (to ca_output_stage): PE(7, c) result at bits 24c+23 .. 24c
    output wire [191:0] result_row,
    output wire         result_row_valid
);
    // registered outputs of every PE
    wire [511:0]  w_bus;      // weight_out   (8 bits per PE)
    wire [63:0]   v_bus;      // valid_out
    wire [63:0]   f_bus;      // first_out
    wire [63:0]   l_bus;      // last_out
    wire [63:0]   ch_bus;     // chain_out
    wire [511:0]  p_bus;      // pixel_out    (chain A, 8 bits per PE)
    wire [511:0]  pb_bus;     // pixel_b_out  (chain B, 8 bits per PE)
    wire [1535:0] res_bus;    // result_out   (24 bits per PE)

    // ================================================================ drain controller
    // Started by the last MAC of row 7 (cycle c7).  pc counts 0 .. 14 from cycle c7 + 1:
    //   pc even -> exit (result_row_valid);   pc odd -> shift pulse number (pc + 1) / 2.
    // Row r takes the pulse only while pc < 2r, i.e. for pulses 1 .. r.
    reg        dr_active;
    reg  [3:0] dr_pc;
    wire       finish7 = v_bus[56] && l_bus[56];                // PE(7,0): all of row 7 has the same bits

    always @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            dr_active <= 1'b0;
            dr_pc     <= 4'd0;
        end else if (finish7) begin                             // (a new tile may start the cycle the old one ends)
            dr_active <= 1'b1;
            dr_pc     <= 4'd0;
        end else if (dr_active) begin
            if (dr_pc == 4'd14) dr_active <= 1'b0;
            dr_pc <= dr_pc + 4'd1;
        end
    end

    wire       shift_pulse = dr_active && dr_pc[0];             // odd pc
    wire [7:0] row_shift;                                       // shift enable of each array row
    assign row_shift[0] = 1'b0;
    genvar k;
    generate
        for (k = 1; k < 8; k = k + 1) begin : g_shift
            assign row_shift[k] = shift_pulse && (dr_pc < 2 * k);
        end
    endgenerate

    assign result_row_valid = dr_active && !dr_pc[0];           // even pc

    // POWER (v11): one registered copy of the pixel-activity flag per array row (short wires, fan-out 8)
    (* keep *) reg [7:0] row_pix_en;
    always @(posedge clk or negedge rst_n)
        if (!rst_n) row_pix_en <= 8'd0;
        else        row_pix_en <= {8{pixels_active}};

    // ================================================================ the 8 x 8 PEs
    genvar r, c;
    generate
        for (r = 0; r < 8; r = r + 1) begin : g_row
            // POWER (v5h): one set of clock gates per row, shared by the row's 8 PEs (all 8 PEs of a row
            // hold the same valid / last bits, so the enables are taken from column 0):
            //   ctl = the row's valid_in, acc = its valid_out, res = finish (valid_out & last_out) or shift,
            //   pix = the loader's activity window.  Same enables as the per-PE gates of v5g.
            wire en_ctl_r;
            if (r == 0) begin : g_en0
                assign en_ctl_r = weight_valid;
            end else begin : g_enr
                assign en_ctl_r = v_bus[8*(r-1)];
            end
            wire en_acc_r = v_bus[8*r];
            wire en_res_r = (v_bus[8*r] & l_bus[8*r]) | row_shift[r];
            wire clk_ctl_r, clk_pix_r, clk_acc_r, clk_res_r;
            ca_icg u_icg_ctl (.clk(clk), .en(en_ctl_r),      .gclk(clk_ctl_r));
            ca_icg u_icg_pix (.clk(clk), .en(row_pix_en[r]), .gclk(clk_pix_r));
            ca_icg u_icg_acc (.clk(clk), .en(en_acc_r),      .gclk(clk_acc_r));
            ca_icg u_icg_res (.clk(clk), .en(en_res_r),      .gclk(clk_res_r));
            for (c = 0; c < 8; c = c + 1) begin : g_col
                localparam I = r * 8 + c;

                // ---- inputs of this PE: from the neighbour, or from the array edge
                wire [7:0]  w_in;
                wire        v_in, f_in, l_in, ch_in;
                wire [7:0]  p_in, pb_in;
                wire [23:0] res_in;

                if (r == 0) begin : g_top           // weight comes from the loader (fan-out to 8 columns)
                    assign w_in = weight_to_array;
                    assign v_in = weight_valid;
                    assign f_in = weight_first;
                    assign l_in = weight_last;
                    assign ch_in = weight_chain;
                    assign res_in = 24'd0;          // nothing above row 0 (row 0 never shifts)
                end else begin : g_above            // weight and finished sum come from the PE above
                    assign w_in = w_bus[8*(I-8) +: 8];
                    assign v_in = v_bus[I-8];
                    assign f_in = f_bus[I-8];
                    assign l_in = l_bus[I-8];
                    assign ch_in = ch_bus[I-8];
                    assign res_in = res_bus[24*(I-8) +: 24];
                end

                if (c == 7) begin : g_right         // pixels come from lane r of the loader
                    assign p_in  = pixels_to_array[8*r +: 8];
                    assign pb_in = pixels_b_to_array[8*r +: 8];
                end else begin : g_east             // pixels come from the PE on the right
                    assign p_in  = p_bus[8*(I+1) +: 8];
                    assign pb_in = pb_bus[8*(I+1) +: 8];
                end

                ca_pe u_pe (
                    .clk(clk), .rst_n(rst_n),
                    .weight_in(w_in), .valid_in(v_in), .first_in(f_in), .last_in(l_in),
                    .chain_in(ch_in),
                    .pixel_in(p_in), .pixel_b_in(pb_in),
                    .result_in(res_in), .shift(row_shift[r]),
                    .clk_ctl(clk_ctl_r), .clk_pix(clk_pix_r), .clk_acc(clk_acc_r), .clk_res(clk_res_r),
                    .weight_out(w_bus[8*I +: 8]), .valid_out(v_bus[I]),
                    .first_out(f_bus[I]), .last_out(l_bus[I]),
                    .chain_out(ch_bus[I]),
                    .pixel_out(p_bus[8*I +: 8]), .pixel_b_out(pb_bus[8*I +: 8]),
                    .result_out(res_bus[24*I +: 24])
                );
            end
        end
    endgenerate

    // ---- outputs: result registers of row 7 (PE 56 .. 63)
    assign result_row = res_bus[1535:1344];
endmodule

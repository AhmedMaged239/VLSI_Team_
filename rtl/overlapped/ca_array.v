// =====================================================================================================
// ca_array.v  --  8 x 8 output-stationary systolic array, overlapped version: two pixel chains + systolic drain shift
// -----------------------------------------------------------------------------------------------------
// Directions (unchanged): weights (+ valid/first/last/chain) enter row 0 (fan-out to the 8 columns) and
// move DOWN; pixels of chain A and chain B enter column 7 (lane r -> PE(r,7)) and move LEFT; finished sums
// drain DOWN and leave through row 7 (result_row).  Every signal moves one PE per cycle.
//
// Drain: row 7's last MAC in cycle c7 -> exit k (array row 7-k) on result_row in cycle c7 + 1 + 2k.
// Shift pulse s (s = 1..7, cycles c7+2, c7+4, .. c7+14) goes to rows >= s only.
// Requires tile finishes >= 15 cycles apart (the controller keeps them >= 16 apart: drain_ok).
// =====================================================================================================
module ca_array (
    input  wire         clk,
    input  wire         rst_n,
    input  wire [7:0]   weight_to_array,
    input  wire         weight_valid,
    input  wire         weight_first,
    input  wire         weight_last,
    input  wire         weight_chain,
    input  wire [63:0]  pixels_to_array,       // chain A, lane r at [8r +: 8]
    input  wire [63:0]  pixels_b_to_array,     // chain B
    output wire [191:0] result_row,
    output wire         result_row_valid
);
    wire [511:0]  w_bus, p_bus, pb_bus;
    wire [63:0]   v_bus, f_bus, l_bus, ch_bus;
    wire [1535:0] res_bus;

    // ================================================================ drain controller (bottom edge)
    reg        dr_active;
    reg  [3:0] dr_pc;
    wire       finish7 = v_bus[56] && l_bus[56];
    always @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            dr_active <= 1'b0; dr_pc <= 4'd0;
        end else if (finish7) begin
            dr_active <= 1'b1; dr_pc <= 4'd0;
        end else if (dr_active) begin
            if (dr_pc == 4'd14) dr_active <= 1'b0;
            dr_pc <= dr_pc + 4'd1;
        end
    end
    assign result_row_valid = dr_active && !dr_pc[0];

    // ================================================================ shift pulses
    // pc odd -> shift pulse number (pc + 1) / 2; row k takes the pulse only while pc < 2k (pulses 1 .. k)
    wire       shift_pulse = dr_active && dr_pc[0];
    wire [7:0] row_shift;
    assign row_shift[0] = 1'b0;
    genvar k;
    generate
        for (k = 1; k < 8; k = k + 1) begin : g_shift
            assign row_shift[k] = shift_pulse && (dr_pc < 2 * k);
        end
    endgenerate

    // ================================================================ the 8 x 8 PEs
    genvar r, c;
    generate
        for (r = 0; r < 8; r = r + 1) begin : g_row
            for (c = 0; c < 8; c = c + 1) begin : g_col
                localparam I = r * 8 + c;
                wire [7:0]  w_in, p_in, pb_in;
                wire        v_in, f_in, l_in, ch_in;
                wire [23:0] res_in;
                if (r == 0) begin : g_top
                    assign w_in = weight_to_array; assign v_in = weight_valid; assign f_in = weight_first;
                    assign l_in = weight_last;     assign ch_in = weight_chain; assign res_in = 24'd0;
                end else begin : g_above
                    assign w_in = w_bus[8*(I-8) +: 8]; assign v_in = v_bus[I-8]; assign f_in = f_bus[I-8];
                    assign l_in = l_bus[I-8];          assign ch_in = ch_bus[I-8];
                    assign res_in = res_bus[24*(I-8) +: 24];
                end
                if (c == 7) begin : g_right
                    assign p_in  = pixels_to_array[8*r +: 8];
                    assign pb_in = pixels_b_to_array[8*r +: 8];
                end else begin : g_east
                    assign p_in  = p_bus[8*(I+1) +: 8];
                    assign pb_in = pb_bus[8*(I+1) +: 8];
                end
                ca_pe u_pe (
                    .clk(clk), .rst_n(rst_n),
                    .weight_in(w_in), .valid_in(v_in), .first_in(f_in), .last_in(l_in), .chain_in(ch_in),
                    .pixel_in(p_in), .pixel_b_in(pb_in),
                    .result_in(res_in), .shift(row_shift[r]),
                    .weight_out(w_bus[8*I +: 8]), .valid_out(v_bus[I]), .first_out(f_bus[I]),
                    .last_out(l_bus[I]), .chain_out(ch_bus[I]),
                    .pixel_out(p_bus[8*I +: 8]), .pixel_b_out(pb_bus[8*I +: 8]),
                    .result_out(res_bus[24*I +: 24])
                );
            end
        end
    endgenerate
    assign result_row = res_bus[1535:1344];
endmodule

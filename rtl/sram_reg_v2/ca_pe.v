// =====================================================================================================
// ca_pe.v  --  one processing element of the 8 x 8 output-stationary systolic array
// -----------------------------------------------------------------------------------------------------
// Output-stationary: the running sum (acc) of ONE output pixel stays in this PE for the whole tile.
//   * the weight (with its valid / first / last / chain bits) comes from the PE above and goes one hop DOWN
//   * TWO pixel chains (A and B) come from the PE on the right and go one hop LEFT
//   * the finished sum (result) is parked in the PE; when 'shift' is 1 it is replaced by the sum of
//     the PE ABOVE, so finished sums move one hop DOWN (hold-then-shift drain, see ca_array)
// Every connection between two PEs passes through a register, so a value moves exactly one PE per cycle.
//
// TWO PIXEL CHAINS: kernel rows of a tile alternate between chain A and chain B, so the next kernel row
// can enter the array while the previous one still moves through it.  The weight carries a 'chain' bit
// that says which chain its pixel is on.  Still ONE MAC per PE per cycle and one weight lane.
//
// Each cycle (all registers update on the rising edge):
//   pixel_sel = chain_out ? pixel_b_out : pixel_out
//   if (valid_out)              acc <= (first_out ? 0 : acc) + weight_out * pixel_sel;   // the MAC
//   if (valid_out && last_out)  result <= that new sum                                   // tile finished
//   else if (shift)             result <= result_in (the PE above's result)             // drain: one hop down
//   else                        result holds
// The MAC uses the PE's OWN input registers, i.e. the values that arrived at the previous edge.
// 'first' restarts the sum, so the next tile can follow the last MAC with no clear.
//
// Width: the largest sum is 256 * 255 * 255 = 16,646,400 < 2^24, so acc is 24 bits.
// Flip-flops: weight 8 + valid/first/last/chain 4 + pixel A 8 + pixel B 8 + acc 24 + result 24 = 76.
// Only the control bits are reset; data registers are never used while their valid bit is 0.
// =====================================================================================================
module ca_pe (
    input  wire        clk,
    input  wire        rst_n,
    // from the PE above (row 0: the weight fan-out of the loader)
    input  wire [7:0]  weight_in,
    input  wire        valid_in,
    input  wire        first_in,
    input  wire        last_in,
    input  wire        chain_in,            // 0: the weight's pixel is on chain A, 1: on chain B
    // from the PE on the right (column 7: pixel lanes of the loader)
    input  wire [7:0]  pixel_in,            // chain A
    input  wire [7:0]  pixel_b_in,          // chain B
    // drain: result of the PE above (row 0: unused) and the shift enable of this row
    input  wire [23:0] result_in,
    input  wire        shift,
    // registered values handed on
    output reg  [7:0]  weight_out,          // to the PE below
    output reg         valid_out,
    output reg         first_out,
    output reg         last_out,
    output reg         chain_out,
    output reg  [7:0]  pixel_out,           // chain A, to the PE on the left
    output reg  [7:0]  pixel_b_out,         // chain B, to the PE on the left
    output reg  [23:0] result_out           // to the PE below (row 7: the array output)
);
    reg  [23:0] acc;                                            // running sum of this PE's output pixel
    wire [7:0]  pixel_sel = chain_out ? pixel_b_out : pixel_out;
    wire [15:0] product = weight_out * pixel_sel;               // 8 x 8 -> 16 bits, unsigned
    wire [23:0] sum_new = (first_out ? 24'd0 : acc) + {8'd0, product};
    wire        finish  = valid_out && last_out;                // this MAC is the tile's last one

    // ---- control bits: reset to 0 so an idle array never computes
    // TIMING (v2): (* keep *) stops synthesis from merging the identical copies of these registers in
    // the 8 PEs of a row (they all receive the same value from the row above).  Merged, ONE flip-flop
    // per row drove the mux/multiplier/adder of all 8 columns across the array, and that long wire
    // cost ~1.3-1.7 ns after detailed routing.  Each PE now keeps its own local copy.
    (* keep *)
    always @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            valid_out        <= 1'b0;
            first_out        <= 1'b0;
            last_out         <= 1'b0;
            chain_out        <= 1'b0;
        end else begin
            valid_out        <= valid_in;
            first_out        <= first_in;
            last_out         <= last_in;
            chain_out        <= chain_in;
        end
    end

    // ---- data registers
    (* keep *)
    always @(posedge clk) begin
        weight_out  <= weight_in;
        pixel_out   <= pixel_in;
        pixel_b_out <= pixel_b_in;
        if (valid_out) acc <= sum_new;                          // bubbles leave the sum unchanged
        if (finish)      result_out <= sum_new;                // own finished sum wins over a shift
        else if (shift)  result_out <= result_in;              // take the sum of the PE above
    end
endmodule

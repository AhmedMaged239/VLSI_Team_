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
// Flip-flops: weight 8 + valid/first/last/chain 4 + pixel A 8 + pixel B 8 + psel 8 + acc 24 + result 24 + copies 9 = 93.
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
    // POWER (v5h): the four gated clocks come from the ARRAY, one set per array row (shared by its 8 PEs):
    // 32 clock gates instead of 256, so the always-running part of the clock tree is much smaller.
    input  wire        clk_ctl,             // weight / first / last / chain: loads when valid_in = 1
    input  wire        clk_pix,             // pixel registers: in the loader's activity window
    input  wire        clk_acc,             // running sum: loads when valid_out = 1
    input  wire        clk_res,             // result: loads when finish or shift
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
    wire [7:0]  pixel_sel = chain_out ? pixel_b_out : pixel_out;  // reference only (sim check below)
    // TIMING (v5i): the chain select is done one cycle EARLY, into its own register psel, loaded at the
    // same edge as chain_out (clk_ctl: valid_in = 1) from the values the pixel registers load at that
    // edge.  The multiplier reads psel directly, so the chain_out fan-out (it drove all 64 partial
    // products through a buffer tree, ~2 ns at sign-off in p6h) and the mux leave the MAC path.
    // Equal to pixel_sel whenever it is used (valid_out = 1), because the pixel registers load in
    // every cycle where valid_in = 1 (pixel window); the simulation check below verifies this.
    reg  [7:0]  psel;
    always @(posedge clk_ctl) psel <= chain_in ? pixel_b_in : pixel_in;
    wire [15:0] product = weight_out * psel;                    // 8 x 8 -> 16 bits, unsigned
`ifndef SYNTHESIS
    always @(posedge clk)
        if (rst_n && valid_out && (psel !== pixel_sel))
            $display("ERROR: ca_pe psel %h != pixel_sel %h at %0t (%m)", psel, pixel_sel, $time);
`endif
    // TIMING (v5j): first / last / valid each drove all 24 bits of the acc clear or the result mux
    // through a buffer tree (~2.3 ns on the p5i critical path).  Each byte of acc / result now has
    // its own local copy of these bits (same value, loaded at the same edge), so every copy drives
    // only 8 gates and needs no buffer tree.  Each copy is a separate scalar register in its own
    // (* keep *) always block: a (* keep *) on one 3-bit vector register was NOT enough, synthesis
    // still merged its three identical bits into one flip-flop.
    (* keep *) reg f0, f1, f2, l0, l1, l2, v0, v1, v2;
    (* keep *) always @(posedge clk_ctl or negedge rst_n) if (!rst_n) f0 <= 1'b0; else f0 <= first_in;
    (* keep *) always @(posedge clk_ctl or negedge rst_n) if (!rst_n) f1 <= 1'b0; else f1 <= first_in;
    (* keep *) always @(posedge clk_ctl or negedge rst_n) if (!rst_n) f2 <= 1'b0; else f2 <= first_in;
    (* keep *) always @(posedge clk_ctl or negedge rst_n) if (!rst_n) l0 <= 1'b0; else l0 <= last_in;
    (* keep *) always @(posedge clk_ctl or negedge rst_n) if (!rst_n) l1 <= 1'b0; else l1 <= last_in;
    (* keep *) always @(posedge clk_ctl or negedge rst_n) if (!rst_n) l2 <= 1'b0; else l2 <= last_in;
    (* keep *) always @(posedge clk     or negedge rst_n) if (!rst_n) v0 <= 1'b0; else v0 <= valid_in;
    (* keep *) always @(posedge clk     or negedge rst_n) if (!rst_n) v1 <= 1'b0; else v1 <= valid_in;
    (* keep *) always @(posedge clk     or negedge rst_n) if (!rst_n) v2 <= 1'b0; else v2 <= valid_in;
    wire [2:0]  first_c  = {f2, f1, f0};                        // copies of first_out, one per byte
    wire [2:0]  last_c   = {l2, l1, l0};                        // copies of last_out
    wire [2:0]  valid_c  = {v2, v1, v0};                        // copies of valid_out
    wire [23:0] acc_base = acc & {{8{~first_c[2]}}, {8{~first_c[1]}}, {8{~first_c[0]}}};
    wire [23:0] sum_new  = acc_base + {8'd0, product};
    wire [2:0]  fin_c    = valid_c & last_c;                    // per-byte copies of finish
    wire        finish   = valid_out && last_out;               // reference (sim check below)
`ifndef SYNTHESIS
    always @(posedge clk)
        if (rst_n && ((fin_c !== {3{finish}}) || (first_c !== {3{first_out}})))
            $display("ERROR: ca_pe copies differ at %0t (%m)", $time);
`endif

    // ---- control bits: reset to 0 so an idle array never computes
    // TIMING (v2): (* keep *) stops synthesis from merging the identical copies of these registers in
    // the 8 PEs of a row (they all receive the same value from the row above).  Merged, ONE flip-flop
    // per row drove the mux/multiplier/adder of all 8 columns across the array, and that long wire
    // cost ~1.3-1.7 ns after detailed routing.  Each PE now keeps its own local copy.
    // valid_out: every cycle (it is the enable of everything else)
    (* keep *)
    always @(posedge clk or negedge rst_n)
        if (!rst_n) valid_out <= 1'b0;
        else        valid_out <= valid_in;

    // POWER (v4c): weight_out / first_out / last_out / chain_out are used only together with
    // valid_out (product, sum_new and finish are only taken when valid_out = 1, and the PE below
    // loads them only when its valid_in = our valid_out = 1).  So they load only when valid_in = 1,
    // through their own gated clock; in bubble cycles they keep the old (unused) value.
    (* keep *)
    always @(posedge clk_ctl or negedge rst_n) begin
        if (!rst_n) begin
            first_out <= 1'b0;
            last_out  <= 1'b0;
            chain_out <= 1'b0;
        end else begin
            first_out <= first_in;
            last_out  <= last_in;
            chain_out <= chain_in;
        end
    end
    (* keep *)
    always @(posedge clk_ctl) weight_out <= weight_in;

    // ---- data registers
    always @(posedge clk_pix) begin
        pixel_out   <= pixel_in;
        pixel_b_out <= pixel_b_in;
    end

    // ---- POWER (v4): clock gating of the running sum and the result register
    // acc changes only when valid_out = 1, result_out only when finish or shift = 1.  Instead of a
    // feedback mux on every bit (the flops were clocked every cycle), each group gets its own gated
    // clock from an integrated clock-gating cell (latch + AND, glitch free): the 48 flops of a PE are
    // clocked only in the cycles where they load a new value.  Same cycle behaviour as before.
    always @(posedge clk_acc) acc        <= sum_new;
    always @(posedge clk_res) begin                             // own sum wins over a shift
        result_out[ 7: 0] <= fin_c[0] ? sum_new[ 7: 0] : result_in[ 7: 0];
        result_out[15: 8] <= fin_c[1] ? sum_new[15: 8] : result_in[15: 8];
        result_out[23:16] <= fin_c[2] ? sum_new[23:16] : result_in[23:16];
    end
endmodule

// =====================================================================================================
// ca_pe.v  --  one processing element, overlapped version: two pixel chains (A, B) + chain bit
// -----------------------------------------------------------------------------------------------------
// Output-stationary PE.  The weight (with valid / first / last / chain) comes from the PE above and goes
// one hop DOWN; TWO pixel registers (chain A = pixel_out, chain B = pixel_b_out) come from the PE on the
// right and go one hop LEFT.  Consecutive kernel-row streams use chains A, B, A, B ..., so the next kernel
// row enters the array while the previous one is still finishing.  The chain bit that travels with the
// weight selects the pixel of that weight's stream.
//   if (valid_out)              acc <= (first_out ? 0 : acc) + weight_out * (chain_out ? pixel_b_out : pixel_out)
//   if (valid_out && last_out)  result <= that new sum ; else if (shift) result <= result_in (drain)
// Flip-flops: weight 8 + valid/first/last/chain 4 + pixel A 8 + pixel B 8 + acc 24 + result 24 = 76.
// =====================================================================================================
module ca_pe (
    input  wire        clk,
    input  wire        rst_n,
    input  wire [7:0]  weight_in,
    input  wire        valid_in,
    input  wire        first_in,
    input  wire        last_in,
    input  wire        chain_in,
    input  wire [7:0]  pixel_in,            // chain A
    input  wire [7:0]  pixel_b_in,          // chain B
    input  wire [23:0] result_in,
    input  wire        shift,
    output reg  [7:0]  weight_out,
    output reg         valid_out,
    output reg         first_out,
    output reg         last_out,
    output reg         chain_out,
    output reg  [7:0]  pixel_out,
    output reg  [7:0]  pixel_b_out,
    output reg  [23:0] result_out
);
    reg  [23:0] acc;
    wire [7:0]  pixel_sel = chain_out ? pixel_b_out : pixel_out;
    wire [15:0] product   = weight_out * pixel_sel;
    wire [23:0] sum_new   = (first_out ? 24'd0 : acc) + {8'd0, product};
    wire        finish    = valid_out && last_out;

    always @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            valid_out <= 1'b0; first_out <= 1'b0; last_out <= 1'b0; chain_out <= 1'b0;
        end else begin
            valid_out <= valid_in; first_out <= first_in; last_out <= last_in; chain_out <= chain_in;
        end
    end

    always @(posedge clk) begin
        weight_out  <= weight_in;
        pixel_out   <= pixel_in;
        pixel_b_out <= pixel_b_in;
        if (valid_out)   acc <= sum_new;
        if (finish)      result_out <= sum_new;
        else if (shift)  result_out <= result_in;
    end
endmodule

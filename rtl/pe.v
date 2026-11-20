// ============================================================================
// Module: pe (Processing Element)
// Style:  Verilog-2005
//
// Template for a weight-stationary MAC cell (recommended default; other
// dataflows are listed in docs/DESIGN_CHOICES.md).
//
// - Stores one 8-bit unsigned weight.
// - Weight load: shift w_in -> weight_reg -> w_out (1 hop / cycle).
// - Compute: when en and not stall, psum_out <= psum_in + act_in * weight_reg,
//   and act_out <= act_in (rightward, 1 hop / cycle).
// ============================================================================
module pe (
    input  wire        clk,
    input  wire        rst_n,

    input  wire        stall,
    input  wire        weight_shift_en,

    input  wire [7:0]  w_in,
    output wire [7:0]  w_out,

    input  wire        act_valid_in,
    input  wire [7:0]  act_in,
    output reg         act_valid_out,
    output reg  [7:0]  act_out,

    input  wire [23:0] psum_in,
    output reg  [23:0] psum_out
);

    reg [7:0] weight_reg;

    assign w_out = weight_reg;

    wire [15:0] mult_prod;
    assign mult_prod = act_in * weight_reg;

    always @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            weight_reg    <= 8'd0;
            act_valid_out <= 1'b0;
            act_out       <= 8'd0;
            psum_out      <= 24'd0;
        end else if (!stall) begin
            if (weight_shift_en) begin
                weight_reg <= w_in;
            end

            act_valid_out <= act_valid_in;
            if (act_valid_in) begin
                act_out  <= act_in;
                psum_out <= psum_in + {8'd0, mult_prod};
            end else begin
                act_out  <= 8'd0;
                psum_out <= 24'd0;
            end
        end
    end

endmodule

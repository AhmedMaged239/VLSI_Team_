// ============================================================================
// Module: output_stage
// Style:  Verilog-2005
//
// Fixed rule (must match gold.py for every legal acc, M, s):
//   out = min( round( (acc * M) / 2^s ), 255 )
// Exact halves round UP. Unsigned; no negative clamp.
//
// Pipeline depth is a design choice; this template uses 2 stages
// (multiply, then round+clamp) to shorten the critical path.
// ============================================================================
module output_stage (
    input  wire        clk,
    input  wire        rst_n,
    input  wire        stall,

    input  wire [7:0]  cfg_scale,
    input  wire [4:0]  cfg_shift,

    input  wire        in_valid,
    input  wire [23:0] acc_in,

    output reg         out_valid,
    output reg  [7:0]  pixel_out
);

    reg        s1_valid;
    reg [31:0] s1_prod;
    reg [4:0]  s1_shift;

    always @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            s1_valid <= 1'b0;
            s1_prod  <= 32'd0;
            s1_shift <= 5'd0;
        end else if (!stall) begin
            s1_valid <= in_valid;
            s1_prod  <= in_valid ? (acc_in * cfg_scale) : 32'd0;
            s1_shift <= cfg_shift;
        end
    end

    wire [32:0] round_const;
    wire [32:0] shifted_val;
    wire [7:0]  clamped_val;

    assign round_const = (s1_shift == 5'd0) ? 33'd0 : (33'd1 << (s1_shift - 5'd1));
    assign shifted_val = ({1'b0, s1_prod} + round_const) >> s1_shift;
    assign clamped_val = (shifted_val > 33'd255) ? 8'd255 : shifted_val[7:0];

    always @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            out_valid <= 1'b0;
            pixel_out <= 8'd0;
        end else if (!stall) begin
            out_valid <= s1_valid;
            pixel_out <= s1_valid ? clamped_val : 8'd0;
        end
    end

endmodule

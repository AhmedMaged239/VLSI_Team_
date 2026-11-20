// ============================================================================
// Module: systolic_array
// Style:  Verilog-2005
//
// Exactly 8x8 identical PEs. Neighbour-to-neighbour only. One hop = one cycle.
// Every MAC of the convolution sums must happen inside this array.
//
// TODO: column-output alignment (natural delay of column c is +c cycles).
// TODO: mask unused rows/cols when K_eff < 8.
// ============================================================================
module systolic_array (
    input  wire        clk,
    input  wire        rst_n,
    input  wire        stall,

    input  wire        weight_shift_en,
    input  wire [63:0] w_top_flat,

    input  wire [7:0]  act_valid_left,
    input  wire [63:0] act_left_flat,

    input  wire [3:0]  active_cols,

    output wire        sum_valid,
    output wire [23:0] sum_out
);

    wire [7:0]  w_wire    [0:8][0:7];
    wire        v_wire    [0:7][0:8];
    wire [7:0]  act_wire  [0:7][0:8];
    wire [23:0] psum_wire [0:8][0:7];

    genvar r, c;
    generate
        for (c = 0; c < 8; c = c + 1) begin : gen_top_edges
            assign w_wire[0][c]    = w_top_flat[8*c +: 8];
            assign psum_wire[0][c] = 24'd0;
        end

        for (r = 0; r < 8; r = r + 1) begin : gen_left_edges
            assign v_wire[r][0]   = act_valid_left[r];
            assign act_wire[r][0] = act_left_flat[8*r +: 8];
        end

        for (r = 0; r < 8; r = r + 1) begin : gen_row
            for (c = 0; c < 8; c = c + 1) begin : gen_col
                pe u_pe (
                    .clk             (clk),
                    .rst_n           (rst_n),
                    .stall           (stall),
                    .weight_shift_en (weight_shift_en),
                    .w_in            (w_wire[r][c]),
                    .w_out           (w_wire[r+1][c]),
                    .act_valid_in    (v_wire[r][c]),
                    .act_in          (act_wire[r][c]),
                    .act_valid_out   (v_wire[r][c+1]),
                    .act_out         (act_wire[r][c+1]),
                    .psum_in         (psum_wire[r][c]),
                    .psum_out        (psum_wire[r+1][c])
                );
            end
        end
    endgenerate

    // Placeholder reduction: replace with aligned, pipelined 8-input adder tree
    // and mask columns >= active_cols.
    reg        sum_valid_r;
    reg [23:0] sum_out_r;

    always @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            sum_valid_r <= 1'b0;
            sum_out_r   <= 24'd0;
        end else if (!stall) begin
            sum_valid_r <= v_wire[7][1];
            sum_out_r   <= psum_wire[8][0] + psum_wire[8][1] +
                           psum_wire[8][2] + psum_wire[8][3] +
                           psum_wire[8][4] + psum_wire[8][5] +
                           psum_wire[8][6] + psum_wire[8][7];
        end
    end

    assign sum_valid = sum_valid_r;
    assign sum_out   = sum_out_r;

endmodule

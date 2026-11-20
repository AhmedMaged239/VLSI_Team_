// ============================================================================
// Module: output_side
// Style:  Verilog-2005
//
// Packs 8-bit pixels into 32-bit words (LSB first). Last word unused bytes = 0.
// Once out_valid=1, hold out_data and out_valid until out_ready=1.
// ============================================================================
module output_side (
    input  wire        clk,
    input  wire        rst_n,

    input  wire        job_start,
    input  wire [6:0]  cfg_image_size,
    input  wire [4:0]  cfg_kernel_size,

    input  wire        in_pixel_valid,
    input  wire [7:0]  in_pixel_data,
    output wire        in_pixel_ready,

    output reg  [31:0] out_data,
    output reg         out_valid,
    input  wire        out_ready,

    output wire        last_word_transferred
);

    reg [31:0] pack_buf;
    reg [1:0]  byte_cnt;
    reg [11:0] pixels_rem;

    wire [6:0] out_dim;
    assign out_dim = cfg_image_size - {2'd0, cfg_kernel_size} + 7'd1;

    wire out_reg_can_load;
    assign out_reg_can_load = (!out_valid) || (out_valid && out_ready);

    assign in_pixel_ready = (pixels_rem > 12'd0) &&
                            ((byte_cnt != 2'd3 && pixels_rem != 12'd1) || out_reg_can_load);

    assign last_word_transferred = out_valid && out_ready && (pixels_rem == 12'd0);

    always @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            pack_buf   <= 32'd0;
            byte_cnt   <= 2'd0;
            pixels_rem <= 12'd0;
            out_data   <= 32'd0;
            out_valid  <= 1'b0;
        end else begin
            if (out_valid && out_ready) begin
                out_valid <= 1'b0;
            end

            if (job_start) begin
                pack_buf   <= 32'd0;
                byte_cnt   <= 2'd0;
                pixels_rem <= out_dim * out_dim;
                out_valid  <= 1'b0;
            end else if (in_pixel_valid && in_pixel_ready) begin
                // Place pixel into the current byte slot (LSB first).
                case (byte_cnt)
                    2'd0: pack_buf <= {24'd0, in_pixel_data};
                    2'd1: pack_buf <= {pack_buf[31:16], in_pixel_data, pack_buf[7:0]};
                    2'd2: pack_buf <= {pack_buf[31:24], in_pixel_data, pack_buf[15:0]};
                    default: pack_buf <= {in_pixel_data, pack_buf[23:0]};
                endcase

                pixels_rem <= pixels_rem - 12'd1;

                if ((byte_cnt == 2'd3) || (pixels_rem == 12'd1)) begin
                    // TODO: assemble final word with unused upper bytes already 0
                    // because pack_buf is cleared between words.
                    out_data  <= (byte_cnt == 2'd0) ? {24'd0, in_pixel_data} :
                                 (byte_cnt == 2'd1) ? {16'd0, in_pixel_data, pack_buf[7:0]} :
                                 (byte_cnt == 2'd2) ? {8'd0, in_pixel_data, pack_buf[15:0]} :
                                                      {in_pixel_data, pack_buf[23:0]};
                    out_valid <= 1'b1;
                    pack_buf  <= 32'd0;
                    byte_cnt  <= 2'd0;
                end else begin
                    byte_cnt <= byte_cnt + 2'd1;
                end
            end
        end
    end

endmodule

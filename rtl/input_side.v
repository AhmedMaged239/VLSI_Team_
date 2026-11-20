// ============================================================================
// Module: input_side
// Style:  Verilog-2005
//
// AXI-style unpacker:
//   - 4 bytes per 32-bit word, LSB first: [7:0], [15:8], [23:16], [31:24]
//   - Kernel: ceil(K*K/4) words, then image starts on a NEW word
//   - Drop unused padding bytes in the last kernel word
//   - in_valid may have arbitrary gaps; respect mem_ready back-pressure
// ============================================================================
module input_side (
    input  wire        clk,
    input  wire        rst_n,

    input  wire        job_start,
    input  wire [6:0]  cfg_image_size,
    input  wire [4:0]  cfg_kernel_size,

    input  wire [31:0] in_data,
    input  wire        in_valid,
    output wire        in_ready,

    input  wire        mem_ready,
    output reg         out_byte_valid,
    output reg  [7:0]  out_byte_data,
    output reg         out_is_kernel,
    output wire        rx_all_done
);

    reg        active;
    reg [31:0] word_buf;
    reg [1:0]  byte_idx;
    reg [2:0]  valid_bytes_in_word;
    reg        has_word;

    reg [8:0]  kern_rem;
    reg [12:0] img_rem;
    reg        in_kernel_phase;

    wire last_byte_of_word;
    assign last_byte_of_word = has_word && (byte_idx + 2'd1 == valid_bytes_in_word[1:0]);

    assign in_ready = active && (!has_word || (last_byte_of_word && mem_ready));
    assign rx_all_done = active && (kern_rem == 9'd0) && (img_rem == 13'd0) && !has_word;

    // TODO: complete capture / slice / kernel->image transition.
    // Hint: valid_bytes for a kernel word is min(4, remaining kernel bytes).
    always @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            active              <= 1'b0;
            word_buf            <= 32'd0;
            byte_idx            <= 2'd0;
            valid_bytes_in_word <= 3'd0;
            has_word            <= 1'b0;
            kern_rem            <= 9'd0;
            img_rem             <= 13'd0;
            in_kernel_phase     <= 1'b1;
            out_byte_valid      <= 1'b0;
            out_byte_data       <= 8'd0;
            out_is_kernel       <= 1'b0;
        end else begin
            if (job_start) begin
                active              <= 1'b1;
                kern_rem            <= cfg_kernel_size * cfg_kernel_size;
                img_rem             <= cfg_image_size * cfg_image_size;
                in_kernel_phase     <= 1'b1;
                has_word            <= 1'b0;
                byte_idx            <= 2'd0;
                out_byte_valid      <= 1'b0;
            end else if (active) begin
                out_byte_valid <= 1'b0;
                // Capture word
                if (in_valid && in_ready) begin
                    word_buf <= in_data;
                    has_word <= 1'b1;
                    byte_idx <= 2'd0;
                    if (in_kernel_phase) begin
                        valid_bytes_in_word <= (kern_rem > 9'd4) ? 3'd4 : kern_rem[2:0];
                    end else begin
                        valid_bytes_in_word <= (img_rem > 13'd4) ? 3'd4 : img_rem[2:0];
                    end
                end
                // Emit one byte (skeleton: still needs remaining-count updates)
                if (has_word && mem_ready) begin
                    out_byte_valid <= 1'b1;
                    out_is_kernel  <= in_kernel_phase;
                    case (byte_idx)
                        2'd0: out_byte_data <= word_buf[7:0];
                        2'd1: out_byte_data <= word_buf[15:8];
                        2'd2: out_byte_data <= word_buf[23:16];
                        default: out_byte_data <= word_buf[31:24];
                    endcase
                    // TODO: decrement kern_rem / img_rem, advance byte_idx,
                    // clear has_word after last valid byte, switch phase.
                end
            end
        end
    end

endmodule

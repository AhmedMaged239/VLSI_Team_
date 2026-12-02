// =====================================================================================================
// controller_temp.v  --  TEMPORARY job controller, FOR TESTING ONLY (integration stage 1)
// -----------------------------------------------------------------------------------------------------
// !!! This is NOT the accelerator's controller.  It exists only so that the input side and the SRAMs
// !!! can be tested through the top-level ports before the real controller (job FSM + tile sequencer +
// !!! interlocks, ca_controller) is written.  Replace this file and its instance in conv_accel.v then.
//
// What it does (the job-control part of the real controller, nothing more):
//   * job FSM  RST -> IDLE -> RUN -> DONE -> IDLE, same states and handshake as the real controller:
//       RST  : the reset state; keeps ready = 0 while rst_n is low
//       IDLE : ready = 1 (base design: a new job only while idle); start & ready = the job is accepted
//       RUN  : the input side takes the job's words
//       DONE : done = 1 for exactly one cycle, then back to IDLE
//   * on the accept edge it latches N and computes ceil(K*K/4) (the number of kernel words) once;
//     the configuration ports may change after acceptance
//   * TEMPORARY end of job: the job ends when the kernel and every image row are stored in SRAM.
//     The real controller ends the job after the last OUTPUT word is sent (all_sent).
// =====================================================================================================
module controller_temp (
    input  wire        clk,
    input  wire        rst_n,
    // configuration and job control ports of conv_accel
    input  wire [6:0]  cfg_image_size,        // N
    input  wire [4:0]  cfg_kernel_size,       // K
    input  wire        start,
    output wire        ready,
    output reg         done,
    // to the input side
    output wire        job_accept,            // one-cycle pulse: the job is accepted on this edge
    output wire        job_running,           // the job is in progress
    output reg  [6:0]  latched_image_size_N,  // N, valid from the cycle after acceptance
    output reg  [6:0]  kernel_word_count,     // ceil(K*K/4), valid from the cycle after acceptance
    // from the input side
    input  wire [6:0]  image_rows_stored,     // image rows completely written to SRAM
    input  wire        kernel_stored          // every kernel word written to SRAM
);
    localparam STATE_RESET = 2'd0, STATE_IDLE = 2'd1, STATE_RUN = 2'd2, STATE_DONE = 2'd3;
    reg  [1:0] state;

    assign ready       = (state == STATE_IDLE);
    assign job_accept  = ready && start;
    assign job_running = (state == STATE_RUN);

    wire [9:0] kernel_size_squared = cfg_kernel_size * cfg_kernel_size;      // K*K, at most 256
    wire       job_input_stored    = kernel_stored && (image_rows_stored == latched_image_size_N);

    always @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            state <= STATE_RESET; done <= 1'b0;
            latched_image_size_N <= 7'd0; kernel_word_count <= 7'd0;
        end else begin
            done <= 1'b0;
            case (state)
                STATE_RESET: state <= STATE_IDLE;
                STATE_IDLE:  if (start) begin                               // the accept edge
                                 state                <= STATE_RUN;
                                 latched_image_size_N <= cfg_image_size;
                                 kernel_word_count    <= (kernel_size_squared[8:0] + 9'd3) >> 2;
                             end
                STATE_RUN:   if (job_input_stored) begin                    // TEMPORARY end of job
                                 state <= STATE_DONE;
                                 done  <= 1'b1;
                             end
                STATE_DONE:  state <= STATE_IDLE;
            endcase
        end
    end
endmodule

`timescale 1ns/1ps
// =====================================================================================================
// tb_ca_input_side.v  --  unit testbench for rtl/input_side.v (module ca_input_side)   (Icarus, Verilog-2005)
// -----------------------------------------------------------------------------------------------------
// The testbench plays the CONTROLLER (accept for one cycle, then run; image size N and kernel word count
// latched on the accept edge, like the controller) and the LOADER (random p0_busy on each bank).  The
// image banks and the AUX memory are the real PDK SRAM macro models; port 0 is driven by the input side,
// port 1 is used by the testbench to read the stored data back after each job.
//
// Stimulus per job: random (or patterned) kernel and image, packed exactly like the course kit
// (continuous row-major, 4 pixels per word, first pixel in bits 7:0, kernel first, image on a new word),
// sent with random gaps on in_valid.  After the last word the testbench keeps offering junk words
// (in_valid = 1) to prove that no extra word is taken.
//
// Checks (every error is printed with the time and the job number):
//   * reset          : in_ready, image writes and kernel writes are 0 while rst_n = 0
//   * handshake      : in_ready never X, never 1 without a job, no word taken after the job's last word,
//                      a word offered with in_valid = 1 is held until it is taken (stream rule)
//   * every image write, when the SRAM samples it (rising edge):
//                      never to a bank whose port 0 the loader uses (p0_busy), mask not empty,
//                      every written byte is a real image pixel (x < N, y < N) at the right
//                      bank / address / byte (decoded back to (y, x)), with the right value,
//                      and no pixel is written twice
//   * every kernel write: AUX address = 0, 1, 2 ... in order, data = the kernel word as sent
//   * rows_done      : never above N, never decreasing, and every row it counts is completely written
//   * kernel_done    : only after every kernel word is written
//   * end of job     : all N*N pixels written, rows_done = N, kernel_done = 1
//   * read-back      : every pixel and every kernel word read from the SRAM macros through port 1
//
// usage (from the repository root):  sh scripts/sim/run_tb_input_side.sh  [+seed=<n>] [+vcd]
// =====================================================================================================
module tb_ca_input_side;
    // ---------------------------------------------------------------- clock, reset
    reg     clk = 1'b0, rst_n = 1'b0;
    always #5 clk = ~clk;                           // 10 ns period (the macro model's read delay is 3 ns)
    integer cycle_count = 0;
    always @(posedge clk) cycle_count <= cycle_count + 1;

    // ---------------------------------------------------------------- device under test
    reg          job_accept           = 1'b0;      // controller: one-cycle pulse, the job is accepted
    reg          job_running          = 1'b0;      // controller: the job is in progress
    reg  [6:0]   latched_image_size_N = 7'd0;      // controller: N, latched on the accept edge
    reg  [6:0]   kernel_word_count    = 7'd0;      // controller: ceil(K*K/4), latched on the accept edge
    reg  [31:0]  in_data  = 32'd0;
    reg          in_valid = 1'b0;
    wire         in_ready;
    reg  [3:0]   loader_uses_port0 = 4'd0;         // loader: bank b's port 0 is taken (p0_busy)
    wire [3:0]   image_write_enable;               // bank b written this cycle
    wire [31:0]  image_write_address;              // 4 x 8 bits, bank b at [8b +: 8]
    wire [127:0] image_write_data;                 // 4 x 32 bits
    wire [15:0]  image_write_mask;                 // 4 x 4 bits (byte enables)
    wire         kernel_write_enable;
    wire [5:0]   kernel_write_address;
    wire [31:0]  kernel_write_data;
    wire [6:0]   image_rows_stored;
    wire         kernel_stored;

    ca_input_side dut (
        .clk(clk), .rst_n(rst_n),
        .accept(job_accept), .run(job_running),
        .cfg_n(latched_image_size_N), .kwords(kernel_word_count),
        .in_data(in_data), .in_valid(in_valid), .in_ready(in_ready),
        .p0_busy(loader_uses_port0),
        .img_we(image_write_enable), .img_waddr(image_write_address),
        .img_wdata(image_write_data), .img_wmask(image_write_mask),
        .aux_we(kernel_write_enable), .aux_waddr(kernel_write_address), .aux_wdata(kernel_write_data),
        .rows_done(image_rows_stored), .kernel_done(kernel_stored));

    // ---------------------------------------------------------------- SRAM macros (PDK models)
    reg  [3:0]   readback_bank_select_n   = 4'hF;   // port 1 chip select of each image bank (active low)
    reg  [7:0]   readback_address         = 8'd0;
    wire [127:0] image_bank_port1_read_data;
    reg          readback_aux_select_n    = 1'b1;   // port 1 chip select of AUX (active low)
    reg  [8:0]   readback_aux_address     = 9'd0;
    wire [31:0]  aux_port1_read_data;
    genvar bank;
    generate
        for (bank = 0; bank < 4; bank = bank + 1) begin : g_img
            sky130_sram_1kbyte_1rw1r_32x256_8 #(.VERBOSE(0)) u_img (
                .clk0(clk), .csb0(~image_write_enable[bank]), .web0(~image_write_enable[bank]),
                .wmask0(image_write_mask[4*bank +: 4]), .addr0(image_write_address[8*bank +: 8]),
                .din0(image_write_data[32*bank +: 32]), .dout0(),
                .clk1(clk), .csb1(readback_bank_select_n[bank]), .addr1(readback_address),
                .dout1(image_bank_port1_read_data[32*bank +: 32]));
        end
    endgenerate
    sky130_sram_2kbyte_1rw1r_32x512_8 #(.VERBOSE(0)) u_aux (
        .clk0(clk), .csb0(~kernel_write_enable), .web0(1'b0), .wmask0(4'hF),
        .addr0({3'd0, kernel_write_address}), .din0(kernel_write_data), .dout0(),
        .clk1(clk), .csb1(readback_aux_select_n), .addr1(readback_aux_address), .dout1(aux_port1_read_data));

    // ---------------------------------------------------------------- test data of the current job
    reg  [7:0]  kernel_weights     [0:255];         // K*K weights, row-major
    reg  [7:0]  image_pixels       [0:4095];        // N*N pixels, row-major
    reg  [31:0] input_stream_words [0:1087];        // the packed input stream: kernel words, then image words
    integer     image_size_N, kernel_size_K;
    integer     kernel_words, total_input_words;
    integer     random_seed, input_gap_percent, port0_busy_percent;
    integer     job_number = 0;

    function [7:0] pick_value(input integer pattern, input integer index);
        begin
            case (pattern)
                0:       pick_value = $random(random_seed);   // random 0..255
                1:       pick_value = index;                  // ramp: pixel index (easy to read in waveforms)
                2:       pick_value = 8'hFF;                  // all 255
                default: pick_value = 8'h00;                  // all 0 (after an all-255 job: finds missing writes)
            endcase
        end
    endfunction

    task make_job(input integer N, input integer K, input integer pattern);
        integer i;
        begin
            for (i = 0; i < K*K; i = i + 1) kernel_weights[i] = pick_value(pattern, i);
            for (i = 0; i < N*N; i = i + 1) image_pixels[i]   = pick_value(pattern, i);
            kernel_words      = (K*K + 3) / 4;
            total_input_words = kernel_words + (N*N + 3) / 4;
            for (i = 0; i < total_input_words; i = i + 1) input_stream_words[i] = 32'd0;   // unused bytes = 0
            for (i = 0; i < K*K; i = i + 1)
                input_stream_words[i/4][8*(i%4) +: 8] = kernel_weights[i];
            for (i = 0; i < N*N; i = i + 1)
                input_stream_words[kernel_words + i/4][8*(i%4) +: 8] = image_pixels[i];
        end
    endtask

    function integer random_below(input integer limit);          // 0 .. limit-1
        begin
            random_below = ($random(random_seed) & 32'h7fffffff) % limit;
        end
    endfunction

    // ---------------------------------------------------------------- error reporting
    integer error_count = 0;
    task automatic report_error(input [8*80-1:0] message);
        begin
            error_count = error_count + 1;
            if (error_count <= 25)
                $display("  ERROR t=%0t cycle %0d job %0d: %0s", $time, cycle_count, job_number, message);
            if (error_count == 25) begin                 // enough to debug: stop instead of running on
                $display("too many errors, stopping");
                $display("RESULT: FAIL");
                $finish;
            end
        end
    endtask

    // ---------------------------------------------------------------- drivers (falling edges)
    reg     p0_override_on       = 1'b0;            // ADDED (corner tests): drive p0_busy directly
    reg  [3:0] p0_override       = 4'd0;
    integer next_word_index      = 0;               // next input word to send
    reg     stream_active        = 1'b0;            // the current job's words are being offered
    reg     word_taken_last_edge = 1'b0;            // a word was transferred at the last rising edge
    integer driver_bank;
    always @(posedge clk) word_taken_last_edge <= in_valid && in_ready;
    always @(negedge clk) begin
        if (stream_active) begin
            if (word_taken_last_edge) next_word_index = next_word_index + 1;
            if (next_word_index < total_input_words) begin
                if (!(in_valid && !word_taken_last_edge)) begin          // no word is waiting: choose
                    if (random_below(100) < input_gap_percent) begin
                        in_valid = 1'b0; in_data = $random(random_seed); // gap: data has no meaning
                    end else begin
                        in_valid = 1'b1; in_data = input_stream_words[next_word_index];
                    end
                end                                                      // else: keep the waiting word
            end else begin
                in_valid = 1'b1; in_data = $random(random_seed);         // junk after the last word
            end
        end else begin
            in_valid = 1'b0; in_data = $random(random_seed);
        end
        // the loader takes port 0 of each bank at random
        for (driver_bank = 0; driver_bank < 4; driver_bank = driver_bank + 1)
            loader_uses_port0[driver_bank] = p0_override_on ? p0_override[driver_bank]
                                                            : (random_below(100) < port0_busy_percent);
    end

    // ---------------------------------------------------------------- write monitor (rising edges)
    reg     pixel_written      [0:4095];        // pixel (y, x) at y*64 + x already written this job
    integer pixels_written_in_row [0:63];       // pixels written per row this job
    integer kernel_words_written = 0;           // kernel words written this job
    integer input_stall_cycles = 0, writes_waiting_for_port0 = 0, last_write_cycle = 0;
    reg     word_waiting = 1'b0;                // a word was offered and not taken: it must stay
    reg  [31:0] waiting_word_data;
    integer monitor_bank, monitor_byte, pixel_x, pixel_y;
    always @(posedge clk) begin
        if (!rst_n) begin
            if (in_ready !== 1'b0 || image_write_enable !== 4'd0 || kernel_write_enable !== 1'b0)
                report_error("in_ready / image writes / kernel writes not 0 during reset");
        end else begin
            // ---- handshake
            if (in_ready !== 1'b0 && in_ready !== 1'b1) report_error("in_ready is X or Z");
            if (in_ready && !job_running)               report_error("in_ready = 1 while no job is running");
            if (stream_active && in_valid && in_ready && next_word_index >= total_input_words)
                report_error("a word was taken after the last input word of the job");
            if (word_waiting && (!in_valid || in_data !== waiting_word_data))
                report_error("testbench broke the stream rule (internal error)");
            word_waiting      = in_valid && !in_ready && stream_active && next_word_index < total_input_words;
            waiting_word_data = in_data;
            if (word_waiting) input_stall_cycles = input_stall_cycles + 1;
            // ---- statistics: a queued write waits because the loader holds port 0 of its bank
            if ((dut.q0_valid && loader_uses_port0[dut.q0_bank]) ||
                (dut.q1_valid && loader_uses_port0[dut.q1_bank]))
                writes_waiting_for_port0 = writes_waiting_for_port0 + 1;
            // ---- image writes, as the SRAM samples them
            for (monitor_bank = 0; monitor_bank < 4; monitor_bank = monitor_bank + 1) begin
                if (image_write_enable[monitor_bank]) begin
                    last_write_cycle = cycle_count;
                    if (loader_uses_port0[monitor_bank])
                        report_error("image write to a bank whose port 0 the loader uses");
                    if (image_write_mask[4*monitor_bank +: 4] == 4'd0)
                        report_error("image write with an empty byte mask");
                    for (monitor_byte = 0; monitor_byte < 4; monitor_byte = monitor_byte + 1) begin
                        if (image_write_mask[4*monitor_bank + monitor_byte]) begin
                            // decode the address back to (y, x):  address = {y[5:2], x[5:2]}, byte = x & 3,
                            // bank = (y + (y>>2)) & 3  ->  y[1:0] = (bank - y[3:2]) & 3
                            pixel_x = image_write_address[8*monitor_bank +: 4] * 4 + monitor_byte;
                            pixel_y = image_write_address[8*monitor_bank + 4 +: 4] * 4 +
                                      ((monitor_bank - image_write_address[8*monitor_bank + 4 +: 2]) & 3);
                            if (pixel_x >= image_size_N || pixel_y >= image_size_N)
                                report_error("image write to a byte outside the image");
                            else begin
                                if (image_write_data[32*monitor_bank + 8*monitor_byte +: 8] !==
                                    image_pixels[pixel_y * image_size_N + pixel_x])
                                    report_error("wrong pixel value written");
                                if (pixel_written[pixel_y*64 + pixel_x])
                                    report_error("pixel written twice");
                                pixel_written[pixel_y*64 + pixel_x] = 1'b1;
                                pixels_written_in_row[pixel_y] = pixels_written_in_row[pixel_y] + 1;
                            end
                        end
                    end
                end
            end
            // ---- kernel writes
            if (kernel_write_enable) begin
                if (kernel_write_address != kernel_words_written[5:0])
                    report_error("kernel word written to the wrong AUX address");
                else if (kernel_write_data !== input_stream_words[kernel_words_written])
                    report_error("wrong kernel word written");
                kernel_words_written = kernel_words_written + 1;
            end
        end
    end

    // ---------------------------------------------------------------- status monitor (falling edges)
    integer last_rows_stored = 0, check_row;
    always @(negedge clk) begin
        if (rst_n && job_running) begin
            if (image_rows_stored > image_size_N)     report_error("rows_done larger than N");
            if (image_rows_stored < last_rows_stored) report_error("rows_done decreased during a job");
            last_rows_stored = image_rows_stored;
            for (check_row = 0; check_row < 64; check_row = check_row + 1)
                if (check_row < image_rows_stored && pixels_written_in_row[check_row] != image_size_N)
                    report_error("rows_done counts a row that is not completely written");
            if (kernel_stored && kernel_words_written != kernel_words)
                report_error("kernel_done before every kernel word is written");
        end
    end

    // ---------------------------------------------------------------- read-back through port 1
    task read_back_everything;
        integer row_y, word_in_row, byte_index, column_x, row_bank;
        begin
            for (row_y = 0; row_y < image_size_N; row_y = row_y + 1) begin
                row_bank = (row_y + (row_y >> 2)) & 3;
                for (word_in_row = 0; word_in_row * 4 < image_size_N; word_in_row = word_in_row + 1) begin
                    @(negedge clk);
                    readback_bank_select_n = ~(4'd1 << row_bank);
                    readback_address       = (row_y >> 2) * 16 + word_in_row;
                    @(negedge clk);
                    readback_bank_select_n = 4'hF;     // sampled at the rising edge in between
                    #4;                                // data valid from the falling edge + 3 ns
                    for (byte_index = 0; byte_index < 4; byte_index = byte_index + 1) begin
                        column_x = 4 * word_in_row + byte_index;
                        if (column_x < image_size_N &&
                            image_bank_port1_read_data[32*row_bank + 8*byte_index +: 8] !==
                            image_pixels[row_y * image_size_N + column_x])
                            report_error("read-back: a pixel stored in the image SRAM is wrong");
                    end
                end
            end
            for (word_in_row = 0; word_in_row < kernel_words; word_in_row = word_in_row + 1) begin
                @(negedge clk); readback_aux_select_n = 1'b0; readback_aux_address = word_in_row;
                @(negedge clk); readback_aux_select_n = 1'b1;
                #4;
                if (aux_port1_read_data !== input_stream_words[word_in_row])
                    report_error("read-back: a kernel word stored in AUX is wrong");
            end
        end
    endtask

    // ---------------------------------------------------------------- one job
    integer jobs_failed = 0;
    task run_job(input integer N, input integer K, input integer pattern,
                 input integer gap_percent, input integer busy_percent);
        integer i, wait_cycles, errors_before, stalls_before, waits_before, accept_cycle;
        begin
            job_number    = job_number + 1;
            errors_before = error_count; stalls_before = input_stall_cycles;
            waits_before  = writes_waiting_for_port0;
            make_job(N, K, pattern);
            image_size_N = N; kernel_size_K = K;
            input_gap_percent = gap_percent; port0_busy_percent = busy_percent;
            for (i = 0; i < 4096; i = i + 1) pixel_written[i] = 1'b0;
            for (i = 0; i < 64; i = i + 1)   pixels_written_in_row[i] = 0;
            kernel_words_written = 0; last_rows_stored = 0;
            // controller: accept for one cycle, then run with N and the kernel word count latched
            @(posedge clk); job_accept <= 1'b1;
            @(posedge clk); job_accept <= 1'b0; job_running <= 1'b1;
                            latched_image_size_N <= N; kernel_word_count <= kernel_words;
            accept_cycle = cycle_count; next_word_index = 0; stream_active = 1'b1;
            // wait until every word is sent, every row is written and the kernel is in AUX
            wait_cycles = 0;
            while ((next_word_index < total_input_words || image_rows_stored != N || !kernel_stored ||
                    image_write_enable != 4'd0) && wait_cycles < 100000) begin
                @(negedge clk); wait_cycles = wait_cycles + 1;
            end
            if (wait_cycles >= 100000) report_error("timeout: the job did not finish");  // longest: ~10,500
            repeat (6) @(negedge clk);              // junk is still offered: nothing may be taken
            stream_active = 1'b0;
            @(posedge clk); job_running <= 1'b0;    // job over (controller DONE, then IDLE)
            // end-of-job checks
            if (image_rows_stored != N)            report_error("rows_done != N at the end of the job");
            if (!kernel_stored)                    report_error("kernel_done = 0 at the end of the job");
            if (kernel_words_written != kernel_words) report_error("not every kernel word was written");
            for (i = 0; i < N; i = i + 1)
                if (pixels_written_in_row[i] != N) report_error("not every pixel of a row was written");
            read_back_everything;
            if (error_count != errors_before) jobs_failed = jobs_failed + 1;
            $display("job %3d  N=%2d K=%2d  data=%s  gaps=%2d%%  port0-busy=%2d%%  words=%4d  cycles=%5d  stalls=%4d  waits=%4d  %s",
                     job_number, N, K, (pattern == 0) ? "random" : (pattern == 1) ? "ramp  " :
                     (pattern == 2) ? "all255" : "all0  ", gap_percent, busy_percent, total_input_words,
                     last_write_cycle - accept_cycle, input_stall_cycles - stalls_before,
                     writes_waiting_for_port0 - waits_before,
                     (error_count == errors_before) ? "PASS" : "FAIL");
        end
    endtask

    // ---------------------------------------------------------------- test plan
    integer n, k;
    initial begin
        if (!$value$plusargs("seed=%d", random_seed)) random_seed = 1;
        if ($test$plusargs("vcd")) begin
            $dumpfile("tb/results/unit/tb_ca_input_side.vcd");
            $dumpvars(0, tb_ca_input_side);
        end
        $display("tb_ca_input_side: seed %0d", random_seed);
        repeat (3) @(posedge clk);                  // outputs checked while rst_n = 0
        #2 rst_n = 1'b1;                            // released between clock edges

        // A: reference shapes, no input gaps, no loader conflicts
        run_job(16,  2, 0, 0, 0);
        run_job(64,  3, 0, 0, 0);
        run_job(64, 16, 0, 0, 0);
        run_job(19,  3, 1, 0, 0);
        // B: every N from 16 to 64 (every N mod 4, every row length), K cycling 2..16,
        //    input gaps 30 %, loader on port 0 20 % of the time per bank
        for (n = 16; n <= 64; n = n + 1) run_job(n, 2 + (n % 15), 0, 30, 20);
        // C: every K from 2 to 16 at N = 17 and N = 63, input gaps 50 %, port 0 busy 40 %
        for (k = 2; k <= 16; k = k + 1) begin
            run_job(17, k, 0, 50, 40);
            run_job(63, k, 0, 50, 40);
        end
        // D: stale data: an all-255 job, then an all-0 job of the same size (a missing write
        //    would leave a 255 behind in SRAM)
        run_job(37,  5, 2, 20, 20);
        run_job(37,  5, 3, 20, 20);
        run_job(64, 16, 2,  0,  0);
        run_job(64, 16, 3, 10, 10);
        // E: loader on port 0 almost always (90 %), no input gaps: the most queue pressure
        run_job(19,  4, 0, 0, 90);
        run_job(23,  7, 0, 0, 90);
        run_job(18, 16, 0, 0, 90);
        run_job(64,  2, 0, 0, 90);

        // F: ADDED corner tests (see the end of this file)
        run_corners;

        $display("-----------------------------------------------------------------------------------------");
        $display("jobs: %0d   failed: %0d   errors: %0d   input stall cycles: %0d   cycles a write waited for port 0: %0d",
                 job_number, jobs_failed, error_count, input_stall_cycles, writes_waiting_for_port0);
        $display("TOTAL: %0d passed, %0d failed", (job_number - jobs_failed) + corner_pass, jobs_failed + corner_fail);
        if (error_count == 0 && corner_fail == 0) $display("RESULT: PASS");
        else                                      $display("RESULT: FAIL");
        $finish;
    end

    // ---------------------------------------------------------------- watchdog
    initial begin
        #200_000_000;
        $display("ERROR: global timeout");
        $display("RESULT: FAIL");
        $finish;
    end
    // =================================================================================================
    // ADDED CORNER TESTS (run after the test plan above).  Every job line above counts as one test in
    // the TOTAL line; the corner tests below print [PASS]/[FAIL] lines.
    //   C1  two flushes of ONE stream word into the SAME bank (N=19, stream word 18: row 3, x=15..18
    //       completes SRAM word 3 AND ends the row -> q0 and q1 both in bank 3) while the loader holds
    //       port 0 of bank 3 for 20 cycles: in_ready stays 0, no write to bank 3, rows_done does not
    //       move; after the release q0 is written first, q1 in the next cycle, and rows_done grows by
    //       exactly 1 at q1 (the RowEnd entry)
    //   C2  asynchronous reset in the middle of a job while the assembly register and the queue hold
    //       data: every output is 0 at once; the next job (all-0 data) is stored exactly (a byte left
    //       from the aborted all-255 job would show up as a wrong pixel)
    //   C3  back-to-back without reset with a SIZE change: N=64 K=16 all-255, then N=17 K=2 all-0
    //       (stale cfg_n / kcount / kernel_done / assembly bytes)
    //   C4  X/Z on every output (in_ready, image and kernel write enables, rows_done, kernel_done, and the
    //       address / data / mask of every write) in every cycle after reset
    //   C5  counter limits: N=64 -> rows_done reaches 64 (7 bits, no wrap); K=16 -> 64 kernel words,
    //       kernel_done at AUX address 63
    //   C6  the loader holds port 0 of ALL four banks for 50 cycles in the middle of a job: no write, no
    //       word lost (queue full, in_ready = 0), job completes exactly
    // =================================================================================================
    integer corner_pass = 0, corner_fail = 0, x_errors = 0, xb;
    always @(posedge clk) begin
        if (rst_n) begin
            if (^{in_ready, image_write_enable, kernel_write_enable, image_rows_stored, kernel_stored} === 1'bx)
                x_errors = x_errors + 1;
            for (xb = 0; xb < 4; xb = xb + 1)
                if (image_write_enable[xb] === 1'b1 &&
                    ^{image_write_address[8*xb +: 8], image_write_data[32*xb +: 32],
                      image_write_mask[4*xb +: 4]} === 1'bx)
                    x_errors = x_errors + 1;
            if (kernel_write_enable === 1'b1 && ^{kernel_write_address, kernel_write_data} === 1'bx)
                x_errors = x_errors + 1;
        end
    end

    task corner_report(input [8*8-1:0] id, input [8*100-1:0] desc, input ok, input integer expv, input integer gotv);
        begin
            if (ok) begin corner_pass = corner_pass + 1; $display("[PASS] %0s: %0s", id, desc); end
            else begin
                corner_fail = corner_fail + 1;
                $display("[FAIL] %0s: %0s  expected=%0d, got=%0d, cycle=%0d", id, desc, expv, gotv, cycle_count);
            end
        end
    endtask

    // C1 watcher: waits for the double flush into bank 3, holds port 0 of bank 3, checks the order
    reg        c1_ok;
    integer    c1_rows0, c1_i, c1_found;
    reg [46:0] c1_q0, c1_q1;
    task c1_watch;
        begin
            c1_ok = 1'b1; c1_found = 0;
            while (!c1_found) begin
                @(posedge clk); #1;
                if (dut.q0_valid && dut.q1_valid && dut.q0_bank == 2'd3 && dut.q1_bank == 2'd3) c1_found = 1;
            end
            c1_q0 = dut.q0; c1_q1 = dut.q1; c1_rows0 = image_rows_stored;
            if (c1_q0[46] || !c1_q1[46]) c1_ok = 1'b0;          // q0 = full word, q1 = row end
            p0_override = 4'b1000; p0_override_on = 1'b1;       // applied at the next falling edge
            for (c1_i = 0; c1_i < 20; c1_i = c1_i + 1) begin
                @(posedge clk); #1;
                if (in_ready !== 1'b0 || image_write_enable[3] !== 1'b0 || image_rows_stored != c1_rows0)
                    c1_ok = 1'b0;
            end
            p0_override = 4'b0000;                              // released at the next falling edge
            @(negedge clk); #1;
            if (!(image_write_enable[3] && image_write_address[24 +: 8] == c1_q0[9:2] &&
                  image_write_mask[12 +: 4] == c1_q0[45:42])) c1_ok = 1'b0;      // q0 first
            @(posedge clk); #1;
            if (image_rows_stored != c1_rows0) c1_ok = 1'b0;    // q0 is not a row end
            if (!(image_write_enable[3] && image_write_address[24 +: 8] == c1_q1[9:2] &&
                  image_write_mask[12 +: 4] == c1_q1[45:42])) c1_ok = 1'b0;      // then q1
            @(posedge clk); #1;
            if (image_rows_stored != c1_rows0 + 1) c1_ok = 1'b0; // q1 (RowEnd) counted once
            p0_override_on = 1'b0;
        end
    endtask

    // C6 helper: all four banks busy for 50 cycles, once the job is well under way
    task c6_starve;
        begin
            wait (job_running === 1'b1 && image_rows_stored >= 10);
            @(negedge clk); p0_override = 4'b1111; p0_override_on = 1'b1;
            repeat (50) @(negedge clk);
            p0_override_on = 1'b0;
        end
    endtask

    reg     c2_zero;
    integer errors_before_corner;
    task run_corners;
        begin
            $display("-----------------------------------------------------------------------------------------");
            $display("added corner tests");
            // C1
            errors_before_corner = error_count;
            fork
                run_job(19, 2, 0, 0, 0);
                c1_watch;
            join
            corner_report("C1", "N=19: 2 flushes to bank 3, p0_busy[3]=1 for 20 cycles: wait, then q0, q1, rows_done+1",
                          c1_ok && error_count == errors_before_corner, 1, c1_ok);
            // C2: reset in the middle of an all-255 job
            errors_before_corner = error_count;
            job_number = job_number + 1;
            make_job(37, 5, 2);
            image_size_N = 37; kernel_size_K = 5; input_gap_percent = 0; port0_busy_percent = 0;
            for (c1_i = 0; c1_i < 4096; c1_i = c1_i + 1) pixel_written[c1_i] = 1'b0;
            for (c1_i = 0; c1_i < 64; c1_i = c1_i + 1)   pixels_written_in_row[c1_i] = 0;
            kernel_words_written = 0; last_rows_stored = 0;
            @(posedge clk); job_accept <= 1'b1;
            @(posedge clk); job_accept <= 1'b0; job_running <= 1'b1;
                            latched_image_size_N <= 37; kernel_word_count <= kernel_words;
            next_word_index = 0; stream_active = 1'b1;
            wait (image_rows_stored >= 5);
            c1_found = 0;
            while (!c1_found) begin @(posedge clk); #1 if (dut.assemblyReg_v && dut.q0_valid) c1_found = 1; end
            @(posedge clk); #3;
            rst_n = 1'b0; job_running = 1'b0; stream_active = 1'b0;       // async reset between edges
            #1 c2_zero = (in_ready === 1'b0 && image_write_enable === 4'd0 && kernel_write_enable === 1'b0 &&
                          image_rows_stored === 7'd0 && kernel_stored === 1'b0);
            repeat (2) @(negedge clk);
            #2 rst_n = 1'b1;
            repeat (2) @(negedge clk);
            run_job(37, 5, 3, 0, 0);                                      // all-0 job of the same size
            corner_report("C2", "async reset mid job (assembly reg + queue full): outputs 0 at once, next job exact",
                          c2_zero && error_count == errors_before_corner, 1, c2_zero);
            // C3
            errors_before_corner = error_count;
            run_job(64, 16, 2, 0, 0);
            run_job(17,  2, 3, 0, 0);
            corner_report("C3", "back to back with size change: N=64 K=16 all-255 -> N=17 K=2 all-0",
                          error_count == errors_before_corner, 0, error_count - errors_before_corner);
            // C5
            errors_before_corner = error_count;
            run_job(64, 16, 0, 10, 10);
            corner_report("C5", "N=64 K=16: rows_done reaches 64 (no 7-bit wrap), 64 kernel words, kernel_done",
                          error_count == errors_before_corner && image_rows_stored == 64 && kernel_stored === 1'b1,
                          64, image_rows_stored);
            // C6
            errors_before_corner = error_count;
            fork
                run_job(41, 6, 0, 0, 0);
                c6_starve;
            join
            corner_report("C6", "p0_busy on all 4 banks for 50 cycles mid job: no write, no word lost, job exact",
                          error_count == errors_before_corner, 0, error_count - errors_before_corner);
            // C4 (whole run)
            corner_report("C4", "no X/Z on any output, nor on address/data/mask of any write (all cycles)",
                          x_errors == 0, 0, x_errors);
        end
    endtask
endmodule

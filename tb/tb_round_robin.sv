`timescale 1ns/1ps

module tb_round_robin;
    localparam int NUM_CASES = 9;
    localparam logic [NUM_CASES*8-1:0] CASE_WIDTHS = {
        8'd64, 8'd32, 8'd16, 8'd8, 8'd5, 8'd4, 8'd3, 8'd2, 8'd1
    };
    localparam logic [NUM_CASES*8-1:0] CASE_DATA_WIDTHS = {
        8'd16, 8'd32, 8'd8, 8'd12, 8'd8, 8'd16, 8'd4, 8'd1, 8'd8
    };

    logic [NUM_CASES-1:0] done;
    int                   case_errors [NUM_CASES];
    logic                 start;

    genvar gi;
    generate
        for (gi = 0; gi < NUM_CASES; gi = gi + 1) begin : gen_case
            localparam int NUM_REQ    = int'(CASE_WIDTHS[gi*8 +: 8]);
            localparam int DATA_WIDTH = int'(CASE_DATA_WIDTHS[gi*8 +: 8]);

            logic                               clk;
            logic                               rst_n;
            logic                               en;
            logic [NUM_REQ-1:0]                 valid_in;
            logic [NUM_REQ-1:0][DATA_WIDTH-1:0] data_in;
            logic [NUM_REQ-1:0]                 valid_out;
            logic [DATA_WIDTH-1:0]              data_out;

            round_robin #(
                .NUM_REQ   (NUM_REQ   ),
                .DATA_WIDTH(DATA_WIDTH)
            ) dut (
                .i_clk  (clk      ),
                .i_rst_n(rst_n    ),
                .i_en   (en       ),
                .i_valid(valid_in ),
                .i_data (data_in  ),
                .o_valid(valid_out),
                .o_data (data_out )
            );

            int ref_prio;
            int errors;

            function automatic logic [NUM_REQ-1:0] calc_expected_valid(
                input logic [NUM_REQ-1:0] v_vec,
                input int                 prio
            );
                logic [NUM_REQ-1:0] exp;
                exp = '0;
                for (int offset = 0; offset < NUM_REQ; offset++) begin
                    if ((exp == '0) && v_vec[(prio + offset) % NUM_REQ]) begin
                        exp[(prio + offset) % NUM_REQ] = 1'b1;
                    end
                end
                return exp;
            endfunction

            function automatic logic [DATA_WIDTH-1:0] calc_expected_data(
                input logic [NUM_REQ-1:0]                 exp_valid,
                input logic [NUM_REQ-1:0][DATA_WIDTH-1:0] d_vec
            );
                logic [DATA_WIDTH-1:0] exp;
                exp = '0;
                for (int i = 0; i < NUM_REQ; i++) begin
                    if (exp_valid[i]) begin
                        exp = d_vec[i];
                    end
                end
                return exp;
            endfunction

            function automatic int calc_next_prio(
                input logic [NUM_REQ-1:0] v_vec,
                input logic [NUM_REQ-1:0] gnt_vec,
                input int                 prio,
                input logic               en_val
            );
                int next_p;
                next_p = prio;
                if (en_val && (|v_vec)) begin
                    for (int i = 0; i < NUM_REQ; i++) begin
                        if (gnt_vec[i]) begin
                            next_p = (i + 1) % NUM_REQ;
                        end
                    end
                end
                return next_p;
            endfunction

            task automatic init_distinct_data(
                input logic [DATA_WIDTH-1:0] seed
            );
                for (int i = 0; i < NUM_REQ; i++) begin
                    data_in[i] = seed ^ DATA_WIDTH'(i * 3 + 1);
                end
            endtask

            task automatic check_comb(
                input logic [NUM_REQ-1:0] v_vec,
                input logic               en_val,
                input string              label
            );
                logic [NUM_REQ-1:0]    exp_valid;
                logic [DATA_WIDTH-1:0] exp_data;
                valid_in = v_vec;
                en       = en_val;
                #1;
                exp_valid = calc_expected_valid(v_vec, ref_prio);
                exp_data  = calc_expected_data(exp_valid, data_in);

                if ((valid_out & ~v_vec) != '0) begin
                    $display("[FAIL][NUM_REQ=%0d][DW=%0d][%s] granted inactive requester: i_valid=%b o_valid=%b",
                             NUM_REQ, DATA_WIDTH, label, v_vec, valid_out);
                    errors++;
                end
                if ((v_vec != '0) && (valid_out == '0)) begin
                    $display("[FAIL][NUM_REQ=%0d][DW=%0d][%s] failed to grant active requester: i_valid=%b o_valid=%b",
                             NUM_REQ, DATA_WIDTH, label, v_vec, valid_out);
                    errors++;
                end
                if ((valid_out & (valid_out - NUM_REQ'(1'b1))) != '0) begin
                    $display("[FAIL][NUM_REQ=%0d][DW=%0d][%s] o_valid not one-hot: i_valid=%b o_valid=%b",
                             NUM_REQ, DATA_WIDTH, label, v_vec, valid_out);
                    errors++;
                end
                if (valid_out !== exp_valid) begin
                    $display("[FAIL][NUM_REQ=%0d][DW=%0d][%s] prio=%0d i_valid=%b en=%b expected=%b got=%b",
                             NUM_REQ, DATA_WIDTH, label, ref_prio, v_vec, en_val, exp_valid, valid_out);
                    errors++;
                end
                if (data_out !== exp_data) begin
                    $display("[FAIL][NUM_REQ=%0d][DW=%0d][%s] prio=%0d i_valid=%b o_valid=%b data expected=%h got=%h",
                             NUM_REQ, DATA_WIDTH, label, ref_prio, v_vec, valid_out, exp_data, data_out);
                    errors++;
                end
            endtask

            task automatic step_cycle(
                input logic [NUM_REQ-1:0] v_vec,
                input logic               en_val,
                input string              label
            );
                logic [NUM_REQ-1:0] exp_valid;
                check_comb(v_vec, en_val, label);
                exp_valid = calc_expected_valid(v_vec, ref_prio);
                #4;
                clk = 1'b1;
                #5;
                clk = 1'b0;
                ref_prio = calc_next_prio(v_vec, exp_valid, ref_prio, en_val);
            endtask

            task automatic do_async_reset();
                rst_n    = 1'b0;
                ref_prio = 0;
                #2;
                rst_n = 1'b1;
                #2;
            endtask

            initial begin
                int                 grant_counts [NUM_REQ];
                int                 num_patterns;
                logic [63:0]        prng;
                logic [NUM_REQ-1:0] rand_valid;
                logic               rand_en;

                clk             = 1'b0;
                rst_n           = 1'b0;
                en              = 1'b0;
                valid_in        = '0;
                data_in         = '0;
                ref_prio        = 0;
                errors          = 0;
                done[gi]        = 1'b0;
                case_errors[gi] = 0;

                wait (start);

                init_distinct_data(DATA_WIDTH'(8'hA5));

                // 1. Reset state check
                do_async_reset();
                check_comb('0, 1'b1, "reset_idle");
                check_comb('1, 1'b1, "reset_all_valid");

                // 2. Full contention rotation across 3 complete revolutions
                for (int i = 0; i < NUM_REQ; i++) begin
                    grant_counts[i] = 0;
                end
                for (int c = 0; c < 3 * NUM_REQ; c++) begin
                    step_cycle('1, 1'b1, "full_rotation");
                    for (int i = 0; i < NUM_REQ; i++) begin
                        if (valid_out[i]) begin
                            grant_counts[i]++;
                        end
                    end
                end
                for (int i = 0; i < NUM_REQ; i++) begin
                    if (grant_counts[i] != 3) begin
                        $display("[FAIL][NUM_REQ=%0d][fairness] bit %0d got %0d grants (expected 3)",
                                 NUM_REQ, i, grant_counts[i]);
                        errors++;
                    end
                end

                // 3. Idle cycles preserve priority
                step_cycle('1, 1'b1, "pre_idle_advance");
                step_cycle('0, 1'b1, "idle_en1_a");
                step_cycle('0, 1'b1, "idle_en1_b");
                step_cycle('0, 1'b0, "idle_en0");
                step_cycle('1, 1'b1, "post_idle_check");

                // 4. Stall / hold with i_en == 0 keeps grant, data, and priority stable
                for (int hold = 0; hold < 4; hold++) begin
                    step_cycle('1, 1'b0, "hold_en0");
                end
                step_cycle('1, 1'b1, "release_en1");

                // 5. Combinational response within same cycle without clock edge
                init_distinct_data(DATA_WIDTH'(8'h5C));
                for (int bit_idx = 0; bit_idx < NUM_REQ; bit_idx++) begin
                    check_comb(NUM_REQ'(1'b1) << bit_idx, 1'b1, "comb_single");
                end
                check_comb('0, 1'b1, "comb_zero");
                check_comb('1, 1'b1, "comb_all_after_sweep");

                // 6. Single-requester and wrap-around checks
                for (int bit_idx = 0; bit_idx < NUM_REQ; bit_idx++) begin
                    step_cycle(NUM_REQ'(1'b1) << bit_idx, 1'b1, "single_valid");
                    step_cycle('1, 1'b1, "wrap_after_single");
                end

                // 7. Mid-run async reset without clock edge
                if (NUM_REQ > 1) begin
                    step_cycle('1, 1'b1, "pre_mid_reset");
                    do_async_reset();
                    check_comb('1, 1'b1, "post_mid_reset");
                end

                // 8. Exhaustive check for small widths (NUM_REQ <= 4)
                if (NUM_REQ <= 4) begin
                    num_patterns = 1 << NUM_REQ;
                    for (int start_p = 0; start_p < NUM_REQ; start_p++) begin
                        for (int pat = 0; pat < num_patterns; pat++) begin
                            do_async_reset();
                            for (int adv = 0; adv < start_p; adv++) begin
                                step_cycle('1, 1'b1, "exhaustive_setup");
                            end
                            step_cycle(NUM_REQ'(pat), 1'b1, "exhaustive_en1");
                            step_cycle('1, 1'b1, "exhaustive_next");
                        end
                    end
                end

                // 9. Pseudo-random stress test (deterministic LCG) with random i_data
                prng = 64'h9E37_79B9_7F4A_7C15 ^ 64'(NUM_REQ);
                for (int c = 0; c < 400; c++) begin
                    prng       = prng * 64'd6364136223846793005 + 64'd1442695040888963407;
                    rand_valid = prng[NUM_REQ-1:0];
                    rand_en    = prng[63] | prng[62];
                    for (int i = 0; i < NUM_REQ; i++) begin
                        prng       = prng * 64'd6364136223846793005 + 64'd1442695040888963407;
                        data_in[i] = prng[DATA_WIDTH-1:0];
                    end
                    if ((c % 23) == 0) begin
                        rand_valid = '0;
                    end else if ((c % 29) == 0) begin
                        rand_valid = '1;
                    end
                    step_cycle(rand_valid, rand_en, "prng");
                end

                case_errors[gi] = errors;
                done[gi]        = 1'b1;
            end
        end
    endgenerate

    initial begin
        int total_errors;
        start = 1'b0;
        #1;
        start = 1'b1;

        wait (&done);
        #1;

        total_errors = 0;
        for (int i = 0; i < NUM_CASES; i++) begin
            total_errors += case_errors[i];
        end

        if (total_errors == 0) begin
            $display("PASS: tb_round_robin (%0d configurations, 0 errors)", NUM_CASES);
        end else begin
            $display("FAIL: tb_round_robin (%0d total errors)", total_errors);
            $fatal(1, "tb_round_robin failed");
        end
        $finish;
    end
endmodule

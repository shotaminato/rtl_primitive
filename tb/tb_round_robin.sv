`timescale 1ns/1ps

module tb_round_robin;
    localparam int NUM_CASES = 9;
    localparam logic [NUM_CASES*8-1:0] CASE_WIDTHS = {
        8'd64, 8'd32, 8'd16, 8'd8, 8'd5, 8'd4, 8'd3, 8'd2, 8'd1
    };

    logic [NUM_CASES-1:0] done;
    int                   case_errors [NUM_CASES];
    logic                 start;

    genvar gi;
    generate
        for (gi = 0; gi < NUM_CASES; gi = gi + 1) begin : gen_case
            localparam int NUM_REQ = int'(CASE_WIDTHS[gi*8 +: 8]);

            logic               clk;
            logic               rst_n;
            logic               en;
            logic [NUM_REQ-1:0] req;
            logic [NUM_REQ-1:0] gnt;

            round_robin #(
                .NUM_REQ(NUM_REQ)
            ) dut (
                .i_clk  (clk  ),
                .i_rst_n(rst_n),
                .i_en   (en   ),
                .i_req  (req  ),
                .o_gnt  (gnt  )
            );

            int ref_prio;
            int errors;

            function automatic logic [NUM_REQ-1:0] calc_expected_gnt(
                input logic [NUM_REQ-1:0] req_vec,
                input int                 prio
            );
                logic [NUM_REQ-1:0] exp;
                exp = '0;
                for (int offset = 0; offset < NUM_REQ; offset++) begin
                    if ((exp == '0) && req_vec[(prio + offset) % NUM_REQ]) begin
                        exp[(prio + offset) % NUM_REQ] = 1'b1;
                    end
                end
                return exp;
            endfunction

            function automatic int calc_next_prio(
                input logic [NUM_REQ-1:0] req_vec,
                input logic [NUM_REQ-1:0] gnt_vec,
                input int                 prio,
                input logic               en_val
            );
                int next_p;
                next_p = prio;
                if (en_val && (|req_vec)) begin
                    for (int i = 0; i < NUM_REQ; i++) begin
                        if (gnt_vec[i]) begin
                            next_p = (i + 1) % NUM_REQ;
                        end
                    end
                end
                return next_p;
            endfunction

            task automatic check_comb(
                input logic [NUM_REQ-1:0] req_vec,
                input logic               en_val,
                input string              label
            );
                logic [NUM_REQ-1:0] exp_gnt;
                req = req_vec;
                en  = en_val;
                #1;
                exp_gnt = calc_expected_gnt(req_vec, ref_prio);

                if ((gnt & ~req_vec) != '0) begin
                    $display("[FAIL][NUM_REQ=%0d][%s] granted inactive requester: req=%b gnt=%b",
                             NUM_REQ, label, req_vec, gnt);
                    errors++;
                end
                if ((req_vec != '0) && (gnt == '0)) begin
                    $display("[FAIL][NUM_REQ=%0d][%s] failed to grant active requester: req=%b gnt=%b",
                             NUM_REQ, label, req_vec, gnt);
                    errors++;
                end
                if ((gnt & (gnt - NUM_REQ'(1'b1))) != '0) begin
                    $display("[FAIL][NUM_REQ=%0d][%s] grant not one-hot: req=%b gnt=%b",
                             NUM_REQ, label, req_vec, gnt);
                    errors++;
                end
                if (gnt !== exp_gnt) begin
                    $display("[FAIL][NUM_REQ=%0d][%s] prio=%0d req=%b en=%b expected=%b got=%b",
                             NUM_REQ, label, ref_prio, req_vec, en_val, exp_gnt, gnt);
                    errors++;
                end
            endtask

            task automatic step_cycle(
                input logic [NUM_REQ-1:0] req_vec,
                input logic               en_val,
                input string              label
            );
                logic [NUM_REQ-1:0] exp_gnt;
                check_comb(req_vec, en_val, label);
                exp_gnt = calc_expected_gnt(req_vec, ref_prio);
                #4;
                clk = 1'b1;
                #5;
                clk = 1'b0;
                ref_prio = calc_next_prio(req_vec, exp_gnt, ref_prio, en_val);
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
                logic [NUM_REQ-1:0] rand_req;
                logic               rand_en;

                clk             = 1'b0;
                rst_n           = 1'b0;
                en              = 1'b0;
                req             = '0;
                ref_prio        = 0;
                errors          = 0;
                done[gi]        = 1'b0;
                case_errors[gi] = 0;

                wait (start);

                // 1. Reset state check
                do_async_reset();
                check_comb('0, 1'b1, "reset_idle");
                check_comb('1, 1'b1, "reset_all_req");

                // 2. Full contention rotation across 3 complete revolutions
                for (int i = 0; i < NUM_REQ; i++) begin
                    grant_counts[i] = 0;
                end
                for (int c = 0; c < 3 * NUM_REQ; c++) begin
                    step_cycle('1, 1'b1, "full_rotation");
                    for (int i = 0; i < NUM_REQ; i++) begin
                        if (gnt[i]) begin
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

                // 4. Stall / hold with i_en == 0 keeps grant and priority stable
                for (int hold = 0; hold < 4; hold++) begin
                    step_cycle('1, 1'b0, "hold_en0");
                end
                step_cycle('1, 1'b1, "release_en1");

                // 5. Combinational response within same cycle without clock edge
                for (int bit_idx = 0; bit_idx < NUM_REQ; bit_idx++) begin
                    check_comb(NUM_REQ'(1'b1) << bit_idx, 1'b1, "comb_single");
                end
                check_comb('0, 1'b1, "comb_zero");
                check_comb('1, 1'b1, "comb_all_after_sweep");

                // 6. Single-requester and wrap-around checks
                for (int bit_idx = 0; bit_idx < NUM_REQ; bit_idx++) begin
                    step_cycle(NUM_REQ'(1'b1) << bit_idx, 1'b1, "single_req");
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

                // 9. Pseudo-random stress test (deterministic LCG)
                prng = 64'h9E37_79B9_7F4A_7C15 ^ 64'(NUM_REQ);
                for (int c = 0; c < 400; c++) begin
                    prng     = prng * 64'd6364136223846793005 + 64'd1442695040888963407;
                    rand_req = prng[NUM_REQ-1:0];
                    rand_en  = prng[63] | prng[62];
                    if ((c % 23) == 0) begin
                        rand_req = '0;
                    end else if ((c % 29) == 0) begin
                        rand_req = '1;
                    end
                    step_cycle(rand_req, rand_en, "prng");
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

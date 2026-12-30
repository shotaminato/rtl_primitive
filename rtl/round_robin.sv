`timescale 1ns/1ps

// Round-robin arbiter.
//
// Selects one active bit from i_req as a one-hot grant on o_gnt using
// rotating priority starting from bit 0 after reset.
//
// Priority advances on the rising edge of i_clk when i_en is high and at
// least one request is present (|i_req). Keeping i_en low holds the current
// priority order without gating o_gnt, allowing i_en to connect directly to
// a downstream ready signal without forming a combinational loop.

module round_robin #(
    parameter int NUM_REQ = 4
) (
    input  logic               i_clk  ,
    input  logic               i_rst_n,
    input  logic               i_en   ,
    input  logic [NUM_REQ-1:0] i_req  ,
    output logic [NUM_REQ-1:0] o_gnt
);

    ////////////////////////////////////////////////////////////////////////////////////
    // Parameter checking
    ////////////////////////////////////////////////////////////////////////////////////

`ifndef SYNTHESIS
    initial begin
        if (NUM_REQ < 1) begin
            $error("round_robin: NUM_REQ must be at least 1 (NUM_REQ=%0d)", NUM_REQ);
        end
    end
`endif

    ////////////////////////////////////////////////////////////////////////////////////
    // Main logic
    ////////////////////////////////////////////////////////////////////////////////////

    localparam int NUM_STAGES = (NUM_REQ <= 1) ? 0 : $clog2(NUM_REQ);

    // Mask bit j is 1 when requester j is at or above the current highest-priority index.
    // An all-zero mask falls through to unmasked_gnt, giving requester 0 highest priority.
    logic [NUM_REQ-1:0] mask;
    logic [NUM_REQ-1:0] mask_next;
    logic [NUM_REQ-1:0] masked_req;
    logic [NUM_REQ-1:0] masked_incl_or;
    logic [NUM_REQ-1:0] unmasked_incl_or;
    logic [NUM_REQ-1:0] masked_prefix_or;
    logic [NUM_REQ-1:0] unmasked_prefix_or;
    logic [NUM_REQ-1:0] masked_gnt;
    logic [NUM_REQ-1:0] unmasked_gnt;
    logic               has_masked_req;
    logic               any_req;
    logic               update_en;

    assign masked_req = i_req & mask;

    // Parallel prefix OR (Kogge-Stone): replaces two's-complement arithmetic
    // (~x + 1 and o_gnt - 1) with pure bitwise logic of O(log N) depth.
    // After NUM_STAGES stages, bit j of *_incl_or is |vec[j:0], and bit j of
    // *_prefix_or (exclusive) is 1 when any lower-indexed bit (0..j-1) is set.
    genvar gs;
    generate
        if (NUM_STAGES == 0) begin : gen_prefix_w1
            assign masked_incl_or     = masked_req;
            assign unmasked_incl_or   = i_req;
            assign masked_prefix_or   = 1'b0;
            assign unmasked_prefix_or = 1'b0;
        end else begin : gen_prefix_wn
            for (gs = 0; gs < NUM_STAGES; gs = gs + 1) begin : gen_stage
                localparam int DIST = 1 << gs;
                logic [NUM_REQ-1:0] masked_in;
                logic [NUM_REQ-1:0] unmasked_in;
                logic [NUM_REQ-1:0] masked_out;
                logic [NUM_REQ-1:0] unmasked_out;

                if (gs == 0) begin : gen_first
                    assign masked_in   = masked_req;
                    assign unmasked_in = i_req;
                end else begin : gen_next
                    assign masked_in   = gen_stage[gs-1].masked_out;
                    assign unmasked_in = gen_stage[gs-1].unmasked_out;
                end

                assign masked_out   = masked_in   | {masked_in[NUM_REQ-1-DIST:0], {DIST{1'b0}}};
                assign unmasked_out = unmasked_in | {unmasked_in[NUM_REQ-1-DIST:0], {DIST{1'b0}}};
            end

            assign masked_incl_or     = gen_stage[NUM_STAGES-1].masked_out;
            assign unmasked_incl_or   = gen_stage[NUM_STAGES-1].unmasked_out;
            assign masked_prefix_or   = {masked_incl_or[NUM_REQ-2:0], 1'b0};
            assign unmasked_prefix_or = {unmasked_incl_or[NUM_REQ-2:0], 1'b0};
        end
    endgenerate

    assign masked_gnt     = masked_req & ~masked_prefix_or;
    assign unmasked_gnt   = i_req      & ~unmasked_prefix_or;
    assign has_masked_req = masked_incl_or[NUM_REQ-1];
    assign any_req        = unmasked_incl_or[NUM_REQ-1];

    assign o_gnt = ( has_masked_req ? masked_gnt   : '0)
                 | (~has_masked_req ? unmasked_gnt : '0);

    // Next priority starts strictly above the granted bit; wraps to '0 when MSB is granted.
    // The exclusive prefix OR of the selected request vector already has 1s strictly above
    // its lowest active bit (and all 0s when the MSB is granted).
    assign mask_next = ( has_masked_req ? masked_prefix_or   : '0)
                     | (~has_masked_req ? unmasked_prefix_or : '0);
    assign update_en = i_en & any_req;

    `DFFR(mask, mask_next, update_en, i_clk, i_rst_n)

endmodule

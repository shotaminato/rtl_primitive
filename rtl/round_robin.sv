`timescale 1ns/1ps

// Round-robin arbiter.
//
// Selects one active bit from i_req as a one-hot grant on o_gnt using
// rotating priority starting from bit 0 after reset.
//
// Priority advances on the rising edge of i_clk when i_en is high and at
// least one request is granted (|o_gnt). Keeping i_en low holds the current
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

    localparam logic [NUM_REQ-1:0] ONE = NUM_REQ'(1'b1);

    // Mask bit j is 1 when requester j is at or above the current highest-priority index.
    // An all-zero mask falls through to unmasked_gnt, giving requester 0 highest priority.
    logic [NUM_REQ-1:0] mask;
    logic [NUM_REQ-1:0] mask_next;
    logic [NUM_REQ-1:0] masked_req;
    logic [NUM_REQ-1:0] masked_gnt;
    logic [NUM_REQ-1:0] unmasked_gnt;
    logic               has_masked_req;
    logic               update_en;

    assign masked_req     = i_req & mask;
    assign masked_gnt     = masked_req & (~masked_req + ONE);
    assign unmasked_gnt   = i_req & (~i_req + ONE);
    assign has_masked_req = |masked_req;

    assign o_gnt = ( has_masked_req ? masked_gnt   : '0)
                 | (~has_masked_req ? unmasked_gnt : '0);

    // Next priority starts strictly above the granted bit; wraps to '0 when MSB is granted.
    assign mask_next = ~(o_gnt | (o_gnt - ONE));
    assign update_en = i_en & (|o_gnt);

    `DFFR(mask, mask_next, update_en, i_clk, i_rst_n)

endmodule

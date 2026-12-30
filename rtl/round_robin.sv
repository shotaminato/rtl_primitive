`timescale 1ns/1ps

// Round-robin arbiter with data mux.
//
// Selects one active bit from i_valid as a one-hot grant on o_valid and routes
// the corresponding i_data entry to o_data (or '0 when no input is valid),
// using rotating priority starting from bit 0 after reset.
//
// Priority advances on the rising edge of i_clk when i_en is high and at
// least one input is valid (|i_valid). Keeping i_en low holds the current
// priority order without gating o_valid or o_data, allowing i_en to connect
// directly to a downstream ready signal without forming a combinational loop.

module round_robin #(
    parameter int NUM_REQ    = 4,
    parameter int DATA_WIDTH = 8
) (
    input  logic                               i_clk  ,
    input  logic                               i_rst_n,
    input  logic                               i_en   ,
    input  logic [NUM_REQ-1:0]                 i_valid,
    input  logic [NUM_REQ-1:0][DATA_WIDTH-1:0] i_data ,
    output logic [NUM_REQ-1:0]                 o_valid,
    output logic [DATA_WIDTH-1:0]              o_data
);

    ////////////////////////////////////////////////////////////////////////////////////
    // Parameter checking
    ////////////////////////////////////////////////////////////////////////////////////

`ifndef SYNTHESIS
    initial begin
        if (NUM_REQ < 1) begin
            $error("round_robin: NUM_REQ must be at least 1 (NUM_REQ=%0d)", NUM_REQ);
        end
        if (DATA_WIDTH < 1) begin
            $error("round_robin: DATA_WIDTH must be at least 1 (DATA_WIDTH=%0d)", DATA_WIDTH);
        end
    end
`endif

    ////////////////////////////////////////////////////////////////////////////////////
    // Main logic
    ////////////////////////////////////////////////////////////////////////////////////

    // Tree depth = ceil(log2(NUM_REQ)); PAD_REQ rounds leaf count up to a power of 2
    // so every internal stage pairs adjacent subtrees evenly (NUM_REQ=1 => 0 stages).
    localparam int NUM_STAGES = (NUM_REQ <= 1) ? 0 : $clog2(NUM_REQ);
    localparam int PAD_REQ    = 1 << NUM_STAGES;

    // Mask bit j is 1 when requester j is at or above the current highest-priority index.
    // An all-zero mask falls through to the unmasked tree, giving requester 0 highest priority.
    logic [NUM_REQ-1:0]    mask;
    logic [NUM_REQ-1:0]    mask_next;
    logic [NUM_REQ-1:0]    masked_valid;
    logic                  masked_any;
    logic                  unmasked_any;
    logic [DATA_WIDTH-1:0] masked_data;
    logic [DATA_WIDTH-1:0] unmasked_data;
    logic [NUM_REQ-1:0]    masked_gnt;
    logic [NUM_REQ-1:0]    unmasked_gnt;
    logic [NUM_REQ-1:0]    masked_mask_next;
    logic [NUM_REQ-1:0]    unmasked_mask_next;
    logic                  update_en;

    // Keep only requests at or above the current priority pointer. If none are
    // valid here, the root mux wraps around by selecting the unmasked tree instead.
    assign masked_valid = i_valid & mask;

    ////////////////////////////////////////////////////////////////////////////////////
    // Dual binary priority-select trees (gt=0: masked, gt=1: unmasked)
    ////////////////////////////////////////////////////////////////////////////////////
    // Each tree reduces its valid vector from leaves (width 1) up to the root,
    // preferring the lower-indexed child at every node. Selecting data in lockstep
    // with valid arbitration avoids waiting for o_valid and driving a flat N-way mux.
    //
    // Signals carried at each stage:
    //   v : 1 if any requester in this subtree is valid
    //   d : data of the lowest-indexed valid requester in this subtree
    //   g : one-hot grant vector (all 0s if no requester in this subtree is valid)
    //   m : next-priority mask (1s strictly above the subtree's winner, 0s otherwise)
    //
    // Example (NUM_REQ=4, tree structure):
    //   stage 0: (0,1) -> node 0,  (2,3) -> node 1
    //   stage 1: (node 0, node 1) -> root
    //
    // Combine rule for lower (higher-priority) child L and upper child H:
    //   v_out = v_lo | v_hi
    //   d_out = (v_lo ? d_lo : '0) | (~v_lo ? d_hi : '0)
    //   g_out = {(~v_lo & g_hi), g_lo}   // drop H's grant if L has a valid request
    //   m_out = {( v_lo | m_hi), m_lo}   // force H's mask to 1s if L won
    //
    // Pure bitwise/mux logic: no arithmetic operators (+ / -) are used in the datapath.
    genvar gt, gi, gs, gn;
    generate
        for (gt = 0; gt < 2; gt = gt + 1) begin : gen_tree
            logic [NUM_REQ-1:0]                 tree_valid_in;
            logic [PAD_REQ-1:0]                 leaf_v;
            logic [PAD_REQ-1:0][DATA_WIDTH-1:0] leaf_d;
            logic [NUM_REQ-1:0]                 leaf_g;
            logic [NUM_REQ-1:0]                 leaf_m;
            logic                               tree_any;
            logic [DATA_WIDTH-1:0]              tree_data;
            logic [NUM_REQ-1:0]                 tree_gnt;
            logic [NUM_REQ-1:0]                 tree_mask_next;

            if (gt == 0) begin : gen_src_masked
                assign tree_valid_in = masked_valid;
            end else begin : gen_src_unmasked
                assign tree_valid_in = i_valid;
            end

            // Initialize leaves. Pad v/d beyond NUM_REQ with 0 so padding never wins;
            // g/m stay NUM_REQ wide because out-of-range bits are never output.
            // leaf_m starts at 0 since a 1-bit subtree has no higher bit above it.
            for (gi = 0; gi < PAD_REQ; gi = gi + 1) begin : gen_leaf
                if (gi < NUM_REQ) begin : gen_active
                    assign leaf_v[gi] = tree_valid_in[gi];
                    assign leaf_d[gi] = i_data[gi];
                    assign leaf_g[gi] = tree_valid_in[gi];
                    assign leaf_m[gi] = 1'b0;
                end else begin : gen_pad
                    assign leaf_v[gi] = 1'b0;
                    assign leaf_d[gi] = '0;
                end
            end

            if (NUM_STAGES == 0) begin : gen_w1
                // Single-requester degenerate case: leaf passes directly to root.
                assign tree_any       = leaf_v[0];
                assign tree_data      = leaf_d[0];
                assign tree_gnt       = leaf_g;
                assign tree_mask_next = leaf_m;
            end else begin : gen_wn
                for (gs = 0; gs < NUM_STAGES; gs = gs + 1) begin : gen_stage
                    localparam int CHILD_W  = 1 << gs;           // requesters per child subtree
                    localparam int NODE_W   = CHILD_W * 2;       // requesters per parent node
                    localparam int IN_CNT   = PAD_REQ >> gs;     // child nodes entering stage
                    localparam int NODE_CNT = PAD_REQ >> (gs+1); // parent nodes leaving stage

                    logic [IN_CNT-1:0]                   v_in;
                    logic [IN_CNT-1:0][DATA_WIDTH-1:0]   d_in;
                    logic [NUM_REQ-1:0]                  g_in;
                    logic [NUM_REQ-1:0]                  m_in;

                    logic [NODE_CNT-1:0]                 v_out;
                    logic [NODE_CNT-1:0][DATA_WIDTH-1:0] d_out;
                    logic [NUM_REQ-1:0]                  g_out;
                    logic [NUM_REQ-1:0]                  m_out;

                    // Stage 0 reads leaves; subsequent stages read the previous stage's
                    // scoped wires (avoids Verilator UNOPTFLAT false cycles on 2D arrays).
                    if (gs == 0) begin : gen_first
                        assign v_in = leaf_v;
                        assign d_in = leaf_d;
                        assign g_in = leaf_g;
                        assign m_in = leaf_m;
                    end else begin : gen_next
                        assign v_in = gen_stage[gs-1].v_out;
                        assign d_in = gen_stage[gs-1].d_out;
                        assign g_in = gen_stage[gs-1].g_out;
                        assign m_in = gen_stage[gs-1].m_out;
                    end

                    for (gn = 0; gn < NODE_CNT; gn = gn + 1) begin : gen_node
                        // Starting requester indices of the lower (L) and upper (H) halves.
                        localparam int LO_BASE = gn * NODE_W;
                        localparam int HI_BASE = LO_BASE + CHILD_W;

                        logic                  v_lo;
                        logic                  v_hi;
                        logic [DATA_WIDTH-1:0] d_lo;
                        logic [DATA_WIDTH-1:0] d_hi;

                        assign v_lo = v_in[2*gn];
                        assign v_hi = v_in[2*gn + 1];
                        assign d_lo = d_in[2*gn];
                        assign d_hi = d_in[2*gn + 1];

                        // Propagate subtree valid and pick winning data locally at this node.
                        // Using mutually exclusive ternary terms OR-ed together avoids
                        // chained ternaries and prevents X leakage from the unselected branch.
                        assign v_out[gn] = v_lo | v_hi;
                        assign d_out[gn] = ( v_lo ? d_lo : '0)
                                         | (~v_lo ? d_hi : '0);

                        // Lower half has higher priority, so its own grant/mask stay unchanged.
                        // Range guard & width clamp omit unused padding when NUM_REQ is not 2^k.
                        if (LO_BASE < NUM_REQ) begin : gen_lo
                            localparam int LO_W =
                                ((LO_BASE + CHILD_W) <= NUM_REQ) ? CHILD_W : (NUM_REQ - LO_BASE);
                            assign g_out[LO_BASE +: LO_W] = g_in[LO_BASE +: LO_W];
                            assign m_out[LO_BASE +: LO_W] = m_in[LO_BASE +: LO_W];
                        end

                        // Upper half loses whenever the lower half is valid (v_lo == 1):
                        // clear its grants and set all its next-mask bits to 1.
                        if (HI_BASE < NUM_REQ) begin : gen_hi
                            localparam int HI_W =
                                ((HI_BASE + CHILD_W) <= NUM_REQ) ? CHILD_W : (NUM_REQ - HI_BASE);
                            assign g_out[HI_BASE +: HI_W] =
                                {HI_W{~v_lo}} & g_in[HI_BASE +: HI_W];
                            assign m_out[HI_BASE +: HI_W] =
                                {HI_W{ v_lo}} | m_in[HI_BASE +: HI_W];
                        end
                    end
                end

                assign tree_any       = gen_stage[NUM_STAGES-1].v_out[0];
                assign tree_data      = gen_stage[NUM_STAGES-1].d_out[0];
                assign tree_gnt       = gen_stage[NUM_STAGES-1].g_out;
                assign tree_mask_next = gen_stage[NUM_STAGES-1].m_out;
            end
        end
    endgenerate

    ////////////////////////////////////////////////////////////////////////////////////
    // Root selection and priority mask update
    ////////////////////////////////////////////////////////////////////////////////////

    assign masked_any         = gen_tree[0].tree_any;
    assign masked_data        = gen_tree[0].tree_data;
    assign masked_gnt         = gen_tree[0].tree_gnt;
    assign masked_mask_next   = gen_tree[0].tree_mask_next;

    assign unmasked_any       = gen_tree[1].tree_any;
    assign unmasked_data      = gen_tree[1].tree_data;
    assign unmasked_gnt       = gen_tree[1].tree_gnt;
    assign unmasked_mask_next = gen_tree[1].tree_mask_next;

    // Prefer the masked tree winner; wrap around to the unmasked tree if none match.
    assign o_valid = ( masked_any ? masked_gnt   : '0)
                   | (~masked_any ? unmasked_gnt : '0);

    // Gate o_data to '0 when no input is valid (otherwise the tree outputs stale leaf data).
    assign o_data = ( masked_any                ? masked_data   : '0)
                  | (~masked_any & unmasked_any ? unmasked_data : '0);

    // Next priority starts strictly above the granted bit; wraps to '0 when MSB is granted.
    assign mask_next = ( masked_any ? masked_mask_next   : '0)
                     | (~masked_any ? unmasked_mask_next : '0);

    // Advance priority only when enabled and at least one input is valid (unmasked_any == |i_valid).
    assign update_en = i_en & unmasked_any;

    `DFFR(mask, mask_next, update_en, i_clk, i_rst_n)

endmodule

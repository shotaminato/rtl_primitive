`timescale 1ns/1ps

module fifo #(
    parameter WIDTH = 8,
    parameter DEPTH = 16
) (
    input  logic i_clk,
    input  logic i_rst_n,
    input  logic             i_wvalid,
    output logic             o_wready, // not full
    input  logic [WIDTH-1:0] i_wdata,

    output logic             o_rvalid, // not empty
    input  logic             i_rready,
    output logic [WIDTH-1:0] o_rdata
);

    localparam int PTR_WIDTH   = (DEPTH <= 1) ? 1 : $clog2(DEPTH);
    localparam int COUNT_WIDTH = $clog2(DEPTH) + 1;

    logic [WIDTH-1:0] mem [DEPTH];
    genvar gi;
    logic [PTR_WIDTH-1:0] wr_ptr;
    logic [PTR_WIDTH-1:0] rd_ptr;
    logic [PTR_WIDTH-1:0] wr_ptr_next;
    logic [PTR_WIDTH-1:0] rd_ptr_next;

    logic [COUNT_WIDTH-1:0] count;
    logic [COUNT_WIDTH-1:0] count_next;

    logic wr_en;
    logic rd_en;

    assign wr_en = i_wvalid & o_wready;
    assign rd_en = i_rready & o_rvalid;

    assign count_next =
        count + COUNT_WIDTH'(wr_en) - COUNT_WIDTH'(rd_en);
    `DFFR(count, count_next, 1'b1, i_clk, i_rst_n)

    assign wr_ptr_next =
        (wr_ptr == PTR_WIDTH'(DEPTH - 1)) ? '0 : wr_ptr + PTR_WIDTH'(1);
    `DFFR(wr_ptr, wr_ptr_next, wr_en, i_clk, i_rst_n)

    generate
        for (gi = 0; gi < DEPTH; gi = gi + 1) begin : gen_mem
            `DFFR(mem[gi], i_wdata, (wr_ptr == PTR_WIDTH'(gi)) & wr_en, i_clk, i_rst_n)
        end
    endgenerate

    assign o_rdata = mem[rd_ptr];
    assign o_rvalid = count > 0;
    assign o_wready = (count < COUNT_WIDTH'(DEPTH));

    assign rd_ptr_next =
        (rd_ptr == PTR_WIDTH'(DEPTH - 1)) ? '0 : rd_ptr + PTR_WIDTH'(1);
    `DFFR(rd_ptr, rd_ptr_next, rd_en, i_clk, i_rst_n)

endmodule

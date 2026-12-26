`ifndef LM_ICACHE_BARRIER_SV
`define LM_ICACHE_BARRIER_SV

// FENCE.I drains in ID, then uses the existing EX PC+4 redirect to discard
// prefetched instructions. Older EX data/PTW operations remain free to finish.
module lm_icache_barrier (
    input logic clk,
    input logic rst,
    input logic redirect,
    input logic id_fence,
    input logic id_issued,
    input logic stores_pending,
    input logic fetch_busy,
    input logic external_write_pending,
    input logic invalidate_done,
    output logic invalidate,
    output logic stop_new,
    output logic stall
);
    logic nn_done, nn_inflight;
    assign stop_new = id_fence || nn_inflight;
    assign stall = id_fence && !nn_done;
    assign invalidate = id_fence && !nn_done && !stores_pending &&
                        !fetch_busy && !external_write_pending && !redirect && !rst;
    always_ff @(posedge clk) begin
        if (rst || redirect) begin
            nn_done <= 1'b0;
            nn_inflight <= 1'b0;
        end else if (id_fence && id_issued) begin
            nn_done <= 1'b0;
            nn_inflight <= 1'b1;
        end else if (invalidate && invalidate_done) nn_done <= 1'b1;
    end
`ifndef SYNTHESIS
    barrier_before_dispatch: assert property (@(posedge clk) disable iff (rst)
        id_fence && id_issued |-> nn_done && !stores_pending);
    stop_until_redirect: assert property (@(posedge clk) disable iff (rst)
        nn_inflight && !redirect |=> nn_inflight);
`endif
endmodule
`endif

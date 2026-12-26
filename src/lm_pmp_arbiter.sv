`ifndef LM_PMP_ARBITER_SV
`define LM_PMP_ARBITER_SV
`include "lm_pmp_check.sv"
`ifdef LM_VIPT_FETCH_PIPELINE
`include "lm_pmp_parallel_check.sv"
`endif

// Two independent clients share one physical range comparator. Only the
// selected client's handshake captures a request. The owner is retained
// through result consumption, including any downstream bus wait.
module lm_pmp_arbiter #(
`ifdef LM_VIPT_FETCH_PIPELINE
    parameter bit PARALLEL = 1'b0,
`endif
    parameter bit PREFETCH_ENTRY = 1'b0
) (
    input logic clk, rst,
    input logic [15:0][7:0] pmp_cfg,
    input logic [15:0][31:0] pmp_addr,
    input logic [1:0] req_valid,
    output logic [1:0] req_ready,
    input logic [1:0][33:0] req_address,
    input logic [1:0][5:0] req_bytes,
    input logic [1:0][1:0] req_priv,
    input logic [1:0][2:0] req_access,
    output logic [1:0] busy,
    output logic [1:0] rsp_valid,
    input logic [1:0] rsp_ready,
    output logic rsp_allow, rsp_reachable32, rsp_match, rsp_partial,
`ifdef LM_VIPT_FETCH_PIPELINE
    output logic [1:0] rsp_exec,
`endif
    output logic [3:0] rsp_index,
    output logic [33:0] rsp_address,
    output logic [5:0] rsp_bytes,
    output logic [1:0] rsp_priv,
    output logic [2:0] rsp_access
);
    logic nn_owner, nn_next_owner;
    logic nn_ready, nn_busy, nn_valid;
    wire nn_selected = (&req_valid) ? nn_next_owner : req_valid[1];
    assign req_ready = nn_ready ? (nn_selected ? 2'b10 : 2'b01) : 2'b00;
    assign busy = nn_busy ? (nn_owner ? 2'b10 : 2'b01) : 2'b00;
    assign rsp_valid = nn_valid ? (nn_owner ? 2'b10 : 2'b01) : 2'b00;
    always_ff @(posedge clk) begin
        if (rst) begin
            nn_next_owner <= 1'b1;
        end else if ((|req_valid) && nn_ready) begin
            nn_owner <= nn_selected;
            nn_next_owner <= !nn_selected;
        end
    end
`ifdef LM_VIPT_FETCH_PIPELINE
    if (PARALLEL) begin : gen_parallel
        lm_pmp_parallel_check check_i (
            .clk(clk), .rst(rst), .pmp_cfg(pmp_cfg), .pmp_addr(pmp_addr),
            .req_valid(|req_valid), .req_ready(nn_ready),
            .req_address(req_address[nn_selected]), .req_bytes(req_bytes[nn_selected]),
            .req_priv(req_priv[nn_selected]), .req_access(req_access[nn_selected]),
            .busy(nn_busy), .rsp_valid(nn_valid), .rsp_ready(rsp_ready[nn_owner]),
            .rsp_exec(rsp_exec), .rsp_allow(rsp_allow), .rsp_reachable32(rsp_reachable32), .rsp_match(rsp_match),
            .rsp_partial(rsp_partial), .rsp_index(rsp_index), .rsp_address(rsp_address),
            .rsp_bytes(rsp_bytes), .rsp_priv(rsp_priv), .rsp_access(rsp_access)
        );
    end else begin : gen_serial
        assign rsp_exec = '0;
`endif
    lm_pmp_check #(.PREFETCH_ENTRY(PREFETCH_ENTRY)) check_i (
        .clk(clk), .rst(rst), .pmp_cfg(pmp_cfg), .pmp_addr(pmp_addr),
        .req_valid(|req_valid), .req_ready(nn_ready),
        .req_address(req_address[nn_selected]), .req_bytes(req_bytes[nn_selected]),
        .req_priv(req_priv[nn_selected]), .req_access(req_access[nn_selected]),
        .busy(nn_busy), .rsp_valid(nn_valid), .rsp_ready(rsp_ready[nn_owner]),
        .rsp_allow(rsp_allow), .rsp_reachable32(rsp_reachable32), .rsp_match(rsp_match),
        .rsp_partial(rsp_partial), .rsp_index(rsp_index), .rsp_address(rsp_address),
        .rsp_bytes(rsp_bytes), .rsp_priv(rsp_priv), .rsp_access(rsp_access)
    );
`ifdef LM_VIPT_FETCH_PIPELINE
    end
`endif
`ifndef SYNTHESIS
    single_owner: assert property (@(posedge clk) disable iff (rst)
        $onehot0(req_valid & req_ready) && $onehot0(busy) && $onehot0(rsp_valid));
    owner_held: assert property (@(posedge clk) disable iff (rst)
        nn_busy && !(nn_valid && rsp_ready[nn_owner]) |=> $stable(nn_owner));
`endif
endmodule
`endif

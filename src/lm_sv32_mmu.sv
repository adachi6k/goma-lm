`ifndef LM_SV32_MMU_SV
`define LM_SV32_MMU_SV
`include "lm_sv32_pkg.sv"
`include "lm_sv32_translate.sv"
`include "lm_sv32_ptw.sv"

// I/D translation owners, separate TLBs and one round-robin page walker.
// Client 0 is instruction fetch; client 1 is data. Effective privilege is
// supplied by the caller (including MPRV/debug policy). Flush cancels and
// drains both owners, then invalidates both TLBs in one handshake. The caller
// must consume cancelled/late-cancelled responses while awaiting that flush.
module lm_sv32_mmu #(parameter bit PIPE_FETCH = 0, PIPE_DATA = 0) (
`ifdef LM_VIPT_DATA_PIPELINE
    input logic data_lookup,
    input logic [19:0] data_vpn,
    output logic data_hit, data_level,
    output logic [21:0] data_ppn,
    output logic [7:0] data_flags,
`endif
`ifdef LM_VIPT_FETCH_PAGED
    input logic fetch_lookup,
    input logic [19:0] fetch_vpn,
    output logic fetch_hit, fetch_level,
    output logic [21:0] fetch_ppn,
    output logic [7:0] fetch_flags,
`endif
    input logic clk,
    input logic rst,
    input logic stop_new,
    input logic flush_valid,
    output logic flush_ready,
    input logic [1:0] cancel,
    input logic [1:0] req_valid,
    output logic [1:0] req_ready,
    input logic [1:0][31:0] req_va,
    input logic [31:0] satp,
    input logic [1:0][1:0] req_privilege,
    input logic [1:0][2:0] req_access,
    input logic sum,
    input logic mxr,
    output logic [1:0] busy,
    output logic [1:0] rsp_valid,
    input logic [1:0] rsp_ready,
    output logic [1:0][31:0] rsp_va,
    output logic [1:0][33:0] rsp_pa,
    output logic [1:0] rsp_page_fault,
    output logic [1:0] rsp_access_fault,
    output logic [1:0] rsp_cancelled,
    output logic walk_busy,
    output logic mem_req,
    output logic [33:0] mem_address,
    output logic [1:0] mem_privilege,
    output logic [2:0] mem_access,
    output logic [5:0] mem_bytes,
    input logic mem_ready,
    input logic mem_valid,
    input logic [31:0] mem_data,
    input logic mem_error
);
    logic [1:0] nn_walk_req, nn_walk_ready, nn_walk_cancel, nn_walk_valid, nn_walk_consume;
    logic [1:0][31:0] nn_walk_va;
    logic [1:0][21:0] nn_walk_root;
    logic [1:0][1:0] nn_walk_priv;
    logic [1:0][2:0] nn_walk_access;
    logic [1:0] nn_walk_sum, nn_walk_mxr, nn_flush_ready;
    logic nn_owner, nn_next_owner, nn_ready, nn_valid;
    logic nn_access_fault, nn_cancelled, nn_level;
    logic [31:0] nn_result_va;
    lm_sv32_pkg::pte_result_t nn_result;
    wire nn_selected = (&nn_walk_req) ? nn_next_owner : nn_walk_req[1];
    wire nn_flush = flush_valid && !(|busy) && !walk_busy;
    assign flush_ready = !(|busy) && !walk_busy && (&nn_flush_ready);
    assign nn_walk_ready = nn_ready ? (nn_selected ? 2'b10 : 2'b01) : 2'b00;
    assign nn_walk_valid = nn_valid ? (nn_owner ? 2'b10 : 2'b01) : 2'b00;

    always_ff @(posedge clk) begin
        if (rst) nn_next_owner <= 1'b1;
        else if ((|nn_walk_req) && nn_ready) begin
            nn_owner <= nn_selected;
            nn_next_owner <= !nn_selected;
        end
    end

    for (genvar i = 0; i < 2; i++) begin : gen_channel
`ifdef LM_VIPT_FETCH_PAGED
        logic stream_hit, stream_level;
        logic [21:0] stream_ppn;
        logic [7:0] stream_flags;
        if (i == 0) assign {fetch_hit, fetch_level, fetch_ppn, fetch_flags} =
                           {stream_hit, stream_level, stream_ppn, stream_flags};
`ifdef LM_VIPT_DATA_PIPELINE
        else assign {data_hit, data_level, data_ppn, data_flags} =
                    {stream_hit, stream_level, stream_ppn, stream_flags};
        wire stream_lookup = i == 0 ? fetch_lookup : data_lookup;
        wire [19:0] stream_vpn = i == 0 ? fetch_vpn : data_vpn;
`else
        wire stream_lookup = i == 0 && fetch_lookup;
        wire [19:0] stream_vpn = fetch_vpn;
`endif
`endif
        lm_sv32_translate #(.PIPE_FETCH(i == 0 ? PIPE_FETCH : PIPE_DATA)) channel (
`ifdef LM_VIPT_FETCH_PAGED
            .fetch_lookup(stream_lookup), .fetch_vpn(stream_vpn),
            .fetch_hit(stream_hit), .fetch_level(stream_level), .fetch_ppn(stream_ppn), .fetch_flags(stream_flags),
`endif
            .clk(clk), .rst(rst), .stop_new(stop_new || flush_valid),
            .cancel(cancel[i] || flush_valid),
            .flush_valid(nn_flush), .flush_ready(nn_flush_ready[i]),
            .req_valid(req_valid[i]), .req_ready(req_ready[i]),
            .req_va(req_va[i]), .req_satp(satp), .req_privilege(req_privilege[i]),
            .req_access(req_access[i]), .req_sum(sum), .req_mxr(mxr),
            .busy(busy[i]), .rsp_valid(rsp_valid[i]), .rsp_ready(rsp_ready[i]),
            .rsp_va(rsp_va[i]), .rsp_pa(rsp_pa[i]), .rsp_page_fault(rsp_page_fault[i]),
            .rsp_access_fault(rsp_access_fault[i]), .rsp_cancelled(rsp_cancelled[i]),
            .walk_req(nn_walk_req[i]), .walk_ready(nn_walk_ready[i]), .walk_cancel(nn_walk_cancel[i]),
            .walk_va(nn_walk_va[i]), .walk_root_ppn(nn_walk_root[i]),
            .walk_privilege(nn_walk_priv[i]), .walk_access(nn_walk_access[i]),
            .walk_sum(nn_walk_sum[i]), .walk_mxr(nn_walk_mxr[i]),
            .walk_valid(nn_walk_valid[i]), .walk_consume(nn_walk_consume[i]),
            .walk_access_fault(nn_access_fault), .walk_cancelled(nn_cancelled),
            .walk_level(nn_level), .walk_result(nn_result)
        );
    end

    lm_sv32_ptw walker (
        .clk(clk), .rst(rst), .cancel(walk_busy && nn_walk_cancel[nn_owner]),
        .req_valid(|nn_walk_req), .req_ready(nn_ready),
        .req_va(nn_walk_va[nn_selected]), .req_root_ppn(nn_walk_root[nn_selected]),
        .req_privilege(nn_walk_priv[nn_selected]), .req_access(nn_walk_access[nn_selected]),
        .req_sum(nn_walk_sum[nn_selected]), .req_mxr(nn_walk_mxr[nn_selected]),
        .busy(walk_busy), .mem_req(mem_req), .mem_address(mem_address),
        .mem_privilege(mem_privilege), .mem_access(mem_access), .mem_bytes(mem_bytes),
        .mem_ready(mem_ready), .mem_valid(mem_valid), .mem_data(mem_data), .mem_error(mem_error),
        .rsp_valid(nn_valid), .rsp_ready(nn_walk_consume[nn_owner]),
        .rsp_va(nn_result_va), .rsp_access_fault(nn_access_fault), .rsp_cancelled(nn_cancelled),
        .rsp_level(nn_level), .rsp_result(nn_result)
    );

`ifndef SYNTHESIS
    single_walker: assert property (@(posedge clk) disable iff (rst)
        $onehot0(nn_walk_req & nn_walk_ready) && $onehot0(nn_walk_valid));
    walker_owner_held: assert property (@(posedge clk) disable iff (rst)
        walk_busy && !(nn_valid && nn_walk_consume[nn_owner]) |=> $stable(nn_owner));
    walker_va_matches: assert property (@(posedge clk) disable iff (rst)
        nn_valid |-> nn_result_va == nn_walk_va[nn_owner]);
    flush_drained: assert property (@(posedge clk) disable iff (rst)
        flush_valid && flush_ready |-> !(|busy) && !walk_busy && !mem_req);
    flush_stops_new: assert property (@(posedge clk) disable iff (rst)
        flush_valid |-> req_ready == 0);
`endif
endmodule

`endif

`ifndef LM_SV32_TRANSLATE_SV
`define LM_SV32_TRANSLATE_SV
`include "lm_sv32_pkg.sv"
`include "lm_sv32_tlb.sv"

// One demand owner and one TLB. Context is captured before lookup or walk;
// the physical access and its PMP/PMA checks remain the caller's duty.
// A cancel drains any accepted lookup/walk, inhibits refill, and returns one
// cancelled response. A published response stays immutable: the caller must
// discard its own late-cancelled owner even if rsp_cancelled is still zero.
module lm_sv32_translate #(parameter bit PIPE_FETCH = 0) (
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
    input logic cancel,
    input logic flush_valid,
    output logic flush_ready,
    input logic req_valid,
    output logic req_ready,
    input logic [31:0] req_va,
    input logic [31:0] req_satp,
    input logic [1:0] req_privilege,
    input logic [2:0] req_access,
    input logic req_sum,
    input logic req_mxr,
    output logic busy,
    output logic rsp_valid,
    input logic rsp_ready,
    output logic [31:0] rsp_va,
    output logic [33:0] rsp_pa,
    output logic rsp_page_fault,
    output logic rsp_access_fault,
    output logic rsp_cancelled,
    output logic walk_req,
    input logic walk_ready,
    output logic walk_cancel,
    output logic [31:0] walk_va,
    output logic [21:0] walk_root_ppn,
    output logic [1:0] walk_privilege,
    output logic [2:0] walk_access,
    output logic walk_sum,
    output logic walk_mxr,
    input logic walk_valid,
    output logic walk_consume,
    input logic walk_access_fault,
    input logic walk_cancelled,
    input logic walk_level,
    input lm_sv32_pkg::pte_result_t walk_result
);
    typedef enum logic [2:0] {
        Idle, LookupRequest, LookupWait, WalkRequest, WalkWait, Fill, Complete
    } state_e;
    state_e nn_state;
    logic nn_cancelled;
    logic [31:0] nn_va;
    logic [21:0] nn_root_ppn;
    logic [1:0] nn_privilege;
    logic [2:0] nn_access;
    logic nn_sum, nn_mxr, nn_fill_level;
    lm_sv32_pkg::pte_result_t nn_fill_result, nn_tlb_result;
    logic nn_tlb_ready, nn_tlb_valid, nn_tlb_hit, nn_fill_ready, nn_flush_ready;

    assign busy = nn_state != Idle;
    assign req_ready = nn_state == Idle && !stop_new && !flush_valid && !cancel && !rst;
    assign rsp_valid = nn_state == Complete && !rst;
    assign rsp_va = nn_va;
    assign flush_ready = nn_state == Idle && nn_flush_ready;
    assign walk_req = nn_state == WalkRequest && !rst;
    assign walk_cancel = nn_cancelled || cancel;
    assign walk_consume = nn_state == WalkWait;
    assign walk_va = nn_va;
    assign walk_root_ppn = nn_root_ppn;
    assign walk_privilege = nn_privilege;
    assign walk_access = nn_access;
    assign walk_sum = nn_sum;
    assign walk_mxr = nn_mxr;

    lm_sv32_tlb #(.PIPE_FETCH(PIPE_FETCH)) tlb (
`ifdef LM_VIPT_FETCH_PAGED
        // Only the registered slow owner selects its captured VPN. The
        // current ID redirect never feeds the next IF associative lookup.
        .fetch_lookup, .fetch_available(nn_state == Idle),
        .fetch_vpn(nn_state == Idle ? fetch_vpn : nn_va[31:12]),
        .fetch_hit, .fetch_level, .fetch_ppn, .fetch_flags,
`endif
        .clk(clk), .rst(rst),
        .flush_valid(flush_valid && nn_state == Idle), .flush_ready(nn_flush_ready),
        .fill_valid(nn_state == Fill && !nn_cancelled && !cancel), .fill_ready(nn_fill_ready),
        .fill_va(nn_va), .fill_ppn(nn_fill_result.ppn), .fill_flags(nn_fill_result.flags),
        .fill_level(nn_fill_level),
        .req_valid(nn_state == LookupRequest), .req_ready(nn_tlb_ready),
        .req_va(nn_va), .req_privilege(nn_privilege), .req_access(nn_access),
        .req_sum(nn_sum), .req_mxr(nn_mxr), .busy(),
        .rsp_valid(nn_tlb_valid), .rsp_ready(nn_state == LookupWait),
        .rsp_hit(nn_tlb_hit), .rsp_result(nn_tlb_result)
    );

    always_ff @(posedge clk) begin
        if (rst) begin
            nn_state <= Idle;
            nn_cancelled <= 1'b0;
        end else begin
            if (nn_state != Idle && nn_state != Complete && cancel) nn_cancelled <= 1'b1;
            case (nn_state)
                Idle: if (req_valid && req_ready) begin
                    nn_va <= req_va;
                    nn_root_ppn <= req_satp[21:0];
                    nn_privilege <= req_privilege;
                    nn_access <= req_access;
                    nn_sum <= req_sum;
                    nn_mxr <= req_mxr;
                    nn_cancelled <= 1'b0;
                    rsp_pa <= {2'b00, req_va};
                    rsp_page_fault <= 1'b0;
                    rsp_access_fault <= 1'b0;
                    rsp_cancelled <= 1'b0;
                    nn_state <= (!req_satp[31] || req_privilege == 2'b11) ? Complete : LookupRequest;
                end
                LookupRequest: if (nn_tlb_ready) nn_state <= LookupWait;
                LookupWait: if (nn_tlb_valid) begin
                    if (nn_cancelled || cancel) begin
                        rsp_cancelled <= 1'b1;
                        nn_state <= Complete;
                    end else if (nn_tlb_hit) begin
                        rsp_pa <= nn_tlb_result.address;
                        rsp_page_fault <= nn_tlb_result.kind != lm_sv32_pkg::PteLeaf;
                        nn_state <= Complete;
                    end else nn_state <= WalkRequest;
                end
                WalkRequest: if (walk_ready) nn_state <= WalkWait;
                WalkWait: if (walk_valid) begin
                    if (nn_cancelled || cancel || walk_cancelled) begin
                        rsp_cancelled <= 1'b1;
                        nn_state <= Complete;
                    end else begin
                        rsp_pa <= walk_result.address;
                        rsp_access_fault <= walk_access_fault;
                        rsp_page_fault <= !walk_access_fault && walk_result.kind != lm_sv32_pkg::PteLeaf;
                        if (!walk_access_fault && walk_result.kind == lm_sv32_pkg::PteLeaf) begin
                            nn_fill_result <= walk_result;
                            nn_fill_level <= walk_level;
                            nn_state <= Fill;
                        end else nn_state <= Complete;
                    end
                end
                Fill: begin
                    if (nn_cancelled || cancel) begin
                        rsp_cancelled <= 1'b1;
                        nn_state <= Complete;
                    end else if (nn_fill_ready) nn_state <= Complete;
                end
                Complete: if (rsp_ready) nn_state <= Idle;
                default: nn_state <= Idle;
            endcase
        end
    end

`ifndef SYNTHESIS
    response_stable: assert property (@(posedge clk) disable iff (rst)
        rsp_valid && !rsp_ready |=> rsp_valid &&
        $stable({rsp_va, rsp_pa, rsp_page_fault, rsp_access_fault, rsp_cancelled}));
    walk_offer_stable: assert property (@(posedge clk) disable iff (rst)
        walk_req && !walk_ready |=> walk_req &&
        $stable({walk_va, walk_root_ppn, walk_privilege, walk_access, walk_sum, walk_mxr}));
    walk_has_owner: assert property (@(posedge clk) disable iff (rst)
        walk_valid |-> nn_state == WalkWait);
    exclusive_fault: assert property (@(posedge clk) disable iff (rst)
        rsp_valid |-> !(rsp_page_fault && rsp_access_fault));
    legal_context: assert property (@(posedge clk) disable iff (rst)
        req_valid && req_ready |-> req_privilege != 2'b10 &&
        req_access inside {3'b001, 3'b010, 3'b011, 3'b100});
`endif
endmodule

`endif

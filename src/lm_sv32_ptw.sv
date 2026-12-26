`ifndef LM_SV32_PTW_SV
`define LM_SV32_PTW_SV
`include "lm_sv32_pkg.sv"

// One owned Sv32 walk, one outstanding physical PTE read. The read service
// must enforce PA reachability, PMP(S/read/4 bytes), and main-memory PMA before
// issuing a bus read; denial and bus errors both return mem_error. No demand
// access is issued here and final-PA protection remains the caller's duty.
//
// cancel suppresses an unpublished result. An offered read stays asserted
// through acceptance and its response is always drained. Once rsp_valid is
// published the payload is immutable; the caller discards late-cancelled
// owners and prevents their TLB fill. Reset is shared with the read service.
module lm_sv32_ptw (
    input logic clk,
    input logic rst,
    input logic cancel,
    input logic req_valid,
    output logic req_ready,
    input logic [31:0] req_va,
    input logic [21:0] req_root_ppn,
    input logic [1:0] req_privilege,
    input logic [2:0] req_access,
    input logic req_sum,
    input logic req_mxr,
    output logic busy,
    output logic mem_req,
    output logic [33:0] mem_address,
    output logic [1:0] mem_privilege,
    output logic [2:0] mem_access,
    output logic [5:0] mem_bytes,
    input logic mem_ready,
    input logic mem_valid,
    input logic [31:0] mem_data,
    input logic mem_error,
    output logic rsp_valid,
    input logic rsp_ready,
    output logic [31:0] rsp_va,
    output logic rsp_access_fault,
    output logic rsp_cancelled,
    output logic rsp_level,
    output lm_sv32_pkg::pte_result_t rsp_result
);
    typedef enum logic [2:0] {Idle, Address, Request, Wait, Evaluate, Resolve, Complete} state_e;
    state_e nn_state;
    logic [31:0] nn_va, nn_pte;
    logic [21:0] nn_table_ppn;
    logic [1:0] nn_privilege;
    logic [2:0] nn_access;
    logic nn_sum, nn_mxr, nn_level, nn_global, nn_cancelled;
    lm_sv32_pkg::pte_result_t nn_evaluated;

    assign req_ready = nn_state == Idle && !cancel && !rst;
    assign busy = nn_state != Idle;
    assign mem_req = nn_state == Request && !rst;
    assign mem_privilege = 2'b01;
    assign mem_access = 3'b001;
    assign mem_bytes = 6'd4;
    assign rsp_valid = nn_state == Complete && !rst;
    assign rsp_va = nn_va;

    always_ff @(posedge clk) begin
        if (rst) begin
            nn_state <= Idle;
        end else begin
            if (nn_state != Idle && nn_state != Complete && cancel) nn_cancelled <= 1'b1;
            case (nn_state)
                Idle: if (req_valid && req_ready) begin
                    nn_va <= req_va;
                    nn_table_ppn <= req_root_ppn;
                    nn_privilege <= req_privilege;
                    nn_access <= req_access;
                    nn_sum <= req_sum;
                    nn_mxr <= req_mxr;
                    nn_level <= 1'b1;
                    nn_global <= 1'b0;
                    nn_cancelled <= 1'b0;
                    rsp_access_fault <= 1'b0;
                    rsp_cancelled <= 1'b0;
                    rsp_level <= 1'b0;
                    rsp_result <= '0;
                    nn_state <= Address;
                end
                Address: begin
                    if (nn_cancelled || cancel) begin
                        rsp_cancelled <= 1'b1;
                        nn_state <= Complete;
                    end else begin
                        // A PTE index lies wholly within its 4 KiB table.
                        mem_address <= {nn_table_ppn, (nn_level ? nn_va[31:22] : nn_va[21:12]), 2'b00};
                        nn_state <= Request;
                    end
                end
                Request: if (mem_ready) nn_state <= Wait;
                Wait: if (mem_valid) begin
                    if (nn_cancelled || cancel) begin
                        rsp_cancelled <= 1'b1;
                        nn_state <= Complete;
                    end else if (mem_error) begin
                        rsp_access_fault <= 1'b1;
                        nn_state <= Complete;
                    end else begin
                        nn_pte <= mem_data;
                        nn_state <= Evaluate;
                    end
                end
                Evaluate: begin
                    if (nn_cancelled || cancel) begin
                        rsp_cancelled <= 1'b1;
                        nn_state <= Complete;
                    end else begin
                        nn_evaluated <= lm_sv32_pkg::evaluate_pte(nn_va, nn_pte, nn_level,
                            nn_privilege, nn_access, nn_sum, nn_mxr, nn_global);
                        nn_state <= Resolve;
                    end
                end
                Resolve: begin
                    if (nn_cancelled || cancel) begin
                        rsp_cancelled <= 1'b1;
                        nn_state <= Complete;
                    end else if (nn_evaluated.kind == lm_sv32_pkg::PtePointer) begin
                        nn_table_ppn <= nn_evaluated.ppn;
                        nn_level <= 1'b0;
                        nn_global <= nn_evaluated.flags[5];
                        nn_state <= Address;
                    end else begin
                        rsp_result <= nn_evaluated;
                        rsp_level <= nn_level;
                        nn_state <= Complete;
                    end
                end
                Complete: if (rsp_ready) nn_state <= Idle;
                default: nn_state <= Idle;
            endcase
        end
    end

`ifndef SYNTHESIS
    request_shape: assert property (@(posedge clk) disable iff (rst)
        req_valid && req_ready |-> (req_privilege == 2'b00 || req_privilege == 2'b01) &&
            (req_access == 3'b001 || req_access == 3'b010 || req_access == 3'b011 || req_access == 3'b100));
    read_stable: assert property (@(posedge clk) disable iff (rst)
        mem_req && !mem_ready |=> mem_req && $stable(mem_address));
    read_response_owner: assert property (@(posedge clk) disable iff (rst)
        mem_valid |-> nn_state == Wait);
    result_stable: assert property (@(posedge clk) disable iff (rst)
        rsp_valid && !rsp_ready |=> rsp_valid && $stable({rsp_va, rsp_access_fault,
            rsp_cancelled, rsp_level, rsp_result}));
    response_kind: assert property (@(posedge clk) disable iff (rst)
        rsp_valid |-> rsp_result.kind != lm_sv32_pkg::PtePointer &&
            !(rsp_access_fault && rsp_cancelled));
`endif
endmodule

`endif

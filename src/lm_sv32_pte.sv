`ifndef LM_SV32_PTE_SV
`define LM_SV32_PTE_SV
`include "lm_sv32_pkg.sv"

// Owned PTE evaluation. Inputs are captured only on req_valid && req_ready;
// the registered result persists until consumption. Reset drops the owner.
module lm_sv32_pte (
    input logic clk,
    input logic rst,
    input logic req_valid,
    output logic req_ready,
    input logic [31:0] req_va,
    input logic [31:0] req_pte,
    input logic req_level,
    input logic [1:0] req_privilege,
    input logic [2:0] req_access,
    input logic req_sum,
    input logic req_mxr,
    input logic req_global,
    output logic rsp_valid,
    input logic rsp_ready,
    output lm_sv32_pkg::pte_result_t rsp_result
);
    typedef enum logic [1:0] {Idle, Evaluate, Complete} state_e;
    state_e nn_state;
    logic [31:0] nn_va, nn_pte;
    logic nn_level, nn_sum, nn_mxr, nn_global;
    logic [1:0] nn_privilege;
    logic [2:0] nn_access;

    assign req_ready = nn_state == Idle && !rst;
    assign rsp_valid = nn_state == Complete && !rst;

    always_ff @(posedge clk) begin
        if (rst) begin
            nn_state <= Idle;
        end else begin
            case (nn_state)
                Idle: if (req_valid) begin
                    nn_va <= req_va;
                    nn_pte <= req_pte;
                    nn_level <= req_level;
                    nn_privilege <= req_privilege;
                    nn_access <= req_access;
                    nn_sum <= req_sum;
                    nn_mxr <= req_mxr;
                    nn_global <= req_global;
                    nn_state <= Evaluate;
                end
                Evaluate: begin
                    rsp_result <= lm_sv32_pkg::evaluate_pte(nn_va, nn_pte, nn_level,
                        nn_privilege, nn_access, nn_sum, nn_mxr, nn_global);
                    nn_state <= Complete;
                end
                Complete: if (rsp_ready) nn_state <= Idle;
                default: nn_state <= Idle;
            endcase
        end
    end

`ifndef SYNTHESIS
    response_stable: assert property (@(posedge clk) disable iff (rst)
        rsp_valid && !rsp_ready |=> rsp_valid && $stable(rsp_result));
    owned_context: assert property (@(posedge clk) disable iff (rst)
        nn_state == Evaluate |-> !req_ready && !rsp_valid);
`endif
endmodule

`endif

`ifndef LM_CBO_SV
`define LM_CBO_SV
`include "lm_region_pkg.sv"

// Physical completion of a Zicbom operation. The caller owns instruction
// legality, translation (A checked, D ignored), whole-block PMP and older-work
// drain. No memory read/write is generated, including for uncached I/O.
// A nonuniform/undefined PMA block faults before touching cache metadata.
module lm_cbo #(
    parameter bit ENABLE_CACHE = 1'b1,
    parameter lm_region_pkg::region_map_t REGIONS = '0
) (
    input logic clk, rst,
    input logic req_valid,
    output logic req_ready,
    input logic [31:0] req_address,
    input logic req_invalidate,
    output logic busy,
    output logic rsp_valid, rsp_fault,
    input logic rsp_consume,
    output logic cache_req,
    input logic cache_ready,
    output logic [31:0] cache_address,
    output logic cache_invalidate,
    input logic cache_done,
    output logic cache_consume
);
    typedef enum logic [2:0] {Idle, CheckPma, Request, Response, Complete} state_e;
    state_e nn_state;
    logic [31:0] nn_address;
    logic nn_invalidate, nn_fault;
    logic [4:0] nn_byte;
    lm_region_pkg::request_attr_t nn_attr, nn_first_attr;
    assign nn_attr = lm_region_pkg::decode({nn_address[31:5], nn_byte}, REGIONS);
    wire nn_allowed = nn_attr.pma.kind != lm_region_pkg::MEM_UNKNOWN && nn_attr.pma.readable &&
        (nn_byte == 0 || (nn_attr.pma == nn_first_attr.pma && nn_attr.route == nn_first_attr.route));
    assign req_ready = nn_state == Idle && !rst;
    assign busy = nn_state != Idle;
    assign rsp_valid = nn_state == Complete && !rst;
    assign rsp_fault = rsp_valid && nn_fault;
    assign cache_req = nn_state == Request && !rst;
    assign cache_address = {nn_address[31:5], 5'b0};
    assign cache_invalidate = nn_invalidate;
    assign cache_consume = nn_state == Response && cache_done && !rst;
    always_ff @(posedge clk) begin
        if (rst) begin
            nn_state <= Idle;
            nn_fault <= 1'b0;
            nn_byte <= '0;
        end else begin
            case (nn_state)
                Idle: if (req_valid) begin
                    nn_address <= req_address;
                    nn_invalidate <= req_invalidate;
                    nn_fault <= 1'b0;
                    nn_byte <= '0;
                    nn_state <= CheckPma;
                end
                CheckPma: begin
                    if (nn_byte == 0) nn_first_attr <= nn_attr;
                    if (!nn_allowed) begin
                        nn_fault <= 1'b1;
                        nn_state <= Complete;
                    end else if (&nn_byte) begin
                        nn_state <= ENABLE_CACHE ? Request : Complete;
                    end else nn_byte <= nn_byte + 1'b1;
                end
                Request: if (cache_ready) nn_state <= Response;
                Response: if (cache_done) nn_state <= Complete;
                Complete: if (rsp_consume) nn_state <= Idle;
                default: nn_state <= Idle;
            endcase
        end
    end
`ifndef SYNTHESIS
    stable_operation: assert property (@(posedge clk) disable iff (rst)
        busy && !(rsp_valid && rsp_consume) |=> $stable({nn_address, nn_invalidate}));
    held_cache_request: assert property (@(posedge clk) disable iff (rst)
        cache_req && !cache_ready |=> cache_req && $stable({cache_address, cache_invalidate}));
    held_completion: assert property (@(posedge clk) disable iff (rst)
        rsp_valid && !rsp_consume |=> rsp_valid && $stable(rsp_fault));
    fault_excludes_maintenance: assert property (@(posedge clk) disable iff (rst)
        nn_fault |-> !cache_req && !cache_consume);
    no_early_completion: assert property (@(posedge clk) disable iff (rst)
        nn_state == Request || nn_state == Response |-> !rsp_valid);
`endif
endmodule
`endif

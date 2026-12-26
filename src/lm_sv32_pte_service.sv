`ifndef LM_SV32_PTE_SERVICE_SV
`define LM_SV32_PTE_SERVICE_SV
`include "lm_region_pkg.sv"

// Physical service for the page walker's implicit S/read/4-byte accesses.
// Admission waits for older stores to drain. The owner retains PA34 through
// PMP and PMA validation; only an admitted bus request narrows to PA32.
// PMP permission is copied and its shared comparator released before any
// bus wait. Cancellation belongs to the walker; every accepted service read
// completes exactly once, including denials and responses after cancellation.
module lm_sv32_pte_service #(
    parameter lm_region_pkg::region_map_t REGIONS = '0
) (
    input logic clk,
    input logic rst,
    input logic older_drained,
    input logic req_valid,
    output logic req_ready,
    input logic [33:0] req_address,
    output logic busy,
    output logic rsp_valid,
    output logic [31:0] rsp_data,
    output logic rsp_error,
    output logic check_req,
    input logic check_ready,
    output logic [33:0] check_address,
    input logic check_valid,
    input logic check_allow,
    input logic check_reachable,
    input logic [33:0] check_result_address,
    output logic check_consume,
    output logic bus_req,
    output logic [31:0] bus_address,
    output lm_region_pkg::request_attr_t bus_region,
    input logic bus_ready,
    input logic bus_valid,
    input logic [31:0] bus_data,
    input logic bus_error
);
    typedef enum logic [2:0] {Idle, CheckRequest, CheckWait, Request, Wait, Complete} state_e;
    state_e nn_state;
    logic [33:0] nn_address;
    logic nn_pma_allow, nn_admitted;

    function automatic logic pte_pma_allowed(input logic [33:0] address);
        logic allowed;
        lm_region_pkg::request_attr_t attr;
        allowed = address[33:32] == 0 && address[1:0] == 0;
        // An aligned PTE word cannot wrap PA32. Check all bytes so that even
        // a sub-word/non-contiguous region override cannot admit a partial PTE.
        for (int i = 0; i < 4; i++) begin
            attr = lm_region_pkg::decode({address[31:2], 2'(i)}, REGIONS);
            allowed &= attr.pma.kind == lm_region_pkg::MEM_MAIN &&
                       attr.pma.readable && attr.pma.read_idempotent;
        end
        return allowed;
    endfunction

    assign busy = nn_state != Idle;
    assign req_ready = nn_state == Idle && older_drained && !rst;
    assign rsp_valid = nn_state == Complete && !rst;
    assign check_req = nn_state == CheckRequest && !rst;
    assign check_address = nn_address;
    assign check_consume = nn_state == CheckWait && check_valid;
    assign bus_req = nn_state == Request && !rst;
    assign bus_address = nn_address[31:0];
    assign bus_region = lm_region_pkg::decode(nn_address[31:0], REGIONS);

    always_ff @(posedge clk) begin
        if (rst) begin
            nn_state <= Idle;
            nn_admitted <= 1'b0;
        end else begin
            case (nn_state)
                Idle: if (req_valid && req_ready) begin
                    nn_address <= req_address;
                    nn_pma_allow <= pte_pma_allowed(req_address);
                    nn_admitted <= 1'b0;
                    rsp_data <= '0;
                    rsp_error <= 1'b0;
                    nn_state <= CheckRequest;
                end
                CheckRequest: if (check_ready) nn_state <= CheckWait;
                CheckWait: if (check_valid) begin
                    nn_admitted <= check_allow && check_reachable && nn_pma_allow;
                    if (check_allow && check_reachable && nn_pma_allow) nn_state <= Request;
                    else begin
                        rsp_error <= 1'b1;
                        nn_state <= Complete;
                    end
                end
                Request: if (bus_ready) nn_state <= Wait;
                Wait: if (bus_valid) begin
                    rsp_data <= bus_data;
                    rsp_error <= bus_error;
                    nn_state <= Complete;
                end
                Complete: nn_state <= Idle;
                default: nn_state <= Idle;
            endcase
        end
    end

`ifndef SYNTHESIS
    checker_address_owned: assert property (@(posedge clk) disable iff (rst)
        check_valid |-> nn_state == CheckWait && check_result_address == nn_address);
    checker_offer_stable: assert property (@(posedge clk) disable iff (rst)
        check_req && !check_ready |=> check_req && $stable(check_address));
    physical_permission_before_bus: assert property (@(posedge clk) disable iff (rst)
        bus_req |-> nn_admitted && nn_address[33:32] == 0 && nn_address[1:0] == 0);
    request_stable: assert property (@(posedge clk) disable iff (rst)
        bus_req && !bus_ready |=> bus_req && $stable({bus_address, bus_region}));
    bus_reply_owned: assert property (@(posedge clk) disable iff (rst)
        bus_valid |-> nn_state == Wait);
    drain_before_accept: assert property (@(posedge clk) disable iff (rst)
        req_valid && req_ready |-> older_drained);
`endif
endmodule

`endif

`ifndef LM_PMP_FETCH_GATE_SV
`define LM_PMP_FETCH_GATE_SV
`include "lm_region_pkg.sv"
`include "lm_pmp_check.sv"

// One fetch owner from IFU acceptance through its response. A redirect may
// cancel work before the bus request is offered; an offered request remains
// stable until grant and drains its response. IFU owns generation rejection.
module lm_pmp_fetch_gate #(
    parameter lm_region_pkg::region_map_t REGIONS = '0,
    parameter bit EXTERNAL_CHECKER = 1'b0,
    // Sv32 hands off an already-owned translation; Bare may accept a fresh
    // generation on the cancellation edge and therefore keeps the default.
    parameter bit CANCEL_ON_ACCEPT = 1'b0
) (
    input logic clk,
    input logic rst,
    input logic [15:0][7:0] pmp_cfg,
    input logic [15:0][31:0] pmp_addr,
    input logic stop_new,
    input logic cancel,
    input logic [33:0] if_addr,
    input logic [1:0] if_priv,
    input logic if_req,
    output logic if_ready,
    output logic [31:0] if_rdata,
    output logic if_rvalid,
    output logic if_error,
    output logic busy,
    output logic bus_req,
    output logic [31:0] bus_addr,
    output logic [1:0] bus_priv,
    input logic bus_ready,
    input logic [31:0] bus_rdata,
    input logic bus_rvalid,
    input logic bus_error,
    output logic check_req,
    input logic check_ready, check_busy, check_valid, check_allow, check_reachable,
    input logic [33:0] check_address,
    output logic check_consume
);
    typedef enum logic [2:0] {Idle, Check, Request, Response, LocalResponse} state_e;
    state_e nn_state;
    logic nn_cancelled, nn_local_error, nn_pma_allowed;
    logic nn_check_ready, nn_check_valid, nn_check_allow, nn_check_reachable, nn_check_busy;
    logic [33:0] nn_check_address;
    logic [1:0] nn_owned_priv;
    wire nn_check_start = if_req && nn_state == Idle && !stop_new;
    wire nn_check_consume = nn_state == LocalResponse ||
                            (nn_state == Response && bus_rvalid);

    assign check_req = nn_check_start;
    // A slow instruction-bus response must not hold the shared comparator:
    // data permission may be required to release that response's producer.
    assign check_consume = EXTERNAL_CHECKER ? nn_state == Check && check_valid : nn_check_consume;
    if (EXTERNAL_CHECKER) begin : gen_external_check
        logic nn_saved_valid, nn_saved_allow, nn_saved_reachable;
        logic [33:0] nn_owned_address;
        assign nn_check_ready = check_ready;
        assign nn_check_busy = check_busy;
        assign nn_check_valid = nn_state == Check ? check_valid : nn_saved_valid;
        assign nn_check_allow = nn_state == Check ? check_allow : nn_saved_allow;
        assign nn_check_reachable = nn_state == Check ? check_reachable : nn_saved_reachable;
        // Capture the request at the same edge as the checker. This owner
        // survives comparator reuse; the bus/PMA address needs no live/saved mux.
        assign nn_check_address = nn_owned_address;
        always_ff @(posedge clk) begin
            if (if_req && if_ready) nn_owned_address <= if_addr;
        end
`ifndef SYNTHESIS
        result_address_matches_owner: assert property (@(posedge clk) disable iff (rst)
            nn_state == Check && check_valid |-> check_address == nn_owned_address);
`endif
        always_ff @(posedge clk) begin
            if (rst) nn_saved_valid <= 1'b0;
            else if (nn_state == Check && check_valid) begin
                nn_saved_valid <= 1'b1;
                nn_saved_allow <= check_allow;
                nn_saved_reachable <= check_reachable;
            end else if (nn_check_consume) nn_saved_valid <= 1'b0;
        end
    end else begin : gen_private_check
        lm_pmp_check check_i (
        .clk(clk),
        .rst(rst),
        .pmp_cfg(pmp_cfg),
        .pmp_addr(pmp_addr),
        .req_valid(nn_check_start),
        .req_ready(nn_check_ready),
        .req_address(if_addr),
        .req_bytes(6'd4),
        .req_priv(if_priv),
        .req_access(3'b100),
        .busy(nn_check_busy),
        .rsp_valid(nn_check_valid),
        .rsp_ready(nn_check_consume),
        .rsp_allow(nn_check_allow),
        .rsp_reachable32(nn_check_reachable),
        .rsp_match(),
        .rsp_index(),
        .rsp_partial(),
        .rsp_address(nn_check_address),
        .rsp_bytes(),
        .rsp_priv(),
        .rsp_access()
        );
    end
    assign if_ready = nn_state == Idle && nn_check_ready && !stop_new && !rst;
    assign busy = nn_state != Idle || nn_check_busy;
    assign bus_req = nn_state == Request && !rst;
    assign bus_addr = nn_check_address[31:0];
    assign bus_priv = nn_owned_priv;
    assign if_rvalid = !rst && (nn_state == LocalResponse ||
                               (nn_state == Response && bus_rvalid));
    assign if_rdata = nn_state == LocalResponse ? 32'h00000013 : bus_rdata;
    assign if_error = if_rvalid && (nn_state == LocalResponse ? nn_local_error : bus_error);

    always_ff @(posedge clk) begin
        if (rst) begin
            nn_state <= Idle;
            nn_cancelled <= 1'b0;
            nn_local_error <= 1'b0;
        end else begin
            if (nn_state != Idle && cancel) nn_cancelled <= 1'b1;
            case (nn_state)
                Idle: if (if_req && if_ready) begin
                    nn_state <= Check;
                    nn_owned_priv <= if_priv;
                    // The Sv32 adapter can acquire this internal gate on the
                    // same edge as a redirect. Retain that pulse until the
                    // checker drains, so no cancelled owner reaches the bus.
                    nn_cancelled <= CANCEL_ON_ACCEPT && cancel;
                    nn_local_error <= 1'b0;
                end
                Check: begin
                    // The checker holds the PA; PMA decode never follows a
                    // changing IFU redirect address during this transaction.
                    nn_pma_allowed <= lm_region_pkg::physical_span_allowed(
                        nn_check_address, 6'd4, 1'b0, 1'b0, 1'b1, REGIONS);
                    if (nn_check_valid) begin
                        if (nn_cancelled || cancel) begin
                            nn_local_error <= 1'b0;
                            nn_state <= LocalResponse;
                        end else if (!nn_check_allow || !nn_check_reachable || !nn_pma_allowed) begin
                            nn_local_error <= 1'b1;
                            nn_state <= LocalResponse;
                        end else begin
                            nn_state <= Request;
                        end
                    end
                end
                Request: if (bus_ready) nn_state <= Response;
                Response: if (bus_rvalid) nn_state <= Idle;
                LocalResponse: nn_state <= Idle;
                default: nn_state <= Idle;
            endcase
        end
    end

`ifndef SYNTHESIS
    request_stable: assert property (@(posedge clk) disable iff (rst)
        bus_req && !bus_ready |=> bus_req && $stable(bus_addr));
    allowed_before_issue: assert property (@(posedge clk) disable iff (rst)
        bus_req |-> nn_check_valid && nn_check_allow && nn_check_reachable && nn_pma_allowed);
    response_has_owner: assert property (@(posedge clk) disable iff (rst)
        bus_rvalid |-> nn_state == Response);
    result_has_owner: assert property (@(posedge clk) disable iff (rst)
        if_rvalid |-> busy && nn_check_valid);
`endif
endmodule
`endif

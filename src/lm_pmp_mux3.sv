`ifndef LM_PMP_MUX3_SV
`define LM_PMP_MUX3_SV
// Three accepted owners share a checker through one registered packet.
// Request sources may change after acceptance; response ownership survives
// both checker backpressure and the original client's consume delay.
module lm_pmp_mux3 (
    input logic clk, rst,
    input logic [2:0] req_valid,
    output logic [2:0] req_ready,
    input logic [2:0][33:0] req_address,
    input logic [2:0][5:0] req_bytes,
    input logic [2:0][1:0] req_privilege,
    input logic [2:0][2:0] req_access,
    output logic [2:0] busy, rsp_valid,
    input logic [2:0] rsp_ready,
    output logic check_req,
    input logic check_ready,
    output logic [33:0] check_address,
    output logic [5:0] check_bytes,
    output logic [1:0] check_privilege,
    output logic [2:0] check_access,
    input logic check_valid,
    output logic check_consume
);
    logic nn_owned, nn_pending;
    logic [1:0] nn_owner, nn_next, nn_selected;
    always_comb begin
        case (nn_next)
            0: nn_selected = req_valid[0] ? 0 : req_valid[1] ? 1 : 2;
            1: nn_selected = req_valid[1] ? 1 : req_valid[2] ? 2 : 0;
            default: nn_selected = req_valid[2] ? 2 : req_valid[0] ? 0 : 1;
        endcase
    end
    assign req_ready = !nn_owned && !rst ? (3'b001 << nn_selected) : '0;
    assign check_req = nn_owned && nn_pending && !rst;
    assign check_consume = nn_owned && !nn_pending && rsp_ready[nn_owner];
    assign busy = nn_owned ? (3'b001 << nn_owner) : '0;
    assign rsp_valid = nn_owned && !nn_pending && check_valid ? (3'b001 << nn_owner) : '0;
    always_ff @(posedge clk) begin
        if (rst) begin
            nn_owned <= 1'b0;
            nn_pending <= 1'b0;
            nn_next <= 0;
        end else begin
            if (|(req_valid & req_ready)) begin
                nn_owned <= 1'b1;
                nn_pending <= 1'b1;
                nn_owner <= nn_selected;
                nn_next <= nn_selected == 2 ? 0 : nn_selected + 1'b1;
                check_address <= req_address[nn_selected];
                check_bytes <= req_bytes[nn_selected];
                check_privilege <= req_privilege[nn_selected];
                check_access <= req_access[nn_selected];
            end
            if (check_req && check_ready) nn_pending <= 1'b0;
            if (check_valid && check_consume) nn_owned <= 1'b0;
        end
    end
`ifndef SYNTHESIS
    single_owner: assert property (@(posedge clk) disable iff (rst)
        $onehot0(req_valid & req_ready) && $onehot0(busy) && $onehot0(rsp_valid));
    owner_held: assert property (@(posedge clk) disable iff (rst)
        nn_owned && !(check_valid && check_consume) |=> nn_owned && $stable(nn_owner));
    packet_held: assert property (@(posedge clk) disable iff (rst)
        check_req && !check_ready |=> check_req &&
            $stable({check_address, check_bytes, check_privilege, check_access}));
    response_after_request: assert property (@(posedge clk) disable iff (rst)
        check_valid |-> nn_owned && !nn_pending);
`endif
endmodule
`endif

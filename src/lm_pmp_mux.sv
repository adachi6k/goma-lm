`ifndef LM_PMP_MUX_SV
`define LM_PMP_MUX_SV
// Two owners share one client port of a physical permission checker. This
// front end has no comparator; the existing fetch/data comparator is reused.
// Its ownership is independent of the other port's busy/response lifetime.
module lm_pmp_mux #(
    parameter bit REGISTER_REQUEST = 1'b0
) (
    input logic clk,
    input logic rst,
    input logic [1:0] req_valid,
    output logic [1:0] req_ready,
    input logic [1:0][33:0] req_address,
    input logic [1:0][5:0] req_bytes,
    input logic [1:0][1:0] req_privilege,
    input logic [1:0][2:0] req_access,
    output logic [1:0] busy,
    output logic [1:0] rsp_valid,
    input logic [1:0] rsp_ready,
    output logic check_req,
    input logic check_ready,
    output logic [33:0] check_address,
    output logic [5:0] check_bytes,
    output logic [1:0] check_privilege,
    output logic [2:0] check_access,
    input logic check_valid,
    output logic check_consume
);
    logic nn_owned, nn_owner, nn_next_owner;
    wire nn_selected = (&req_valid) ? nn_next_owner : req_valid[1];
    if (REGISTER_REQUEST) begin : gen_registered
        // Admit one complete packet without a combinational path through
        // downstream arbitration. Once admitted, its source cannot cancel it;
        // the original owner receives exactly one response before reuse.
        logic nn_pending;
        logic [33:0] nn_address;
        logic [5:0] nn_bytes;
        logic [1:0] nn_privilege;
        logic [2:0] nn_access;
        assign req_ready = !nn_owned && !rst ? (nn_selected ? 2'b10 : 2'b01) : '0;
        assign check_req = nn_owned && nn_pending && !rst;
        assign check_address = nn_address;
        assign check_bytes = nn_bytes;
        assign check_privilege = nn_privilege;
        assign check_access = nn_access;
        assign check_consume = nn_owned && !nn_pending && rsp_ready[nn_owner];
        assign busy = nn_owned ? (nn_owner ? 2'b10 : 2'b01) : '0;
        assign rsp_valid = nn_owned && !nn_pending && check_valid ?
            (nn_owner ? 2'b10 : 2'b01) : '0;
        always_ff @(posedge clk) begin
            if (rst) begin
                nn_owned <= 1'b0;
                nn_pending <= 1'b0;
                nn_next_owner <= 1'b1;
            end else begin
                if (|(req_valid & req_ready)) begin
                    nn_owned <= 1'b1;
                    nn_pending <= 1'b1;
                    nn_owner <= nn_selected;
                    nn_next_owner <= !nn_selected;
                    nn_address <= req_address[nn_selected];
                    nn_bytes <= req_bytes[nn_selected];
                    nn_privilege <= req_privilege[nn_selected];
                    nn_access <= req_access[nn_selected];
                end
                if (check_req && check_ready) nn_pending <= 1'b0;
                if (check_valid && check_consume) nn_owned <= 1'b0;
            end
        end
`ifndef SYNTHESIS
        packet_held: assert property (@(posedge clk) disable iff (rst)
            check_req && !check_ready |=> check_req &&
                $stable({check_address, check_bytes, check_privilege, check_access}));
        response_after_request: assert property (@(posedge clk) disable iff (rst)
            check_valid |-> !nn_pending);
`endif
    end else begin : gen_combinational
    assign check_req = !nn_owned && (|req_valid) && !rst;
    assign check_address = req_address[nn_selected];
    assign check_bytes = req_bytes[nn_selected];
    assign check_privilege = req_privilege[nn_selected];
    assign check_access = req_access[nn_selected];
    assign check_consume = nn_owned && rsp_ready[nn_owner];
    assign req_ready = !nn_owned && check_ready && !rst ? (nn_selected ? 2'b10 : 2'b01) : '0;
    assign busy = nn_owned ? (nn_owner ? 2'b10 : 2'b01) : '0;
    assign rsp_valid = nn_owned && check_valid ? (nn_owner ? 2'b10 : 2'b01) : '0;
    always_ff @(posedge clk) begin
        if (rst) begin
            nn_owned <= 1'b0;
            nn_next_owner <= 1'b1;
        end else begin
            if (check_req && check_ready) begin
                nn_owned <= 1'b1;
                nn_owner <= nn_selected;
                nn_next_owner <= !nn_selected;
            end else if (check_valid && check_consume) nn_owned <= 1'b0;
        end
    end
    end
`ifndef SYNTHESIS
    single_owner: assert property (@(posedge clk) disable iff (rst)
        $onehot0(req_valid & req_ready) && $onehot0(busy) && $onehot0(rsp_valid));
    owner_held: assert property (@(posedge clk) disable iff (rst)
        nn_owned && !(check_valid && check_consume) |=> nn_owned && $stable(nn_owner));
    reply_owned: assert property (@(posedge clk) disable iff (rst) check_valid |-> nn_owned);
`endif
endmodule

`endif

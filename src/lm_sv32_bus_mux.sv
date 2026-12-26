`ifndef LM_SV32_BUS_MUX_SV
`define LM_SV32_BUS_MUX_SV
`include "lm_region_pkg.sv"

// Registered, one-outstanding data-bus arbitration for the precise Sv32
// profile. Client 0 is demand (including the AMO sequencer), client 1 is PTW.
// Offers are retained through grant; replies are routed by the saved owner.
// demand_lock blocks new PTW offers between atomic read/write phases. The
// caller starts an atomic sequence only after any older PTW bus owner drains.
module lm_sv32_bus_mux #(parameter bit STREAM_WRITES = 1, parameter int CLIENTS = 2) (
`ifdef LM_VIPT_STORE_PIPELINE
    input logic store_valid, store_error,
    input logic [31:0] store_address, store_data,
    input logic [3:0] store_strb,
    input lm_region_pkg::request_attr_t store_region,
    output logic store_ready, store_response,
`endif
    input logic clk,
    input logic rst,
    input logic demand_lock,
    input logic [CLIENTS-1:0] req_valid,
    output logic [CLIENTS-1:0] req_ready,
    input logic [CLIENTS-1:0][31:0] req_address,
    input logic [CLIENTS-1:0][31:0] req_data,
    input logic [CLIENTS-1:0][3:0] req_strb,
    input logic [CLIENTS-1:0] req_write,
    input lm_region_pkg::request_attr_t [CLIENTS-1:0] req_region,
    output logic [CLIENTS-1:0] busy,
    output logic [CLIENTS-1:0] rsp_valid,
    output logic bus_req,
    output logic [31:0] bus_address,
    output logic [31:0] bus_data,
    output logic [3:0] bus_strb,
    output logic bus_write,
    output lm_region_pkg::request_attr_t bus_region,
    input logic bus_ready,
    input logic bus_valid
);
`ifdef LM_VIPT_STORE_PIPELINE
    typedef enum logic [2:0] {Idle, Request, Wait, StoreOffer, StoreWait} state_e;
`else
    typedef enum logic [1:0] {Idle, Request, Wait} state_e;
`endif
    state_e nn_state;
    logic nn_owner, nn_next_owner;
    wire [CLIENTS-1:0] nn_eligible = req_valid & CLIENTS'({~demand_lock, 1'b1});
    wire nn_selected = CLIENTS == 1 ? 1'b0 : (&nn_eligible) ? nn_next_owner : nn_eligible[CLIENTS-1];
    logic [31:0] saved_address, saved_data;
    logic [3:0] saved_strb;
    logic saved_write;
    lm_region_pkg::request_attr_t saved_region;
    wire direct_store, held_store, outstanding_store;
`ifdef LM_VIPT_STORE_PIPELINE
    assign held_store = STREAM_WRITES && nn_state == StoreOffer;
    assign outstanding_store = held_store || (STREAM_WRITES && nn_state == StoreWait);
    assign store_response = STREAM_WRITES && nn_state == StoreWait && bus_valid && !rst;
    assign store_ready = STREAM_WRITES && !rst && !demand_lock && !(|nn_eligible) &&
        (nn_state == Idle || (store_response && !store_error));
    assign direct_store = store_valid && store_ready;
    // The payload of a held offer comes solely from the saved registers.
    // Select the live MM payload by registered bus state, independently of grant.
    wire live_payload = STREAM_WRITES && (nn_state == Idle || nn_state == StoreWait);
    assign bus_address = live_payload ? store_address : saved_address;
    assign bus_data = live_payload ? store_data : saved_data;
    assign bus_strb = live_payload ? store_strb : saved_strb;
    assign bus_write = live_payload || saved_write;
    assign bus_region = live_payload ? store_region : saved_region;
`else
    assign {direct_store, held_store, outstanding_store} = '0;
    assign {bus_address, bus_data, bus_strb, bus_write, bus_region} =
           {saved_address, saved_data, saved_strb, saved_write, saved_region};
`endif
    assign bus_req = (nn_state == Request || held_store || direct_store) && !rst;
    assign req_ready = nn_state == Request && !rst && bus_ready ? CLIENTS'(nn_owner ? 2'b10 : 2'b01) : '0;
    assign rsp_valid = nn_state == Wait && bus_valid && !rst ? CLIENTS'(nn_owner ? 2'b10 : 2'b01) : '0;
    assign busy = outstanding_store ? 2'b01 : nn_state != Idle ? CLIENTS'(nn_owner ? 2'b10 : 2'b01) : '0;
    always_ff @(posedge clk) begin
        if (rst) begin
            nn_state <= Idle;
            nn_next_owner <= 1'b1;
`ifdef LM_VIPT_STORE_PIPELINE
        end else if (direct_store) begin
            // One irrevocable offer. A following store can be launched on
            // the success reply edge; a failed store never exposes it.
            if (!bus_ready) begin
                saved_address <= store_address;
                saved_data <= store_data;
                saved_strb <= store_strb;
                saved_write <= 1'b1;
                saved_region <= store_region;
            end
            nn_state <= bus_ready ? StoreWait : StoreOffer;
`endif
        end else begin
            case (nn_state)
                Idle: if (|nn_eligible) begin
                    nn_owner <= nn_selected;
                    nn_next_owner <= !nn_selected;
                    saved_address <= req_address[nn_selected];
                    saved_data <= req_data[nn_selected];
                    saved_strb <= req_strb[nn_selected];
                    saved_write <= req_write[nn_selected];
                    saved_region <= req_region[nn_selected];
                    nn_state <= Request;
                end
                Request: if (bus_ready) nn_state <= Wait;
                Wait: if (bus_valid) nn_state <= Idle;
`ifdef LM_VIPT_STORE_PIPELINE
                StoreOffer: if (bus_ready) nn_state <= StoreWait;
                StoreWait: if (bus_valid) nn_state <= Idle;
`endif
                default: nn_state <= Idle;
            endcase
        end
    end
`ifndef SYNTHESIS
    one_owner: assert property (@(posedge clk) disable iff (rst)
        $onehot0(req_valid & req_ready) && $onehot0(busy) && $onehot0(rsp_valid));
    owner_offer_present: assert property (@(posedge clk) disable iff (rst)
        nn_state == Request |-> req_valid[nn_owner] && bus_address == req_address[nn_owner] &&
        bus_data == req_data[nn_owner] && bus_strb == req_strb[nn_owner] &&
        bus_write == req_write[nn_owner] && bus_region == req_region[nn_owner]);
    bus_offer_stable: assert property (@(posedge clk) disable iff (rst)
        bus_req && !bus_ready |=> bus_req &&
        $stable({bus_address, bus_data, bus_strb, bus_write, bus_region}));
    bus_reply_owned: assert property (@(posedge clk) disable iff (rst)
        bus_valid |-> nn_state == Wait || (outstanding_store && !held_store));
    atomic_excludes_new_walk: assert property (@(posedge clk) disable iff (rst)
        nn_state == Idle && demand_lock && !req_valid[0] |=> nn_state == Idle);
`endif
endmodule

`endif

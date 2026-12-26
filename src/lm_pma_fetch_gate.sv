`ifndef LM_PMA_FETCH_GATE_SV
`define LM_PMA_FETCH_GATE_SV
`include "lm_region_pkg.sv"

// Denied fetches complete locally after older bus responses drain. The IFU
// still owns PC/generation tracking, including redirects and stale responses.
// Legacy mode recovers a fixed-map fault from the PC in EX. Precise mode carries
// an explicit fault response with the IFU's PC/epoch, including bus errors.
module lm_pma_fetch_gate #(
    parameter bit ENABLE_PRECISE_MEMORY = 0,
    parameter lm_region_pkg::region_map_t REGIONS = '0
) (
    input logic clk,
    input logic rst,
    input logic [31:0] if_addr,
    input logic if_req,
    output logic if_ready,
    output logic [31:0] if_rdata,
    output logic if_rvalid,
    output logic if_error,
    output logic bus_req,
    input logic bus_ready,
    input logic [31:0] bus_rdata,
    input logic bus_rvalid,
    input logic bus_error
);
    logic if_allowed, nn_denied_pending;
    logic [4:0] nn_outstanding;
    assign if_allowed = lm_region_pkg::access_allowed_aligned(if_addr, 2'd2, 1'b0, 1'b0, 1'b1, REGIONS);
    assign bus_req = if_req && if_allowed && !nn_denied_pending && !rst;
    assign if_ready = !rst && !nn_denied_pending &&
                      (if_allowed ? bus_ready : (nn_outstanding == 0));
    assign if_rvalid = bus_rvalid || nn_denied_pending;
    assign if_rdata = nn_denied_pending ? 32'h0000_0013 : bus_rdata;
    assign if_error = ENABLE_PRECISE_MEMORY &&
                      (nn_denied_pending || (bus_rvalid && bus_error));
    always_ff @(posedge clk) begin
        if (rst) begin
            nn_outstanding <= '0;
            nn_denied_pending <= 1'b0;
        end else begin
            nn_outstanding <= nn_outstanding + 5'(bus_req && bus_ready) - 5'(bus_rvalid);
            nn_denied_pending <= if_req && if_ready && !if_allowed;
        end
    end
`ifndef SYNTHESIS
    always_ff @(posedge clk) begin
        if (!rst) begin
            assert (!(nn_denied_pending && bus_rvalid)) else $fatal(1, "PMA fetch response collision");
            assert (!bus_rvalid || nn_outstanding != 0 || (bus_req && bus_ready))
                else $fatal(1, "PMA fetch response without request");
        end
    end
`endif
endmodule
`endif

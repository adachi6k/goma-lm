`include "obi_pkg.sv"
// Single local port. Requires a grant on every request and a response
// exactly one cycle later, including for stores. No arbitration queue.
module core(input logic clk, rst, input obi_pkg::obi_resp_t resp,
            output obi_pkg::obi_req_t bus);
    localparam bit ENABLE_MEXT = 0;
    localparam bit ENABLE_ZMMUL = 1;
    `include "lm_local_port.svh"
endmodule

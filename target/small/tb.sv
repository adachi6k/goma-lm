`include "tb_tohost_pkg.sv"

module tb;
    localparam bit ENABLE_MEXT = 0;
    bit clk, rst = 1;
    obi_pkg::obi_req_t bus;
    obi_pkg::obi_resp_t resp;
    core dut(.*);
    `include "checks.svh"
endmodule

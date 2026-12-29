// One LM master on a synchronous AXI4-Lite bus. The system supplies memory.
module lm_axi_example (
    input  logic                clk,
    input  logic                rst,
    output axi_pkg::ar_master_t ar_master_o,
    input  axi_pkg::ar_slave_t  ar_slave_i,
    output axi_pkg::r_master_t  r_master_o,
    input  axi_pkg::r_slave_t   r_slave_i,
    output axi_pkg::aw_master_t aw_master_o,
    input  axi_pkg::aw_slave_t  aw_slave_i,
    output axi_pkg::w_master_t  w_master_o,
    input  axi_pkg::w_slave_t   w_slave_i,
    output axi_pkg::b_master_t  b_master_o,
    input  axi_pkg::b_slave_t   b_slave_i
);
  LM_axi_wrapper #(
      .RESET_VECTOR(32'h8000_0000),
      // At 0, fetch errors do not trap and RDATA may execute as instructions.
      // Set to 1 and provide a trap handler if instruction reads can fail.
      .ENABLE_PRECISE_MEMORY(1'b0),
      .ENABLE_AEXT(1'b0)
  ) cpu (
      .clk, .rst, .quiet(1'b1),
      .ar_master_o, .ar_slave_i, .r_master_o, .r_slave_i,
      .aw_master_o, .aw_slave_i, .w_master_o, .w_slave_i,
      .b_master_o, .b_slave_i,
      .mtime_irq(1'b0), .mexternal_irq(1'b0),
      .msoftware_irq(1'b0), .sexternal_irq(1'b0),
      .debug_req(1'b0), .dm_halt_addr('0), .dm_exception_addr('0),
      .debug_halted(), .debug_resuming()
  );
endmodule

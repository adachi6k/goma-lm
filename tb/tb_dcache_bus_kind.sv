`ifndef TB_DCACHE_BUS_KIND_SV
`define TB_DCACHE_BUS_KIND_SV
// Resolve the enum comparison in the cache's own scope. Referring to an enum
// constant through an instance can lose its type during Verilator FSM recoding.
module tb_dcache_bus_kind (input logic refill_offer);
endmodule
bind lm_dcache tb_dcache_bus_kind bus_kind (.refill_offer(nn_state == FillRequest));
`endif

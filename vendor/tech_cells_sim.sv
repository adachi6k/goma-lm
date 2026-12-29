// tech_cells_sim.sv — Simulation stubs for PULP technology primitives
//
// The riscv-dbg dmi_jtag_tap.sv instantiates tc_clk_inverter and tc_clk_mux2
// from the pulp-platform/tech_cells_generic repository.  These are simple
// clock-utility primitives.  For Verilator simulation we provide behavioural
// equivalents here.

// Invert a clock signal.
module tc_clk_inverter (
    input  logic clk_i,
    output logic clk_o
);
    assign clk_o = ~clk_i;
endmodule

// Glitch-free 2-to-1 clock mux (simulation model).
// In simulation there is no glitch concern, so a plain mux suffices.
module tc_clk_mux2 (
    input  logic clk0_i,
    input  logic clk1_i,
    input  logic clk_sel_i,
    output logic clk_o
);
    assign clk_o = clk_sel_i ? clk1_i : clk0_i;
endmodule

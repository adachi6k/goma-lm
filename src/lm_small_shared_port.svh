// Shared single-cycle SRAM wiring for Small and the LM ISA regression.
// The enclosing module provides clk, rst, bus, resp and the Small ISA settings.
    logic [31:0] iaddr, daddr, dwdata;
    logic [3:0] dstrb;
    logic ireq, dreq, dwrite, was_data;
    wire iready = !dreq && resp.gnt;
    wire dready = resp.gnt;
    wire irvalid = !was_data && resp.rvalid;
    wire drvalid = was_data && resp.rvalid;
    wire [31:0] irdata = resp.rdata, drdata = resp.rdata;
    wire derror = resp.err;
    always_ff @(posedge clk) was_data <= !rst && dreq && dready;
    always_comb begin
        bus = '0;
        bus.req = dreq || ireq;
        bus.a.addr = dreq ? daddr : iaddr;
        bus.a.we = dreq && dwrite;
        bus.a.be = dreq ? dstrb : 4'hf;
        bus.a.wdata = dwdata;
    end
    `include "lm_small_cpu.svh"

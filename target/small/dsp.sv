`include "obi_pkg.sv"
// Opt-in Small DSP configuration on the original shared SRAM port.
module core_dsp #(
    parameter bit ENABLE_ZBA = 1,
    parameter bit ENABLE_ZICOND = 1,
    // P draft 0.61: PADD.H, PMULH.H, PSRLI.H, SATI, PACK and xsat/xcsr.
    parameter bit ENABLE_PEXT_SMALL_DSP = 1,
    parameter bit ENABLE_ZILX = 1,
    parameter bit ENABLE_ZBB = 0,
    parameter bit ENABLE_ZBS = 0
) (input logic clk, rst, input obi_pkg::obi_resp_t resp,
   output obi_pkg::obi_req_t bus);
    localparam bit ENABLE_MEXT = 0, ENABLE_ZMMUL = 1;
    `include "lm_small_shared_port.svh"
endmodule

// Two independent, fixed one-cycle SRAM ports. DSP selects the defaults
// for the original four features. Each can also be overridden individually.
module core_dual #(
    parameter bit DSP = 0,
    parameter bit ENABLE_ZBA = DSP,
    parameter bit ENABLE_ZICOND = DSP,
    // P draft 0.61: PADD.H, PMULH.H, PSRLI.H, SATI, PACK and xsat/xcsr.
    parameter bit ENABLE_PEXT_SMALL_DSP = DSP,
    parameter bit ENABLE_ZILX = DSP,
    parameter bit ENABLE_ZBB = 0,
    parameter bit ENABLE_ZBS = 0
) (input logic clk, rst, input obi_pkg::obi_resp_t iresp, dresp,
   output obi_pkg::obi_req_t ibus, dbus);
    localparam bit ENABLE_MEXT = 0, ENABLE_ZMMUL = 1;
    logic [31:0] iaddr, daddr, dwdata;
    logic [3:0] dstrb;
    logic ireq, dreq, dwrite;
    wire iready = iresp.gnt, dready = dresp.gnt;
    wire irvalid = iresp.rvalid, drvalid = dresp.rvalid;
    wire [31:0] irdata = iresp.rdata, drdata = dresp.rdata;
    wire derror = dresp.err;
    always_comb begin
        ibus = '0;
        ibus.req = ireq;
        ibus.a.addr = iaddr;
        ibus.a.be = 4'hf;
        dbus = '0;
        dbus.req = dreq;
        dbus.a.addr = daddr;
        dbus.a.we = dwrite;
        dbus.a.be = dstrb;
        dbus.a.wdata = dwdata;
    end
    `include "lm_small_cpu.svh"
endmodule

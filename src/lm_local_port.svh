// Shared single-cycle SRAM wiring for Small and the LM ISA regression.
// The enclosing module provides clk, rst, bus, resp and the two ISA constants.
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
    LM #(
        .ENABLE_MEXT(ENABLE_MEXT), .ENABLE_ZMMUL(ENABLE_ZMMUL),
        .ENABLE_RAS(0), .MINIMAL_CSR(1), .LOCAL_RAM_1CYCLE(1),
        .ENABLE_BEXT(0), .ENABLE_BTB(0), .ENABLE_ZICOND(0), .ENABLE_AEXT(0),
        .LSU_FORWARD_MASK(32'hffff_c000),
        .LSU_EX_DIRECT_EXCLUDE_BASE(32'h10000),
        .LSU_EX_DIRECT_EXCLUDE_MASK(lm_region_pkg::DM_MASK),
        .LSU_ROUTE_BASE(32'h10000), .LSU_ROUTE_MASK(lm_region_pkg::DM_MASK)
    ) cpu (
        .clk, .rst, .iaddr, .ireq, .iready, .irdata, .irvalid, .ierror(1'b0),
        .daddr, .dregion(), .dstrb, .dwdata, .dwrite, .dreq, .dready,
        .drdata, .drvalid, .derror, .atomic_lock_req(), .atomic_lock_gnt(1'b0),
        .reservation_snoop_valid(1'b0), .reservation_snoop_addr('0),
        .reservation_snoop_strb('0), .external_write_pending(1'b0),
        .mtime_irq(1'b0), .mtime_stop(), .mexternal_irq(1'b0),
        .msoftware_irq(1'b0), .sexternal_irq(1'b0), .mtime_value('0),
        .debug_req(1'b0), .dm_halt_addr(32'h10800),
        .dm_exception_addr(32'h10810), .debug_halted(), .debug_resuming()
    );

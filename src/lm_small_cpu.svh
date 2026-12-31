// Shared Small CPU configuration. Port wrappers provide ISA constants.
    LM #(
        .ENABLE_MEXT(ENABLE_MEXT), .ENABLE_ZMMUL(ENABLE_ZMMUL),
        .ENABLE_RAS(0), .MINIMAL_CSR(1), .LOCAL_RAM_1CYCLE(1),
        .ENABLE_BEXT(0), .ENABLE_BTB(0), .ENABLE_ZICOND(ENABLE_ZICOND), .ENABLE_AEXT(0),
        .ENABLE_ZBA(ENABLE_ZBA), .ENABLE_ZBB(ENABLE_ZBB), .ENABLE_ZBS(ENABLE_ZBS),
        .ENABLE_PEXT_SMALL_DSP(ENABLE_PEXT_SMALL_DSP),
        .ENABLE_ZILX(ENABLE_ZILX),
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

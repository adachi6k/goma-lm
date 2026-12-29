`include "lm_region_pkg.sv"

// Fixed permissions for the peripherals wired by lm_fpga_top. Optional devices
// are absent from the permission map when their RTL is not instantiated.
package lm_fpga_region_pkg;
    localparam logic [31:0] TIMER_BASE = 32'h0200_0000;
    localparam logic [31:0] TIMER_MASK = 32'hffff_0000;
    localparam logic [31:0] PLIC_BASE = 32'h0c00_0000;
    localparam logic [31:0] PLIC_MASK = 32'hfc00_0000;
    localparam logic [31:0] PMOD_BASE = 32'h1000_0080;
    localparam logic [31:0] PMOD_MASK = 32'hffff_ffc0;
    function automatic lm_region_pkg::region_rule_t memory_rule(
        input logic [31:0] base, mask,
        input logic writable, executable,
        input lm_region_pkg::memory_kind_e kind
    );
        lm_region_pkg::region_rule_t rule;
        rule = '0;
        rule.region = lm_region_pkg::region(base, mask, 1'b1);
        rule.update_fields.kind = 1;
        rule.update_fields.word_only = 1;
        rule.update_fields.readable = 1;
        rule.update_fields.writable = 1;
        rule.update_fields.executable = 1;
        rule.update_fields.read_idempotent = 1;
        rule.update_fields.write_idempotent = 1;
        rule.update_fields.cacheable = 1;
        rule.value.pma.kind = kind;
        rule.value.pma.word_only = kind == lm_region_pkg::MEM_IO;
        rule.value.pma.readable = 1;
        rule.value.pma.writable = writable;
        rule.value.pma.executable = executable;
        rule.value.pma.read_idempotent = kind == lm_region_pkg::MEM_MAIN;
        rule.value.pma.write_idempotent = kind == lm_region_pkg::MEM_MAIN;
        return rule;
    endfunction

    function automatic lm_region_pkg::region_map_t platform_map(
        input logic [31:0] rom_base, dm_base, sram_base, sram_mask,
        input logic [31:0] uart_base, led_base, lcdspi_base, lcdpres_base,
        input logic [31:0] flash_base, sdram_base, sdram_mask,
        input logic lcd_enabled, present_enabled, flash_enabled, sdram_enabled,
        input logic timer_enabled = 1'b0,
        input logic plic_enabled = 1'b0,
        input logic pmod_enabled = 1'b0
    );
        lm_region_pkg::region_map_t map;
        map = '0;
        map[0] = memory_rule(sram_base, sram_mask, 1, 1, lm_region_pkg::MEM_MAIN);
        map[0].update_fields.sram = 1;
        map[0].value.route.sram = 1;
        map[0].update_fields.forwardable = 1;
        map[0].value.policy.forwardable = 1;
        map[0].update_fields.amo_word = 1;
        map[0].update_fields.lrsc_word = 1;
        map[0].value.pma.amo_word = 1;
        map[0].value.pma.lrsc_word = 1;
        map[0].value.pma.cacheable = 1;
        map[1] = memory_rule(dm_base, lm_region_pkg::DM_MASK, 1, 1, lm_region_pkg::MEM_MAIN);
        map[1].update_fields.debug = 1;
        map[1].value.route.debug = 1;
        map[1].update_fields.ex_direct = 1;
        map[1].value.policy.ex_direct = 0;
        map[1].value.pma.write_idempotent = 0;
        map[2] = memory_rule(rom_base, 32'hffff_f000, 0, 1, lm_region_pkg::MEM_MAIN);
        // These register interfaces do not implement byte-enable writes.
        // Admit aligned word accesses only, including the LED's exact decoder.
        map[3] = memory_rule(uart_base, 32'hffff_ffe0, 1, 0, lm_region_pkg::MEM_IO);
        map[4] = memory_rule(led_base, 32'hffff_fffc, 1, 0, lm_region_pkg::MEM_IO);
        map[5] = memory_rule(lcdspi_base, 32'hffff_fff0, 1, 0, lm_region_pkg::MEM_IO);
        map[5].region.enabled = lcd_enabled;
        map[6] = memory_rule(lcdpres_base, 32'hffff_ffe0, 1, 0, lm_region_pkg::MEM_IO);
        map[6].region.enabled = present_enabled;
        map[7] = memory_rule(flash_base, 32'hff00_0000, 0, 1, lm_region_pkg::MEM_MAIN);
        map[7].region.enabled = flash_enabled;
        map[8] = memory_rule(sdram_base, sdram_mask, 1, 1, lm_region_pkg::MEM_MAIN);
        map[8].region.enabled = sdram_enabled;
        map[8].update_fields.amo_word = 1;
        map[8].update_fields.lrsc_word = 1;
        map[8].value.pma.amo_word = 1;
        map[8].value.pma.lrsc_word = 1;
        map[8].value.pma.cacheable = 1;
        map[9] = memory_rule(TIMER_BASE, TIMER_MASK, 1, 0, lm_region_pkg::MEM_IO);
        map[9].region.enabled = timer_enabled;
        map[9].value.pma.word_only = 0;
        map[10] = memory_rule(PLIC_BASE, PLIC_MASK, 1, 0, lm_region_pkg::MEM_IO);
        map[10].region.enabled = plic_enabled;
        map[11] = memory_rule(PMOD_BASE, PMOD_MASK, 1, 0, lm_region_pkg::MEM_IO);
        map[11].region.enabled = pmod_enabled;
        return map;
    endfunction

    // Data-side view of platform_map. The loader still executes from SRAM
    // through I-cache. Demand permissions, atomic support and routes agree.
    function automatic lm_region_pkg::region_map_t dtcm_data_map(input lm_region_pkg::region_map_t map);
        map[0].value.pma.cacheable = 1'b0;
        return map;
    endfunction
endpackage

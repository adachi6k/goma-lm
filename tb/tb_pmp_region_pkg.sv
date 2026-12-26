`ifndef TB_PMP_REGION_PKG_SV
`define TB_PMP_REGION_PKG_SV
`include "lm_region_pkg.sv"

// Permissions for the existing simulation memories. Keep the physical route
// fields of the original harness, and change permissions only for PMP tests.
package tb_pmp_region_pkg;
    function automatic lm_region_pkg::region_map_t permissions(
        input lm_region_pkg::region_map_t original,
        input logic enabled,
        input logic [31:0] ram_base, ram_mask
    );
        lm_region_pkg::region_map_t map;
        map = original;
        if (enabled) begin
            map[6].region = lm_region_pkg::region(ram_base, ram_mask, 1);
            map[6].update_fields.kind = 1;
            map[6].update_fields.readable = 1;
            map[6].update_fields.writable = 1;
            map[6].update_fields.executable = 1;
            map[6].update_fields.read_idempotent = 1;
            map[6].update_fields.write_idempotent = 1;
            map[6].update_fields.cacheable = 1;
            map[6].value.pma.kind = lm_region_pkg::MEM_MAIN;
            map[6].value.pma.readable = 1;
            map[6].value.pma.writable = 1;
            map[6].value.pma.executable = 1;
            map[6].value.pma.read_idempotent = 1;
            map[6].value.pma.write_idempotent = 1;
            map[6].value.pma.cacheable = 1;
            map[7] = map[6];
            map[7].region = lm_region_pkg::region(32'h10000000, 32'hffffffe0, 1);
            map[7].value.pma.kind = lm_region_pkg::MEM_IO;
            map[7].value.pma.executable = 0;
            map[7].value.pma.cacheable = 0;
            map[7].value.pma.read_idempotent = 0;
            map[7].value.pma.write_idempotent = 0;
            map[8] = map[6];
            map[8].region = lm_region_pkg::region(32'h10000, 32'hfffff000, 1);
            map[8].value.pma.write_idempotent = 0;
            map[8].value.pma.cacheable = 0;
        end
        return map;
    endfunction
endpackage
`endif

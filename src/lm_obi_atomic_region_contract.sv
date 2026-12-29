// LM_obi_wrapper locks crossbar slave 0 while an atomic operation is active.
// Reject PMA configurations that would route an allowed atomic access to the
// Debug Module window on slave 1 instead.
`include "lm_region_pkg.sv"
module lm_obi_atomic_region_contract
    #(
      parameter bit          ENABLE_AEXT = 1,
      parameter logic [31:0] ATOMIC_BASE = 32'h8000_0000,
      parameter logic [31:0] ATOMIC_MASK = 32'hFFE0_0000,
      parameter bit          ATOMIC_REGION2_ENABLE = 0,
      parameter logic [31:0] ATOMIC_REGION2_BASE = 32'h0000_0000,
      parameter logic [31:0] ATOMIC_REGION2_MASK = 32'h0000_0000,
      parameter logic [31:0] DM_BASE_ADDR = 32'h0001_0000,
      parameter lm_region_pkg::region_map_t REGIONS = lm_region_pkg::legacy_map(
          ATOMIC_BASE, ATOMIC_MASK, DM_BASE_ADDR, lm_region_pkg::DM_MASK,
          DM_BASE_ADDR, lm_region_pkg::DM_MASK, ATOMIC_BASE, ATOMIC_MASK,
          ATOMIC_REGION2_ENABLE, ATOMIC_REGION2_BASE, ATOMIC_REGION2_MASK,
          ATOMIC_BASE, ATOMIC_MASK)
     ) ();

    initial begin
        if (!lm_region_pkg::valid_map(REGIONS) ||
            !lm_region_pkg::debug_routes_valid(REGIONS, DM_BASE_ADDR))
            $fatal(1, "LM_obi_wrapper: invalid region configuration or DM routing");
        if (ENABLE_AEXT && !lm_region_pkg::atomic_routes_valid(REGIONS)) begin
            if (lm_region_pkg::overlaps(REGIONS[4].region, REGIONS[2].region))
                $fatal(1, "LM_obi_wrapper: primary atomic region overlaps the Debug Module window on slave 1");
            else if (lm_region_pkg::overlaps(REGIONS[5].region, REGIONS[2].region))
                $fatal(1, "LM_obi_wrapper: secondary atomic region overlaps the Debug Module window on slave 1");
            else
                $fatal(1, "LM_obi_wrapper: atomic region overlaps the Debug Module window on slave 1");
        end
    end

endmodule

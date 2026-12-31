`include "LMtop_pkg.sv"
`include "obi_pkg.sv"
`include "lm_region_pkg.sv"

// =============================================================================
// LM_obi_wrapper — LM RISC-V core with integrated riscv-dbg Debug Module
//
// Combines the LM core, the PULP riscv-dbg Debug Module (dm_top), and an
// internal OBI crossbar (3 masters × 2 slaves):
//
//   Masters
//   ───────
//   Master 0 — LM instruction fetch  (lower   priority)
//   Master 1 — LM data access        (medium  priority)
//   Master 2 — DM System Bus Access  (highest priority: highest index wins)
//
//   Slaves
//   ──────
//   Slave 0 — Merged OBI master port obi_req_o / obi_resp_i
//             Catch-all: all addresses not matching a higher-priority slave.
//   Slave 1 — Debug Module registers / program buffer
//             Matched by: (addr & 32'hFFFF_F000) == DM_BASE_ADDR
//
//   ┌───────────────────────────────────────────────────────────────────────┐
//   │  LM core                                                              │
//   │  ├─ iaddr/ireq ──→ mst[0] ─┐                                         │
//   │  │                          ├─ obi_xbar(3×2) ─┬─ slv[0] → obi_req_o  │
//   │  └─ daddr/dreq ──→ mst[1] ─┤                  └─ slv[1] ─┐           │
//   │                             │   DM (dm_top)                │           │
//   │                             │   ├─ master(SBA) ─→ mst[2] ─┘           │
//   │  debug_req ← dm_debug_req ──┤   └─ slave(reg)  ←─ slv[1]             │
//   └───────────────────────────────────────────────────────────────────────┘
//
// Debug / JTAG Interface
// ──────────────────────
// When ENABLE_DEBUG = 1, the wrapper integrates both the PULP riscv-dbg
// Debug Module (dm_top) and the JTAG DTM (dmi_jtag).
// The PULP soft TAP accepts SimJTAG remote_bitbang in simulation. The
// bundled Gowin bridge uses GW_JTAG USER chains instead: TCK/TMS/TDI
// inputs are ignored, TDO is zero. Hold jtag_trst_n high for hardware debug.
//
// When ENABLE_DEBUG = 0, the JTAG ports still exist but are unused
// internally — the DM is replaced with an idle stub.
//
// rst is the cold reset including the DM and DTM. The wrapper drains OBI
// and resets the core and fabric internally on a debugger reset. Use
// ndmreset_o for peripherals only. Never feed it back to rst.
//
// Parameters
// ──────────
//   RESET_VECTOR     Reset / boot PC.
//   ENABLE_BEXT      Default for ENABLE_ZBA, ENABLE_ZBB and ENABLE_ZBS.
//   ENABLE_BTB       1 = enable the branch target buffer; 0 = static
//                    backward-branch prediction only.
//   ENABLE_ZILX      RV32 indexed loads from Zilx draft 0.9 (default off).
//   ENABLE_PEXT_SMALL_DSP  Five P draft 0.61 instructions and xsat/xcsr (default off).
//   ENABLE_ZICOND    1 = enable Zicond extension (czero.eqz/czero.nez); 0 = disable.
//   ENABLE_DEBUG     1 = instantiate riscv-dbg (dm_top + dmi_jtag);
//                    0 = replace it with an idle stub while keeping the
//                    same top-level interface and OBI xbar.
//   MAX_OUTSTANDING  Maximum in-flight OBI transactions (power-of-2).
//                    Must be ≥ IFU SKID_DEPTH + 1.  Default: 8.
//   LSU_STOREBUF_DEPTH
//                    Number of cancellable LSU store-buffer entries.
//   SRAM_BASE/MASK   External fast SRAM target window, independent of LSU
//                    forwarding policy. Exported as obi_a_t.region.route.sram for all masters.
//   DM_BASE_ADDR     Base address of the Debug Module registers / program
//                    buffer in the system memory map.  A 4 KB window is
//                    reserved.  The LM hart jumps to DM_BASE_ADDR+0x800
//                    on a halt request and to DM_BASE_ADDR+0x810 on a
//                    debug-mode exception (per the RISC-V Debug Spec 0.13).
//   ATOMIC_*         Atomic-capable PMA regions.  Every enabled region must
//                    map to external crossbar slave 0 and must not overlap the
//                    4 KB Debug Module window on slave 1.
// =============================================================================
module LM_obi_wrapper
    #(
      parameter logic [31:0] RESET_VECTOR    = 32'h8000_0000,
      parameter bit          ENABLE_BEXT     = 1,
      parameter bit          ENABLE_BTB      = 1,
      parameter int unsigned BTB_ENTRIES     = LMtop_pkg::DEFAULT_BTB_ENTRIES,
      parameter int unsigned BTB_TAG_W       = 0,
      parameter bit          ENABLE_ZICOND   = 1,
      parameter bit          ENABLE_AEXT     = 1,
      parameter bit          ENABLE_UMODE    = 0,
      parameter bit          EXTERNAL_TIME   = 0,
      parameter bit          ENABLE_PMA      = 0,
      parameter bit          ENABLE_PRECISE_MEMORY = 0,
      parameter bit          ENABLE_SMODE    = 0,
      parameter bit          ENABLE_PMP    = 0,
      parameter bit ENABLE_SV32 = 0,
      parameter bit ENABLE_ICACHE = 0,
      parameter bit ENABLE_DCACHE = 0,
      parameter bit ENABLE_ZICBOM = 0,
      parameter int unsigned ICACHE_SET_BITS = LMtop_pkg::DEFAULT_ICACHE_SET_BITS,
      parameter int unsigned DCACHE_SET_BITS = 6,
      parameter bit          ENABLE_DEBUG    = 1,
      parameter int unsigned MAX_OUTSTANDING = 8,
      parameter int unsigned LSU_STOREBUF_DEPTH = 4,
      parameter logic [31:0] DM_BASE_ADDR    = 32'h0001_0000,
      parameter logic [31:0] LSU_FORWARD_BASE = 32'h8000_0000,
      parameter logic [31:0] LSU_FORWARD_MASK = 32'hFFE0_0000,
      parameter logic [31:0] SRAM_BASE = 32'h8000_0000,
      parameter logic [31:0] SRAM_MASK = 32'hFFE0_0000,
      parameter logic [31:0] ATOMIC_BASE = LSU_FORWARD_BASE,
      parameter logic [31:0] ATOMIC_MASK = LSU_FORWARD_MASK,
      parameter bit          ATOMIC_REGION2_ENABLE = 0,
      parameter logic [31:0] ATOMIC_REGION2_BASE = 32'h0000_0000,
      parameter logic [31:0] ATOMIC_REGION2_MASK = 32'h0000_0000,
      parameter lm_region_pkg::region_map_t REGIONS = lm_region_pkg::legacy_map(
          LSU_FORWARD_BASE, LSU_FORWARD_MASK, DM_BASE_ADDR, lm_region_pkg::DM_MASK,
          DM_BASE_ADDR, lm_region_pkg::DM_MASK, ATOMIC_BASE, ATOMIC_MASK,
          ATOMIC_REGION2_ENABLE, ATOMIC_REGION2_BASE, ATOMIC_REGION2_MASK,
          SRAM_BASE, SRAM_MASK),
      parameter lm_region_pkg::region_map_t DCACHE_REGIONS = REGIONS,
      parameter bit ENABLE_MEXT = 1,
      parameter bit ENABLE_ZMMUL = 0,
      parameter bit          ENABLE_ZBA = ENABLE_BEXT,
      parameter bit          ENABLE_ZBB = ENABLE_BEXT,
      parameter bit          ENABLE_ZBS = ENABLE_BEXT,
      parameter bit          ENABLE_ZILX = 0,
      // P draft 0.61: PADD.H, PMULH.H, PSRLI.H, SATI, PACK and xsat/xcsr.
      parameter bit          ENABLE_PEXT_SMALL_DSP = 0
     )
    (
     // Merged OBI master port (output to main memory / MMIO — xbar slave 0)
     // One ordered response per transfer, including writes. The earliest
     // response is the clock after req && gnt, even for always-ready SRAM.
     output obi_pkg::obi_req_t  obi_req_o,
     input  obi_pkg::obi_resp_t obi_resp_i,

     // Drained system reset for downstream peripherals only
     output logic               ndmreset_o,

     // Soft TAP only. Gowin ignores TCK/TMS/TDI, drives TDO low and needs TRST_N high.
     // When ENABLE_DEBUG = 0 these pins are ignored internally.
     input  logic               jtag_tck,
     input  logic               jtag_tms,
     input  logic               jtag_tdi,
     output logic               jtag_tdo,
     input  logic               jtag_trst_n,

     // Machine interrupts (synchronous platform levels)
     input  logic mtime_irq,
     input  logic mexternal_irq,
     input  logic msoftware_irq,
     input  logic sexternal_irq,
     input  logic [63:0] mtime_value,
     output logic mtime_stop,

     input  logic clk,
     input  logic rst
    );

    // -------------------------------------------------------------------------
    // Halt / exception address constants derived from DM_BASE_ADDR
    //   dm_pkg::HaltAddress      = 64'h800  →  DM_BASE_ADDR + 0x800
    //   dm_pkg::ExceptionAddress = 64'h810  →  DM_BASE_ADDR + 0x810
    // -------------------------------------------------------------------------
    localparam logic [31:0] DM_HALT_ADDR      = DM_BASE_ADDR + 32'h800;
    localparam logic [31:0] DM_EXCEPTION_ADDR = DM_BASE_ADDR + 32'h810;

    initial begin
        if (!lm_region_pkg::sram_routes_valid(REGIONS, SRAM_BASE, SRAM_MASK))
            $fatal(1, "LM_obi_wrapper: region map disagrees with physical SRAM window");
    end

    lm_obi_atomic_region_contract #(
        .ENABLE_AEXT          (ENABLE_AEXT),
        .ATOMIC_BASE          (ATOMIC_BASE),
        .ATOMIC_MASK          (ATOMIC_MASK),
        .ATOMIC_REGION2_ENABLE(ATOMIC_REGION2_ENABLE),
        .ATOMIC_REGION2_BASE  (ATOMIC_REGION2_BASE),
        .ATOMIC_REGION2_MASK  (ATOMIC_REGION2_MASK),
        .DM_BASE_ADDR         (DM_BASE_ADDR),
        .REGIONS             (REGIONS)
    ) atomic_region_contract ();

    // -------------------------------------------------------------------------
    // LM core wires — direct (req/resp) interface
    //
    // These signals participate in a combinational path
    //   req → obi_xbar → gnt → pipeline stall → req
    // that Verilator reports as UNOPTFLAT.  The loop is broken by pipeline
    // flip-flops inside the LM core; suppress the warning at the declaration.
    // -------------------------------------------------------------------------
    logic [31:0] iaddr;
    logic        ireq;
    logic        iready;
    logic [31:0] irdata;
    logic        irvalid;

    logic [31:0] daddr;
    lm_region_pkg::request_attr_t dregion, iregion, sba_region;
`ifndef LM_VIPT_FETCH_PIPELINE
    assign iregion = lm_region_pkg::decode(iaddr, REGIONS);
`endif
    logic [3:0]  dstrb;
    logic [31:0] dwdata;
    logic        dwrite;
    logic        dreq;
    logic        dready;
    logic [31:0] drdata;
    logic        drvalid;
    logic        derror;
    logic        reservation_snoop_valid;
    logic [31:0] reservation_snoop_addr;
    logic [3:0]  reservation_snoop_strb;
    logic external_write_pending;

    // debug_req driven by the DM
    logic dm_debug_req;
    logic xbar_mst_err_out [3];
    // RV32A exclusion covers CPU data master 1 and external slave 0.
    logic atomic_lock_req;
    logic atomic_lock_gnt;

    // Remember even a short reset request. Stop issuing new transfers,
    // but let presented offers complete and route every response (including
    // SBA) to its owner before clearing the fabric. The DM stays live.
    logic nn_dm_ndmreset, nn_reset_pending_q, nn_fabric_idle;
    wire nn_reset_requested = nn_dm_ndmreset || nn_reset_pending_q;
    wire nn_system_rst = rst || ndmreset_o;
    wire nn_quiesce = nn_system_rst || nn_reset_requested;
    always_ff @(posedge clk) begin
        if (rst) begin
            nn_reset_pending_q <= 1'b0;
            ndmreset_o <= 1'b0;
        end else begin
            nn_reset_pending_q <= nn_reset_requested && !nn_fabric_idle;
            ndmreset_o <= nn_reset_requested && nn_fabric_idle;
        end
    end

    // -------------------------------------------------------------------------
    // LM core instance
    // -------------------------------------------------------------------------
    LM #(.RESET_VECTOR(RESET_VECTOR),
         .ENABLE_BEXT(ENABLE_BEXT),
         .ENABLE_ZBA(ENABLE_ZBA), .ENABLE_ZBB(ENABLE_ZBB), .ENABLE_ZBS(ENABLE_ZBS),
         .ENABLE_ZILX(ENABLE_ZILX),
         .ENABLE_PEXT_SMALL_DSP(ENABLE_PEXT_SMALL_DSP),
         .ENABLE_BTB(ENABLE_BTB),
         .BTB_ENTRIES(BTB_ENTRIES),
         .BTB_TAG_W(BTB_TAG_W),
         .ENABLE_ZICOND(ENABLE_ZICOND),
         .ENABLE_AEXT(ENABLE_AEXT),
         .ENABLE_MEXT(ENABLE_MEXT), .ENABLE_ZMMUL(ENABLE_ZMMUL),
         .ENABLE_UMODE(ENABLE_UMODE),
         .EXTERNAL_TIME(EXTERNAL_TIME),
         .ENABLE_PMA(ENABLE_PMA),
         .ENABLE_PRECISE_MEMORY(ENABLE_PRECISE_MEMORY),
         .ENABLE_SMODE(ENABLE_SMODE),
        .ENABLE_PMP(ENABLE_PMP),
        .ENABLE_SV32(ENABLE_SV32),
        .ENABLE_ICACHE(ENABLE_ICACHE),
        .ENABLE_DCACHE(ENABLE_DCACHE),
        .ENABLE_ZICBOM(ENABLE_ZICBOM),
        .ICACHE_SET_BITS(ICACHE_SET_BITS),
        .DCACHE_SET_BITS(DCACHE_SET_BITS),
         .LSU_STOREBUF_DEPTH(LSU_STOREBUF_DEPTH),
         .LSU_FORWARD_BASE(LSU_FORWARD_BASE),
         .LSU_FORWARD_MASK(LSU_FORWARD_MASK),
         .LSU_EX_DIRECT_EXCLUDE_BASE(DM_BASE_ADDR),
         .LSU_EX_DIRECT_EXCLUDE_MASK(lm_region_pkg::DM_MASK),
         .LSU_ROUTE_BASE(DM_BASE_ADDR),
         .LSU_ROUTE_MASK(lm_region_pkg::DM_MASK),
         .REGIONS(REGIONS),
         .DCACHE_REGIONS(DCACHE_REGIONS),
         .ATOMIC_BASE(ATOMIC_BASE),
         .ATOMIC_MASK(ATOMIC_MASK),
         .ATOMIC_REGION2_ENABLE(ATOMIC_REGION2_ENABLE),
         .ATOMIC_REGION2_BASE(ATOMIC_REGION2_BASE),
         .ATOMIC_REGION2_MASK(ATOMIC_REGION2_MASK)) lm_core (
        .iaddr              (iaddr),
`ifdef LM_VIPT_FETCH_PIPELINE
        .iregion            (iregion),
`endif
        .ireq               (ireq),
        .iready             (iready),
        .irdata             (irdata),
        .irvalid            (irvalid),
        .ierror             (ENABLE_PRECISE_MEMORY & xbar_mst_err_out[0]),
        .daddr              (daddr),
        .dregion            (dregion),
        .dstrb              (dstrb),
        .dwdata             (dwdata),
        .dwrite             (dwrite),
        .dreq               (dreq),
        .dready             (dready),
        .drdata             (drdata),
        .drvalid            (drvalid),
        .derror             (derror),
        .atomic_lock_req    (atomic_lock_req),
        .atomic_lock_gnt    (atomic_lock_gnt),
        .reservation_snoop_valid(reservation_snoop_valid),
        .reservation_snoop_addr(reservation_snoop_addr),
        .reservation_snoop_strb(reservation_snoop_strb),
        .external_write_pending(external_write_pending),
        .mtime_irq          (mtime_irq),
        .mexternal_irq      (mexternal_irq),
        .msoftware_irq      (msoftware_irq),
        .sexternal_irq      (sexternal_irq),
        .mtime_value        (mtime_value),
        .mtime_stop         (mtime_stop),
        .debug_req          (dm_debug_req),
        .dm_halt_addr       (DM_HALT_ADDR),
        .dm_exception_addr  (DM_EXCEPTION_ADDR),
        .debug_halted       (),  // halted state communicated to DM via dm_mem
        .debug_resuming     (),  // not needed by dm_top in this integration
        .clk                (clk),
        .rst                (nn_system_rst)
    );

    // -------------------------------------------------------------------------
    // OBI crossbar arrays
    //   mst[0] — LM instruction fetch (lowest  priority)
    //   mst[1] — LM data access       (medium  priority)
    //   mst[2] — DM system-bus access (highest priority: highest index wins)
    //   slv[0] — external OBI master port (main memory/MMIO, catch-all)
    //   slv[1] — DM registers/program-buffer (at DM_BASE_ADDR, 4 KB window)
    //
    // When ENABLE_DEBUG=1, the DM module (vendor IP) has internal
    // combinational paths that close a loop through the xbar.
    // The loop is broken by pipeline flip-flops; suppress UNOPTFLAT.
    /* verilator lint_off UNOPTFLAT */
    logic            xbar_mst_req_in      [3];
    /* verilator lint_on UNOPTFLAT */
    obi_pkg::obi_a_t xbar_mst_a_in        [3];
    logic            xbar_mst_gnt_out     [3];
    logic            xbar_mst_rvalid_out  [3];
    logic [31:0]     xbar_mst_rdata_out   [3];
    logic            xbar_slv_req_out     [2];
    obi_pkg::obi_a_t xbar_slv_a_out       [2];
    logic            xbar_slv_gnt_in      [2];
    logic            xbar_slv_rvalid_in   [2];
    logic [31:0]     xbar_slv_rdata_in    [2];
    logic            xbar_slv_err_in      [2];

    logic ext_non_sram_pending;
    logic ext_pending;

    // Instruction channel — always a read, full-word byte enable.
    // While a non-SRAM external response is pending, hold IFU requests back so
    // FAST_GNT does not accept a younger SRAM fetch ahead of that response.
    // Also block while the external A-channel buffer is occupied: before the
    // target grants it, ext_non_sram_pending need not be set yet. FAST_GNT
    // bypasses target readiness, so its request must only reach the crossbar
    // when the adapter can unconditionally accept it.
    assign xbar_mst_req_in[0]       = ireq & ~ext_non_sram_pending & ~ext_pending;
    assign xbar_mst_a_in[0].addr    = iaddr;
    assign xbar_mst_a_in[0].we      = 1'b0;
    assign xbar_mst_a_in[0].be      = 4'b1111;
    assign xbar_mst_a_in[0].wdata   = 32'd0;

    assign iready  = xbar_mst_gnt_out[0];
    assign irvalid = xbar_mst_rvalid_out[0];
    assign irdata  = xbar_mst_rdata_out[0];

    // Data channel — read or write as directed by the LSU
    assign xbar_mst_req_in[1]       = dreq;
    assign xbar_mst_a_in[1].addr    = daddr;
    assign xbar_mst_a_in[1].we      = dwrite;
    assign xbar_mst_a_in[1].be      = dstrb;
    assign xbar_mst_a_in[1].wdata   = dwdata;
    assign xbar_mst_a_in[1].region  = dregion;
    assign xbar_mst_a_in[0].region  = iregion;

    assign dready  = xbar_mst_gnt_out[1];
    assign drvalid = xbar_mst_rvalid_out[1];
    assign drdata  = xbar_mst_rdata_out[1];
    assign derror  = xbar_mst_err_out[1];

    // DM system-bus-access channel — driven by dm_top master port
    logic        dm_mst_req;
    logic [31:0] dm_mst_addr;
    logic        dm_mst_we;
    logic [31:0] dm_mst_wdata;
    logic [3:0]  dm_mst_be;

    assign xbar_mst_req_in[2]       = dm_mst_req;
    assign xbar_mst_a_in[2].addr    = dm_mst_addr;
    assign xbar_mst_a_in[2].we      = dm_mst_we;
    assign xbar_mst_a_in[2].be      = dm_mst_be;
    assign xbar_mst_a_in[2].wdata   = dm_mst_wdata;
    assign sba_region = lm_region_pkg::decode(dm_mst_addr, REGIONS);
    assign xbar_mst_a_in[2].region  = sba_region;

    // Accepted writes by the Debug Module SBA are the only non-CPU writes on
    // the current OBI fabric.  The LR/SC reservation monitor will consume this
    // snoop in the following phase.  Exclude accesses to the DM's own slave-1
    // register window because they do not modify main memory.
    logic dm_sba_ext_write_accept;
    assign dm_sba_ext_write_accept = dm_mst_req & xbar_mst_gnt_out[2] &
                                     dm_mst_we &
                                     ~sba_region.route.debug;
    assign reservation_snoop_valid = dm_sba_ext_write_accept;
    assign reservation_snoop_addr  = dm_mst_addr;
    assign reservation_snoop_strb  = dm_mst_be;

    // SBA is one-outstanding from its internal acceptance to its matching
    // response. DMI reset/dmactive/ndmreset do not retire an accepted bus write.
    // Include the acceptance edge so the cache cannot start a stale refill.
    if (ENABLE_ICACHE || ENABLE_DCACHE) begin : gen_cache_sba
        logic nn_write_pending;
`ifdef LM_VIPT_STORE_PIPELINE
        // Stop new CPU stores at the SBA master's offer, before arbitration.
        // Invalidation and reservation loss still occur at the actual grant.
        assign external_write_pending = nn_write_pending || (dm_mst_req && dm_mst_we && !sba_region.route.debug);
`else
        assign external_write_pending = nn_write_pending || dm_sba_ext_write_accept;
`endif
        always_ff @(posedge clk) begin
            if (nn_system_rst) nn_write_pending <= 1'b0;
            else if (dm_sba_ext_write_accept) nn_write_pending <= 1'b1;
            else if (xbar_mst_rvalid_out[2]) nn_write_pending <= 1'b0;
        end
`ifndef SYNTHESIS
        logic nn_owner, nn_owner_write;
        always_ff @(posedge clk) begin
            if (nn_system_rst) begin
                nn_owner <= 1'b0;
                nn_owner_write <= 1'b0;
            end else begin
                if (xbar_mst_rvalid_out[2]) nn_owner <= 1'b0;
                if (dm_mst_req && xbar_mst_gnt_out[2]) begin
                    nn_owner <= 1'b1;
                    nn_owner_write <= dm_sba_ext_write_accept;
                end
            end
        end
        sba_one_outstanding: assert property (@(posedge clk) disable iff (nn_system_rst)
            dm_mst_req && xbar_mst_gnt_out[2] |-> !nn_owner);
        sba_response_owned: assert property (@(posedge clk) disable iff (nn_system_rst)
            xbar_mst_rvalid_out[2] |-> nn_owner);
        pending_matches_sba_owner: assert property (@(posedge clk) disable iff (nn_system_rst)
            nn_write_pending == (nn_owner && nn_owner_write));
`endif
    end else begin : gen_no_cache_sba
        assign external_write_pending = 1'b0;
    end

    // Slave 0 — external OBI port (main memory / MMIO)
    //
    // OBI A-channel stability adapter for the merged external OBI boundary.
    // This logic sits on xbar slave 0 and therefore protects all traffic
    // routed to obi_req_o / obi_resp_i (instruction fetch, data access, and
    // DM SBA). The motivating hazard is the IFU redirect case: internally the
    // IFU is permitted to change iaddr on a redirect cycle (ex_brflush or
    // id_brpred) even when the previous request has not yet been granted.
    //
    // The adapter accepts a transaction from the internal xbar whenever its
    // one-entry buffer is free or its previous request is granted. The VIPT
    // store profile always drives the external request from this register.
    // Other profiles can pass a request through in its arrival cycle. In
    // either case the address and payload remain stable until external grant.
    // Only an external response completes the corresponding transaction.
    obi_pkg::obi_a_t ext_pending_a;
    localparam int EXT_ORDER_DEPTH = MAX_OUTSTANDING;
    localparam int EXT_ORDER_PTR_W = ($clog2(EXT_ORDER_DEPTH) > 0) ? $clog2(EXT_ORDER_DEPTH) : 1;
    logic [EXT_ORDER_DEPTH-1:0] ext_order_is_non_sram;
    logic [EXT_ORDER_PTR_W-1:0] ext_order_wr_ptr;
    logic [EXT_ORDER_PTR_W-1:0] ext_order_rd_ptr;
    logic [EXT_ORDER_PTR_W:0]   ext_order_count;
    logic [EXT_ORDER_PTR_W:0]   ext_non_sram_count;
    wire ext_a_accepted = obi_req_o.req & obi_resp_i.gnt;
    // Metadata travels through arbitration and ext_pending_a with the address.
    wire ext_a_is_non_sram = ~obi_req_o.a.region.route.sram;
`ifndef SYNTHESIS
    lm_region_pkg::request_attr_t ext_check_region;
    assign ext_check_region = lm_region_pkg::decode(obi_req_o.a.addr, REGIONS);
    always @(posedge clk) begin
        if (!nn_system_rst && obi_resp_i.rvalid)
            assert (ext_order_count != '0)
                else $fatal(1, "LM_obi_wrapper: external response without earlier grant");
        if (!nn_system_rst && obi_req_o.req) begin
            assert (obi_req_o.a.region == ext_check_region)
                else $fatal(1, "LM_obi_wrapper: region metadata/address mismatch");
            assert (obi_req_o.a.region.route.sram ==
                    ((obi_req_o.a.addr & SRAM_MASK) ==
                     (SRAM_BASE & SRAM_MASK)))
                else $fatal(1, "LM_obi_wrapper: SRAM metadata/address mismatch");
        end
    end
`endif
    wire ext_rsp_pop = obi_resp_i.rvalid & (ext_order_count != '0);
    wire ext_rsp_is_non_sram = ext_order_is_non_sram[ext_order_rd_ptr];
    wire ext_non_sram_push = ext_a_accepted & ext_a_is_non_sram;
    wire ext_non_sram_pop = ext_rsp_pop & ext_rsp_is_non_sram;
    wire [EXT_ORDER_PTR_W:0] ext_order_push_count = {{EXT_ORDER_PTR_W{1'b0}}, ext_a_accepted};
    wire [EXT_ORDER_PTR_W:0] ext_order_pop_count = {{EXT_ORDER_PTR_W{1'b0}}, ext_rsp_pop};
    wire [EXT_ORDER_PTR_W:0] ext_non_sram_push_count = {{EXT_ORDER_PTR_W{1'b0}}, ext_non_sram_push};
    wire [EXT_ORDER_PTR_W:0] ext_non_sram_pop_count = {{EXT_ORDER_PTR_W{1'b0}}, ext_non_sram_pop};

    assign ext_non_sram_pending = (ext_non_sram_count != '0);

`ifdef LM_VIPT_STORE_PIPELINE
    localparam bit REGISTER_EXT_REQUEST = ENABLE_DCACHE;
`else
    localparam bit REGISTER_EXT_REQUEST = 1'b0;
`endif
    assign obi_req_o.req = ext_pending || (!REGISTER_EXT_REQUEST && xbar_slv_req_out[0]);
    assign obi_req_o.a = (REGISTER_EXT_REQUEST || ext_pending) ? ext_pending_a : xbar_slv_a_out[0];

    assign xbar_slv_gnt_in[0] = ~ext_pending | obi_resp_i.gnt;

    always_ff @(posedge clk) begin
        if (nn_system_rst) begin
            ext_pending   <= 1'b0;
            ext_pending_a <= '0;
            ext_order_wr_ptr <= '0;
            ext_order_rd_ptr <= '0;
            ext_order_count  <= '0;
            ext_non_sram_count <= '0;
        end else if (ext_pending) begin
            if (obi_resp_i.gnt) begin
                ext_pending   <= xbar_slv_req_out[0];
                ext_pending_a <= xbar_slv_a_out[0];
            end
            if (ext_a_accepted) begin
                ext_order_is_non_sram[ext_order_wr_ptr] <= ext_a_is_non_sram;
                ext_order_wr_ptr <= ext_order_wr_ptr + EXT_ORDER_PTR_W'(1);
            end
            if (ext_rsp_pop)
                ext_order_rd_ptr <= ext_order_rd_ptr + EXT_ORDER_PTR_W'(1);
            ext_order_count <= ext_order_count + ext_order_push_count - ext_order_pop_count;
            ext_non_sram_count <= ext_non_sram_count + ext_non_sram_push_count - ext_non_sram_pop_count;
        end else begin
            ext_pending   <= xbar_slv_req_out[0] && (REGISTER_EXT_REQUEST || !obi_resp_i.gnt);
            ext_pending_a <= xbar_slv_a_out[0];
            if (ext_a_accepted) begin
                ext_order_is_non_sram[ext_order_wr_ptr] <= ext_a_is_non_sram;
                ext_order_wr_ptr <= ext_order_wr_ptr + EXT_ORDER_PTR_W'(1);
            end
            if (ext_rsp_pop)
                ext_order_rd_ptr <= ext_order_rd_ptr + EXT_ORDER_PTR_W'(1);
            ext_order_count <= ext_order_count + ext_order_push_count - ext_order_pop_count;
            ext_non_sram_count <= ext_non_sram_count + ext_non_sram_push_count - ext_non_sram_pop_count;
        end
    end

    assign xbar_slv_rvalid_in[0] = obi_resp_i.rvalid;
    assign xbar_slv_rdata_in[0]  = obi_resp_i.rdata;
    assign xbar_slv_err_in[0]    = obi_resp_i.err;

    // Slave 1 — DM registers/program-buffer (driven by dm_top slave port)
    logic        dm_slv_gnt;
    logic        dm_slv_rvalid;
    logic [31:0] dm_slv_rdata;
    obi_pkg::obi_req_t  dm_cut_sbr_req;
    obi_pkg::obi_resp_t dm_cut_sbr_resp;
    obi_pkg::obi_req_t  dm_cut_mgr_req;
    obi_pkg::obi_resp_t dm_cut_mgr_resp;

    assign dm_cut_sbr_req.req = xbar_slv_req_out[1];
    assign dm_cut_sbr_req.a   = xbar_slv_a_out[1];

    // dm_top always accepts a slave request and returns data one cycle
    // later. The disabled stub uses the same timing on this side of the cut.
    assign dm_slv_gnt = 1'b1;
    always_ff @(posedge clk) begin
        if (nn_system_rst) dm_slv_rvalid <= 1'b0;
        else dm_slv_rvalid <= dm_cut_mgr_req.req;
    end

    assign dm_cut_mgr_resp.gnt    = dm_slv_gnt;
    assign dm_cut_mgr_resp.rvalid = dm_slv_rvalid;
    assign dm_cut_mgr_resp.rdata  = dm_slv_rdata;
    assign dm_cut_mgr_resp.err    = 1'b0;

    obi_cut dm_obi_cut (
        .clk      (clk),
        .rst      (nn_system_rst),
        .sbr_req  (dm_cut_sbr_req),
        .sbr_resp (dm_cut_sbr_resp),
        .mgr_req  (dm_cut_mgr_req),
        .mgr_resp (dm_cut_mgr_resp)
    );

    assign xbar_slv_gnt_in[1]    = dm_cut_sbr_resp.gnt;
    assign xbar_slv_rvalid_in[1] = dm_cut_sbr_resp.rvalid;
    assign xbar_slv_rdata_in[1]  = dm_cut_sbr_resp.rdata;
    assign xbar_slv_err_in[1]    = dm_cut_sbr_resp.err;

    // -------------------------------------------------------------------------
    // OBI 3×2 crossbar
    //   NUM_MASTERS=3, NUM_SLAVES=2
    //   Slave 0: catch-all  (ADDR_MASK=0 → matches all; used as default)
    //   Slave 1: DM window  (ADDR_MASK=32'hFFFF_F000 at DM_BASE_ADDR, 4 KB)
    // -------------------------------------------------------------------------
    obi_xbar #(
        .NUM_MASTERS    (3),
        .NUM_SLAVES     (2),
        .MAX_OUTSTANDING(MAX_OUTSTANDING),
        .ADDR_BASE      ('{32'h0000_0000, DM_BASE_ADDR}),
        .ADDR_MASK      ('{32'h0000_0000, lm_region_pkg::DM_MASK}),
        // IFU (master 0) fetches from SRAM in firmware.  IFU requests are held
        // above while non-SRAM responses are pending, so this fast grant does
        // not violate the merged external response order.
        .FAST_GNT_MST   (3'b001),
        .PREDECODE_MST  (3'b010)
    ) u_obi_xbar (
        .mst_req_i    (xbar_mst_req_in),
        .mst_a_i      (xbar_mst_a_in),
        .mst_sel_i    ({1'b0, dregion.route.debug, 1'b0}),
        .mst_gnt_o    (xbar_mst_gnt_out),
        .mst_rvalid_o (xbar_mst_rvalid_out),
        .mst_rdata_o  (xbar_mst_rdata_out),
        .mst_err_o    (xbar_mst_err_out),
        .slv_req_o    (xbar_slv_req_out),
        .slv_a_o      (xbar_slv_a_out),
        .slv_gnt_i    (xbar_slv_gnt_in),
        .slv_rvalid_i (xbar_slv_rvalid_in),
        .slv_rdata_i  (xbar_slv_rdata_in),
        .slv_err_i    (xbar_slv_err_in),
        .lock_req     (atomic_lock_req),
        .lock_mst     (2'd1),
        .lock_slv     (1'd0),
        .lock_gnt     (atomic_lock_gnt),
        .quiesce_i    (nn_quiesce),
        .idle_o       (nn_fabric_idle),
        .clk          (clk),
        .rst          (nn_system_rst)
    );

    // -------------------------------------------------------------------------
    // Debug Module — PULP riscv-dbg dm_top with LM OBI handshakes
    //
    // hartinfo for the LM hart (RV32, two debug scratch registers):
    //   nscratch  = 2  (dscratch0 / dscratch1)
    // Only a zero-based DM exposes memory shadows reachable via the
    // signed 12-bit dataaddr. LM does not provide data0/data1 CSRs.
    // -------------------------------------------------------------------------
    localparam dm::hartinfo_t LM_HARTINFO = '{
        zero1     : '0,
        nscratch  : 4'h2,
        zero0     : '0,
        dataaccess: (DM_BASE_ADDR == 0),
        datasize  : (DM_BASE_ADDR == 0) ? 4'h2 : 4'h0,
        dataaddr  : (DM_BASE_ADDR == 0) ? 12'h380 : 12'h0
    };

    if (ENABLE_DEBUG) begin : gen_debug
        // Internal DMI wires between dmi_jtag and dm_top
        dm::dmi_req_t  dmi_req;
        dm::dmi_resp_t dmi_resp;
        logic          dmi_req_valid;
        logic          dmi_req_ready;
        logic          dmi_resp_valid;
        logic          dmi_resp_ready;
        logic          dmi_rst_n;

        // JTAG TAP TDO output (active when tdo_oe is asserted)
        logic          tdo_from_tap;
        logic          jtag_tdo_oe;

        // Drive TDO — when output-enable is de-asserted, drive 0
        assign jtag_tdo = jtag_tdo_oe ? tdo_from_tap : 1'b0;

        // -----------------------------------------------------------------
        // dmi_jtag — JTAG TAP → DMI bridge (from riscv-dbg)
        //
        // Accepts JTAG signals (TCK/TMS/TDI/TDO/TRST) and produces DMI
        // req/resp.  Includes an internal CDC between TCK and clk domains.
        //
        // IdcodeValue: riscv-dbg default 32'h00000DB3
        // -----------------------------------------------------------------
        dmi_jtag #(
            .IdcodeValue(32'h0000_0DB3)
        ) u_dmi_jtag (
            .clk_i            (clk),
            .rst_ni           (~rst),
            .testmode_i       (1'b0),

            // DMI output → dm_top
            .dmi_rst_no       (dmi_rst_n),
            .dmi_req_o        (dmi_req),
            .dmi_req_valid_o  (dmi_req_valid),
            .dmi_req_ready_i  (dmi_req_ready),

            .dmi_resp_i       (dmi_resp),
            .dmi_resp_ready_o (dmi_resp_ready),
            .dmi_resp_valid_i (dmi_resp_valid),

            // SimJTAG on the soft TAP. Gowin uses only TRST_N (high to run).
            .tck_i            (jtag_tck),
            .tms_i            (jtag_tms),
            .trst_ni          (jtag_trst_n),
            .td_i             (jtag_tdi),
            .td_o             (tdo_from_tap),
            .tdo_oe_o         (jtag_tdo_oe)
        );

        // PULP keeps its SBA request asserted until grant, but drives the
        // payload from live CSRs which dmactive can clear in the meantime.
        // Save the first stalled offer before routing and snooping. Only
        // the DM's own reset cancels it: ndmreset can itself block grant.
        typedef struct packed {
            logic [31:0] addr;
            logic        we;
            logic [31:0] wdata;
            logic [3:0]  be;
        } sba_payload_t;
        sba_payload_t nn_sba_live, nn_sba_saved_q;
        logic nn_sba_held_q;

        always_ff @(posedge clk) begin
            if (rst) begin
                nn_sba_held_q <= 1'b0;
            end else begin
                nn_sba_held_q <= dm_mst_req && !xbar_mst_gnt_out[2];
                if (!nn_sba_held_q && dm_mst_req && !xbar_mst_gnt_out[2])
                    nn_sba_saved_q <= nn_sba_live;
            end
        end
        assign {dm_mst_addr, dm_mst_we, dm_mst_wdata, dm_mst_be} =
            nn_sba_held_q ? nn_sba_saved_q : nn_sba_live;

        // Acknowledge once, on the first edge where the hart samples
        // reset. The DM request can end before the fabric finishes draining.
        logic nn_ndmreset_q;
        always_ff @(posedge clk) begin
            if (rst) nn_ndmreset_q <= 1'b0;
            else nn_ndmreset_q <= ndmreset_o;
        end

        // The pinned DM checks transfer before aarpostincrement. Mask the
        // transfer on unsupported Access Register commands so dm_mem returns
        // CmdErrNotSupported without running the transfer or postexec. Keep
        // the rejected command in the DM for any subsequent autoexec.
        dm::dmi_req_t nn_dm_req;
        dm::ac_ar_cmd_t nn_access_reg;
        assign nn_access_reg = dm::ac_ar_cmd_t'(dmi_req.data[23:0]);
        always_comb begin
            nn_dm_req = dmi_req;
            if (dmi_req.op == dm::DTM_WRITE && {1'b0, dmi_req.addr} == dm::Command &&
                dmi_req.data[31:24] == dm::AccessRegister && nn_access_reg.aarpostincrement)
                nn_dm_req.data[17] = 1'b0;  // transfer
        end

        dm_top #(
            .NrHarts      (1),
            .BusWidth     (32),
            .DmBaseAddress(int'(DM_BASE_ADDR))
        ) u_dm_top (
            .clk_i              (clk),
            .rst_ni             (~rst),        // DM uses active-low reset
            .testmode_i         (1'b0),
            .next_dm_addr_i     ('0),
            .ndmreset_o         (nn_dm_ndmreset),
            .ndmreset_ack_i     (ndmreset_o && !nn_ndmreset_q),
            .dmactive_o         (),            // not needed externally
            .debug_req_o        (dm_debug_req),
            .unavailable_i      (nn_quiesce),
            .hartinfo_i         (LM_HARTINFO),

            // Slave port — DM register / program-buffer access via xbar slave 1
            .slave_req_i        (dm_cut_mgr_req.req),
            .slave_we_i         (dm_cut_mgr_req.a.we),
            .slave_addr_i       (dm_cut_mgr_req.a.addr),
            .slave_be_i         (dm_cut_mgr_req.a.be),
            .slave_wdata_i      (dm_cut_mgr_req.a.wdata),
            .slave_rdata_o      (dm_slv_rdata),

            // Master port — DM system-bus access via xbar master 2
            .master_req_o       (dm_mst_req),
            .master_add_o       (nn_sba_live.addr),
            .master_we_o        (nn_sba_live.we),
            .master_wdata_o     (nn_sba_live.wdata),
            .master_be_o        (nn_sba_live.be),
            .master_gnt_i       (xbar_mst_gnt_out[2]),
            .master_r_valid_i   (xbar_mst_rvalid_out[2]),
            .master_r_err_i     (xbar_mst_err_out[2]),
            .master_r_other_err_i(1'b0),
            .master_r_rdata_i   (xbar_mst_rdata_out[2]),

            // DMI — internal wires from dmi_jtag
            .dmi_rst_ni         (dmi_rst_n),
            .dmi_req_valid_i    (dmi_req_valid),
            .dmi_req_ready_o    (dmi_req_ready),
            .dmi_req_i          (nn_dm_req),
            .dmi_resp_valid_o   (dmi_resp_valid),
            .dmi_resp_ready_i   (dmi_resp_ready),
            .dmi_resp_o         (dmi_resp)
        );
    end else begin : gen_no_debug
        assign nn_dm_ndmreset    = 1'b0;
        assign dm_debug_req   = 1'b0;

        // JTAG TDO idle when debug is disabled
        assign jtag_tdo       = 1'b0;

        assign dm_mst_req     = 1'b0;
        assign dm_mst_addr    = '0;
        assign dm_mst_we      = 1'b0;
        assign dm_mst_wdata   = '0;
        assign dm_mst_be      = '0;

        assign dm_slv_rdata = '0;
    end

endmodule

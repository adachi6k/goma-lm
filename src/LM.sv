`include "LMtop_pkg.sv"
`include "lm_region_pkg.sv"
`include "lm_pma_fetch_gate.sv"
`include "lm_precise_mem.sv"
`include "lm_pmp_arbiter.sv"
`include "lm_sv32_mmu.sv"
`include "lm_sv32_fetch.sv"
`include "lm_sv32_pte_service.sv"
`include "lm_sv32_bus_mux.sv"
`include "lm_pmp_mux.sv"
`include "lm_pmp_mux3.sv"
`include "lm_icache.sv"
`ifdef LM_VIPT_FETCH_STREAM
`include "lm_vipt_fetch_stream.sv"
`endif
`include "lm_icache_barrier.sv"
`include "lm_dcache.sv"
`include "lm_cbo.sv"
`include "lm_branch_target.sv"
`include "rf_2r1w.sv"
module LM
    #(parameter logic [31:0] RESET_VECTOR = 32'h80000000,
      parameter bit          ENABLE_BEXT = 1,
      parameter bit          ENABLE_ZICOND = 1,
      parameter bit          ENABLE_AEXT = 1,
      parameter bit          ENABLE_UMODE = 0,
      parameter bit          ENABLE_PRECISE_MEMORY = 0,
      parameter bit          ENABLE_SMODE = 0,
      parameter bit          ENABLE_PMP = 0,
      parameter bit          ENABLE_SV32 = 0,
      parameter bit          ENABLE_ICACHE = 0,
      parameter int unsigned ICACHE_SET_BITS = LMtop_pkg::DEFAULT_ICACHE_SET_BITS,
      parameter bit          ENABLE_DCACHE = 0,
      parameter bit          ENABLE_ZICBOM = 0,
      parameter int unsigned DCACHE_SET_BITS = 6,
      parameter bit          EXTERNAL_TIME = 0,
      parameter bit          ENABLE_PMA = 0,
      parameter bit          ENABLE_BTB  = 1,
      parameter int unsigned BTB_ENTRIES = LMtop_pkg::DEFAULT_BTB_ENTRIES,
      parameter int unsigned BTB_TAG_W   = 0,
      parameter int unsigned RAS_RET_SIG_W = 12,
      parameter bit          IMMEDIATE_EX_REDIRECT = !ENABLE_PRECISE_MEMORY && !ENABLE_SMODE,
      parameter int unsigned LSU_STOREBUF_DEPTH = 4,
      parameter logic [31:0] LSU_FORWARD_BASE = 32'h8000_0000,
      parameter logic [31:0] LSU_FORWARD_MASK = 32'hFFE0_0000,
      parameter logic [31:0] LSU_EX_DIRECT_EXCLUDE_BASE = 32'h0000_0000,
      parameter logic [31:0] LSU_EX_DIRECT_EXCLUDE_MASK = 32'h0000_0000,
      parameter logic [31:0] LSU_ROUTE_BASE = 32'h0000_0000,
      parameter logic [31:0] LSU_ROUTE_MASK = 32'h0000_0000,
      parameter logic [31:0] ATOMIC_BASE = LSU_FORWARD_BASE,
      parameter logic [31:0] ATOMIC_MASK = LSU_FORWARD_MASK,
      parameter bit          ATOMIC_REGION2_ENABLE = 0,
      parameter logic [31:0] ATOMIC_REGION2_BASE = 32'h0000_0000,
      parameter logic [31:0] ATOMIC_REGION2_MASK = 32'h0000_0000,
      parameter lm_region_pkg::region_map_t REGIONS = lm_region_pkg::legacy_map(
          LSU_FORWARD_BASE, LSU_FORWARD_MASK,
          LSU_EX_DIRECT_EXCLUDE_BASE, LSU_EX_DIRECT_EXCLUDE_MASK,
          LSU_ROUTE_BASE, LSU_ROUTE_MASK, ATOMIC_BASE, ATOMIC_MASK,
          ATOMIC_REGION2_ENABLE, ATOMIC_REGION2_BASE, ATOMIC_REGION2_MASK,
          LSU_FORWARD_BASE, LSU_FORWARD_MASK),
      // Platforms may suppress D-cache allocation in otherwise cacheable RAM.
      parameter lm_region_pkg::region_map_t DCACHE_REGIONS = REGIONS,
      parameter bit          EARLY_BRANCH_RECOVERY = ENABLE_UMODE && !ENABLE_SMODE && !ENABLE_PRECISE_MEMORY,
      // Select the EX adder for non-precise M/U-mode configurations.
      parameter bit          EX_LDST_ADDRESS = 1,
      parameter bit          EX_JALR_TARGET = 1,
      // Set to zero when instruction responses always follow acceptance.
      parameter bit          ALLOW_ZERO_LATENCY_IF_RESPONSE = 1,
      parameter bit          ENABLE_MEXT = 1,
      parameter bit          ENABLE_ZMMUL = 0,
      parameter bit          ENABLE_RAS = 1,
      parameter bit          MINIMAL_CSR = 0,
      parameter bit          LOCAL_RAM_1CYCLE = 0,
      parameter bit          ENABLE_ZBA = ENABLE_BEXT,
      // P draft 0.61: PADD.H, PMULH.H, PSRLI.H, SATI, PACK and xsat/xcsr.
      parameter bit          ENABLE_PEXT_SMALL_DSP = 0,
      parameter bit          ENABLE_ZILX = 0,
      parameter bit          ENABLE_ZBB = ENABLE_BEXT,
      parameter bit          ENABLE_ZBS = ENABLE_BEXT)
    (
     // Instruction request channel
     output logic [31:0] iaddr,    // instruction fetch byte address
`ifdef LM_VIPT_FETCH_PIPELINE
     output lm_region_pkg::request_attr_t iregion,
`endif
     output logic        ireq,     // instruction request valid
     input  logic        iready,   // instruction request accepted (ireq && iready)

     // Instruction response channel
     input  logic [31:0] irdata,   // fetched instruction data
     input  logic        irvalid,  // instruction response valid
     input  logic        ierror,   // instruction access error, valid with irvalid

     // Data request channel
     output logic [31:0] daddr,    // data access byte address
     output lm_region_pkg::request_attr_t dregion,
     output logic [3:0]  dstrb,    // byte lane strobe
     output logic [31:0] dwdata,   // data write data
     output logic        dwrite,   // 1=write, 0=read
     output logic        dreq,     // data request valid
     input  logic        dready,   // data request accepted (dreq && dready)

     // Data response channel
     // Responses are ordered.  A response for a request must arrive no earlier
     // than the cycle after its dreq && dready acceptance; a same-cycle response
     // for the newly accepted request is not supported.  A response for an older
     // request may coincide with acceptance of a newer request.
     input  logic [31:0] drdata,   // read data (valid when drvalid=1)
     input  logic        drvalid,  // data response valid (read data / write complete)
     input  logic        derror,   // access error (valid only when drvalid=1)

     output logic        atomic_lock_req,
     input  logic        atomic_lock_gnt,
     input  logic        reservation_snoop_valid,
     input  logic [31:0] reservation_snoop_addr,
     input  logic [3:0]  reservation_snoop_strb,
     input  logic        external_write_pending,

     // Interrupt interface
     input  logic        mtime_irq, // timer interrupt pending
     input  logic        mexternal_irq, // synchronous machine external interrupt level
     input  logic        msoftware_irq,
     input  logic        sexternal_irq,
     input  logic [63:0] mtime_value,
     output logic        mtime_stop,

     // Debug interface
     input  logic        debug_req,          // debug halt request (level)
     input  logic [31:0] dm_halt_addr,       // debug entry PC (halt address)
     input  logic [31:0] dm_exception_addr,  // debug exception PC
     output logic        debug_halted,       // high while core is in debug mode
     output logic        debug_resuming,     // 1-cycle pulse on dret execution

     input logic         clk,
     input logic         rst
     );

    initial begin
        if (LOCAL_RAM_1CYCLE && (ENABLE_PRECISE_MEMORY || ENABLE_AEXT))
            $fatal(1, "LM: local RAM requires non-precise memory without AMOs");
        if (MINIMAL_CSR && (ENABLE_UMODE || ENABLE_PMP))
            $fatal(1, "LM: minimal CSRs require machine-only execution without PMP");
        if (ENABLE_SMODE && (!ENABLE_UMODE || !ENABLE_PRECISE_MEMORY))
            $fatal(1, "LM: S-mode requires U-mode and precise memory completion");
        if (ENABLE_SV32 && (!ENABLE_SMODE || !ENABLE_PMP || !ENABLE_PMA))
            $fatal(1, "LM: Sv32 requires S/U, precise memory, PMP and PMA");
        if (ENABLE_ICACHE && !ENABLE_PMP)
            $fatal(1, "LM: I-cache requires PMP, PMA and precise S/U execution");
        if (ENABLE_DCACHE && !ENABLE_SV32)
            $fatal(1, "LM: D-cache requires the precise Sv32 memory boundary");
        if ((LSU_ROUTE_BASE & ~LSU_ROUTE_MASK) != 0)
            $fatal(1, "LM: non-canonical route base");
        if (ENABLE_ZICBOM && !(ENABLE_SV32 && ENABLE_PRECISE_MEMORY && ENABLE_PMP && ENABLE_PMA))
            $fatal(1, "LM: Zicbom requires Sv32, precise memory, PMP and PMA");
        if (!lm_region_pkg::valid_map(REGIONS))
            $fatal(1, "LM: noncanonical or invalid region configuration");
    end

    // Signal declaration
    logic [31:0]         ex_brtgtpc;
    logic                ex_brflush;

    logic                cm_flushpipe;
    logic                cm_owned_flush;
    logic [31:0]         cm_flushedpc;

    // mm_cmvld: commit valid at MM stage (EX+1), used in id_csr_hazard and mm_flushpending
    // mm_flushpending: raised when the MM-stage instruction will cause a CM flush (exception/IRQ);
    //   stalls EX dispatch to prevent younger instructions from escaping before the flush fires.
    logic                mm_cmvld;
    logic                mm_flushpending;
    logic                mm_irq_candidate;

    logic                cm_excp_vld;
    logic                cm_excp_int;
    logic [3:0]          cm_excp_code;
    // cm_retire_valid: minstret auto-increment pulse only.
    // Sole consumer: .instret port of csr.sv (minstret += 1).
    // Not used for pipeline control, flush, stall, or GPR writeback.
    logic                cm_retire_valid, cm_commit_valid;
    logic                cm_store_commit;

    // Declare cross-stage inputs before generated memory instances. Gowin
    // otherwise creates undriven implicit local nets for forward references
    // inside nested generate scopes, despite successful Verilator elaboration.
    logic ex_amoinst, ex_idone, ex_amo_busy, nn_pma_drained;
    logic ex_exvld, ex_stinst, nn_lsu_stores_pending;

    // Signals sampled by ID branch recovery.
    // ID Stage
    logic        id_rs1busy;
    logic        id_rs2busy;
    logic [31:0] id_gpr0;
    logic [31:0] id_gpr1;
    // EX Stage
    logic           ex_dstvld;
    logic [4:0]  ex_aldst;
    // EB Stage
    logic        eb_mldone;
    logic [4:0]  eb_mldst;
    // MM Stage
    logic        mm_alfwdwren;
    logic [4:0]  mm_aldst;
    logic        mm_lddone;
    logic [4:0]  mm_lddst;
    logic [31:0] mm_alfwddata;
    logic [31:0] ex_aop, ex_lsaddr;
    logic [1:0] csr_exec_priv, csr_data_priv;
    logic csr_sum, csr_mxr;
    wire ex_pmp_start;

    // Opt-in precise memory ownership and instruction-boundary events.
    logic nn_precise_active, nn_precise_busy, nn_precise_done, nn_precise_fault;
    logic [31:0] nn_precise_result;
    logic nn_precise_older_done, id_precise_memory, id_precise_stall;
    logic nn_boundary_valid, nn_boundary_take_debug, nn_boundary_take_irq;
    logic nn_boundary_ready, nn_admission_boundary;
    logic [31:0] nn_boundary_pc, nn_event_pc;
    logic cm_precise_memory, cm_mem_post_debug, cm_precise_writeback;
    logic [31:0] mm_precise_result, cm_precise_result;
    logic [31:0] csr_exception_pc, csr_debug_entry_pc;
    logic id_data_stream, ex_data_stream, mm_data_stream, cm_data_stream;
    logic mm_data_retry, cm_data_retry, mm_stream_load_hit;
    logic mm_cancel_stream_rd;
    logic mm_slot_valid, cm_slot_valid, mm_store_valid, mm_store_take, nn_dc_stream_store_hit;
    logic nn_external_store_ready, mm_writeback_store;
    logic nn_store_ready, nn_store_reply, wb_stream_store, wb_store_wait, wb_store_fault;
    logic [3:0] mm_store_strb;
    logic [31:0] mm_store_wdata;
    logic [31:0] mm_stream_result;
    logic mm_stream_machine;
    wire id_serial_memory = id_precise_memory && !id_data_stream;
`ifdef LM_VIPT_DATA_PIPELINE
    localparam bit DATA_STREAM = ENABLE_PRECISE_MEMORY && ENABLE_PMP && ENABLE_SV32 &&
                                 ENABLE_DCACHE && DCACHE_SET_BITS <= 7;
    logic nn_dtlb_hit, nn_dtlb_level, nn_dc_stream_hit;
    logic [21:0] nn_dtlb_ppn;
    logic [7:0] nn_dtlb_flags;
    logic [31:0] mm_data_pa, nn_dc_stream_data;
    logic [3:0] nn_dc_line_rights;
`else
    localparam bit DATA_STREAM = 1'b0;
`endif
`ifdef LM_VIPT_STORE_PIPELINE
    localparam bit STREAM_STORES = DATA_STREAM;
`else
    localparam bit STREAM_STORES = 1'b0;
`endif
`ifdef LM_DCACHE_WRITEBACK
    localparam bit DCACHE_WRITEBACK = STREAM_STORES;
`else
    localparam bit DCACHE_WRITEBACK = 1'b0;
`endif
`ifdef LM_VIPT_MEMORY_OVERLAP
    localparam bit MEMORY_OVERLAP = STREAM_STORES;
`else
    localparam bit MEMORY_OVERLAP = 1'b0;
`endif

    // These instructions have no outstanding execution unit, CSR write or
    // memory transaction to unwind if an older cache lookup must replay.
`ifdef LM_VIPT_LOAD_FORWARD
    localparam bit LOAD_FORWARD = MEMORY_OVERLAP;
`else
    localparam bit LOAD_FORWARD = 1'b0;
`endif
    function automatic logic replayable_integer(input logic [31:0] insn);
        case (insn[6:0])
            7'b0010011, 7'b0110111, 7'b0010111,  // OP-IMM, LUI, AUIPC
            7'b1100011, 7'b1101111, 7'b1100111: return 1'b1; // branch, JAL, JALR
            7'b0110011: return insn[31:25] != 7'b0000001; // OP, excluding M
            default: return 1'b0;
        endcase
    endfunction
    logic ex_precise_start;
    logic ex_pmp_wait, ex_pmp_update_wait;
    logic nn_pmp_data_ready, nn_pmp_data_done, nn_pmp_data_busy;
    logic nn_pmp_data_allow, nn_pmp_data_reachable;
    logic cm_pmp_sync, cm_satp_sync, cm_control_wb_allow;
    logic ex_mmu_wait, ex_mmu_sync_wait, ex_mmu_needed;
    logic nn_mmu_flush, nn_mmu_flush_ready, nn_mmu_sync_done, nn_mmu_walk_busy;
    logic [1:0] nn_mmu_req, nn_mmu_ready, nn_mmu_busy, nn_mmu_valid, nn_mmu_consume;
    logic if_ready_pc;
    logic [1:0][31:0] nn_mmu_va;
    logic [1:0][33:0] nn_mmu_pa;
    logic [1:0] nn_mmu_page_fault, nn_mmu_access_fault, nn_mmu_cancelled;
    logic nn_mmu_data_ok, ex_mmu_data_fault, ex_mmu_data_page_fault;
    logic [31:0] csr_satp;
    logic [2:0] csr_menvcfg_cbo, csr_senvcfg_cbo;
    logic nn_ptw_req, nn_ptw_ready, nn_ptw_valid, nn_ptw_error, nn_pte_busy;
    logic [33:0] nn_ptw_address;
    logic [31:0] nn_ptw_data, nn_pte_bus_address;
    logic nn_pte_check_req, nn_pte_check_ready, nn_pte_check_valid, nn_pte_check_consume;
    logic nn_pte_check_allow, nn_pte_check_reachable;
    logic [33:0] nn_pte_check_address;
    localparam bit PTW_THROUGH_DCACHE = ENABLE_SV32 && ENABLE_DCACHE && DCACHE_WRITEBACK;
    logic [31:0] nn_pte_read_data;
    logic nn_pte_read_error, nn_cache_pte_owner;
    if (!PTW_THROUGH_DCACHE) assign nn_cache_pte_owner = 1'b0;
    if (!PTW_THROUGH_DCACHE) begin : gen_pte_external_data
        assign nn_pte_read_data = drdata;
        assign nn_pte_read_error = derror;
    end
    logic nn_pte_bus_req, nn_pte_bus_ready, nn_pte_bus_valid;
    lm_region_pkg::request_attr_t nn_pte_bus_region;
    logic [1:0] nn_sv32_bus_busy;
    logic nn_demand_ready, nn_demand_valid;
    logic [31:0] ex_physical_lsaddr, ex_physical_amoaddr;

    // Debug Mode state
    logic                debug_mode;

    logic [31:0]         nn_rstvec = RESET_VECTOR;

    // IFU -> ID skid input.  This ready/valid boundary is intentionally
    // decoupled from ID issue so load-response hazards do not feed back into
    // fetch credit in the same cycle.
    logic [31:0]         id_fetch_icode;
    logic                id_fetch_vld;
    logic                id_fetch_rdy;
    logic [31:0]         id_fetch_instpc;
    logic                id_fetch_btb_pred_taken;
    logic [31:0]         id_fetch_btb_pred_target;
    logic                id_fetch_ifault;
    logic                id_fetch_ipage_fault;

    typedef struct packed {
        logic [4:0] hazards;
        logic        ipage_fault;
        logic        ifault;
        logic [31:0] icode;
        logic [31:0] instpc;
        logic        btb_pred_taken;
        logic [31:0] btb_pred_target;
    } id_fetch_t;

    // Hazard metadata is above the fault bits and stays with every instruction.
    localparam int unsigned ID_FETCH_WIDTH = $bits(id_fetch_t);
    id_fetch_t           id_fetch_data;
    logic [ID_FETCH_WIDTH-1:0] id_data;
    id_fetch_t           id_fields;

    // ID skid output
    logic [31:0]         id_icode;
    logic                id_vld;
    logic [31:0]         id_instpc;
    logic                id_ifault, ex_ifault;
    logic                id_ipage_fault, ex_ipage_fault;
    logic                id_btb_pred_taken;
    logic [31:0]         id_btb_pred_target;

    logic                id_issue;
    logic                id_div_stall, id_branch_stall;
    logic                id_dpvld;

    // An ID redirect and its recorded prediction must describe the same instruction.
    logic                id_brpred;
    logic                id_brpred_fetch;
    logic [31:0]         id_brpredtgt;   // PC-relative target: id_instpc + id_imm
    logic [31:0]         id_fetch_redirect_pc;
    logic                id_brpred_aligned;
    logic                id_pred_taken;
    logic [31:0]         id_pred_target;

    // EX-stage branch flush target (misprediction recovery PC)
    logic [31:0]         ex_brflush_tgt;
    logic                ex_btb_upd_valid;
    logic [31:0]         id_btb_prefetch_update_pc;
    logic                ex_btb_upd_tgtvld;
    logic                ex_ras_call_valid;
    logic                ex_ras_ret_valid;

    // ID decode signals used by earlier pipeline sections.
    LMtop_pkg::rvdec_t id_rvdec;
    logic   id_condbrdp;
    logic   id_jaldp;

    // EX execution and memory signals used by earlier pipeline sections.
    logic        ex_ldinst;
    logic        ex_dvinst;
    logic        ex_ilinst;
    logic [31:0] ex_icode;
    logic [31:0] ex_instpc;
    logic [31:0] ex_bop;
    logic ex_sv32_sync_encoding;
    logic [2:0]     ex_funct3;
    logic           ex_ls_mm_stall;
    logic           ex_pma_ordered, ex_pma_fence;
    logic ex_amo_lr;
    logic           ex_amo_ma;
    logic           ex_amo_done;
    logic           ex_amo_fault;
    logic [31:0]    ex_amo_result;
    logic           ex_dvwb_stall;
    logic           ex_btb_upd_taken;
    logic [31:0] ex_next_pc;
    logic        eb_mlvld;
    logic [31:0] eb_mldata;
    logic        eb_hisel;    // 1 = upper-half (MULH/MULHU/MULHSU); 0 = lower (MUL)
    logic        ex_mlinstvld;
    logic        ex_dvdone;
    logic        ex_dvdonePP;
    logic [4:0]  ex_dvdst;
    logic        ex_dvinstvld;
    logic        ex_lsinstvld;
    logic        ex_lsma;

    // Memory response and shared ordering signals used by earlier pipeline sections.
    logic           nn_pma_order_pending;
    logic        mm_st_resp_pending;
    logic        nn_lsu_loads_pending;

    // CM exceptions and retirement signals used by earlier pipeline sections.
    logic        cm_pma_data_fault, cm_pma_inst_fault;
    logic        cm_lsma;
    logic        cm_amo_access_fault;
    logic        cm_iama;
    logic        cm_cmvld;
    logic        cm_mret;
    logic        cm_sret;
    logic        cm_sfence_vma;
    logic cm_irq_eligible;
    logic cm_exception;
    logic cm_rvtcnl_dstv;
    logic cm_rvtcnl_ex;
    logic [31:0] cm_mtval;
    logic [3:0] cm_sync_excp_code;

    // WB results and hazards signals used by earlier pipeline sections.
    logic        wb_csdone;
    logic [31:0] wb_csdata;
    logic        wb_cs_instret, wb_cs_instreth;
    logic        wb_query_load_busy;

    // CSR execution checks signals used by earlier pipeline sections.
    logic        csr_is_user_priv;
    logic        csr_counter_illegal;
    logic        csr_tvm, csr_tsr, csr_tw;

    // Instruction Fetch Unit (IA stage, IF stage, instruction buffer)
    logic if_req, if_ready, if_rvalid, if_error;
    logic if_page_fault;
    logic [31:0] if_rdata;
    logic [31:0] if_addr;
    logic [15:0][7:0] csr_pmp_cfg;
    logic [15:0][31:0] csr_pmp_addr;
    logic nn_if_pmp_busy, nn_if_pmp_stop;
    logic nn_icache_busy, nn_icache_invalidate, nn_icache_invalidate_done;
    logic nn_icache_stop, nn_icache_stall;
    logic nn_dc_check_req, nn_dc_check_ready, nn_dc_check_valid, nn_dc_check_consume, nn_dc_check_allow;
    logic [33:0] nn_dc_check_address;
    logic [1:0] nn_dc_check_privilege;
    logic nn_pmp_data_allow_held, nn_pmp_data_reachable_held;
    logic nn_dcache_busy, nn_dc_maint_done, nn_dc_maint_ready, ex_amo_admit;
    logic id_cbo, ex_cbo, ex_cbo_illegal, ex_cbo_wait, ex_cbo_start;
    logic nn_cbo_ready, nn_cbo_busy, nn_cbo_done, nn_cbo_fault;
    logic nn_cbo_cache_req, nn_cbo_cache_invalidate, nn_cbo_cache_consume;
    logic [31:0] nn_cbo_cache_address;
    logic [2:0] nn_cbo_pmp_word;
    logic nn_cbo_pmp_next;
    // RV32 PMP has at least word granularity. Check each aligned word so a
    // legal block may span entries with identical permissions; a synthetic
    // 32-byte load would incorrectly reject such a block as a partial match.
    assign nn_cbo_pmp_next = ex_cbo && !ex_cbo_illegal && nn_pmp_data_done &&
        nn_pmp_data_allow && nn_pmp_data_reachable && nn_cbo_pmp_word != 3'd7;
    always_ff @(posedge clk) begin
        if (rst || !ENABLE_ZICBOM || cm_flushpipe || ex_idone) nn_cbo_pmp_word <= 0;
        else if (nn_cbo_pmp_next) nn_cbo_pmp_word <= nn_cbo_pmp_word + 1'b1;
    end
    function automatic logic is_cbo(input logic [31:0] instruction);
        return ENABLE_ZICBOM && instruction[6:0] == 7'h0f &&
            instruction[14:12] == 3'b010 && instruction[11:7] == 0 &&
            instruction[31:20] <= 12'd2;
    endfunction
    assign id_cbo = is_cbo(id_icode);
    assign ex_cbo = is_cbo(ex_icode);
    // envcfg is checked against execution privilege; MPRV changes only
    // translation/protection privilege. CBIE=01 promotes inval to flush;
    // both invalidate a clean write-through line after older writes drain.
    wire ex_cbo_inval = ex_icode[31:20] == 0;
    wire nn_m_cbo_allowed = ex_cbo_inval ? |csr_menvcfg_cbo[1:0] : csr_menvcfg_cbo[2];
    wire nn_s_cbo_allowed = ex_cbo_inval ? |csr_senvcfg_cbo[1:0] : csr_senvcfg_cbo[2];
    assign ex_cbo_illegal = ex_cbo && !debug_mode && csr_exec_priv != 2'b11 &&
        (!nn_m_cbo_allowed || (csr_exec_priv == 0 && !nn_s_cbo_allowed));
    if (!ENABLE_DCACHE) begin : gen_no_dcache_permission
        assign nn_dc_check_ready = 1'b0;
        assign nn_dc_check_valid = 1'b0;
        assign nn_dc_check_allow = 1'b0;
        assign nn_pmp_data_allow_held = 1'b0;
        assign nn_pmp_data_reachable_held = 1'b0;
    end
    wire [33:0] nn_pmp_data_req_address = ex_cbo ? {nn_mmu_pa[1][33:5], nn_cbo_pmp_word, 2'b0} :
        ENABLE_SV32 ? nn_mmu_pa[1] : {2'b00, ex_amoinst ? ex_aop : ex_lsaddr};
    wire [5:0] nn_mmu_data_req_bytes = ex_cbo ? 6'd1 :
        ex_amoinst ? 6'd4 : (6'd1 << ex_funct3[1:0]);
    wire [5:0] nn_pmp_data_req_bytes = ex_cbo ? 6'd4 : nn_mmu_data_req_bytes;
    wire [2:0] nn_pmp_data_req_access = {1'b0, ex_stinst || (ex_amoinst && !ex_amo_lr),
        ex_cbo || ex_ldinst || (ex_amoinst && ex_icode[31:27] != LMtop_pkg::AMO_OP_SC)};
    logic [33:0] nn_pmp_rsp_address;
    logic [1:0] nn_pmp_rsp_priv;
`ifdef LM_VIPT_FETCH_PIPELINE
`ifdef FPGA_PIPT_ICACHE
    localparam bit USE_EXEC_TAGS = 1'b0;
`else
    localparam bit USE_EXEC_TAGS = ENABLE_PMP && ENABLE_SV32 && ENABLE_ICACHE && ICACHE_SET_BITS <= 7;
`endif
    if (!USE_EXEC_TAGS) assign iregion = lm_region_pkg::decode(iaddr, REGIONS);
`endif
`ifdef LM_VIPT_FETCH_STREAM
    localparam bit FETCH_STREAM = USE_EXEC_TAGS;
    logic nn_stream_cache_ready, nn_stream_touch, nn_stream_way;
    logic [ICACHE_SET_BITS-1:0] nn_stream_set;
    logic [ICACHE_SET_BITS+2:0] nn_stream_word;
    logic [1:0][29-ICACHE_SET_BITS:0] nn_stream_tags;
    logic [1:0][31:0] nn_stream_data;
    logic nn_stream_replay, nn_stream_taken;
    logic [31:0] nn_stream_replay_pc, nn_stream_target;
`else
    localparam bit FETCH_STREAM = 1'b0;
`endif
    logic nn_slow_req, nn_slow_ready, nn_id_prediction_sent, nn_stream_static_taken;
`ifdef LM_VIPT_FETCH_PAGED
    logic nn_itlb_lookup, nn_itlb_hit, nn_itlb_level;
    logic [19:0] nn_itlb_vpn;
    logic [21:0] nn_itlb_ppn;
    logic [7:0] nn_itlb_flags;
`endif
    logic [31:0] nn_slow_pc;
    logic [1:0] nn_slow_priv;
    logic nn_legacy_id_valid, nn_legacy_ifault, nn_legacy_page_fault, nn_legacy_taken;
    logic [31:0] nn_legacy_icode, nn_legacy_pc, nn_legacy_target;
    wire nn_stream_snoop = FETCH_STREAM && (reservation_snoop_valid || external_write_pending);
    if (!FETCH_STREAM) begin : gen_serial_fetch_output
`ifdef LM_VIPT_FETCH_PAGED
        assign nn_itlb_lookup = 1'b0;
        assign nn_itlb_vpn = '0;
`endif
        assign nn_id_prediction_sent = 1'b0;
        assign nn_stream_static_taken = 1'b0;
        assign nn_slow_req = if_req;
        assign nn_slow_pc = if_addr;
        assign nn_slow_priv = csr_exec_priv;
        assign id_fetch_icode = nn_legacy_icode;
        assign id_fetch_vld = nn_legacy_id_valid;
        assign id_fetch_instpc = nn_legacy_pc;
        assign id_fetch_ifault = nn_legacy_ifault;
        assign id_fetch_ipage_fault = nn_legacy_page_fault;
        assign id_fetch_btb_pred_taken = nn_legacy_taken;
        assign id_fetch_btb_pred_target = nn_legacy_target;
    end
`ifdef LM_VIPT_FETCH_STREAM
    if (FETCH_STREAM) begin : gen_stream_fetch
        lm_vipt_fetch_stream #(.SET_BITS(ICACHE_SET_BITS),
                               .IMMEDIATE_EX_REDIRECT(IMMEDIATE_EX_REDIRECT)) stream (
`ifdef LM_VIPT_FETCH_PAGED
            .fetch_lookup(nn_itlb_lookup), .fetch_vpn(nn_itlb_vpn), .fetch_hit(nn_itlb_hit),
            .fetch_level(nn_itlb_level), .fetch_ppn(nn_itlb_ppn), .fetch_flags(nn_itlb_flags),
`endif
            .clk, .rst, .cm_flush(cm_flushpipe), .ex_flush(ex_brflush), .id_redirect(id_brpred_fetch),
            .stop_new(nn_if_pmp_stop || nn_mmu_flush), .snoop(nn_stream_snoop),
            .ia_req(if_req), .ia_bare(csr_exec_priv == 2'b11 || !csr_satp[31]),
            .ia_priv(csr_exec_priv), .ia_pc(if_addr), .ia_pred_taken(nn_stream_taken),
            .ia_pred_target(nn_stream_target), .ia_ready(if_ready), .ia_capacity(if_ready_pc),
            .replay(nn_stream_replay), .replay_pc(nn_stream_replay_pc),
            .cache_ready(nn_stream_cache_ready), .read_word(nn_stream_word),
            .translated_word(nn_mmu_va[0][ICACHE_SET_BITS+4:2]),
            .ram_tags(nn_stream_tags), .ram_data(nn_stream_data),
            .touch(nn_stream_touch), .touch_way(nn_stream_way), .touch_set(nn_stream_set),
            .slow_req(nn_slow_req), .slow_pc(nn_slow_pc), .slow_priv(nn_slow_priv),
            .slow_ready(nn_slow_ready), .slow_valid(if_rvalid), .slow_error(if_error),
            .slow_page_fault(if_page_fault), .slow_data(if_rdata), .id_issue(id_issue),
            .id_prediction_sent(nn_id_prediction_sent), .id_static_taken(nn_stream_static_taken),
            .id_valid(id_fetch_vld), .id_fault(id_fetch_ifault), .id_page_fault(id_fetch_ipage_fault),
            .id_word(id_fetch_icode), .id_pc(id_fetch_instpc), .id_pred_taken(id_fetch_btb_pred_taken),
            .id_pred_target(id_fetch_btb_pred_target)
        );
    end
`endif
    generate
        if (ENABLE_PMP) begin : gen_pmp_fetch
`ifdef LM_VIPT_FETCH_PIPELINE
            localparam bit CACHE_EXEC = USE_EXEC_TAGS;
            logic [1:0] nn_shared_exec;
`else
            localparam bit CACHE_EXEC = 1'b0;
`endif
            logic nn_fetch_query, nn_fetch_consume, nn_shared_allow, nn_shared_reachable;
            logic [1:0] nn_shared_ready, nn_shared_busy, nn_shared_valid;
            logic nn_pmp_match, nn_pmp_partial;
            logic [3:0] nn_pmp_index;
`ifdef LM_VIPT_DATA_PIPELINE
            // Reuse the physical checker's winning entry. Its response and
            // the CSRs are stable through the line-check handshake.
            wire [7:0] line_cfg = csr_pmp_cfg[nn_pmp_index];
            wire m_bypass = !nn_pmp_match || !line_cfg[7];
            wire su_read = nn_pmp_match && line_cfg[0];
            wire su_write = nn_pmp_match && line_cfg[1];
            assign nn_dc_line_rights = nn_pmp_partial ? '0 :
                {m_bypass || su_write, su_write, m_bypass || su_read, su_read};
`endif
            logic nn_data_query, nn_data_consume;
            logic [33:0] nn_data_address, nn_fetch_address;
            logic [5:0] nn_data_bytes;
            logic [1:0] nn_data_priv, nn_fetch_priv;
            logic [2:0] nn_data_access;
            logic nn_gate_req, nn_gate_ready, nn_gate_valid, nn_gate_error, nn_gate_busy;
            logic [31:0] nn_gate_data;
            logic nn_physical_req, nn_physical_ready, nn_physical_valid, nn_physical_error;
            logic [31:0] nn_physical_address, nn_physical_data;
            logic [1:0] nn_physical_priv;
            logic nn_legacy_req;
            logic [31:0] nn_legacy_address;
            logic [1:0] nn_legacy_priv;
            assign nn_physical_req = CACHE_EXEC ? nn_gate_req : nn_legacy_req;
            assign nn_physical_address = CACHE_EXEC ? nn_fetch_address[31:0] : nn_legacy_address;
            assign nn_physical_priv = CACHE_EXEC ? nn_fetch_priv : nn_legacy_priv;
            logic nn_check_query, nn_check_consume;
            logic [33:0] nn_check_address;
            logic [5:0] nn_check_bytes;
            logic [1:0] nn_check_priv;
            if (ENABLE_SV32) begin : gen_translation
                logic [1:0] nn_pre_ready, nn_pre_busy, nn_pre_valid;
                logic nn_front_busy;
                logic nn_word_query, nn_word_ready, nn_word_valid, nn_word_consume;
                logic [33:0] nn_word_address;
                logic [5:0] nn_word_bytes;
                logic [1:0] nn_word_privilege;
                logic [2:0] nn_word_access;
                if (!ENABLE_DCACHE) begin : gen_data_pte_mux
                lm_pmp_mux data_and_pte (
                    .clk(clk), .rst(rst),
                    .req_valid({nn_pte_check_req, ex_pmp_start}), .req_ready(nn_pre_ready),
                    .req_address({nn_pte_check_address, nn_pmp_data_req_address}),
                    .req_bytes({6'd4, nn_pmp_data_req_bytes}),
                    .req_privilege({2'b01, csr_data_priv}),
                    .req_access({3'b001, nn_pmp_data_req_access}),
                    .busy(nn_pre_busy), .rsp_valid(nn_pre_valid),
                    .rsp_ready({nn_pte_check_consume,
                        (ex_idone || nn_cbo_pmp_next) && nn_pmp_data_done}),
                    .check_req(nn_word_query), .check_ready(nn_word_ready),
                    .check_address(nn_word_address), .check_bytes(nn_word_bytes),
                    .check_privilege(nn_word_privilege), .check_access(nn_word_access),
                    .check_valid(nn_word_valid), .check_consume(nn_word_consume)
                );
                end
                assign nn_pmp_data_ready = nn_pre_ready[0];
                if (ENABLE_DCACHE) begin : gen_cached_permission
                    logic nn_word_owned, nn_word_done;
                    logic [2:0] nn_client_ready, nn_client_valid, nn_client_busy;
                    // Consume checker ownership as soon as the word result is
                    // saved. Its architectural owner survives until EX ends;
                    // the cache's subsequent line query can now make progress.
                    always_ff @(posedge clk) begin
                        if (rst) begin
                            nn_word_owned <= 1'b0;
                            nn_word_done <= 1'b0;
                            nn_pmp_data_allow_held <= 1'b0;
                            nn_pmp_data_reachable_held <= 1'b0;
                        end else begin
                            if (ex_pmp_start && nn_pre_ready[0]) nn_word_owned <= 1'b1;
                            if (nn_pre_valid[0]) begin
                                nn_word_done <= 1'b1;
                                nn_pmp_data_allow_held <= nn_shared_allow;
                                nn_pmp_data_reachable_held <= nn_shared_reachable;
                            end
                            if ((ex_idone || nn_cbo_pmp_next) && nn_word_done) begin
                                nn_word_owned <= 1'b0;
                                nn_word_done <= 1'b0;
                            end
                        end
                    end
                    assign nn_pmp_data_busy = nn_word_owned;
                    assign nn_pmp_data_done = nn_word_done;
                    assign nn_pre_ready = nn_client_ready[1:0];
                    assign nn_pre_valid = nn_client_valid[1:0];
                    assign nn_pre_busy = nn_client_busy[1:0];
                    assign nn_dc_check_ready = nn_client_ready[2];
                    assign nn_dc_check_valid = nn_client_valid[2];
                    assign nn_dc_check_allow = nn_shared_allow && nn_shared_reachable;
                    lm_pmp_mux3 data_pte_and_line (
                        .clk(clk), .rst(rst),
                        .req_valid({nn_dc_check_req, nn_pte_check_req, ex_pmp_start}), .req_ready(nn_client_ready),
                        .req_address({nn_dc_check_address, nn_pte_check_address, nn_pmp_data_req_address}),
                        .req_bytes({6'd32, 6'd4, nn_pmp_data_req_bytes}),
                        .req_privilege({nn_dc_check_privilege, 2'b01, csr_data_priv}),
                        .req_access({3'b001, 3'b001, nn_pmp_data_req_access}),
                        .busy(nn_client_busy), .rsp_valid(nn_client_valid),
                        .rsp_ready({nn_dc_check_consume, nn_pte_check_consume, nn_pre_valid[0]}),
                        .check_req(nn_data_query), .check_ready(nn_shared_ready[1]),
                        .check_address(nn_data_address), .check_bytes(nn_data_bytes),
                        .check_privilege(nn_data_priv), .check_access(nn_data_access),
                        .check_valid(nn_shared_valid[1]), .check_consume(nn_data_consume)
                    );
`ifndef SYNTHESIS
                    saved_word_permission: assert property (@(posedge clk) disable iff (rst)
                        nn_word_done |-> nn_word_owned);
                    word_owner_payload: assert property (@(posedge clk) disable iff (rst)
                        nn_word_owned && !ex_idone && !nn_cbo_pmp_next |=>
                            $stable({nn_pmp_data_req_address, nn_pmp_data_req_bytes,
                                     nn_pmp_data_req_access, csr_data_priv}));
                    word_response_once: assert property (@(posedge clk) disable iff (rst)
                        nn_pre_valid[0] |-> nn_word_owned && !nn_word_done);
`endif
                end else begin : gen_uncached_permission
                    assign nn_pmp_data_busy = nn_pre_busy[0];
                    assign nn_pmp_data_done = nn_pre_valid[0];
                    assign nn_data_query = nn_word_query;
                    assign nn_word_ready = nn_shared_ready[1];
                    assign nn_word_valid = nn_shared_valid[1];
                    assign nn_data_address = nn_word_address;
                    assign nn_data_bytes = nn_word_bytes;
                    assign nn_data_priv = nn_word_privilege;
                    assign nn_data_access = nn_word_access;
                    assign nn_data_consume = nn_word_consume;
                end
                assign nn_pte_check_ready = nn_pre_ready[1];
                assign nn_pte_check_valid = nn_pre_valid[1];
                assign nn_pte_check_allow = nn_shared_allow;
                assign nn_pte_check_reachable = nn_shared_reachable;
                assign nn_fetch_address = nn_mmu_pa[0];
                assign nn_if_pmp_busy = nn_front_busy || (!CACHE_EXEC && nn_gate_busy);
                // Both services report busy directly from their owned state.
                // Keep stop/flush barriers; remove only redirect cancellation
                // from this PC hint. Actual admission below stays unchanged.
                if (!FETCH_STREAM) begin : gen_serial_admission
                    assign if_ready = nn_slow_ready;
                    assign if_ready_pc = !nn_front_busy && !nn_mmu_busy[0] &&
                        !nn_if_pmp_stop && !nn_mmu_flush && !rst;
                end
                lm_sv32_fetch fetch (
                    .clk(clk), .rst(rst), .stop_new(nn_if_pmp_stop),
                    .cancel(cm_flushpipe || ex_brflush || id_brpred_fetch || nn_if_pmp_stop || nn_stream_snoop),
                    .if_req(nn_slow_req), .if_ready(nn_slow_ready), .if_privilege(nn_slow_priv),
                    .if_valid(if_rvalid), .if_data(if_rdata), .if_error(if_error),
                    .if_page_fault(if_page_fault), .busy(nn_front_busy),
                    .translate_req(nn_mmu_req[0]), .translate_ready(nn_mmu_ready[0]),
                    .translate_valid(nn_mmu_valid[0]), .translate_consume(nn_mmu_consume[0]),
                    .translate_page_fault(nn_mmu_page_fault[0]),
                    .translate_access_fault(nn_mmu_access_fault[0]),
                    .translate_cancelled(nn_mmu_cancelled[0]),
                    .physical_req(nn_gate_req), .physical_ready(CACHE_EXEC ? nn_physical_ready : nn_gate_ready),
                    .physical_privilege(nn_fetch_priv),
                    .physical_valid(CACHE_EXEC ? nn_physical_valid : nn_gate_valid),
                    .physical_data(CACHE_EXEC ? nn_physical_data : nn_gate_data),
                    .physical_error(CACHE_EXEC ? nn_physical_error : nn_gate_error)
                );
            end else begin : gen_bare
                assign nn_data_query = ex_pmp_start;
                assign nn_data_address = nn_pmp_data_req_address;
                assign nn_data_bytes = nn_pmp_data_req_bytes;
                assign nn_data_priv = csr_data_priv;
                assign nn_data_access = nn_pmp_data_req_access;
                assign nn_data_consume = ex_idone && nn_pmp_data_done;
                assign nn_pmp_data_ready = nn_shared_ready[1];
                assign nn_pmp_data_busy = nn_shared_busy[1];
                assign nn_pmp_data_done = nn_shared_valid[1];
                assign nn_fetch_address = {2'b00, if_addr};
                assign nn_fetch_priv = csr_exec_priv;
                assign nn_gate_req = if_req;
                assign if_ready = nn_gate_ready;
                assign if_rvalid = nn_gate_valid;
                assign if_rdata = nn_gate_data;
                assign if_error = nn_gate_error;
                assign nn_if_pmp_busy = nn_gate_busy;
            end
            lm_pmp_arbiter #(
`ifdef LM_VIPT_FETCH_PIPELINE
                .PARALLEL(CACHE_EXEC),
`endif
                .PREFETCH_ENTRY(ENABLE_SV32)) protection (
                .clk(clk), .rst(rst), .pmp_cfg(csr_pmp_cfg), .pmp_addr(csr_pmp_addr),
                .req_valid({nn_data_query, nn_check_query}), .req_ready(nn_shared_ready),
                .req_address({nn_data_address, nn_check_address}),
                .req_bytes({nn_data_bytes, nn_check_bytes}),
                .req_priv({nn_data_priv, nn_check_priv}),
                .req_access({nn_data_access, 3'b100}),
                .busy(nn_shared_busy), .rsp_valid(nn_shared_valid),
                .rsp_ready({nn_data_consume, nn_check_consume}),
                .rsp_allow(nn_shared_allow), .rsp_reachable32(nn_shared_reachable),
`ifdef LM_VIPT_FETCH_PIPELINE
                .rsp_exec(nn_shared_exec),
`endif
                .rsp_match(nn_pmp_match), .rsp_index(nn_pmp_index), .rsp_partial(nn_pmp_partial),
                .rsp_address(nn_pmp_rsp_address), .rsp_priv(nn_pmp_rsp_priv),
                .rsp_bytes(), .rsp_access()
            );
            assign nn_pmp_data_allow = ENABLE_DCACHE ? nn_pmp_data_allow_held : nn_shared_allow;
            assign nn_pmp_data_reachable = ENABLE_DCACHE ? nn_pmp_data_reachable_held : nn_shared_reachable;
            lm_pmp_fetch_gate #(.REGIONS(REGIONS), .EXTERNAL_CHECKER(1'b1),
                               .CANCEL_ON_ACCEPT(ENABLE_SV32)) gate (
                .clk(clk), .rst(rst),
                .pmp_cfg(csr_pmp_cfg), .pmp_addr(csr_pmp_addr),
                .stop_new(ENABLE_SV32 ? 1'b0 : nn_if_pmp_stop),
                .cancel(cm_flushpipe || ex_brflush || id_brpred_fetch || (ENABLE_SV32 && nn_if_pmp_stop)),
                .if_addr(nn_fetch_address), .if_priv(nn_fetch_priv), .if_req(nn_gate_req && !CACHE_EXEC),
                .if_ready(nn_gate_ready), .if_rdata(nn_gate_data), .if_rvalid(nn_gate_valid),
                .if_error(nn_gate_error), .busy(nn_gate_busy),
                .bus_req(nn_legacy_req), .bus_addr(nn_legacy_address),
                .bus_priv(nn_legacy_priv), .bus_ready(nn_physical_ready),
                .bus_rdata(nn_physical_data), .bus_rvalid(nn_physical_valid && !CACHE_EXEC), .bus_error(nn_physical_error),
                .check_req(nn_fetch_query), .check_consume(nn_fetch_consume),
                .check_ready(nn_shared_ready[0]), .check_busy(nn_shared_busy[0]),
                .check_valid(nn_shared_valid[0]), .check_allow(nn_shared_allow),
                .check_reachable(nn_shared_reachable), .check_address(nn_pmp_rsp_address)
            );
            if (ENABLE_ICACHE) begin : gen_icache
                logic nn_line_query, nn_line_consume, nn_line_owner;
                logic [33:0] nn_line_address;
                logic [1:0] nn_line_priv;
                assign nn_check_query = nn_fetch_query || nn_line_query;
                assign nn_check_consume = nn_fetch_consume || nn_line_consume;
                assign nn_check_address = nn_line_query ? nn_line_address : nn_fetch_address;
`ifdef LM_VIPT_FETCH_PIPELINE
                logic nn_word_check;
                lm_region_pkg::request_attr_t nn_cache_region;
`ifdef LM_VIPT_FETCH_STREAM
                assign nn_stream_cache_ready = nn_physical_ready;
`endif
                if (CACHE_EXEC) assign iregion = nn_cache_region;
                assign nn_check_bytes = nn_line_query && !nn_word_check ? 6'd32 : 6'd4;
`else
                assign nn_check_bytes = nn_line_query ? 6'd32 : 6'd4;
`endif
                assign nn_check_priv = nn_line_query ? nn_line_priv : nn_fetch_priv;
                always_ff @(posedge clk) begin
                    if (rst) nn_line_owner <= 1'b0;
                    else if (nn_line_query && nn_shared_ready[0]) nn_line_owner <= 1'b1;
                    else if (nn_line_consume) nn_line_owner <= 1'b0;
                end
`ifdef FPGA_PIPT_ICACHE
                lm_icache #(.SET_BITS(ICACHE_SET_BITS), .REGIONS(REGIONS)) cache (
`else
                // With 32-byte lines, at most seven set bits fit within every
                // Sv32 page. The translator holds this owner's VA during ITLB
                // lookup, page walking and the physical word-protection check.
                lm_icache #(.SET_BITS(ICACHE_SET_BITS), .REGIONS(REGIONS),
`ifdef LM_VIPT_FETCH_PIPELINE
                            .EXEC_TAGS(CACHE_EXEC),
`ifdef LM_VIPT_FETCH_STREAM
                            .STREAM(FETCH_STREAM),
`endif
`endif
                            .VIRTUAL_INDEX(ENABLE_SV32 && ICACHE_SET_BITS <= 7)) cache (
`endif
                    .clk(clk), .rst(rst),
                    .cancel(cm_flushpipe || ex_brflush || id_brpred_fetch || nn_if_pmp_stop || nn_stream_snoop),
                    .invalidate(nn_icache_invalidate || reservation_snoop_valid || (CACHE_EXEC && cm_pmp_sync)),
                    .external_write_pending(external_write_pending),
                    .invalidate_done(nn_icache_invalidate_done), .busy(nn_icache_busy),
`ifdef LM_VIPT_FETCH_PIPELINE
`ifdef LM_VIPT_FETCH_STREAM
                    .stream_tags(nn_stream_tags), .stream_data(nn_stream_data),
                    .stream_touch(nn_stream_touch), .stream_way(nn_stream_way), .stream_set(nn_stream_set),
`endif
                    .if_pa_reachable(nn_fetch_address[33:32] == 0), .check_exec(nn_shared_exec),
                    .check_word(nn_word_check), .bus_region(nn_cache_region),
`endif
                    .if_req(nn_physical_req), .if_addr(nn_physical_address), .if_priv(nn_physical_priv),
`ifndef FPGA_PIPT_ICACHE
`ifdef LM_VIPT_FETCH_STREAM
                    .virtual_word(FETCH_STREAM ? nn_stream_word : nn_mmu_va[0][ICACHE_SET_BITS+4:2]),
`else
                    .virtual_word(nn_mmu_va[0][ICACHE_SET_BITS+4:2]),
`endif
`endif
                    .if_ready(nn_physical_ready), .if_rvalid(nn_physical_valid),
                    .if_rdata(nn_physical_data), .if_error(nn_physical_error),
                    .check_req(nn_line_query), .check_address(nn_line_address), .check_priv(nn_line_priv),
                    .check_ready(nn_shared_ready[0]),
                    .check_valid(nn_shared_valid[0] && nn_line_owner),
                    .check_allow(nn_shared_allow && nn_shared_reachable), .check_consume(nn_line_consume),
                    .bus_req(ireq), .bus_addr(iaddr), .bus_ready(iready),
                    .bus_rvalid(irvalid), .bus_rdata(irdata), .bus_error(ierror),
                    .event_hit(), .event_miss(), .event_fill(), .event_bypass()
                );
`ifndef SYNTHESIS
                fetch_query_exclusive: assert property (@(posedge clk) disable iff (rst)
                    !(nn_fetch_query && nn_line_query) && !(nn_fetch_consume && nn_line_consume));
                line_result_matches_owner: assert property (@(posedge clk) disable iff (rst)
                    nn_line_consume |-> nn_pmp_rsp_address == nn_line_address &&
                                        nn_pmp_rsp_priv == nn_line_priv);
`endif
            end else begin : gen_uncached
                assign nn_check_query = nn_fetch_query;
                assign nn_check_consume = nn_fetch_consume;
                assign nn_check_address = nn_fetch_address;
                assign nn_check_bytes = 6'd4;
                assign nn_check_priv = nn_fetch_priv;
                assign ireq = nn_physical_req;
                assign iaddr = nn_physical_address;
                assign nn_physical_ready = iready;
                assign nn_physical_valid = irvalid;
                assign nn_physical_data = irdata;
                assign nn_physical_error = ierror;
            end
        end else if (ENABLE_PMA) begin : gen_pma_fetch
            assign iaddr = if_addr;
            assign nn_if_pmp_busy = 1'b0;
            lm_pma_fetch_gate #(.REGIONS(REGIONS), .ENABLE_PRECISE_MEMORY(ENABLE_PRECISE_MEMORY)) gate (
                .clk(clk), .rst(rst), .if_addr(if_addr), .if_req(if_req),
                .if_ready(if_ready), .if_rdata(if_rdata), .if_rvalid(if_rvalid),
                .bus_req(ireq), .bus_ready(iready),
                .bus_rdata(irdata), .bus_rvalid(irvalid),
                .bus_error(ierror), .if_error(if_error)
            );
        end else begin : gen_legacy_fetch
            assign iaddr = if_addr;
            assign nn_if_pmp_busy = 1'b0;
            assign ireq = if_req;
            assign if_ready = iready;
            assign if_rdata = irdata;
            assign if_rvalid = irvalid;
            assign if_error = ENABLE_PRECISE_MEMORY && ierror;
        end
    endgenerate
    assign ex_mmu_needed = ENABLE_SV32 && !ex_data_stream && ex_exvld && !ex_ifault && !ex_ilinst &&
        (((ex_ldinst || ex_stinst) && !ex_lsma) || (ex_amoinst && !ex_amo_ma) ||
         (ex_cbo && !ex_cbo_illegal));
    assign ex_mmu_wait = ex_mmu_needed && !nn_mmu_valid[1];
    assign nn_mmu_data_ok = !ENABLE_SV32 || (nn_mmu_valid[1] &&
        !nn_mmu_page_fault[1] && !nn_mmu_access_fault[1] && !nn_mmu_cancelled[1]);
    assign ex_mmu_data_fault = ENABLE_SV32 && nn_mmu_valid[1] &&
        (nn_mmu_page_fault[1] || nn_mmu_access_fault[1]);
    assign ex_mmu_data_page_fault = ENABLE_SV32 && nn_mmu_valid[1] && nn_mmu_page_fault[1];
    assign ex_physical_lsaddr = ENABLE_SV32 ? nn_mmu_pa[1][31:0] : ex_lsaddr;
    assign ex_physical_amoaddr = ENABLE_SV32 ? nn_mmu_pa[1][31:0] : ex_aop;
    if (ENABLE_SV32) begin : gen_sv32
        assign nn_mmu_req[1] = ex_mmu_needed && !nn_mmu_busy[1] && !cm_flushpipe && !mm_flushpending;
        assign nn_mmu_consume[1] = nn_mmu_valid[1] && (ex_idone || !ex_exvld);
        lm_sv32_mmu #(.PIPE_FETCH(FETCH_STREAM), .PIPE_DATA(DATA_STREAM)) mmu (
`ifdef LM_VIPT_DATA_PIPELINE
            .data_lookup(ex_data_stream && ex_exvld && !wb_store_wait && csr_satp[31] && csr_data_priv != 2'b11),
            .data_vpn(ex_lsaddr[31:12]), .data_hit(nn_dtlb_hit), .data_level(nn_dtlb_level),
            .data_ppn(nn_dtlb_ppn), .data_flags(nn_dtlb_flags),
`endif
`ifdef LM_VIPT_FETCH_PAGED
            .fetch_lookup(nn_itlb_lookup), .fetch_vpn(nn_itlb_vpn), .fetch_hit(nn_itlb_hit),
            .fetch_level(nn_itlb_level), .fetch_ppn(nn_itlb_ppn), .fetch_flags(nn_itlb_flags),
`endif
            // Fetch admission already applies nn_if_pmp_stop in its adapter.
            // A younger ID synchronization must not stop an older EX data
            // owner. flush_valid stops both channels once the sync reaches EX.
            .clk(clk), .rst(rst), .stop_new(1'b0),
            .flush_valid(nn_mmu_flush), .flush_ready(nn_mmu_flush_ready),
            .cancel({cm_flushpipe, cm_flushpipe || ex_brflush || id_brpred_fetch || nn_if_pmp_stop || nn_stream_snoop}),
            .req_valid(nn_mmu_req), .req_ready(nn_mmu_ready),
            .req_va({(ex_amoinst || ex_cbo) ? ex_aop : ex_lsaddr, nn_slow_pc}), .satp(csr_satp),
            .req_privilege({csr_data_priv, nn_slow_priv}),
            .req_access({nn_pmp_data_req_access, 3'b100}), .sum(csr_sum), .mxr(csr_mxr),
            .busy(nn_mmu_busy), .rsp_valid(nn_mmu_valid), .rsp_ready(nn_mmu_consume),
            .rsp_va(nn_mmu_va), .rsp_pa(nn_mmu_pa), .rsp_page_fault(nn_mmu_page_fault),
            .rsp_access_fault(nn_mmu_access_fault), .rsp_cancelled(nn_mmu_cancelled),
            .walk_busy(nn_mmu_walk_busy), .mem_req(nn_ptw_req), .mem_address(nn_ptw_address),
            .mem_privilege(), .mem_access(), .mem_bytes(),
            .mem_ready(nn_ptw_ready), .mem_valid(nn_ptw_valid), .mem_data(nn_ptw_data), .mem_error(nn_ptw_error)
        );
        lm_sv32_pte_service #(.REGIONS(REGIONS)) pte_service (
            .clk(clk), .rst(rst),
            .older_drained(nn_pma_drained && !nn_precise_busy && !ex_amo_busy),
            .req_valid(nn_ptw_req), .req_ready(nn_ptw_ready), .req_address(nn_ptw_address),
            .busy(nn_pte_busy), .rsp_valid(nn_ptw_valid), .rsp_data(nn_ptw_data), .rsp_error(nn_ptw_error),
            .check_req(nn_pte_check_req), .check_ready(nn_pte_check_ready),
            .check_address(nn_pte_check_address), .check_valid(nn_pte_check_valid),
            .check_allow(nn_pte_check_allow), .check_reachable(nn_pte_check_reachable),
            .check_result_address(nn_pmp_rsp_address), .check_consume(nn_pte_check_consume),
            .bus_req(nn_pte_bus_req), .bus_address(nn_pte_bus_address), .bus_region(nn_pte_bus_region),
            .bus_ready(nn_pte_bus_ready), .bus_valid(nn_pte_bus_valid), .bus_data(nn_pte_read_data), .bus_error(nn_pte_read_error)
        );
    end else begin : gen_no_sv32
        assign nn_mmu_req = '0;
        assign nn_mmu_ready = '0;
        assign nn_mmu_busy = '0;
        assign nn_mmu_valid = '0;
        assign nn_mmu_consume = '0;
        assign nn_mmu_va = '0;
        assign nn_mmu_pa = '0;
        assign nn_mmu_page_fault = '0;
        assign nn_mmu_access_fault = '0;
        assign nn_mmu_cancelled = '0;
        assign nn_mmu_walk_busy = 1'b0;
        assign nn_mmu_flush_ready = 1'b0;
        assign if_page_fault = 1'b0;
        assign nn_ptw_req = 1'b0;
        assign nn_ptw_ready = 1'b0;
        assign nn_ptw_valid = 1'b0;
        assign nn_ptw_error = 1'b0;
        assign nn_ptw_address = '0;
        assign nn_ptw_data = '0;
        assign nn_pte_busy = 1'b0;
        assign nn_pte_check_req = 1'b0;
        assign nn_pte_check_ready = 1'b0;
        assign nn_pte_check_valid = 1'b0;
        assign nn_pte_check_consume = 1'b0;
        assign nn_pte_check_allow = 1'b0;
        assign nn_pte_check_reachable = 1'b0;
        assign nn_pte_check_address = '0;
        assign nn_pte_bus_req = 1'b0;
        assign nn_pte_bus_address = '0;
        assign nn_pte_bus_region = '0;
    end
    if (!ENABLE_SV32) begin : gen_legacy_pc_ready
        assign if_ready_pc = if_ready;
    end
    logic   ex_control_load;

    // M includes the multiply subset. Neither extension requires local RAM.
    localparam bit HAS_MUL = ENABLE_MEXT || ENABLE_ZMMUL;
    localparam bit HAS_DIV = ENABLE_MEXT;

    ifu #(
        .ENABLE_RAS(ENABLE_RAS),
        .LOCAL_RAM_1CYCLE(LOCAL_RAM_1CYCLE),
        .RESET_VECTOR (RESET_VECTOR),
        .ENABLE_PRECISE_MEMORY(ENABLE_PRECISE_MEMORY),
        .ENABLE_SV32(ENABLE_SV32),
        .STREAM(FETCH_STREAM),
        .EARLY_BTB_UPDATE_INDEX(!ENABLE_SV32),
        .ENABLE_BTB   (ENABLE_BTB),
        .BTB_ENTRIES  (BTB_ENTRIES),
        .BTB_TAG_W    (BTB_TAG_W),
        .RAS_RET_SIG_W(RAS_RET_SIG_W),
        .IMMEDIATE_EX_REDIRECT(IMMEDIATE_EX_REDIRECT),
        .ALLOW_ZERO_LATENCY_IF_RESPONSE(ALLOW_ZERO_LATENCY_IF_RESPONSE)
    ) ifu (
`ifdef LM_VIPT_FETCH_STREAM
        .stream_replay(nn_stream_replay), .stream_replay_pc(nn_stream_replay_pc),
        .stream_taken(nn_stream_taken), .stream_target(nn_stream_target),
`endif
        .iaddr                  (if_addr),
        .ireq                   (if_req),
        .iready                 (if_ready),
        .iready_pc              (if_ready_pc),
        .irdata                 (if_rdata),
        .irvalid                (!FETCH_STREAM && if_rvalid),
        .irerror                (if_error),
        .irpage_fault           (if_page_fault),
        .ex_brflush             (ex_brflush),
        .ex_brtgtpc             (ex_brflush_tgt),
        .cm_flushpipe           (cm_flushpipe),
        .cm_flushedpc           (cm_flushedpc),
        .id_brpred              (id_brpred_fetch),
        .id_brpredtgt           (id_fetch_redirect_pc),
        .id_rdy                 (id_fetch_rdy),
        .id_icode               (nn_legacy_icode),
        .id_vld                 (nn_legacy_id_valid),
        .id_instpc              (nn_legacy_pc),
        .id_ifault              (nn_legacy_ifault),
        .id_ipage_fault         (nn_legacy_page_fault),
        .id_btb_pred_taken      (nn_legacy_taken),
        .id_btb_pred_target     (nn_legacy_target),
        .ex_btb_upd_valid       (ex_btb_upd_valid),
        .ex_btb_upd_pc          (ex_instpc),
        .id_btb_prefetch_update_pc (id_btb_prefetch_update_pc),
        .id_btb_prefetch_update_enable (ENABLE_PRECISE_MEMORY ? id_dpvld : ex_control_load),
        .ex_btb_upd_taken       (ex_btb_upd_taken),
        .ex_btb_upd_target      (ex_brtgtpc),
        .ex_btb_upd_tgtvld      (ex_btb_upd_tgtvld),
        .ex_ras_call_valid      (ex_ras_call_valid),
        .ex_ras_ret_valid       (ex_ras_ret_valid),
        .ex_ras_upd_pc          (ex_instpc),
        .clk                    (clk),
        .rst                    (rst)
    );

    // Five RV32 instructions from P draft 0.61, including PACK.
    localparam bit HAS_PEXT_SMALL_DSP = ENABLE_PEXT_SMALL_DSP && HAS_MUL;
    function automatic logic is_sati(input logic [31:0] word);
        return word[6:0] == 7'h1b && word[14:12] == 4 && word[31:25] == 7'h71;
    endfunction

    function automatic logic is_sat_csr(input logic [11:0] addr);
        return HAS_PEXT_SMALL_DSP && (addr == 12'h019 || addr == 12'h01f);
    endfunction

    function automatic logic is_p_small_dsp(input logic [31:0] word);
        return (word[6:0] == 7'h3b && word[31:25] == 7'h40 &&
                (word[14:12] == 0 || word[14:12] == 7)) ||
               (word[6:0] == 7'h1b && word[14:12] == 4 && word[31:24] == 8'h81) ||
               (word[6:0] == 7'h33 && word[14:12] == 4 && word[31:25] == 7'h04) ||
               is_sati(word);
    endfunction

    // Decode source use and the tracked WAW class before the ID skid.
    // The bits travel with their instruction through the same hold/flush boundary.
    // ID issue no longer feeds the full legality decode back into its
    // own instruction-register enable.
    // Decode the same optional instructions on both sides of the ID skid. Keep
    // the original instruction intact for traps, retirement and tracing.
    function automatic LMtop_pkg::rvdec_t decode_optional(
        input LMtop_pkg::rvdec_t base, input logic [31:0] word);
        LMtop_pkg::rvdec_t d;
        d = base;
        if (HAS_PEXT_SMALL_DSP && is_p_small_dsp(word)) begin
            d.ilinst = 0;
            d.bminst = 0; // PACK with rs2=x0 also encodes Zbb ZEXT.H.
            d.mlinst = 1;
            d.dstv = 1;
            d.rs2imm = word[6:0] == 7'h1b;
            d.ifmt = d.rs2imm ? LMtop_pkg::I_type : LMtop_pkg::R_type;
        end
        // RV32 Zilx draft 0.9 shares the AMO major opcode, but is
        // independent of A. Only legal forms leave the AMO candidate path.
        // funct7 includes aq=rl=0. Byte forms exist only in scaled mode.
        if (ENABLE_ZILX && word[6:0] == 7'h2f &&
            (word[31:25] == 7'h48 || word[31:25] == 7'h68) &&
            (word[14:12] == 1 || word[14:12] == 2 || word[14:12] == 5 ||
             (word[30] && (word[14:12] == 0 || word[14:12] == 4)))) begin
            d.amoinst = 0;
            d.ldinst = 1;
            d.dstv = 1;
            d.ifmt = LMtop_pkg::R_type;
        end
        return d;
    endfunction

    LMtop_pkg::rvdec_t decoded, fetch_base, id_base;
    assign decoded = decode_optional(fetch_base, id_fetch_icode);
    assign id_rvdec = decode_optional(id_base, id_icode);
    rvdasm #(.HAS_MUL(HAS_MUL), .HAS_DIV(HAS_DIV),
             .ENABLE_SMODE(ENABLE_SMODE), .ENABLE_ZICBOM(ENABLE_ZICBOM)) decode (
        .rvdec(fetch_base),
`ifndef SYNTHESIS
        .dasm(),
`endif
        .icode(id_fetch_icode));
    assign id_fetch_data.hazards = {
        decoded.ldinst | decoded.dvinst | (decoded.csinst &
            (id_fetch_icode[31:20] == 12'hB02 || id_fetch_icode[31:20] == 12'hC02 ||
             id_fetch_icode[31:20] == 12'hB82 || id_fetch_icode[31:20] == 12'hC82)),
        decoded.dstv,
        ~decoded.rs1zero & ~decoded.rs1imm & (~decoded.rs1pc | decoded.jalr),
        (~decoded.rs2imm & ~decoded.rs2four & ~decoded.csinst) | decoded.stinst,
        (~decoded.rs2imm | decoded.stinst) & ~decoded.rs2four & ~decoded.csinst};

    assign id_fetch_data.icode = id_fetch_icode;
    assign id_fetch_data.ifault = ENABLE_PRECISE_MEMORY && id_fetch_ifault;
    assign id_fetch_data.ipage_fault = ENABLE_SV32 && id_fetch_ipage_fault;
    assign id_fetch_data.instpc = id_fetch_instpc;
    assign id_fetch_data.btb_pred_taken = id_fetch_btb_pred_taken;
    assign id_fetch_data.btb_pred_target = id_fetch_btb_pred_target;

    assign id_fields = id_fetch_t'(id_data);
    assign id_icode = id_fields.icode;
    assign id_instpc = id_fields.instpc;
    assign id_ifault = ENABLE_PRECISE_MEMORY && id_fields.ifault;
    assign id_ipage_fault = ENABLE_SV32 && id_fields.ipage_fault;
    assign id_btb_pred_taken = id_fields.btb_pred_taken;
    assign id_btb_pred_target = id_fields.btb_pred_target;

    // Prewrite only unowned slots. Ready/valid retain the instruction
    // lifetime, including backpressure and branch/trap cancellation.
    logic [ID_FETCH_WIDTH-1:0] nn_skid_data;
    logic nn_skid_valid, nn_skid_ready;
    assign id_data = FETCH_STREAM ? id_fetch_data[ID_FETCH_WIDTH-1:0] : nn_skid_data;
    assign id_vld = FETCH_STREAM ? id_fetch_vld : nn_skid_valid;
    assign id_fetch_rdy = FETCH_STREAM ? id_issue : nn_skid_ready;
    lmskid #(
        .WIDTH(ID_FETCH_WIDTH),
        .DEPTH(2),
        .REGISTER_READY(1'b1),
        .GATE_WRITES_ON_RESET(1'b0),
        .PREWRITE_BUFFER(1'b1)
    ) idskid (
        .dout  (nn_skid_data),
        .rdrdy (nn_skid_valid),
        .rdvld (id_issue),
        .din   (id_fetch_data[ID_FETCH_WIDTH-1:0]),
        .wrvld (!FETCH_STREAM && id_fetch_vld),
        .wrrdy (nn_skid_ready),
        .rst   (rst | ex_brflush | cm_flushpipe | id_brpred),
        .clk   (clk)
    );

    // ID Stage
    logic                id_gprbusy;
    logic                id_alwbbusy;
    logic                ea_dvbusy;
    (* syn_keep = 1 *) logic id_rvt_issue;
    logic                id_fencei_stall;
    logic                ex_amo_stall;

    // FENCE.I may not enter EX until every older store is represented by the
    // LSU and drained.  Include the immediately older EX-stage store because
    // it is pushed into the store buffer on the same edge that would otherwise
    // advance FENCE.I.
    logic nn_clean_req, nn_clean_owner, nn_clean_consume, nn_clean_complete;
    wire id_cache_sync = DCACHE_WRITEBACK && id_vld &&
        (id_rvdec.fencei || (id_icode[6:0] == 7'h0f && id_icode[14:12] == 0 &&
                           id_icode[24] && id_icode[22]));
    wire id_clean_wait = id_cache_sync && !nn_clean_complete;
    assign id_fencei_stall = nn_clean_owner || id_clean_wait || (id_rvdec.fencei &&
        (nn_lsu_stores_pending || (ex_exvld && ex_stinst) || nn_icache_stall));

    // FENCE.I orders instruction refill after dirty stores. A W-to-O fence
    // makes those stores visible before the following device command.
    if (DCACHE_WRITEBACK) begin : gen_cache_sync
        logic cancelled;
        wire redirect = cm_flushpipe || ex_brflush;
        assign nn_clean_req = id_clean_wait && !nn_clean_owner &&
                              nn_precise_older_done && !redirect;
        assign nn_clean_consume = nn_clean_owner && nn_dc_maint_done;
        always_ff @(posedge clk) begin
            if (rst) begin
                nn_clean_owner <= 1'b0;
                nn_clean_complete <= 1'b0;
                cancelled <= 1'b0;
            end else begin
                if (nn_clean_req && nn_dc_maint_ready) begin
                    nn_clean_owner <= 1'b1;
                    cancelled <= 1'b0;
                end
                if (nn_clean_owner && redirect) cancelled <= 1'b1;
                if (nn_clean_consume) begin
                    nn_clean_owner <= 1'b0;
                    nn_clean_complete <= !cancelled && !redirect;
                end
                if (redirect || (id_cache_sync && id_dpvld)) nn_clean_complete <= 1'b0;
            end
        end
    end else assign {nn_clean_req, nn_clean_owner, nn_clean_consume, nn_clean_complete} = '0;
    if (ENABLE_ICACHE) begin : gen_icache_fence
        lm_icache_barrier barrier (
            .clk(clk), .rst(rst), .redirect(cm_flushpipe || ex_brflush),
            .id_fence(id_vld && id_rvdec.fencei), .id_issued(id_dpvld),
            .stores_pending(id_clean_wait || nn_lsu_stores_pending || nn_precise_busy ||
                            (ex_exvld && (ex_stinst || ex_amoinst))),
            .fetch_busy(nn_if_pmp_busy || nn_icache_busy),
            .external_write_pending(external_write_pending),
            .invalidate_done(nn_icache_invalidate_done), .invalidate(nn_icache_invalidate),
            .stop_new(nn_icache_stop), .stall(nn_icache_stall)
        );
    end else begin : gen_no_icache_fence
        assign nn_icache_busy = 1'b0;
        assign nn_icache_invalidate_done = 1'b0;
        assign nn_icache_invalidate = 1'b0;
        assign nn_icache_stop = 1'b0;
        assign nn_icache_stall = 1'b0;
    end

    // CSR hazards:
    // - CSR result → GPR consumers take a 1-cycle interlock (EX producer, MM bypass).
    // - Same-CSR RAW is interlocked until the older CSR reaches CM visibility.
    logic                id_csr_hazard;
    logic                id_jalr_ex_stall;
    logic                id_lsst_ex_stall;
    assign id_jalr_ex_stall = ENABLE_SMODE && id_rvdec.jalr &&
        id_rvdec.rs1 != 0 && ex_exvld && ex_dstvld && id_rvdec.rs1 == ex_aldst;
    // The registered S-mode address path waits for an EX producer. The load
    // forwarding profile also presents the ordinary EX bypass to the adder.
    assign id_lsst_ex_stall = ENABLE_SMODE && !LOAD_FORWARD && (id_rvdec.ldinst || id_rvdec.stinst) &&
        id_rvdec.rs1 != 0 && ex_exvld && ex_dstvld && id_rvdec.rs1 == ex_aldst;

    // Issue already excludes both flushes. Use the raw EX division owner
    // here so the IRQ/flush decision does not re-enter the issue predicate.
    assign id_div_stall = id_rvdec.dvinst &
        ((ENABLE_SV32 ? (ex_exvld & ex_dvinst) : ex_dvinstvld) | ea_dvbusy);

    if (ENABLE_SV32) begin : gen_issue_tree
        // Bound the reduction depth before the high-fanout dispatch net.
        // These are only combinational cuts: every interlock remains live
        // on the same edge, including late redirects and memory ownership.
        (* syn_keep = 1 *) wire [3:0] id_issue_blocked;
        assign id_issue_blocked[0] = id_gprbusy | id_alwbbusy |
                                     id_csr_hazard | id_jalr_ex_stall;
        assign id_issue_blocked[1] = id_lsst_ex_stall | id_div_stall |
                                     id_fencei_stall | id_precise_stall;
        // A dispatched memory operation owns nn_precise_active through CM,
        // so id_precise_stall already blocks every younger instruction. Keep
        // FENCE's independent drain, but do not feed PA/PMA completion back
        // into ID. EX completion still uses the full original wait signals.
        wire id_fence_drain = ex_exvld & ex_pma_fence &
                              (!nn_pma_drained | nn_pma_order_pending);
        assign id_issue_blocked[2] = id_fence_drain |
                                     ex_dvwb_stall | id_branch_stall;
        assign id_issue_blocked[3] = ~id_vld | cm_flushpipe | mm_flushpending;
        assign id_issue = ~(|id_issue_blocked);
        assign id_rvt_issue = ~(|id_issue_blocked);
        assign id_dpvld = id_issue;
    end else begin : gen_legacy_issue_tree
    assign  id_issue = id_vld       &
                       ~id_gprbusy  &
                       ~id_alwbbusy &
                       ~id_csr_hazard &
                       ~id_jalr_ex_stall &
                       ~id_lsst_ex_stall &
                       ~id_div_stall &
                       ~cm_flushpipe &
                       ~id_branch_stall &
                       ~ex_ls_mm_stall &
                       ~ex_amo_stall &
                       ~ex_dvwb_stall &
                       ~id_fencei_stall &
                       ~id_precise_stall &
                       ~mm_flushpending;
    assign id_dpvld = id_issue;

    // Keep a low-fanout copy of the issue decision near the RVT write port.
    // The shared id_issue net fans out across the ID/EX pipeline and otherwise
    // creates a long route to the distributed RVT entry enables.
    assign id_rvt_issue = id_vld       &
                          ~id_gprbusy  &
                          ~id_alwbbusy &
                          ~id_csr_hazard &
                          ~id_jalr_ex_stall &
                          ~id_lsst_ex_stall &
                          ~id_div_stall &
                          ~cm_flushpipe &
                          ~id_branch_stall &
                          ~ex_ls_mm_stall &
                          ~ex_amo_stall &
                          ~ex_dvwb_stall &
                          ~id_fencei_stall &
                          ~id_precise_stall &
                          ~mm_flushpending;

    end

`ifndef SYNTHESIS
    id_issue_cofactor_equivalent: assert property (@(posedge clk) disable iff (rst)
        id_issue == (id_vld       &
                       ~id_gprbusy  &
                       ~id_alwbbusy &
                       ~id_csr_hazard &
                       ~id_jalr_ex_stall &
                       ~id_lsst_ex_stall &
                       ~(id_rvdec.dvinst & (ex_dvinstvld|ea_dvbusy)) &
                       ~cm_flushpipe &
                       ~ex_brflush  &
                       ~ex_ls_mm_stall &
                       ~ex_amo_stall &
                       ~ex_dvwb_stall &
                       ~id_fencei_stall &
                       ~id_precise_stall &
                       ~mm_flushpending));
    id_rvt_issue_cofactor_equivalent: assert property (@(posedge clk) disable iff (rst)
        id_rvt_issue == (id_vld       &
                          ~id_gprbusy  &
                          ~id_alwbbusy &
                          ~id_csr_hazard &
                          ~id_jalr_ex_stall &
                          ~id_lsst_ex_stall &
                          ~(id_rvdec.dvinst & (ex_dvinstvld|ea_dvbusy)) &
                          ~cm_flushpipe &
                          ~ex_brflush  &
                          ~ex_ls_mm_stall &
                          ~ex_amo_stall &
                          ~ex_dvwb_stall &
                          ~id_fencei_stall &
                          ~id_precise_stall &
                          ~mm_flushpending));
    logic [32*8-1:0] dasm;
`endif
    rvdasm #(.HAS_MUL(HAS_MUL), .HAS_DIV(HAS_DIV),
             .ENABLE_SMODE(ENABLE_SMODE), .ENABLE_ZICBOM(ENABLE_ZICBOM)) rvdasm(.rvdec(id_base),
`ifndef SYNTHESIS
                  .dasm(dasm),
`endif
                  .icode(id_icode));

    wire id_hazard_dst = id_fields.hazards[3];
    wire id_hazard_rs1 = id_fields.hazards[2];
    wire id_hazard_rs2 = id_fields.hazards[1];
    wire id_hazard_mul_rs2 = id_fields.hazards[0];
`ifndef SYNTHESIS
    fetch_hazard_identity: assert property (@(posedge clk) disable iff (rst)
        id_vld |-> id_fields.hazards[3:0] == {
            id_rvdec.dstv,
            ~id_rvdec.rs1zero & ~id_rvdec.rs1imm & (~id_rvdec.rs1pc | id_rvdec.jalr),
            (~id_rvdec.rs2imm & ~id_rvdec.rs2four & ~id_rvdec.csinst) | id_rvdec.stinst,
            (~id_rvdec.rs2imm | id_rvdec.stinst) & ~id_rvdec.rs2four & ~id_rvdec.csinst});
`endif


    // Imm
    logic [31:0]         id_imm;

    always_comb begin
        case (id_rvdec.ifmt)
            LMtop_pkg::I_type:  id_imm = {{20{id_icode[31]}},id_icode[31:20]};
            LMtop_pkg::S_type:  id_imm = {{20{id_icode[31]}},id_icode[31:25],id_icode[11:7]};
            LMtop_pkg::B_type:  id_imm = {{20{id_icode[31]}},id_icode[7],id_icode[30:25],id_icode[11:8],1'b0};
            LMtop_pkg::U_type:  id_imm = {id_icode[31:12],12'b0};
            LMtop_pkg::J_type:  id_imm = {{12{id_icode[31]}},id_icode[19:12],id_icode[20],id_icode[30:21],1'b0};
            default: id_imm = 32'hx;
        endcase // case (id_rvdec.ifmt)
    end

    // Static prediction target: PC-relative only, no register-file dependency.
    // Used for backward B-type branches and direct JALs; JALR/FENCE.I still
    // resolve in EX because their target or side effect is not represented here.
    // Only B/J instructions consume a static target. Their opcode bit3
    // distinguishes the two immediate layouts without the general decode.
    wire [31:0] id_prediction_imm = id_icode[3] ?
        {{12{id_icode[31]}}, id_icode[19:12], id_icode[20], id_icode[30:21], 1'b0} :
        {{20{id_icode[31]}}, id_icode[7], id_icode[30:25], id_icode[11:8], 1'b0};
    assign id_brpredtgt = id_instpc + id_prediction_imm;
`ifndef SYNTHESIS
    static_target_equivalent: assert property (@(posedge clk) disable iff (rst)
        id_vld && (id_condbrdp || id_jaldp) |-> id_brpredtgt == id_instpc + id_imm);
`endif

    // Branch targetPC
    logic   id_ucjumpdp;
    logic   ex_condbrdp;
    logic   ex_ucjumpdp;
    logic   ex_jaldp;
    logic   id_calldp;
    logic   id_retdp;
    logic   ex_calldp;
    logic   ex_retdp;
    logic   ex_brpred;

    assign id_condbrdp = id_rvdec.ifmt == LMtop_pkg::B_type;
    assign id_ucjumpdp = (id_rvdec.ifmt == LMtop_pkg::J_type) |
                         id_rvdec.jalr | id_rvdec.fencei;
    assign id_jaldp = id_rvdec.ifmt == LMtop_pkg::J_type;
    assign id_calldp = ((id_rvdec.ifmt == LMtop_pkg::J_type) | id_rvdec.jalr) &
                       (id_icode[11:7] == 5'd1);
    assign id_retdp = id_rvdec.jalr & (id_icode[11:7] == 5'd0) &
                      (id_icode[19:15] == 5'd1) & (id_icode[31:20] == 12'd0);

    logic [31:0] id_rs1data;
    logic [31:0] id_rs2data;
    logic        id_static_taken;

    // Static prediction is the fallback when the BTB did not already predict
    // this instruction.  Backward B-type branches and all direct JALs are
    // taken; both use the existing PC-relative target adder above.
    // Fetch redirect can be asserted once the branch is visible at ID; the
    // EX-stage branch bookkeeping below stays gated by id_dpvld.
    // B/J immediates have bit 0 clear, so target bit 1 has no carry-in.
    // Extract just that bit rather than routing the prediction enable through
    // the general immediate decoder and target adder. Other formats never
    // qualify for static prediction below.
    assign id_brpred_aligned = (id_rvdec.ifmt == LMtop_pkg::B_type) ?
                               ~(id_instpc[1] ^ id_icode[8]) :
                               ~(id_instpc[1] ^ id_icode[21]);
    assign id_static_taken = id_brpred_aligned &&
        ((id_rvdec.ifmt == LMtop_pkg::B_type && id_icode[31]) || id_rvdec.ifmt == LMtop_pkg::J_type);
    if (EARLY_BRANCH_RECOVERY) begin : gen_early_branch
        logic id_aligned_branch;
        logic id_resolve_direction;
        logic id_equal, id_signed_lt, id_unsigned_lt;
        logic id_taken;

        // funct3 010/011 are reserved. EX handles misaligned target exceptions.
        assign id_aligned_branch = id_condbrdp && (id_icode[14:13] != 2'b01) && id_brpred_aligned;
        wire id_ex_match = ex_exvld && ex_dstvld && (ex_aldst != 0) &&
                           ((ex_aldst == id_rvdec.rs1) || (ex_aldst == id_rvdec.rs2));
        // The MM ALU/CSR result is registered; EX, load and multiply results are late.
        wire id_rs1_from_mm = mm_alfwdwren && (mm_aldst != 0) && (id_rvdec.rs1 == mm_aldst);
        wire id_rs2_from_mm = mm_alfwdwren && (mm_aldst != 0) && (id_rvdec.rs2 == mm_aldst);
        wire id_ld_match = mm_lddone && (mm_lddst != 0) &&
                           ((mm_lddst == id_rvdec.rs1) || (mm_lddst == id_rvdec.rs2));
        wire id_mul_match = eb_mldone && (eb_mldst != 0) &&
                            ((eb_mldst == id_rvdec.rs1) || (eb_mldst == id_rvdec.rs2));
        assign id_resolve_direction = id_aligned_branch &&
            !(id_ex_match || id_ld_match || id_mul_match || id_rs1busy || id_rs2busy);
        lm_compare32 id_branch_compare (
            .ex_a           (id_rs1_from_mm ? mm_alfwddata : id_gpr0),
            .ex_b           (id_rs2_from_mm ? mm_alfwddata : id_gpr1),
            .ex_equal       (id_equal),
            .ex_unsigned_lt (id_unsigned_lt),
            .ex_signed_lt   (id_signed_lt)
        );
        assign id_taken = (id_icode[14] ? (id_icode[13] ? id_unsigned_lt : id_signed_lt)
                                        : id_equal) ^ id_icode[12];

        // Apply a direction correction when the branch dispatches with both operands ready.
        assign id_brpred = id_dpvld && (id_resolve_direction ?
                                        (id_taken != id_btb_pred_taken) : (!id_btb_pred_taken && id_static_taken));
        assign id_brpred_fetch = id_aligned_branch ? id_brpred : (id_vld && !id_btb_pred_taken && id_static_taken);
        assign id_fetch_redirect_pc = (id_resolve_direction && !id_taken) ?
                                      (id_instpc + 32'd4) : id_brpredtgt;
        assign id_pred_taken = id_resolve_direction ? id_taken : (id_btb_pred_taken || id_brpred);
    end else begin : gen_static_branch
        assign id_brpred_fetch = id_vld && !nn_id_prediction_sent && !id_btb_pred_taken &&
                                 (FETCH_STREAM ? nn_stream_static_taken : id_static_taken);
        assign id_brpred = id_dpvld && !id_btb_pred_taken && id_static_taken;
        assign id_pred_taken = id_btb_pred_taken | id_brpred;
        assign id_fetch_redirect_pc = id_brpredtgt;
    end
`ifndef SYNTHESIS
    stream_static_prediction_equivalent: assert property (@(posedge clk) disable iff (rst)
        FETCH_STREAM && id_vld |-> nn_stream_static_taken == id_static_taken);
`endif
    // Preserve a taken BTB target so EX can still detect a target alias.
    assign id_pred_target = id_btb_pred_taken ? id_btb_pred_target : id_brpredtgt;

    // Control-flow metadata belongs to the dispatched instruction, just like
    // its PC and operands. A DIV write-back conflict can hold even JALR rd=x0
    // in EX. Do not overwrite any of this state while that instruction waits.
    // Load while EX is empty or completing. This always includes dispatch,
    // but avoids feeding the downstream redirect/ID-ready network back into
    // this wide register bank's enables. Values in an empty slot are ignored;
    // all metadata is held for the entire lifetime of a waiting instruction.
    assign ex_control_load = ~ex_exvld | ex_idone;
    lmdffe #(.WIDTH(1)) reg_ex_condbrdp (
        .dout(ex_condbrdp), .din(id_condbrdp), .en(ex_control_load), .clk(clk));
    lmdffe #(.WIDTH(1)) reg_ex_ucjumpdp (
        .dout(ex_ucjumpdp),
        .din(id_ucjumpdp),
        .en(ex_control_load), .clk(clk));
    lmdffe #(.WIDTH(1)) reg_ex_jaldp (
        .dout(ex_jaldp), .din(id_jaldp), .en(ex_control_load), .clk(clk));
    lmdffe #(.WIDTH(1)) reg_ex_calldp (
        .dout(ex_calldp),
        .din(id_calldp),
        .en(ex_control_load), .clk(clk));
    lmdffe #(.WIDTH(1)) reg_ex_retdp (
        .dout(ex_retdp),
        .din(id_retdp),
        .en(ex_control_load), .clk(clk));
    lmdffe #(.WIDTH(1)) reg_ex_brpred (
        .dout(ex_brpred), .din(id_pred_taken), .en(ex_control_load), .clk(clk));
    logic [31:0] ex_brpredtgt;
    lmdffe #(.WIDTH(32)) reg_ex_brpredtgt (
        .dout(ex_brpredtgt), .din(id_pred_target), .en(ex_control_load), .clk(clk));

    logic [31:0] id_rs1_registered;
    logic [31:0] id_lsbase;

    // Streamed LD/ST may issue behind an integer producer. The fully drained
    // S-mode configuration can use the registered source. AMOs use ex_aop.
    assign id_lsbase = ENABLE_SMODE && !LOAD_FORWARD ? id_rs1_registered : id_rs1data;

    // S-profile JALR waits for an EX producer to reach the registered MM
    // bypass. This cuts the EX ALU -> ID bypass -> target-adder timing path.
    // Other arithmetic consumers keep the ordinary EX bypass.
    logic [31:0] id_brbase;
    wire id_target_uses_rs1 = FETCH_STREAM ? id_icode[2] && !id_icode[3] : id_rvdec.jalr;
    assign id_brbase = id_target_uses_rs1 ?
        (ENABLE_SMODE ? id_rs1_registered : id_rs1data) : id_instpc;

    // Pre-select effective immediate in ID: FENCE.I target is PC+4 (encoded imm
    // is 0), all other branch/jump types use the decoded immediate.
    logic [31:0] id_brimm;
    if (FETCH_STREAM) begin : gen_stream_branch_immediate
        // B, JALR, JAL and FENCE.I are the four consumers of this input.
        // Their opcode bits select the immediate before the byte adders.
        wire [31:0] b_imm = {{20{id_icode[31]}},id_icode[7],id_icode[30:25],id_icode[11:8],1'b0};
        wire [31:0] j_imm = {{12{id_icode[31]}},id_icode[19:12],id_icode[20],id_icode[30:21],1'b0};
        assign id_brimm = !id_icode[2] ? b_imm :
                          !id_icode[3] ? {{20{id_icode[31]}},id_icode[31:20]} :
                          id_icode[6] ? j_imm : 32'd4;
`ifndef SYNTHESIS
        resolved_operand_equivalence: assert property (@(posedge clk) disable iff (rst)
            id_vld && (id_condbrdp || id_ucjumpdp) |->
                id_target_uses_rs1 == id_rvdec.jalr && id_brimm == (id_rvdec.fencei ? 32'd4 : id_imm));
`endif
    end else assign id_brimm = id_rvdec.fencei ? 32'd4 : id_imm;

    // The direct path registers the target computed in ID. With
    // EX_JALR_TARGET enabled, the ID sum is PC-relative and JALR instead
    // registers the forwarded rs1 and 12-bit immediate for addition in EX.
    // The split path carries its target calculation across ID/EX.
    logic [31:0] id_brtgtpc;
    if (EX_JALR_TARGET && !ENABLE_SMODE && !FETCH_STREAM) begin : gen_shared_relative_target
        // Conditional branches and JAL use the same PC-relative target for
        // static prediction and EX resolution. FENCE.I uses the fall-through.
        assign id_brtgtpc = id_rvdec.fencei ? ((id_instpc + 32'd4) & ~32'd1) :
            (id_brpredtgt & ~32'd1);
    end else begin : gen_dispatch_branch_adder
        wire [31:0] id_brtgt_sum;
        lm_address_adder #(.CARRY_SELECT(!ENABLE_SMODE)) add_branch_target
            (.a(EX_JALR_TARGET ? id_instpc : id_brbase), .b(id_brimm), .sum(id_brtgt_sum));
        assign id_brtgtpc = id_brtgt_sum & ~32'd1;
    end
    wire [31:0] ex_brtgt_legacy, ex_brtgt_split;
    lmdffe #(.WIDTH(32)) reg_ex_brtgtpc (
        .dout(ex_brtgt_legacy), .din(id_brtgtpc), .en(ex_control_load), .clk(clk));
    if (ENABLE_DCACHE || EARLY_BRANCH_RECOVERY) begin : gen_split_branch_target
        lm_branch_target branch_target (
            .clk(clk), .en(ex_control_load),
            .base(EX_JALR_TARGET ? id_instpc : id_brbase), .offset(id_brimm),
            .target(ex_brtgt_split));
    end else begin : gen_legacy_branch_target
        assign ex_brtgt_split = '0;
    end
    wire [31:0] ex_pc_relative_target =
        (ENABLE_DCACHE || EARLY_BRANCH_RECOVERY) ? ex_brtgt_split : ex_brtgt_legacy;

    wire [31:0] ex_predictable_target;
    if (EX_JALR_TARGET) begin : gen_ex_jalr_target
        logic        ex_jalr;
        logic [31:0] ex_jalr_base;
        logic [11:0] ex_jalr_imm;
        wire [31:0] ex_jalr_sum;

        // Capture the forwarded source at the existing ID/EX boundary.
        // Keep the instruction and both operands together on an EX stall.
        lmdffe #(.WIDTH(1)) reg_ex_jalr (
            .dout(ex_jalr), .din(id_rvdec.jalr), .en(ex_control_load), .clk(clk));
        lmdffe #(.WIDTH(44)) reg_ex_jalr_operands (
            .dout({ex_jalr_base, ex_jalr_imm}), .din({id_brbase, id_brimm[11:0]}),
            .en(ex_control_load && id_rvdec.jalr), .clk(clk));

        assign ex_jalr_sum = ex_jalr_base + {{20{ex_jalr_imm[11]}}, ex_jalr_imm};
        assign ex_brtgtpc = ex_jalr ? {ex_jalr_sum[31:1], 1'b0} : ex_pc_relative_target;

        // The only predicted JALR is RET (jalr x0, 0(x1)). Its target
        // needs bit-zero masking only. Ordinary JALR still uses the full
        // sum for redirect and alignment but never needs a predictor match.
        assign ex_predictable_target = ex_retdp ?
            {ex_jalr_base[31:1], 1'b0} : ex_pc_relative_target;

`ifndef SYNTHESIS
        logic [31:0] ex_reference_target;
        always_ff @(posedge clk) begin
            if (ex_control_load)
                ex_reference_target <= (id_brbase + id_brimm) & ~32'd1;
        end
        assert property (@(posedge clk) disable iff (rst)
            ex_exvld && (ex_condbrdp || ex_ucjumpdp) |-> ex_brtgtpc == ex_reference_target);
`endif
    end else begin : gen_id_jalr_target
        assign ex_brtgtpc = ex_pc_relative_target;
        assign ex_predictable_target = ex_pc_relative_target;
    end

    logic [11:0] id_funct12;
    assign id_funct12 = id_icode[31:20];

    // for EX Stage
    logic        ex_mlinst;
    logic        ex_csinst;
    wire         ex_cpop;
    logic        ex_epinst;
    lmdffe #(.WIDTH(1)) reg_ex_ifault (.dout(ex_ifault), .din(id_ifault), .en(id_dpvld), .clk(clk));
    lmdffe #(.WIDTH(1)) reg_ex_ipage_fault (
        .dout(ex_ipage_fault), .din(id_ipage_fault), .en(id_dpvld), .clk(clk));
    lmdffe #(.WIDTH(1)) reg_ex_ldinst (.dout(ex_ldinst), .din(id_rvdec.ldinst), .en(ex_control_load), .clk(clk));
    lmdffe #(.WIDTH(1)) reg_ex_stinst (.dout(ex_stinst), .din(id_rvdec.stinst), .en(ex_control_load), .clk(clk));
    lmdffe #(.WIDTH(1)) reg_ex_mlinst (.dout(ex_mlinst), .din(id_rvdec.mlinst), .en(ex_control_load), .clk(clk));
    lmdffe #(.WIDTH(1)) reg_ex_dvinst (.dout(ex_dvinst), .din(id_rvdec.dvinst), .en(ex_control_load), .clk(clk));
    lmdffe #(.WIDTH(1)) reg_ex_csinst (.dout(ex_csinst), .din(id_rvdec.csinst), .en(ex_control_load), .clk(clk));
    // U WFI always traps with S implemented. In M/U, TW controls the trap.
    wire nn_wfi_traps = !debug_mode &&
        ((csr_is_user_priv && (ENABLE_SMODE || csr_tw)) ||
         (ENABLE_SMODE && csr_exec_priv == 2'b01 && csr_tw));
    lmdffe #(.WIDTH(1)) reg_ex_epinst (
        .dout(ex_epinst),
        // Legal WFI is a non-flushing NOP.
        .din(id_rvdec.epinst & ((id_icode != 32'h10500073) || nn_wfi_traps)),
        .en(ex_control_load), .clk(clk));

    // rvdasm already checks legality. ORC.B and REV8 share funct7
    // with BSET and BINV respectively, but belong to Zbb.
    localparam bit HAS_BM = ENABLE_ZBA || ENABLE_ZBB || ENABLE_ZBS;
    localparam bit FULL_B = ENABLE_ZBA && ENABLE_ZBB && ENABLE_ZBS;
    logic id_bm_enabled;
    always_comb begin
        case (id_icode[31:25])
            7'b0010000: id_bm_enabled = ENABLE_ZBA;
            7'b0100100: id_bm_enabled = ENABLE_ZBS;
            7'b0010100, 7'b0110100:
                id_bm_enabled = id_icode[14:12] == 3'b001 ? ENABLE_ZBS : ENABLE_ZBB;
            default: id_bm_enabled = ENABLE_ZBB;
        endcase
    end
    logic        id_ilinst_in;
    assign id_ilinst_in = id_rvdec.ilinst
                        | (~id_bm_enabled & id_rvdec.bminst)
                        | (~ENABLE_ZICOND  & id_rvdec.czinst);
    lmdffe #(.WIDTH(1)) reg_ex_ilinst (.dout(ex_ilinst), .din(id_ilinst_in), .en(ex_control_load), .clk(clk));

    // Bitmanip instruction flag (gated by parameter)
    logic        ex_bminst;
    logic        id_bminst_in;
    assign id_bminst_in = id_bm_enabled & id_rvdec.bminst;
    lmdffe #(.WIDTH(1)) reg_ex_bminst (.dout(ex_bminst), .din(id_bminst_in), .en(ex_control_load), .clk(clk));

    // Zicond instruction flag (gated by parameter)
    logic        ex_czinst;
    logic        id_czinst_in;
    assign id_czinst_in = ENABLE_ZICOND & id_rvdec.czinst;
    lmdffe #(.WIDTH(1)) reg_ex_czinst (.dout(ex_czinst), .din(id_czinst_in), .en(ex_control_load), .clk(clk));

    // RV32A read-modify-write instruction flag.
    logic        ex_amo_candidate;
    logic        ex_amo_supported;
    logic        ex_amo_illegal;
    logic        id_amoinst_in;
    assign id_amoinst_in = id_rvdec.amoinst;
    lmdffe #(.WIDTH(1)) reg_ex_amo_candidate (
        .dout(ex_amo_candidate), .din(id_amoinst_in), .en(ex_control_load), .clk(clk)
    );

    logic [11:0] ex_funct12;
    lmdffe #(.WIDTH(12)) reg_ex_funct12 (.dout(ex_funct12), .din(id_funct12), .en(ex_control_load), .clk(clk));

    // Instruction PC pipelined to EX stage (for mepc auto-save)
    // Match the capture edge of the ID-side BTB update-tag prefetch.
    lmdffe #(.WIDTH(32)) reg_ex_instpc (.dout(ex_instpc), .din(id_instpc),
        .en(ENABLE_PRECISE_MEMORY ? id_dpvld : ex_control_load), .clk(clk));
    assign id_btb_prefetch_update_pc = id_instpc;

    assign ex_amo_supported = ENABLE_AEXT &&
                              (ex_icode[14:12] == 3'b010) &&
                              LMtop_pkg::amo_op_supported(ex_icode[31:27]) &&
                              ((ex_icode[31:27] != LMtop_pkg::AMO_OP_LR) ||
                               (ex_icode[24:20] == 5'b00000));
    assign ex_amoinst = ex_amo_candidate & ex_amo_supported;
    assign ex_amo_illegal = ex_amo_candidate & ~ex_amo_supported;


    // ================================================================
    // MM stage — commit-path pipeline registers (EX → MM, EX+1)
    // These carry instruction-type and exception flags from EX to CM,
    // adding one pipeline stage so that CM is explicitly at MM+1 = EX+2.
    // ================================================================
    // mm_cmvld is forward-declared at the top of the module.
    logic        mm_epinst;      // environment-privilege instruction
    logic        mm_ilinst;      // illegal instruction
    logic        mm_ldinst;      // load instruction (commit path)
    logic        mm_stinst;      // store instruction (commit path)
    logic        mm_csinst;      // CSR instruction (commit path)
    logic        mm_dvinst;      // DIV instruction (commit path)
    logic        mm_amoinst;     // atomic instruction (commit path)
    logic [31:0] mm_instpc;      // instruction PC
    logic [11:0] mm_funct12;     // funct12 (ecall/ebreak/mret decode)
    logic [2:0]  mm_funct3;   // funct3 for CSR write
    logic [31:0] mm_aop;      // source operand for CSR write
    logic [31:0] mm_icode;    // instruction code for mtval

    // for WB(CM) Stage
    logic        cm_epinst;
    logic        cm_ilinst;
    logic        cm_ldinst;
    logic        cm_stinst;
    logic        cm_csinst;
    logic        cm_dvinst;
    logic        cm_amoinst;
    logic        cm_irq_candidate;
    logic [31:0] cm_instpc;

    lmdff  #(.WIDTH(1))  reg_mm_cmvld(.dout(mm_slot_valid),
        .din(wb_store_wait ? mm_slot_valid : ex_idone), .clk(clk));
    assign mm_cmvld = mm_slot_valid && !wb_store_wait && !wb_store_fault;
    lmdffe #(.WIDTH(1))  reg_mm_epinst  (.dout(mm_epinst),    .din(ex_epinst),    .en(ex_idone), .clk(clk));
    // Detect CSR write to read-only address (addr bits[11:10]=2'b11).
    // CSRRS/CSRRC suppress writes only for rs1=x0 (or zimm=0), not a zero VALUE.
    logic ex_csr_ro_wr;
    logic ex_csr_writes;
    assign ex_csr_writes = ex_csinst &
                           ((ex_funct3[1:0] == 2'b01) | (ex_icode[19:15] != 5'b0));
    assign ex_csr_ro_wr = ex_csr_writes & (ex_bop[11:10] == 2'b11);
    logic ex_csr_priv_illegal;
    assign ex_csr_priv_illegal = ex_csinst & ~debug_mode &
        ((ENABLE_SMODE ? (ex_bop[9:8] > csr_exec_priv) :
          (csr_is_user_priv & (ex_bop[9:8] != 2'b00))) |
         (ENABLE_SMODE & (csr_exec_priv == 2'b01) & csr_tvm &
          (ex_bop[11:0] == 12'h180)) | csr_counter_illegal);
    // Debug CSR access outside debug mode is illegal (0x7B0-0x7BF range).
    logic ex_debug_csr_illegal;
    assign ex_debug_csr_illegal = ex_csinst & (ex_bop[11:4] == 8'h7B) & ~debug_mode;
    // Unimplemented CSR address — raise illegal instruction.
    // Profiles without S-mode keep selected trigger CSRs RAZ/WI for riscv-tests compatibility.
    // S profiles reject absent triggers so firmware probing cannot invent
    // Sdtrig/DBTR support from a readable tselect/tinfo register.
    logic ex_csr_unknown;
    if (MINIMAL_CSR) begin : gen_minimal_csr_decode
        always_comb begin
            case (ex_bop[11:0])
                12'h300, 12'h301, 12'h304, 12'h305,
                12'h340, 12'h341, 12'h342, 12'h343, 12'h344,
                12'hF11, 12'hF12, 12'hF13, 12'hF14, 12'hF15:
                    ex_csr_unknown = 1'b0;
                default: ex_csr_unknown = ex_csinst && !is_sat_csr(ex_bop[11:0]);
            endcase
        end
    end else begin : gen_full_csr_decode
        assign ex_csr_unknown = ex_csinst & ~(
            is_sat_csr(ex_bop[11:0]) |
            (ENABLE_PMP && ((ex_bop[11:2] == 10'h0e8) || (ex_bop[11:4] == 8'h3b))) |
            (ENABLE_SMODE & ((ex_bop[11:0] == 12'h100) | // sstatus
                             (ex_bop[11:0] == 12'h104) | // sie
                             (ex_bop[11:0] == 12'h105) | // stvec
                             (ex_bop[11:0] == 12'h106) | // scounteren
                             (ex_bop[11:0] == 12'h10a) | // senvcfg
                             (ex_bop[11:0] == 12'h140) | // sscratch
                             (ex_bop[11:0] == 12'h141) | // sepc
                             (ex_bop[11:0] == 12'h142) | // scause
                             (ex_bop[11:0] == 12'h143) | // stval
                             (ex_bop[11:0] == 12'h144) | // sip
                             (ex_bop[11:0] == 12'h180))) | // satp
            (ex_bop[11:0] == 12'h300) |   // mstatus
            (ex_bop[11:0] == 12'h301) |   // misa
            (ENABLE_SMODE && ((ex_bop[11:0] == 12'h302) |   // medeleg
                              (ex_bop[11:0] == 12'h303))) | // mideleg
            (ex_bop[11:0] == 12'h304) |   // mie
            (ex_bop[11:0] == 12'h305) |   // mtvec
            (ENABLE_UMODE & ((ex_bop[11:0] == 12'h306) |  // mcounteren
                             (ex_bop[11:0] == 12'h310) |  // mstatush
                             (ex_bop[11:0] == 12'h30A) |  // menvcfg
                             (ex_bop[11:0] == 12'h31A))) | // menvcfgh
            (ex_bop[11:0] == 12'h320) |   // mcountinhibit
            // Machine HPM CSRs use the CSR read mux's zero default and have no write state.
            ((ex_bop[4:0] >= 5'd3) &&
             ((ex_bop[11:5] == 7'h19) ||  // mhpmevent3–31
              (ex_bop[11:5] == 7'h58) ||  // mhpmcounter3–31
              (ex_bop[11:5] == 7'h5C))) | // mhpmcounter3h–31h
            (ex_bop[11:0] == 12'h340) |   // mscratch
            (ex_bop[11:0] == 12'h341) |   // mepc
            (ex_bop[11:0] == 12'h342) |   // mcause
            (ex_bop[11:0] == 12'h343) |   // mtval
            (ex_bop[11:0] == 12'h344) |   // mip
            (!ENABLE_SMODE && ((ex_bop[11:0] == 12'h7A0) | // tselect
                               (ex_bop[11:0] == 12'h7A1) | // tdata1
                               (ex_bop[11:0] == 12'h7A2) | // tdata2
                               (ex_bop[11:0] == 12'h7A3) | // tdata3
                               (ex_bop[11:0] == 12'h7A4) | // tinfo
                               (ex_bop[11:0] == 12'h7A5) | // tcontrol
                               (ex_bop[11:0] == 12'h7A8))) | // mcontext
            (ex_bop[11:4] == 8'h7B)   |   // debug CSRs 0x7B0-0x7BF (handled by ex_debug_csr_illegal)
            (ex_bop[11:0] == 12'hB00) |   // mcycle
            (ex_bop[11:0] == 12'hB02) |   // minstret
            (ex_bop[11:0] == 12'hB80) |   // mcycleh
            (ex_bop[11:0] == 12'hB82) |   // minstreth
            (ex_bop[11:0] == 12'hC00) |   // cycle
            (ex_bop[11:0] == 12'hC01) |   // time
            (ex_bop[11:0] == 12'hC02) |   // instret
            (ex_bop[11:0] == 12'hC80) |   // cycleh
            (ex_bop[11:0] == 12'hC81) |   // timeh
            (ex_bop[11:0] == 12'hC82) |   // instreth
            (ex_bop[11:0] == 12'hF11) |   // mvendorid
            (ex_bop[11:0] == 12'hF12) |   // marchid
            (ex_bop[11:0] == 12'hF13) |   // mimpid
            (ex_bop[11:0] == 12'hF14) |   // mhartid
            (ex_bop[11:0] == 12'hF15)     // mconfigptr (read-only zero)
        );
    end
    lmdffe #(.WIDTH(1))  reg_mm_ilinst  (
        .dout(mm_ilinst),
        .din(ex_ilinst | ex_amo_illegal | ex_cbo_illegal | ex_csr_ro_wr |
             ex_debug_csr_illegal | ex_csr_unknown | ex_csr_priv_illegal),
        .en(ex_idone),
        .clk(clk)
    );
    lmdffe #(.WIDTH(1))  reg_mm_ldinst  (.dout(mm_ldinst),    .din(ex_ldinst),    .en(ex_idone), .clk(clk));
    lmdffe #(.WIDTH(1))  reg_mm_stinst  (.dout(mm_stinst),    .din(ex_stinst),    .en(ex_idone), .clk(clk));
    lmdffe #(.WIDTH(1))  reg_mm_csinst  (.dout(mm_csinst),    .din(ex_csinst),    .en(ex_idone), .clk(clk));
    lmdffe #(.WIDTH(1))  reg_mm_dvinst  (.dout(mm_dvinst),    .din(ex_dvinst),    .en(ex_idone), .clk(clk));
    lmdffe #(.WIDTH(1))  reg_mm_amoinst (.dout(mm_amoinst),   .din(ex_amoinst),   .en(ex_idone), .clk(clk));
    lmdffe #(.WIDTH(32)) reg_mm_instpc  (.dout(mm_instpc),    .din(ex_instpc),    .en(ex_idone), .clk(clk));
    lmdffe #(.WIDTH(12)) reg_mm_funct12 (.dout(mm_funct12),   .din(ex_funct12),   .en(ex_idone), .clk(clk));
    lmdffe #(.WIDTH(3))  reg_mm_funct3 (.dout(mm_funct3), .din(ex_funct3),  .en(ex_idone), .clk(clk));
    lmdffe #(.WIDTH(32)) reg_mm_aop  (.dout(mm_aop),    .din(ex_aop),       .en(ex_idone), .clk(clk));
    // Next PC for single-step dpc (EX → MM → CM)
    logic [31:0] mm_next_pc;
    logic [31:0] cm_next_pc;
    lmdffe #(.WIDTH(32)) reg_mm_next_pc (.dout(mm_next_pc), .din(ex_next_pc), .en(ex_idone), .clk(clk));

    // Pipeline instruction code through MM for mtval (illegal instruction value)
    lmdffe #(.WIDTH(32)) reg_ex_icode   (.dout(ex_icode),   .din(id_icode),     .en(ex_control_load), .clk(clk));
    lmdffe #(.WIDTH(32)) reg_mm_icode(.dout(mm_icode),  .din(ex_icode),   .en(ex_idone), .clk(clk));

    // CM stage — commit-path pipeline registers (MM → CM, EX+2)
    logic [11:0] cm_funct12;
    logic [2:0]  cm_funct3;
    logic [31:0] cm_aop;
    logic [31:0] cm_icode;
    logic cm_sret_encoding, cm_sfence_encoding;
    // Carry exact instruction classification with the CM instruction owner.
    // Decoding before this register cuts the 32-bit comparator from the
    // commit exception/debug/redirect cone without changing trap timing.
    logic cm_ecall_encoding, cm_ebreak_encoding, cm_mret_encoding, cm_dret_encoding, cm_wfi_encoding;
    if (ENABLE_SMODE) begin : gen_smode_commit_decode
        lmdffe #(.WIDTH(1)) reg_cm_ecall_encoding (
            .dout(cm_ecall_encoding), .din(mm_funct12 == 12'h000),
            .en(mm_cmvld), .clk(clk));
        lmdffe #(.WIDTH(1)) reg_cm_ebreak_encoding (
            .dout(cm_ebreak_encoding), .din(mm_funct12 == 12'h001),
            .en(mm_cmvld), .clk(clk));
        lmdffe #(.WIDTH(1)) reg_cm_mret_encoding (
            .dout(cm_mret_encoding), .din(mm_funct12 == 12'h302),
            .en(mm_cmvld), .clk(clk));
        lmdffe #(.WIDTH(1)) reg_cm_dret_encoding (
            .dout(cm_dret_encoding), .din(mm_funct12 == 12'h7B2),
            .en(mm_cmvld), .clk(clk));
        lmdffe #(.WIDTH(1)) reg_cm_wfi_encoding (
            .dout(cm_wfi_encoding), .din(mm_funct12 == 12'h105),
            .en(mm_cmvld), .clk(clk));
        lmdffe #(.WIDTH(1)) reg_cm_sret_encoding (
            .dout(cm_sret_encoding), .din(mm_icode == 32'h10200073),
            .en(mm_cmvld), .clk(clk));
        lmdffe #(.WIDTH(1)) reg_cm_sfence_encoding (
            .dout(cm_sfence_encoding), .din((mm_icode & 32'hfe007fff) == 32'h12000073),
            .en(mm_cmvld), .clk(clk));
    end else begin : gen_no_smode_commit_decode
        assign cm_ecall_encoding = 1'b0;
        assign cm_ebreak_encoding = 1'b0;
        assign cm_mret_encoding = 1'b0;
        assign cm_dret_encoding = 1'b0;
        assign cm_wfi_encoding = 1'b0;
        assign cm_sret_encoding = 1'b0;
        assign cm_sfence_encoding = 1'b0;
    end
    lmdffe #(.WIDTH(1))  reg_cm_epinst (.dout(cm_epinst),  .din(mm_epinst),    .en(mm_cmvld), .clk(clk));
    lmdffe #(.WIDTH(1))  reg_cm_ilinst (.dout(cm_ilinst),  .din(mm_ilinst),    .en(mm_cmvld), .clk(clk));
    lmdffe #(.WIDTH(1))  reg_cm_ldinst (.dout(cm_ldinst),  .din(mm_ldinst),    .en(mm_cmvld), .clk(clk));
    lmdffe #(.WIDTH(1))  reg_cm_stinst (.dout(cm_stinst),  .din(mm_stinst),    .en(mm_cmvld), .clk(clk));
    lmdffe #(.WIDTH(1))  reg_cm_csinst (.dout(cm_csinst),  .din(mm_csinst),    .en(mm_cmvld), .clk(clk));
    lmdffe #(.WIDTH(1))  reg_cm_dvinst (.dout(cm_dvinst),  .din(mm_dvinst),    .en(mm_cmvld), .clk(clk));
    lmdffe #(.WIDTH(1))  reg_cm_amoinst(.dout(cm_amoinst), .din(mm_amoinst),   .en(mm_cmvld), .clk(clk));
    // Carry the MM IRQ look-ahead decision into CM.  Detecting a newly asserted
    // IRQ only at CM would be too late for mm_flushpending to hold back the
    // younger instruction.
    lmdffe #(.WIDTH(1)) reg_cm_irq_candidate (
        .dout(cm_irq_candidate), .din(mm_irq_candidate),
        .en(mm_cmvld), .clk(clk)
    );
    lmdffe #(.WIDTH(32)) reg_cm_instpc (.dout(cm_instpc),  .din(mm_instpc),    .en(mm_cmvld), .clk(clk));
    lmdffe #(.WIDTH(32)) reg_cm_next_pc(.dout(cm_next_pc), .din(mm_next_pc),   .en(mm_cmvld), .clk(clk));
    lmdffe #(.WIDTH(12)) reg_cm_funct12(.dout(cm_funct12), .din(mm_funct12),   .en(mm_cmvld), .clk(clk));
    lmdffe #(.WIDTH(3))  reg_cm_funct3 (.dout(cm_funct3),  .din(mm_funct3),    .en(mm_cmvld), .clk(clk));
    lmdffe #(.WIDTH(32)) reg_cm_aop    (.dout(cm_aop),     .din(mm_aop),       .en(mm_cmvld), .clk(clk));
    lmdffe #(.WIDTH(32)) reg_cm_icode  (.dout(cm_icode),   .din(mm_icode),     .en(mm_cmvld), .clk(clk));


    // GPR
    logic        ex_wbwren;
    logic        id_ex_forward_valid;
    logic [4:0]  ex_wbdst;
    logic [31:0] ex_wbdata;

    logic        wb_wbwren;
    logic        wb_rvt_release_en;
    logic        wb_id_bypass_en;
    logic [4:0]  wb_wbdst;
    logic [31:0] wb_wbdata;

    logic [31:0] mm_lddata;

    // Commit-safe load writeback.
    // mm_lddone is the data-ready signal for ID bypass / stall suppression.
    // wb_ldwren is the commit-safe enable for GPR write port 1 and RVT wb1;
    // it fires only when a load has both committed at CM and its data is known.
    // The logic is placed after the RVT instance; cm_ld_commit is assigned
    // after cm_lsma becomes available in the CM-stage section below.
    logic        cm_ld_commit;           // load commits at CM (non-misaligned)
    logic        wb_ldwren;              // WB: commit-safe load GPR / RVT write enable
    logic [4:0]  wb_lddst;              // WB: commit-safe load write destination (from FF)
    logic [31:0] wb_lddata;             // WB: commit-safe load write data (from FF)
    logic        nn_ld_buf_valid;        // fast-load buffer: data arrived before commit
    logic [4:0]  nn_ld_buf_dst;         // fast-load buffer: destination register
    logic [31:0] nn_ld_buf_data;        // fast-load buffer: load data
    logic [2:0]  nn_ld_cnt;             // slow-load counter: committed loads awaiting data
    logic        nn_ld_data_for_stage;   // enable: latch mm_ld* into staging FFs
    logic        wb_ld_stage_wren;       // 1-cycle delayed write enable (staged paths)
    logic [4:0]  wb_ld_stage_dst;        // staging FF: load destination (immediate/slow)
    logic [31:0] wb_ld_stage_data;       // staging FF: load data (immediate/slow)




    logic id_rs1_wb_load_match, id_rs2_wb_load_match, id_rd_wb_load_match;

    // A divider can complete independently of a local load at commit.
    if (LOCAL_RAM_1CYCLE && !HAS_DIV) begin : gen_rf_2r1w
        logic [31:0] raw0, raw1;
        rf_2r1w gpr (
            .rdata0(raw0), .rdata1(raw1),
            .ridx0(id_rvdec.rs1), .ridx1(id_rvdec.rs2),
            .wen(wb_wbwren || wb_ldwren),
            .widx(wb_ldwren ? wb_lddst : wb_wbdst),
            .wdata(wb_ldwren ? wb_lddata : wb_wbdata),
            .clk(clk)
        );

        // Bypass eligibility can differ from the write enable during a flush.
        function automatic logic [31:0] read_gpr(
            input logic [4:0] idx, input logic load_match, input logic [31:0] raw
        );
            if (idx == 0) return 32'b0;
            if (wb_id_bypass_en && wb_wbdst == idx) return wb_wbdata;
            return load_match ? wb_lddata : raw;
        endfunction
        assign id_gpr0 = read_gpr(id_rvdec.rs1, id_rs1_wb_load_match, raw0);
        assign id_gpr1 = read_gpr(id_rvdec.rs2, id_rs2_wb_load_match, raw1);

`ifndef SYNTHESIS
        single_gpr_write: assert property (@(posedge clk) disable iff (rst)
            !(wb_wbwren && wb_ldwren));
`endif
    end else begin : gen_rf_2r2w
        rf_2r2w gpr (
            // Outputs
            .rdata0 (id_gpr0),
            .rdata1 (id_gpr1),
            // Inputs
            .ridx0  (id_rvdec.rs1),
            .ridx1  (id_rvdec.rs2),

            .wen0   (wb_wbwren),
            .bypass0_en(wb_id_bypass_en),
            .widx0  (wb_wbdst[4:0]),
            .wdata0 (wb_wbdata[31:0]),

            .wen1   (wb_ldwren),
            .widx1  (wb_lddst[4:0]),
            .wdata1 (wb_lddata[31:0]),
            .rd0_wb1_match(id_rs1_wb_load_match),
            .rd1_wb1_match(id_rs2_wb_load_match),
            .clk    (clk));
    end

    logic        id_rdbusy;

    logic        id_rvtrdwen;

    // ID-stage detection of minstret/instreth CSR reads.
    // These set the RVT busy bit so dependent instructions stall until WB,
    // preventing them from reading the stale EX-stage combinational value.
    logic id_cs_instret_any;
    assign id_cs_instret_any = id_rvdec.csinst &
        (id_icode[31:20] == 12'hB02 || id_icode[31:20] == 12'hC02 ||
         id_icode[31:20] == 12'hB82 || id_icode[31:20] == 12'hC82);

    // Only LD and DIV (plus CSR-instret) need RVT registration:
    // - LD has variable write-back latency → can cause out-of-order WB (WAW hazard)
    // - DIV has 1–33 cycle latency → same
    // - AMO blocks younger issue while it occupies EX, so it does not need RVT
    //   tracking.  Unsupported LR/SC encodings and misaligned AMOs have no
    //   ex_amo_done writeback, so registering them would leave rd permanently busy.
    //   See docs/pipeline.md, "AMO 命令と RVT".
    // - MUL writes at fixed EX+2 latency (same as ALU) → write order is always preserved;
    //   WAW is never a real hazard.  MUL RAW stalls are handled below by id_ml_stall.
    assign id_rvtrdwen = (id_rvdec.ldinst |
                          id_rvdec.dvinst |
                          id_cs_instret_any) & id_rvt_issue;


    // An older WB to the same rd must preserve a younger DIV's RVT owner
    // and must not bypass that old result to ID. The legacy GPR port can
    // commit the older value because the divider's own completion has
    // priority when it writes to that port.
    logic wb_rvt_inhibit;
    logic [4:0] wb_inhibit_rd;

    rvt
        #(.READ_CLEAR_BYPASS(!ENABLE_SMODE), .USE_OWNER_ENABLE(1'b0))
    rvt(
        // Outputs
        .rdv    (id_rdbusy ),
        .rs1v   (id_rs1busy),
        .rs2v   (id_rs2busy),
        // Inputs
        .rdwen  (id_rvtrdwen),
        .rd     (id_rvdec.rd),
        .rs1    (id_rvdec.rs1),
        .rs2    (id_rvdec.rs2),
        // An ordinary older ALU write may commit while a younger cached
        // load owns this rd. Only a tracked producer releases the reservation.
        .wb0wen (wb_rvt_release_en && (!DATA_STREAM || ex_dvdone ||
                                (wb_csdone && (wb_cs_instret || wb_cs_instreth)))),
        .wb0    (wb_wbdst[4:0]),
        .wb1wen ((wb_ldwren & (!ENABLE_PRECISE_MEMORY | cm_ldinst)) || mm_cancel_stream_rd),
        .wb1    (mm_cancel_stream_rd ? mm_icode[11:7] : wb_lddst[4:0]),
        // wb2: cancel a CM-stage reservation whose instruction cannot write back
        .wb2wen (cm_rvtcnl_dstv),
        .wb2    (cm_icode[11:7]),
        // wb3: cancel a tracked instruction squashed in EX by the flush
        .wb3wen (cm_rvtcnl_ex),
        .wb3    (ex_aldst[4:0]),
        .clk    (clk),
        .rst    (rst));


    // ================================================================
    // Commit-safe load GPR / RVT writeback
    // ================================================================
    // mm_lddone fires when load data is available (data-ready, used for
    // ID bypass and stall suppression only).
    // cm_ld_commit fires when the load commits at CM (EX+2): the safe
    // point to update architectural state.  Non-misaligned loads at CM
    // cannot be interrupted (cm_take_irq / cm_take_debug both exclude
    // cm_ldinst); a misaligned load is cancelled by cm_rvtcnl_dstv.
    // Single-step (cm_step_debug) fires here but still commits the load.
    // cm_ld_commit is assigned after cm_lsma is available (~line 1085).
    //
    // Three cases for the relationship between cm_ld_commit and mm_lddone:
    //   nn_ld_commit_for_buf: cm_ld_commit fires for a buffered fast load
    //                         (data arrived 1+ cycles before commit, stored
    //                         in fast-load buffer).  wb_ldwren fires this
    //                         cycle, data sourced from nn_ld_buf_*.
    //   nn_ld_commit_imm    : cm_ld_commit and mm_lddone fire simultaneously
    //                         (two-cycle or store-fwd load).  Data is staged
    //                         through wb_ld_stage_* FFs; wb_ldwren fires one
    //                         cycle later from the staged values.
    //   nn_ld_cnt_inc/dec   : different loads: commit without data (count++),
    //                         or slow data for a committed load arrives and
    //                         is staged; wb_ldwren fires one cycle later.
    //
    // All wb_ld* signals are driven exclusively from flip-flop outputs so
    // that no MM-stage combinatorial path reaches the GPR write port.
    logic nn_ld_commit_for_buf;
    logic nn_ld_commit_imm;
    logic nn_ld_cnt_inc;
    logic nn_ld_cnt_dec;

    assign nn_ld_commit_for_buf = cm_ld_commit & nn_ld_buf_valid;
    // nn_ld_commit_imm: same load fires at both ports simultaneously.
    // Requires no older committed-but-waiting loads (count==0) and
    // no existing fast-load buffer (buf_valid==0).  LSU preserves load
    // completion order by blocking store-buffer forwarding while an older
    // external load response is pending, so mm_lddone cannot be a younger
    // load completion in this state.
    assign nn_ld_commit_imm     = cm_ld_commit & mm_lddone
                                  & ~nn_ld_buf_valid & (nn_ld_cnt == 0);

    // wb_ldwren: commit-safe GPR / RVT write.
    // Fast-load path: nn_ld_commit_for_buf fires directly at commit.
    // Immediate/slow path: data is first staged through wb_ld_stage_* FFs;
    // wb_ld_stage_wren (1-cycle delayed) fires when the staged data is ready.
    // Local RAM returns each load in its commit slot.
    assign wb_ldwren = LOCAL_RAM_1CYCLE ? (cm_ld_commit && mm_lddone) :
                        ENABLE_PRECISE_MEMORY ? cm_precise_writeback :
                        ((ex_amo_done & ~ex_amo_fault) |
                         nn_ld_commit_for_buf | wb_ld_stage_wren);
    // Queued path: always source from FFs, never directly from MM-stage mm_ld*.
    // nn_ld_commit_for_buf selects the fast-load buffer (nn_ld_buf_*).
    // Otherwise use the staging FFs (wb_ld_stage_*), valid when wb_ld_stage_wren=1.
    assign wb_lddst  = LOCAL_RAM_1CYCLE ? mm_lddst :
                       ENABLE_PRECISE_MEMORY ? cm_icode[11:7] : ex_amo_done ? ex_aldst :
                       nn_ld_commit_for_buf ? nn_ld_buf_dst  : wb_ld_stage_dst;
    assign wb_lddata = LOCAL_RAM_1CYCLE ? mm_lddata :
                       ENABLE_PRECISE_MEMORY ? cm_precise_result : ex_amo_done ? ex_amo_result :
                       nn_ld_commit_for_buf ? nn_ld_buf_data : wb_ld_stage_data;

    // Compare each producer's registered destination before selecting the
    // WB data source. Keep the actual GPR write index and priority separate.
    function automatic logic wb_load_matches(input logic [4:0] reg_idx);
        if (LOCAL_RAM_1CYCLE)
            return wb_ldwren && reg_idx == wb_lddst;
        if (ENABLE_PRECISE_MEMORY)
            return cm_precise_writeback && reg_idx == cm_icode[11:7];
        return wb_ldwren &&
            ((ex_amo_done && reg_idx == ex_aldst) ||
             (!ex_amo_done && nn_ld_commit_for_buf && reg_idx == nn_ld_buf_dst) ||
             (!ex_amo_done && !nn_ld_commit_for_buf && reg_idx == wb_ld_stage_dst));
    endfunction
    assign id_rs1_wb_load_match = wb_load_matches(id_rvdec.rs1);
    assign id_rs2_wb_load_match = wb_load_matches(id_rvdec.rs2);
    assign id_rd_wb_load_match = wb_load_matches(id_rvdec.rd);
`ifndef SYNTHESIS
    wb_load_match_equivalent: assert property (@(posedge clk) disable iff (rst)
        {id_rs1_wb_load_match, id_rs2_wb_load_match, id_rd_wb_load_match} ==
        ({3{wb_ldwren}} & {id_rvdec.rs1 == wb_lddst, id_rvdec.rs2 == wb_lddst,
                         id_rvdec.rd == wb_lddst}));
`endif

    // nn_ld_cnt_inc: a load commits without its data available this cycle.
    // Excludes: commit for the buffered load (nn_ld_commit_for_buf) and the
    // simultaneous commit+data case (nn_ld_commit_imm).
    assign nn_ld_cnt_inc = !ENABLE_PRECISE_MEMORY & cm_ld_commit & ~nn_ld_buf_valid & ~nn_ld_commit_imm;
    // nn_ld_cnt_dec: data arrives for a previously committed (slow) load.
    assign nn_ld_cnt_dec = mm_lddone & (nn_ld_cnt > 0);
    // Note: nn_ld_cnt_inc and nn_ld_cnt_dec can both fire in the same cycle
    // when two different loads are involved (one new commit without data,
    // one old data arriving).  Net effect is zero — counter unchanged.

    // Fast-load data buffer: holds data when mm_lddone fires before commit.
    // Cleared when its commit arrives (nn_ld_commit_for_buf).
    // Can be overwritten in the same cycle if a new fast load's data arrives
    // while the old entry is being consumed by nn_ld_commit_for_buf.
    always_ff @(posedge clk) begin
        if (rst) begin
            nn_ld_buf_valid <= 1'b0;
        end else begin
            if (nn_ld_commit_for_buf) nn_ld_buf_valid <= 1'b0;
            // Buffer when data arrives without a matching immediate commit.
            // count==0 ensures this mm_lddone is not for an older committed
            // load (which would be handled by the nn_ld_cnt_dec / slow path).
            if (mm_lddone & ~nn_ld_commit_imm & (nn_ld_cnt == 0)) begin
                nn_ld_buf_valid <= 1'b1;
                nn_ld_buf_dst   <= mm_lddst;
                nn_ld_buf_data  <= mm_lddata;
            end
        end
    end

    // Slow-load commit counter.
    always_ff @(posedge clk) begin
        if (rst) begin
            nn_ld_cnt <= 3'd0;
        end else begin
            if      ( nn_ld_cnt_inc & ~nn_ld_cnt_dec) nn_ld_cnt <= nn_ld_cnt + 1;
            else if (~nn_ld_cnt_inc &  nn_ld_cnt_dec) nn_ld_cnt <= nn_ld_cnt - 1;
            // nn_ld_cnt_inc & nn_ld_cnt_dec simultaneously: net 0 → no assignment.
            // ~nn_ld_cnt_inc & ~nn_ld_cnt_dec: no change.
        end
    end

    // Staging pipeline registers for immediate/slow-load paths.
    // nn_ld_data_for_stage fires when mm_lddone carries data for a committed
    // load but that data has not yet been registered (immediate case: commit
    // fires simultaneously with data; slow case: commit already passed, cnt>0).
    // This latches mm_lddst/mm_lddata one cycle so wb_lddst/wb_lddata are
    // always sourced from FFs rather than combinatorial MM-stage signals.
    assign nn_ld_data_for_stage = mm_lddone & (nn_ld_commit_imm | (nn_ld_cnt > 0));
    lmdffe #(.WIDTH(5))  reg_wb_ld_stage_dst  (.dout(wb_ld_stage_dst),  .din(mm_lddst),  .en(nn_ld_data_for_stage), .clk(clk));
    lmdffe #(.WIDTH(32)) reg_wb_ld_stage_data (.dout(wb_ld_stage_data), .din(mm_lddata), .en(nn_ld_data_for_stage), .clk(clk));
    always_ff @(posedge clk) begin
        if (rst) wb_ld_stage_wren <= 1'b0;
        else     wb_ld_stage_wren <= nn_ld_data_for_stage;
    end


    // Bypass-aware stall suppression: suppress rs1/rs2 busy ONLY when the
    // instruction that set the busy bit (LD or DIV) completes via bypass.
    // wb_ldwren covers the cycle after mm_lddone for staged paths (immediate
    // and slow loads): the first dependent instruction already dispatched via
    // the mm_lddone bypass; wb_ldwren suppresses stalls for the second.
    // MUL is no longer in the RVT, so id_rs1busy/id_rs2busy never fire for
    // MUL destinations; MUL RAW stalls are handled by id_ml_stall below.
    // Separate the saved data source from the check that releases a RAW hazard.
    // A failed or superseded memory owner cannot make its consumer ready.
    wire id_load_forward_valid = LOAD_FORWARD ? mm_stream_load_hit : mm_lddone;
    wire id_select_mm_load = LOAD_FORWARD ? (mm_slot_valid && mm_data_stream && mm_ldinst) : mm_lddone;
    wire [4:0] id_load_forward_dst = LOAD_FORWARD ? mm_icode[11:7] : mm_lddst;
    wire [31:0] id_load_forward_data = LOAD_FORWARD ? mm_stream_result : mm_lddata;
    logic id_rs1bypassed, id_rs2bypassed;
    assign id_rs1bypassed = ((id_rvdec.rs1 == id_load_forward_dst) & id_load_forward_valid) |
                            id_rs1_wb_load_match |
                            ((id_rvdec.rs1 == ex_dvdst)  & ex_dvdone) ;
    assign id_rs2bypassed = ((id_rvdec.rs2 == id_load_forward_dst) & id_load_forward_valid) |
                            id_rs2_wb_load_match |
                            ((id_rvdec.rs2 == ex_dvdst)  & ex_dvdone) ;

    // WAW stall suppression for LD and DIV: allow the consumer to proceed the
    // same cycle the producer's result arrives via bypass, rather than waiting
    // one extra cycle for the RVT bit to be cleared by the WB stage.
    // MUL is no longer tracked in the RVT so no MUL-specific conditions needed.
    // LD, DIV, and CSR-instret consumers are excluded: their variable-latency
    // WB could arrive after the producer clears the RVT, creating a stale-read
    // window where a dependent instruction reads incorrect data.
    logic id_rdbypassed;
    assign id_rdbypassed = ~id_fields.hazards[4] &
                           (((id_rvdec.rd == id_load_forward_dst) & id_load_forward_valid) |
                            id_rd_wb_load_match |
                            ((id_rvdec.rd == ex_dvdst)  & ex_dvdone));
`ifndef SYNTHESIS
    // Compare the stored class with the current instruction's decode, so a
    // wrong capture/hold/flush association cannot silently alter WAW bypass.
    id_waw_class_identity: assert property (@(posedge clk) disable iff (rst)
        id_vld |-> id_fields.hazards[4] ==
            (id_rvdec.ldinst | id_rvdec.dvinst | id_cs_instret_any));
`endif

    // MUL RAW stall:
    // - any MUL-family op in EX stalls a dependent dist-0 consumer until the
    //   op reaches EB;
    // - high-half MULH/MULHU/MULHSU ops in EB stall one extra cycle because
    //   only low MUL results are available for EB bypass.  High-half results
    //   are retimed inside MLU and forwarded from WB/EC.
    // x0 destinations are no-ops; no consumer ever needs to wait for them.
    logic id_ml_stall;
    logic id_ml_ex_stall;
    logic id_ml_eb_stall;
    // S-profile issue already rejects both flush conditions. Use the raw EX
    // owner here to keep late flush decoding out of the MUL dependency path.
    assign id_ml_ex_stall = (ENABLE_SMODE ? (ex_exvld & ex_mlinst) : ex_mlinstvld) &
        (ex_aldst != 5'b0) & (
        (id_hazard_rs1 &
         (id_rvdec.rs1 == ex_aldst)) |
        // rs2: stall when rs2 comes from the register file (normal or store-data path).
        (id_hazard_mul_rs2 &
         (id_rvdec.rs2 == ex_aldst)));
    assign id_ml_eb_stall = eb_mlvld & eb_hisel & (eb_mldst != 5'b0) & (
        (id_hazard_rs1 &
         (id_rvdec.rs1 == eb_mldst)) |
        (id_hazard_mul_rs2 &
         (id_rvdec.rs2 == eb_mldst)));
    assign id_ml_stall = id_ml_ex_stall | id_ml_eb_stall;

    assign id_gprbusy = (id_rdbusy & id_hazard_dst & ~id_rdbypassed) |
                        (id_rs1busy & ~id_rs1bypassed & id_hazard_rs1) |
                        (id_rs2busy & ~id_rs2bypassed & id_hazard_rs2) |
                        id_ml_stall;


    // Bypass
    // Priority (later overwrites earlier — freshest value wins):
    //   1. GPR read (includes same-cycle WB write-through in rf_2r2w)
    //   2. mm_lddone: load completion at MM (data-ready bypass)
    //   3. mm_alwren: ALU/CSR at MM (= EX+1)
    //   4. eb_mldone: low MUL at EB (= EX+1)
    //      High-half MULH/MULHU/MULHSU results are available from WB/EC only.
    //   5. ex_wbwren: ALU at EX (freshest, combinational)
    //   6. x0 hardwired zero
    logic [31:0] id_aop, id_bop;
    logic        id_csr_ex_stall;
    logic        id_csr_sameaddr_stall;

    function automatic logic csr_read_depends(input logic [11:0] read_addr,
                                               input logic [11:0] write_addr);
        // mcounteren changes permission of the counter aliases, not their data.
        return (read_addr == write_addr) |
               (is_sat_csr(read_addr) && is_sat_csr(write_addr)) |
               // The two machine cycle halves and their read-only aliases
               // share one counter. CY inhibition changes this same owner.
               // S-mode already orders every CSR through commit below.
               (!ENABLE_SMODE &&
                ((write_addr == 12'hB00) || (write_addr == 12'hB80) ||
                 (write_addr == 12'h320)) &&
                ((read_addr == 12'hB00) || (read_addr == 12'hB80) ||
                 (read_addr == 12'hC00) || (read_addr == 12'hC80))) |
               (ENABLE_UMODE && (write_addr == 12'h306) &&
                ((read_addr == 12'hC00) || (read_addr == 12'hC01) ||
                 (read_addr == 12'hC02) || (read_addr == 12'hC80) ||
                 (read_addr == 12'hC81) || (read_addr == 12'hC82)));
    endfunction

    // CSR, Sv32 B-extension results, and pipelined CPOP use the MM bypass.
    // Hold a dependent consumer while that exact producer still owns EX.
    assign id_csr_ex_stall = ex_exvld &
        (ex_csinst | (ENABLE_SV32 && ex_bminst) | ex_cpop) & ex_dstvld & (ex_aldst != 5'b0) & (
        (~id_rvdec.rs1zero & ~id_rvdec.rs1imm & (~id_rvdec.rs1pc | id_rvdec.jalr) &
         (id_rvdec.rs1 == ex_aldst)) |
        ((~id_rvdec.rs2imm | id_rvdec.stinst) & ~id_rvdec.rs2four & ~id_rvdec.csinst &
         (id_rvdec.rs2 == ex_aldst))
    );
    assign id_csr_sameaddr_stall = id_rvdec.csinst & (
        // SATI implicitly writes both aliases, even for rd=x0. Only a
        // subsequent CSR access needs to wait. SATI can issue back-to-back.
        (is_sat_csr(id_icode[31:20]) &&
         ((ex_exvld && is_sati(ex_icode)) || (mm_cmvld && is_sati(mm_icode)))) |
        (ex_exvld & ex_csr_writes & csr_read_depends(id_icode[31:20], ex_bop[11:0])) |
        (mm_cmvld & mm_csinst &
         (((mm_funct3[1:0] == 2'b01) | (mm_icode[19:15] != 5'b0)) &&
          csr_read_depends(id_icode[31:20], mm_funct12[11:0])))
    );
    // S aliases, delegation and counter permissions share CSR state. The
    // initial S profile orders every younger instruction after older CSR
    // commits, including the committing edge. Interrupt-enabling writes must
    // expose an empty boundary before younger architectural effects occur.
    // Keep the established M/U dependency path when S is disabled.
    logic id_smode_csr_order;
    assign id_smode_csr_order = ENABLE_SMODE &&
        ((ex_exvld && ex_csinst) || (mm_cmvld && mm_csinst) ||
         (cm_cmvld && cm_csinst) || (ENABLE_SV32 &&
          ((ex_exvld && ex_sv32_sync_encoding) ||
           (mm_cmvld && sv32_sync_instruction(mm_icode)) ||
           (cm_cmvld && cm_sfence_encoding))));
    assign id_csr_hazard = id_csr_ex_stall | id_csr_sameaddr_stall | id_smode_csr_order;

    function automatic logic pmp_write_instruction(input logic [31:0] instruction);
        return instruction[6:0] == 7'b1110011 && instruction[13:12] != 0 &&
               (instruction[13:12] == 2'b01 || instruction[19:15] != 0) &&
               (instruction[31:22] == 10'h0e8 || instruction[31:24] == 8'h3b);
    endfunction
    function automatic logic satp_write_instruction(input logic [31:0] instruction);
        return instruction[6:0] == 7'b1110011 && instruction[13:12] != 0 &&
               (instruction[13:12] == 2'b01 || instruction[19:15] != 0) &&
               instruction[31:20] == 12'h180;
    endfunction
    function automatic logic sv32_sync_instruction(input logic [31:0] instruction);
        return satp_write_instruction(instruction) || pmp_write_instruction(instruction) ||
               ((instruction & 32'hfe007fff) == 32'h12000073);
    endfunction
    logic cm_pmp_write_encoding, cm_satp_write_encoding;
    if (ENABLE_SV32) begin : gen_sv32_sync_predecode
        // This predicate has exactly the same capture/hold owner as ex_icode.
        // Moving only the pure encoding test removes wide EX decode from the
        // completion/bypass path without changing drain or flush ordering.
        lmdffe #(.WIDTH(1)) reg_ex_sv32_sync_encoding (
            .dout(ex_sv32_sync_encoding), .din(sv32_sync_instruction(id_icode)),
            .en(ex_control_load), .clk(clk));
`ifndef SYNTHESIS
        sv32_sync_encoding_identity: assert property (@(posedge clk) disable iff (rst)
            ex_exvld |-> ex_sv32_sync_encoding == sv32_sync_instruction(ex_icode));
`endif
    end else begin : gen_no_sv32_sync_predecode
        assign ex_sv32_sync_encoding = 1'b0;
    end

    if (ENABLE_SV32) begin : gen_sv32_sync
        lmdffe #(.WIDTH(1)) reg_cm_satp_write_encoding (
            .dout(cm_satp_write_encoding), .din(satp_write_instruction(mm_icode)),
            .en(mm_cmvld), .clk(clk));
        wire nn_sync = ex_exvld && ex_sv32_sync_encoding;
        assign nn_mmu_flush = nn_sync && !nn_mmu_sync_done;
        assign ex_mmu_sync_wait = nn_sync &&
            (!nn_mmu_sync_done || !nn_pma_drained || nn_if_pmp_busy || nn_pmp_data_busy ||
             nn_pte_busy || (|nn_sv32_bus_busy) || nn_precise_busy || ex_amo_busy);
        always_ff @(posedge clk) begin
            if (rst || cm_flushpipe || ex_idone) nn_mmu_sync_done <= 1'b0;
            else if (nn_mmu_flush && nn_mmu_flush_ready) nn_mmu_sync_done <= 1'b1;
        end
    end else begin : gen_no_sv32_sync
        assign cm_satp_write_encoding = 1'b0;
        assign nn_mmu_flush = 1'b0;
        assign nn_mmu_sync_done = 1'b0;
        assign ex_mmu_sync_wait = 1'b0;
    end
    generate
        if (ENABLE_PMP) begin : gen_pmp_commit_decode
            lmdffe #(.WIDTH(1)) reg_cm_pmp_write_encoding (
                .dout(cm_pmp_write_encoding), .din(pmp_write_instruction(mm_icode)),
                .en(mm_cmvld), .clk(clk));
        end else begin : gen_no_pmp_commit_decode
            assign cm_pmp_write_encoding = 1'b0;
        end
    endgenerate
    // Stop new prefetches before waiting for the existing fetch owner to drain.
    // Buffer contents are discarded at successful CSR commit, not while the
    // CSR instruction itself still needs to advance through the pipeline.
    // Sv32 synchronization already includes every PMP write and all of
    // its drain conditions. Keep the shared EX predicate as the sole owner
    // of that wait instead of decoding the same instruction after the FF.
    assign nn_if_pmp_stop = nn_icache_stop || (ENABLE_PMP && cm_cmvld && cm_pmp_write_encoding) ||
        (ENABLE_PMP && !ENABLE_SV32 &&
         ((id_vld && pmp_write_instruction(id_icode)) ||
          (ex_exvld && pmp_write_instruction(ex_icode)) ||
          (mm_cmvld && pmp_write_instruction(mm_icode)))) || (ENABLE_SV32 &&
         ((id_vld && sv32_sync_instruction(id_icode)) ||
          (ex_exvld && ex_sv32_sync_encoding) ||
          (mm_cmvld && sv32_sync_instruction(mm_icode)) ||
          (cm_cmvld && (cm_satp_write_encoding || cm_sfence_encoding))));
    assign ex_pmp_update_wait = ENABLE_PMP && !ENABLE_SV32 && ex_exvld &&
        pmp_write_instruction(ex_icode) &&
        (!nn_pma_drained || nn_if_pmp_busy || nn_pmp_data_busy || nn_precise_busy || ex_amo_busy);

    if (1'b1) begin : gen_registered_operand_select
        wire nn_mul_match = id_rvdec.rs1 == eb_mldst && eb_mldone;
        wire nn_alu_match = id_rvdec.rs1 == mm_aldst && mm_alfwdwren;
        wire nn_load_match = id_rvdec.rs1 == id_load_forward_dst && id_select_mm_load;
        // Resolve producer priority on one-bit selectors before the data mux.
        // The RF still owns its unchanged WB0/WB1 write-through behavior.
        (* syn_keep = 1 *) wire [3:0] nn_select = {
            (id_rvdec.rs1 != 0) && nn_mul_match,
            (id_rvdec.rs1 != 0) && !nn_mul_match && nn_alu_match,
            (id_rvdec.rs1 != 0) && !nn_mul_match && !nn_alu_match && nn_load_match,
            (id_rvdec.rs1 != 0) && !(nn_mul_match || nn_alu_match || nn_load_match)};
        assign id_rs1_registered = ({32{nn_select[3]}} & eb_mldata) |
            ({32{nn_select[2]}} & mm_alfwddata) |
            ({32{nn_select[1]}} & id_load_forward_data) |
            ({32{nn_select[0]}} & id_gpr0);
    end
    if (!ENABLE_SV32) begin : gen_standard_operand_select
        // Include the EX producer and x0 in the scalar priority decision.
        // Each payload crosses only the final parallel data selection before
        // the address adder; producer precedence and every bypass cycle stay.
        wire ex_match = id_rvdec.rs1 == ex_wbdst && id_ex_forward_valid;
        wire mul_match = id_rvdec.rs1 == eb_mldst && eb_mldone;
        wire alu_match = id_rvdec.rs1 == mm_aldst && mm_alfwdwren;
        wire load_match = id_rvdec.rs1 == id_load_forward_dst && id_select_mm_load;
        (* syn_keep = 1 *) wire [4:0] select_source = {
            (id_rvdec.rs1 != 0) && ex_match,
            (id_rvdec.rs1 != 0) && !ex_match && mul_match,
            (id_rvdec.rs1 != 0) && !ex_match && !mul_match && alu_match,
            (id_rvdec.rs1 != 0) && !ex_match && !mul_match && !alu_match && load_match,
            (id_rvdec.rs1 != 0) && !(ex_match || mul_match || alu_match || load_match)};
        assign id_rs1data = ({32{select_source[4]}} & ex_wbdata) |
            ({32{select_source[3]}} & eb_mldata) |
            ({32{select_source[2]}} & mm_alfwddata) |
            ({32{select_source[1]}} & id_load_forward_data) |
            ({32{select_source[0]}} & id_gpr0);
    end else begin : gen_sv32_operand_select
        always_comb begin
            id_rs1data = id_rs1_registered;
            if ((id_rvdec.rs1 == ex_wbdst) && id_ex_forward_valid) id_rs1data = ex_wbdata;
            if (id_rvdec.rs1 == 5'b0) id_rs1data = 32'b0;
        end
    end

    always_comb begin
        id_rs2data = id_gpr1;
        if ((id_rvdec.rs2 == id_load_forward_dst)  && id_select_mm_load)    begin id_rs2data = id_load_forward_data;    end
        if ((id_rvdec.rs2 == mm_aldst)  && mm_alfwdwren) begin id_rs2data = mm_alfwddata; end
        if ((id_rvdec.rs2 == eb_mldst)  && eb_mldone)    begin id_rs2data = eb_mldata;    end
        if ((id_rvdec.rs2 == ex_wbdst) && id_ex_forward_valid)
            begin id_rs2data = ex_wbdata; end
        if (id_rvdec.rs2 == 5'b0)                         begin id_rs2data = 32'b0;        end
    end

    // Zilx uses rs1 as the index, rs2 as the base. Decode before
    // scaling so ordinary AMOs always retain their original address.
    wire id_zilx = ENABLE_ZILX && id_rvdec.ldinst && id_icode[6:0] == 7'h2f;
    wire [1:0] id_scale = id_zilx && id_icode[30] ? id_icode[13:12] : 2'b0;
    always_comb begin
        id_aop = id_rs1data << id_scale;
        if (id_rvdec.rs1zero) begin id_aop = 32'b0;                   end
        if (id_rvdec.rs1imm)  begin id_aop = {27'b0,id_icode[19:15]}; end
        if (id_rvdec.rs1pc)   begin id_aop = id_instpc;               end
    end

    always_comb begin
        id_bop = id_rs2data;
        if (id_rvdec.rs2imm)  begin id_bop = id_imm; end
        if (id_rvdec.rs2four) begin id_bop = 32'd4;  end
    end


    lmdffe #(.WIDTH(32)) reg_ex_aop (.dout(ex_aop), .din(id_aop), .en(ex_control_load), .clk(clk));
    lmdffe #(.WIDTH(32)) reg_ex_bop (.dout(ex_bop), .din(id_bop), .en(ex_control_load), .clk(clk));


    logic [4:0]     id_dstidx;
    logic           id_dstvld;

    assign id_dstidx = id_rvdec.rd;
    assign id_dstvld = id_hazard_dst & ~id_rvdec.ldinst & ~id_rvdec.mlinst &
                       ~id_rvdec.dvinst & ~id_rvdec.amoinst;



    // Execute
    logic [4:0]     ex_dstidx;

    lmdffe #(.WIDTH(5)) reg_ex_dstidx (.dout(ex_dstidx), .din(id_dstidx), .en(ex_control_load), .clk(clk));
    lmdffe #(.WIDTH(1)) reg_ex_dstvld (.dout(ex_dstvld), .din(id_dstvld), .en(ex_control_load), .clk(clk));

    logic [2:0]     id_funct3;
    assign id_funct3 = ((id_rvdec.ifmt == LMtop_pkg::U_type)||
                        (id_rvdec.ifmt == LMtop_pkg::J_type) ) ? 3'b000 : id_icode[14:12];


    lmdffe #(.WIDTH(3)) reg_ex_funct3 (.dout(ex_funct3), .din(id_funct3), .en(ex_control_load), .clk(clk));

    logic           id_subsra;
    logic           ex_subsra;
    assign id_subsra = id_rvdec.subsra;

    lmdffe #(.WIDTH(1)) reg_ex_subsra (.dout(ex_subsra), .din(id_subsra), .en(ex_control_load), .clk(clk));


    logic           ex_exvld_in;

    // LD/ST-in-EX stall: hold LD/ST in EX only when the LSU issue FIFO cannot
    // accept another operation.  The LSU itself pipelines independent loads so
    // consecutive LDs can issue one request per cycle.
    logic           ex_lsready;
    logic           ex_pma_data_fault, ex_pma_inst_fault, ex_pma_wait;
    logic           nn_data_pma_valid, nn_data_pma_allowed, nn_atomic_pma_allowed;
    logic           nn_data_pma_ordered;
    wire ex_data_pma_wait = ENABLE_DCACHE && ex_mmu_needed && nn_mmu_data_ok && !nn_data_pma_valid;
    lm_region_pkg::request_attr_t ex_amo_attr;
    if (ENABLE_DCACHE) begin : gen_registered_data_pma
    wire nn_data_pma_allowed_raw = lm_region_pkg::access_allowed_aligned(
        ex_physical_lsaddr, ex_funct3[1:0], ex_ldinst, ex_stinst, 1'b0, REGIONS);
    wire nn_data_pma_ordered_raw = lm_region_pkg::access_is_ordered_aligned(
        ex_physical_lsaddr, ex_funct3[1:0], ex_ldinst, ex_stinst, REGIONS);
    wire nn_atomic_pma_allowed_raw = (((ex_icode[31:27] == LMtop_pkg::AMO_OP_LR) ||
                                  (ex_icode[31:27] == LMtop_pkg::AMO_OP_SC)) ?
                                  ex_amo_attr.pma.lrsc_word : ex_amo_attr.pma.amo_word) &&
        (!ENABLE_PMA || lm_region_pkg::atomic_access_allowed_aligned(ex_physical_amoaddr,
            ex_amo_lr, ex_icode[31:27] == LMtop_pkg::AMO_OP_SC, REGIONS));
        // Translation holds PA and EX holds the access type. Save the static
        // physical-map result before admitting PMP, then keep it through EX
        // completion. This cuts PA decode out of the high-fanout completion
        // path and cannot leave an early PMP owner behind on a PMA fault.
        always_ff @(posedge clk) begin
            if (rst || cm_flushpipe || ex_idone) begin
                nn_data_pma_valid <= 1'b0;
            end else if (ex_mmu_needed && nn_mmu_data_ok && !nn_data_pma_valid) begin
                nn_data_pma_valid <= 1'b1;
                nn_data_pma_allowed <= nn_data_pma_allowed_raw;
                nn_atomic_pma_allowed <= nn_atomic_pma_allowed_raw;
                nn_data_pma_ordered <= nn_data_pma_ordered_raw;
            end
        end
`ifndef SYNTHESIS
        saved_physical_map: assert property (@(posedge clk) disable iff (rst)
            nn_data_pma_valid && ex_exvld |->
                nn_data_pma_allowed == nn_data_pma_allowed_raw &&
                nn_atomic_pma_allowed == nn_atomic_pma_allowed_raw &&
                nn_data_pma_ordered == nn_data_pma_ordered_raw);
        pma_before_pmp: assert property (@(posedge clk) disable iff (rst)
            ex_pmp_start |-> nn_data_pma_valid);
`endif
    end else begin : gen_live_data_pma
        assign nn_data_pma_valid = 1'b1;
        assign nn_data_pma_allowed = 1'b0;
        assign nn_atomic_pma_allowed = 1'b0;
        assign nn_data_pma_ordered = 1'b0;
    end
    // Drain before I/O/non-idempotent accesses, then retain the barrier until
    // commit AND bus completion. A younger flush must not release a committed
    // I/O operation whose response is still outstanding. Ordinary RAM keeps
    // the existing direct/queued parallel issue path outside this barrier.
    assign nn_pma_drained = !(mm_cmvld || cm_cmvld || wb_store_wait || nn_lsu_stores_pending ||
                             nn_lsu_loads_pending || mm_st_resp_pending || ea_dvbusy);
    assign ex_pma_ordered = ENABLE_PMA && (ENABLE_DCACHE ?
        (nn_data_pma_valid && nn_data_pma_ordered) :
        lm_region_pkg::access_is_ordered_aligned(ex_physical_lsaddr, ex_funct3[1:0], ex_ldinst,
                                         ex_stinst, REGIONS));
    assign ex_pma_wait = ENABLE_PMA && (nn_pma_order_pending ||
                                      (ex_pma_ordered && !nn_pma_drained));
    assign ex_pma_fence = ENABLE_PMA && (ex_icode[6:0] == 7'b0001111) &&
                         (ex_funct3 == 3'b000);
    assign ex_ls_mm_stall = ex_exvld &
        (((ex_ldinst || ex_stinst) & ~ex_pma_data_fault &
          (ENABLE_PRECISE_MEMORY ? (~ex_data_stream & ~ex_lsma & ~ex_pma_inst_fault & ~ex_ilinst & ~nn_precise_done) :
                                   (~ex_lsready | ex_pma_wait))) |
         (ex_pma_fence & (!nn_pma_drained | nn_pma_order_pending)));
    always_ff @(posedge clk) begin
        if (rst || !ENABLE_PMA)
            nn_pma_order_pending <= 1'b0;
        else if (ex_lsinstvld && !ex_lsma && ex_pma_ordered)
            nn_pma_order_pending <= 1'b1;
        else if (nn_pma_drained)
            nn_pma_order_pending <= 1'b0;
    end
    assign ex_pma_data_fault = (ENABLE_PRECISE_MEMORY && nn_precise_done && nn_precise_fault) |
        (ex_mmu_data_fault && (ex_ldinst || ex_stinst || ex_cbo)) |
        (ex_cbo && nn_cbo_done && nn_cbo_fault) |
        (ENABLE_PMP && (ex_ldinst || ex_stinst || ex_cbo) && nn_pmp_data_done &&
         !(nn_pmp_data_allow && nn_pmp_data_reachable)) |
        (ENABLE_PMA && nn_mmu_data_ok && (ex_ldinst || ex_stinst) &&
        (ENABLE_DCACHE ? (nn_data_pma_valid && !nn_data_pma_allowed) :
        !lm_region_pkg::access_allowed_aligned(ex_physical_lsaddr, ex_funct3[1:0], ex_ldinst,
                                       ex_stinst, 1'b0, REGIONS)) &&
        !((ex_funct3[1:0] == 2'd1 && ex_lsaddr[0]) ||
          (ex_funct3[1:0] == 2'd2 && |ex_lsaddr[1:0])));
    assign ex_pma_inst_fault = ENABLE_PRECISE_MEMORY ? ex_ifault :
        (ENABLE_PMA && !lm_region_pkg::access_allowed_aligned(ex_instpc, 2'd2, 1'b0, 1'b0, 1'b1, REGIONS));

    logic           ex_amo_access_fault;
    logic           ex_amo_addr_allowed;
    assign ex_amo_lr = ex_amoinst & (ex_icode[31:27] == LMtop_pkg::AMO_OP_LR);
    assign ex_amo_attr = lm_region_pkg::decode(ex_physical_amoaddr, REGIONS);
    assign ex_amo_addr_allowed = ENABLE_DCACHE ? (!nn_data_pma_valid || nn_atomic_pma_allowed) :
        (((ex_icode[31:27] == LMtop_pkg::AMO_OP_LR) ||
                                  (ex_icode[31:27] == LMtop_pkg::AMO_OP_SC)) ?
                                  ex_amo_attr.pma.lrsc_word : ex_amo_attr.pma.amo_word);
    assign ex_amo_ma = ex_amoinst & (ex_aop[1:0] != 2'b00);
    // Atomic-capable PMA: rejected regions take the appropriate load or
    // store/AMO access fault and must never start the atomic sequencer.
    assign ex_amo_access_fault = (ex_amoinst & nn_mmu_data_ok & ~ex_amo_addr_allowed) |
        (ex_amoinst && ex_mmu_data_fault) | (ex_amo_done & ex_amo_fault) |
        (ENABLE_PMP && ex_amoinst && nn_pmp_data_done &&
         !(nn_pmp_data_allow && nn_pmp_data_reachable)) |
        (!ENABLE_DCACHE && ENABLE_PMA && nn_mmu_data_ok && ex_amoinst && !ex_amo_ma &&
         !lm_region_pkg::atomic_access_allowed_aligned(ex_physical_amoaddr, ex_amo_lr,
             ex_icode[31:27] == LMtop_pkg::AMO_OP_SC, REGIONS));
    assign ex_amo_stall = ex_amoinst & ex_exvld & ~ex_amo_ma &
                          ~(ENABLE_PRECISE_MEMORY & (ex_pma_inst_fault | ex_ilinst)) &
                          ~ex_amo_access_fault & ~ex_amo_done;



    // DVU WB-port stall: hold ALU/CSR in EX when DVU completes in 2 cycles.
    // ALU/CSR WB is at EX+2; if DVU completes at EX+2 too, they collide on
    // the shared wb_wbwren mux.  Stalling for 1 cycle avoids the conflict.
    assign ex_dvwb_stall = ex_dstvld & ex_exvld & ex_dvdonePP;

    assign      ex_idone = ex_exvld & ~cm_flushpipe & ~mm_flushpending &
                            ~ex_ls_mm_stall & ~ex_amo_stall & ~ex_dvwb_stall &
                            ~ex_pmp_wait & ~ex_pmp_update_wait & ~ex_mmu_wait & ~ex_mmu_sync_wait & ~ex_data_pma_wait & ~ex_cbo_wait;

    assign ex_exvld_in = rst          ? 1'b0 :
                         cm_flushpipe ? 1'b0 :
                         id_dpvld     ? 1'b1 :
                         ex_idone     ? 1'b0 : ex_exvld;

    lmdff  #(.WIDTH(1)) reg_ex_exvld (.dout(ex_exvld), .din(ex_exvld_in), .clk(clk));


    // BRU
    logic           ex_brcond;
    logic           ex_compare_equal, ex_compare_unsigned_lt;
    // Flipping both sign bits turns signed order into unsigned order while
    // preserving equality. funct3 selects that order before the tree, so the
    // late comparison result needs only an equality/order choice and invert.
    wire [31:0] ex_compare_a = {ex_aop[31] ^ ~ex_funct3[1], ex_aop[30:0]};
    wire [31:0] ex_compare_b = {ex_bop[31] ^ ~ex_funct3[1], ex_bop[30:0]};
    lm_compare32 #(.LUT_COMPARE(1'b1), .FAST_EQUAL(1'b1)) branch_compare (
        .ex_a(ex_compare_a), .ex_b(ex_compare_b), .ex_equal(ex_compare_equal),
        .ex_unsigned_lt(ex_compare_unsigned_lt), .ex_signed_lt());
    logic           ex_iama;

    // Reserved funct3 010/011 retain the original false result.
    // Compute all equality/order outcomes from the owned funct3 first.
    // Fast equality selects the low mux level; the later ordering result
    // reaches only the final selection. Reserved 010/011 remain false.
    // Index: {unsigned_less_than, equal} after signedness normalization.
    (* syn_keep = 1 *) wire [3:0] nn_condition_table;
    for (genvar outcome = 0; outcome < 4; outcome++) begin : gen_outcome
        assign nn_condition_table[outcome] = (ex_funct3[2] || !ex_funct3[1]) &&
            ((ex_funct3[2] ? 1'(outcome >> 1) : 1'(outcome)) ^ ex_funct3[0]);
    end
    assign ex_brcond = nn_condition_table[{ex_compare_unsigned_lt, ex_compare_equal}];

    // With IALIGN=32, a conditional branch that is not taken falls through
    // to the aligned PC+4. Only the taken case checks the branch target's
    // alignment. Unconditional jumps always check their target. Resolve both
    // cases from the target and instruction class before ex_brcond arrives.
    wire ex_iama_if_taken = (ex_condbrdp | ex_ucjumpdp) & ex_brtgtpc[1];
    wire ex_iama_if_not_taken = ex_ucjumpdp & ex_brtgtpc[1];
    assign ex_iama = ex_brcond ? ex_iama_if_taken : ex_iama_if_not_taken;

    localparam bit EARLY_EX_FORWARD = ENABLE_SV32 ||
        (!ENABLE_PRECISE_MEMORY && !ENABLE_PMP && !ENABLE_PMA && !ENABLE_SMODE);

    // A trapping taken transfer must not train the predictor.  A not-taken
    // branch with a misaligned encoded destination still updates the direction
    // counter, but ex_btb_upd_tgtvld prevents storing that bad target.
    // B/J/JALR cannot own a memory translation, PMP update, or fence. For
    // their predictor writes only, omit those unrelated waits from the late
    // completion signal. Flush and DIV writeback arbitration remain live.
    wire ex_prediction_done = EARLY_EX_FORWARD ?
        ex_exvld & ~cm_flushpipe & ~mm_flushpending & ~ex_dvwb_stall : ex_idone;
    assign ex_btb_upd_valid = (ex_condbrdp | ex_jaldp) & ex_prediction_done &
                              ~(ex_brtgtpc[1] & ex_btb_upd_taken);
    assign ex_btb_upd_tgtvld = ~ex_brtgtpc[1];
    assign ex_ras_call_valid = ex_calldp & ex_prediction_done & ~ex_brtgtpc[1];
    assign ex_ras_ret_valid = ex_retdp & ex_prediction_done & ~ex_brtgtpc[1];

    assign ex_btb_upd_taken = ex_jaldp | ex_brcond;

    // Branch misprediction condition:
    //   - Predicted taken, actually not taken: redirect to PC+4.
    //   - Predicted not taken, actually taken: redirect to branch target.
    //   - Predicted taken to wrong target: redirect to resolved branch target.
    // The target check is guarded by predicted-taken and actual-taken because
    // not-taken recovery ignores the predicted target and goes to PC+4.
    // Direct comparison is intentional: fetch PCs and resolved branch targets
    // are full architectural byte addresses, with JALR bit 0 already cleared.
    logic ex_prediction_target_equal;
    // Use one bounded-depth equality tree for predictable transfers.
    lm_compare32 #(.LUT_COMPARE(1'b1), .FAST_EQUAL(1'b1)) compare_target (
        .ex_a(ex_brpredtgt), .ex_b(ex_predictable_target),
        .ex_equal(ex_prediction_target_equal), .ex_unsigned_lt(), .ex_signed_lt());

    logic ex_brpred_wrong;
    assign ex_brpred_wrong =
        (ex_brpred ^ ex_brcond) | // wrong direction
        (ex_brpred & ex_brcond & !ex_prediction_target_equal); // wrong target

    logic ex_jalpred_wrong;
    assign ex_jalpred_wrong = ex_jaldp &
                              (~ex_brpred | !ex_prediction_target_equal);

    logic ex_retpred_wrong;
    assign ex_retpred_wrong = ex_retdp &
                              (~ex_brpred | !ex_prediction_target_equal);

    // Compact predictor signatures can alias an ordinary instruction.  The
    // prediction is only meaningful for a valid EX-stage instruction; stale
    // prediction metadata in an invalid pipeline slot must not redirect fetch.
    logic ex_nonctrlpred_wrong;
    assign ex_nonctrlpred_wrong = ex_exvld & ex_brpred & ~ex_condbrdp & ~ex_ucjumpdp;

    // Exact RET can be predicted by the RAS.  Other JALR encodings and FENCE.I
    // still always flush because their target or side effect is not predicted.
    if (ENABLE_SMODE && ENABLE_SV32) begin : gen_prediction_table
        // Both direction and target equality can arrive late. Compute their
        // four outcomes from owned metadata first, then select one bit.
        // Index: {actual branch condition, predicted target equals target}.
        (* syn_keep = 1 *) wire [3:0] ex_redirect_table;
        assign ex_redirect_table[0] = ~ex_iama_if_not_taken &
            ((ex_condbrdp & ex_brpred) | ex_jaldp | ex_retdp |
             ex_nonctrlpred_wrong | (ex_ucjumpdp & ~ex_jaldp & ~ex_retdp));
        assign ex_redirect_table[1] = ~ex_iama_if_not_taken &
            ((ex_condbrdp & ex_brpred) | ((ex_jaldp | ex_retdp) & ~ex_brpred) |
             ex_nonctrlpred_wrong | (ex_ucjumpdp & ~ex_jaldp & ~ex_retdp));
        assign ex_redirect_table[2] = ~ex_iama_if_taken &
            (ex_condbrdp | ex_jaldp | ex_retdp | ex_nonctrlpred_wrong |
             (ex_ucjumpdp & ~ex_jaldp & ~ex_retdp));
        assign ex_redirect_table[3] = ~ex_iama_if_taken &
            (((ex_condbrdp | ex_jaldp | ex_retdp) & ~ex_brpred) |
             ex_nonctrlpred_wrong | (ex_ucjumpdp & ~ex_jaldp & ~ex_retdp));
        wire ex_redirect = ex_redirect_table[{ex_brcond, ex_prediction_target_equal}];
        assign ex_brflush = ex_idone & ex_redirect;
        // Demand translation and PMP waits belong to an admitted memory
        // instruction. Its precise owner already blocks every younger ID
        // issue, including a false predictor hit on a non-control opcode.
        // Keep the physical-address decode out of the ID skid enable.
        assign id_branch_stall = ex_exvld & ex_redirect;
`ifndef SYNTHESIS
        demand_wait_has_precise_owner: assert property (@(posedge clk) disable iff (rst)
            ex_exvld && (ex_pmp_wait || ex_mmu_wait) |-> id_precise_stall);
`endif
    end else begin : gen_branch_flush_by_condition
        // Cofactor on the late branch condition. Alignment, prediction and
        // instruction class are already owned EX metadata, so decide their
        // two cases in parallel before the final branch-condition select.
        wire ex_other_redirect = ex_jalpred_wrong | ex_retpred_wrong |
            ex_nonctrlpred_wrong | (ex_ucjumpdp & ~ex_jaldp & ~ex_retdp);
        (* syn_keep = 1 *) wire ex_flush_if_taken = ~ex_iama_if_taken &
            ((ex_condbrdp & (~ex_brpred | !ex_prediction_target_equal)) | ex_other_redirect);
        (* syn_keep = 1 *) wire ex_flush_if_not_taken = ~ex_iama_if_not_taken &
            ((ex_condbrdp & ex_brpred) | ex_other_redirect);
        wire ex_redirect = ex_brcond ? ex_flush_if_taken : ex_flush_if_not_taken;
        assign ex_brflush = ex_idone & ex_redirect;
        assign id_branch_stall = ex_brflush;
    end


`ifndef SYNTHESIS
    predictor_completion_equivalent: assert property (@(posedge clk) disable iff (rst)
        (ex_condbrdp || ex_jaldp || ex_calldp || ex_retdp) |->
            ex_prediction_done == ex_idone);
    predictable_target_matches_resolved_target: assert property (@(posedge clk) disable iff (rst)
        ex_exvld && (ex_condbrdp || ex_jaldp || ex_retdp) |->
            ex_predictable_target == ex_brtgtpc);
    branch_alignment_cofactor_equivalent: assert property (@(posedge clk) disable iff (rst)
        ex_iama == (((ex_condbrdp & ex_brcond) | ex_ucjumpdp) & ex_brtgtpc[1]));
    branch_flush_cofactor_equivalent: assert property (@(posedge clk) disable iff (rst)
        ex_brflush == (ex_idone & ~ex_iama &
            ((ex_condbrdp & ex_brpred_wrong) | ex_jalpred_wrong | ex_retpred_wrong |
             ex_nonctrlpred_wrong | (ex_ucjumpdp & ~ex_jaldp & ~ex_retdp))));
    property p_static_prediction_alignment_matches_target;
        @(posedge clk) disable iff (rst)
        id_vld && ((id_rvdec.ifmt == LMtop_pkg::B_type) ||
                   (id_rvdec.ifmt == LMtop_pkg::J_type)) |->
        (id_brpred_aligned == !id_brpredtgt[1]);
    endproperty
    assert property (p_static_prediction_alignment_matches_target);

    property p_correct_ret_prediction_avoids_flush;
        @(posedge clk) disable iff (rst)
        ex_idone && ex_retdp && ex_brpred &&
        (ex_brpredtgt == ex_brtgtpc) |-> !ex_brflush;
    endproperty
    assert property (p_correct_ret_prediction_avoids_flush);

    property p_wrong_ret_prediction_flushes;
        @(posedge clk) disable iff (rst)
        ex_idone && ex_retdp && !ex_iama &&
        (!ex_brpred || (ex_brpredtgt != ex_brtgtpc)) |-> ex_brflush;
    endproperty
    assert property (p_wrong_ret_prediction_flushes);
`endif

    // Misprediction recovery PC:
    //   - Branch mispredicted as taken: recovery PC = instpc + 4 if actually
    //     not taken, otherwise the corrected branch target
    //   - Branch mispredicted as not-taken: recovery PC = branch target
    //   - JAL/JALR/FENCE.I recovery: resolved target
    assign ex_brflush_tgt = ((ex_condbrdp & ex_brpred & ~ex_brcond) |
                             ex_nonctrlpred_wrong) ?
                            (ex_instpc + 4) : ex_brtgtpc;



    // Next PC for single-step dpc: resolved at EX, propagated through MM to CM.
    // For branches: taken → branch target, not-taken → PC+4.
    // For unconditional jumps (JAL/JALR/FENCE.I): target address.
    // For all other instructions: PC+4.
    assign ex_next_pc = ((ex_condbrdp & ex_brcond) | ex_ucjumpdp) ? ex_brtgtpc
                                                                   : (ex_instpc + 4);

    // CSR

    logic [31:0] ex_csdata;
    logic        ex_csdone;

    // CSR read happens at EX; graduation gated by ex_idone to prevent premature
    // progression during EX stalls (e.g. ex_dvwb_stall).
    assign ex_csdone = ex_idone & ex_csinst;

    // WB-stage late read for minstret/instreth: the EX-stage CSR combinational
    // read sees csr_minstret as of the *previous* clock edge, missing
    // retirements that commit (at CM = EX+2) in the same or next cycle.
    // To get a consistent value that includes all retirements prior to the csrr,
    // the final GPR write substitutes the live csr_minstret value at WB (= EX+2),
    // which reflects all retirements up to the previous cycle's CM posedge.
    //
    // Since the WB value differs from the EX combinational value, the EX/MM
    // bypass paths must NOT forward the stale EX-stage read to dependent
    // instructions.  ex_cs_instret suppresses ex_wbwren and mm_alfwdwren so
    // that dependent instructions read the final value from the GPR after WB.
    logic        ex_cs_instret;
    logic        ex_cs_instreth;
    assign ex_cs_instret = ex_csinst &
        (ex_bop[11:0] == 12'hB02 || ex_bop[11:0] == 12'hC02);
    assign ex_cs_instreth = ex_csinst &
        (ex_bop[11:0] == 12'hB82 || ex_bop[11:0] == 12'hC82);

    // CSR write at CM stage (EX+2) — only committed instructions write CSRs.
    // cm_csinst is mutually exclusive with cm_epinst/cm_lsma, and cm_take_irq
    // excludes cm_csinst. Gate with ~cm_ilinst to prevent writes on illegal CSR
    // instructions (e.g. write to read-only instret/instreth shadow registers).
    // Preserve the EX write intent using the pipelined instruction fields:
    // CSRRS/CSRRC with rs1=x0 (or zimm=0) must not enter CSR write branches.
    // In particular, a read of minstret must still retire and increment it.
    logic cm_csinstvld;
    logic cm_csr_write_qualified;
    assign cm_csinstvld = cm_cmvld & cm_csinst & ~cm_ilinst &
        ((cm_funct3[1:0] == 2'b01) | (cm_icode[19:15] != 5'b0));

    logic [31:0] csr_mtvec;
    logic [31:0] csr_mepc;
    logic        csr_mstatus_mie;
    logic        csr_mie_msie;
    logic        csr_mie_mtie;
    logic        csr_mie_meie;
    logic        csr_data_is_user_priv;
    logic [1:0]  csr_trap_target_priv;
    logic [31:0] csr_stvec, csr_sepc, csr_trap_vector;
    logic        csr_irq_pending;
    logic [3:0]  csr_irq_code;
    logic [63:0] csr_minstret;
    logic [31:0] csr_dpc;
    wire [31:0] csr_mtvec_base = {csr_mtvec[31:2], 2'b00};
    wire [31:0] csr_mtvec_software_irq = csr_mtvec_base +
        {26'b0, LMtop_pkg::MCAUSE_M_SOFTWARE_IRQ, 2'b00};
    wire [31:0] csr_mtvec_timer_irq = csr_mtvec_base +
        {26'b0, LMtop_pkg::MCAUSE_M_TIMER_IRQ, 2'b00};
    wire [31:0] csr_mtvec_external_irq = csr_mtvec_base +
        {26'b0, LMtop_pkg::MCAUSE_M_EXTERNAL_IRQ, 2'b00};

    // Forward declarations for debug signals used in CSR and commit logic
    logic        cm_take_debug;
    logic        cm_dret;
    logic        cm_ebreak_debug;
    logic        cm_ebreak_in_debug;  // ebreak while in debug mode → re-enter park loop
    logic        cm_enter_debug;   // combined debug entry: haltreq or ebreakm or step
    logic [2:0]  cm_debug_cause;
    logic        csr_dcsr_ebreakm;
    logic        csr_dcsr_ebreaku;
    logic        csr_dcsr_ebreaks;
    wire         csr_ebreak_debug = csr_is_user_priv ? csr_dcsr_ebreaku :
        (ENABLE_SMODE && csr_exec_priv == 2'b01) ? csr_dcsr_ebreaks : csr_dcsr_ebreakm;
    logic        csr_dcsr_step;
    logic        cm_step_debug;    // single-step debug entry
    logic [31:0] cm_step_dpc;      // dpc for single-step (next PC)
    logic        cm_normal_exception;
    logic        cm_take_irq;

    // Carry the clamp event independently of GPR writeback.
    logic ex_saturate, mm_saturate, cm_saturate;
    lmdffe #(.WIDTH(1)) reg_mm_saturate (
        .dout(mm_saturate), .din(ex_saturate), .en(ex_idone), .clk(clk));
    lmdffe #(.WIDTH(1)) reg_cm_saturate (
        .dout(cm_saturate), .din(mm_saturate), .en(mm_cmvld), .clk(clk));

    csr #(
        .ENABLE_PEXT_SMALL_DSP(HAS_PEXT_SMALL_DSP),
        .ENABLE_MEXT(ENABLE_MEXT),
        .MINIMAL_CSR(MINIMAL_CSR),
        .INTERNAL_IRQ_CAUSE(ENABLE_SMODE),
        .ENABLE_AEXT(ENABLE_AEXT),
        .ENABLE_BEXT(FULL_B),
        .ENABLE_UMODE(ENABLE_UMODE),
        .ENABLE_SMODE(ENABLE_SMODE),
        .ENABLE_PMP(ENABLE_PMP),
        .ENABLE_SV32(ENABLE_SV32),
        .PREQUALIFIED_CSR_WRITE(ENABLE_SV32),
        .ENABLE_ZICBOM(ENABLE_ZICBOM),
        .EXTERNAL_TIME(EXTERNAL_TIME)
    ) csr
        (
         // Outputs
         .csr_mtvec_out         (csr_mtvec[31:0]),
         .csr_mepc_out          (csr_mepc[31:0]),
         .csrrdata              (ex_csdata[31:0]),
         .csr_minstret_out      (csr_minstret),
         .csr_pmp_cfg           (csr_pmp_cfg),
         .csr_pmp_addr          (csr_pmp_addr),
         .csr_mstatus_mie       (csr_mstatus_mie),
         .csr_mie_msie          (csr_mie_msie),
         .csr_mie_mtie          (csr_mie_mtie),
         .csr_mie_meie          (csr_mie_meie),
         .csr_is_user_priv      (csr_is_user_priv),
         .csr_data_is_user_priv (csr_data_is_user_priv),
         .csr_counter_illegal   (csr_counter_illegal),
         .csr_exec_priv         (csr_exec_priv),
         .csr_data_priv         (csr_data_priv),
         .csr_stvec_out         (csr_stvec),
         .csr_sepc_out          (csr_sepc),
         .csr_trap_target_priv  (csr_trap_target_priv),
         .csr_trap_vector       (csr_trap_vector),
         .csr_irq_pending       (csr_irq_pending),
         .csr_irq_code          (csr_irq_code),
         .csr_tvm               (csr_tvm),
         .csr_tsr               (csr_tsr),
         .csr_tw                (csr_tw),
         .csr_sum               (csr_sum),
         .csr_satp              (csr_satp),
         .csr_menvcfg_cbo       (csr_menvcfg_cbo),
         .csr_senvcfg_cbo       (csr_senvcfg_cbo),
         .csr_mxr               (csr_mxr),
         .csr_dpc_out           (csr_dpc[31:0]),
         .csr_dcsr_ebreakm      (csr_dcsr_ebreakm),
         .csr_dcsr_ebreaku      (csr_dcsr_ebreaku),
         .csr_dcsr_ebreaks      (csr_dcsr_ebreaks),
         .csr_dcsr_step         (csr_dcsr_step),
         // Read port (EX-stage timing)
         .ex_csraddr            (ex_bop[11:0]),
         // Write port (CM-stage timing, EX+2)
         .cm_csinstvld          (ENABLE_SV32 ? cm_csr_write_qualified : cm_csinstvld),
         .cm_csraddr            (cm_funct12[11:0]),
         .cm_funct3             (cm_funct3[2:0]),
         .cm_srcop              (cm_aop[31:0]),
         .cm_pmp_old_data       (wb_csdata),
         // Inputs
         .cm_saturate           (cm_saturate && cm_commit_valid),
         .instret               (cm_retire_valid),
         .clk                   (clk),
         .rst                   (rst),
         .cm_excp_vld           (cm_excp_vld),
         .cm_excp_int           (cm_excp_int),
         .cm_excp_code          (ENABLE_SMODE ? cm_sync_excp_code : cm_excp_code),
         .cm_excp_pc            (csr_exception_pc),
         .cm_mret               (cm_mret),
         .cm_sret               (cm_sret),
         .cm_dret               (cm_dret),
         .cm_mtval              (cm_mtval[31:0]),
         .cm_debug_entry        (cm_enter_debug),
         .cm_debug_entry_pc     (csr_debug_entry_pc),
         .cm_debug_cause        (cm_debug_cause),
         .debug_mode            (debug_mode),
         .mtime_irq             (mtime_irq),
         .mexternal_irq         (mexternal_irq),
         .msoftware_irq         (msoftware_irq),
         .sexternal_irq         (sexternal_irq),
         .mtime_value           (mtime_value),
         .mtime_stop            (mtime_stop)
         /*AUTOINST*/);

    // ALU
    logic [31:0] ex_aldata;
    logic [31:0] ex_aldata_base;
    logic [31:0] ex_aldata_bm;    // legacy B/base selection
    logic [31:0] ex_bm_result, ex_cz_result;
    wire ex_select_cz = ENABLE_ZICOND && ex_czinst;
    wire ex_select_bm = HAS_BM && ex_bminst && !ex_select_cz;
    wire ex_select_base = !ex_select_cz && !(HAS_BM && ex_bminst);
    logic [31:0] ex_result_adder;


    assign ex_aldst = ex_dstidx;

    alu #(.CHUNKED_COMPARE(1'b1)) alu
        (
         // Outputs
         .ex_aldata                     (ex_aldata_base[31:0]),
         .ex_result_adder               (ex_result_adder[31:0]),
         // Inputs
         .ex_aop                        (ex_aop[31:0]),
         .ex_bop                        (ex_bop[31:0]),
         .ex_funct3                     (ex_funct3[2:0]),
         .ex_subsra                     (ex_subsra));

    // Bitmanip (Zba/Zbb/Zbs) — same latency as ALU.
    localparam bit CPOP_MM = ENABLE_ZBB && !ENABLE_PRECISE_MEMORY && !ENABLE_SMODE;
    assign ex_cpop = CPOP_MM && ex_bminst && ex_funct12 == 12'h602 &&
                   ex_funct3 == 3'b001 && !ex_icode[5];
    if (HAS_BM) begin : gen_bitmanip
        bitmanip #(.ENABLE_ZBA(ENABLE_ZBA), .ENABLE_ZBB(ENABLE_ZBB),
                   .ENABLE_ZBS(ENABLE_ZBS), .CHUNKED_COMPARE(1'b1),
                   .COMPACT_DATAPATH(1'b1),
                   .OMIT_COMPACT_CPOP(CPOP_MM),
                   .QUALIFIED_RESULT(1'b1),
                   .COFACTORED_MINMAX(!ENABLE_SV32)) bitmanip (
            .ex_bmdata(ex_bm_result),
            .ex_aop(ex_aop), .ex_bop(ex_bop),
            .ex_funct7(ex_icode[31:25]), .ex_funct3(ex_funct3),
            .ex_rs2idx(ex_icode[24:20]), .ex_opbit5(ex_icode[5]),
            .ex_result_active(ex_select_bm));
        assign ex_aldata_bm = ex_bminst ? ex_bm_result : ex_aldata_base;
    end else begin : gen_no_bitmanip
        assign ex_bm_result = 32'b0;
        assign ex_aldata_bm = ex_aldata_base;
    end

    // Zicond retains priority even for arbitrary overlapping class flags.
    if (ENABLE_ZICOND) begin : gen_zicond
        // Interleave the four-input zero groups so synthesis can keep
        // this reduction independent of the low-bit arithmetic carry.
        (* keep = 1 *) wire [7:0] zero_group;
        for (genvar i = 0; i < 8; i++) begin : gen_zero_group
            assign zero_group[i] = ~|{ex_bop[i+24], ex_bop[i+16],
                                      ex_bop[i+8], ex_bop[i]};
        end
        wire ex_rs2_is_zero = &zero_group;
        assign ex_cz_result = (ex_rs2_is_zero ^ ex_funct3[1]) ? 32'b0 : ex_aop;
    end else begin : gen_no_zicond
        assign ex_cz_result = 32'b0;
    end
    // All profiles qualify each B operation before its late result. The
    // compact datapath produces the remaining B results in EX.
    assign ex_aldata = ({32{ex_select_base}} & ex_aldata_base) |
        ex_bm_result | ({32{ex_select_cz}} & ex_cz_result);



    // MLU
    logic        ec_mldone;
    logic [4:0]  ec_mldst;
    logic [31:0] ec_mldata;
    assign ex_mlinstvld = ex_exvld & ex_mlinst & ~cm_flushpipe & ~mm_flushpending;

    if (HAS_MUL) begin : gen_mul
        wire ex_p_op = HAS_PEXT_SMALL_DSP && ex_mlinst && is_p_small_dsp(ex_icode);
        logic [2:0] mul_op;
        always_comb begin
            mul_op = ex_funct3;
            if (ex_p_op) begin
                case (ex_icode[6:0])
                    7'h3b: mul_op = ex_funct3[0] ? 3'd1 : 3'd0; // PMULH.H / PADD.H
                    7'h1b: mul_op = ex_icode[30] ? 3'd4 : 3'd2; // SATI / PSRLI.H
                    default: mul_op = 3'd3; // PACK
                endcase
            end
        end
        mlu #(.ENABLE_XDSP(HAS_PEXT_SMALL_DSP)) mlu
            (
             // Outputs
             .eb_mldone    (eb_mldone),
             .eb_mlvld     (eb_mlvld),
             .eb_mldst     (eb_mldst[4:0]),
             .eb_mldata    (eb_mldata[31:0]),
             .eb_hisel     (eb_hisel),
             .ec_mldone    (ec_mldone),
             .ec_mldst     (ec_mldst[4:0]),
             .ec_mldata    (ec_mldata[31:0]),
             // Inputs
             .ea_mlinstvld (ex_mlinstvld),
             .ea_dsp_valid (ex_p_op),
             .ea_saturate  (ex_saturate),
             .ea_dsp_imm   (ex_icode[24:20]),
             .ea_mldst     (ex_aldst[4:0]),
             .ea_aop       (ex_aop[31:0]),
             .ea_bop       (ex_bop[31:0]),
             .ea_funct3    (mul_op),
             .cm_flushpipe (cm_flushpipe),
             .clk          (clk),
             .rst          (rst));
    end else begin : gen_no_mul
        assign ex_saturate = 0;
        assign {eb_mldone, eb_mlvld, eb_mldst, eb_mldata, eb_hisel,
                ec_mldone, ec_mldst, ec_mldata} = '0;
    end


    // DVU
    logic        ex_dvbusy;
    logic        ex_dvdoneP;
    logic        ex_dvdonePPP;
    logic [31:0] ex_dvdata;
    assign ex_dvinstvld = ex_exvld & ex_dvinst & ~cm_flushpipe & ~mm_flushpending;

    if (HAS_DIV) begin : gen_div
        dvu dvu
            (
             // Outputs
             .ex_dvdone    (ex_dvdone),
             .ex_dvdoneP   (ex_dvdoneP),
             .ex_dvdonePP  (ex_dvdonePP),
             .ex_dvdonePPP (ex_dvdonePPP),
             .ex_dvdst     (ex_dvdst[4:0]),
             .ex_dvdata    (ex_dvdata[31:0]),
             .ea_dvbusy    (ea_dvbusy),
             // Inputs
             .ea_dvinstvld (ex_dvinstvld),
             .ea_dvdst     (ex_aldst[4:0]),
             .ea_aop       (ex_aop[31:0]),
             .ea_bop       (ex_bop[31:0]),
             .ea_funct3    (ex_funct3[2:0]),
             .clk          (clk),
             .rst          (rst)
             /*AUTOINST*/);
    end else begin : gen_no_div
        assign {ea_dvbusy, ex_dvdonePPP, ex_dvdonePP, ex_dvdoneP,
                ex_dvdone, ex_dvdst, ex_dvdata} = '0;
    end

    // Inhibit RVT clear: suppress wb0wen when a multi-cycle unit (DIV or LOAD)
    // is still computing the same destination register.  Without this, an ALU
    // instruction writing register X that completes after a DIV/LOAD for
    // register X has been dispatched would: 1) write a stale value to the GPR,
    // 2) clear the RVT busy flag, and 3) trigger data bypass with the stale
    // value, allowing dependent instructions to proceed with incorrect data.
    //
    // DIV: Use ex_dvinstvld to cover the dispatch cycle (ea_dvbusy lags by
    // one cycle because the divider counter updates at the next posedge).
    //
    // LOAD (LSU): query every load destination currently queued in or awaiting
    // a response from the pipelined LSU directly. Inhibit any ALU/CSR/MUL
    // writeback to the same register until the corresponding load completes.
    //
    // LOAD (EX): ex_ldinst=1 and ex_exvld=1 means a load was just dispatched
    // and is in EX.  An ALU dispatched 2 cycles earlier reaches WB the cycle
    // after the load enters EX (before mm_lsinstvld has risen).  Without this
    // term the ALU wb0wen clears the load's RVT bit one cycle too early.
    // Gate with ~cm_flushpipe: when the pipeline is being flushed the load in
    // EX will be squashed and never complete, so it must not inhibit the older
    // (committed) ALU/CSR writeback to the same register.
    // Gate with ~mm_flushpending: when an exception/misalignment in MM will
    // flush the pipeline next cycle, the load in EX will be squashed and must
    // not inhibit the older (committed) ALU/CSR writeback.
    wire [4:0] div_pending_dst = ea_dvbusy ? ex_dvdst : ex_aldst;
    // Compare both registered destinations in parallel; divider busy only
    // selects a one-bit match, instead of selecting a word before equality.
    // Preserve busy priority when dispatch and busy are both asserted.
    // An empty-boundary IRQ/debug event requires EX to be empty. It cannot
    // cancel an EX-owned LOAD/DIV conflict. Use the CM-instruction flush here
    // so the boundary drain does not feed WB, RF bypass and the ID adders.
    // Actual EX dispatch and all pipeline cancellation keep the full flush.
    wire wb_ex_eligible = ex_exvld &
        ~(ENABLE_SV32 ? cm_owned_flush : cm_flushpipe) & ~mm_flushpending;
    wire wb_div_dispatch = ENABLE_SV32 ? wb_ex_eligible & ex_dvinst : ex_dvinstvld;
    wire smode_div_inhibit = !ex_dvdone &&
        ((ea_dvbusy && wb_inhibit_rd == ex_dvdst) ||
         (!ea_dvbusy && wb_div_dispatch && wb_inhibit_rd == ex_aldst));
    function automatic logic wb_load_inhibit(input logic ex_eligible);
        return wb_query_load_busy |
               (!DATA_STREAM & ex_ldinst & ex_eligible &
                (wb_inhibit_rd == ex_aldst[4:0]));
    endfunction

    function automatic logic wb_legacy_div_inhibit(input logic ex_div_dispatch);
        return (ea_dvbusy | ex_div_dispatch) & ~ex_dvdone &
               (wb_inhibit_rd == div_pending_dst);
    endfunction

    wire wb_pending_div = ENABLE_SMODE ? smode_div_inhibit :
                           wb_legacy_div_inhibit(ex_dvinstvld);
    wire wb_pending_load = wb_load_inhibit(wb_ex_eligible);
    assign wb_rvt_inhibit = wb_pending_div | wb_pending_load;


    // WB-port structural-hazard stall:
    // MUL now completes at EC (= EX+2 = CM).  The only remaining WB collision
    // risk is DVU completing at the same EC cycle as MUL.  DVU asserts
    // ex_dvdonePPP (cnt==4) exactly 3 more cycles before its result arrives at
    // ex_dvdone (cnt==1), so a MUL dispatched this cycle would reach EC at the
    // same time as the DVU result — a port-0 collision.
    // ALU/CSR collisions no longer apply: ALU WB is at EX+2, and MUL entering
    // EX one cycle after the ALU produces a MUL-EC one cycle later — no conflict.
    assign id_alwbbusy = id_rvdec.mlinst & ex_dvdonePPP;

    // WB Selector (EX-stage forwarding — combinational bypass to ID)
    // CSR reads, and B results in Sv32, are consumed from registered MM.
    // A dependent instruction waits until that producer completes EX.
    assign ex_wbdst  = ex_aldst;
    // Sv32 B results take the MM bypass. Pipelined CPOP is excluded from
    // ex_aldata and its dependent consumers use the same MM bypass.
    assign ex_wbdata = ENABLE_SV32 ?
        (({32{ex_select_base}} & ex_aldata_base) |
         ({32{ex_select_cz}} & ex_cz_result)) : ex_aldata;
    assign ex_wbwren = ex_dstvld & ex_idone & ~ex_csinst & ~ex_cpop &
                       ~(ENABLE_SV32 && ex_bminst);
    // ID can observe a speculative value before it is allowed to dispatch.
    // On dispatch, an occupied EX slot must complete (dispatch_has_slot),
    // so this early forwarding choice equals the original ex_idone-qualified
    // choice. Keep PMP/PMA/flush completion out of the ID operand mux/adders.
    assign id_ex_forward_valid = EARLY_EX_FORWARD ?
        (ex_dstvld & ex_exvld & ~ex_csinst & ~ex_cpop & ~(ENABLE_SV32 && ex_bminst)) : ex_wbwren;
`ifndef SYNTHESIS
    forward_choice_at_dispatch: assert property (@(posedge clk) disable iff (rst)
        id_dpvld |-> id_ex_forward_valid == ex_wbwren);
`endif


    // ================================================================
    // MM Stage — ALU/CSR pipeline registers (EX → MM)
    // ALU results pass through MM before reaching WB, matching the
    // LD/ST path (EX → MM → WB) for uniform pipeline depth.
    // ================================================================
    logic        mm_alwren;
    logic [31:0] mm_aldata;
    logic        mm_csdone;
    logic [31:0] mm_csdata;

    // Intermediate signals for EX→MM pipeline stage transition
    logic        ex_alwren_next;
    assign ex_alwren_next = ex_dstvld & ex_idone;

    lmdff  #(.WIDTH(1))  reg_mm_alwren (.dout(mm_alwren),
        .din(MEMORY_OVERLAP && wb_store_wait ? mm_alwren : ex_alwren_next), .clk(clk));
    lmdffe #(.WIDTH(5))  reg_mm_aldst  (.dout(mm_aldst),  .din(ex_aldst),  .en(ex_idone), .clk(clk));
    logic [31:0] mm_aldata_base;
    lmdffe #(.WIDTH(32)) reg_mm_aldata (
        .dout(mm_aldata_base), .din(ex_aldata), .en(ex_idone), .clk(clk));
    if (CPOP_MM) begin : gen_cpop_mm
        logic mm_cpop;
        (* keep = 1 *) wire [7:0][2:0] ex_pop4;
        logic [7:0][2:0] mm_pop4;
        logic [3:0][3:0] mm_pop8;
        logic [1:0][4:0] mm_pop16;
        logic [5:0] mm_pop32;

        lmdffe #(.WIDTH(1)) reg_mm_cpop (
            .dout(mm_cpop), .din(ex_cpop), .en(ex_idone), .clk(clk));
        for (genvar i = 0; i < 8; i++) begin : gen_nibble
            localparam logic [15:0] COUNT_MIDDLE = 16'h7ee8;
            wire [3:0] nibble = ex_aop[4*i +: 4];
            assign ex_pop4[i] = {&nibble, COUNT_MIDDLE[nibble], ^nibble};
        end
        lmdffe #(.WIDTH(24)) reg_mm_pop4 (
            .dout(mm_pop4), .din(ex_pop4), .en(ex_idone), .clk(clk));
        for (genvar i = 0; i < 4; i++) begin : gen_byte
            assign mm_pop8[i] = {1'b0, mm_pop4[2*i]} + {1'b0, mm_pop4[2*i+1]};
        end
        for (genvar i = 0; i < 2; i++) begin : gen_half
            assign mm_pop16[i] = {1'b0, mm_pop8[2*i]} + {1'b0, mm_pop8[2*i+1]};
        end
        assign mm_pop32 = {1'b0, mm_pop16[0]} + {1'b0, mm_pop16[1]};
        assign mm_aldata = mm_cpop ? {26'b0, mm_pop32} : mm_aldata_base;
`ifndef SYNTHESIS
        wire [31:0] cpop_reference = 32'($countones(ex_aop));
        cpop_result_matches_accepted_operand: assert property (@(posedge clk) disable iff (rst)
            ex_idone && ex_cpop |=> mm_aldata == $past(cpop_reference));
`endif
    end else begin : gen_single_cycle_cpop
        assign mm_aldata = mm_aldata_base;
    end
    lmdff  #(.WIDTH(1))  reg_mm_csdone (.dout(mm_csdone), .din(ex_csdone),                .clk(clk));
    lmdffe #(.WIDTH(32)) reg_mm_csdata (.dout(mm_csdata), .din(ex_csdata), .en(ex_csdone), .clk(clk));

    // Pipeline instret late-read flags (EX → MM → WB)
    logic mm_cs_instret, mm_cs_instreth;
    lmdffe #(.WIDTH(1)) reg_mm_cs_instret  (.dout(mm_cs_instret),  .din(ex_cs_instret),  .en(ex_idone), .clk(clk));
    lmdffe #(.WIDTH(1)) reg_mm_cs_instreth (.dout(mm_cs_instreth), .din(ex_cs_instreth), .en(ex_idone), .clk(clk));

    // MM-stage ALU/CSR forwarding signals (to ID bypass)
    // Suppress MM bypass for instret reads: mm_cs_instret/instreth
    // indicates the CSR data is stale and must not be forwarded.
    logic        mm_cs_instret_any;
    assign mm_cs_instret_any = mm_cs_instret | mm_cs_instreth;
    assign mm_alfwdwren = (mm_alwren | mm_csdone) & ~mm_cs_instret_any;
    assign mm_alfwddata = mm_csdone ? mm_csdata : mm_aldata;


    // ================================================================
    // WB Stage — ALU/CSR pipeline registers (MM → WB)
    // cm_flushpipe fires at CM (= EX+2, one cycle after MM).  Flush
    // suppression is applied directly in wb_wbwren rather than at the
    // MM→WB register transition, because at the WB cycle cm_flushpipe
    // is available (same cycle as WB for the faulting instruction).
    // ================================================================
    logic        wb_alwren;
    logic [4:0]  wb_aldst;
    logic [31:0] wb_aldata;

    // MM can hold a younger integer result throughout a write-through wait.
    // Advance its write enable exactly with its surviving instruction.
    wire mm_wb_alwren = mm_alwren && (!MEMORY_OVERLAP || (mm_cmvld && !cm_data_retry));
    lmdff  #(.WIDTH(1))  reg_wb_alwren(.dout(wb_alwren), .din(mm_wb_alwren), .clk(clk));
    lmdffe #(.WIDTH(5))  reg_wb_aldst (.dout(wb_aldst ), .din(mm_aldst ), .en(mm_alwren), .clk(clk));
    lmdffe #(.WIDTH(32)) reg_wb_aldata(.dout(wb_aldata), .din(mm_aldata), .en(mm_alwren), .clk(clk));

    lmdff  #(.WIDTH(1))  reg_wb_csdone(.dout(wb_csdone), .din(mm_csdone),               .clk(clk));
    lmdffe #(.WIDTH(32)) reg_wb_csdata(.dout(wb_csdata), .din(mm_csdata), .en(mm_csdone), .clk(clk));

    // WB-stage minstret late-read: override the stale EX-stage snapshot with
    // the live csr_minstret value.  At WB (= EX+2), csr_minstret reflects
    // all retirements through the previous cycle's CM posedge.
    logic [31:0] wb_csdata_final;
    lmdffe #(.WIDTH(1)) reg_wb_cs_instret  (.dout(wb_cs_instret),  .din(mm_cs_instret),  .en(mm_csdone), .clk(clk));
    lmdffe #(.WIDTH(1)) reg_wb_cs_instreth (.dout(wb_cs_instreth), .din(mm_cs_instreth), .en(mm_csdone), .clk(clk));
    assign wb_csdata_final = wb_cs_instreth ? csr_minstret[63:32] :
                             wb_cs_instret  ? csr_minstret[31:0]  : wb_csdata;

    // Select the normal WB payload before the existing MM->WB boundary.
    // Late instret reads still use the live WB counter. Qualify their flags
    // with the CSR pulse, so a later ALU owner cannot reuse a stale CSR flag.
    // Keep the original CSR snapshot for the PMP read/modify/write consumer.
    wire [31:0] wb_normaldata;
    if (ENABLE_DCACHE) begin : gen_preselected_wb
        logic [31:0] wb_resultdata;
        logic wb_late_instret, wb_late_instreth;
        lmdffe #(.WIDTH(32)) reg_wb_resultdata (
            .dout(wb_resultdata), .din(mm_csdone ? mm_csdata : mm_aldata),
            .en(mm_alwren | mm_csdone), .clk(clk));
        lmdff #(.WIDTH(1)) reg_wb_late_instret (
            .dout(wb_late_instret), .din(mm_csdone & mm_cs_instret), .clk(clk));
        lmdff #(.WIDTH(1)) reg_wb_late_instreth (
            .dout(wb_late_instreth), .din(mm_csdone & mm_cs_instreth), .clk(clk));
        assign wb_normaldata = wb_late_instreth ? csr_minstret[63:32] :
                               wb_late_instret ? csr_minstret[31:0] : wb_resultdata;
`ifndef SYNTHESIS
        wb_preselection_identity: assert property (@(posedge clk) disable iff (rst)
            (wb_csdone || wb_alwren) |->
            wb_normaldata == (wb_csdone ? wb_csdata_final : wb_aldata));
`endif
    end else begin : gen_legacy_wb_selection
        assign wb_normaldata = wb_csdone ? wb_csdata_final : wb_aldata;
    end

    // DIV completion bypasses inhibition entirely. Query only the normal
    // producer destination so the divider's late done decode does not feed
    // through the LSU owner search before reaching WB/ID readiness.
    // ALU, CSR and MUL carry their destination to this same CM owner in
    // every profile. Select the registered owner before the pending-load
    // search, without putting the late MUL-valid mux on the WB bypass path.
    // Decode the query with the MM instruction and hold it beside the CM
    // instruction. Queue validity and queue destinations are still live.
    logic [3:0] cm_wb_query_rd_lo;
    logic [7:0] cm_wb_query_rd_hi;
    lmdffe #(.WIDTH(4)) reg_cm_wb_query_rd_lo (
        .dout(cm_wb_query_rd_lo), .din(4'b0001 << mm_icode[8:7]),
        .en(mm_cmvld), .clk(clk));
    lmdffe #(.WIDTH(8)) reg_cm_wb_query_rd_hi (
        .dout(cm_wb_query_rd_hi), .din(8'b00000001 << mm_icode[11:9]),
        .en(mm_cmvld), .clk(clk));
`ifndef SYNTHESIS
    cm_wb_query_matches_instruction: assert property (@(posedge clk) disable iff (rst)
        cm_cmvld |-> cm_wb_query_rd_lo == (4'b0001 << cm_icode[8:7]) &&
                     cm_wb_query_rd_hi == (8'b00000001 << cm_icode[11:9]));
`endif
    assign wb_inhibit_rd = cm_icode[11:7];
    assign wb_wbdst  = ex_dvdone ? ex_dvdst : wb_inhibit_rd;
    assign wb_wbdata = ex_dvdone ? ex_dvdata :
                       ec_mldone ? ec_mldata : wb_normaldata;
    // ALU/CSR/MUL WB is suppressed with ~cm_flushpipe here at WB (= EX+2 = CM),
    // the same cycle that cm_flushpipe fires for the faulting/interrupted instruction.
    // DIV completions (ex_dvdone) always pass through unconditionally.
    // MUL completions (ec_mldone) now follow the same cm_flushpipe suppression as
    // ALU/CSR: when cm_flushpipe fires, the MUL result is NOT written to the GPR,
    // mepc points to the MUL (not yet committed), and re-execution after mret
    // produces the correct result.
    // cm_step_wb_allow: single-step fires cm_flushpipe to enter debug mode, but
    // the instruction itself has completed normally and its GPR write is allowed.
    // wb_rvt_inhibit: prevent stale values from corrupting the GPR while a DIV
    // or LOAD is in flight for the same destination register.
    // Empty-boundary events require every normal WB producer to be absent.
    // Keep their long drain/IRQ cone out of the owned CM result's WB enable.
    // The owned-CM flush has the same commit effect for a normal producer.
    // For flushing, a step is unconditionally sufficient at a valid CM
    // boundary. Its debug-cause priority is irrelevant here: a competing
    // halt already flushes, and an EBREAK already belongs to cm_epinst.
    // Keep that late cause/privilege decode out of the flush fanout. The
    // architectural debug cause and writeback permission remain unchanged.
    wire cm_flush_step = csr_dcsr_step & ~debug_mode & cm_cmvld;
    assign cm_owned_flush = cm_cmvld & (cm_epinst | cm_ilinst | cm_lsma |
            cm_amo_access_fault | cm_iama | cm_pma_inst_fault | cm_pma_data_fault) |
            cm_take_irq | cm_take_debug | cm_flush_step | cm_pmp_sync | cm_satp_sync | cm_data_retry;
    wire wb_commit_candidate = (ec_mldone | wb_csdone | wb_alwren) &
        (~(ENABLE_SMODE ? cm_owned_flush : cm_flushpipe) | cm_control_wb_allow);
    assign wb_rvt_release_en = ex_dvdone | (wb_commit_candidate & ~wb_rvt_inhibit);
    // A younger DIV uses this same GPR port only when it completes. Preserve
    // suppression for a pending load, whose independent port can write now.
    if (!ENABLE_PRECISE_MEMORY && !ENABLE_SMODE) begin : gen_div_wb_split
        assign wb_wbwren = ex_dvdone | (wb_commit_candidate & ~wb_pending_load);
    end else begin : gen_shared_wb_release
        assign wb_wbwren = wb_rvt_release_en;
    end
    // The legacy ID stage will not dispatch on a CM flush. Keep the CM
    // commit decision on the RVT release, while letting
    // the read bypass select the candidate without waiting for the flush.
    wire wb_id_ex_eligible = ex_exvld & ~mm_flushpending;
    wire wb_id_inhibit = wb_load_inhibit(wb_id_ex_eligible) |
                         wb_legacy_div_inhibit(wb_id_ex_eligible & ex_dvinst);
    assign wb_id_bypass_en = (ENABLE_PRECISE_MEMORY || ENABLE_SMODE) ? wb_wbwren :
        ex_dvdone | ((ec_mldone | wb_csdone | wb_alwren) & ~wb_id_inhibit);

`ifndef SYNTHESIS
    wb_id_bypass_agrees_on_dispatch: assert property (@(posedge clk) disable iff (rst)
        id_dpvld |-> wb_id_bypass_en == wb_rvt_release_en);
    wb_id_bypass_difference_is_discarded: assert property (@(posedge clk) disable iff (rst)
        wb_id_bypass_en != wb_rvt_release_en |-> cm_flushpipe && !id_issue);
    boundary_has_no_normal_wb: assert property (@(posedge clk) disable iff (rst)
        nn_boundary_take_irq || nn_boundary_take_debug |-> !(ec_mldone || wb_csdone || wb_alwren));
    wb_flush_factor_equivalent: assert property (@(posedge clk) disable iff (rst)
        wb_rvt_release_en == (ex_dvdone | ((ec_mldone | wb_csdone | wb_alwren) &
            (~cm_flushpipe | cm_control_wb_allow) & ~wb_rvt_inhibit)));
`endif

    // LSU
    logic        ex_ldissuevld;
    logic [31:0] ex_stdata;
    logic        ex_lsma_store;
    logic        ex_legacy_lsma, ex_legacy_lsma_store;
    logic        mm_lsinstvld;
    logic        mm_stinstvld;
    logic [31:0] mm_ldbusy;

    assign ex_lsinstvld = ex_idone & (ex_ldinst || ex_stinst) & ~ex_pma_data_fault;
    assign ex_ldissuevld = !ENABLE_PRECISE_MEMORY & ex_exvld & ex_ldinst & ~cm_flushpipe &
                           ~mm_flushpending & ~ex_dvwb_stall & ~ex_pma_data_fault & ~ex_pma_wait;
    // In the separately registered address path only rs1 is delayed.
    // Use the same scale on that forwarded operand as on the EX path.
    wire [31:0] id_ls_left = id_lsbase << id_scale;
    wire [31:0] id_ls_offset = id_zilx ? id_rs2data : id_imm;
    wire [31:0] id_lsaddr_sum;
    // The legacy LSU uses the same dispatch operands as the EX ALU.
    // Reuse that path in M/U to meet the 25K clock without another cycle.
    if (!ENABLE_SMODE && !ENABLE_PRECISE_MEMORY) begin : gen_dispatch_address
        assign id_lsaddr_sum = id_aop + id_bop;
    end else begin : gen_memory_address
        lm_address_adder #(.CARRY_SELECT(!ENABLE_SMODE)) add_memory_address
            (.a(id_ls_left), .b(id_ls_offset), .sum(id_lsaddr_sum));
    end
    if (EX_LDST_ADDRESS && !ENABLE_SMODE && !ENABLE_PRECISE_MEMORY) begin : gen_ex_lsaddr
        // Select forwarded operands before the edge, then add the latched
        // operands in EX. The existing EX owner also holds both operands.
        assign ex_lsaddr = ex_aop + ex_bop;
    end else begin : gen_reg_lsaddr
        lmdffe #(.WIDTH(32)) reg_ex_lsaddr (
            .dout(ex_lsaddr), .din(id_lsaddr_sum), .en(ex_control_load), .clk(clk));
    end

    lmdffe #(.WIDTH(32)) reg_ex_stdata (.dout(ex_stdata), .din(id_rs2data), .en(ex_control_load), .clk(clk));

`ifndef SYNTHESIS
    if (1'b1) begin : gen_ex_payload_contract
        // The reference captures only at architectural ID dispatch, using
        // the previous payload contract. Compare every field while EX owns
        // an instruction, including multi-cycle waits and cancellation.
        localparam int unsigned PayloadWidth = $bits({ex_ifault,
            ex_ipage_fault,
            ex_ldinst,
            ex_stinst,
            ex_mlinst,
            ex_dvinst,
            ex_csinst,
            ex_epinst,
            ex_ilinst,
            ex_bminst,
            ex_czinst,
            ex_amo_candidate,
            ex_funct12,
            ex_instpc,
            ex_icode,
            ex_aop,
            ex_bop,
            ex_dstidx,
            ex_dstvld,
            ex_funct3,
            ex_subsra,
            ex_lsaddr,
            ex_stdata});
        wire [PayloadWidth-1:0] payload = {ex_ifault,
            ex_ipage_fault,
            ex_ldinst,
            ex_stinst,
            ex_mlinst,
            ex_dvinst,
            ex_csinst,
            ex_epinst,
            ex_ilinst,
            ex_bminst,
            ex_czinst,
            ex_amo_candidate,
            ex_funct12,
            ex_instpc,
            ex_icode,
            ex_aop,
            ex_bop,
            ex_dstidx,
            ex_dstvld,
            ex_funct3,
            ex_subsra,
            ex_lsaddr,
            ex_stdata};
        logic [PayloadWidth-1:0] reference_payload;
        always_ff @(posedge clk) begin
            if (id_dpvld) reference_payload <= {reg_ex_ifault.din,
                reg_ex_ipage_fault.din,
                reg_ex_ldinst.din,
                reg_ex_stinst.din,
                reg_ex_mlinst.din,
                reg_ex_dvinst.din,
                reg_ex_csinst.din,
                reg_ex_epinst.din,
                reg_ex_ilinst.din,
                reg_ex_bminst.din,
                reg_ex_czinst.din,
                reg_ex_amo_candidate.din,
                reg_ex_funct12.din,
                reg_ex_instpc.din,
                reg_ex_icode.din,
                reg_ex_aop.din,
                reg_ex_bop.din,
                reg_ex_dstidx.din,
                reg_ex_dstvld.din,
                reg_ex_funct3.din,
                reg_ex_subsra.din,
                id_lsaddr_sum,
                reg_ex_stdata.din};
        end
        owned_payload_identity: assert property (@(posedge clk) disable iff (rst)
            ex_exvld |-> payload == reference_payload);
    end
`endif

    logic [31:0] lsu_mem_addr;
    lm_region_pkg::request_attr_t mm_lsu_region;
    logic [3:0]  lsu_mem_strb;
    logic [31:0] lsu_mem_wdata;
    logic        lsu_mem_write;
    logic        lsu_mem_dreq;
    logic        amo_mem_req;
    logic        amo_mem_write;
    logic [31:0] amo_mem_addr;
    logic [3:0]  amo_mem_strb;
    logic [31:0] amo_mem_wdata;
    logic        amo_start;
    logic        amo_lr_done;
    logic        amo_sc_done;
    logic        ex_amo_sc_consume;
    logic        amo_sc_reservation;
    logic        reservation_write_valid;
    logic [31:0] reservation_write_addr;
    logic [3:0]  reservation_write_strb;

    logic nn_amo_maintenance_owned;

    assign ex_amo_admit = ex_exvld & ex_amoinst & ~ex_amo_busy & ~ex_amo_ma &
                       nn_mmu_data_ok &
                       (!ENABLE_SV32 || (!nn_sv32_bus_busy[1] && !nn_pte_bus_req)) &
                       (!ENABLE_PMP || (nn_pmp_data_done && nn_pmp_data_allow && nn_pmp_data_reachable)) &
                       ~(ENABLE_PRECISE_MEMORY & (ex_pma_inst_fault | ex_ilinst | cm_flushpipe)) &
                       ~ex_amo_access_fault &
                       ~mm_cmvld & ~cm_cmvld & ~nn_lsu_stores_pending &
                       ~nn_lsu_loads_pending & ~mm_st_resp_pending;
    if (PTW_THROUGH_DCACHE) begin : gen_amo_maintenance_owner
        always_ff @(posedge clk) begin
            if (rst || amo_start) nn_amo_maintenance_owned <= 1'b0;
            else if (ex_amo_admit && nn_dc_maint_ready) nn_amo_maintenance_owned <= 1'b1;
        end
    end else assign nn_amo_maintenance_owned = 1'b0;

    assign amo_start = PTW_THROUGH_DCACHE ?
        nn_amo_maintenance_owned && nn_dc_maint_done :
        ex_amo_admit && (!ENABLE_DCACHE || nn_dc_maint_done);

    assign reservation_write_valid = (dreq & dready & dwrite) | reservation_snoop_valid;
    assign reservation_write_addr = reservation_snoop_valid ? reservation_snoop_addr : daddr;
    assign reservation_write_strb = reservation_snoop_valid ? reservation_snoop_strb : dstrb;

`ifndef SYNTHESIS
    if (ENABLE_SV32) begin : gen_sv32_contract
        older_data_admission: assert property (@(posedge clk) disable iff (rst)
            ex_mmu_needed && !nn_mmu_busy[1] && !cm_flushpipe && !mm_flushpending &&
            !nn_mmu_flush |-> nn_mmu_ready[1]);
        pte_bus_owner: assert property (@(posedge clk) disable iff (rst)
            dreq && nn_sv32_bus_busy[1] |-> !dwrite && dstrb == 4'b1111 &&
            daddr == nn_pte_bus_address && nn_pte_busy);
        // A boundary event cancels a younger instruction walk, but its
        // already offered physical read must survive until grant/response.
        // It cannot be a data walk or an architectural LD/ST/AMO request.
        boundary_bus_is_owned_fetch_walk: assert property (@(posedge clk) disable iff (rst)
            (nn_boundary_take_irq || nn_boundary_take_debug) && dreq |->
                (PTW_THROUGH_DCACHE ? (nn_sv32_bus_busy == 2'b01 && nn_cache_pte_owner) :
                                         nn_sv32_bus_busy == 2'b10) && !gen_sv32.mmu.nn_owner &&
                !nn_mmu_busy[1] && nn_pte_busy && !dwrite && dstrb == 4'b1111 &&
                daddr == nn_pte_bus_address);
        translation_before_demand: assert property (@(posedge clk) disable iff (rst)
            ex_pmp_start || ex_precise_start || amo_start |-> nn_mmu_data_ok &&
            nn_mmu_va[1] == ((ex_amoinst || ex_cbo) ? ex_aop : ex_lsaddr));
        flush_drained_before_commit: assert property (@(posedge clk) disable iff (rst)
            cm_satp_sync || cm_pmp_sync || cm_sfence_vma |->
            !(|nn_mmu_busy) && !nn_mmu_walk_busy && !nn_pte_busy && !nn_if_pmp_busy);
    end
    // The staged monitor deliberately has no same-cycle write bypass. The
    // exclusion contract must prevent new writes at the SC decision edge.
    always_ff @(posedge clk) begin
        if (!rst && ex_amo_sc_consume)
            assert (!reservation_write_valid)
                else $fatal(1, "write accepted during locked SC decision");
    end
`endif

    reservation_monitor reservation_monitor (
        .clk(clk),
        .rst(rst),
        .set_valid(amo_lr_done),
        .set_addr(ex_physical_amoaddr),
        .clear_all(cm_flushpipe),
        .ex_sc_consume(ex_amo_sc_consume),
        .write_valid(reservation_write_valid),
        .write_addr(reservation_write_addr),
        .write_strb(reservation_write_strb),
        .check_addr(ex_physical_amoaddr),
        .match(amo_sc_reservation)
    );

    amo_unit amo_unit (
        .clk(clk),
        .rst(rst),
        .start(amo_start),
        .funct5(ex_icode[31:27]),
        .addr(ex_physical_amoaddr),
        .operand(ex_stdata),
        .sc_reservation(amo_sc_reservation),
        .busy(ex_amo_busy),
        .done(ex_amo_done),
        .fault(ex_amo_fault),
        .result(ex_amo_result),
        .lr_done(amo_lr_done),
        .sc_done(amo_sc_done),
        .ex_sc_consume(ex_amo_sc_consume),
        .lock_req(atomic_lock_req),
        .lock_gnt(atomic_lock_gnt),
        .mem_req(amo_mem_req),
        .mem_write(amo_mem_write),
        .mem_addr(amo_mem_addr),
        .mem_strb(amo_mem_strb),
        .mem_wdata(amo_mem_wdata),
        .mem_ready(nn_demand_ready),
        .mem_rvalid(nn_demand_valid && (!ENABLE_SV32 || ex_amo_busy)),
        .mem_error(derror),
        .mem_rdata(drdata)
    );

    wire ex_pmp_needed = ENABLE_PMP && nn_mmu_data_ok && nn_data_pma_valid && ex_exvld && !ex_pma_inst_fault && !ex_ilinst &&
        (((ex_ldinst || ex_stinst) && !ex_lsma && !ex_pma_data_fault) ||
         (ex_amoinst && !ex_amo_ma && !ex_amo_access_fault) ||
         (ex_cbo && !ex_cbo_illegal && !ex_pma_data_fault));
    assign ex_pmp_start = ex_pmp_needed && !nn_pmp_data_busy && !cm_flushpipe && !mm_flushpending;
    assign ex_pmp_wait = ex_pmp_needed && !nn_pmp_data_done;
    generate
        if (!ENABLE_PMP) begin : gen_no_pmp_data
            assign nn_pmp_rsp_address = '0;
            assign nn_pmp_rsp_priv = '0;
            assign nn_pmp_data_ready = 1'b1;
            assign nn_pmp_data_busy = 1'b0;
            assign nn_pmp_data_done = 1'b0;
            assign nn_pmp_data_allow = 1'b0;
            assign nn_pmp_data_reachable = 1'b0;
        end
    endgenerate

    logic [31:0] nn_precise_addr, nn_precise_wdata;
    logic [3:0] nn_precise_strb;
    logic nn_precise_req, nn_precise_write;
    logic nn_precise_mem_ready, nn_precise_mem_valid, nn_precise_mem_error;
    logic [31:0] nn_precise_mem_data;
    logic nn_dc_bus_req, nn_dc_bus_write;
    logic [1:0] nn_dc_writeback_owner;
    logic [31:0] nn_dc_bus_address, nn_dc_bus_data;
    logic [3:0] nn_dc_bus_strb;
    lm_region_pkg::request_attr_t nn_precise_region;
    assign nn_precise_region = lm_region_pkg::decode(nn_precise_addr, REGIONS);
    if (ENABLE_DCACHE) begin : gen_dcache
        logic cache_ready, cache_valid, cache_error;
        logic [31:0] cache_data;
        logic pte_owner;
        wire select_pte = PTW_THROUGH_DCACHE && nn_pte_bus_req &&
                          !nn_amo_maintenance_owned && !ex_amo_busy;
        if (PTW_THROUGH_DCACHE) begin : gen_pte_owner
            always_ff @(posedge clk) begin
                if (rst) pte_owner <= 1'b0;
                else if (cache_ready && (select_pte || nn_precise_req)) pte_owner <= select_pte;
                else if (cache_valid) pte_owner <= 1'b0;
            end
            assign nn_cache_pte_owner = pte_owner;
            assign nn_pte_bus_ready = cache_ready && select_pte;
            assign nn_pte_bus_valid = cache_valid && pte_owner;
            assign nn_pte_read_data = cache_data;
            assign nn_pte_read_error = cache_error;
        end else assign pte_owner = 1'b0;
        assign nn_precise_mem_ready = cache_ready && !select_pte;
        assign nn_precise_mem_valid = cache_valid && !pte_owner;
        assign nn_precise_mem_data = cache_data;
        assign nn_precise_mem_error = cache_error;
        lm_dcache #(.SET_BITS(DCACHE_SET_BITS), .PIPE_DATA(DATA_STREAM),
                    .PIPE_STORES(STREAM_STORES), .WRITEBACK(DCACHE_WRITEBACK), .REGIONS(DCACHE_REGIONS)) cache (
`ifdef LM_VIPT_STORE_PIPELINE
            .stream_store_hit(nn_dc_stream_store_hit), .stream_hold(wb_store_wait), .stream_store(mm_store_take), .stream_local_store(mm_writeback_store),
            .stream_store_data(mm_store_wdata), .stream_strb(mm_store_strb),
`endif
`ifdef LM_VIPT_DATA_PIPELINE
            .stream_lookup(ex_data_stream && ex_exvld && !wb_store_wait), .stream_word(ex_lsaddr[DCACHE_SET_BITS+4:2]),
            .stream_pa(mm_data_pa), .stream_machine(mm_stream_machine),
            .stream_write(mm_stinst), .line_rights(nn_dc_line_rights),
            .stream_hit(nn_dc_stream_hit), .stream_data(nn_dc_stream_data),
`endif
            .virtual_set(nn_mmu_va[1][DCACHE_SET_BITS+4:5]),
            .clk(clk), .rst(rst), .invalidate(reservation_snoop_valid ||
                                               (DATA_STREAM && cm_pmp_sync && !DCACHE_WRITEBACK) || wb_store_fault),
            .pmp_invalidate(DATA_STREAM && cm_pmp_sync),
            .external_write_pending(external_write_pending), .invalidate_done(), .busy(nn_dcache_busy),
            .req_valid(select_pte || nn_precise_req), .req_ready(cache_ready),
            .req_pte(select_pte),
            .req_address(select_pte ? nn_pte_bus_address : nn_precise_addr),
            .req_privilege(select_pte ? 2'b01 : csr_data_priv),
            .req_write(!select_pte && nn_precise_write), .req_data(nn_precise_wdata),
            .req_strb(select_pte ? 4'b1111 : nn_precise_strb),
            .rsp_valid(cache_valid), .rsp_data(cache_data), .rsp_error(cache_error),
            .maint_req(ex_amo_admit || nn_cbo_cache_req || nn_clean_req), .maint_ready(nn_dc_maint_ready),
            .maint_all(nn_clean_req),
            .maint_address(nn_cbo_cache_req ? nn_cbo_cache_address : ex_physical_amoaddr),
            .maint_invalidate(!nn_cbo_cache_req || nn_cbo_cache_invalidate),
            .maint_done(nn_dc_maint_done), .maint_consume(amo_start || nn_cbo_cache_consume || nn_clean_consume),
            .check_req(nn_dc_check_req), .check_address(nn_dc_check_address),
            .check_privilege(nn_dc_check_privilege), .check_ready(nn_dc_check_ready),
            .check_valid(nn_dc_check_valid), .check_allow(nn_dc_check_allow), .check_consume(nn_dc_check_consume),
            .bus_req(nn_dc_bus_req), .bus_address(nn_dc_bus_address), .bus_write(nn_dc_bus_write),
            .bus_data(nn_dc_bus_data), .bus_strb(nn_dc_bus_strb),
            .bus_ready(nn_demand_ready && !ex_amo_busy), .bus_valid(nn_demand_valid && !ex_amo_busy),
            .bus_rdata(drdata), .bus_error(derror),
            .event_hit(), .event_miss(), .event_fill(), .event_bypass(), .event_store(),
            .writeback_owner(nn_dc_writeback_owner)
        );
`ifndef SYNTHESIS
        atomic_after_cache_invalidation: assert property (@(posedge clk) disable iff (rst)
            amo_start |-> nn_dc_maint_done && !nn_precise_busy && !nn_dc_bus_req);
        no_simultaneous_data_owners: assert property (@(posedge clk) disable iff (rst)
            ex_amo_busy |-> !nn_dc_bus_req && !nn_precise_mem_valid);
`endif
    end else begin : gen_no_dcache
        assign nn_precise_mem_ready = nn_demand_ready && !ex_amo_busy;
        assign nn_precise_mem_valid = nn_demand_valid && nn_precise_busy;
        assign nn_precise_mem_data = drdata;
        assign nn_precise_mem_error = derror;
        assign nn_dc_bus_req = nn_precise_req;
        assign nn_dc_bus_write = nn_precise_write;
        assign nn_dc_bus_address = nn_precise_addr;
        assign nn_dc_bus_data = nn_precise_wdata;
        assign nn_dc_bus_strb = nn_precise_strb;
        assign nn_dcache_busy = 1'b0;
        assign nn_dc_writeback_owner = '0;
        assign nn_dc_maint_done = 1'b0;
        assign nn_dc_maint_ready = 1'b0;
        assign nn_dc_check_req = 1'b0;
        assign nn_dc_check_consume = 1'b0;
        assign nn_dc_check_address = '0;
        assign nn_dc_check_privilege = '0;
    end
    // One precise EX owner spans translation, full-block protection, PMA
    // scan and cache completion. Illegal/faulting CBO never reaches metadata.
    assign ex_cbo_start = ex_exvld && ex_cbo && !ex_cbo_illegal && !ex_ilinst &&
        !ex_pma_inst_fault && !ex_pma_data_fault && nn_mmu_data_ok &&
        nn_pmp_data_done && nn_pmp_data_allow && nn_pmp_data_reachable && nn_cbo_pmp_word == 3'd7 &&
        nn_pma_drained && !nn_precise_busy && !ex_amo_busy &&
        !nn_sv32_bus_busy[1] && !nn_pte_bus_req && !cm_flushpipe && !mm_flushpending;
    assign ex_cbo_wait = ex_exvld && ex_cbo && !ex_cbo_illegal && !ex_ilinst &&
        !ex_pma_inst_fault && !ex_pma_data_fault && !nn_cbo_done;
    if (ENABLE_ZICBOM) begin : gen_cbo
        lm_cbo #(.ENABLE_CACHE(ENABLE_DCACHE), .REGIONS(REGIONS)) operation (
            .clk(clk), .rst(rst), .req_valid(ex_cbo_start), .req_ready(nn_cbo_ready),
            .req_address(ex_physical_amoaddr), .req_invalidate(ex_icode[31:20] != 12'd1),
            .busy(nn_cbo_busy), .rsp_valid(nn_cbo_done), .rsp_fault(nn_cbo_fault),
            .rsp_consume(ex_idone && nn_cbo_done),
            .cache_req(nn_cbo_cache_req), .cache_ready(nn_dc_maint_ready),
            .cache_address(nn_cbo_cache_address), .cache_invalidate(nn_cbo_cache_invalidate),
            .cache_done(nn_dc_maint_done), .cache_consume(nn_cbo_cache_consume)
        );
`ifndef SYNTHESIS
        cbo_requires_precise_owner: assert property (@(posedge clk) disable iff (rst)
            nn_cbo_busy |-> ex_exvld && ex_cbo && nn_precise_active &&
                !ex_cbo_illegal && !cm_flushpipe && !mm_flushpending);
        cbo_no_architectural_data_bus: assert property (@(posedge clk) disable iff (rst)
            ex_exvld && ex_cbo |-> !ex_amo_busy && (!nn_dc_bus_req ||
                (nn_cache_pte_owner && nn_pte_busy && !nn_dc_bus_write) ||
                (nn_cbo_busy && nn_dc_writeback_owner == 2 && nn_dc_bus_write)));
        cbo_excludes_atomic: assert property (@(posedge clk) disable iff (rst)
            !(nn_cbo_cache_req && ex_amo_admit));
        cbo_authorized_before_metadata: assert property (@(posedge clk) disable iff (rst)
            nn_cbo_cache_req |-> nn_cbo_pmp_word == 3'd7 && nn_mmu_data_ok && nn_pmp_data_done &&
                nn_pmp_data_allow && nn_pmp_data_reachable && !nn_cbo_fault);
`endif
    end else begin : gen_no_cbo
        assign nn_cbo_ready = 1'b0;
        assign nn_cbo_busy = 1'b0;
        assign nn_cbo_done = 1'b0;
        assign nn_cbo_fault = 1'b0;
        assign nn_cbo_cache_req = 1'b0;
        assign nn_cbo_cache_consume = 1'b0;
        assign nn_cbo_cache_address = '0;
        assign nn_cbo_cache_invalidate = 1'b0;
    end
    assign ex_precise_start = ENABLE_PRECISE_MEMORY && nn_mmu_data_ok && ex_exvld && (ex_ldinst || ex_stinst) &&
                              (!ENABLE_PMP || (nn_pmp_data_done && nn_pmp_data_allow && nn_pmp_data_reachable)) &&
                              !nn_precise_busy && !ex_lsma && !ex_pma_data_fault &&
                              !ex_pma_inst_fault && !ex_ilinst && !cm_flushpipe && !mm_flushpending;
    generate
        if (ENABLE_PRECISE_MEMORY) begin : gen_precise_memory
            lm_precise_mem memory (
                .clk(clk), .rst(rst), .start(ex_precise_start),
                .consume(ex_idone && nn_precise_done),
                .addr(ex_physical_lsaddr), .wdata(ex_stdata), .funct3(ex_funct3), .write(ex_stinst),
                .busy(nn_precise_busy), .done(nn_precise_done), .fault(nn_precise_fault),
                .rdata(nn_precise_result), .mem_req(nn_precise_req), .mem_ready(nn_precise_mem_ready),
                .mem_addr(nn_precise_addr), .mem_wdata(nn_precise_wdata),
                .mem_strb(nn_precise_strb), .mem_write(nn_precise_write),
                .mem_rvalid(nn_precise_mem_valid), .mem_rdata(nn_precise_mem_data), .mem_error(nn_precise_mem_error)
            );
        end else begin : gen_no_precise_memory
            assign nn_precise_busy = 1'b0;
            assign nn_precise_done = 1'b0;
            assign nn_precise_fault = 1'b0;
            assign nn_precise_result = '0;
            assign nn_precise_req = 1'b0;
            assign nn_precise_addr = '0;
            assign nn_precise_wdata = '0;
            assign nn_precise_strb = '0;
            assign nn_precise_write = 1'b0;
        end
    endgenerate

    assign ex_lsma = ENABLE_PRECISE_MEMORY ?
        (ex_exvld && (ex_ldinst || ex_stinst) &&
         ((ex_funct3[1:0] == 1 && ex_lsaddr[0]) ||
          (ex_funct3[1:0] == 2 && |ex_lsaddr[1:0]))) : ex_legacy_lsma;
    assign ex_lsma_store = ENABLE_PRECISE_MEMORY ? (ex_lsma && ex_stinst) : ex_legacy_lsma_store;

    lmdffe #(.WIDTH(32)) reg_mm_precise_result (
        .dout(mm_precise_result), .din(ENABLE_PRECISE_MEMORY ?
            (STREAM_STORES && ex_data_stream ? ex_stdata :
             ex_amoinst ? ex_amo_result : nn_precise_result) : 32'b0), .en(ex_idone), .clk(clk));
    lmdffe #(.WIDTH(32)) reg_cm_precise_result (
        .dout(cm_precise_result), .din(mm_data_stream ? mm_stream_result : mm_precise_result),
        .en(mm_cmvld), .clk(clk));

    // AMO addresses are held by the AMO state machine. Decode each source
    // before the shared address mux, including LSU's queued metadata.
    lm_region_pkg::request_attr_t ex_amo_bus_attr;
    assign ex_amo_bus_attr = lm_region_pkg::decode(amo_mem_addr, REGIONS);
`ifndef LM_VIPT_STORE_PIPELINE
    assign {nn_dc_stream_store_hit, nn_external_store_ready, nn_store_reply} = '0;
`endif
    function automatic bit all_cacheable_data_in_sdram();
        for (int rule = 0; rule < lm_region_pkg::REGION_RULES; rule++) begin
            if (DCACHE_REGIONS[rule].region.enabled &&
                DCACHE_REGIONS[rule].update_fields.cacheable &&
                DCACHE_REGIONS[rule].value.pma.cacheable &&
                ((DCACHE_REGIONS[rule].region.mask & 32'hfc00_0000) != 32'hfc00_0000 ||
                 (DCACHE_REGIONS[rule].region.base & 32'hfc00_0000) != 32'h8000_0000))
                return 1'b0;
        end
        return 1'b1;
    endfunction
    localparam bit DCACHE_SDRAM_ONLY = all_cacheable_data_in_sdram();

    if (ENABLE_SV32) begin : gen_sv32_bus
        localparam int BUS_CLIENTS = PTW_THROUGH_DCACHE ? 1 : 2;
        logic [BUS_CLIENTS-1:0] nn_ready, nn_valid, nn_busy;
        assign nn_sv32_bus_busy = 2'(nn_busy);
        wire nn_req = ex_amo_busy ? amo_mem_req : nn_dc_bus_req;
        wire [31:0] nn_address = ex_amo_busy ? amo_mem_addr : nn_dc_bus_address;
        wire [31:0] nn_data = ex_amo_busy ? amo_mem_wdata : nn_dc_bus_data;
        wire [3:0] nn_strb = ex_amo_busy ? amo_mem_strb : nn_dc_bus_strb;
        wire nn_write = ex_amo_busy ? amo_mem_write : nn_dc_bus_write;
        lm_region_pkg::request_attr_t nn_region;
        assign nn_region = ex_amo_busy ? ex_amo_bus_attr :
            (ENABLE_DCACHE ? lm_region_pkg::decode(nn_dc_bus_address, REGIONS) : nn_precise_region);
        assign nn_demand_ready = nn_ready[0];
        assign nn_demand_valid = nn_valid[0];
        if (!PTW_THROUGH_DCACHE) begin : gen_direct_pte_port
            assign nn_pte_bus_ready = nn_ready[1];
            assign nn_pte_bus_valid = nn_valid[1];
        end
        lm_sv32_bus_mux #(.STREAM_WRITES(!(DCACHE_WRITEBACK && DCACHE_SDRAM_ONLY)),
                            .CLIENTS(BUS_CLIENTS)) bus_mux (
`ifdef LM_VIPT_STORE_PIPELINE
            .store_valid(mm_store_valid && !mm_writeback_store), .store_error(derror), .store_address(mm_data_pa),
            .store_data(mm_store_wdata), .store_strb(mm_store_strb),
            .store_region(lm_region_pkg::decode(mm_data_pa, REGIONS)),
            .store_ready(nn_external_store_ready), .store_response(nn_store_reply),
`endif
            .clk(clk), .rst(rst), .demand_lock(ex_amo_busy),
            .req_valid(BUS_CLIENTS'({nn_pte_bus_req, nn_req})), .req_ready(nn_ready),
            .req_address((32*BUS_CLIENTS)'({nn_pte_bus_address, nn_address})),
            .req_data((32*BUS_CLIENTS)'({32'b0, nn_data})),
            .req_strb((4*BUS_CLIENTS)'({4'b1111, nn_strb})), .req_write(BUS_CLIENTS'({1'b0, nn_write})),
            .req_region(($bits(nn_region)*BUS_CLIENTS)'({nn_pte_bus_region, nn_region})),
            .busy(nn_busy), .rsp_valid(nn_valid),
            .bus_req(dreq), .bus_address(daddr), .bus_data(dwdata), .bus_strb(dstrb),
            .bus_write(dwrite), .bus_region(dregion), .bus_ready(dready), .bus_valid(drvalid)
        );
    end else begin : gen_original_bus
`ifdef LM_VIPT_STORE_PIPELINE
        assign {nn_external_store_ready, nn_store_reply} = '0;
`endif
        assign nn_demand_ready = dready;
        assign nn_demand_valid = drvalid;
        assign nn_pte_bus_ready = 1'b0;
        assign nn_pte_bus_valid = 1'b0;
        assign nn_sv32_bus_busy = '0;
        assign daddr = ex_amo_busy ? amo_mem_addr : ENABLE_PRECISE_MEMORY ? nn_precise_addr : lsu_mem_addr;
        assign dregion = ex_amo_busy ? ex_amo_bus_attr : ENABLE_PRECISE_MEMORY ? nn_precise_region : mm_lsu_region;
        assign dstrb = ex_amo_busy ? amo_mem_strb : ENABLE_PRECISE_MEMORY ? nn_precise_strb : lsu_mem_strb;
        assign dwdata = ex_amo_busy ? amo_mem_wdata : ENABLE_PRECISE_MEMORY ? nn_precise_wdata : lsu_mem_wdata;
        assign dwrite = ex_amo_busy ? amo_mem_write : ENABLE_PRECISE_MEMORY ? nn_precise_write : lsu_mem_write;
        assign dreq = ex_amo_busy ? amo_mem_req : ENABLE_PRECISE_MEMORY ? nn_precise_req : lsu_mem_dreq;
    end

    lsu #(
        .LOCAL_RAM_1CYCLE(LOCAL_RAM_1CYCLE),
        .ENABLE_PMA(ENABLE_PMA),
        .STOREBUF_DEPTH(LSU_STOREBUF_DEPTH),
        .REGISTERED_STORE_READY(ENABLE_PRECISE_MEMORY || ENABLE_SMODE),
        .FORWARD_BASE(LSU_FORWARD_BASE),
        .FORWARD_MASK(LSU_FORWARD_MASK),
        .EX_DIRECT_EXCLUDE_BASE(LSU_EX_DIRECT_EXCLUDE_BASE),
        .EX_DIRECT_EXCLUDE_MASK(LSU_EX_DIRECT_EXCLUDE_MASK),
        .ROUTE_BASE(LSU_ROUTE_BASE),
        .ROUTE_MASK(LSU_ROUTE_MASK),
        .REGIONS(REGIONS),
        .PREDECODE_WB_QUERY(!ENABLE_PRECISE_MEMORY)
    ) lsu (
        // Outputs
        .mem_addr          (lsu_mem_addr),
        .mm_region        (mm_lsu_region),
        .mem_strb          (lsu_mem_strb),
        .mem_wdata         (lsu_mem_wdata),
        .mem_write         (lsu_mem_write),
        .mem_dreq          (lsu_mem_dreq),
        .mm_lsinstvld      (mm_lsinstvld),
        .mm_stinstvld      (mm_stinstvld),
        .mm_lddone         (mm_lddone),
        .mm_lddst          (mm_lddst[4:0]),
        .mm_lddata         (mm_lddata[31:0]),
        .mm_st_resp_pending(mm_st_resp_pending),
        .nn_stores_pending (nn_lsu_stores_pending),
        .nn_loads_pending  (nn_lsu_loads_pending),
        .ex_lsready        (ex_lsready),
        .mm_ldbusy         (mm_ldbusy),
        .wb_query_load_busy(wb_query_load_busy),
        .ex_lsma           (ex_legacy_lsma),
        .ex_lsma_store     (ex_legacy_lsma_store),
        // Inputs
        .wb_query_rd       (wb_inhibit_rd),
        .wb_query_rd_lo    (cm_wb_query_rd_lo),
        .wb_query_rd_hi    (cm_wb_query_rd_hi),
        .mem_rdata         (drdata),
        .mem_drvalid       (drvalid & ~ex_amo_busy & !ENABLE_PRECISE_MEMORY),
        .mem_dready        (dready & ~ex_amo_busy & !ENABLE_PRECISE_MEMORY),
        .ex_lsinstvld      (ex_lsinstvld & !ENABLE_PRECISE_MEMORY),
        .ex_ldissuevld     (ex_ldissuevld),
        .ex_lsaddr         (ex_lsaddr[31:0]),
        .ex_ldinst         (ex_ldinst),
        .ex_lddst          (ex_aldst[4:0]),
        .ex_stinst         (ex_stinst),
        .ex_stdata         (ex_stdata[31:0]),
        .ex_funct3         (ex_funct3[2:0]),
        .cm_store_commit   (cm_store_commit & !ENABLE_PRECISE_MEMORY),
        .cm_flushpipe      (cm_flushpipe),
        .clk               (clk),
        .rst               (rst)
    );

    // Misaligned exceptions: propagate the exception type and bad address to
    // CM via a two-stage pipeline (EX → MM → CM).  Load/store instructions and
    // taken branches/jumps are mutually exclusive, so they share the address
    // pipeline used to write mtval.
    logic [31:0] ex_excpaddr;
    assign ex_excpaddr = ex_pma_inst_fault ? ex_instpc :
                        ex_iama ? ex_brtgtpc : ((ex_amoinst || ex_cbo) ? ex_aop : ex_lsaddr);

    logic        mm_lsma;
    logic        mm_lsma_store;
    logic        mm_amo_access_fault;
    logic        mm_pma_data_fault, mm_pma_inst_fault;
    logic cm_saved_data_fault;
    assign cm_pma_data_fault = cm_saved_data_fault || wb_store_fault;
    logic mm_ipage_fault, mm_dpage_fault, cm_ipage_fault, cm_dpage_fault;
    if (ENABLE_SV32) begin : gen_page_fault_stage
        lmdffe #(.WIDTH(2)) reg_mm_page_fault (
            .dout({mm_ipage_fault, mm_dpage_fault}),
            .din({ex_ipage_fault, ex_mmu_data_page_fault}), .en(ex_idone), .clk(clk));
        lmdffe #(.WIDTH(2)) reg_cm_page_fault (
            .dout({cm_ipage_fault, cm_dpage_fault}),
            .din({mm_ipage_fault, mm_dpage_fault}), .en(mm_cmvld), .clk(clk));
    end else begin : gen_no_page_fault_stage
        assign mm_ipage_fault = 1'b0;
        assign mm_dpage_fault = 1'b0;
        assign cm_ipage_fault = 1'b0;
        assign cm_dpage_fault = 1'b0;
    end
    lmdffe #(.WIDTH(2)) reg_mm_pma_fault (
        .dout({mm_pma_inst_fault, mm_pma_data_fault}),
        .din({ex_pma_inst_fault, ex_pma_data_fault}), .en(ex_idone), .clk(clk)
    );
    lmdffe #(.WIDTH(2)) reg_cm_pma_fault (
        .dout({cm_pma_inst_fault, cm_saved_data_fault}),
        .din({mm_pma_inst_fault, mm_pma_data_fault}), .en(mm_cmvld), .clk(clk)
    );
    logic        mm_iama;
    logic [31:0] mm_excpaddr;
    lmdffe #(
        .WIDTH(1)
    ) reg_mm_lsma (
        .dout(mm_lsma),
        .din (ex_lsma | ex_amo_ma),
        .en  (ex_idone),
        .clk (clk)
    );
    lmdffe #(
        .WIDTH(1)
    ) reg_mm_lsma_store (
        .dout(mm_lsma_store),
        .din (ex_lsma_store | (ex_amoinst & ~ex_amo_lr)),
        .en  (ex_idone),
        .clk (clk)
    );
    lmdffe #(
        .WIDTH(1)
    ) reg_mm_amo_access_fault (
        .dout(mm_amo_access_fault),
        .din (ex_amo_access_fault),
        .en  (ex_idone),
        .clk (clk)
    );
    lmdffe #(
        .WIDTH(1)
    ) reg_mm_iama (
        .dout(mm_iama),
        .din (ex_iama),
        .en  (ex_idone),
        .clk (clk)
    );
    lmdffe #(
        .WIDTH(32)
    ) reg_mm_excpaddr (
        .dout(mm_excpaddr),
        .din (ex_excpaddr),
        .en  (ex_idone),
        .clk (clk)
    );

    logic        cm_lsma_store;
    logic [31:0] cm_excpaddr;
    lmdffe #(
        .WIDTH(1)
    ) reg_cm_lsma (
        .dout(cm_lsma),
        .din (mm_lsma),
        .en  (mm_cmvld),
        .clk (clk)
    );
    lmdffe #(
        .WIDTH(1)
    ) reg_cm_lsma_store (
        .dout(cm_lsma_store),
        .din (mm_lsma_store),
        .en  (mm_cmvld),
        .clk (clk)
    );
    lmdffe #(
        .WIDTH(1)
    ) reg_cm_amo_access_fault (
        .dout(cm_amo_access_fault),
        .din (mm_amo_access_fault),
        .en  (mm_cmvld),
        .clk (clk)
    );
    lmdffe #(
        .WIDTH(1)
    ) reg_cm_iama (
        .dout(cm_iama),
        .din (mm_iama),
        .en  (mm_cmvld),
        .clk (clk)
    );
    lmdffe #(
        .WIDTH(32)
    ) reg_cm_excpaddr (
        .dout(cm_excpaddr),
        .din (mm_excpaddr),
        .en  (mm_cmvld),
        .clk (clk)
    );


    // CM stage commit-valid register (MM → CM, EX+2).

    // CM stage is explicitly at MM+1 = EX+2.
    // mm_flushpending (derived from mm_cmvld below) stalls the EX stage so
    // that younger instructions cannot advance past EX while the current
    // instruction is in MM waiting to commit — preventing them from reaching
    // CM before the flush is issued.
    lmdff  #(.WIDTH(1))  reg_cm_cmvld(.dout(cm_slot_valid),
        .din(wb_store_wait ? cm_slot_valid : (mm_cmvld && !mm_data_retry && !cm_data_retry)), .clk(clk));
    assign cm_cmvld = cm_slot_valid && !wb_store_wait;

    logic        cm_ecall;
    logic        cm_ebreak;
    logic        cm_illegal;

    assign cm_ecall   = cm_cmvld & cm_epinst  & (ENABLE_SMODE ? cm_ecall_encoding : (cm_funct12 == 12'h000));
    assign cm_ebreak  = cm_cmvld & cm_epinst  & (ENABLE_SMODE ? cm_ebreak_encoding : (cm_funct12 == 12'h001));

    // mret is valid only outside debug mode.
    // In debug mode, mret is treated as illegal (cm_mret_in_debug below).
    assign cm_mret    = cm_cmvld & cm_epinst  & (ENABLE_SMODE ? cm_mret_encoding : (cm_funct12 == 12'h302)) &
                        ~debug_mode & (ENABLE_SMODE ? (csr_exec_priv == 2'b11) :
                                       ~csr_is_user_priv);
    assign cm_illegal = cm_cmvld & cm_ilinst;

    assign cm_precise_memory = ENABLE_PRECISE_MEMORY && (nn_precise_active || cm_data_stream) && cm_cmvld;
    // WB holds the rejected lookup. Only another side-effect-free probe
    // could have followed it into MM. Its RF write port is idle, so use
    // that reservation-release input to cancel the younger rd as well.
    assign mm_cancel_stream_rd = (cm_data_retry || wb_store_fault) && mm_slot_valid && mm_data_stream && mm_ldinst;
    assign cm_precise_writeback = cm_precise_memory && !cm_exception &&
                                   (cm_ldinst || cm_amoinst) && (cm_icode[11:7] != 0);

    // Admission is an ID-only barrier. Never hold an older EX or WB to wait
    // for this barrier, and never count stale instruction-class payloads.
    assign id_precise_memory = id_rvdec.ldinst | id_rvdec.stinst | id_rvdec.amoinst | id_cbo;
`ifdef LM_VIPT_DATA_PIPELINE
    if (DATA_STREAM) begin : gen_data_stream
        logic nn_retry_serial;
        logic paged, lookup_sum, lookup_mxr;
        logic [1:0] lookup_priv;
        if (LOAD_FORWARD) begin : gen_saved_context
            // Capture the effective privilege and translation controls together
            // with the owner that launched the DTLB and operand RAM reads.
            always_ff @(posedge clk) if (ex_idone) begin
                paged <= csr_satp[31] && csr_data_priv != 2'b11;
                lookup_priv <= csr_data_priv;
                lookup_sum <= csr_sum;
                lookup_mxr <= csr_mxr;
            end
        end else begin : gen_live_context
            assign paged = csr_satp[31] && csr_data_priv != 2'b11;
            assign lookup_priv = csr_data_priv;
            assign lookup_sum = csr_sum;
            assign lookup_mxr = csr_mxr;
        end
        assign mm_stream_machine = lookup_priv == 2'b11;
        lm_sv32_pkg::pte_result_t leaf;
        assign leaf = lm_sv32_pkg::evaluate_pte(mm_excpaddr,
            {nn_dtlb_ppn, 2'b00, nn_dtlb_flags}, nn_dtlb_level,
            lookup_priv, mm_stinst ? 3'b010 : 3'b001, lookup_sum, lookup_mxr, 1'b0);
        // Generate the physical tag independently of the PTE permission
        // decision. Both checks must pass before the word can reach WB.
        assign mm_data_pa[31:22] = paged ? nn_dtlb_ppn[19:10] : mm_excpaddr[31:22];
        assign mm_data_pa[21:12] = paged && !nn_dtlb_level ? nn_dtlb_ppn[9:0] : mm_excpaddr[21:12];
        assign mm_data_pa[11:0] = mm_excpaddr[11:0];
        wire translation_ok = !paged || (nn_dtlb_hit && leaf.kind == lm_sv32_pkg::PteLeaf &&
                                         nn_dtlb_ppn[21:20] == 0);
        // The speculative port only reads on-chip RAM. A miss is resolved
        // by the existing precise owner, including MMIO and word-only PMP.
        // Let an IRQ/halt drain even through an unbroken run of memory ops.
        assign id_data_stream = (id_rvdec.ldinst || (STREAM_STORES && id_rvdec.stinst)) && !id_ifault && !id_ipage_fault &&
            !nn_retry_serial && !debug_mode && !csr_dcsr_step && !debug_req && !cm_irq_eligible;
        always_ff @(posedge clk) begin
            if (ex_control_load) ex_data_stream <= id_data_stream;
            if (ex_idone) mm_data_stream <= ex_data_stream;
            if (mm_cmvld) cm_data_stream <= mm_data_stream;
            cm_data_retry <= !rst && mm_data_retry;
            if (rst) nn_retry_serial <= 1'b0;
            else if (cm_data_retry) nn_retry_serial <= 1'b1;
            else if (id_dpvld || cm_flushpipe) nn_retry_serial <= 1'b0;
        end
        wire probe_owner = mm_cmvld && !cm_data_retry && mm_data_stream && !mm_lsma && !mm_ilinst && !mm_pma_inst_fault;
        wire permitted_hit = translation_ok && nn_dc_stream_hit;
        wire writable_hit = translation_ok && nn_dc_stream_store_hit;
        assign mm_stream_load_hit = probe_owner && mm_ldinst && permitted_hit;
        assign mm_store_valid = STREAM_STORES && probe_owner && mm_stinst && writable_hit && !cm_owned_flush;
        assign mm_data_retry = probe_owner && (mm_stinst ? (!writable_hit || !nn_store_ready) : !permitted_hit);
        assign mm_stream_result = LMtop_pkg::load_extend(nn_dc_stream_data, mm_excpaddr, mm_funct3);
`ifndef SYNTHESIS
        retry_has_no_effect: assert property (@(posedge clk) disable iff (rst)
            cm_data_retry |-> !cm_cmvld && !cm_retire_valid && !wb_ldwren &&
                              !cm_excp_vld && !cm_store_commit && cm_flushedpc == cm_instpc);
        stream_ex_has_no_demand: assert property (@(posedge clk) disable iff (rst)
            ex_exvld && ex_data_stream |-> !nn_mmu_req[1] && !ex_precise_start && !ex_pmp_start);
        translated_tag_address: assert property (@(posedge clk) disable iff (rst)
            (mm_stream_load_hit || mm_store_take) && paged |-> {2'b00, mm_data_pa} == leaf.address);
        younger_mm_can_be_discarded: assert property (@(posedge clk) disable iff (rst)
            cm_data_retry && mm_cmvld |-> (mm_data_stream || (MEMORY_OVERLAP && replayable_integer(mm_icode))) &&
                !mm_wb_alwren && !mm_csdone &&
                !mm_stream_load_hit && !mm_data_retry && !wb_ldwren);
`endif
    end else
`endif
    if (1'b1) begin : gen_no_data_stream
        assign mm_stream_machine = csr_data_priv == 2'b11;
        assign {id_data_stream, ex_data_stream, mm_data_stream, cm_data_stream,
                mm_data_retry, cm_data_retry, mm_stream_load_hit, mm_store_valid, mm_stream_result} = '0;
    end
`ifdef LM_VIPT_STORE_PIPELINE
    assign mm_writeback_store = DCACHE_WRITEBACK && (DCACHE_SDRAM_ONLY || mm_data_pa[31:26] == 6'h20);
`else
    assign mm_writeback_store = 1'b0;
`endif
    assign nn_store_ready = mm_writeback_store || nn_external_store_ready;
    if (STREAM_STORES) begin : gen_pipelined_store
        assign mm_store_wdata = mm_precise_result << {mm_excpaddr[1:0], 3'b0};
        assign mm_store_strb = (mm_funct3[1:0] == 0 ? 4'b0001 :
                               mm_funct3[1:0] == 1 ? 4'b0011 : 4'b1111) << mm_excpaddr[1:0];
        assign mm_store_take = mm_store_valid && nn_store_ready;
        always_ff @(posedge clk) begin
            if (rst) wb_stream_store <= 1'b0;
            else if (!wb_store_wait) wb_stream_store <= mm_store_take && !mm_writeback_store;
        end
        assign wb_store_wait = wb_stream_store && !nn_store_reply;
        assign wb_store_fault = wb_stream_store && nn_store_reply && derror;
`ifndef SYNTHESIS
        precise_store_offer: assert property (@(posedge clk) disable iff (rst)
            mm_store_take |-> mm_cmvld && mm_stinst && !cm_flushpipe);
        wait_holds_pipeline: assert property (@(posedge clk) disable iff (rst)
            wb_store_wait |-> !id_dpvld && !mm_cmvld && !cm_cmvld && !mm_store_take);
        waited_store_stable: assert property (@(posedge clk) disable iff (rst)
            wb_store_wait |=> $stable({cm_instpc, cm_excpaddr, cm_icode}));
        failed_store_is_precise: assert property (@(posedge clk) disable iff (rst)
            wb_store_fault |-> cm_excp_vld && !cm_retire_valid && !mm_store_take && !wb_ldwren);
`endif
    end else begin : gen_serial_store
        assign {mm_store_wdata, mm_store_strb, mm_store_take, wb_stream_store, wb_store_wait, wb_store_fault} = '0;
    end
    assign nn_precise_older_done = !ex_exvld && !mm_cmvld && !cm_cmvld && !wb_store_wait && !cm_data_retry &&
        !ea_dvbusy && !ex_dvdone && !ec_mldone && !wb_alwren && !wb_csdone &&
        !wb_ld_stage_wren && !nn_ld_buf_valid && (nn_ld_cnt == 0) &&
        !nn_lsu_stores_pending && !nn_lsu_loads_pending && !mm_st_resp_pending &&
        !ex_amo_busy && !nn_precise_busy && !nn_mmu_busy[1];
    assign nn_admission_boundary = ENABLE_PRECISE_MEMORY && !nn_precise_active &&
                                    id_vld && id_serial_memory && nn_precise_older_done;
    assign nn_boundary_ready = ENABLE_PRECISE_MEMORY && !nn_precise_active && !nn_clean_owner &&
        nn_precise_older_done && (nn_boundary_valid || (!DATA_STREAM && nn_admission_boundary));
    assign nn_event_pc = DATA_STREAM || nn_boundary_valid ? nn_boundary_pc : id_instpc;
    assign nn_boundary_take_debug = nn_boundary_ready && debug_req && !debug_mode;
    assign nn_boundary_take_irq = nn_boundary_ready && cm_irq_eligible;
    // An in-flight divide has a fixed write-port reservation. Do not move an
    // integer writer into a variable-latency slot while that reservation lives.
    wire id_can_follow_memory = id_data_stream ||
        (MEMORY_OVERLAP && !ea_dvbusy && replayable_integer(id_icode));
    assign id_precise_stall = ENABLE_PRECISE_MEMORY &&
        (nn_precise_active || (id_serial_memory && !nn_precise_older_done) ||
         (ex_exvld && ex_data_stream && !id_can_follow_memory) ||
         (STREAM_STORES && mm_cmvld && mm_data_stream && mm_stinst && !id_can_follow_memory) ||
         nn_boundary_take_debug || nn_boundary_take_irq);

    generate
        if (ENABLE_PRECISE_MEMORY) begin : gen_precise_ownership
            always_ff @(posedge clk) begin
                if (rst) begin
                    nn_precise_active <= 1'b0;
                    nn_boundary_valid <= DATA_STREAM;
                    nn_boundary_pc <= RESET_VECTOR;
                end else begin
                    if (id_dpvld && id_serial_memory) nn_precise_active <= 1'b1;
                    if ((nn_precise_active && cm_cmvld) || cm_flushpipe)
                        nn_precise_active <= 1'b0;
                    if (id_dpvld || nn_boundary_take_debug || nn_boundary_take_irq || debug_mode)
                        nn_boundary_valid <= 1'b0;
                    if (ENABLE_SMODE) begin
                        // A CSR enable, xRET or delegated trap may be followed
                        // by an indefinitely stalled IF. Retain the true next
                        // boundary, even when no new instruction reaches CM.
                        // Acceptance still waits for every older stage/WB.
                        if (cm_data_retry) begin
                            nn_boundary_valid <= 1'b1;
                            nn_boundary_pc <= cm_instpc;
                        end else if (cm_dret) begin
                            nn_boundary_valid <= 1'b1;
                            nn_boundary_pc <= csr_dpc;
                        end else if (!debug_mode && !cm_enter_debug) begin
                            if (cm_excp_vld) begin
                                nn_boundary_valid <= 1'b1;
                                nn_boundary_pc <= csr_trap_vector;
                            end else if (cm_retire_valid) begin
                                nn_boundary_valid <= 1'b1;
                                nn_boundary_pc <= cm_mret ? csr_mepc :
                                                  cm_sret ? csr_sepc : cm_next_pc;
                            end
                        end
                    end else if ((cm_precise_memory || cm_normal_exception) && !debug_mode && !cm_enter_debug) begin
                        nn_boundary_valid <= 1'b1;
                        nn_boundary_pc <= cm_normal_exception ? csr_mtvec_base : cm_next_pc;
                    end
                end
            end
        end else begin : gen_no_precise_ownership
            assign nn_precise_active = 1'b0;
            assign nn_boundary_valid = 1'b0;
            assign nn_boundary_pc = '0;
        end
    endgenerate

    assign csr_exception_pc = nn_boundary_take_irq ? nn_event_pc : cm_instpc;
    assign csr_debug_entry_pc = nn_boundary_take_debug ? nn_event_pc :
        ((cm_step_debug || cm_mem_post_debug) ? cm_step_dpc : cm_instpc);

    // cm_ld_commit: a non-misaligned load commits at CM (EX+2).
    // Used by the commit-safe load writeback logic near the GPR/RVT instances.
    // Misaligned loads (cm_lsma=1) take the exception path; cm_rvtcnl_dstv
    // cancels their RVT entry.  Interrupts and debug-halt exclude cm_ldinst,
    // so cm_ld_commit is always safe to use as a write-enable.
    assign cm_ld_commit = cm_cmvld & cm_ldinst & ~cm_lsma & ~cm_pma_data_fault;

    // ================================================================
    // Debug Mode: dret decode and illegal detection
    // ================================================================
    // dret (funct12=0x7B2) is valid only in debug mode.
    // cm_take_debug, cm_dret, cm_ebreak_debug, cm_debug_cause are
    // forward-declared above the CSR instance.
    assign cm_dret          = cm_cmvld & cm_epinst & (ENABLE_SMODE ? cm_dret_encoding : (cm_funct12 == 12'h7B2)) & debug_mode;
    logic        cm_dret_illegal;
    logic        cm_mret_in_debug;
    assign cm_dret_illegal  = cm_cmvld & cm_epinst & (ENABLE_SMODE ? cm_dret_encoding : (cm_funct12 == 12'h7B2)) & ~debug_mode;
    assign cm_mret_in_debug = cm_cmvld & cm_epinst & (ENABLE_SMODE ? cm_mret_encoding : (cm_funct12 == 12'h302)) &
                              (debug_mode | (ENABLE_SMODE ? (csr_exec_priv != 2'b11) :
                                             csr_is_user_priv));
    logic cm_sret_candidate, cm_sret_illegal;
    logic cm_sfence_candidate, cm_sfence_illegal;
    assign cm_sret_candidate = ENABLE_SMODE && cm_cmvld && cm_epinst &&
                                cm_sret_encoding;
    assign cm_sret_illegal = cm_sret_candidate &&
        (debug_mode || csr_exec_priv == 2'b00 ||
         (csr_exec_priv == 2'b01 && csr_tsr));
    assign cm_sret = cm_sret_candidate && !cm_sret_illegal && !cm_illegal;
    assign cm_sfence_candidate = ENABLE_SMODE && cm_cmvld && cm_epinst &&
                                  cm_sfence_encoding;
    assign cm_sfence_illegal = cm_sfence_candidate && !debug_mode &&
        (csr_exec_priv == 2'b00 || (csr_exec_priv == 2'b01 && csr_tvm));
    assign cm_sfence_vma = cm_sfence_candidate && !cm_sfence_illegal && !cm_illegal;
    logic cm_wfi_illegal;
    assign cm_wfi_illegal = cm_cmvld && cm_epinst && nn_wfi_traps &&
        (ENABLE_SMODE ? cm_wfi_encoding : (cm_funct12 == 12'h105));

    // ebreak with dcsr.ebreakm=1 outside debug mode → enter debug mode (cause=1).
    // When dcsr.ebreakm=0 (default, DM not connected), ebreak is a normal breakpoint.
    assign cm_ebreak_debug = cm_ebreak & csr_ebreak_debug & ~debug_mode;

    // ebreak while already in debug mode → re-enter park loop at dm_halt_addr.
    // Per RISC-V Debug Spec §4.5.1, ebreak in Debug Mode causes the hart to
    // re-enter Debug Mode (stay halted).  The PULP DM abstract command ROM ends
    // every command with EBREAK, so this path is exercised on every abstract
    // register read/write.  It must NOT be treated as a debug exception.
    assign cm_ebreak_in_debug = cm_ebreak & debug_mode;

    // Debug entry cause: 1 = ebreak, 3 = haltreq, 4 = step
    // Priority: haltreq (cause=3) > ebreakm (cause=1) > step (cause=4).
    // cm_step_debug already excludes cm_take_debug and cm_ebreak_debug.
    assign cm_debug_cause = nn_boundary_take_debug             ? 3'd3 :
                            cm_mem_post_debug                ? (debug_req ? 3'd3 : 3'd4) :
                            cm_step_debug                    ? 3'd4 :
                            (cm_ebreak_debug & ~debug_req)    ? 3'd1 : 3'd3;

    // Combined debug entry trigger: haltreq, ebreakm-triggered ebreak, or step
    assign cm_enter_debug = cm_take_debug | cm_ebreak_debug | cm_step_debug |
                            cm_mem_post_debug | nn_boundary_take_debug;

    // Combined illegal: original ilinst + dret outside debug + mret in debug
    logic        cm_illegal_all;
    assign cm_illegal_all = cm_illegal | cm_dret_illegal | cm_mret_in_debug | cm_wfi_illegal |
                            cm_sret_illegal | cm_sfence_illegal;

    // Machine interrupt: taken only on "safe" instructions (not load/store/CSR/DIV/exception)
    // so the interrupted instruction can be safely re-executed after mret.
    // MUL is now safe: ec_mldone (WB) fires at the same cycle as CM (EX+2), so
    // cm_flushpipe suppresses the GPR write when an interrupt is taken on a MUL.
    // mepc points to the MUL (not yet committed), the GPR is not written, and
    // re-execution after mret will produce the correct result.
    // DIV is excluded because the DVU has no cancel path; if an interrupt were
    // taken on a DIV at CM, the in-flight divider would later assert ex_dvdone
    // and write the GPR unconditionally — corrupting architectural state.
    // Suppressed in debug mode, when debug halt is requested (debug has priority),
    // and during single step (dcsr.stepie=0 hardwired).
    // The MM-stage look-ahead decision is carried into CM.  Older committed
    // LOAD/DIV results and committed stores may continue after handler entry;
    // their RVT/store-buffer state is deliberately preserved.  Younger work
    // is held in EX by mm_flushpending and cancelled by the CM flush.
    // The MM decision is an early reservation used to stop younger issue, not
    // the final architectural acceptance.  Revalidate the dynamic enable and
    // priority inputs at CM: a halt request, single-step state, CSR update, or
    // deasserted interrupt source may have changed since mm_irq_candidate was
    // sampled.
    // A still-pending request is reconsidered after dret. Select the source at
    // architectural acceptance in CM: MEI, MSI, then MTI. MM reserves
    // a safe boundary, not a particular source or cause.
    logic cm_external_irq_pending;
    logic cm_machine_irq_pending;
    assign cm_external_irq_pending = csr_mie_meie & mexternal_irq;
    wire cm_software_irq_pending = csr_mie_msie & msoftware_irq;
    assign cm_machine_irq_pending = cm_external_irq_pending | cm_software_irq_pending |
                                    (csr_mie_mtie & mtime_irq);
    logic cm_priv_irq_eligible;
    assign cm_priv_irq_eligible = ENABLE_SMODE ? csr_irq_pending :
        ((csr_is_user_priv | csr_mstatus_mie) & cm_machine_irq_pending);
    assign cm_irq_eligible = cm_priv_irq_eligible &
                             ~debug_mode & ~debug_req & ~csr_dcsr_step;
    assign cm_take_irq = cm_cmvld & cm_irq_candidate & cm_irq_eligible;
    // Debug halt request: taken on the same "safe" instructions as interrupts.
    // Higher priority than interrupts. Cannot re-enter debug mode.
    // Younger MM work would advance into CM on the halt edge (issue #320).
    // Use actual occupancy: an empty MM is safe even without prior look-ahead,
    // e.g. the last CM instruction before an indefinitely delayed fetch.
    // Instruction classification is stable at MM and can be registered with
    // the instruction. Keep request, occupancy and debug-mode decisions live
    // at CM so a late request still sees the last safe boundary (issue #320).
    logic cm_debug_safe;
    lmdffe #(.WIDTH(1)) reg_cm_debug_safe (
        .dout(cm_debug_safe),
        .din(~mm_pma_inst_fault & ~mm_epinst & ~mm_ilinst & ~mm_lsma & ~mm_iama &
             ~mm_csinst & ~mm_ldinst & ~mm_stinst & ~mm_amoinst & ~mm_dvinst & ~is_cbo(mm_icode)),
        .en(mm_cmvld), .clk(clk)
    );
    assign cm_take_debug = debug_req & cm_cmvld & ~mm_cmvld &
                           cm_debug_safe & ~debug_mode;

    // Synchronous exception (ecall/ebreak/illegal/misaligned) —
    // includes debug-mode-specific illegal cases.
    // ebreak with dcsr.ebreakm=1 outside debug mode is NOT a normal exception;
    // it triggers debug entry via cm_ebreak_debug instead.
    // ebreak in debug mode is NOT an exception either; it re-enters the park loop.
    wire cm_exception_reference = cm_ecall | (cm_ebreak & ~cm_ebreak_debug & ~debug_mode) |
                          cm_illegal_all | (cm_cmvld & cm_lsma) |
                          (cm_cmvld & cm_amo_access_fault) | (cm_cmvld & cm_iama) |
                          (cm_cmvld & (cm_pma_inst_fault | cm_pma_data_fault));
    logic cm_sync_fault;
    logic [3:0] cm_sync_fault_code;
    assign cm_exception = ENABLE_SMODE ? cm_cmvld && (cm_sync_fault || wb_store_fault) : cm_exception_reference;

    // Debug exception: exception occurring while in debug mode.
    // Does NOT update mepc/mcause/mstatus — routes to dm_exception_addr.
    logic        cm_debug_exception;
    assign cm_debug_exception = debug_mode & cm_exception;
    assign cm_normal_exception = ~debug_mode & cm_exception;

    // ================================================================
    // Single-step debug: enter debug mode after one instruction commits
    // (or causes a non-retry exception) outside debug mode when dcsr.step=1.
    // Priority: haltreq > ebreakm > step.
    // ================================================================
    assign cm_step_debug = csr_dcsr_step & ~debug_mode & cm_cmvld & ~cm_precise_memory &
                           ~cm_take_debug & ~cm_ebreak_debug;
    assign cm_mem_post_debug = cm_precise_memory && csr_dcsr_step && !debug_mode;

    // Step DPC: where execution would have continued without debug entry.
    // For exceptions, the trap handler is the "next instruction."
    // For mret, the return address (mepc) is the "next instruction."
    // For branches/jumps, cm_next_pc already holds the resolved target.
    always_comb begin
        cm_step_dpc = cm_next_pc;
        if (cm_normal_exception) cm_step_dpc = ENABLE_SMODE ? csr_trap_vector : csr_mtvec_base;
        if (cm_mret)             cm_step_dpc = csr_mepc;
        if (cm_sret)             cm_step_dpc = csr_sepc;
    end

    // Single-step WB allow: when step fires on a normally-retiring instruction,
    // the GPR write must NOT be suppressed by cm_flushpipe.
    logic cm_step_wb_allow;
    assign cm_step_wb_allow = (cm_step_debug | cm_mem_post_debug) & ~cm_exception;
    // PMP synchronization is a successful CSR completion: preserve rd and
    // retirement while discarding younger prefetched instructions.
    // A legal PMP CSR cannot also be an xRET, load/store, or interrupt-safe
    // instruction. Its EX illegal flag and fetch fault are the only possible
    // synchronous faults. Do not put the full exception/delegation cone on
    // this successful write's redirect and GPR enable paths.
    assign cm_pmp_sync = ENABLE_PMP && cm_csinstvld && cm_pmp_write_encoding &&
                         !cm_pma_inst_fault;
    assign cm_satp_sync = ENABLE_SV32 && cm_csinstvld && cm_satp_write_encoding && !cm_pma_inst_fault;
    assign cm_control_wb_allow = cm_step_wb_allow || cm_pmp_sync || cm_satp_sync;

    assign cm_flushpipe = cm_cmvld & (cm_epinst | cm_ilinst | cm_lsma |
                          cm_amo_access_fault | cm_iama | cm_pma_inst_fault | cm_pma_data_fault) |
                          cm_take_irq | cm_take_debug | cm_flush_step |
                          nn_boundary_take_debug | nn_boundary_take_irq | cm_pmp_sync | cm_satp_sync | cm_data_retry;

    // ================================================================
    // mm_flushpending: asserted when the instruction currently in the MM
    // stage will cause a pipeline flush at the CM stage.
    // Used to stall EX dispatch for one cycle (the MM stage), preventing
    // any younger instruction from advancing past EX before the flush fires.
    // This ensures no younger instruction can be in MM or later when
    // cm_flushpipe fires at EX+2, simplifying the flush suppression logic.
    // ================================================================
    logic mm_take_debug;
    // CBO has already changed cache metadata before MM. Like LD/ST/AMO,
    // it must retire before IRQ/halt acceptance at the following boundary.
    assign mm_irq_candidate = mm_cmvld & ~mm_epinst & ~mm_ilinst & ~mm_lsma & ~mm_iama &
                              ~mm_pma_inst_fault &
                              ~mm_csinst & ~mm_ldinst & ~mm_stinst &
                              ~mm_amoinst & ~mm_dvinst & ~is_cbo(mm_icode) &
                              cm_priv_irq_eligible &
                              ~debug_mode & ~debug_req &
                              ~csr_dcsr_step;
    assign mm_take_debug  = debug_req & mm_cmvld &
                            ~mm_pma_inst_fault &
                            ~mm_epinst & ~mm_ilinst & ~mm_lsma & ~mm_iama &
                            ~mm_csinst & ~mm_ldinst & ~mm_stinst &
                            ~mm_amoinst & ~mm_dvinst & ~is_cbo(mm_icode) &
                            ~debug_mode;
    logic mm_step_debug;
    assign mm_step_debug  = csr_dcsr_step & ~debug_mode & mm_cmvld &
                            ~mm_take_debug &
                            ~(mm_cmvld & mm_epinst & (mm_funct12 == 12'h001) &
                              csr_ebreak_debug & ~debug_mode);
    // mm_flushpending is forward-declared at the top of the module.
    assign mm_flushpending = (mm_cmvld & (mm_epinst | mm_ilinst | mm_lsma |
                              mm_amo_access_fault | mm_iama | mm_pma_inst_fault | mm_pma_data_fault)) |
                              mm_irq_candidate | mm_take_debug | wb_store_wait |
                              (csr_dcsr_step & ~debug_mode & mm_cmvld);

`ifndef SYNTHESIS
    // Compare the full flush decisions, including their masking events.
    precise_owner_cannot_replay: assert property (@(posedge clk) disable iff (rst)
        cm_precise_memory |-> !cm_take_irq && !cm_take_debug);
    // The shortened step term alone intentionally has a different priority.
    cm_flush_step_equivalent: assert property (@(posedge clk) disable iff (rst)
        cm_flushpipe == (cm_cmvld & (cm_epinst | cm_ilinst | cm_lsma |
            cm_amo_access_fault | cm_iama | cm_pma_inst_fault | cm_pma_data_fault) |
            cm_take_irq | cm_take_debug | cm_step_debug | cm_mem_post_debug |
            nn_boundary_take_debug | nn_boundary_take_irq | cm_pmp_sync | cm_satp_sync | cm_data_retry));
    cm_owned_step_equivalent: assert property (@(posedge clk) disable iff (rst)
        cm_owned_flush == (cm_cmvld & (cm_epinst | cm_ilinst | cm_lsma |
            cm_amo_access_fault | cm_iama | cm_pma_inst_fault | cm_pma_data_fault) |
            cm_take_irq | cm_take_debug | cm_step_debug | cm_mem_post_debug | cm_pmp_sync | cm_satp_sync | cm_data_retry));
    mm_flush_step_equivalent: assert property (@(posedge clk) disable iff (rst)
        mm_flushpending == ((mm_cmvld & (mm_epinst | mm_ilinst | mm_lsma |
            mm_amo_access_fault | mm_iama | mm_pma_inst_fault | mm_pma_data_fault)) |
            mm_irq_candidate | mm_take_debug | mm_step_debug | wb_store_wait));
`endif

    // RVT selective cancel distinguishes the instruction at CM from a younger
    // instruction in EX:
    // - A pre-commit flush prevents the CM instruction from writing back, so
    //   cancel its reservation.  An exception taken while stepping is also in
    //   this class because the faulting instruction did not retire.
    // - A post-commit flush is normal single-step completion.  Preserve the CM
    //   instruction's reservation until its delayed LOAD/DIV writeback arrives.
    // - Every flush squashes the younger EX instruction, including single-step,
    //   so cancel an EX reservation that was actually allocated at issue.
    logic cm_precommit_flush;
    logic cm_postcommit_flush;
    logic ex_rvt_tracked;
    logic cm_rvt_tracked;
    // The stage registers already carry the instruction class and rd field.
    // Reuse them for cancellation instead of adding a parallel destination
    // pipeline, which needlessly constrains placement on small FPGA devices.
    assign ex_rvt_tracked = ex_ldinst | ex_dvinst |
                            ex_cs_instret | ex_cs_instreth;
    // Keep this narrow classification local to the registered CM instruction.
    // Carrying another classification bit into CM changes GW5A placement enough
    // to miss 50 MHz; see the alternatives measured in issue #264.  Detailed
    // AMO legality decoding remains in EX and is not reintroduced here.
    assign cm_rvt_tracked = cm_ldinst | cm_dvinst |
                            (cm_csinst &
                             ((cm_icode[31:20] == 12'hB02) |
                              (cm_icode[31:20] == 12'hC02) |
                              (cm_icode[31:20] == 12'hB82) |
                              (cm_icode[31:20] == 12'hC82)));
    assign cm_postcommit_flush = cm_control_wb_allow;
    assign cm_precommit_flush = cm_flushpipe & ~cm_postcommit_flush;
    assign cm_rvtcnl_dstv = cm_precommit_flush & cm_rvt_tracked &
                            (!ENABLE_PRECISE_MEMORY | cm_cmvld | cm_data_retry);
    assign cm_rvtcnl_ex = cm_flushpipe & ex_exvld & ex_rvt_tracked;


    if (ENABLE_SV32) begin : gen_sv32_redirect
        // Preserve the complete redirect priority with narrow control logic.
        // The completed PC values enter one parallel data selection instead
        // of a wide mux at every priority level on the trap-vector path.
        wire [9:0] request_pc = {cm_enter_debug, cm_dret, cm_ebreak_in_debug,
            cm_debug_exception, cm_sfence_vma, cm_sret, cm_mret,
            (cm_take_irq | nn_boundary_take_irq), cm_normal_exception,
            (cm_pmp_sync | cm_satp_sync)};
        (* syn_keep = 1 *) wire [10:0] select_pc;
        for (genvar pc_index = 0; pc_index < 10; pc_index++) begin : gen_priority
            assign select_pc[pc_index] = request_pc[pc_index] &&
                                         !(|(request_pc >> (pc_index + 1)));
        end
        assign select_pc[10] = !(|request_pc);
        assign cm_flushedpc =
            ({32{select_pc[10]}} & (cm_data_retry ? cm_instpc : nn_rstvec)) |
            ({32{select_pc[9] | select_pc[7]}} & dm_halt_addr) |
            ({32{select_pc[8]}} & csr_dpc) |
            ({32{select_pc[6]}} & dm_exception_addr) |
            ({32{select_pc[5] | select_pc[0]}} & cm_next_pc) |
            ({32{select_pc[4]}} & csr_sepc) |
            ({32{select_pc[3]}} & csr_mepc) |
            ({32{select_pc[2] | select_pc[1]}} & csr_trap_vector);
`ifndef SYNTHESIS
        redirect_select_is_unique: assert property (@(posedge clk) disable iff (rst)
            $onehot(select_pc));
`endif
    end else begin : gen_legacy_redirect
    always_comb begin
        cm_flushedpc = nn_rstvec;
        if (cm_pmp_sync || cm_satp_sync) cm_flushedpc = cm_next_pc;
        // Synchronous exceptions always target mtvec.BASE.  Interrupts use
        // BASE in Direct mode and BASE + 4*cause in Vectored mode.
        if (cm_normal_exception)                  cm_flushedpc = ENABLE_SMODE ? csr_trap_vector : csr_mtvec_base;
        if (cm_take_irq | nn_boundary_take_irq)    cm_flushedpc =
            ENABLE_SMODE ? csr_trap_vector :
            (csr_mtvec[0] ? (cm_external_irq_pending ? csr_mtvec_external_irq :
                            cm_software_irq_pending ? csr_mtvec_software_irq :
                            csr_mtvec_timer_irq) : csr_mtvec_base);
        if (cm_mret)                            cm_flushedpc = csr_mepc;
        if (cm_sret)                            cm_flushedpc = csr_sepc;
        if (cm_sfence_vma)                      cm_flushedpc = cm_next_pc;
        if (cm_debug_exception)                 cm_flushedpc = dm_exception_addr;
        if (cm_ebreak_in_debug)                 cm_flushedpc = dm_halt_addr;
        if (cm_dret)                            cm_flushedpc = csr_dpc;
        if (cm_enter_debug)                     cm_flushedpc = dm_halt_addr;
    end
    end

    // mtval: bad address (misaligned), instruction (illegal), or the
    // breakpoint instruction address.  Reporting the EBREAK PC is permitted
    // by the privileged specification and avoids losing useful trap context.
    logic        cm_amo_lr;
    assign cm_amo_lr = cm_amoinst & (cm_icode[31:27] == LMtop_pkg::AMO_OP_LR);
    always_comb begin
        // Boundary IRQs have no CM owner. Stale fault payloads must not
        // become the new interrupt's trap value.
        if (ENABLE_SMODE && cm_excp_int) cm_mtval = 32'b0;
        else if (cm_iama | cm_lsma | cm_amo_access_fault | cm_pma_inst_fault | cm_pma_data_fault)
            cm_mtval = cm_excpaddr;
        else if (cm_illegal_all) cm_mtval = cm_icode;
        else if (cm_ebreak) cm_mtval = cm_instpc;
        else cm_mtval = 32'b0;
    end

    // CSR exception update: only for normal (non-debug) exceptions and interrupts.
    // Debug mode exceptions do not update mepc/mcause/mstatus.
    assign cm_excp_vld  = cm_normal_exception | cm_take_irq | nn_boundary_take_irq;
    // A CSR owner requires cm_cmvld, while a boundary IRQ requires its
    // absence. Keep that irrelevant ID/empty-pipeline decision outside the
    // CSR bank's write-enable path; retain every owned trap/xRET priority.
    // The actual decode and paired EX/MM/CM class registers prove that a CSR
    // owner excludes IRQ and xRET. Keep only the owned fault check on this
    // high-fanout enable in the D-cache profile; synchronous faults still win.
    assign cm_csr_write_qualified = ENABLE_DCACHE ?
        cm_csinstvld && (!ENABLE_SMODE || !cm_normal_exception) :
        cm_csinstvld &&
        (!ENABLE_SMODE || !(cm_normal_exception || cm_take_irq || cm_mret || cm_sret));
`ifndef SYNTHESIS
    csr_owner_excludes_irq_xret: assert property (@(posedge clk) disable iff (rst)
        cm_csinstvld |-> !cm_take_irq && !cm_mret && !cm_sret);
    csr_owner_write_equivalent: assert property (@(posedge clk) disable iff (rst)
        cm_csr_write_qualified == (cm_csinstvld &&
            (!ENABLE_SMODE || !(cm_excp_vld || cm_mret || cm_sret))));
`endif

    assign cm_excp_int  = cm_take_irq | nn_boundary_take_irq;
    assign cm_excp_code = (cm_take_irq | nn_boundary_take_irq) ? (ENABLE_SMODE ? csr_irq_code :
                                             (cm_external_irq_pending ?
                                              LMtop_pkg::MCAUSE_M_EXTERNAL_IRQ :
                                              cm_software_irq_pending ? LMtop_pkg::MCAUSE_M_SOFTWARE_IRQ :
                                              LMtop_pkg::MCAUSE_M_TIMER_IRQ)) : cm_sync_excp_code;
    // Keep the synchronous delegation lookup independent of IRQ selection;
    // the CSR uses its live IRQ code when this core accepts an interrupt.
    wire [3:0] cm_sync_code_reference = cm_ipage_fault ? 4'd12 :
                          cm_dpage_fault ? ((cm_ldinst || cm_amo_lr) ? 4'd13 : 4'd15) :
                          cm_pma_inst_fault ? LMtop_pkg::MCAUSE_INST_ACCESS_FAULT :
                          cm_pma_data_fault ? (cm_ldinst ? LMtop_pkg::MCAUSE_LOAD_ACCESS_FAULT :
                                                LMtop_pkg::MCAUSE_STORE_ACCESS_FAULT) :
                          cm_ecall          ? (csr_is_user_priv ? LMtop_pkg::MCAUSE_ECALL_U :
                                               (ENABLE_SMODE && csr_exec_priv == 2'b01) ? 4'd9 :
                                               LMtop_pkg::MCAUSE_ECALL_M)    :
                          cm_ebreak         ? LMtop_pkg::MCAUSE_BREAKPOINT    :
                          cm_illegal_all    ? LMtop_pkg::MCAUSE_ILLEGAL_INST  :
                          cm_iama           ? LMtop_pkg::MCAUSE_INST_MISALIGN :
                          (cm_lsma & cm_lsma_store) ? LMtop_pkg::MCAUSE_STORE_MISALIGN :
                          cm_amo_access_fault ?
                              (cm_amo_lr ? LMtop_pkg::MCAUSE_LOAD_ACCESS_FAULT :
                                           LMtop_pkg::MCAUSE_STORE_ACCESS_FAULT) :
                          LMtop_pkg::MCAUSE_LOAD_MISALIGN;

    // All synchronous outcomes are known in MM. CSR serialization and the
    // existing older-event flush barrier keep privilege/debug configuration
    // unchanged until this owner reaches CM. Register the outcome, rather
    // than decode/encode it and then perform delegation on the redirect path.
    // External IRQ and halt requests are still arbitrated live at CM.
    if (ENABLE_SMODE) begin : gen_sync_fault_stage
        wire mm_ecall = mm_epinst && mm_funct12 == 12'h000;
        wire mm_ebreak = mm_epinst && mm_funct12 == 12'h001;
        wire mm_system_illegal = mm_epinst && (
            (mm_funct12 == 12'h7b2 && !debug_mode) ||
            (mm_funct12 == 12'h302 && (debug_mode || csr_exec_priv != 2'b11)) ||
            (mm_funct12 == 12'h105 && !debug_mode &&
                (csr_is_user_priv || (csr_exec_priv == 2'b01 && csr_tw))) ||
            (mm_icode == 32'h10200073 &&
                (debug_mode || csr_exec_priv == 2'b00 || (csr_exec_priv == 2'b01 && csr_tsr))) ||
            ((mm_icode & 32'hfe007fff) == 32'h12000073 && !debug_mode &&
                (csr_exec_priv == 2'b00 || (csr_exec_priv == 2'b01 && csr_tvm))));
        wire mm_illegal_all = mm_ilinst || mm_system_illegal;
        wire mm_sync_fault = mm_ecall || (mm_ebreak && !csr_ebreak_debug && !debug_mode) ||
            mm_illegal_all || mm_lsma || mm_amo_access_fault || mm_iama ||
            mm_pma_inst_fault || mm_pma_data_fault;
        wire mm_amo_lr = mm_amoinst && mm_icode[31:27] == LMtop_pkg::AMO_OP_LR;
        wire [3:0] mm_sync_fault_code =
            mm_ipage_fault ? 4'd12 :
            mm_dpage_fault ? ((mm_ldinst || mm_amo_lr) ? 4'd13 : 4'd15) :
            mm_pma_inst_fault ? LMtop_pkg::MCAUSE_INST_ACCESS_FAULT :
            mm_pma_data_fault ? (mm_ldinst ? LMtop_pkg::MCAUSE_LOAD_ACCESS_FAULT :
                                            LMtop_pkg::MCAUSE_STORE_ACCESS_FAULT) :
            mm_ecall ? (csr_is_user_priv ? LMtop_pkg::MCAUSE_ECALL_U :
                        csr_exec_priv == 2'b01 ? 4'd9 : LMtop_pkg::MCAUSE_ECALL_M) :
            mm_ebreak ? LMtop_pkg::MCAUSE_BREAKPOINT :
            mm_illegal_all ? LMtop_pkg::MCAUSE_ILLEGAL_INST :
            mm_iama ? LMtop_pkg::MCAUSE_INST_MISALIGN :
            (mm_lsma && mm_lsma_store) ? LMtop_pkg::MCAUSE_STORE_MISALIGN :
            mm_amo_access_fault ? (mm_amo_lr ? LMtop_pkg::MCAUSE_LOAD_ACCESS_FAULT :
                                             LMtop_pkg::MCAUSE_STORE_ACCESS_FAULT) :
            LMtop_pkg::MCAUSE_LOAD_MISALIGN;
        lmdffe #(.WIDTH(5)) reg_cm_sync_fault (
            .dout({cm_sync_fault, cm_sync_fault_code}),
            .din({mm_sync_fault, mm_sync_fault_code}), .en(mm_cmvld), .clk(clk));
    end else begin : gen_no_sync_fault_stage
        assign cm_sync_fault = 1'b0;
        assign cm_sync_fault_code = '0;
    end
    assign cm_sync_excp_code = wb_store_fault ? LMtop_pkg::MCAUSE_STORE_ACCESS_FAULT :
                               ENABLE_SMODE ? cm_sync_fault_code : cm_sync_code_reference;

    // cm_retire_valid: minstret auto-increment pulse (sole consumer: .instret in csr.sv).
    // Counts instructions that commit at CM stage (EX+2) without exception or interrupt.
    // CSR explicit writes to minstret/minstreth suppress the auto-increment in csr.sv.
    // Debug entry (haltreq/ebreakm) does not retire the interrupted instruction.
    // cm_ebreak_in_debug is excluded — it re-enters the park loop, not a retired instruction.
    // Single-step DOES retire the instruction — it has completed normally.
    // debug_mode is excluded — per RISC-V Debug Spec §4.8.2, instructions executed
    // inside Debug Mode must not increment minstret.
    assign cm_commit_valid = cm_cmvld & ~cm_exception & ~cm_take_irq &
                             ~cm_take_debug & ~cm_ebreak_debug & ~cm_ebreak_in_debug;
    assign cm_retire_valid = cm_commit_valid & ~debug_mode;

    // Debug-mode stores still update memory/debug scratch state; debug_mode is
    // excluded only from minstret accounting, not from store commit.
    assign cm_store_commit = cm_cmvld & cm_stinst & ~cm_exception & ~cm_take_irq &
                             ~cm_take_debug & ~cm_ebreak_debug & ~cm_ebreak_in_debug;

`ifndef SYNTHESIS
    // Preserve the full architectural WB behavior while allowing inhibition
    // to use a different, irrelevant destination during a DIV completion.
    // The old LSU mask provides an independent reference for the owner query.
    sync_fault_context_stable: assert property (@(posedge clk) disable iff (rst)
        ENABLE_SMODE && mm_cmvld |=> $stable({csr_exec_priv, debug_mode,
            csr_tsr, csr_tvm, csr_tw, csr_ebreak_debug}));
    sync_fault_equivalent: assert property (@(posedge clk) disable iff (rst)
        ENABLE_SMODE && cm_cmvld |-> cm_exception == cm_exception_reference &&
            cm_sync_excp_code == cm_sync_code_reference);
    initial begin
        if (ENABLE_PMP && !(ENABLE_PMA && ENABLE_PRECISE_MEMORY && ENABLE_SMODE && ENABLE_UMODE))
            $fatal(1, "PMP requires PMA, precise memory and S/U modes");
    end
    pmp_sync_equivalent: assert property (@(posedge clk) disable iff (rst)
        cm_pmp_sync == (ENABLE_PMP && cm_csinstvld && pmp_write_instruction(cm_icode) &&
                        !cm_exception && !cm_take_irq && !cm_take_debug));
    pmp_write_drained: assert property (@(posedge clk) disable iff (rst)
        cm_pmp_sync |-> !nn_if_pmp_busy && !nn_pmp_data_busy && !nn_precise_busy && !ex_amo_busy && !ex_exvld);
    pmp_memory_start_allowed: assert property (@(posedge clk) disable iff (rst)
        ENABLE_PMP && (ex_precise_start || amo_start) |->
            nn_pmp_data_done && nn_pmp_data_allow && nn_pmp_data_reachable);
    pmp_data_has_owner: assert property (@(posedge clk) disable iff (rst)
        ENABLE_PMP && nn_pmp_data_busy |-> ex_exvld && nn_precise_active && !cm_flushpipe);
    pmp_reject_has_no_bus_effect: assert property (@(posedge clk) disable iff (rst)
        ENABLE_PMP && nn_pmp_data_done && !(nn_pmp_data_allow && nn_pmp_data_reachable) |->
            !dreq && !atomic_lock_req);
    logic wb_reference_inhibit, wb_reference_wren;
    assign wb_reference_inhibit =
        ((ea_dvbusy | ex_dvinstvld) & ~ex_dvdone &
         (wb_wbdst == div_pending_dst)) |
        mm_ldbusy[wb_wbdst] |
        (!DATA_STREAM & ex_ldinst & ex_exvld & ~cm_flushpipe & ~mm_flushpending &
         (wb_wbdst == ex_aldst));
    assign wb_reference_wren = ex_dvdone |
        (ec_mldone & (~cm_flushpipe | cm_control_wb_allow) & ~wb_reference_inhibit) |
        (wb_csdone & (~cm_flushpipe | cm_control_wb_allow) & ~wb_reference_inhibit) |
        (wb_alwren & (~cm_flushpipe | cm_control_wb_allow) & ~wb_reference_inhibit);
    wb_done_known: assert property (@(posedge clk) disable iff (rst)
        !$isunknown(ex_dvdone));
    // The raw MUL owner can add a stall only on cycles that cannot dispatch
    // or acquire an RVT owner. Registered RVT reads may independently add a
    // conservative cycle after release (including same-rd DIV/CSR WAW).
    smode_flush_blocks_issue: assert property (@(posedge clk) disable iff (rst)
        ENABLE_SMODE && (cm_flushpipe || mm_flushpending) |->
            !id_issue && !id_rvt_issue);
    smode_mul_owner_outside_flush: assert property (@(posedge clk) disable iff (rst)
        ENABLE_SMODE && !cm_flushpipe && !mm_flushpending |->
            ex_mlinstvld === (ex_exvld & ex_mlinst));
    smode_mul_extra_stall_is_squashed: assert property (@(posedge clk) disable iff (rst)
        ENABLE_SMODE && id_ml_ex_stall && !ex_mlinstvld |->
            (cm_flushpipe || mm_flushpending) && !id_issue && !id_rvt_issue);
    smode_jalr_registered_operand: assert property (@(posedge clk) disable iff (rst)
        ENABLE_SMODE && id_dpvld && id_rvdec.jalr |->
            !id_jalr_ex_stall && id_rs1_registered == id_rs1data);
    smode_lsst_registered_operand: assert property (@(posedge clk) disable iff (rst)
        ENABLE_SMODE && id_dpvld && (id_rvdec.ldinst || id_rvdec.stinst) |->
            !id_lsst_ex_stall && (id_data_stream || nn_precise_older_done) && id_lsbase === id_rs1data);
    smode_amo_drained_operand: assert property (@(posedge clk) disable iff (rst)
        ENABLE_SMODE && id_dpvld && id_rvdec.amoinst |->
            nn_precise_older_done && id_rs1_registered === id_rs1data && id_aop === id_rs1data);
    ldst_address_operands: assert property (@(posedge clk) disable iff (rst)
        id_dpvld && (id_rvdec.ldinst || id_rvdec.stinst) |->
            (id_ls_left + id_ls_offset) === (id_aop + id_bop));
    ldst_address_owner: assert property (@(posedge clk) disable iff (rst)
        ex_exvld && (ex_ldinst || ex_stinst) |-> ex_lsaddr === (ex_aop + ex_bop));
    wb_ex_boundary_factor_equivalent: assert property (@(posedge clk) disable iff (rst)
        wb_ex_eligible == (ex_exvld && !cm_flushpipe && !mm_flushpending));
    smode_div_inhibit_equivalence: assert property (@(posedge clk) disable iff (rst)
        ENABLE_SMODE |-> smode_div_inhibit ==
            ((ea_dvbusy | ex_dvinstvld) & ~ex_dvdone & (wb_inhibit_rd == div_pending_dst)));
    smode_ecall_decode_owner: assert property (@(posedge clk) disable iff (rst)
        ENABLE_SMODE && cm_cmvld |-> cm_ecall_encoding == (cm_funct12 == 12'h000));
    smode_ebreak_decode_owner: assert property (@(posedge clk) disable iff (rst)
        ENABLE_SMODE && cm_cmvld |-> cm_ebreak_encoding == (cm_funct12 == 12'h001));
    smode_mret_decode_owner: assert property (@(posedge clk) disable iff (rst)
        ENABLE_SMODE && cm_cmvld |-> cm_mret_encoding == (cm_funct12 == 12'h302));
    smode_dret_decode_owner: assert property (@(posedge clk) disable iff (rst)
        ENABLE_SMODE && cm_cmvld |-> cm_dret_encoding == (cm_funct12 == 12'h7B2));
    smode_wfi_decode_owner: assert property (@(posedge clk) disable iff (rst)
        ENABLE_SMODE && cm_cmvld |-> cm_wfi_encoding == (cm_funct12 == 12'h105));
    multiply_dispatch_completes: assert property (@(posedge clk) disable iff (rst)
        ex_mlinstvld |-> ex_idone && ex_aldst == ex_icode[11:7]);
    wb_owner_destination: assert property (@(posedge clk) disable iff (rst)
        (ec_mldone || wb_csdone || wb_alwren) |->
            cm_cmvld && cm_icode[11:7] == (ec_mldone ? ec_mldst : wb_aldst));
    smode_sret_decode_owner: assert property (@(posedge clk) disable iff (rst)
        ENABLE_SMODE && cm_cmvld |-> cm_sret_encoding == (cm_icode == 32'h10200073));
    smode_sfence_decode_owner: assert property (@(posedge clk) disable iff (rst)
        ENABLE_SMODE && cm_cmvld |-> cm_sfence_encoding == ((cm_icode & 32'hfe007fff) == 32'h12000073));
    wb_inhibit_query_matches_without_div: assert property (@(posedge clk) disable iff (rst)
        !ex_dvdone |-> wb_inhibit_rd === wb_wbdst);
    wb_inhibit_preserves_write: assert property (@(posedge clk) disable iff (rst)
        !$isunknown(ex_dvdone) |-> wb_rvt_release_en === wb_reference_wren);
    wb_div_split_keeps_load_priority: assert property (@(posedge clk) disable iff (rst)
        wb_wbwren && !wb_rvt_release_en |->
            wb_pending_div && !wb_pending_load && !ex_dvdone &&
            (!wb_ldwren || wb_lddst != wb_wbdst));
    wb_div_split_keeps_bypass_guard: assert property (@(posedge clk) disable iff (rst)
        wb_wbwren && !wb_rvt_release_en && id_dpvld |-> !wb_id_bypass_en);
    wb_div_priority_with_normal_producer: assert property (@(posedge clk) disable iff (rst)
        ex_dvdone && (ec_mldone || wb_csdone || wb_alwren) |->
            wb_wbwren && wb_wbdst == ex_dvdst && wb_wbdata == ex_dvdata);
    wb_inhibit_irrelevant_on_div: cover property (@(posedge clk) disable iff (rst)
        ex_dvdone && (ec_mldone || wb_csdone || wb_alwren) &&
        (wb_rvt_inhibit != wb_reference_inhibit));

    if (ENABLE_PRECISE_MEMORY) begin : gen_precise_contract
        precise_admission: assert property (@(posedge clk) disable iff (rst)
            id_dpvld && id_serial_memory |-> nn_precise_older_done &&
                !nn_boundary_take_debug && !nn_boundary_take_irq);
        precise_owner_blocks_younger: assert property (@(posedge clk) disable iff (rst)
            nn_precise_active |-> !id_dpvld);
        precise_ex_has_owner: assert property (@(posedge clk) disable iff (rst)
            ex_exvld && (ex_ldinst || ex_stinst || ex_amo_candidate) |-> nn_precise_active || ex_data_stream);
        precise_start_has_owner: assert property (@(posedge clk) disable iff (rst)
            ex_precise_start |-> nn_precise_active && ex_exvld && !mm_cmvld && !cm_cmvld);
        precise_complete_before_cm: assert property (@(posedge clk) disable iff (rst)
            nn_precise_busy && !nn_precise_done |-> !cm_precise_memory);
        precise_wb_at_cm: assert property (@(posedge clk) disable iff (rst)
            wb_ldwren |-> cm_precise_memory && !cm_exception && (cm_ldinst || cm_amoinst));
        precise_fault_has_no_write: assert property (@(posedge clk) disable iff (rst)
            cm_precise_memory && cm_exception |-> !wb_ldwren && !cm_retire_valid);
        precise_response_has_owner: assert property (@(posedge clk) disable iff (rst)
            nn_demand_valid |-> nn_precise_busy || ex_amo_busy ||
                                (nn_cache_pte_owner && nn_pte_busy) || nn_dc_writeback_owner == 2);
        precise_boundary_is_not_instruction: assert property (@(posedge clk) disable iff (rst)
            nn_boundary_take_debug || nn_boundary_take_irq |->
                !id_dpvld && !id_rvt_issue && !ex_exvld && !mm_cmvld && !cm_cmvld &&
                !cm_retire_valid && !cm_rvtcnl_dstv && !cm_rvtcnl_ex &&
                !nn_precise_req && !amo_mem_req &&
                (!dreq || (ENABLE_SV32 && (nn_sv32_bus_busy[1] ||
                    (nn_cache_pte_owner && nn_pte_busy)))) && !wb_ldwren);
        precise_ifault_held: assert property (@(posedge clk) disable iff (rst)
            !id_dpvld |=> $stable(ex_ifault));
        precise_post_debug_retires_success: assert property (@(posedge clk) disable iff (rst)
            cm_mem_post_debug && !cm_exception |-> cm_retire_valid && cm_step_wb_allow);
        precise_post_debug_rejects_fault: assert property (@(posedge clk) disable iff (rst)
            cm_mem_post_debug && cm_exception |-> !cm_retire_valid && !cm_step_wb_allow);
    end

    // General pipeline properties share the same synthesis exclusion guard.
`include "LM_sva.sv"
`endif

    // ================================================================
    // Debug Mode state machine
    // ================================================================
    always_ff @(posedge clk) begin
        if (rst)
            debug_mode <= 1'b0;
        else if (cm_enter_debug)
            debug_mode <= 1'b1;
        else if (cm_dret)
            debug_mode <= 1'b0;
    end

    // Debug handshake outputs for PULP-style Debug Module integration.
    // debug_halted:   mirrors the registered debug_mode — high while halted.
    // debug_resuming: 1-cycle pulse when dret commits (same cycle debug_mode→0).
    assign debug_halted   = debug_mode;
    assign debug_resuming = cm_dret;

endmodule // LM

`include "lm_address_adder.sv"
`include "lm_pmp_fetch_gate.sv"

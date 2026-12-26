`include "tb_mtime_write_check.sv"
`include "tb_dcache_bus_kind.sv"
`include "LMtop_pkg.sv"
`include "tb_external_irq_source.sv"
`include "lm_region_pkg.sv"
`include "tb_umode_observer.sv"

// ============================================================================
// tb_LM_direct — Direct-interface testbench for the LM core
//
// Connects directly to the LM core's instruction/data request-response
// interface, bypassing the AXI4-Lite wrapper.  Each memory channel has
// independently configurable latency (including random jitter) so that
// ideal-pipeline performance and hazard behaviour can be studied in
// isolation from the AXI interconnect.
//
// Latency parameters
//   IMEM_ZERO_LATENCY — combinational request/response instruction memory
//   *_MIN_LATENCY  — minimum response latency in clock cycles (>=1);
//                     zero latency is supported only by IMEM_ZERO_LATENCY
//   *_MAX_LATENCY  — maximum response latency in clock cycles (>=MIN)
//   When MIN == MAX the latency is deterministic.
//   When MIN < MAX a uniform-random delay in [MIN, MAX] is chosen per
//   request using $urandom_range.
//   RANDOM_SEED    — seed for the PRNG ($urandom) used by latency jitter.
//                    Change this to get different random sequences.
//   +mem-data-latency=N overrides the data response latency for directed
//   ownership/contention tests without changing the default benchmark model.
// ============================================================================
module tb_LM_direct
    #(
      parameter int unsigned IMEM_MIN_LATENCY = 1,
      parameter int unsigned IMEM_MAX_LATENCY = 1,
      parameter int unsigned IMEM_ZERO_LATENCY = 0,
      parameter int unsigned DMEM_MIN_LATENCY = 1,
      parameter int unsigned DMEM_MAX_LATENCY = 1,
      parameter int unsigned RANDOM_SEED      = 1,
      parameter bit          ENABLE_AEXT      = 1'b1,
      parameter bit          ENABLE_BEXT      = 1'b1,
      parameter bit          ENABLE_ZICOND    = 1'b1,
      parameter bit          ENABLE_PMA       = 1'b0,
      parameter bit          ENABLE_UMODE     = 1'b0,
      parameter bit ENABLE_SMODE = 0,
      parameter bit ENABLE_PMP = 0,
      parameter bit ENABLE_SV32 = 0,
      parameter bit ENABLE_ICACHE = 0,
      parameter bit ENABLE_DCACHE = 0,
      parameter int unsigned DCACHE_SET_BITS = 6,
      parameter bit ENABLE_ZICBOM = 0,
      parameter bit          ENABLE_PRECISE_MEMORY = 1'b0,
      parameter logic [31:0] IMEM_ERROR_ADDR = 32'hffff_ffff,
      parameter bit          IMMEDIATE_EX_REDIRECT = !ENABLE_PRECISE_MEMORY && !ENABLE_SMODE,
      parameter bit          EX_CONTROL_AUDIT = 1'b0,
      parameter bit          EX_LDST_ADDRESS = 1,
      parameter bit          EX_JALR_TARGET = 1,
      parameter bit          ALLOW_ZERO_LATENCY_IF_RESPONSE = 1,
      parameter bit          EARLY_BRANCH_RECOVERY = ENABLE_UMODE && !ENABLE_SMODE && !ENABLE_PRECISE_MEMORY
    )
    (
     output logic        pass,
     input  logic        quiet,
     input  logic        depipe_filter_debug_mode,
     input  logic [31:0] max_cycles,
     input  logic [31:0] mtohost_addr,
     input  logic        clk,
     input  logic        rst
    );

    // ========================================================================
    // Cycle counter / test-completion monitor
    // ========================================================================
    // Optional Whisper comparison trace, paired at rising/falling edges.
    bit whisper_trace;
    integer retire_fd, div_fd;
    bit traced_event, terminal_seen, terminal_retired;
    initial begin
        whisper_trace = $test$plusargs("LM_WHISPER_TRACE");
        // Legacy stores retire before the terminal bus write is observed.
        if (whisper_trace && !ENABLE_PRECISE_MEMORY)
            $fatal(1, "LM_WHISPER_TRACE requires ENABLE_PRECISE_MEMORY");
        if (!whisper_trace) begin
            retire_fd = 0;
            div_fd = 0;
        end else begin
            retire_fd = $fopen("lm-retire.txt", "w");
            div_fd = $fopen("lm-div.txt", "w");
            if (retire_fd == 0 || div_fd == 0) $fatal(1, "cannot open Whisper trace logs");
        end
    end
    final begin
        if (retire_fd != 0) $fclose(retire_fd);
        if (div_fd != 0) $fclose(div_fd);
    end
    always @(posedge clk) if (whisper_trace) begin
        traced_event = !rst && lm_core.cm_cmvld;
        if (!rst && lm_core.ex_dvinstvld)
            $fwrite(div_fd, "issue %08x %08x %d\n",
                    lm_core.ex_instpc, lm_core.ex_icode, lm_core.ex_aldst);
        if (!rst && lm_core.ex_dvdone) begin
            assert (lm_core.wb_wbwren && lm_core.ex_dvdst == lm_core.wb_wbdst);
            $fwrite(div_fd, "done %d %08x\n", lm_core.wb_wbdst, lm_core.wb_wbdata);
        end
        // Retire the terminal store before ending an offline comparison.
        if (!rst && terminal_seen && lm_core.cm_store_commit)
            terminal_retired <= 1'b1;

        if (traced_event) begin
            $fwrite(retire_fd, "event %08x %08x %d %d %d %d %08x %d %d %08x\n",
                lm_core.cm_instpc, lm_core.cm_icode, lm_core.csr_exec_priv,
                lm_core.cm_exception, lm_core.cm_excp_code,
                (lm_core.wb_wbwren && !lm_core.ex_dvdone), lm_core.wb_wbdata, lm_core.wb_wbdst,
                lm_core.wb_ldwren, lm_core.wb_lddata);
            $fwrite(retire_fd, "lddst %d\n", lm_core.wb_lddst);
        end
    end
    always @(negedge clk) if (whisper_trace) begin
        if (traced_event) begin
            $fwrite(retire_fd, "post %08x %08x %08x %08x %08x %08x %08x %08x %08x %08x %08x %08x %08x %08x %08x\n",
                lm_core.csr.csr_mstatus, lm_core.csr.csr_mepc, lm_core.csr.csr_mcause,
                lm_core.csr.csr_mtval, lm_core.csr.csr_medeleg, lm_core.csr.csr_mideleg,
                lm_core.csr.csr_stvec, lm_core.csr.csr_sepc, lm_core.csr.csr_scause,
                lm_core.csr.csr_stval, lm_core.csr.csr_sscratch, lm_core.csr.csr_satp,
                lm_core.csr.csr_mtvec, lm_core.csr.csr_mie, lm_core.csr.csr_mscratch);
        end
        if (terminal_retired) $finish;
    end

    // One seeded sideband request per run. Hold until the core accepts it,
    // so different pipeline latencies cannot lose a one-cycle pulse.
    int unsigned scheduled_after;
    int unsigned scheduled_retired;
    bit scheduled_irq, scheduled_debug, scheduled_pending, scheduled_fired, scheduled_taken;
    initial begin
        scheduled_irq = $test$plusargs("enable_irq_seq=1");
        scheduled_debug = $test$plusargs("enable_debug_seq=1");
        if (scheduled_irq || scheduled_debug) begin
            if (!(ENABLE_PRECISE_MEMORY && ENABLE_SMODE) || scheduled_irq == scheduled_debug)
                $fatal(1, "riscv-dv stimulus requires one sequence and precise S-mode Direct");
            if (!$value$plusargs("riscvdv_after=%d", scheduled_after) || scheduled_after == 0)
                $fatal(1, "riscv-dv stimulus requires a positive retirement count");
        end
    end

    always @(posedge clk) begin
        if (rst) begin
            scheduled_retired <= 0;
            scheduled_pending <= 0;
            scheduled_fired <= 0;
            scheduled_taken <= 0;
        end else if (scheduled_irq || scheduled_debug) begin
            if (lm_core.cm_retire_valid) begin
                scheduled_retired <= scheduled_retired + 1;
                if (!scheduled_fired && scheduled_retired + 1 == scheduled_after) begin
                    scheduled_pending <= 1;
                    scheduled_fired <= 1;
                    $display("RISCVDV_REQUEST retired=%0d", scheduled_after);
                end
            end
            if (scheduled_pending &&
                ((scheduled_irq && (lm_core.nn_boundary_take_irq || lm_core.cm_take_irq)) ||
                 (scheduled_debug && (lm_core.nn_boundary_take_debug || lm_core.cm_take_debug)))) begin
                scheduled_pending <= 0;
                scheduled_taken <= 1;
                $display("RISCVDV_ACCEPT");
            end
        end
    end

    final begin
        if ((scheduled_irq || scheduled_debug) && !scheduled_taken)
            $fatal(1, "riscv-dv request was never accepted");
    end

    integer simcount = 0;
    logic audit_irq;

    // Optional observation only: the regression creates every condition with
    // real instructions and checks that prediction/stall coverage occurred.
    if (EX_CONTROL_AUDIT) begin : gen_ex_control_audit
        integer event_stage = 0;
        logic requested = 1'b0;
        initial begin
            audit_irq = 1'b0;
            if ($value$plusargs("EX_EVENT_STAGE=%d", event_stage)) begin
                if (event_stage < 1 || event_stage > 5)
                    $fatal(1, "invalid EX_EVENT_STAGE");
            end
        end
        always @(posedge clk) begin
            if (rst) begin
                requested <= 1'b0;
                audit_irq <= 1'b0;
            end else begin
                if (!requested && event_stage != 0 &&
                    ((event_stage == 1 && lm_core.id_dpvld && lm_core.id_instpc == 32'h80004900) ||
                     (event_stage == 2 && lm_core.ex_exvld && lm_core.ex_instpc == 32'h80004900) ||
                     (event_stage == 3 && lm_core.ex_exvld && lm_core.ex_instpc == 32'h80004900 &&
                      (lm_core.ex_dvwb_stall || lm_core.ex_ls_mm_stall || lm_core.ex_amo_stall)) ||
                     (event_stage == 4 && lm_core.mm_cmvld && lm_core.mm_instpc == 32'h80004900) ||
                     (event_stage == 5 && lm_core.cm_cmvld && lm_core.cm_instpc == 32'h80004900))) begin
                    requested <= 1'b1;
                    audit_irq <= 1'b1;
                    $display("EX_EVENT_REQUEST stage=%0d", event_stage);
                end
                if (event_stage != 0 && lm_core.cm_take_irq) begin
                    audit_irq <= 1'b0;
                    $display("EX_EVENT_IRQ pc=%h", lm_core.cm_instpc);
                end
                if (event_stage != 0 && lm_core.cm_cmvld && lm_core.cm_instpc == 32'h80004900)
                    $display("EX_EVENT_TARGET retire=%b exception=%b irq=%b",
                             lm_core.cm_retire_valid, lm_core.cm_exception, lm_core.cm_take_irq);
            end
            if (!rst && lm_core.id_dpvld && lm_core.id_instpc == 32'h80004900)
                $display("EXCHECK_ID predicted=%b instruction=%h",
                         lm_core.id_pred_taken, lm_core.id_icode);
            if (!rst && lm_core.ex_exvld && lm_core.ex_instpc == 32'h80004900)
                $display("EXCHECK_EX done=%b dvwait=%b lswait=%b amowait=%b",
                         lm_core.ex_idone, lm_core.ex_dvwb_stall,
                         lm_core.ex_ls_mm_stall, lm_core.ex_amo_stall);
        end
    end else begin : gen_no_event_audit
        assign audit_irq = 1'b0;
    end

    tb_umode_observer privilege_observer (
        .clk(clk), .rst(rst),
        .retire_valid(lm_core.cm_retire_valid),
        .exec_priv(lm_core.csr_exec_priv),
        .debug_mode(lm_core.debug_mode)
    );

    // ========================================================================
    // LM core ↔ testbench wires
    // ========================================================================
    logic [31:0] iaddr;
    logic        ireq;
    logic        iready;
    logic [31:0] irdata;
    logic        irvalid;
    logic        ierror;

    logic [31:0] daddr;
    logic [3:0]  dstrb;
    logic [31:0] dwdata;
    logic        dwrite;
    logic        dreq;
    logic        dready;
    logic [31:0] drdata;
    logic        drvalid;
    logic        derror;

    always @(posedge clk) begin
        simcount++;

        if (max_cycles != 0 && simcount > max_cycles) begin
            if (whisper_trace && !terminal_retired) pass = 0;
            $finish;
        end

        // Detect test pass/fail via data-side write to mtohost_addr
        if (dreq && dready && dwrite && daddr == mtohost_addr && !terminal_seen) begin
`ifdef LM_SURGEFUZZ
            sf_terminal(daddr, dwdata, dstrb);
`endif
            $display("Time %0t: tb_LM_direct: mtohost_addr write detected! addr=%h, data=%h",
                     $time, daddr, dwdata);
            if (dwdata == 32'h00000001) begin
                pass = 1;
            end else begin
                pass = 0;
            end
            if (whisper_trace) terminal_seen <= 1'b1;
            else $finish;
        end
    end

    // ========================================================================
    // CLINT — 64-bit mtime counter & 64-bit mtimecmp comparator
    // ========================================================================
    localparam CLINT_BASE_ADDR  = 32'h02000000;
    localparam CLINT_MTIMECMP   = 32'h02004000;
    localparam CLINT_MTIMECMPH  = 32'h02004004;
    localparam CLINT_MTIME      = 32'h0200BFF8;
    localparam CLINT_MTIMEH     = 32'h0200BFFC;

    logic [63:0] mtime;
    logic [63:0] mtimecmp;
    logic clint_msip;
    logic        timer_irq;
    logic        core_timer_irq, core_external_irq;
    tb_external_irq_source external_irq_source (
        .mm_irq_candidate(lm_core.mm_irq_candidate),
        .clk(clk), .rst(rst), .timer_irq(timer_irq),
        .core_timer_irq(core_timer_irq), .core_external_irq(core_external_irq)
    );

    assign timer_irq = (mtime >= mtimecmp) | audit_irq;

    // ========================================================================
    // UART TX MMIO
    // ========================================================================
    localparam UART_TX_ADDR = 32'h10000000;
    // A-enabled architectural tests use these RAM addresses to inject OBI
    // response errors without changing the normal memory map.
    localparam AMO_READ_ERROR_ADDR  = 32'h801FFFE0;
    localparam AMO_WRITE_ERROR_ADDR = 32'h801FFFE4;
    logic [31:0] directed_write_error_address;
    bit directed_write_error;
    initial directed_write_error = $value$plusargs("data-write-error=%h", directed_write_error_address);
    function automatic bit write_errors(input logic [31:0] addr);
        return (ENABLE_AEXT && addr == AMO_WRITE_ERROR_ADDR) ||
               (directed_write_error && addr == directed_write_error_address);
    endfunction

    // ========================================================================
    // Debug interface — no external debug module in this testbench.
    // debug_req controlled via DEBUG_REQ_ADDR MMIO register.
    // ========================================================================
    localparam DEBUG_REQ_ADDR = 32'h10000010;
    logic debug_req = 1'b0;

    // ========================================================================
    // LM core instance (direct connection — no AXI wrapper)
    // ========================================================================
    logic atomic_lock_req;
    // Benchmark-only platform permissions. Production platforms must supply
    // their own complete map; the legacy default receives no new permissions.
    function automatic lm_region_pkg::region_map_t benchmark_regions();
        lm_region_pkg::region_map_t map;
        map = lm_region_pkg::legacy_map(32'h80000000, 32'hffe00000, 0, 0, 0, 0,
                                       32'h80000000, 32'hffe00000, 0, 0, 0, 32'h80000000, 32'hffe00000);
        if (ENABLE_PMA || ENABLE_PMP) begin
            map[6].region = map[0].region;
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
            map[7].region = lm_region_pkg::region(32'h10000000, 32'hfffffffc, 1);
            map[7].value.pma.kind = lm_region_pkg::MEM_IO;
            map[7].value.pma.executable = 0;
            map[7].value.pma.cacheable = 0;
            map[7].value.pma.read_idempotent = 0;
            map[7].value.pma.write_idempotent = 0;
            map[8] = map[7];
            map[8].region = lm_region_pkg::region(CLINT_BASE_ADDR, 32'hffff0000, 1);
            map[8].update_fields.word_only = 1;
            map[8].value.pma.word_only = 1;
            // Only the simulated mtime words support subword accesses.
            map[9].region = lm_region_pkg::region(CLINT_MTIME, 32'hfffffff8, 1);
            map[9].update_fields.word_only = 1;
            map[9].value.pma.word_only = 0;
        end
        return map;
    endfunction
    LM #(.ENABLE_AEXT(ENABLE_AEXT), .ENABLE_BEXT(ENABLE_BEXT),
         .EX_LDST_ADDRESS(EX_LDST_ADDRESS),
         .EX_JALR_TARGET(EX_JALR_TARGET),
         .ALLOW_ZERO_LATENCY_IF_RESPONSE(ALLOW_ZERO_LATENCY_IF_RESPONSE),
         .ENABLE_ZICOND(ENABLE_ZICOND), .ENABLE_UMODE(ENABLE_UMODE),
         .EARLY_BRANCH_RECOVERY(EARLY_BRANCH_RECOVERY),
         .ENABLE_SMODE(ENABLE_SMODE), .IMMEDIATE_EX_REDIRECT(IMMEDIATE_EX_REDIRECT),
         .ENABLE_PMP(ENABLE_PMP),
         .ENABLE_SV32(ENABLE_SV32),
        .ENABLE_ICACHE(ENABLE_ICACHE),
        .ENABLE_DCACHE(ENABLE_DCACHE),
        .DCACHE_SET_BITS(DCACHE_SET_BITS),
        .ENABLE_ZICBOM(ENABLE_ZICBOM),
        .ENABLE_PRECISE_MEMORY(ENABLE_PRECISE_MEMORY),
         .ENABLE_PMA(ENABLE_PMA || ENABLE_PMP), .REGIONS(benchmark_regions())) lm_core (
        .iaddr     (iaddr),
        .ireq      (ireq),
        .iready    (iready),
        .irdata    (irdata),
        .irvalid   (irvalid),
        .ierror    (ierror),
        .daddr     (daddr),
        .dregion   (),
        .dstrb     (dstrb),
        .dwdata    (dwdata),
        .dwrite    (dwrite),
        .dreq      (dreq),
        .dready    (dready),
        .drdata    (drdata),
        .drvalid   (drvalid),
        .derror    (derror),
        .atomic_lock_req(atomic_lock_req),
        .atomic_lock_gnt(1'b1),
        .reservation_snoop_valid(1'b0),
        .reservation_snoop_addr(32'b0),
        .reservation_snoop_strb(4'b0),
        .external_write_pending(1'b0),
        .mtime_irq (core_timer_irq),
        .msoftware_irq(clint_msip),
        .sexternal_irq(1'b0),
        .mexternal_irq (core_external_irq | (scheduled_irq && scheduled_pending)),
        .mtime_value(64'b0), .mtime_stop(),
        .debug_req        (debug_req | (scheduled_debug && scheduled_pending)),
        .dm_halt_addr     (32'h80000800),  // must match .org in debug test
        .dm_exception_addr(32'h80000C00),  // must match .org in debug test
        .debug_halted     (),              // not used in testbench
        .debug_resuming   (),              // not used in testbench
        .clk       (clk),
        .rst       (rst)
    );

    // ========================================================================
    // Pipeline analysis (depipe)
    // ========================================================================
    tb_depipe depipe_inst (
        .clk          (clk),
        .rst          (rst),
        .quiet        (quiet),
        .depipe_filter_debug_mode (depipe_filter_debug_mode),
        .iaddr        (lm_core.iaddr),
        .ireq         (lm_core.ireq),
        .iready       (lm_core.iready),
        .irdata       (lm_core.irdata),
        .irvalid      (lm_core.irvalid),
        .if_outstanding (|lm_core.ifu.if_outstanding_cnt),
        .id_dpvld     (lm_core.id_dpvld),
        .ex_exvld     (lm_core.ex_exvld),
        .ex_idone     (lm_core.ex_idone),
        .mm_cmvld     (lm_core.mm_cmvld),
        .mm_instvld   (lm_core.lsu.mm_lsinstvld | lm_core.lsu.mm_stinstvld),
        .cm_cmvld     (lm_core.cm_cmvld),
        .wb_wbwren    (lm_core.wb_wbwren),
        .ex_brflush   (lm_core.ex_brflush),
        .wb_wbdst     (lm_core.wb_wbdst),
        .wb_wbdata    (lm_core.wb_wbdata),
        .mm_lddone    (lm_core.mm_lddone),
        .mm_lddst     (lm_core.mm_lddst),
        .mm_lddata    (lm_core.mm_lddata),
        .wb_ldwren    (lm_core.wb_ldwren),
        .wb_lddst     (lm_core.wb_lddst),
        .wb_lddata    (lm_core.wb_lddata),
        .cm_instpc    (lm_core.cm_instpc),
        .dasm         (lm_core.dasm),
        .daddr        (daddr),
        .dstrb        (dstrb),
        .dwdata       (dwdata),
        .dwrite       (dwrite),
        .dreq         (dreq),
        .dready       (dready),
        .drdata       (drdata),
        .drvalid      (drvalid),
        .derror       (derror),
        .csr_time     (lm_core.csr.csr_time[31:0]),
        .debug_mode   (lm_core.debug_mode)
    );

    function automatic logic [3:0] expected_load_strb(
        input logic [2:0] funct3,
        input logic [31:0] addr
    );
        begin
            // Assumes aligned load requests only; misaligned halfword/word
            // accesses are trapped before issuing a read.
            case (funct3[1:0])
                2'd0:    expected_load_strb = (4'b0001 << addr[1:0]);  // lb/lbu
                2'd1:    expected_load_strb = (4'b0011 << addr[1:0]);  // lh/lhu
                2'd2:    expected_load_strb = 4'b1111;                 // lw
                default: expected_load_strb = 4'b0000;
            endcase
        end
    endfunction

    logic [3:0] expected_dstrb;
    wire dcache_refill_read;
    if (ENABLE_DCACHE) begin : gen_refill_strobes
        assign dcache_refill_read = lm_core.gen_dcache.cache.bus_kind.refill_offer;
    end else begin : gen_no_refill_strobes
        assign dcache_refill_read = 1'b0;
    end
    logic       rejected_amo_pending;
    logic       rejected_amo_ex;

    assign rejected_amo_ex = ENABLE_AEXT & lm_core.ex_exvld &
                              lm_core.ex_amoinst &
                              (lm_core.ex_amo_ma |
                               (lm_core.ex_amo_access_fault &
                                ~lm_core.ex_amo_done));

    // A misaligned or PMA-rejected AMO must reach the exception path without
    // starting the sequencer or placing any transaction on the data bus.  Keep
    // the guard active until the corresponding exception reaches commit so a
    // delayed stray request is caught as well as a same-cycle request.
    always_ff @(posedge clk) begin
        if (rst) begin
            rejected_amo_pending <= 1'b0;
        end else begin
            if (rejected_amo_ex) begin
                rejected_amo_pending <= 1'b1;
                assert (!lm_core.amo_start)
                    else $fatal(1, "rejected AMO started the sequencer (time=%0t)", $time);
            end
            if (rejected_amo_ex | rejected_amo_pending)
                assert (!(dreq & dready))
                    else $fatal(1, "rejected AMO issued a data request (time=%0t)", $time);
            if (lm_core.cm_excp_vld)
                rejected_amo_pending <= 1'b0;
        end
    end

    always_comb begin
        if (ENABLE_PRECISE_MEMORY) begin
            expected_dstrb = expected_load_strb(lm_core.ex_funct3, lm_core.ex_lsaddr);
        end else if (lm_core.lsu.ex_load_direct) begin
            expected_dstrb = expected_load_strb(lm_core.lsu.ex_funct3,
                                                lm_core.lsu.ex_lsaddr);
        end else begin
            expected_dstrb = expected_load_strb(lm_core.lsu.mm_funct3,
                                                lm_core.lsu.mm_lsaddr);
        end
    end

    // ========================================================================
    // Safety assertions (same as tb_LM.sv)
    // ========================================================================
    always @(posedge clk) begin
        if (!rst) begin
            // Atomic-opcode candidates are still decoded when A is disabled,
            // but they must not start the sequencer or mutate reservation state.
            if (!ENABLE_AEXT) begin
                assert (!lm_core.amo_start && !atomic_lock_req &&
                        !lm_core.amo_mem_req && !lm_core.amo_lr_done &&
                        !lm_core.ex_amo_sc_consume)
                    else $fatal(1, "A-disabled AMO candidate caused an atomic side effect (time=%0t)",
                                $time);
                assert (!lm_core.reservation_monitor.valid_q)
                    else $fatal(1, "A-disabled AMO candidate created a reservation (time=%0t)",
                                $time);
            end
            if (dreq && !dwrite)
                assert ((ENABLE_PRECISE_MEMORY ?
                         (lm_core.nn_precise_busy && lm_core.ex_exvld && lm_core.ex_ldinst) :
                         ((lm_core.lsu.mm_ldinst & lm_core.lsu.mm_lsinstvld) |
                          lm_core.lsu.ex_load_direct)) | atomic_lock_req |
                         (ENABLE_SV32 && (lm_core.nn_sv32_bus_busy[1] ||
                          (lm_core.nn_cache_pte_owner && lm_core.nn_dc_bus_req && !lm_core.ex_amo_busy))))
                    else $fatal(1, "dreq(read) asserted without load in LSU issue path (time=%0t)", $time);
            if (dreq && !dwrite)
                assert ((atomic_lock_req || dcache_refill_read || (ENABLE_SV32 && (lm_core.nn_sv32_bus_busy[1] ||
                          (lm_core.nn_cache_pte_owner && lm_core.nn_dc_bus_req && !lm_core.ex_amo_busy)))) ?
                        (dstrb == 4'b1111 && daddr[1:0] == 0) : (dstrb == expected_dstrb))
                    else $fatal(1, "dreq(read) dstrb mismatch: dstrb=%b expected=%b (time=%0t)",
                                dstrb, expected_dstrb, $time);
            if (dreq && dwrite)
                assert ((ENABLE_PRECISE_MEMORY ?
                         ((lm_core.nn_precise_busy && lm_core.ex_exvld && lm_core.ex_stinst) ||
                          lm_core.mm_store_take || lm_core.wb_stream_store ||
                          (lm_core.nn_dc_writeback_owner != 0 && lm_core.nn_dc_bus_req && !lm_core.ex_amo_busy)) :
                         (lm_core.lsu.mm_stinst & lm_core.lsu.mm_stinstvld)) | atomic_lock_req)
                    else $fatal(1, "dreq(write) asserted without store in LSU issue path (time=%0t)", $time);
        end
    end

    // ========================================================================
    // Shared memory — 2 MB (same size as AXI testbench)
    // ========================================================================
    localparam MEM_BASE_ADDR = 32'h80000000;
    localparam int unsigned MEM_WORDS = 524288;
    logic [31:0] mem [MEM_WORDS-1:0];

    export "DPI-C" task do_readmemh_file;

    task do_readmemh_file;
        input string file;
        integer fd;
        fd = $fopen(file, "r");
        if (fd == 0) begin
            $fatal(1, "tb_LM_direct: Cannot open memory file: %s", file);
        end
        $fclose(fd);
        $readmemh(file, mem);
        $display("Time %0t: tb_LM_direct: Memory file %s loaded.", $time, file);
    endtask

    // ========================================================================
    // Signature dump — riscv-arch-test support
    // ========================================================================
    export "DPI-C" task dump_signature;

    task dump_signature;
        input string filename;
        input int unsigned begin_addr;
        input int unsigned end_addr;
        integer fd;
        integer addr;
        fd = $fopen(filename, "w");
        if (fd == 0) begin
            $display("tb_LM_direct: ERROR: Cannot open signature file: %s", filename);
            return;
        end
        for (addr = begin_addr; addr < end_addr; addr = addr + 4) begin
            $fwrite(fd, "%08x\n", mem[(addr - MEM_BASE_ADDR) >> 2]);
        end
        $fclose(fd);
        $display("tb_LM_direct: Signature dumped to %s (%0d words)",
                 filename, (end_addr - begin_addr) / 4);
    endtask


    // Address classification helpers
    function logic is_mem_addr(input logic [31:0] addr);
        return (addr >= MEM_BASE_ADDR) && (addr < (MEM_BASE_ADDR + 32'h200000));
    endfunction

    function logic is_clint_addr(input logic [31:0] addr);
        return (addr >= CLINT_BASE_ADDR) && (addr < (CLINT_BASE_ADDR + 32'h10000));
    endfunction

    function logic is_uart_addr(input logic [31:0] addr);
        return (addr == UART_TX_ADDR);
    endfunction

    // Read address → data mapping (shared by immediate and delayed paths)
    function automatic logic [31:0] read_data(input logic [31:0] addr);
        if (is_mem_addr(addr))
            return mem[(addr - MEM_BASE_ADDR) >> 2];
        else if (addr == CLINT_BASE_ADDR)
            return {31'b0, clint_msip};
        else if (addr[31:2] == CLINT_MTIME[31:2])
            return mtime[31:0];
        else if (addr[31:2] == CLINT_MTIMEH[31:2])
            return mtime[63:32];
        else if (addr == CLINT_MTIMECMP)
            return mtimecmp[31:0];
        else if (addr == CLINT_MTIMECMPH)
            return mtimecmp[63:32];
        else
            return 32'h0;
    endfunction

    // ========================================================================
    // PRNG seed
    // ========================================================================
    initial begin
        if (ENABLE_PRECISE_MEMORY && IMEM_ZERO_LATENCY != 0)
            $fatal(1, "precise memory profile requires registered instruction responses");
        if (IMEM_MIN_LATENCY < 1) begin
            $fatal(1, "tb_LM_direct requires IMEM_MIN_LATENCY >= 1");
        end
        if (IMEM_MAX_LATENCY < IMEM_MIN_LATENCY) begin
            $fatal(1, "tb_LM_direct requires IMEM_MAX_LATENCY >= IMEM_MIN_LATENCY");
        end
        if (DMEM_MIN_LATENCY < 1) begin
            $fatal(1, "tb_LM_direct requires DMEM_MIN_LATENCY >= 1");
        end
        if (DMEM_MAX_LATENCY < DMEM_MIN_LATENCY) begin
            $fatal(1, "tb_LM_direct requires DMEM_MAX_LATENCY >= DMEM_MIN_LATENCY");
        end

        // Each seed value produces a different random latency sequence.
        // Use +verilator+seed+<N> or the RANDOM_SEED parameter to vary.
        void'($urandom(RANDOM_SEED));
    end

    // ========================================================================
    // Instruction-side memory model (read-only, multiple outstanding)
    //
    // The IFU may issue up to SKID_DEPTH outstanding requests.
    // Each accepted request is pushed into a FIFO together with a random
    // countdown; when the countdown reaches 0 the response is emitted.
    // ========================================================================
    localparam int unsigned IMEM_FIFO_DEPTH = 8;  // >= IFU SKID_DEPTH

    typedef struct packed {
        logic error;
        logic [31:0] data;
        int unsigned delay;
    } imem_entry_t;

    imem_entry_t imem_fifo [IMEM_FIFO_DEPTH-1:0];
    int unsigned  imem_wr_ptr;
    int unsigned  imem_rd_ptr;
    int unsigned  imem_count;

    logic imem_fifo_full;
    assign imem_fifo_full = (imem_count == IMEM_FIFO_DEPTH);

    generate
        if (IMEM_ZERO_LATENCY != 0) begin : gen_imem_zero_latency
            // True same-cycle response used to verify redirect recovery when
            // request acceptance and instruction return are combinational.
            assign iready = ~rst;
            assign irvalid = ireq & iready;
            assign ierror = ENABLE_PRECISE_MEMORY && irvalid && iaddr == IMEM_ERROR_ADDR;
            assign irdata = is_mem_addr(iaddr) ?
                            mem[(iaddr - MEM_BASE_ADDR) >> 2] : 32'h0000_0000;
        end else begin : gen_imem_queued
            // iready: accept whenever FIFO is not full
            assign iready = ~imem_fifo_full & ~rst;

    // Choose a random latency for the next instruction request.
    function automatic int unsigned imem_latency();
        if (IMEM_MIN_LATENCY == IMEM_MAX_LATENCY)
            return IMEM_MIN_LATENCY;
        else
            return $urandom_range(IMEM_MAX_LATENCY, IMEM_MIN_LATENCY);
    endfunction

            always_ff @(posedge clk) begin
        if (rst) begin
            imem_wr_ptr <= 0;
            imem_rd_ptr <= 0;
            imem_count  <= 0;
            irvalid     <= 1'b0;
            ierror      <= 1'b0;
            irdata      <= 32'b0;
        end else begin : imem_logic
            // --- Enqueue accepted instruction requests -----------------------
            automatic logic deq = 1'b0;
            // fast_resp: when the FIFO is empty and a lat-1 request arrives,
            // respond directly — avoids the 1-cycle enqueue→dequeue pipeline
            // delay that would otherwise inflate the latency to 2 cycles.
            automatic logic fast_resp = 1'b0;
            automatic logic enq = 1'b0;
            automatic int unsigned lat = 0;

            ierror <= 1'b0;

            // Determine whether we are dequeuing this cycle
            if (imem_count != 0 && imem_fifo[imem_rd_ptr].delay == 0) begin
                deq = 1'b1;
            end

            if (ireq && iready) begin
                lat = imem_latency();
                if (lat == 1 && imem_count == 0) begin
                    // FIFO is empty — bypass it and respond directly.
                    fast_resp = 1'b1;
                end else begin
                    // Normal FIFO enqueue.
                    enq = 1'b1;
                    imem_fifo[imem_wr_ptr].data  <= is_mem_addr(iaddr)
                        ? mem[(iaddr - MEM_BASE_ADDR) >> 2]
                        : 32'h0000_0000;
                    imem_fifo[imem_wr_ptr].delay <= lat - 1;
                    imem_fifo[imem_wr_ptr].error <= ENABLE_PRECISE_MEMORY && iaddr == IMEM_ERROR_ADDR;
                    imem_wr_ptr <= (imem_wr_ptr == IMEM_FIFO_DEPTH - 1) ? 0 : imem_wr_ptr + 1;
                end
                if (!quiet)
                    $display("Time %0t: tb_LM_direct: IFetch req addr=%h lat=%0d%s",
                             $time, iaddr, lat, fast_resp ? " (fast)" : "");
            end

            // Update count: +1 for enqueue, -1 for dequeue
            imem_count <= imem_count
                          + (enq ? 1 : 0)
                          - (deq ? 1 : 0);

            // --- Tick delay counters for all queued entries ------------------
            for (int unsigned i = 0; i < IMEM_FIFO_DEPTH; i++) begin
                // Skip delay decrement only for the entry being written this cycle
                if (!(i == imem_wr_ptr && enq)) begin
                    if (imem_fifo[i].delay > 0)
                        imem_fifo[i].delay <= imem_fifo[i].delay - 1;
                end
            end

            // --- Dequeue / fast-response: emit instruction data --------------
            if (fast_resp) begin
                irvalid <= 1'b1;
                ierror <= ENABLE_PRECISE_MEMORY && iaddr == IMEM_ERROR_ADDR;
                irdata  <= is_mem_addr(iaddr)
                    ? mem[(iaddr - MEM_BASE_ADDR) >> 2]
                    : 32'h0000_0000;
            end else if (deq) begin
                irvalid <= 1'b1;
                ierror <= imem_fifo[imem_rd_ptr].error;
                irdata  <= imem_fifo[imem_rd_ptr].data;
                imem_rd_ptr <= (imem_rd_ptr == IMEM_FIFO_DEPTH - 1) ? 0 : imem_rd_ptr + 1;
            end else begin
                irvalid <= 1'b0;
            end
        end
            end
        end
    endgenerate

    // ========================================================================
    // Data-side memory model (read / write, single outstanding)
    //
    // The LSU issues at most one outstanding data request.
    // ========================================================================
    logic        dmem_pending;
    int unsigned dmem_delay;
    logic [31:0] dmem_rdata;
    logic        dmem_is_write;
    logic        dmem_error;
    int unsigned dmem_fixed_latency = 0;
    // A separate backing-memory writer for CBO tests. The marker is an
    // ordinary store to another cache line; the target change has no snoop.
    // A subsequent old-value cache hit proves that maintenance is necessary.
    bit cbo_patch_enabled = 0, cbo_patch_done = 0;
    logic [31:0] cbo_patch_marker, cbo_patch_address, cbo_patch_data;
    longint unsigned cbo_patch_cycle = 0;
    initial begin
        if ($value$plusargs("cbo-external-marker=%h", cbo_patch_marker)) begin
            cbo_patch_enabled = 1;
            assert ($value$plusargs("cbo-external-address=%h", cbo_patch_address) &&
                    $value$plusargs("cbo-external-data=%h", cbo_patch_data))
                else $fatal(1, "CBO external patch needs address and data");
            assert (is_mem_addr(cbo_patch_marker) && is_mem_addr(cbo_patch_address) &&
                    cbo_patch_marker[1:0] == 0 && cbo_patch_address[1:0] == 0 &&
                    cbo_patch_marker[31:5] != cbo_patch_address[31:5])
                else $fatal(1, "CBO external patch address contract");
        end
    end

    initial begin
        if ($value$plusargs("mem-data-latency=%d", dmem_fixed_latency)) begin
            assert (dmem_fixed_latency >= 1 && dmem_fixed_latency <= 1024)
                else $fatal(1, "Invalid direct data response latency");
            $display("DIRECT_DATA_LATENCY %0d", dmem_fixed_latency);
        end
    end

    // Optionally withhold the first grant for a directed WT backpressure test.
    bit stall_first_write;
    logic [31:0] stalled_write_addr;
    logic [1:0] grant_wait;
    initial stall_first_write = $value$plusargs("stall-first-write=%h", stalled_write_addr);
    wire hold_write_grant = stall_first_write && grant_wait != 0 &&
                            dreq && dwrite && daddr == stalled_write_addr;
    always_ff @(posedge clk) begin
        if (rst) grant_wait <= 3;
        else if (hold_write_grant) grant_wait <= grant_wait - 1'b1;
    end
    assign dready = !dmem_pending && !rst && !hold_write_grant;

    function automatic int unsigned dmem_latency();
        if (dmem_fixed_latency != 0)
            return dmem_fixed_latency;
        else if (DMEM_MIN_LATENCY == DMEM_MAX_LATENCY)
            return DMEM_MIN_LATENCY;
        else
            return $urandom_range(DMEM_MAX_LATENCY, DMEM_MIN_LATENCY);
    endfunction

    always_ff @(posedge clk) begin
        logic [63:0] next_mtime;

        if (rst) begin
            mtime <= 64'b0;
            cbo_patch_cycle <= 0;
            cbo_patch_done <= 0;
            dmem_pending <= 1'b0;
            dmem_delay   <= 0;
            drvalid      <= 1'b0;
            drdata       <= 32'b0;
            derror       <= 1'b0;
            dmem_error   <= 1'b0;
            mtimecmp <= 64'hFFFFFFFF_FFFFFFFF;
            clint_msip <= 1'b0;
        end else begin
            next_mtime = mtime + 1;
            cbo_patch_cycle <= cbo_patch_cycle + 1;
            // Default: de-assert drvalid unless we produce a response below
            drvalid <= 1'b0;
            derror  <= 1'b0;

            if (!dmem_pending) begin
                // ---- Accept new data request --------------------------------
                if (dreq && dready) begin
                    automatic int unsigned lat = dmem_latency();

                    if (dwrite) begin
                        // ----- Write path (execute immediately, respond later)
                        if (ENABLE_AEXT && daddr == AMO_READ_ERROR_ADDR) begin
                            $fatal(1, "AMO issued a write after an errored read response");
                        end else if (is_mem_addr(daddr) &&
                                     !write_errors(daddr)) begin
                            if (cbo_patch_enabled && daddr == cbo_patch_marker) begin
                                assert (!cbo_patch_done && dstrb == 4'b1111 &&
                                        !lm_core.reservation_snoop_valid && !lm_core.external_write_pending)
                                    else $fatal(1, "CBO external patch repeated/partial/snooped");
                                $display("CBO_EXTERNAL_PATCH cycle=%0d pa=%0d old=%0d data=%0d snoop=0 pending=0",
                                    cbo_patch_cycle + 1, cbo_patch_address,
                                    mem[(cbo_patch_address - MEM_BASE_ADDR) >> 2], cbo_patch_data);
                                mem[(cbo_patch_address - MEM_BASE_ADDR) >> 2] <= cbo_patch_data;
                                cbo_patch_done <= 1;
                            end
                            for (int i = 0; i < 4; i++) begin
                                if (dstrb[i])
                                    mem[(daddr - MEM_BASE_ADDR) >> 2][i*8 +: 8] <= dwdata[i*8 +: 8];
                            end
                            if (!quiet)
                                $display("Time %0t: tb_LM_direct: Mem Write addr=%h data=%h strb=%h lat=%0d",
                                         $time, daddr, dwdata, dstrb, lat);
                        end else if (daddr == CLINT_BASE_ADDR) begin
                            if (dstrb[0]) clint_msip <= dwdata[0];
                        end else if (daddr[31:3] == CLINT_MTIME[31:3] &&
                             !(write_errors(daddr))) begin
                            // A byte-enabled write replaces the tick and preserves every other byte.
                            if (|dstrb) begin
                                int offset;
                                offset = daddr[2] ? 32 : 0;
                                next_mtime = mtime;
                                for (int i = 0; i < 4; i++) begin
                                    if (dstrb[i])
                                        next_mtime[offset + i*8 +: 8] = dwdata[i*8 +: 8];
                                end
                            end
                        end else if (daddr == CLINT_MTIMECMP) begin
                            for (int i = 0; i < 4; i++) begin
                                if (dstrb[i])
                                    mtimecmp[i*8 +: 8] <= dwdata[i*8 +: 8];
                            end
                            if (!quiet)
                                $display("Time %0t: tb_LM_direct: CLINT mtimecmp[31:0] Write data=%h",
                                         $time, dwdata);
                        end else if (daddr == CLINT_MTIMECMPH) begin
                            for (int i = 0; i < 4; i++) begin
                                if (dstrb[i])
                                    mtimecmp[32 + i*8 +: 8] <= dwdata[i*8 +: 8];
                            end
                            if (!quiet)
                                $display("Time %0t: tb_LM_direct: CLINT mtimecmp[63:32] Write data=%h",
                                         $time, dwdata);
                        end else if (is_uart_addr(daddr)) begin
                            $write("%c", dwdata[7:0]);
                        end else if (daddr == DEBUG_REQ_ADDR) begin
                            debug_req <= dwdata[0];
                            if (!quiet)
                                $display("Time %0t: tb_LM_direct: DEBUG_REQ Write data=%h",
                                         $time, dwdata);
                        end else begin
                            if (!quiet)
                                $display("Time %0t: tb_LM_direct: Unmapped Write addr=%h data=%h",
                                         $time, daddr, dwdata);
                        end
                        dmem_is_write <= 1'b1;
                        dmem_rdata    <= 32'b0;
                    end else begin
                        // ----- Read path
                        dmem_rdata <= read_data(daddr);
                        if (!quiet) begin
                            if (is_mem_addr(daddr))
                                $display("Time %0t: tb_LM_direct: Mem Read addr=%h data=%h lat=%0d",
                                         $time, daddr, read_data(daddr), lat);
                            else if (daddr[31:2] == CLINT_MTIME[31:2])
                                $display("Time %0t: tb_LM_direct: CLINT mtime[31:0] Read data=%h",
                                         $time, mtime[31:0]);
                            else if (daddr[31:2] == CLINT_MTIMEH[31:2])
                                $display("Time %0t: tb_LM_direct: CLINT mtime[63:32] Read data=%h",
                                         $time, mtime[63:32]);
                            else if (daddr == CLINT_MTIMECMP)
                                $display("Time %0t: tb_LM_direct: CLINT mtimecmp[31:0] Read data=%h",
                                         $time, mtimecmp[31:0]);
                            else if (daddr == CLINT_MTIMECMPH)
                                $display("Time %0t: tb_LM_direct: CLINT mtimecmp[63:32] Read data=%h",
                                         $time, mtimecmp[63:32]);
                            else
                                $display("Time %0t: tb_LM_direct: Unmapped Read addr=%h",
                                         $time, daddr);
                        end
                        dmem_is_write <= 1'b0;
                    end

                    dmem_error <= (ENABLE_AEXT && !dwrite && daddr == AMO_READ_ERROR_ADDR) ||
                                   (dwrite && write_errors(daddr));

                    // Schedule the response
                    if (lat == 1) begin
                        // Respond next cycle — skip pending state
                        dmem_pending <= 1'b0;
                        dmem_delay   <= 0;
                        drvalid      <= 1'b1;
                        derror       <= (ENABLE_AEXT && !dwrite && daddr == AMO_READ_ERROR_ADDR) ||
                                   (dwrite && write_errors(daddr));
                        if (!dwrite) begin
                            drdata <= read_data(daddr);
                        end else begin
                            drdata <= 32'b0;
                        end
                    end else begin
                        dmem_pending <= 1'b1;
                        dmem_delay   <= lat - 2;
                        // drvalid stays 0 (set at top of else branch)
                    end
                end
            end else begin
                // ---- Pending request: count down ----------------------------
                if (dmem_delay == 0) begin
                    // Deliver the response
                    drvalid      <= 1'b1;
                    drdata       <= dmem_is_write ? 32'b0 : dmem_rdata;
                    derror       <= dmem_error;
                    dmem_pending <= 1'b0;
                end else begin
                    dmem_delay <= dmem_delay - 1;
                end
            end
            mtime <= next_mtime;
        end
    end

`ifdef LM_SURGEFUZZ
    // Generated observation-only adapter; no alternate memory model or core.
    `include "surgefuzz_observer.svh"
`endif
    tb_mtime_write_check mtime_write_check (
        .clk(clk), .rst(rst),
        .accepted(!dmem_pending && dreq && dready && dwrite &&
            daddr[31:3] == CLINT_MTIME[31:3]),
        .error(write_errors(daddr)), .high_word(daddr[2]),
        .strobe(dstrb), .data(dwdata), .mtime(mtime)
    );
endmodule // tb_LM_direct

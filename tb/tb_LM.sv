`include "tb_mtime_write_check.sv"
`include "tb_tohost_pkg.sv"
`include "tb_dcache_bus_kind.sv"
`include "axi_pkg.sv"
`include "tb_external_irq_source.sv"
`include "tb_umode_observer.sv"
`include "tb_pmp_region_pkg.sv"

module tb_LM
    #(parameter bit ENABLE_ZICOND = 1,
      parameter bit ENABLE_MEXT = 1,
      parameter bit ENABLE_ZMMUL = 0,
      parameter bit ENABLE_AEXT = 1,
      parameter bit ENABLE_UMODE = 0,
      parameter bit ENABLE_SMODE = 0,
      parameter bit ENABLE_PMP = 0,
      parameter bit ENABLE_SV32 = 0,
      parameter bit ENABLE_ICACHE = 0,
      parameter bit ENABLE_DCACHE = 0,
      parameter int unsigned DCACHE_SET_BITS = 6,
      parameter bit ENABLE_ZICBOM = 0,
      parameter bit ENABLE_PRECISE_MEMORY = 0,
      parameter bit EXPECT_ATOMIC_LOCK = 0,
      parameter int unsigned AXI_RESPONSE_DELAY = 0,
      parameter logic [31:0] AXI_RERROR_ADDR = 32'hffff_ffff,
      parameter logic [31:0] AXI_BERROR_ADDR = 32'hffff_ffff)
    (
     output logic        pass,
     input logic         quiet,
     input logic         depipe_filter_debug_mode,
     input logic [31:0]  max_cycles,
     input logic [31:0]  mtohost_addr,
     input logic         clk,
     input logic         rst
     );


    integer simcount = 0;
    tb_umode_observer privilege_observer (
        .clk(clk), .rst(rst),
        .retire_valid(dut.lm_core.cm_retire_valid),
        .exec_priv(dut.lm_core.csr_exec_priv),
        .debug_mode(dut.lm_core.debug_mode)
    );
    logic saw_atomic_lock;
    logic saw_atomic_drain;
    logic skip_atomic_check;
    logic require_live_step_rvt;
    logic saw_step_load_rvt;
    logic saw_step_div_rvt;
    logic inject_debug_on_mm_candidate;
    logic injected_debug_on_mm_candidate;
    logic saw_irq_debug_race;
    logic clear_timer_on_mm_candidate;
    logic cleared_timer_on_mm_candidate;
    logic saw_irq_revalidation;

    initial skip_atomic_check = $test$plusargs("SKIP_ATOMIC_CHECK");
    initial require_live_step_rvt = $test$plusargs("REQUIRE_LIVE_STEP_RVT");
    initial inject_debug_on_mm_candidate = $test$plusargs("INJECT_DEBUG_ON_MM_CANDIDATE");
    initial clear_timer_on_mm_candidate = $test$plusargs("CLEAR_TIMER_ON_MM_CANDIDATE");

    always_ff @(posedge clk) begin
        if (rst) begin
            saw_atomic_lock <= 1'b0;
            saw_atomic_drain <= 1'b0;
            saw_step_load_rvt <= 1'b0;
            saw_step_div_rvt <= 1'b0;
            injected_debug_on_mm_candidate <= 1'b0;
            saw_irq_debug_race <= 1'b0;
            cleared_timer_on_mm_candidate <= 1'b0;
            saw_irq_revalidation <= 1'b0;
        end else if (ENABLE_AEXT) begin
            saw_atomic_lock <= saw_atomic_lock |
                               (dut.atomic_lock_req & dut.atomic_lock_gnt);
            saw_atomic_drain <= saw_atomic_drain |
                                (dut.atomic_lock_req & ~dut.atomic_lock_gnt &
                                 ~dut.atomic_bus_quiescent);
        end
        if (!rst && dut.lm_core.cm_postcommit_flush &&
            dut.lm_core.cm_rvt_tracked && dut.lm_core.cm_icode[11:7] != 5'd0 &&
            dut.lm_core.rvt.rvt[dut.lm_core.cm_icode[11:7]]) begin
            saw_step_load_rvt <= saw_step_load_rvt |
                                 (dut.lm_core.cm_ldinst & ~dut.lm_core.wb_ldwren);
            saw_step_div_rvt <= saw_step_div_rvt |
                                (dut.lm_core.cm_dvinst & ~dut.lm_core.ex_dvdone);
        end
        if (!rst && inject_debug_on_mm_candidate && dut.lm_core.mm_irq_candidate &&
            !injected_debug_on_mm_candidate)
            injected_debug_on_mm_candidate <= 1'b1;
        if (!rst && inject_debug_on_mm_candidate && dut.lm_core.cm_irq_candidate &&
            dut.lm_core.cm_take_debug)
            saw_irq_debug_race <= 1'b1;
        if (!rst && clear_timer_on_mm_candidate && dut.lm_core.mm_irq_candidate &&
            !cleared_timer_on_mm_candidate)
            cleared_timer_on_mm_candidate <= 1'b1;
        if (!rst && clear_timer_on_mm_candidate && dut.lm_core.cm_cmvld &&
            dut.lm_core.cm_irq_candidate && !dut.lm_core.cm_irq_eligible &&
            !dut.lm_core.cm_take_irq)
            saw_irq_revalidation <= 1'b1;
    end

    // A pre-commit flush cancels the CM instruction's reservation.  A normal
    // single-step is post-commit, so its delayed LOAD/DIV reservation remains
    // live.  In both cases, a younger reservation in EX is squashed.
    always_ff @(posedge clk) begin
        if (!rst && dut.lm_core.cm_precommit_flush &&
            dut.lm_core.cm_rvt_tracked)
            assert (dut.lm_core.rvt.wb2wen)
                else $fatal(1, "pre-commit flush did not cancel its RVT entry");
        if (!rst && dut.lm_core.cm_postcommit_flush &&
            dut.lm_core.cm_rvt_tracked)
            assert (!dut.lm_core.rvt.wb2wen)
                else $fatal(1, "single-step prematurely cancelled a live RVT entry");
        if (!rst && dut.lm_core.cm_flushpipe && dut.lm_core.ex_exvld &&
            dut.lm_core.ex_rvt_tracked)
            assert (dut.lm_core.rvt.wb3wen)
                else $fatal(1, "flush did not cancel the younger EX RVT entry");
    end

    // AXI Interface
    axi_pkg::aw_master_t aw_master_i;
    axi_pkg::aw_slave_t  aw_slave_o;
    axi_pkg::w_master_t  w_master_i;
    axi_pkg::w_slave_t   w_slave_o;
    axi_pkg::b_slave_t   b_slave_i;
    axi_pkg::b_master_t  b_master_o;

    // One write slot. Capture each half exactly once, then use the joined
    // payload for every side effect and monitor, even if the live bus changes.
    logic aw_held, w_held;
    logic [31:0] held_addr, held_data;
    logic [3:0] held_strb;
    wire aw_fire = aw_master_i.awvalid && aw_slave_o.awready;
    wire w_fire = w_master_i.wvalid && w_slave_o.wready;
    wire write_accepted = (aw_held || aw_fire) && (w_held || w_fire);
    wire [31:0] write_addr = aw_held ? held_addr : aw_master_i.awaddr;
    wire [31:0] write_data = w_held ? held_data : w_master_i.wdata;
    wire [3:0] write_strb = w_held ? held_strb : w_master_i.wstrb;

    // With a seed, force AW first and W first on the first two writes,
    // then vary READY independently. Zero preserves the original timing.
    int unsigned write_seed, write_rng;
    initial if (!$value$plusargs("axi-write-seed=%d", write_seed)) write_seed = 0;
    logic saw_aw_first, saw_w_first;
    wire allow_aw = write_seed == 0 || (saw_w_first ? !write_rng[0] : !saw_aw_first || w_held);
    wire allow_w = write_seed == 0 || (saw_w_first ? !write_rng[13] : saw_aw_first || aw_held);
    always_ff @(posedge clk) begin
        if (rst) begin
            aw_held <= 0;
            w_held <= 0;
            saw_aw_first <= 0;
            saw_w_first <= 0;
            write_rng <= write_seed;
        end else begin
            write_rng <= {write_rng[30:0], ^(write_rng & 32'h8020_0003)};
            aw_held <= (aw_held || aw_fire) && !write_accepted;
            w_held <= (w_held || w_fire) && !write_accepted;
            if (aw_fire) held_addr <= aw_master_i.awaddr;
            if (w_fire) begin
                held_data <= w_master_i.wdata;
                held_strb <= w_master_i.wstrb;
            end
            // Check each directed transfer before later random stalls can mask it.
            if (write_seed != 0 && write_accepted && !saw_w_first) begin
                if (!saw_aw_first) begin
                    if (!aw_held) $fatal(1, "first AXI write must accept AW before W");
                    saw_aw_first <= 1;
                end else begin
                    if (!w_held) $fatal(1, "second AXI write must accept W before AW");
                    saw_w_first <= 1;
                end
            end
            if ((aw_held && aw_master_i.awvalid) || (w_held && w_master_i.wvalid))
                $fatal(1, "AXI channel reissued before the other half arrived");
        end
    end
    assert property (@(posedge clk) disable iff (rst)
        aw_master_i.awvalid && !aw_slave_o.awready |=> aw_master_i.awvalid && $stable(aw_master_i));
    assert property (@(posedge clk) disable iff (rst)
        w_master_i.wvalid && !w_slave_o.wready |=> w_master_i.wvalid && $stable(w_master_i));

    // Retain the joined payload through B. A request alone is not completion (#321).
    logic tohost_pending;
    logic [31:0] tohost_data;
    logic [3:0] tohost_strb;
    always_ff @(posedge clk) begin
        if (rst) begin
            tohost_pending <= 1'b0;
            tohost_data <= '0;
            tohost_strb <= '0;
        end else begin
            if (b_slave_i.bvalid && b_master_o.bready)
                tohost_pending <= 1'b0;
            if (write_accepted) begin
                tohost_pending <= write_addr == mtohost_addr;
                tohost_data <= write_data;
                tohost_strb <= write_strb;
            end
        end
    end

    always @(posedge clk) begin
        simcount++;

        if (rst) pass = 1'b0;

        if (max_cycles != 0 && simcount > max_cycles) begin
            $finish;
        end

        if (!rst && tohost_pending && b_slave_i.bvalid && b_master_o.bready) begin
`ifdef LM_SURGEFUZZ
            sf_terminal(mtohost_addr, tohost_data, tohost_strb);
`endif
            $display("Time %0t: tb_LM: mtohost write completed: data=%h, strb=%h, bresp=%h",
                     $time, tohost_data, tohost_strb, b_slave_i.bresp);
            if ($test$plusargs("REQUIRE_AXI_SPLIT") && !(saw_aw_first && saw_w_first))
                $fatal(1, "missing split writes: AW first=%b W first=%b", saw_aw_first, saw_w_first);
            if (EXPECT_ATOMIC_LOCK && !skip_atomic_check && !saw_atomic_lock)
                $fatal(1, "A-enabled AXI test completed without an atomic lock grant");
            if (EXPECT_ATOMIC_LOCK && !skip_atomic_check && AXI_RESPONSE_DELAY != 0 &&
                !saw_atomic_drain)
                $fatal(1, "A-enabled AXI test did not drain a pre-atomic transaction");
            if (require_live_step_rvt &&
                !(saw_step_load_rvt && saw_step_div_rvt))
                $fatal(1, "single-step test did not cover live LOAD and DIV RVT entries");
            if (inject_debug_on_mm_candidate && !saw_irq_debug_race)
                $fatal(1, "IRQ/debug priority test did not reach the MM-to-CM race");
            if (clear_timer_on_mm_candidate && !saw_irq_revalidation)
                $fatal(1, "IRQ revalidation test did not reject a stale MM decision");
            if (b_slave_i.bresp == 2'b00 && tb_tohost_pkg::success(tohost_data, tohost_strb)) begin
                pass = 1;
            end else begin
                pass = 0;
            end
            $finish;
        end
    end


    // ========================================================================
    // CLINT — 64-bit mtime counter & 64-bit mtimecmp comparator
    // ========================================================================
    localparam CLINT_BASE_ADDR  = 32'h02000000;
    localparam CLINT_MTIMECMP   = 32'h02004000;  // mtimecmp low
    localparam CLINT_MTIMECMPH  = 32'h02004004;  // mtimecmp high
    localparam CLINT_MTIME      = 32'h0200BFF8;  // mtime low
    localparam CLINT_MTIMEH     = 32'h0200BFFC;  // mtime high

    logic [63:0] mtime;
    logic [63:0] mtimecmp;
    logic clint_msip;
    logic        timer_irq;
    logic        core_timer_irq, core_external_irq;
    tb_external_irq_source external_irq_source (
        .mm_irq_candidate(dut.lm_core.mm_irq_candidate),
        .clk(clk), .rst(rst), .timer_irq(timer_irq),
        .core_timer_irq(core_timer_irq), .core_external_irq(core_external_irq)
    );

    // mtimecmp is written via CLINT MMIO (see write logic below)
    // Reset value ensures timer interrupt is initially inactive.

    assign timer_irq = (mtime >= mtimecmp);

    // ========================================================================
    // UART TX MMIO — write character to simulation console
    // ========================================================================
    localparam UART_TX_ADDR = 32'h10000000;


    axi_pkg::ar_master_t ar_master_i;
    axi_pkg::ar_slave_t  ar_slave_o;
    axi_pkg::r_slave_t   r_slave_i;
    axi_pkg::r_master_t  r_master_o;

    // Debug interface — no external debug module in this testbench.
    // debug_req controlled via DEBUG_REQ_ADDR MMIO register.
    logic debug_req = 1'b0;
    localparam DEBUG_REQ_ADDR = 32'h10000010;

    // This testbench is the only AXI master accessing the memory model.
    LM_axi_wrapper #(.ENABLE_ZICOND(ENABLE_ZICOND),
                     .ENABLE_MEXT(ENABLE_MEXT), .ENABLE_ZMMUL(ENABLE_ZMMUL),
                     .ENABLE_AEXT(ENABLE_AEXT),
                     .ENABLE_UMODE(ENABLE_UMODE),
                     .ENABLE_SMODE(ENABLE_SMODE),
                     .ENABLE_PMP(ENABLE_PMP), .ENABLE_PMA(ENABLE_PMP),
                     .ENABLE_SV32(ENABLE_SV32),
        .ENABLE_ICACHE(ENABLE_ICACHE),
        .ENABLE_DCACHE(ENABLE_DCACHE),
        .DCACHE_SET_BITS(DCACHE_SET_BITS),
        .ENABLE_ZICBOM(ENABLE_ZICBOM),
                     .REGIONS(tb_pmp_region_pkg::permissions(
                         lm_region_pkg::legacy_map(32'h80000000, 32'hffe00000, 0, 0, 0, 0,
                             32'h80000000, 32'hffe00000, 0, 0, 0, 32'h80000000, 32'hffe00000),
                         ENABLE_PMP, 32'h80000000, 32'hffe00000)),
        .ENABLE_PRECISE_MEMORY(ENABLE_PRECISE_MEMORY),
                     .ASSUME_SINGLE_MASTER_ATOMIC_REGION(1'b1)) dut (
        .aw_master_o (aw_master_i),
        .w_master_o  (w_master_i),
        .b_slave_i   (b_slave_i),
        .ar_master_o (ar_master_i),
        .r_slave_i   (r_slave_i),
        .aw_slave_i  (aw_slave_o),
        .w_slave_i   (w_slave_o),
        .b_master_o  (b_master_o),
        .ar_slave_i  (ar_slave_o),
        .r_master_o  (r_master_o),
        .mtime_irq   (core_timer_irq),
        .msoftware_irq(clint_msip),
        .sexternal_irq(1'b0),
        .mexternal_irq(core_external_irq),
        .debug_req        (debug_req),
        .dm_halt_addr     (32'h80000800),  // must match .org in debug test
        .dm_exception_addr(32'h80000C00),  // must match .org in debug test
        .debug_halted     (),              // not used in testbench
        .debug_resuming   (),              // not used in testbench
        .clk         (clk),
        .rst         (rst),
        .quiet       (quiet)
    );

    tb_depipe depipe_inst (
        .clk (clk),
        .rst (rst),
        .quiet (quiet),
        .depipe_filter_debug_mode (depipe_filter_debug_mode),
        .iaddr (dut.lm_core.iaddr),
        .ireq (dut.lm_core.ireq),
        .iready (dut.lm_core.iready),
        .irdata (dut.lm_core.irdata),
        .irvalid (dut.lm_core.irvalid),
        .if_outstanding (|dut.lm_core.ifu.if_outstanding_cnt),
        .id_dpvld (dut.lm_core.id_dpvld),
        .ex_exvld (dut.lm_core.ex_exvld),
        .ex_idone (dut.lm_core.ex_idone),
        .mm_cmvld (dut.lm_core.mm_cmvld),
        .mm_instvld (dut.lm_core.lsu.mm_lsinstvld | dut.lm_core.lsu.mm_stinstvld),
        .cm_cmvld (dut.lm_core.cm_cmvld),
        .wb_wbwren (dut.lm_core.wb_wbwren),
        .ex_brflush (dut.lm_core.ex_brflush),
        .wb_wbdst (dut.lm_core.wb_wbdst),
        .wb_wbdata (dut.lm_core.wb_wbdata),
        .mm_lddone (dut.lm_core.mm_lddone),
        .mm_lddst (dut.lm_core.mm_lddst),
        .mm_lddata (dut.lm_core.mm_lddata),
        .wb_ldwren (dut.lm_core.wb_ldwren),
        .wb_lddst (dut.lm_core.wb_lddst),
        .wb_lddata (dut.lm_core.wb_lddata),
        .cm_instpc (dut.lm_core.cm_instpc),
        .dasm (dut.lm_core.dasm),
        .daddr (dut.daddr),
        .dstrb (dut.dstrb),
        .dwdata (dut.dwdata),
        .dwrite (dut.dwrite),
        .dreq (dut.dreq),
        .dready (dut.dready),
        .drdata (dut.drdata),
        .drvalid (dut.drvalid),
        .derror (dut.derror),
        .csr_time (dut.lm_core.csr.csr_time[31:0]),
        .debug_mode (dut.lm_core.debug_mode)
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
        assign dcache_refill_read = dut.lm_core.gen_dcache.cache.bus_kind.refill_offer;
    end else begin : gen_no_refill_strobes
        assign dcache_refill_read = 1'b0;
    end
    always_comb begin
        if (ENABLE_PRECISE_MEMORY) begin
            expected_dstrb = expected_load_strb(dut.lm_core.ex_funct3, dut.lm_core.ex_lsaddr);
        end else if (dut.lm_core.lsu.ex_load_direct) begin
            expected_dstrb = expected_load_strb(dut.lm_core.lsu.ex_funct3,
                                                dut.lm_core.lsu.ex_lsaddr);
        end else begin
            expected_dstrb = expected_load_strb(dut.lm_core.lsu.mm_funct3,
                                                dut.lm_core.lsu.mm_lsaddr);
        end
    end

    // ========================================================================
    // Safety assertions: dreq must only be asserted by a valid LSU issue path.
    // ========================================================================
    always @(posedge clk) begin
        if (!rst) begin
            if (dut.dreq && !dut.dwrite)
                assert ((ENABLE_PRECISE_MEMORY ?
                         (dut.lm_core.nn_precise_busy && dut.lm_core.ex_exvld && dut.lm_core.ex_ldinst) :
                         ((dut.lm_core.lsu.mm_ldinst & dut.lm_core.lsu.mm_lsinstvld) |
                          dut.lm_core.lsu.ex_load_direct)) | dut.atomic_lock_req |
                         (ENABLE_SV32 && dut.lm_core.nn_sv32_bus_busy[1]))
                    else $fatal(1, "dreq(read) asserted without load in LSU issue path (time=%0t)", $time);
            if (dut.dreq && !dut.dwrite)
                assert ((dut.atomic_lock_req || dcache_refill_read || (ENABLE_SV32 && dut.lm_core.nn_sv32_bus_busy[1])) ?
                                                (dut.dstrb == 4'b1111 && dut.daddr[1:0] == 0) :
                                                (dut.dstrb == expected_dstrb))
                    else $fatal(1, "dreq(read) dstrb mismatch: dstrb=%b expected=%b (time=%0t)",
                                dut.dstrb, expected_dstrb, $time);
            if (dut.dreq && dut.dwrite)
                assert ((ENABLE_PRECISE_MEMORY ?
                         ((dut.lm_core.nn_precise_busy && dut.lm_core.ex_exvld && dut.lm_core.ex_stinst) ||
                          dut.lm_core.mm_store_take || dut.lm_core.wb_stream_store) :
                         (dut.lm_core.lsu.mm_stinst & dut.lm_core.lsu.mm_stinstvld)) | dut.atomic_lock_req)
                    else $fatal(1, "dreq(write) asserted without store in LSU issue path (time=%0t)", $time);
        end
    end

    // AXI Slave (Memory Model)
    // 2 MB for riscv-arch-test (jal-01 needs ~1.75 MB).
    // FPGA targets use their own smaller BRAM — this only affects simulation.
    localparam MEM_BASE_ADDR = 32'h80000000;
    logic [31:0] mem [524288-1:0];

    export "DPI-C" task do_readmemh_file;

    task do_readmemh_file;
        input string file;
        integer fd;
        fd = $fopen(file, "r");
        if (fd == 0) begin
            $fatal(1, "tb_LM: Cannot open memory file: %s", file);
        end
        $fclose(fd);
        $readmemh(file, mem);
        $display("Time %0t: tb_LM: Memory file %s loaded.", $time, file);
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
            $display("tb_LM: ERROR: Cannot open signature file: %s", filename);
            return;
        end
        for (addr = begin_addr; addr < end_addr; addr = addr + 4) begin
            $fwrite(fd, "%08x\n", mem[(addr - MEM_BASE_ADDR) >> 2]);
        end
        $fclose(fd);
        $display("tb_LM: Signature dumped to %s (%0d words)",
                 filename, (end_addr - begin_addr) / 4);
    endtask


    // Address range detection helpers
    function logic is_mem_addr(input logic [31:0] addr);
        return (addr >= MEM_BASE_ADDR) && (addr < (MEM_BASE_ADDR + 32'h200000));
    endfunction

    function logic is_clint_addr(input logic [31:0] addr);
        return (addr >= CLINT_BASE_ADDR) && (addr < (CLINT_BASE_ADDR + 32'h10000));
    endfunction

    function logic is_uart_addr(input logic [31:0] addr);
        return (addr == UART_TX_ADDR);
    endfunction

    localparam int unsigned AXI_DELAY_W =
        (AXI_RESPONSE_DELAY > 0) ? $clog2(AXI_RESPONSE_DELAY + 1) : 1;
    logic [AXI_DELAY_W-1:0] b_delay_count;
    logic [AXI_DELAY_W-1:0] r_delay_count;
    logic                    b_pending;
    logic                    r_pending;

    //-- Write Logic
    always_ff @(posedge clk) begin
        logic [63:0] next_mtime;

        if(rst) begin
            mtime <= 64'b0;
            aw_slave_o.awready <= 1'b0;
            w_slave_o.wready <= 1'b0;
            b_slave_i.bvalid <= 1'b0;
            b_slave_i.bresp <= 2'b00;
            b_delay_count <= '0;
            b_pending <= 1'b0;
            mtimecmp <= 64'hFFFFFFFF_FFFFFFFF;
            clint_msip <= 1'b0;
            debug_req <= 1'b0;
        end else begin
            next_mtime = mtime + 1;
            aw_slave_o.awready <= !b_pending && !b_slave_i.bvalid && !aw_held && !aw_fire && allow_aw;
            w_slave_o.wready <= !b_pending && !b_slave_i.bvalid && !w_held && !w_fire && allow_w;
            if ((b_pending || (b_slave_i.bvalid && !b_master_o.bready)) &&
                (aw_master_i.awvalid || w_master_i.wvalid))
                $fatal(1, "single outstanding AXI write reissued before B completion");

            if (write_accepted) begin
                if (is_mem_addr(write_addr) &&
                    write_addr != AXI_BERROR_ADDR) begin
                    // Main memory write
                    for (int i = 0; i < 4; i++) begin
                        if (write_strb[i])
                            mem[(write_addr - MEM_BASE_ADDR) >> 2][i*8 +: 8] <= write_data[i*8 +: 8];
                    end
                    if (!quiet) $display("Time %0t: tb_LM: Memory Write: addr=%h, data=%h, strb=%h", $time, write_addr, write_data, write_strb);
                end else if (write_addr == CLINT_BASE_ADDR) begin
                    if (write_strb[0]) clint_msip <= write_data[0];
                end else if (write_addr[31:3] == CLINT_MTIME[31:3] &&
                             !(write_addr == AXI_BERROR_ADDR)) begin
                    // A byte-enabled write replaces the tick and preserves every other byte.
                    if (|write_strb) begin
                        int offset;
                        offset = write_addr[2] ? 32 : 0;
                        next_mtime = mtime;
                        for (int i = 0; i < 4; i++) begin
                            if (write_strb[i])
                                next_mtime[offset + i*8 +: 8] = write_data[i*8 +: 8];
                        end
                    end
                end else if (write_addr == CLINT_MTIMECMP) begin
                    // mtimecmp low word
                    for (int i = 0; i < 4; i++) begin
                        if (write_strb[i])
                            mtimecmp[i*8 +: 8] <= write_data[i*8 +: 8];
                    end
                    if (!quiet) $display("Time %0t: tb_LM: CLINT mtimecmp[31:0] Write: data=%h", $time, write_data);
                end else if (write_addr == CLINT_MTIMECMPH) begin
                    // mtimecmp high word
                    for (int i = 0; i < 4; i++) begin
                        if (write_strb[i])
                            mtimecmp[32 + i*8 +: 8] <= write_data[i*8 +: 8];
                    end
                    if (!quiet) $display("Time %0t: tb_LM: CLINT mtimecmp[63:32] Write: data=%h", $time, write_data);
                end else if (is_uart_addr(write_addr)) begin
                    // UART TX: output character
                    $write("%c", write_data[7:0]);
                end else if (write_addr == DEBUG_REQ_ADDR) begin
                    // Debug request MMIO: bit 0 controls debug_req
                    debug_req <= write_data[0];
                    if (!quiet) $display("Time %0t: tb_LM: DEBUG_REQ Write: data=%h", $time, write_data);
                end else begin
                    if (!quiet) $display("Time %0t: tb_LM: Unmapped Write: addr=%h, data=%h", $time, write_addr, write_data);
                end
            end

            // B channel
            if (write_accepted) begin
                b_pending <= 1'b1;
                b_delay_count <= AXI_DELAY_W'(AXI_RESPONSE_DELAY);
                b_slave_i.bresp <= (write_addr == AXI_BERROR_ADDR) ?
                                   2'b10 : 2'b00;
            end else if (b_pending && b_delay_count != '0) begin
                b_delay_count <= b_delay_count - 1'b1;
            end else if (b_pending) begin
                b_pending <= 1'b0;
                b_slave_i.bvalid <= 1'b1;
            end else if (b_slave_i.bvalid && b_master_o.bready) begin
                b_slave_i.bvalid <= 1'b0;
            end

            // Directed-test hook: assert haltreq exactly after the MM-stage
            // timer candidate has been sampled.  At CM, cm_irq_candidate and
            // debug_req are then simultaneously high, exercising the late
            // debug priority that normal MMIO timing cannot guarantee.
            if (inject_debug_on_mm_candidate && dut.lm_core.mm_irq_candidate &&
                !injected_debug_on_mm_candidate)
                debug_req <= 1'b1;
            if (clear_timer_on_mm_candidate && dut.lm_core.mm_irq_candidate &&
                !cleared_timer_on_mm_candidate)
                mtimecmp <= 64'hFFFFFFFF_FFFFFFFF;
            mtime <= next_mtime;
        end
    end

    //-- Read Logic
    always_ff @(posedge clk) begin
        if(rst) begin
            ar_slave_o.arready <= 1'b0;
            r_slave_i.rvalid <= 1'b0;
            r_slave_i.rdata <= 0;
            r_slave_i.rresp <= 2'b00;
            r_delay_count <= '0;
            r_pending <= 1'b0;
        end else begin
            // AR channel
            ar_slave_o.arready <= ~r_pending & ~r_slave_i.rvalid;

            // R channel
            if (ar_master_i.arvalid && ar_slave_o.arready) begin
                ar_slave_o.arready <= 1'b0;
                r_pending <= 1'b1;
                r_delay_count <= AXI_DELAY_W'(AXI_RESPONSE_DELAY);
                r_slave_i.rresp <= (ar_master_i.araddr == AXI_RERROR_ADDR) ?
                                   2'b10 : 2'b00;

                if (is_mem_addr(ar_master_i.araddr)) begin
                    r_slave_i.rdata <= mem[(ar_master_i.araddr - MEM_BASE_ADDR) >> 2];
                    if (!quiet) $display("Time %0t: tb_LM: Memory Read: addr=%h, data=%h", $time, ar_master_i.araddr, mem[(ar_master_i.araddr - MEM_BASE_ADDR) >> 2]);
                end else if (ar_master_i.araddr == CLINT_BASE_ADDR) begin
                    r_slave_i.rdata <= {31'b0, clint_msip};
                end else if (ar_master_i.araddr[31:2] == CLINT_MTIME[31:2]) begin
                    r_slave_i.rdata <= mtime[31:0];
                    if (!quiet) $display("Time %0t: tb_LM: CLINT mtime[31:0] Read: data=%h", $time, mtime[31:0]);
                end else if (ar_master_i.araddr[31:2] == CLINT_MTIMEH[31:2]) begin
                    r_slave_i.rdata <= mtime[63:32];
                    if (!quiet) $display("Time %0t: tb_LM: CLINT mtime[63:32] Read: data=%h", $time, mtime[63:32]);
                end else if (ar_master_i.araddr == CLINT_MTIMECMP) begin
                    r_slave_i.rdata <= mtimecmp[31:0];
                    if (!quiet) $display("Time %0t: tb_LM: CLINT mtimecmp[31:0] Read: data=%h", $time, mtimecmp[31:0]);
                end else if (ar_master_i.araddr == CLINT_MTIMECMPH) begin
                    r_slave_i.rdata <= mtimecmp[63:32];
                    if (!quiet) $display("Time %0t: tb_LM: CLINT mtimecmp[63:32] Read: data=%h", $time, mtimecmp[63:32]);
                end else begin
                    r_slave_i.rdata <= 32'h0;
                    if (!quiet) $display("Time %0t: tb_LM: Unmapped Read: addr=%h", $time, ar_master_i.araddr);
                end
            end else if (r_pending && r_delay_count != '0) begin
                r_delay_count <= r_delay_count - 1'b1;
            end else if (r_pending) begin
                r_pending <= 1'b0;
                r_slave_i.rvalid <= 1'b1;
            end else if (r_slave_i.rvalid && r_master_o.rready) begin
                r_slave_i.rvalid <= 1'b0;
            end
        end
    end

`ifdef LM_SURGEFUZZ
    `include "surgefuzz_observer.svh"
`endif
    tb_mtime_write_check mtime_write_check (
        .clk(clk), .rst(rst),
        .accepted(write_accepted && write_addr[31:3] == CLINT_MTIME[31:3]),
        .error(write_addr == AXI_BERROR_ADDR), .high_word(write_addr[2]),
        .strobe(write_strb), .data(write_data), .mtime(mtime)
    );
endmodule // tb_LM

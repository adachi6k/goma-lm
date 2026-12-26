// LM_sva.sv — SystemVerilog Assertions for the LM core
// This file is included inside `ifndef SYNTHESIS blocks in LM.sv so that
// all property/assert statements are excluded from synthesis tool flows.
// Do not include this file outside a `ifndef SYNTHESIS guard.

`include "LM_lifetime_sva.svh"

    // Applies to every instruction. A held EX instruction cannot be replaced,
    // and all of its dispatch-owned data must remain attached to the same PC.
    property p_ex_wait_blocks_dispatch;
        @(posedge clk) disable iff (rst)
            ex_exvld && !ex_idone && !cm_flushpipe |-> !id_dpvld;
    endproperty
    assert property (p_ex_wait_blocks_dispatch);

    property p_ex_dispatch_state_held;
        @(posedge clk) disable iff (rst)
            ex_exvld && !ex_idone |=>
                $stable({ex_instpc, ex_icode, ex_aop, ex_bop,
                         ex_ldinst, ex_stinst, ex_mlinst, ex_dvinst, ex_csinst,
                         ex_epinst, ex_ilinst, ex_bminst, ex_czinst,
                         ex_amo_candidate, ex_funct12, ex_dstidx, ex_dstvld,
                         ex_funct3, ex_subsra, ex_lsaddr, ex_stdata});
    endproperty
    assert property (p_ex_dispatch_state_held);

    // Control metadata may refresh in an empty slot, but must capture every
    // dispatch and remain unchanged while a valid EX instruction waits.
    property p_ex_dispatch_loads_control;
        @(posedge clk) disable iff (rst)
            id_dpvld |-> ex_control_load;
    endproperty
    assert property (p_ex_dispatch_loads_control);

    property p_ex_wait_holds_control;
        @(posedge clk) disable iff (rst)
            ex_exvld && !ex_idone |=>
                $stable({ex_condbrdp, ex_ucjumpdp, ex_jaldp, ex_calldp,
                         ex_retdp, ex_brpred, ex_brpredtgt, ex_brtgtpc});
    endproperty
    assert property (p_ex_wait_holds_control);

    property p_ex_dispatch_target;
        @(posedge clk) disable iff (rst)
            // Ordinary R-type instructions have no decoded immediate/target.
            // Case equality also preserves four-state comparison semantics.
            id_dpvld && (id_condbrdp || id_ucjumpdp) |=>
                ex_brtgtpc === (($past(id_brbase) + $past(id_brimm)) & ~32'd1);
    endproperty
    assert property (p_ex_dispatch_target);

    if (EARLY_BRANCH_RECOVERY) begin : gen_check_early_branch
        // Check each early direction against the independently resolved EX condition.
        assert property (@(posedge clk) disable iff (rst)
            id_dpvld && gen_early_branch.id_resolve_direction |->
            (gen_early_branch.id_branch_compare.ex_a == id_rs1data) &&
            (gen_early_branch.id_branch_compare.ex_b == id_rs2data));
        assert property (@(posedge clk) disable iff (rst)
            id_dpvld && gen_early_branch.id_resolve_direction
            |=> ex_exvld && ex_condbrdp && (ex_brpred == ex_brcond));
    end

    // BTB: every completed, aligned JAL must produce a taken BTB update.
    // A misaligned JAL traps and must not train a target that cannot be fetched.
    property p_jal_trains_btb;
        @(posedge clk) disable iff (rst)
            (ex_idone & ex_jaldp & ~ex_brtgtpc[1]) |->
                (ex_btb_upd_valid & ex_btb_upd_taken);
    endproperty

    assert property (p_jal_trains_btb)
        else $error("JAL completed without a taken BTB update");

    // A compact RAS signature can occasionally override the static JAL
    // prediction with a wrong target.  Correct predictions must avoid a flush,
    // while a missing or wrong-target prediction must recover in EX.
    property p_correct_jal_prediction_avoids_flush;
        @(posedge clk) disable iff (rst)
            ex_idone && ex_jaldp && ex_brpred &&
            (ex_brpredtgt == ex_brtgtpc) |-> !ex_brflush;
    endproperty

    assert property (p_correct_jal_prediction_avoids_flush);

    property p_wrong_jal_prediction_flushes;
        @(posedge clk) disable iff (rst)
            ex_idone && ex_jaldp && !ex_iama &&
            (!ex_brpred || (ex_brpredtgt != ex_brtgtpc)) |-> ex_brflush;
    endproperty

    assert property (p_wrong_jal_prediction_flushes);

    property p_iama_suppresses_early_redirect_and_training;
        @(posedge clk) disable iff (rst)
            (ex_idone & ex_iama) |->
                (!ex_brflush & !ex_btb_upd_valid &
                 !ex_ras_call_valid & !ex_ras_ret_valid);
    endproperty

    assert property (p_iama_suppresses_early_redirect_and_training)
        else $error("Misaligned control transfer redirected or updated a predictor before CM trap");

    // Regression guard for Debug Spec §4.8.2:
    // Instructions executed while in Debug Mode must not contribute to minstret.
    property p_no_retire_in_debug_mode;
        @(posedge clk) disable iff (rst)
            debug_mode |-> ~cm_retire_valid;
    endproperty

    assert property (p_no_retire_in_debug_mode)
        else $error("cm_retire_valid asserted while debug_mode is active");

    // Complementary guard: cm_retire_valid must match the intended retire
    // condition outside reset so regressions are caught in both directions.
    property p_retire_outside_debug_mode;
        @(posedge clk) disable iff (rst)
            cm_retire_valid ==
            (cm_cmvld & ~cm_exception & ~cm_take_irq &
             ~cm_take_debug & ~cm_ebreak_debug & ~cm_ebreak_in_debug &
             ~debug_mode);
    endproperty

    assert property (p_retire_outside_debug_mode)
        else $error("cm_retire_valid does not match the normal committed-instruction retire condition outside debug mode");

    // The MM look-ahead must stop the younger EX instruction before the IRQ
    // reaches CM.  This is what makes it safe to cancel only uncommitted work.
    property p_mm_irq_candidate_blocks_younger_issue;
        @(posedge clk) disable iff (rst)
            mm_irq_candidate |-> (mm_flushpending & ~ex_idone &
                                  ~ex_dvinstvld & ~ex_ldissuevld & ~ex_lsinstvld);
    endproperty

    assert property (p_mm_irq_candidate_blocks_younger_issue)
        else $error("MM-stage timer IRQ candidate did not block younger EX issue");

    // IRQ acceptance is decided one stage early so mm_flushpending can stop
    // younger EX work before the CM-stage flush.
    property p_cm_irq_candidate_came_from_mm;
        @(posedge clk) disable iff (rst)
            cm_take_irq |-> $past(mm_irq_candidate);
    endproperty

    assert property (p_cm_irq_candidate_came_from_mm)
        else $error("timer IRQ reached CM without an MM-stage candidate");

    // Pipelining the static classification must preserve the original CM
    // predicate for every valid instruction, independently of halt timing.
    property p_debug_safe_matches_cm;
        @(posedge clk) disable iff (rst)
            cm_cmvld |-> (cm_debug_safe ==
                (~cm_pma_inst_fault & ~cm_epinst & ~cm_ilinst & ~cm_lsma & ~cm_iama &
                 ~cm_csinst & ~cm_ldinst & ~cm_stinst & ~cm_amoinst & ~cm_dvinst & ~is_cbo(cm_icode)));
    endproperty
    assert property (p_debug_safe_matches_cm)
        else $error("LM: pipelined debug classification disagrees with CM");

    property p_halt_has_no_younger_mm;
        @(posedge clk) disable iff (rst)
            cm_take_debug |-> ~mm_cmvld;
    endproperty

    assert property (p_halt_has_no_younger_mm)
        else $error("halt accepted with younger MM work");

    // The MM decision may become stale before CM (for example, an older CSR
    // instruction can clear mstatus.MIE on the intervening edge).
    property p_irq_is_eligible_at_cm;
        @(posedge clk) disable iff (rst)
            cm_take_irq |-> cm_irq_eligible;
    endproperty

    assert property (p_irq_is_eligible_at_cm)
        else $error("timer IRQ was accepted after its CM eligibility disappeared");

    // Debug entry has architectural priority over interrupts.  In particular,
    // an asynchronous halt request may arrive after mm_irq_candidate was
    // latched.  That late request must suppress both IRQ acceptance and the
    // associated machine-mode exception CSR update at CM.
    property p_debug_entry_suppresses_irq_candidate;
        @(posedge clk) disable iff (rst)
            (cm_cmvld & cm_irq_candidate & cm_enter_debug) |->
            (~cm_take_irq & ~cm_excp_vld & ~cm_excp_int);
    endproperty

    assert property (p_debug_entry_suppresses_irq_candidate)
        else $error("debug entry overlapped a CM-stage timer IRQ candidate");

    // Conversely, an eligible candidate must still be accepted when no
    // higher-priority debug or single-step entry is selected.
    property p_eligible_irq_candidate_is_taken;
        @(posedge clk) disable iff (rst)
            (cm_cmvld & cm_irq_candidate & cm_irq_eligible) |-> cm_take_irq;
    endproperty

    assert property (p_eligible_irq_candidate_is_taken)
        else $error("eligible timer IRQ candidate was not accepted at CM");

    // An IRQ is taken on a safe, untracked CM instruction.  Therefore its
    // flush may cancel a younger EX reservation, but must not cancel a CM
    // reservation.  Older committed LOAD/DIV reservations remain live until WB.
    property p_irq_preserves_committed_rvt;
        @(posedge clk) disable iff (rst)
            cm_take_irq |-> ~cm_rvtcnl_dstv;
    endproperty

    assert property (p_irq_preserves_committed_rvt)
        else $error("timer IRQ cancelled a committed CM-stage RVT reservation");

    property p_irq_cancels_younger_rvt;
        @(posedge clk) disable iff (rst)
            (cm_take_irq & ex_exvld & ex_rvt_tracked) |-> cm_rvtcnl_ex;
    endproperty

    assert property (p_irq_cancels_younger_rvt)
        else $error("timer IRQ failed to cancel a younger EX-stage RVT reservation");

    // Commit-safe load writeback invariants.
    // nn_ld_buf_valid and nn_ld_cnt > 0 are mutually exclusive:
    // the fast-load buffer holds a load whose data arrived before commit
    // (count==0 by FIFO ordering), while count>0 means older slow loads
    // are ahead in the response FIFO.  LSU enforces this ordering by blocking
    // store-buffer forwarding while any older external load response is pending.
    property p_ld_buf_committed_count_exclusive;
        @(posedge clk) disable iff (rst)
            ~(nn_ld_buf_valid & (nn_ld_cnt > 0));
    endproperty

    assert property (p_ld_buf_committed_count_exclusive)
        else $error("nn_ld_buf_valid and nn_ld_cnt>0 both asserted (mutual exclusion violation)");

    // Regression guard: when mm_lddone fires for a fast load (no commit this
    // cycle, cnt==0), the staging path (nn_ld_data_for_stage) must not fire —
    // that would schedule a GPR write for an uncommitted load one cycle later.
    // nn_ld_data_for_stage requires nn_ld_commit_imm (cm_ld_commit) or nn_ld_cnt>0,
    // so this property is structurally guaranteed; the assertion documents intent.
    property p_ld_wb_not_from_mm_lddone_alone;
        @(posedge clk) disable iff (rst)
            (mm_lddone & ~cm_ld_commit & (nn_ld_cnt == 0)) |-> ~nn_ld_data_for_stage;
    endproperty

    assert property (p_ld_wb_not_from_mm_lddone_alone)
        else $error("nn_ld_data_for_stage asserted from mm_lddone alone without commit (uncommitted load staging)");

    // id_rvt_issue is a timing replica of id_issue.  Keep both decisions
    // identical so an instruction cannot enter EX without the matching RVT update.
    property p_rvt_issue_matches_issue;
        @(posedge clk) disable iff (rst)
            id_rvt_issue == id_issue;
    endproperty

    assert property (p_rvt_issue_matches_issue)
        else $error("RVT issue replica diverged from the pipeline issue decision");

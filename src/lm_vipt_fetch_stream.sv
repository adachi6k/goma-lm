`ifndef LM_VIPT_FETCH_STREAM_SV
`define LM_VIPT_FETCH_STREAM_SV

// The IF slot owns the registered RAM outputs. ID holds both ways until the
// physical tag and execute bit select one instruction. If dispatch stalls,
// spill the evaluated oldest instruction and keep the other two owners in place.
module lm_vipt_fetch_stream #(parameter int unsigned SET_BITS = 6,
                              parameter bit IMMEDIATE_EX_REDIRECT = 0) (
    input logic clk, rst,
    input logic cm_flush, ex_flush, id_redirect, stop_new, snoop,
    input logic ia_req, ia_bare, ia_pred_taken,
`ifdef LM_VIPT_FETCH_PAGED
    output logic fetch_lookup,
    output logic [19:0] fetch_vpn,
    input logic fetch_hit, fetch_level,
    input logic [21:0] fetch_ppn,
    input logic [7:0] fetch_flags,
`endif
    input logic [31:0] ia_pc, ia_pred_target,
    input logic [1:0] ia_priv,
    output logic ia_ready, ia_capacity,
    output logic replay,
    output logic [31:0] replay_pc,
    input logic cache_ready,
    output logic [SET_BITS+2:0] read_word,
    input logic [SET_BITS+2:0] translated_word,
    input logic [1:0][29-SET_BITS:0] ram_tags,
    input logic [1:0][31:0] ram_data,
    output logic touch, touch_way,
    output logic [SET_BITS-1:0] touch_set,
    output logic slow_req,
    output logic [31:0] slow_pc,
    output logic [1:0] slow_priv,
    input logic slow_ready, slow_valid, slow_error, slow_page_fault,
    input logic [31:0] slow_data,
    input logic id_issue,
    output logic id_valid, id_fault, id_page_fault, id_pred_taken, id_prediction_sent, id_static_taken,
    output logic [31:0] id_word, id_pc, id_pred_target
);
    localparam int unsigned TAG_BITS = 27 - SET_BITS;
`ifdef LM_VIPT_FETCH_PAGED
    localparam bit PAGED = 1'b1;
`else
    localparam bit PAGED = 1'b0;
`endif
    typedef struct packed {
        logic [31:2] pc, target;
        logic [1:0]  priv;
        logic        taken;
    } meta_t;
    typedef enum logic [1:0] {Idle, Request, Waiting, Draining} state_e;
    state_e state;
    meta_t ia_meta, if_meta, raw_meta, spill_meta;
    logic if_valid, raw_valid, spill_valid, resolved;
    logic [1:0][TAG_BITS+2:0] tags;
    logic [1:0][31:0] words;
    logic [31:0] spill_word;
    logic reply_error, reply_page, spill_error, spill_page;
    // A translated request can use the third credit even while both ID
    // slots are occupied. If its reply arrives before either slot drains,
    // retain the checked word in IF until it can advance in order.
    logic if_checked, if_error, if_page;
    logic [31:0] if_checked_word;
    // A pipelined ITLB miss only reaches the service as the oldest word.
    wire put_reply_in_id = state == Waiting && slow_valid && (PAGED || !spill_valid || !raw_valid);
    wire put_reply_in_if = !PAGED && state == Waiting && slow_valid && spill_valid && raw_valid;
    logic [1:0] hit, executable;
    wire fire = ia_req && ia_ready;
`ifdef LM_VIPT_FETCH_PAGED
    logic if_bare, raw_bare;
    always_ff @(posedge clk) begin
        if (fire) if_bare <= ia_bare;
        if (!spill_valid) raw_bare <= if_bare;
    end
    // IA can pre-read the shared ITLB when its IF slot can advance.
    // Only the accepted cache owner can later issue in ID.
    assign fetch_lookup = !spill_valid && !ia_bare;
    assign fetch_vpn = ia_pc[31:12];
    wire [19:0] if_physical_page = {if_bare ? if_meta.pc[31:22] : fetch_ppn[19:10],
                               if_bare || fetch_level ? if_meta.pc[21:12] : fetch_ppn[9:0]};
    logic fast_way_one;
    // Preselect the decoder input at the IF/ID register. Both physical tags
    // and execution certificates still qualify issue and replay in ID.
    wire [31:2] if_physical_word = {if_physical_page, if_meta.pc[11:2]};
    always_ff @(posedge clk) if (!spill_valid)
        fast_way_one <= ram_tags[1][TAG_BITS] &&
                        ram_tags[1][TAG_BITS-1:0] == if_physical_word[31:SET_BITS+5];
    logic [19:0] page;
    logic translation_ok;
    always_ff @(posedge clk) if (!spill_valid) begin
        page[19:10] <= if_bare ? if_meta.pc[31:22] : fetch_ppn[19:10];
        page[9:0] <= if_bare || fetch_level ? if_meta.pc[21:12] : fetch_ppn[9:0];
        translation_ok <= if_bare || (fetch_hit && fetch_ppn[21:20] == 0 &&
            fetch_flags[6] && fetch_flags[3] && fetch_flags[4] == (if_meta.priv == 2'b00));
    end
    wire [31:2] physical_word = {page,raw_meta.pc[11:2]};
`else
    wire [31:2] physical_word = raw_meta.pc;
    wire translation_ok = 1'b1;
`endif
    for (genvar way=0; way<2; way++) begin : gen_way
        // Bound each physical-tag comparison before the final reduction.
        // A monolithic equality maps to a 21-bit carry chain on GW5A.
        localparam int unsigned GROUPS = (TAG_BITS+3)/4;
        (* syn_keep = 1 *) wire [GROUPS-1:0] equal_group;
        for (genvar g=0; g<GROUPS; g++) begin : gen_compare
            localparam int unsigned BITS = TAG_BITS-4*g < 4 ? TAG_BITS-4*g : 4;
            assign equal_group[g] = tags[way][4*g+:BITS] == physical_word[SET_BITS+5+4*g+:BITS];
        end
        assign hit[way] = tags[way][TAG_BITS] && (&equal_group);
        assign executable[way] = raw_meta.priv == 2'b11 ?
                                 tags[way][TAG_BITS+2] : tags[way][TAG_BITS+1];
    end
    wire raw_fault = resolved ? reply_error : !(|(hit & executable));
    wire raw_page = resolved && reply_page;
    `ifdef LM_VIPT_FETCH_PAGED
    wire way_one = !resolved && fast_way_one;
`ifndef SYNTHESIS
    preselect_matches_full_tag: assert property (@(posedge clk) disable iff (rst)
        raw_valid && !resolved |-> fast_way_one == hit[1]);
`endif
`else
    wire way_one = !resolved && hit[1];
`endif
    wire [31:0] raw_word = way_one ? words[1] : words[0];
    logic [1:0] static_taken;
    logic spill_static;
    // IA PCs are word aligned. The immediate low bit rejects a target at
    // PC+2. Reserved branch funct3 encodings have no static prediction.
    function automatic logic predict_static(input logic [31:0] insn);
        return (insn[6:0] == 7'h6f && !insn[21]) ||
               (insn[6:0] == 7'h63 && insn[14:13] != 2'b01 && insn[31] && !insn[8]);
    endfunction
    wire [1:0][31:0] offered_words;
    for (genvar way = 0; way < 2; way++) begin : gen_read_word
        wire allowed = if_meta.priv == 2'b11 ? ram_tags[way][TAG_BITS+2] :
                                                ram_tags[way][TAG_BITS+1];
        assign offered_words[way] = allowed ? ram_data[way] : 32'h00000013;
    end
    wire [31:0] next_word0 = put_reply_in_id ? (slow_error ? 32'h00000013 : slow_data) :
                             if_checked ? if_checked_word : offered_words[0];
    wire translated_hit = translation_ok && (|hit);
    wire verdict = raw_valid && (resolved || translated_hit);
    wire miss = raw_valid && !resolved && !translated_hit && !spill_valid;
    wire redirect = cm_flush || ex_flush || id_redirect;
    wire retain_branch = id_redirect && !id_issue && !cm_flush && !ex_flush && !snoop;
    always_ff @(posedge clk) begin
        if (rst || cm_flush || ex_flush || snoop || id_issue) id_prediction_sent <= 1'b0;
        else if (id_redirect) id_prediction_sent <= 1'b1;
    end
    wire restart = snoop && (spill_valid || raw_valid || if_valid ||
                             state == Request || state == Waiting);
    wire direct_slow = !PAGED && !ia_bare && state == Idle && (!if_valid || !spill_valid);
    wire fast_fire = fire && (PAGED || ia_bare);
    assign ia_meta = {ia_pc[31:2], ia_pred_target[31:2], ia_priv,
                      ia_pred_taken && !(IMMEDIATE_EX_REDIRECT && ex_flush)};
    // Capacity uses registered ownership. Dispatch need not reach the RAM
    // enable or the PC incrementer on the same cycle.
    assign ia_capacity = state == Idle && !replay && !stop_new &&
        !rst && !snoop && (PAGED || ia_bare ? cache_ready && !spill_valid : direct_slow && slow_ready);
    assign ia_ready = ia_capacity && !cm_flush &&
        (ex_flush ? IMMEDIATE_EX_REDIRECT && (PAGED || ia_bare) : !id_redirect);
    assign slow_req = state == Request || (direct_slow && ia_req && !stop_new &&
        !replay && !snoop && !redirect && !rst);
    assign slow_pc = state == Request ? {if_meta.pc, 2'b0} : ia_pc;
    assign slow_priv = state == Request ? if_meta.priv : ia_priv;
    assign read_word = state != Idle ? translated_word :
                       spill_valid ? if_meta.pc[SET_BITS+4:2] : ia_pc[SET_BITS+4:2];

    assign id_valid = (spill_valid || verdict) && !snoop;
    // The alternate source is available before way one's tag match.
    assign id_word = way_one && !spill_valid ? words[1] : spill_valid ? spill_word : words[0];
    assign id_static_taken = way_one && !spill_valid ? static_taken[1] :
                             spill_valid ? spill_static : static_taken[0];
    assign id_fault = spill_valid ? spill_error : raw_fault;
    assign id_page_fault = spill_valid ? spill_page : raw_page;
    assign id_pc = spill_valid ? {spill_meta.pc, 2'b0} : {raw_meta.pc, 2'b0};
    assign id_pred_taken = spill_valid ? spill_meta.taken : raw_meta.taken;
    assign id_pred_target = spill_valid ? {spill_meta.target, 2'b0} : {raw_meta.target, 2'b0};

    assign touch = raw_valid && !resolved && !spill_valid && translated_hit && !snoop;
    assign touch_way = hit[1];
    assign touch_set = raw_meta.pc[SET_BITS+4:5];

    // On a Bare miss the slow owner retains the demand identity. Younger
    // PCs have already advanced IA; reinstall the predicted successor once.
    // An external write instead replays the oldest unissued PC itself.
    always_ff @(posedge clk) begin
        replay <= !rst && !redirect && (restart || (miss && !snoop));
        if (restart) replay_pc <= spill_valid || raw_valid ? id_pc : {if_meta.pc, 2'b0};
        else replay_pc <= raw_meta.taken ? {raw_meta.target, 2'b0} :
                                          {raw_meta.pc + 30'd1, 2'b0};
    end

    always_ff @(posedge clk) begin
        if (!spill_valid) begin
            spill_meta <= raw_meta;
            spill_word <= raw_word;
            spill_static <= way_one ? static_taken[1] : static_taken[0];
            spill_error <= raw_fault;
            spill_page <= raw_page;
        end
        if (!spill_valid || put_reply_in_id) begin
            raw_meta <= if_meta;
            tags <= ram_tags;
            // Precompute each candidate's harmless fault payload and static
            // direction in IF. ID still qualifies the word with both full
            // physical tags and the execute certificate of the selected way.
            words[1] <= offered_words[1];
            words[0] <= next_word0;
            static_taken <= {predict_static(offered_words[1]), predict_static(next_word0)};
            reply_error <= put_reply_in_id ? slow_error : if_error;
            reply_page <= put_reply_in_id ? slow_page_fault : if_page;
        end
        if (slow_valid) begin
            if_checked_word <= slow_error ? 32'h00000013 : slow_data;
            if_error <= slow_error;
            if_page <= slow_page_fault;
        end
        if (rst || redirect || snoop || miss) if_checked <= 1'b0;
        else if (put_reply_in_if) if_checked <= 1'b1;
        else if (state == Idle && !spill_valid) if_checked <= 1'b0;
        if (miss) if_meta <= raw_meta;
        if (fire && (!miss || ex_flush)) if_meta <= ia_meta;

        if (rst) begin
            state <= Idle;
            if_valid <= 1'b0;
            raw_valid <= 1'b0;
            spill_valid <= 1'b0;
            resolved <= 1'b0;
        end else if (redirect || snoop) begin
            // A redirected fast request already addresses the EX target.
            if_valid <= fast_fire && ex_flush;
            raw_valid <= 1'b0;
            spill_valid <= retain_branch;
            resolved <= 1'b0;
            state <= (state == Waiting || state == Draining) && !slow_valid ? Draining : Idle;
        end else begin
            case (state)
                Idle: begin
                    if (spill_valid) begin
                        if (id_issue) spill_valid <= 1'b0;
                    end else begin
                        spill_valid <= verdict && !id_issue;
                        raw_valid <= if_valid;
                        resolved <= if_checked;
                        if_valid <= fast_fire;
                    end
                    if (miss) begin
                        state <= Request;
                        if_valid <= 1'b0;
                        raw_valid <= 1'b0;
                    end else if (direct_slow && fire) state <= Waiting;
                end
                Request: if (slow_req && slow_ready) state <= Waiting;
                Waiting: begin
                    if (spill_valid) begin
                        if (id_issue) spill_valid <= 1'b0;
                    end else begin
                        spill_valid <= verdict && !id_issue;
                        raw_valid <= 1'b0;
                    end
                    if (slow_valid) begin
                        state <= Idle;
                        if (put_reply_in_id) begin
                            raw_valid <= 1'b1;
                            resolved <= 1'b1;
                        end else if_valid <= 1'b1;
                    end
                end
                Draining: if (slow_valid) state <= Idle;
            endcase
        end
    end
`ifndef SYNTHESIS
    // On a miss the demand moves to Request while younger IF/IA owners
    // are discarded. A cancelled external transaction belongs to Draining
    // until its response, and no longer counts as an architectural owner.
    wire [2:0] live = 3'(if_valid) + 3'(raw_valid) + 3'(spill_valid) +
                      3'(state == Request || state == Waiting);
    logic [2:0] expected_live;
    always_ff @(posedge clk) begin
        if (rst) expected_live <= '0;
        else begin
            assert (live == expected_live && live <= 3)
                else $fatal(1, "stream owner count actual=%0d expected=%0d", live, expected_live);
            if (redirect || snoop) expected_live <= 3'(fast_fire && ex_flush) + 3'(retain_branch);
            else if (miss) expected_live <= live - 3'(if_valid);
            else expected_live <= live + 3'(fire) - 3'(id_issue);
        end
    end
    // A direct translated request may overlap an older ID stall. The older
    // evaluated word occupies spill, so the raw slot is free for the reply.
    no_double_hit: assert property (@(posedge clk) disable iff (rst)
        raw_valid && !resolved |-> hit != 2'b11);
    stable_stalled_id: assert property (@(posedge clk)
        disable iff (rst || ex_flush || cm_flush || snoop)
        id_valid && !id_issue |=> id_valid &&
        $stable({id_pc, id_word, id_fault, id_page_fault, id_pred_taken, id_pred_target}));
    slow_response_owned: assert property (@(posedge clk) disable iff (rst)
        slow_valid |-> state == Waiting || state == Draining);
    precise_slow_owner: assert property (@(posedge clk) disable iff (rst)
        state == Waiting |-> !if_valid);
`endif
endmodule
`endif

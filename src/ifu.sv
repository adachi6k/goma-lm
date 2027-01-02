`include "LMtop_pkg.sv"
// Instruction Fetch Unit
// Contains: IA stage (fetch PC), IF stage (flush-pending tracking),
//           and instruction buffer (lmskid/skidbuf).
//
// Instruction request/response protocol (multiple outstanding, in-order return):
//   Request:  ireq && iready  → request accepted by the bus adapter
//   Response: irvalid=1       → irdata valid (responses return in request order)
//   iaddr may change on a redirect even while ireq=1 and iready=0.  The
//   external OBI boundary adapter is responsible for holding the externally
//   visible A-channel stable until granted.
module ifu
    #(parameter logic [31:0] RESET_VECTOR = 32'h80000000,
      parameter bit          ENABLE_BTB   = 1,
      parameter int unsigned BTB_ENTRIES  = 16,
      parameter int unsigned BTB_TAG_W    = 0,
      parameter int unsigned RAS_RET_SIG_W = 12,
      parameter bit          ENABLE_PRECISE_MEMORY = 0,
      parameter bit          ENABLE_SV32 = 0,
      parameter bit          STREAM = 0,
      parameter bit          EARLY_BTB_UPDATE_INDEX = 0,
      parameter bit          IMMEDIATE_EX_REDIRECT = 1,
      parameter bit          ALLOW_ZERO_LATENCY_IF_RESPONSE = 1,
      parameter bit          ENABLE_RAS = 1,
      parameter bit          LOCAL_RAM_1CYCLE = 0)
    (
`ifdef LM_VIPT_FETCH_STREAM
     input  logic stream_replay,
     input  logic [31:0] stream_replay_pc,
     output logic stream_taken,
     output logic [31:0] stream_target,
`endif
     // Instruction request channel
     output logic [31:0] iaddr,    // instruction fetch byte address
     output logic        ireq,     // instruction request valid
     input  logic        iready,   // request accepted (ireq && iready)
     // Capacity before redirect cancellation, used only to select next PC.
     // Must equal iready when no CM/EX/ID redirect is active. No request,
     // generation, credit or response owner may use this speculative hint.
     input  logic        iready_pc,

     // Instruction response channel
     input  logic [31:0] irdata,   // fetched instruction data
     input  logic        irvalid,  // instruction response valid
     input  logic        irerror,  // access fault for the same response owner
     input  logic        irpage_fault,

     // Branch / pipeline-flush control
     input  logic        ex_brflush,
     input  logic [31:0] ex_brtgtpc,
     input  logic        cm_flushpipe,
     input  logic [31:0] cm_flushedpc,

     // Static branch prediction redirect (ID stage)
     input  logic        id_brpred,    // backward branch predicted taken
     input  logic [31:0] id_brpredtgt,  // predicted branch target PC

     // ID stage interface
     input  logic        id_rdy,    // ID stage can accept this instruction
     output logic [31:0] id_icode,  // instruction to ID stage
     output logic        id_vld,    // instruction valid to ID stage
     output logic [31:0] id_instpc, // instruction PC to ID stage
     output logic        id_ifault, // access fault; same valid/hold/flush as PC
     output logic        id_ipage_fault,
     output logic        id_btb_pred_taken,
     output logic [31:0] id_btb_pred_target,

     // BTB update from resolved EX-stage conditional branches and JAL
     input  logic        ex_btb_upd_valid,
     input  logic [31:0] ex_btb_upd_pc,
     input  logic [31:0] id_btb_prefetch_update_pc,
     input  logic        id_btb_prefetch_update_enable,
     input  logic        ex_btb_upd_taken,
     input  logic [31:0] ex_btb_upd_target,
     input  logic        ex_btb_upd_tgtvld,

     // RAS update from exact calls/returns completed in EX
     input  logic        ex_ras_call_valid,
     input  logic        ex_ras_ret_valid,
     input  logic [31:0] ex_ras_upd_pc,

     input  logic        clk,
     input  logic        rst
     );

    logic [31:0]         nn_rstvec = RESET_VECTOR;

    // IA control
    logic [31:0]         ia_fetchpc;
    logic [31:0]         ia_fetchpc_in;
    logic                ia_btb_lookup_taken;
    logic [31:0]         ia_btb_lookup_target;
    logic                ia_btb_pred_taken;
    logic [31:0]         ia_btb_pred_target;
    logic                ia_ras_pred_taken;
    logic [31:0]         ia_ras_pred_target;
    logic                ia_fetch_pred_taken;
    logic [31:0]         ia_fetch_pred_target;
    logic                ireq_accepted;
    logic                ex_redirect_accepted;
    logic                nn_cm_redirect_pending;
    logic [31:0]         nn_cm_redirect_pc;

    // CM cancellation still resets queues/generation on its original edge.
    // Only the new fetch target is staged, cutting CSR/IRQ -> PC -> BTB RAM.
    // Hold requests until the saved target reaches ia_fetchpc. A second CM
    // event replaces the saved target without fetching an intermediate PC.
    if (ENABLE_SV32) begin : gen_cm_redirect_register
        always_ff @(posedge clk) begin
            if (rst) nn_cm_redirect_pending <= 1'b0;
            else nn_cm_redirect_pending <= cm_flushpipe;
            if (cm_flushpipe) nn_cm_redirect_pc <= cm_flushedpc;
        end
    end else begin : gen_direct_cm_redirect
        assign nn_cm_redirect_pending = 1'b0;
        assign nn_cm_redirect_pc = '0;
    end

    wire ia_accepted = ireq & iready;
    // In stream mode the IF/ID slots own request identity and completion.
    assign ireq_accepted = !STREAM && ia_accepted;
`ifdef LM_VIPT_FETCH_STREAM
    assign stream_taken = ia_fetch_pred_taken;
    assign stream_target = ia_fetch_pred_target;
`endif
    assign ex_redirect_accepted = IMMEDIATE_EX_REDIRECT & ex_brflush &
                                  ireq_accepted;

    btb #(
        .ENABLE_BTB  (ENABLE_BTB),
        .SYNC_TARGET_RAM (ENABLE_SV32),
        .SYNC_TAG_RAM (ENABLE_SV32),
        .EARLY_UPDATE_INDEX (EARLY_BTB_UPDATE_INDEX),
        .BTB_ENTRIES (BTB_ENTRIES),
        .BTB_TAG_W   (BTB_TAG_W)
    ) u_btb (
        .ia_btb_req_valid   (ENABLE_SV32 ? 1'b1 : ireq_accepted),
        .ia_btb_req_pc      (ia_fetchpc),
        .ia_btb_prefetch_pc (ia_fetchpc_in),
        .ia_btb_pred_taken  (ia_btb_lookup_taken),
        .ia_btb_pred_target (ia_btb_lookup_target),
        .ex_btb_upd_valid  (ex_btb_upd_valid),
        .ex_btb_upd_pc     (ex_btb_upd_pc),
        .id_btb_prefetch_update_pc (id_btb_prefetch_update_pc),
        .id_btb_prefetch_update_enable (id_btb_prefetch_update_enable),
        .ex_btb_upd_taken  (ex_btb_upd_taken),
        .ex_btb_upd_target (ex_btb_upd_target),
        .ex_btb_upd_tgtvld (ex_btb_upd_tgtvld),
        .clk               (clk),
        .rst               (rst)
    );

    // Four-entry return-address stack.  A separate four-entry signature table
    // identifies PCs that have completed as the exact RET encoding
    // `jalr x0, 0(x1)`.  This keeps IA prediction independent of the BTB;
    // signature aliases are recovered as ordinary mispredictions in EX.
    localparam int unsigned RAS_DEPTH = 4;
    localparam int unsigned RAS_COUNT_W = $clog2(RAS_DEPTH + 1);
    logic [RAS_DEPTH-1:0][31:0] ras_stack;
    logic [RAS_COUNT_W-1:0] ras_count;
    logic [$clog2(RAS_DEPTH)-1:0] ras_sp;
    logic [RAS_DEPTH-1:0][RAS_RET_SIG_W-1:0] ras_ret_sig;
    logic [RAS_DEPTH-1:0] ras_ret_valid;
    logic [$clog2(RAS_DEPTH)-1:0] ras_ret_replace;
    logic [$clog2(RAS_DEPTH)-1:0] ras_top_index;
    logic [RAS_RET_SIG_W-1:0] ras_lookup_sig;
    logic [RAS_RET_SIG_W-1:0] ras_update_sig;
    logic ras_ret_hit;
    logic ras_update_hit;
    integer ras_lookup_i;

    // Fold the word-aligned PC into a compact RET-site signature.  EX verifies
    // resolved control-flow targets and redirects aliased non-control
    // instructions to their fall-through PC.
    function automatic logic [RAS_RET_SIG_W-1:0] ras_pc_signature(
        input logic [31:0] pc
    );
        integer sig_bit;
        begin
            ras_pc_signature = '0;
            for (sig_bit = 2; sig_bit < 32; sig_bit = sig_bit + 1)
                ras_pc_signature[(sig_bit - 2) % RAS_RET_SIG_W] ^=
                    pc[sig_bit];
        end
    endfunction

    generate
        if (RAS_RET_SIG_W == 12) begin : gen_ras_sig_12
            // Keep the timing-critical default form explicit for Gowin EDA.
            assign ras_lookup_sig = ia_fetchpc[13:2] ^ ia_fetchpc[25:14] ^
                                    {6'd0, ia_fetchpc[31:26]};
            assign ras_update_sig = ex_ras_upd_pc[13:2] ^
                                    ex_ras_upd_pc[25:14] ^
                                    {6'd0, ex_ras_upd_pc[31:26]};
        end else begin : gen_ras_sig_generic
            assign ras_lookup_sig = ras_pc_signature(ia_fetchpc);
            assign ras_update_sig = ras_pc_signature(ex_ras_upd_pc);
        end
    endgenerate
    always_comb begin
        ras_ret_hit = 1'b0;
        ras_update_hit = 1'b0;
        for (ras_lookup_i = 0; ras_lookup_i < RAS_DEPTH; ras_lookup_i = ras_lookup_i + 1) begin
            ras_ret_hit |= ras_ret_valid[ras_lookup_i] &
                           (ras_ret_sig[ras_lookup_i] == ras_lookup_sig);
            ras_update_hit |= ras_ret_valid[ras_lookup_i] &
                              (ras_ret_sig[ras_lookup_i] == ras_update_sig);
        end
    end
    assign ras_top_index = ras_sp - $clog2(RAS_DEPTH)'(1);
    // The BTB lookup depends only on the registered PC/table state.
    // Preserve accepted-request metadata here, but let PC selection use
    // the lookup result before the late translation acceptance verdict.
    assign ia_btb_pred_taken = ia_btb_lookup_taken && (!ENABLE_SV32 || ia_accepted);
    assign ia_btb_pred_target = (!ENABLE_SV32 || ia_accepted) ? ia_btb_lookup_target : 32'b0;

    assign ia_ras_pred_taken = ENABLE_RAS & ia_accepted & (ras_count != '0) & ras_ret_hit;
    assign ia_ras_pred_target = (ras_count != '0) ?
                                ras_stack[ras_top_index] : 32'd0;
    // Select the IA predictor once, before request metadata is queued.  The
    // existing 33-bit prediction payload is shared by RAS and BTB so widening
    // the fetch skids does not increase their write-enable/CE fanout.
    assign ia_fetch_pred_taken = ia_ras_pred_taken | ia_btb_pred_taken;
    assign ia_fetch_pred_target = ia_ras_pred_taken ? ia_ras_pred_target :
                                  ia_btb_pred_target;

    always_ff @(posedge clk) begin
        if (rst || !ENABLE_RAS) begin
            ras_stack <= '0;
            ras_count <= '0;
            ras_sp <= '0;
            ras_ret_sig <= '0;
            ras_ret_valid <= '0;
            ras_ret_replace <= '0;
        end else begin
            if (ex_ras_call_valid) begin
                ras_stack[ras_sp] <= ex_ras_upd_pc + 32'd4;
                ras_sp <= ras_sp + 1'b1;
                if (ras_count < RAS_COUNT_W'(RAS_DEPTH))
                    ras_count <= ras_count + RAS_COUNT_W'(1);
            end else if (ex_ras_ret_valid) begin
                if (ras_count != '0) begin
                    ras_count <= ras_count - RAS_COUNT_W'(1);
                    ras_sp <= ras_sp - 1'b1;
                end
                if (!ras_update_hit) begin
                    ras_ret_sig[ras_ret_replace] <= ras_update_sig;
                    ras_ret_valid[ras_ret_replace] <= 1'b1;
                    ras_ret_replace <= ras_ret_replace + 1'b1;
                end
            end
        end
    end

    // Fetch is gated by credit-based flow control:
    //   if_pending_cnt tracks instructions in-flight (outstanding) plus
    //   instructions buffered in the lmskid.  It must stay ≤ SKID_DEPTH
    //   to prevent silent data loss when outstanding responses arrive while
    //   the buffer is full.
    //
    //   Increment on ireq & iready  (instruction enters in-flight pool).
    //   Decrement on id_rdy & id_vld (instruction accepted by the ID stage).
    //   Reset on flush (buffer cleared + stale responses filtered by generation).
    //
    // The bus adapter asserts iready when the AR channel has capacity,
    // allowing multiple outstanding instruction fetches (in-order return).
    logic                if_icwrrdy;
    // Sv32's fetch service admits one translation/physical owner at a time.
    // Two buffered instructions cover its handoff without retaining the
    // wider four-entry queue used by the multiple-outstanding legacy path.
    // The same credit bound controls both admission and the payload skid.
    localparam int unsigned SKID_DEPTH = ENABLE_SV32 ? 2 : 4;

    // Multiple-outstanding tracking: counter of accepted requests awaiting
    // a response.  Used by if_discard_cnt to track how many stale responses
    // remain after a pipeline flush.
    // Sv32 has one response owner and at most two in-flight/buffered credits.
    // Two bits represent both bounds, including an extra illegal owner for
    // the assertions below, without a four-bit late-response carry chain.
    // Keep the legacy multiple-outstanding capacity unchanged.
    localparam int unsigned OUTSTANDING_W = LOCAL_RAM_1CYCLE ? 3 : (ENABLE_SV32 ? 2 : 4);
    localparam int unsigned IF_META_DEPTH = 1 << OUTSTANDING_W;
    localparam logic [OUTSTANDING_W-1:0] OUTSTANDING_MAX = '1;
    logic [OUTSTANDING_W-1:0] if_outstanding_cnt;

    always_ff @(posedge clk) begin
        if (rst)
            if_outstanding_cnt <= '0;
        else
            if_outstanding_cnt <= if_outstanding_cnt
                                 + (ireq_accepted ? OUTSTANDING_W'(1) : OUTSTANDING_W'(0))
                                 - (irvalid         ? OUTSTANDING_W'(1) : OUTSTANDING_W'(0));
    end

    // Credit-based flow control: total in-flight + buffered instructions.
    logic [OUTSTANDING_W-1:0] if_pending_cnt;
    logic if_redirect_rsp_vld;

    always_ff @(posedge clk) begin
        if (rst | cm_flushpipe)
            if_pending_cnt <= '0;
        else if (ex_brflush)
            if_pending_cnt <= (IMMEDIATE_EX_REDIRECT && ireq_accepted) ?
                              OUTSTANDING_W'(1) : '0;
        else if (id_brpred)
            if_pending_cnt <= '0;
        else
            if_pending_cnt <= if_pending_cnt
                             + (ireq_accepted ? OUTSTANDING_W'(1) : OUTSTANDING_W'(0))
                             - ((id_rdy & id_vld) ? OUTSTANDING_W'(1) : OUTSTANDING_W'(0));
    end

    // ex_brflush and id_brpred are excluded from ireq to avoid adding them to
    // the request-valid timing path.  When enabled, an EX redirect instead
    // selects the resolved target directly on iaddr; the registered PC moves
    // to target+4 only when that request is accepted.
    //   id_brpred  (depends on ID issue, which carries long EX-stage chains,
    //              including bitmanip results via EX forwarding) → ireq → ...
    // id_brpred still emits one old-PC request on its redirect cycle; its
    // response is rejected by the generation freshness check.
    // CM suppresses requests on both its cancellation edge and the following
    // target-install edge in the Sv32 profile.
    //
    // OBI protocol compliance (external boundary): iaddr can change on the
    // cycle after a redirect when gnt=0.  The external OBI adapter in
    // LM_obi_wrapper buffers the request and holds the externally visible
    // req/payload stable until granted.  Internal OBI (ifu → xbar) does not
    // require stability.
    assign ireq = (STREAM || ((if_pending_cnt < OUTSTANDING_W'(SKID_DEPTH)) &&
                  (if_outstanding_cnt != OUTSTANDING_MAX))) &
                  ~cm_flushpipe & ~nn_cm_redirect_pending & ~if_redirect_rsp_vld;

    if (ENABLE_SV32) begin : gen_parallel_pc
        wire nn_ras_lookup_taken = ENABLE_RAS && (ras_count != '0) && ras_ret_hit;
        wire nn_lookup_taken = nn_ras_lookup_taken || ia_btb_lookup_taken;
        wire [31:0] nn_lookup_target = nn_ras_lookup_taken ?
            ia_ras_pred_target : ia_btb_lookup_target;
        // A redirect overrides normal advance. Use capacity before redirect
        // cancellation only here, cutting EX/ID -> cancel -> ready -> PC.
        // All accepted-request metadata still uses the actual handshake.
        (* syn_keep = 1 *) wire [31:0] nn_accepted_pc = nn_lookup_taken ?
            nn_lookup_target : ia_fetchpc + 32'd4;
        (* syn_keep = 1 *) wire [31:0] nn_fetch_pc = id_brpred ? id_brpredtgt :
            (ireq && iready_pc) ? nn_accepted_pc : ia_fetchpc;
        wire [31:0] nn_ex_pc = IMMEDIATE_EX_REDIRECT && ia_accepted ? ex_brtgtpc + 32'd4 : ex_brtgtpc;
        assign ia_fetchpc_in = rst ? nn_rstvec :
            nn_cm_redirect_pending ? nn_cm_redirect_pc :
            cm_flushpipe ? ia_fetchpc : ex_brflush ? nn_ex_pc :
`ifdef LM_VIPT_FETCH_STREAM
            STREAM && stream_replay && !id_brpred ? stream_replay_pc :
`endif
            nn_fetch_pc;
    end else begin : gen_priority_pc
        assign ia_fetchpc_in = rst                         ? nn_rstvec           :
                               cm_flushpipe                ? cm_flushedpc        :
                               ex_brflush                  ? (ex_redirect_accepted ?
                                                            ex_brtgtpc + 32'd4 : ex_brtgtpc) :
                               id_brpred                   ? id_brpredtgt        :
                               ia_fetch_pred_taken         ? ia_fetch_pred_target :
                               ireq_accepted               ? ia_fetchpc + 4      : ia_fetchpc ;
    end

`ifndef SYNTHESIS
    pc_capacity_only_without_redirect: assert property (@(posedge clk) disable iff (rst)
        ENABLE_SV32 && !cm_flushpipe && !ex_brflush && !id_brpred |->
        iready_pc == iready);
`endif

    lmdff #(.WIDTH(32)) reg_ia_fetchpc (.dout(ia_fetchpc), .din(ia_fetchpc_in), .clk(clk));

    assign iaddr = (IMMEDIATE_EX_REDIRECT && ex_brflush) ? ex_brtgtpc : ia_fetchpc;

    logic [31:0]         if_icode;
    logic                if_icvld;

    // When a pipeline flush fires while fetch requests are outstanding,
    // the stale instructions return after the flush signal deasserts.
    // Generation tags below filter these responses; the discard counter
    // tracks their return for accounting.  On any flush, ALL outstanding
    // responses are counted — including leftovers from a prior flush —
    // because if_outstanding_cnt covers both stale and fresh requests.
    logic                if_flush;
    logic [OUTSTANDING_W-1:0] if_discard_cnt;
    assign if_flush = ex_brflush | cm_flushpipe | id_brpred;

    // Number of outstanding responses to discard on the flush cycle.
    // id_brpred, and the legacy EX behavior when immediate redirect is
    // disabled, may accept one old-PC request on the flush cycle.  An
    // immediate EX request is the first fresh request and must not be counted.
    logic [OUTSTANDING_W-1:0] if_flush_discard_base;
    logic if_flush_old_req_accepted;
    assign if_flush_old_req_accepted = ireq_accepted &
                                       ((id_brpred & ~ex_brflush) |
                                        (ex_brflush & ~IMMEDIATE_EX_REDIRECT));
    assign if_flush_discard_base = if_outstanding_cnt +
                                   (if_flush_old_req_accepted ?
                                    OUTSTANDING_W'(1) : OUTSTANDING_W'(0));

    always_ff @(posedge clk) begin
        if (rst) begin
            if_discard_cnt <= '0;
        end else if (if_flush) begin
            // On flush, account for all outstanding stale responses.
            // If irvalid arrives this cycle, the IF/ID skid reset drops it, so
            // count it as returned inline.
            if (if_flush_discard_base > (irvalid ? OUTSTANDING_W'(1) : OUTSTANDING_W'(0)))
                if_discard_cnt <= if_flush_discard_base
                                 - (irvalid ? OUTSTANDING_W'(1) : OUTSTANDING_W'(0));
            else
                if_discard_cnt <= '0;
        end else if (if_discard_cnt != '0 && irvalid) begin
            if_discard_cnt <= if_discard_cnt - OUTSTANDING_W'(1);
        end
    end

    // Response metadata carried from request acceptance to instruction return:
    // {request PC, selected IA prediction}.  RAS has priority over BTB, but
    // both predictors share this payload to keep the skid width unchanged.
    localparam int unsigned IF_PC_W = 32;
    localparam int unsigned IF_TARGET_W = 32;
    localparam int unsigned IF_INST_W = 32;
    localparam int unsigned IF_GENERATION_W = 4;

    typedef struct packed {
        logic [IF_GENERATION_W-1:0] generation;
        logic [IF_PC_W-1:0]     instpc;
        logic                   btb_pred_taken;
        logic [IF_TARGET_W-1:0] btb_pred_target;
    } if_meta_t;

    typedef struct packed {
        logic                 page_fault;
        logic                 fault;
        if_meta_t             meta;
        logic [IF_INST_W-1:0] icode;
    } if_id_t;

    localparam int unsigned IF_META_W = $bits(if_meta_t);
    // Preserve the legacy skid width/layout. Only the precise profile stores
    // the leading fault bit alongside the instruction and request metadata.
    localparam int unsigned IF_ID_W = $bits(if_id_t) - (ENABLE_PRECISE_MEMORY ? 0 : 1) -
                                      (ENABLE_SV32 ? 0 : 1);

    if_meta_t if_req_meta;
    if_meta_t if_rsp_meta;
    if_meta_t if_rsp_meta_sel;
    if_id_t               if_redirect_rsp;
    logic                 if_rsp_meta_vld;
    logic                 if_rsp_meta_wrrdy;
    logic                 if_fresh_response;
    logic                 if_zero_latency_fetch;
    logic                 if_meta_bypass;
    logic                 if_meta_available;
    logic                 if_redirect_zero_latency;
    logic                 if_response_fault;
    logic                 if_response_page_fault;
    logic [IF_GENERATION_W-1:0] if_generation;
    logic [IF_GENERATION_W-1:0] if_effective_generation;
    logic [IF_GENERATION_W-1:0] if_request_generation;

    // In precise mode a flush discards this edge's ordinary IF/ID write via
    // the skid's synchronous reset, irrespective of freshness. Comparing the
    // registered generation removes late EX/CM flush -> increment -> compare
    // from the skid occupancy path. Metadata and outstanding owners still
    // drain normally; only the reset-discarded combinational valid may differ.
    // The separate immediate zero-latency redirect hold is unchanged.
    assign if_effective_generation = ENABLE_PRECISE_MEMORY ? if_generation :
        if_generation + (if_flush ? IF_GENERATION_W'(1) : IF_GENERATION_W'(0));
    assign if_request_generation = if_generation +
                                   (ex_redirect_accepted ? IF_GENERATION_W'(1) :
                                                           IF_GENERATION_W'(0));
    assign if_req_meta.generation = if_request_generation;
    assign if_req_meta.instpc = iaddr;
    // The redirect target bypasses the IA predictor lookup, which is still
    // driven from the registered sequential PC.  Mark this one request as
    // unpredicted; subsequent requests use the predictor normally.
    assign if_req_meta.btb_pred_taken = ia_fetch_pred_taken &
                                        ~(IMMEDIATE_EX_REDIRECT & ex_brflush);
    assign if_req_meta.btb_pred_target = ia_fetch_pred_target;
    assign if_fresh_response = irvalid &
                               (!ENABLE_PRECISE_MEMORY || (if_discard_cnt == '0)) &
                               ((if_rsp_meta_vld &&
                                 (if_rsp_meta.generation == if_effective_generation)) |
                                (~if_rsp_meta_vld && if_zero_latency_fetch &&
                                 (if_req_meta.generation == if_effective_generation)));
    // With no older outstanding request, an in-order zero-latency response can
    // only belong to the request accepted in this same cycle.
    assign if_zero_latency_fetch = ALLOW_ZERO_LATENCY_IF_RESPONSE &
                                   ireq_accepted & (if_outstanding_cnt == '0);
    // Same-cycle response from a zero-latency fetch can use the just-accepted
    // request metadata instead of waiting for it to enter the metadata skid.
    assign if_meta_bypass = irvalid & ~if_rsp_meta_vld & if_zero_latency_fetch;
    assign if_meta_available = if_rsp_meta_vld | if_meta_bypass;
    assign if_redirect_zero_latency = ALLOW_ZERO_LATENCY_IF_RESPONSE &
                                      ex_redirect_accepted & irvalid &
                                      (if_outstanding_cnt == '0);
    assign if_rsp_meta_sel = if_redirect_rsp_vld ? if_redirect_rsp.meta :
                             (if_rsp_meta_vld ? if_rsp_meta : if_req_meta);
    assign if_response_fault = ENABLE_PRECISE_MEMORY &
                               (if_redirect_rsp_vld ? if_redirect_rsp.fault : irerror);
    assign if_response_page_fault = ENABLE_SV32 &
        (if_redirect_rsp_vld ? if_redirect_rsp.page_fault : irpage_fault);
    // Error payload is not an instruction: the explicit fault bit carries the
    // exception while this harmless value prevents speculative side effects.
    assign if_icode = if_response_fault ? 32'h0000_0013 :
                      (if_redirect_rsp_vld ? if_redirect_rsp.icode : irdata);
    assign if_icvld = if_redirect_rsp_vld |
                      (if_fresh_response & if_meta_available);

    // A combinational instruction memory may return the newly accepted
    // redirect target in the flush cycle itself.  The ordinary IF/ID skid is
    // reset on that edge, so retain this one known-fresh response and inject
    // it on the following cycle.  Block another request while occupied to
    // avoid presenting two responses to the single-write IF/ID skid.
    always_ff @(posedge clk) begin
        if (rst) begin
            if_redirect_rsp_vld <= 1'b0;
            if_redirect_rsp <= '0;
        end else if (if_redirect_zero_latency) begin
            if_redirect_rsp_vld <= 1'b1;
            if_redirect_rsp.meta <= if_req_meta;
            if_redirect_rsp.icode <= irdata;
            if_redirect_rsp.fault <= ENABLE_PRECISE_MEMORY & irerror;
            if_redirect_rsp.page_fault <= ENABLE_SV32 & irpage_fault;
        end else if (cm_flushpipe | id_brpred) begin
            if_redirect_rsp_vld <= 1'b0;
            if_redirect_rsp <= '0;
        end else if (if_redirect_rsp_vld & if_icwrrdy) begin
            if_redirect_rsp_vld <= 1'b0;
        end
    end
    always_ff @(posedge clk) begin
        if (rst)
            if_generation <= '0;
        else if (if_flush)
            if_generation <= if_generation + IF_GENERATION_W'(1);
    end

`ifndef SYNTHESIS
    cm_target_pending_blocks_request: assert property (@(posedge clk) disable iff (rst)
        nn_cm_redirect_pending |-> !ireq);
    cm_target_capture: assert property (@(posedge clk) disable iff (rst)
        ENABLE_SV32 && cm_flushpipe |=> nn_cm_redirect_pending &&
            nn_cm_redirect_pc == $past(cm_flushedpc));
    cm_target_install: assert property (@(posedge clk) disable iff (rst)
        nn_cm_redirect_pending |=> ia_fetchpc == $past(nn_cm_redirect_pc));
    // Keep request identity independently of the implementation skid storage.
    // Flush discards instructions, not outstanding bus transactions: retain
    // their metadata until the corresponding in-order response is drained.
    if_meta_t if_expected_responses[$];
    if_meta_t if_expected_response;
    logic [3:0] nn_identity_hits = 0;
    always @(posedge clk) begin
        if (rst) begin
            if_expected_responses.delete();
        end else begin
            if (irvalid && !if_meta_bypass) begin
                if (if_expected_responses.size() == 0)
                    $fatal(1, "IF response has no accepted request identity");
                if_expected_response = if_expected_responses.pop_front();
                if (!if_rsp_meta_vld || if_rsp_meta !== if_expected_response)
                    $fatal(1, "IF response identity/prediction metadata changed");
                nn_identity_hits[1] <= 1;
            end
            if (ireq_accepted && !if_meta_bypass) begin
                if_expected_responses.push_back(if_req_meta);
                nn_identity_hits[0] <= 1;
            end
            if (id_vld && !id_rdy) nn_identity_hits[2] <= 1;
            if (if_flush && if_expected_responses.size() != 0) nn_identity_hits[3] <= 1;
        end
    end
    final $display("IF_IDENTITY_HITS mask=%h", nn_identity_hits);
    property p_instruction_request_word_aligned;
        @(posedge clk) disable iff (rst) ireq |-> (iaddr[1:0] == 2'b00);
    endproperty
    assert property (p_instruction_request_word_aligned);

    property p_immediate_redirect_uses_resolved_target;
        @(posedge clk) disable iff (rst)
        IMMEDIATE_EX_REDIRECT && ex_brflush && ireq_accepted |->
            (iaddr == ex_brtgtpc);
    endproperty
    assert property (p_immediate_redirect_uses_resolved_target);

    property p_accepted_redirect_advances_sequential_pc;
        @(posedge clk) disable iff (rst)
        ex_redirect_accepted |=> ia_fetchpc == ($past(ex_brtgtpc) + 32'd4);
    endproperty
    assert property (p_accepted_redirect_advances_sequential_pc);

    property p_zero_latency_redirect_is_held_across_flush;
        @(posedge clk) disable iff (rst)
        if_redirect_zero_latency |=> if_redirect_rsp_vld;
    endproperty
    assert property (p_zero_latency_redirect_is_held_across_flush);

    always_ff @(posedge clk) begin
        if (!rst && (ENABLE_PRECISE_MEMORY || !ALLOW_ZERO_LATENCY_IF_RESPONSE) && irvalid)
            assert (if_outstanding_cnt != '0)
                else $fatal(1, "IF response must follow acceptance by at least one cycle");
        if (!rst && irvalid && !if_rsp_meta_vld && !if_zero_latency_fetch)
            $error("IFU response arrived without matching request metadata: response_pc_unavailable, irdata=%h, if_rsp_meta_vld=%0b, if_meta_bypass=%0b",
                   irdata, if_rsp_meta_vld, if_meta_bypass);
        if (!rst && ireq_accepted && !if_meta_bypass && !if_rsp_meta_wrrdy)
            $error("IFU request metadata skid overflow: PC=%h", iaddr);
    end
`endif

    if_meta_t if_skid_meta;
    logic if_skid_meta_vld, if_skid_meta_wrrdy;
    // Keep the legacy instance and its hierarchy. The Sv32 adapter has one
    // accepted owner through physical response, including cancelled owners;
    // it cannot use this multiple-outstanding FIFO.
    lmskid #(.WIDTH(IF_META_W), .DEPTH(IF_META_DEPTH)) sbuf_if_meta (
        .dout  (if_skid_meta),
        .rdrdy (if_skid_meta_vld),
        .rdvld (irvalid & if_skid_meta_vld),
        .din   (if_req_meta),
        .wrvld (!LOCAL_RAM_1CYCLE & !ENABLE_SV32 & ireq_accepted & ~if_meta_bypass),
        .wrrdy (if_skid_meta_wrrdy),
        .rst   (rst),
        .clk   (clk)
    );
    if (LOCAL_RAM_1CYCLE) begin : gen_local_fetch_meta
        always_ff @(posedge clk) begin
            if_rsp_meta_vld <= !rst && ireq_accepted;
            if (ireq_accepted) if_rsp_meta <= if_req_meta;
        end
        assign if_rsp_meta_wrrdy = 1'b1;
    end else if (ENABLE_SV32) begin : gen_single_fetch_meta
        // Flush must not clear this identity: the stale response still needs
        // its original PC/prediction/generation when IFU drains it.
        always_ff @(posedge clk) begin
            if (rst) if_rsp_meta_vld <= 1'b0;
            else if (ireq_accepted && !if_meta_bypass) begin
                if_rsp_meta <= if_req_meta;
                if_rsp_meta_vld <= 1'b1;
            end else if (irvalid) if_rsp_meta_vld <= 1'b0;
        end
        assign if_rsp_meta_wrrdy = !if_rsp_meta_vld;
`ifndef SYNTHESIS
        single_fetch_identity: assert property (@(posedge clk) disable iff (rst)
            if_outstanding_cnt <= 1 && if_rsp_meta_vld == (if_outstanding_cnt != 0));
        single_fetch_admission: assert property (@(posedge clk) disable iff (rst)
            ireq_accepted |-> !if_rsp_meta_vld && !irvalid);
        single_fetch_credit_bound: assert property (@(posedge clk) disable iff (rst)
            if_pending_cnt <= OUTSTANDING_W'(SKID_DEPTH) && if_discard_cnt <= 1);
`endif
    end else begin : gen_queued_fetch_meta
        assign if_rsp_meta = if_skid_meta;
        assign if_rsp_meta_vld = if_skid_meta_vld;
        assign if_rsp_meta_wrrdy = if_skid_meta_wrrdy;
    end

    // Instruction-buffer payload: fetched instruction plus its request metadata.
    if_id_t if_id_data;
    // Keep the legacy physical skid-output name and width for synthesis.
    // The typed view adds only a constant zero fault bit in the legacy profile.
    logic [IF_ID_W-1:0] id_data;
    if_id_t id_fields;

    assign if_id_data.fault = if_response_fault;
    assign if_id_data.page_fault = if_response_page_fault;
    assign if_id_data.meta = if_rsp_meta_sel;
    assign if_id_data.icode = if_icode;
    assign id_fields = if_id_t'(id_data);
    assign id_instpc = id_fields.meta.instpc;
    assign id_btb_pred_taken = id_fields.meta.btb_pred_taken & ~id_ifault;
    assign id_btb_pred_target = id_fields.meta.btb_pred_target;
    assign id_icode = id_fields.icode;
    assign id_ifault = ENABLE_PRECISE_MEMORY & id_fields.fault;
    assign id_ipage_fault = ENABLE_SV32 & id_fields.page_fault;

`ifndef SYNTHESIS
    // A flush sampled on this edge clears the ID skid, even if the flush
    // drops in NBA before disable iff is evaluated. Do not start a hold
    // for that discarded entry. Still cancel pending holds on a flush.
    id_payload_hold: assert property (@(posedge clk)
        disable iff (rst || if_flush)
        !rst && !if_flush && id_vld && !id_rdy |=> id_vld && $stable(id_data));
`endif

    lmskid #(.WIDTH(IF_ID_W), .DEPTH(SKID_DEPTH), .GATE_WRITES_ON_RESET(1'b0),
             .PREWRITE_BUFFER(1'b1)) sbuf_id_icode (.dout(id_data), .din(if_id_data[IF_ID_W-1:0]),
                                        .wrvld(if_icvld), .wrrdy(if_icwrrdy),
                                        .rdvld(id_rdy), .rdrdy(id_vld),
                                        .rst(rst | ex_brflush | cm_flushpipe | id_brpred),
                                        .clk(clk));

endmodule // ifu

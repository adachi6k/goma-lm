// Cancellable LSU store buffer.
//
// Stores are pushed speculatively from EX, marked committed in CM order, issued
// to the external data bus only after commit, and retired on the write response.
// Uncommitted entries are cancelled on pipeline flush.  A per-slot phase tag
// prevents stale issue FIFO tokens from matching a later store in a reused slot.
module storebuf
    #(parameter int unsigned DEPTH = 4,
      // PHASE_W encodes 2**PHASE_W phase values.  The default gives four
      // phase values (current + three stale generations); integrations should
      // set PHASE_W to at least $clog2(max_stale_tokens + 1).
      parameter int unsigned PHASE_W = 2,
      // Use only registered occupancy for EX admission. A full buffer then
      // exposes a retiring slot on the following cycle, removing the external
      // response -> EX ready path. The default retains same-cycle reuse.
      parameter bit REGISTERED_READY = 0,
      localparam int unsigned CLAMPED_DEPTH = (DEPTH < 1) ? 1 : DEPTH,
      localparam int unsigned CLAMPED_PHASE_W = (PHASE_W < 1) ? 1 : PHASE_W,
      localparam int unsigned PTR_W = $clog2((CLAMPED_DEPTH < 2) ? 2 : CLAMPED_DEPTH),
      localparam int unsigned CNT_W = $clog2(CLAMPED_DEPTH + 1))
    (
     input  logic             ex_push,
     input  logic [31:0]      ex_push_addr,
     input  logic [31:0]      ex_push_data,
     input  logic [3:0]       ex_push_strb,
     input  logic             ex_push_forwardable,
     output logic [PTR_W-1:0] ex_push_slot,
     output logic [CLAMPED_PHASE_W-1:0] ex_push_phase,
     output logic             ex_has_room,
     output logic             nn_stores_pending,

     input  logic             cm_commit,

     input  logic             mm_issue,
     input  logic [PTR_W-1:0] mm_issue_slot,
     input  logic [CLAMPED_PHASE_W-1:0] mm_issue_phase,
     output logic             mm_issue_valid,
     output logic             mm_issue_committed,
     output logic [31:0]      mm_issue_data,
     output logic             mm_issue_forwardable,

     input  logic             wb_retire,
     input  logic [PTR_W-1:0] wb_retire_slot,
     input  logic [CLAMPED_PHASE_W-1:0] wb_retire_phase,
     output logic             wb_retire_valid,

     input  logic             cm_flush,

     input  logic [31:0]      mm_forward_addr,
     input  logic [3:0]       mm_forward_strb,
     input  logic             mm_forward_allow,
     output logic             mm_forward_hit,
     output logic [31:0]      mm_forward_data,

     input  logic             clk,
     input  logic             rst
     );

    // CLAMPED_* widths keep declarations legal for invalid parameters, avoiding
    // synthesis/elaboration errors before these generate-time fatals report the
    // invalid configuration.
    generate
        if (DEPTH < 1) begin : gen_depth_chk
            initial $fatal(1, "storebuf: DEPTH must be at least 1");
        end
        if (PHASE_W < 1) begin : gen_phase_chk
            initial $fatal(1, "storebuf: PHASE_W must be at least 1");
        end
    endgenerate

    // Use packed multidimensional arrays so Gowin EDA keeps slot selection
    // aligned across all fields (parallel unpacked arrays mis-synthesize
    // dynamic slot writes on Gowin).
    logic [CLAMPED_DEPTH-1:0]                       store_valid;
    logic [CLAMPED_DEPTH-1:0]                       store_committed;
    logic [CLAMPED_DEPTH-1:0]                       store_issued;
    logic [CLAMPED_DEPTH-1:0][CLAMPED_PHASE_W-1:0]  store_phase;
    logic [CLAMPED_DEPTH-1:0][31:0]                 store_addr;
    logic [CLAMPED_DEPTH-1:0][31:0]                 store_data;
    logic [CLAMPED_DEPTH-1:0][3:0]                  store_strb;
    logic [CLAMPED_DEPTH-1:0]                       store_forwardable;
    logic [PTR_W-1:0] store_wr_ptr;
    logic [PTR_W-1:0] store_commit_ptr;
    logic [CNT_W-1:0] store_count;

    logic             commit_ready;
    logic             commit_fire;
    logic             retire_slot_reused;
    logic             mm_phasematch;
    logic             wb_phasematch;
    logic [CNT_W-1:0] cancel_count;
    logic [PTR_W-1:0] last_ptr;
    logic [PTR_W-1:0] cm_flush_tail_ptr;

    function automatic logic [PTR_W-1:0] next_ptr(input logic [PTR_W-1:0] ptr);
        begin
            next_ptr = (ptr == last_ptr) ? '0 : ptr + 1;
        end
    endfunction

    assign ex_push_slot = store_wr_ptr;
    // The phase is a modulo allocation tag for the slot.  It is stable during
    // normal push operations and increments modulo 2**PHASE_W during flush.
    // PHASE_W must provide more values than the number of stale tokens that can
    // wait for the slot, so a tag cannot wrap back before those tokens drain.
    assign ex_push_phase = store_phase[store_wr_ptr];
    // The caller only asserts ex_push when ex_has_room is true. Registered
    // admission deliberately inserts one bubble when a full buffer retires;
    // simultaneous push+retire remains legal whenever it was not full.
    assign ex_has_room = (store_count < CNT_W'(CLAMPED_DEPTH)) ? 1'b1 :
                         (REGISTERED_READY ? 1'b0 : wb_retire);
    assign nn_stores_pending = (store_count != CNT_W'(0));
    assign mm_phasematch = store_phase[mm_issue_slot] == mm_issue_phase;
    assign wb_phasematch = store_phase[wb_retire_slot] == wb_retire_phase;
    assign mm_issue_valid = store_valid[mm_issue_slot] & mm_phasematch;
    assign mm_issue_committed = store_valid[mm_issue_slot] & mm_phasematch &
                                store_committed[mm_issue_slot];
    assign mm_issue_data = store_data[mm_issue_slot];
    assign mm_issue_forwardable = store_forwardable[mm_issue_slot];
    assign wb_retire_valid = store_valid[wb_retire_slot] & wb_phasematch;
    assign commit_ready = store_valid[store_commit_ptr] &
                          ~store_committed[store_commit_ptr];
    assign commit_fire = cm_commit & commit_ready;
    assign retire_slot_reused = ex_push & (wb_retire_slot == store_wr_ptr);
    assign last_ptr = PTR_W'(CLAMPED_DEPTH - 1);
    // A same-cycle commit+flush keeps that store, so the post-flush tail moves
    // past store_commit_ptr only when commit_fire is active.
    assign cm_flush_tail_ptr = commit_fire ? next_ptr(store_commit_ptr) :
                               store_commit_ptr;

    // Keep the late forwarding address out of a full-width carry chain.
    // This changes only combinational equality; slot lifetime, byte shape,
    // issue/commit ownership and the existing last-match priority stay intact.
    (* syn_keep = 1 *) logic [CLAMPED_DEPTH-1:0][7:0] mm_forward_equal4;
    for (genvar entry = 0; entry < CLAMPED_DEPTH; entry++) begin : gen_forward_match
        for (genvar part = 0; part < 8; part++) begin : gen_part
            assign mm_forward_equal4[entry][part] =
                store_addr[entry][part*4 +: 4] == mm_forward_addr[part*4 +: 4];
        end
    end

    always_comb begin
        mm_forward_hit = 1'b0;
        mm_forward_data = 32'b0;
        if (mm_forward_allow) begin
            for (int i = 0; i < CLAMPED_DEPTH; i++) begin
                // Stores are issued single-outstanding, so at most one issued
                // buffer entry can be a forwarding source.
                // MMIO entries are tagged non-forwardable at EX push time so
                // status reads always observe the peripheral, not buffered data.
                // Forward only for the same byte-lane shape.  Wider-store to
                // narrower-load forwarding is left to a later byte-select mux
                // refinement; other cases wait for the store response so the
                // subsequent external read observes memory contents.
                if (store_forwardable[i] &
                    store_valid[i] & store_issued[i] &
                    (&mm_forward_equal4[i]) &
                    (store_strb[i] == mm_forward_strb)) begin
                    mm_forward_hit = 1'b1;
                    mm_forward_data = store_data[i];
                end
            end
        end
    end

    always_comb begin
        cancel_count = '0;
        if (cm_flush) begin
            for (int i = 0; i < CLAMPED_DEPTH; i++) begin
                if (store_valid[i] & ~store_committed[i] &
                    ~(commit_fire & (PTR_W'(i) == store_commit_ptr))) begin
                    cancel_count = cancel_count + CNT_W'(1);
                end
            end
        end
    end

    always_ff @(posedge clk) begin
        if (rst) begin
            store_wr_ptr <= '0;
            store_commit_ptr <= '0;
            store_count <= '0;
            for (int i = 0; i < CLAMPED_DEPTH; i++) begin
                store_valid[i] <= 1'b0;
                store_committed[i] <= 1'b0;
                store_issued[i] <= 1'b0;
                store_forwardable[i] <= 1'b0;
                store_phase[i] <= '0;
            end
        end else begin
            if (ex_push) begin
                store_valid[store_wr_ptr] <= 1'b1;
                store_committed[store_wr_ptr] <= 1'b0;
                store_issued[store_wr_ptr] <= 1'b0;
                store_addr[store_wr_ptr] <= ex_push_addr;
                store_data[store_wr_ptr] <= ex_push_data;
                store_strb[store_wr_ptr] <= ex_push_strb;
                store_forwardable[store_wr_ptr] <= ex_push_forwardable;
                store_wr_ptr <= next_ptr(store_wr_ptr);
            end
            if (commit_fire) begin
                store_committed[store_commit_ptr] <= 1'b1;
            end
            if (mm_issue) begin
                store_issued[mm_issue_slot] <= 1'b1;
            end
            // If a retiring entry is reused by a same-cycle push, the push must
            // remain valid; otherwise the retire would clear the new store.
            if (wb_retire & ~retire_slot_reused) begin
                store_valid[wb_retire_slot] <= 1'b0;
                store_committed[wb_retire_slot] <= 1'b0;
                store_issued[wb_retire_slot] <= 1'b0;
                store_forwardable[wb_retire_slot] <= 1'b0;
            end
            if (cm_flush) begin
                for (int i = 0; i < CLAMPED_DEPTH; i++) begin
                    if (store_valid[i] & ~store_committed[i] &
                        ~(commit_fire & (PTR_W'(i) == store_commit_ptr))) begin
                        store_valid[i] <= 1'b0;
                        store_committed[i] <= 1'b0;
                        store_issued[i] <= 1'b0;
                        store_forwardable[i] <= 1'b0;
                        store_phase[i] <= store_phase[i] + CLAMPED_PHASE_W'(1);
                    end
                end
                // Committed entries before this pointer remain valid and drain
                // normally; canceled entries have their phase toggled so stale
                // issue FIFO tokens cannot match a later store reusing the slot.
                store_wr_ptr <= cm_flush_tail_ptr;
                store_commit_ptr <= cm_flush_tail_ptr;
            end else if (commit_fire) begin
                store_commit_ptr <= next_ptr(store_commit_ptr);
            end
            store_count <= store_count
                           + CNT_W'(ex_push)
                           - CNT_W'(wb_retire)
                           - cancel_count;
        end
    end

endmodule // storebuf

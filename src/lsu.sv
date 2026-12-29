// Load/Store Unit
//
// Data request/response protocol:
//   Request:  dreq && dready → request accepted
//     dwrite=0: read request
//     dwrite=1: write request
//   Response: drvalid=1 → read data valid / write complete
//   Loads may assert dreq directly from the EX-stage late path when no older
//   LSU issue FIFO entry is waiting.  Otherwise dreq is driven from the FIFO
//   head until accepted.
//
// Store completion:
//   Stores are captured in a small cancellable buffer when they leave EX.
//   Only stores that later commit at CM are allowed to issue to the external
//   data bus; uncommitted stores are discarded on a pipeline flush.
`include "lm_region_pkg.sv"
`include "LMtop_pkg.sv"
module lsu
    #(parameter int unsigned STOREBUF_DEPTH = 4,
      parameter bit ENABLE_PMA = 0,
      parameter logic [31:0] FORWARD_BASE = 32'h8000_0000,
      parameter logic [31:0] FORWARD_MASK = 32'hFFE0_0000,
      parameter logic [31:0] EX_DIRECT_EXCLUDE_BASE = 32'h0000_0000,
      parameter logic [31:0] EX_DIRECT_EXCLUDE_MASK = 32'h0000_0000,
      parameter logic [31:0] ROUTE_BASE = 32'h0000_0000,
      parameter logic [31:0] ROUTE_MASK = 32'h0000_0000,
      parameter lm_region_pkg::region_map_t REGIONS = lm_region_pkg::legacy_map(
          FORWARD_BASE, FORWARD_MASK, EX_DIRECT_EXCLUDE_BASE, EX_DIRECT_EXCLUDE_MASK,
          ROUTE_BASE, ROUTE_MASK, FORWARD_BASE, FORWARD_MASK, 1'b0, 32'b0, 32'b0,
          FORWARD_BASE, FORWARD_MASK),
      parameter bit REGISTERED_STORE_READY = 0,
      parameter bit PREDECODE_WB_QUERY = 0,
      parameter bit LOCAL_RAM_1CYCLE = 0,
      localparam int unsigned STOREBUF_PTR_W = $clog2((STOREBUF_DEPTH < 2) ? 2 :
                                                      STOREBUF_DEPTH))
    (
     // EX stage inputs
     input logic         ex_lsinstvld,  // load/store instruction valid
     input logic         ex_ldissuevld, // load valid before LSU-ready gating
     input logic [31:0]  ex_lsaddr,     // load/store address
     input logic         ex_ldinst,     // load instruction flag
     input logic [4:0]   ex_lddst,      // load destination register index
     input logic         ex_stinst,     // store instruction flag
     input logic [31:0]  ex_stdata,     // store data
     input logic [2:0]   ex_funct3,     // funct3 field (size/sign)
     input logic         cm_store_commit, // CM-stage store commit
     input logic         cm_flushpipe,  // cancel uncommitted stores

     // Data request channel (to bus adapter).
     // Loads can be driven from the EX-stage late path; stores and queued
     // loads are driven from MEM-stage registered values.
     output logic [31:0] mem_addr,      // data access byte address (MEM stage)
     output lm_region_pkg::request_attr_t mm_region,
     output logic [3:0]  mem_strb,      // byte lane strobe (MEM stage)
     output logic [31:0] mem_wdata,     // write data (byte-shifted, MEM stage)
     output logic        mem_write,     // 1=write, 0=read (MEM stage)
     output logic        mem_dreq,      // data request valid (MEM stage)
     input  logic        mem_dready,    // data request accepted (dreq && dready)

     // Data response channel (from bus adapter)
     input  logic [31:0] mem_rdata,     // read data (valid when drvalid=1)
     input  logic        mem_drvalid,   // data response valid

     // MM stage outputs (to scoreboard/writeback)
     output logic        mm_lsinstvld,  // load outstanding in MM stage
     output logic        mm_stinstvld,  // store outstanding in MM stage
     output logic        mm_lddone,     // load completed
     output logic [4:0]  mm_lddst,      // load destination register index
     output logic [31:0] mm_lddata,     // load data (sign-extended/masked)
     output logic        mm_st_resp_pending, // store drvalid still in flight
     output logic        nn_stores_pending, // accepted stores not yet bus-complete
     output logic        nn_loads_pending, // queued loads or responses still in flight
     output logic        ex_lsready,    // LSU can accept the EX-stage LD/ST
     output logic [31:0] mm_ldbusy,     // one bit per pending load destination
     input  logic [4:0]  wb_query_rd,   // WB destination; independent of WB enable
     input  logic [3:0]  wb_query_rd_lo,
     input  logic [7:0]  wb_query_rd_hi,
     output logic        wb_query_load_busy, // pending load owns this nonzero rd

     // Misaligned address exceptions
     output logic        ex_lsma,       // misaligned address (load or store)
     output logic        ex_lsma_store, // 1=misaligned store, 0=misaligned load

     input logic         clk,
     input logic         rst
     );

    // Direct issue, queuing and forwarding can all change the load's
    // completion slot, even if the external RAM always replies in one cycle.
    if (LOCAL_RAM_1CYCLE) begin : gen_invalid_local_ram
        $fatal(1, "LOCAL_RAM_1CYCLE requires lsu_area.sv");
        // Some simulators downgrade elaboration diagnostics under -Wno-fatal.
        initial $fatal(1, "LOCAL_RAM_1CYCLE requires lsu_area.sv");
    end

    localparam int unsigned ISSUE_DEPTH = 4;
    localparam int unsigned RESP_DEPTH = 4;
    localparam int unsigned ISSUE_TAIL_DEPTH = ISSUE_DEPTH - 1;
    localparam int unsigned ISSUE_TAIL_PTR_W = $clog2((ISSUE_TAIL_DEPTH < 2) ? 2 :
                                                      ISSUE_TAIL_DEPTH);
    localparam int unsigned ISSUE_TAIL_CNT_W = $clog2(ISSUE_TAIL_DEPTH + 1);
    localparam int unsigned RESP_PTR_W = $clog2((RESP_DEPTH < 2) ? 2 : RESP_DEPTH);
    localparam int unsigned ISSUE_CNT_W = $clog2(ISSUE_DEPTH + 1);
    localparam int unsigned RESP_CNT_W = $clog2(RESP_DEPTH + 1);
    localparam int unsigned LSU_PHASE_W = $clog2(ISSUE_DEPTH + 1);

    initial begin
        if ((ROUTE_BASE & ~ROUTE_MASK) != 0)
            $fatal(1, "lsu: non-canonical route base");
        if (!lm_region_pkg::valid_map(REGIONS))
            $fatal(1, "lsu: noncanonical or invalid region configuration");
        if (ISSUE_DEPTH < 2)
            $fatal(1, "lsu: ISSUE_DEPTH must be at least 2");
        if ((RESP_DEPTH & (RESP_DEPTH - 1)) != 0)
            $fatal(1, "lsu: RESP_DEPTH must be a power of 2");
    end

    function automatic logic [ISSUE_TAIL_PTR_W-1:0] next_issue_tail_ptr(
        input logic [ISSUE_TAIL_PTR_W-1:0] ptr
    );
        logic [ISSUE_TAIL_PTR_W-1:0] last_ptr;
        begin
            last_ptr = ISSUE_TAIL_PTR_W'(ISSUE_TAIL_DEPTH - 1);
            next_issue_tail_ptr = (ptr == last_ptr) ? '0 : ptr + ISSUE_TAIL_PTR_W'(1);
        end
    endfunction

    function automatic logic [RESP_PTR_W-1:0] next_resp_ptr(input logic [RESP_PTR_W-1:0] ptr);
        logic [RESP_PTR_W-1:0] last_ptr;
        begin
            last_ptr = RESP_PTR_W'(RESP_DEPTH - 1);
            next_resp_ptr = (ptr == last_ptr) ? '0 : ptr + RESP_PTR_W'(1);
        end
    endfunction

    typedef struct packed {
        logic                ldinst;
        logic                stinst;
        lm_region_pkg::request_attr_t region;
        logic [2:0]          funct3;
        logic [31:0]         lsaddr;
        logic [3:0]          strb;
        logic [4:0]          lddst;
        logic [STOREBUF_PTR_W-1:0] stbuf;
        logic [LSU_PHASE_W-1:0]    stbuf_phase;
    } issue_entry_t;

    // Issue queue: the front entry is a fixed register so MEM-stage address,
    // forwarding, and load-bypass paths do not traverse a dynamic rd pointer.
    // The remaining entries are a ring tail.  Each tail slot is one packed
    // entry to avoid the Gowin issue seen with parallel unpacked field arrays.
    logic issue_head_valid;
    issue_entry_t issue_head_entry;
    issue_entry_t issue_push_entry;
    issue_entry_t issue_tail_entry [ISSUE_TAIL_DEPTH];
    logic [ISSUE_TAIL_DEPTH-1:0] issue_tail_valid;
    logic [ISSUE_TAIL_PTR_W-1:0] issue_tail_rd_ptr;
    logic [ISSUE_TAIL_PTR_W-1:0] issue_tail_wr_ptr;
    logic [ISSUE_TAIL_CNT_W-1:0] issue_tail_count;
    logic [ISSUE_CNT_W-1:0] issue_count;

    // Response FIFO: accepted data-bus requests waiting for their in-order
    // response.  Stores occupy entries so store responses can be consumed
    // without being mistaken for load data.  Keep the fields separate, but use
    // packed arrays to avoid the Gowin EDA mismatch seen with unpacked arrays.
    logic [RESP_DEPTH-1:0]                      resp_valid;
    logic [RESP_DEPTH-1:0]                      resp_ldinst;
    logic [RESP_DEPTH-1:0][2:0]                 resp_funct3;
    logic [RESP_DEPTH-1:0][1:0]                 resp_byte_offset;
    logic [RESP_DEPTH-1:0][4:0]                 resp_lddst;
    logic [RESP_PTR_W-1:0] resp_rd_ptr;
    logic [RESP_PTR_W-1:0] resp_wr_ptr;
    logic [RESP_CNT_W-1:0] resp_count;

    logic                mm_ldinst;
    logic                mm_stinst;
    logic [2:0]          mm_funct3;
    logic [31:0]         mm_lsaddr;
    logic [3:0]          mm_strb;
    logic [STOREBUF_PTR_W-1:0] mm_stbuf;
    logic [LSU_PHASE_W-1:0] mm_stbuf_phase;
    logic                resp_head_valid;
    logic                resp_head_ldinst;
    logic                resp_head_stinst;
    logic [2:0]          resp_head_funct3;
    logic [31:0]         resp_head_lsaddr;
    logic [4:0]          resp_head_lddst;
    logic                resp_store_pending;
    logic                resp_load_pending;
    logic                resp_store_overlap_mm;
    logic                resp_store_overlap_ex;
    logic                mm_store_head_valid;
    logic                mm_store_head_committed;
    logic [31:0]         mm_store_issue_data;
    logic                wb_store_retire_valid;
    logic                mm_store_forward_hit;
    logic [31:0]         mm_store_forward_data;
    logic                mm_store_issue_forwardable;
    logic                issued_store_forwardable;
    logic [31:0]         issued_store_addr;
    logic [3:0]          issued_store_strb;
    logic [31:0]         issued_store_data;
    logic [STOREBUF_PTR_W-1:0] issued_store_slot;
    logic [LSU_PHASE_W-1:0] issued_store_phase;
`ifndef SYNTHESIS
    logic                reference_forward_hit;
    logic [31:0]         reference_forward_data;
`endif
    logic [3:0]          mm_load_strb;
    logic                load_forward;
    logic                resp_load_done;
    logic                issue_drop;
    logic                mem_issue_pop;
    logic                mem_head_issue;
    logic                mem_select_head;
    logic                mem_head_pop;
    logic                mm_store_resp_push;
    logic                ex_load_direct;
    logic                ex_load_bypass_single_store;
    logic                ex_load_pop;
    logic                issue_load_push;
    logic                issue_store_push;
    logic                issue_has_room;
    logic                ex_store_has_room;
    logic                ex_store_push;
    logic                wb_store_retire;
    logic [4:0]          ex_store_push_shift_bits;
    logic [31:0]         ex_store_push_data;
    logic [3:0]          ex_store_push_strb;
    logic [STOREBUF_PTR_W-1:0] ex_store_push_slot;
    logic [LSU_PHASE_W-1:0] ex_store_push_phase;
    logic                ex_addr_forwardable;
    logic                mm_forward_allow;

    // Misaligned detection:
    //   halfword (lh/lhu/sh): funct3[1:0]==01, misaligned when addr[0] != 0
    //   word     (lw/sw):     funct3[1:0]==10, misaligned when addr[1:0] != 0
    logic ex_mis_halfword;
    logic ex_mis_word;
    assign ex_mis_halfword = (ex_funct3[1:0] == 2'b01) & ex_lsaddr[0];
    assign ex_mis_word     = (ex_funct3[1:0] == 2'b10) & (ex_lsaddr[1:0] != 2'b0);

    logic ex_lsma_load_det;
    logic ex_lsma_store_det;
    assign ex_lsma_load_det  = ex_ldinst  & ex_lsinstvld & (ex_mis_halfword | ex_mis_word);
    assign ex_lsma_store_det = ex_stinst  & ex_lsinstvld & (ex_mis_halfword | ex_mis_word);
    assign ex_lsma            = ex_lsma_load_det | ex_lsma_store_det;
    assign ex_lsma_store      = ex_lsma_store_det;

    function automatic logic [3:0] byte_enable(
        input logic [2:0] funct3,
        input logic [31:0] addr
    );
        begin
            // funct3[2] is the unsigned flag (lbu=4, lhu=5 vs lb=0, lh=1);
            // it does not affect which byte lanes are accessed, so mask it off.
            case (funct3[1:0])
                2'd0:    byte_enable = (4'b0001 << addr[1:0]);  // byte (lb/lbu/sb)
                2'd1:    byte_enable = (4'b0011 << addr[1:0]);  // halfword (lh/lhu/sh)
                2'd2:    byte_enable = 4'b1111;                 // word (lw/sw)
                default: byte_enable = 4'b0000;
            endcase
        end
    endfunction

    // Returns 1 when two accesses share at least one byte lane.
    // Checks word-address equality and byte-lane overlap (|(strb_a & strb_b));
    // an address comparison alone would miss sub-word aliasing.
    function automatic logic bytes_overlap(
        input logic [31:0] addr_a, input logic [3:0] strb_a,
        input logic [31:0] addr_b, input logic [3:0] strb_b
    );
        bytes_overlap = (addr_a[31:2] == addr_b[31:2]) & |(strb_a & strb_b);
    endfunction

    // Keep the late EX address comparison out of a 30-bit carry chain.
    // Each five-bit equality is independent; their reduction preserves the
    // exact word/byte overlap test without adding a cycle or changing ordering.
    (* syn_keep = 1 *) wire [5:0] ex_issued_store_word_match;
    for (genvar chunk = 0; chunk < 6; chunk++) begin : gen_ex_issued_store_match
        assign ex_issued_store_word_match[chunk] =
            issued_store_addr[2 + chunk * 5 +: 5] == ex_lsaddr[2 + chunk * 5 +: 5];
    end

    lm_region_pkg::request_attr_t ex_region_attr;
    assign ex_region_attr = lm_region_pkg::decode(ex_lsaddr, REGIONS);

    always_comb begin
        issue_push_entry = '0;
        issue_push_entry.ldinst       = ex_ldinst;
        issue_push_entry.stinst       = ex_stinst;
        issue_push_entry.region       = ex_region_attr;
        issue_push_entry.funct3       = ex_funct3;
        issue_push_entry.lsaddr       = ex_lsaddr;
        issue_push_entry.strb         = ex_store_push_strb;
        issue_push_entry.lddst        = ex_lddst;
        issue_push_entry.stbuf        = ex_store_push_slot;
        issue_push_entry.stbuf_phase  = ex_store_push_phase;

        mm_ldinst        = issue_head_entry.ldinst;
        mm_stinst        = issue_head_entry.stinst;
        mm_funct3        = issue_head_entry.funct3;
        mm_lsaddr        = issue_head_entry.lsaddr;
        mm_strb          = issue_head_entry.strb;
        mm_stbuf         = issue_head_entry.stbuf;
        mm_stbuf_phase   = issue_head_entry.stbuf_phase;

        resp_head_valid  = resp_valid[resp_rd_ptr];
        resp_head_ldinst = resp_ldinst[resp_rd_ptr];
        resp_head_stinst = resp_head_valid && !resp_head_ldinst;
        resp_head_funct3 = resp_funct3[resp_rd_ptr];
        resp_head_lsaddr = {30'b0, resp_byte_offset[resp_rd_ptr]};
        resp_head_lddst  = resp_lddst[resp_rd_ptr];
    end

    logic issue_pop;
    logic issue_push;
    logic issue_tail_entry_we;
    logic issue_tail_pop;
    logic issue_tail_push;
    logic resp_pop;
    logic resp_has_room;
    logic can_issue_head;
    logic can_issue_head_store;

    assign resp_pop = mem_drvalid & resp_head_valid;
    assign resp_has_room = (resp_count < RESP_CNT_W'(RESP_DEPTH)) | resp_pop;
    assign wb_store_retire = resp_pop & resp_head_stinst & wb_store_retire_valid;

    assign mm_load_strb = mm_strb;
    assign ex_store_push_shift_bits = {ex_lsaddr[1:0], 3'b000};
    assign ex_store_push_data = ex_stdata << ex_store_push_shift_bits;
    assign ex_store_push_strb = byte_enable(ex_funct3, ex_lsaddr);
    assign ex_addr_forwardable = ex_region_attr.policy.forwardable &
        (!ENABLE_PMA || !lm_region_pkg::access_is_ordered_aligned(
            ex_lsaddr, ex_funct3[1:0], 1'b1, 1'b0, REGIONS));
    assign mm_forward_allow = issue_head_valid & mm_ldinst & issue_head_entry.region.policy.forwardable &
        (!ENABLE_PMA || !lm_region_pkg::access_is_ordered_aligned(
            mm_lsaddr, mm_funct3[1:0], 1'b1, 1'b0, REGIONS));

    // Break the response -> store admission -> ID issue path. Only replacement
    // of a full buffer waits one extra cycle; commit/issue/retire order is intact.
    storebuf #(.DEPTH(STOREBUF_DEPTH), .PHASE_W(LSU_PHASE_W),
               .REGISTERED_READY(REGISTERED_STORE_READY)) u_storebuf
        (
         .ex_push            (ex_store_push),
         .ex_push_addr       (ex_lsaddr),
         .ex_push_data       (ex_store_push_data),
         .ex_push_strb       (ex_store_push_strb),
         .ex_push_forwardable(ex_addr_forwardable),
         .ex_push_slot       (ex_store_push_slot),
         .ex_push_phase      (ex_store_push_phase),
         .ex_has_room        (ex_store_has_room),
         .nn_stores_pending  (nn_stores_pending),
         .cm_commit          (cm_store_commit),
         .mm_issue           (mem_head_pop & mm_stinst),
         .mm_issue_slot      (mm_stbuf),
         .mm_issue_phase     (mm_stbuf_phase),
         .mm_issue_valid     (mm_store_head_valid),
         .mm_issue_committed (mm_store_head_committed),
         .mm_issue_data      (mm_store_issue_data),
         .mm_issue_forwardable(mm_store_issue_forwardable),
         .wb_retire          (wb_store_retire),
         .wb_retire_slot     (issued_store_slot),
         .wb_retire_phase    (issued_store_phase),
         .wb_retire_valid    (wb_store_retire_valid),
         .cm_flush           (cm_flushpipe),
         .mm_forward_addr    (mm_lsaddr),
         .mm_forward_strb    (mm_load_strb),
         .mm_forward_allow   (mm_forward_allow),
`ifndef SYNTHESIS
         .mm_forward_hit     (reference_forward_hit),
         .mm_forward_data    (reference_forward_data),
`else
         .mm_forward_hit     (),
         .mm_forward_data    (),
`endif
         .clk            (clk),
         .rst            (rst));

    // A store issues only after all older responses drain. Keep its
    // forwarding candidate until the store response, independently of
    // younger loads. A simultaneous retire and issue installs the new store.
    // An issued store is the first outstanding response. A replacement may
    // be accepted on the edge that consumes the old store's response.
    always_ff @(posedge clk) begin
        if (rst)
            resp_store_pending <= 1'b0;
        else if (mm_store_resp_push)
            resp_store_pending <= 1'b1;
        else if (resp_pop && resp_head_stinst)
            resp_store_pending <= 1'b0;

        if (rst)
            issued_store_forwardable <= 1'b0;
        else if (mm_store_resp_push)
            issued_store_forwardable <= mm_store_issue_forwardable;
        else if (wb_store_retire)
            issued_store_forwardable <= 1'b0;

        if (mm_store_resp_push && !rst) begin
            issued_store_addr <= mm_lsaddr;
            issued_store_strb <= mm_strb;
            issued_store_data <= mm_store_issue_data;
            issued_store_slot <= mm_stbuf;
            issued_store_phase <= mm_stbuf_phase;
        end
    end

    (* syn_keep = 1 *) wire [7:0] issued_store_addr_equal4;
    for (genvar part = 0; part < 8; part++) begin : gen_issued_store_match
        assign issued_store_addr_equal4[part] =
            mm_lsaddr[part*4 +: 4] == issued_store_addr[part*4 +: 4];
    end
    assign mm_store_forward_hit = mm_forward_allow && issued_store_forwardable &&
        (&issued_store_addr_equal4) && mm_load_strb == issued_store_strb;
    assign mm_store_forward_data = issued_store_data;

    // Only one load completion can be reported on mm_lddone in a cycle.  Also
    // preserve load completion order: a store-buffer forward for a younger load
    // waits while any older external load response is still pending.
    assign load_forward = issue_head_valid & mm_ldinst & mm_store_forward_hit &
                          ~resp_load_pending;
    // A flushed speculative store leaves an issue FIFO token behind; drop it
    // when it reaches the head instead of issuing an external write.
    assign issue_drop = issue_head_valid & mm_stinst & ~mm_store_head_valid;
    assign mem_issue_pop = mem_dreq & mem_dready;
    // An EX load issues with an empty queue or past an uncommitted store.
    // Neither case can issue the head, so the EX address need not gate it.
    assign mem_head_issue = can_issue_head;
    assign mem_head_pop = mem_head_issue & mem_dready;
    assign mm_store_resp_push = mem_head_pop & mm_stinst;
    assign ex_load_pop = ex_load_direct & mem_dready;
    assign issue_has_room = (issue_count < ISSUE_CNT_W'(ISSUE_DEPTH));
    assign ex_store_push = issue_store_push;
    // Prewrite direct loads into an invalid tail slot so the entry CE does not
    // depend on the same-cycle OBI grant.  Valid/count updates still use issue_push.
    assign issue_tail_entry_we = (ex_lsinstvld & ex_ldinst & ~ex_lsma) |
                                 issue_store_push;
    assign issue_tail_pop = issue_pop & (issue_tail_count != ISSUE_TAIL_CNT_W'(0));
    assign issue_tail_push = issue_push &
                             ((issue_head_valid & ~issue_pop) | issue_tail_pop);

    // Query the registered owners directly. Expanding each destination into a
    // 32-bit mask and then selecting one bit adds a decoder/mux to the WB->ID
    // path. Keep mm_ldbusy below for diagnostics and equivalence checks. These
    // matches intentionally include a response consumed on this edge, exclude
    // a newly accepted EX load until the edge, and survive pipeline flushes.
    function automatic logic wb_query_match(input logic [4:0] rd);
        if (PREDECODE_WB_QUERY)
            return wb_query_rd_lo[rd[1:0]] & wb_query_rd_hi[rd[4:2]];
        return rd == wb_query_rd;
    endfunction

    logic [ISSUE_DEPTH+RESP_DEPTH-1:0] wb_load_match;
    assign wb_load_match[0] = issue_head_valid & issue_head_entry.ldinst &
                              wb_query_match(issue_head_entry.lddst);
    for (genvar slot = 0; slot < ISSUE_TAIL_DEPTH; slot++) begin : gen_wb_issue_match
        assign wb_load_match[1+slot] = issue_tail_valid[slot] &
            issue_tail_entry[slot].ldinst & wb_query_match(issue_tail_entry[slot].lddst);
    end
    for (genvar slot = 0; slot < RESP_DEPTH; slot++) begin : gen_wb_response_match
        assign wb_load_match[ISSUE_DEPTH+slot] = resp_valid[slot] & resp_ldinst[slot] &
                                                wb_query_match(resp_lddst[slot]);
    end
    assign wb_query_load_busy = (wb_query_rd != 5'b0) & (|wb_load_match);

    assign resp_store_overlap_mm = bytes_overlap(
        issued_store_addr, issued_store_strb, mm_lsaddr, mm_load_strb);
    assign resp_store_overlap_ex = (&ex_issued_store_word_match) &&
        |(issued_store_strb & byte_enable(ex_funct3, ex_lsaddr));

    always_comb begin
        resp_load_pending = 1'b0;
        nn_loads_pending = 1'b0;
        mm_ldbusy = 32'b0;
        if (issue_head_valid & issue_head_entry.ldinst) begin
            mm_ldbusy[issue_head_entry.lddst] = 1'b1;
            nn_loads_pending = 1'b1;
        end
        for (int i = 0; i < ISSUE_TAIL_DEPTH; i++) begin
            if (issue_tail_valid[i] & issue_tail_entry[i].ldinst) begin
                mm_ldbusy[issue_tail_entry[i].lddst] = 1'b1;
                nn_loads_pending = 1'b1;
            end
        end
        for (int i = 0; i < RESP_DEPTH; i++) begin
            if (resp_valid[i] & resp_ldinst[i]) begin
                mm_ldbusy[resp_lddst[i]] = 1'b1;
                resp_load_pending = 1'b1;
                nn_loads_pending = 1'b1;
            end

        end
        mm_ldbusy[0] = 1'b0;
    end

    // Loads may be pipelined while the response FIFO has room.  A load can also
    // complete from an older issued store-buffer entry without sending an
    // external read.  Stores issue only after their buffer entry has committed.
    // Keep store issue independent of the queued-load forwarding and
    // overlap checks. The BRAM byte enables use this store-only qualifier.
    assign can_issue_head_store = issue_head_valid & ~mm_ldinst &
        mm_store_head_valid & mm_store_head_committed &
        ((resp_count == RESP_CNT_W'(0)) |
         ((resp_count == RESP_CNT_W'(1)) & resp_pop));
    wire can_issue_head_load = issue_head_valid & mm_ldinst & resp_has_room &
        ~(resp_store_pending & resp_store_overlap_mm) & ~mm_store_forward_hit;
    assign can_issue_head = can_issue_head_load | can_issue_head_store;

    // EX-late load issue: when no older LSU FIFO entry is waiting and the
    // response FIFO has room, issue the load address directly in the EX cycle.
    // If dready is low, the load is enqueued and retried from the FIFO head.
    // A pending store response only blocks the load when its address overlaps
    // with the load's byte lanes; non-overlapping addresses allow the load to
    // proceed without waiting for the write response.
    // A load may also bypass one uncommitted, byte-lane-nonoverlapping store.
    // Restricting this to issue_count==1 avoids a dynamic scan of the tail FIFO
    // on the EX address path and guarantees that no older load is bypassed.
    assign ex_load_bypass_single_store =
        (issue_count == ISSUE_CNT_W'(1)) &
        issue_head_valid & mm_stinst & mm_store_head_valid &
        ~mm_store_head_committed &
        ~bytes_overlap(mm_lsaddr, mm_strb,
                       ex_lsaddr, byte_enable(ex_funct3, ex_lsaddr));
    assign ex_load_direct = ex_ldissuevld & ~(ex_mis_halfword | ex_mis_word) &
                             ex_region_attr.policy.ex_direct &
                             ((issue_count == ISSUE_CNT_W'(0)) |
                              ex_load_bypass_single_store) &
                            resp_has_room & ~(resp_store_pending & resp_store_overlap_ex);

    assign mem_dreq = (mem_head_issue | ex_load_direct) & ~rst;
    assign issue_pop = mem_head_pop | load_forward | issue_drop;
    assign issue_load_push = ex_lsinstvld & ex_ldinst & ~ex_lsma & ~ex_load_pop;
    assign issue_store_push = ex_lsinstvld & ex_stinst & ~ex_lsma;
    assign issue_push = issue_load_push | issue_store_push;

    // Keep the EX-stage ready signal independent of ex_lsaddr.  Misaligned
    // accesses are accepted only when a normal LSU slot would also be accepted;
    // they still avoid allocating issue FIFO/store-buffer entries via issue_push.
    assign ex_lsready = issue_has_room & (~ex_stinst | ex_store_has_room);

    assign mm_lsinstvld = issue_head_valid & mm_ldinst;
    assign mm_stinstvld = resp_store_pending |
                          (issue_head_valid & mm_stinst & mm_store_head_valid);
    assign mm_st_resp_pending = resp_store_pending;
    assign resp_load_done = resp_pop & resp_head_ldinst;
    assign mm_lddone = resp_load_done | load_forward;
    // Select the completion owner before the bus response arrives. A response
    // completion always has a valid load at the head; forwarding is blocked
    // while any response load is pending. The destination is meaningful only
    // with mm_lddone: LM gates its buffer/staging captures, RAW/WAW release and
    // operand bypass with that enable. Idle-cycle destination values may vary.
    assign mm_lddst = (resp_head_valid & resp_head_ldinst) ?
                         resp_head_lddst : issue_head_entry.lddst;
    assign mm_lddata = load_forward ?
                       LMtop_pkg::load_extend(mm_store_forward_data, mm_lsaddr, mm_funct3) :
                       LMtop_pkg::load_extend(mem_rdata, resp_head_lsaddr, resp_head_funct3);

    always_ff @(posedge clk) begin
        if (rst) begin
            issue_head_valid <= 1'b0;
            issue_head_entry <= '0;
            issue_tail_rd_ptr <= '0;
            issue_tail_wr_ptr <= '0;
            issue_tail_count  <= '0;
            issue_tail_valid  <= '0;
            for (int i = 0; i < ISSUE_TAIL_DEPTH; i++) begin
                issue_tail_entry[i] <= '0;
            end
            issue_count <= '0;
            resp_rd_ptr  <= '0;
            resp_wr_ptr  <= '0;
            resp_count   <= '0;
            resp_valid <= '0;
            resp_ldinst <= '0;
            resp_funct3 <= '0;
            resp_byte_offset <= '0;
            resp_lddst <= '0;
        end else begin
            if (issue_pop) begin
                issue_head_valid <= issue_tail_pop || issue_push;
            end else if (!issue_head_valid && issue_push) begin
                issue_head_valid <= 1'b1;
            end

            // Stage the payload in an empty or retiring head without waiting
            // for the EX direct-load handshake. Only a real push transfers
            // ownership to the EX candidate; a queued tail entry wins on pop.
            if (!issue_head_valid || issue_pop) begin
                issue_head_entry <= issue_head_valid && (issue_tail_count != '0) ?
                                    issue_tail_entry[issue_tail_rd_ptr] : issue_push_entry;
            end
            if (issue_tail_pop) begin
                issue_tail_valid[issue_tail_rd_ptr] <= 1'b0;
                issue_tail_rd_ptr <= next_issue_tail_ptr(issue_tail_rd_ptr);
            end
            if (issue_tail_entry_we) begin
                issue_tail_entry[issue_tail_wr_ptr] <= issue_push_entry;
            end
            if (issue_tail_push) begin
                issue_tail_valid[issue_tail_wr_ptr] <= 1'b1;
                issue_tail_wr_ptr <= next_issue_tail_ptr(issue_tail_wr_ptr);
            end
            issue_count <= issue_count
                           + ISSUE_CNT_W'(issue_push)
                           - ISSUE_CNT_W'(issue_pop);
            issue_tail_count <= issue_tail_count
                                + ISSUE_TAIL_CNT_W'(issue_tail_push)
                                - ISSUE_TAIL_CNT_W'(issue_tail_pop);

            if (resp_pop) begin
                resp_valid[resp_rd_ptr] <= 1'b0;
                resp_rd_ptr <= next_resp_ptr(resp_rd_ptr);
            end
            if (mem_issue_pop) begin
                resp_valid[resp_wr_ptr] <= 1'b1;
                resp_ldinst[resp_wr_ptr] <= ex_load_pop | (mem_head_pop & mm_ldinst);
                // Reuse the bus source select before the request handshake.
                resp_funct3[resp_wr_ptr] <= mem_select_head ? mm_funct3 : ex_funct3;
                resp_byte_offset[resp_wr_ptr] <= mem_addr[1:0];
                resp_lddst[resp_wr_ptr] <= mem_select_head ? issue_head_entry.lddst : ex_lddst;
                resp_wr_ptr <= next_resp_ptr(resp_wr_ptr);
            end
            resp_count <= resp_count
                          + RESP_CNT_W'(mem_issue_pop)
                          - RESP_CNT_W'(resp_pop);
        end
    end

    assign mem_write = can_issue_head_store & mm_stinst;
`ifndef SYNTHESIS
    store_write_matches_head_issue: assert property (@(posedge clk) disable iff (rst)
        mem_write == (mem_head_issue & mm_stinst));
`endif
    // Choose payload before the EX address-overlap checks finish. Direct loads
    // can only use an empty issue queue or bypass an uncommitted store; neither
    // case can issue the head. Actual request eligibility remains unchanged.
`ifndef SYNTHESIS
    load_destination_equivalence: assert property (@(posedge clk) disable iff (rst)
        mm_lddone |-> mm_lddst === (resp_load_done ? resp_head_lddst : issue_head_entry.lddst));
    wb_query_equivalence: assert property (@(posedge clk) disable iff (rst)
        !$isunknown(wb_query_rd) |-> wb_query_load_busy === mm_ldbusy[wb_query_rd]);
    issue_occupancy: assert property (@(posedge clk) disable iff (rst)
        int'(issue_count) == int'(issue_head_valid) + $countones(issue_tail_valid));
    issue_tail_occupancy: assert property (@(posedge clk) disable iff (rst)
        int'(issue_tail_count) == $countones(issue_tail_valid));
    response_occupancy: assert property (@(posedge clk) disable iff (rst)
        int'(resp_count) == $countones(resp_valid));
    issue_capacity: assert property (@(posedge clk) disable iff (rst)
        int'(issue_count) <= ISSUE_DEPTH);
    response_capacity: assert property (@(posedge clk) disable iff (rst)
        int'(resp_count) <= RESP_DEPTH);
    issue_head_hold: assert property (@(posedge clk) disable iff (rst)
        issue_head_valid && !issue_pop |=> $stable(issue_head_entry));
    direct_and_head_issue_exclusion: assert property (@(posedge clk) disable iff (rst)
        !(can_issue_head && ex_load_direct));
    single_issued_store: assert property (@(posedge clk) disable iff (rst)
        $onehot0(resp_valid & ~resp_ldinst));
    response_source_matches_accepted_request: assert property (@(posedge clk) disable iff (rst)
        mem_issue_pop |-> mem_select_head == mem_head_pop && mem_select_head != ex_load_pop);
    queued_lane_decode_equivalent: assert property (@(posedge clk) disable iff (rst)
        issue_head_valid && mm_ldinst |-> mm_load_strb == byte_enable(mm_funct3, mm_lsaddr));
    issued_store_forward_equivalent: assert property (@(posedge clk) disable iff (rst)
        mm_store_forward_hit == reference_forward_hit &&
        (!mm_store_forward_hit || mm_store_forward_data == reference_forward_data));
    committed_store_only: assert property (@(posedge clk) disable iff (rst)
        mem_head_pop && mm_stinst |-> mm_store_head_valid && mm_store_head_committed);
    response_request_type: assert property (@(posedge clk) disable iff (rst)
        mem_issue_pop |-> (mm_store_resp_push ^ (ex_load_pop | (mem_head_pop & mm_ldinst))));
    response_store_is_head: assert property (@(posedge clk) disable iff (rst)
        resp_store_pending == resp_head_stinst);
    store_response_replacement: assert property (@(posedge clk) disable iff (rst)
        resp_store_pending && mm_store_resp_push |-> resp_pop && resp_head_stinst);
    issued_store_lane_decode: assert property (@(posedge clk) disable iff (rst)
        mm_store_resp_push |-> mm_strb == byte_enable(mm_funct3, mm_lsaddr));
    for (genvar slot = 0; slot < RESP_DEPTH; slot++) begin : gen_response_contract
        // Responses retain their address/destination/phase through any core
        // flush; only a new accepted bus request may replace that slot.
        response_metadata_hold: assert property (@(posedge clk) disable iff (rst)
            resp_valid[slot] && !(mem_issue_pop && int'(resp_wr_ptr) == slot) |=>
            $stable({resp_ldinst[slot], resp_funct3[slot],
                     resp_byte_offset[slot], resp_lddst[slot]}));
    end
    response_flush_overlap: cover property (@(posedge clk) disable iff (rst)
        cm_flushpipe && resp_count != 0);
    response_replace: cover property (@(posedge clk) disable iff (rst) resp_pop && mem_issue_pop);
`endif
    assign mem_select_head = issue_head_valid & (mm_ldinst | mm_store_head_committed);
    assign mem_addr  = mem_select_head ? mm_lsaddr : ex_lsaddr;
    // Select metadata with its address; queued requests never re-decode it.
    assign mm_region = mem_select_head ? issue_head_entry.region : ex_region_attr;
    assign mem_wdata = mem_write ? mm_store_issue_data : 32'b0;
    assign mem_strb  = mem_select_head ? mm_strb : byte_enable(ex_funct3, ex_lsaddr);


endmodule // lsu

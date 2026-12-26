`include "obi_pkg.sv"

// =============================================================================
// obi_mux — N-to-1 OBI bus multiplexer (arbiter)
//
// Combines NUM_MASTERS OBI initiator ports into a single OBI target port.
// Used standalone for simple merging and internally by obi_xbar as the
// per-slave arbitration element.
//
// Protocol properties
// ───────────────────
// • Each target returns one response per grant, at least one clock later.
//   A response concurrent with a grant must belong to an older request.
// • Static priority arbitration: master[NUM_MASTERS-1] has the highest
//   priority; master[0] has the lowest.
// • A-channel gnt is fully combinational — zero added latency when only one
//   initiator is active.
// • R-channel responses are returned to the correct initiator in acceptance
//   order via a lightweight FIFO that records the winning master index for
//   each in-flight transaction.
// • New transactions are blocked when the FIFO is full.
//
// Parameters
// ──────────
//   NUM_MASTERS     Number of initiator ports (≥ 1).
//   MAX_OUTSTANDING Maximum simultaneous in-flight transactions.
//                   Must be a power of 2 and ≥ 2.
// =============================================================================
module obi_mux
    #(
      parameter int unsigned NUM_MASTERS     = 2,
      parameter int unsigned MAX_OUTSTANDING = 8,
      // Per-master speculative grant flag.
      // When FAST_GNT[i]=1, master i's grant is computed as
      //   mst_req_i[i] & no_higher_req & ~fifo_full
      // instead of the usual
      //   mst_req_i[i] & no_higher_req & ~fifo_full & slv_gnt_i.
      // This is safe only when the slave always returns gnt=1 for that master
      // (e.g., IFU fetching instructions from SRAM).  It breaks the long
      // combinatorial path:  ex_lsaddr → OBI crossbar → slv_gnt → mst_gnt_o[IFU]
      // which is a structural false path (mutual exclusion via no_higher_req).
      parameter logic [NUM_MASTERS-1:0] FAST_GNT = '0
     )
    (
     // Initiator ports
     input  logic               mst_req_i    [NUM_MASTERS],
     input  obi_pkg::obi_a_t    mst_a_i      [NUM_MASTERS],
     output logic               mst_gnt_o    [NUM_MASTERS],
     output logic               mst_rvalid_o [NUM_MASTERS],
     output logic [31:0]        mst_rdata_o  [NUM_MASTERS],
     output logic               mst_err_o    [NUM_MASTERS],
     output logic               idle,

     // Target port — merged bus
     output logic               slv_req_o,
     output obi_pkg::obi_a_t    slv_a_o,
     input  logic               slv_gnt_i,
     input  logic               slv_rvalid_i,
     input  logic [31:0]        slv_rdata_i,
     input  logic               slv_err_i,

     input  logic clk,
     input  logic rst
    );

    // -------------------------------------------------------------------------
    // Parameter sanity check
    // -------------------------------------------------------------------------
    initial begin
        if (MAX_OUTSTANDING < 2 || (MAX_OUTSTANDING & (MAX_OUTSTANDING - 1)) != 0)
            $fatal(1, "obi_mux: MAX_OUTSTANDING must be a power of 2 >= 2 (got %0d)",
                   MAX_OUTSTANDING);
    end

    localparam int unsigned MST_W = (NUM_MASTERS > 1) ? $clog2(NUM_MASTERS) : 1;

    // -------------------------------------------------------------------------
    // Priority arbitration — highest-index requesting master wins.
    // Iterating 0..N-1 and overwriting on each match gives highest index wins.
    // sel_mst participates in a combinational req→gnt→stall→req loop that is
    // broken by flip-flops inside the requesting master's pipeline.
    // -------------------------------------------------------------------------
    logic [MST_W-1:0] sel_mst;
    logic             any_req;
    logic             held_q;
    logic [MST_W-1:0] held_mst_q;
    obi_pkg::obi_a_t  held_a_q;

    always_comb begin
        sel_mst = '0;
        any_req = 1'b0;
        for (int i = 0; i < NUM_MASTERS; i++) begin
            if (mst_req_i[i]) begin
                sel_mst = MST_W'(i);
                any_req = 1'b1;
            end
        end
        // A new lock or higher priority request cannot revoke an offer.
        if (held_q) begin
            sel_mst = held_mst_q;
            any_req = 1'b1;
        end
    end

    // -------------------------------------------------------------------------
    // Response-routing FIFO  (MST_W bits per entry)
    // Tracks, in acceptance order, which master owns each in-flight transaction
    // so that slv_rvalid_i / slv_rdata_i / slv_err_i can be steered correctly.
    // -------------------------------------------------------------------------
    localparam int unsigned FIFO_DEPTH = MAX_OUTSTANDING;
    localparam int unsigned PTR_W      = ($clog2(FIFO_DEPTH) > 0) ? $clog2(FIFO_DEPTH) : 1;

    logic [MST_W-1:0] id_fifo [FIFO_DEPTH];
    logic [PTR_W-1:0] wr_ptr;
    logic [PTR_W-1:0] rd_ptr;
    logic [PTR_W:0]   cnt;

    logic fifo_full;
    assign fifo_full = cnt[PTR_W];


    // -------------------------------------------------------------------------
    // Slave A-channel — only issued when FIFO has room
    // These combinational assignments form part of a req→gnt→stall→req path.
    // The path is broken by flip-flops inside the LM pipeline; suppress here.
    // -------------------------------------------------------------------------
    logic                    slv_req_valid_out;
    obi_pkg::obi_a_t         slv_req_payload_out;
    logic                    sel_gnt;
    logic                    a_accepted;

    assign slv_req_valid_out = any_req & ~fifo_full;

    always_comb begin
        slv_req_payload_out = '0;
        if (any_req) begin
            slv_req_payload_out = mst_a_i[sel_mst];
        end
    end

    assign slv_req_o = slv_req_valid_out;
    assign slv_a_o   = held_q ? held_a_q : slv_req_payload_out;
    // Drain both presented offers and accepted transactions.
    assign idle = (cnt == '0) && !slv_req_o;

    always_ff @(posedge clk) begin
        if (rst) begin
            held_q <= 1'b0;
        end else begin
            held_q <= slv_req_o && !slv_gnt_i;
            if (!held_q && slv_req_o && !slv_gnt_i) begin
                held_mst_q <= sel_mst;
                held_a_q <= slv_req_payload_out;
            end
        end
    end
`ifndef SYNTHESIS
    assert property (@(posedge clk) disable iff (rst)
        slv_req_o && !slv_gnt_i |=> slv_req_o && $stable(slv_a_o));
`endif

    assign sel_gnt    = ~fifo_full & slv_gnt_i;
    assign a_accepted = slv_req_valid_out & sel_gnt;

    // For fresh offers master i wins iff it is requesting, no higher-index
    // master is also requesting, and the slave grants.  Each grant bit
    // depends only on equal-or-higher-index requests, which prevents a
    // spurious cross-master combinational loop through sel_mst.
    for (genvar i = 0; i < NUM_MASTERS; i++) begin : gen_mst_gnt
        logic no_higher_req;
        always_comb begin
            no_higher_req = 1'b1;
            for (int k = i + 1; k < NUM_MASTERS; k++) begin
                if (mst_req_i[k]) no_higher_req = 1'b0;
            end
        end
        // FAST_GNT[i]: bypass slv_gnt_i to break the long combinatorial path
        // from a competing master's address through the OBI crossbar to this
        // master's grant.  Safe only when the slave always returns gnt=1 for
        // master i (e.g., IFU fetching from SRAM).
        assign mst_gnt_o[i] = (held_q ? (held_mst_q == MST_W'(i)) :
                               (mst_req_i[i] & no_higher_req)) &
                               (FAST_GNT[i] ? ~fifo_full : sel_gnt);
`ifndef SYNTHESIS
        always @(posedge clk) begin
            if (!rst && FAST_GNT[i] && mst_gnt_o[i]) begin
                assert (slv_gnt_i)
                    else $fatal(1, "obi_mux: speculative grant without target acceptance");
            end
        end
`endif
    end

    // -------------------------------------------------------------------------
    // FIFO sequential logic  (push on accept, pop on response)
    // -------------------------------------------------------------------------
    logic rsp_pop;
    assign rsp_pop = slv_rvalid_i & (cnt != '0);
`ifndef SYNTHESIS
    always @(posedge clk) begin
        if (!rst && slv_rvalid_i)
            assert (cnt != '0)
                else $fatal(1, "obi_mux: response without earlier grant");
    end
`endif

    always_ff @(posedge clk) begin
        if (rst) begin
            wr_ptr <= '0;
            rd_ptr <= '0;
            cnt    <= '0;
        end else begin
            if (a_accepted) begin
                id_fifo[wr_ptr] <= sel_mst;
                wr_ptr          <= wr_ptr + PTR_W'(1);
            end
            if (rsp_pop)
                rd_ptr <= rd_ptr + PTR_W'(1);
            cnt <= cnt
                  + (PTR_W+1)'(a_accepted)
                  - (PTR_W+1)'(rsp_pop);
        end
    end

    // -------------------------------------------------------------------------
    // R-channel routing  (FIFO head selects which master receives response)
    // -------------------------------------------------------------------------
    logic [MST_W-1:0] resp_sel;
    assign resp_sel = id_fifo[rd_ptr];

    for (genvar i = 0; i < NUM_MASTERS; i++) begin : gen_mst_rsp
        assign mst_rvalid_o[i] = rsp_pop & (resp_sel == MST_W'(i));
        assign mst_rdata_o[i]  = slv_rdata_i;
        assign mst_err_o[i]    = slv_err_i;
    end

endmodule

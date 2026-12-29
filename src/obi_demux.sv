`include "obi_pkg.sv"

// =============================================================================
// obi_demux — 1-to-M OBI address-based demultiplexer
//
// Routes a single OBI initiator port to one of NUM_SLAVES target ports based
// on the request address.  Address matching uses base/mask pairs:
//   slave j is selected when  (addr & ADDR_MASK[j]) == ADDR_BASE[j]
// Slaves are checked in ascending index order; the last match wins.
// If no slave matches, slave 0 is selected as the default.
//
// Protocol properties
// ───────────────────
// • Each target returns one response per grant, at least one clock later.
//   A response concurrent with a grant must belong to an older request.
// • Responses are returned in request-issue order via a lightweight FIFO that
//   records the target slave index for each in-flight transaction.
// • To guarantee in-order response delivery without buffering, the demux uses
//   a "sticky-slave" policy: once a transaction to slave j is in flight, all
//   subsequent transactions must also target slave j.  New transactions to a
//   different slave are held until all in-flight transactions have completed.
// • New transactions are also blocked when the FIFO is full.
//
// Parameters
// ──────────
//   NUM_SLAVES      Number of target ports (≥ 1).
//   MAX_OUTSTANDING Maximum simultaneous in-flight transactions.
//                   Must be a power of 2 and ≥ 2.
//   ADDR_BASE       Base address array, one entry per slave.
//   ADDR_MASK       Address mask array, one entry per slave.
//                   A mask bit of 1 means the corresponding address bit must
//                   equal the corresponding ADDR_BASE bit.
// =============================================================================
module obi_demux
    #(
      parameter int unsigned NUM_SLAVES      = 2,
      parameter int unsigned MAX_OUTSTANDING = 8,
      parameter bit          PREDECODE = 0,
      parameter logic [31:0] ADDR_BASE [NUM_SLAVES] = '{default: '0},
      parameter logic [31:0] ADDR_MASK [NUM_SLAVES] = '{default: '0}
     )
    (
     // Initiator port
     input  logic               mst_req_i,
     input  obi_pkg::obi_a_t    mst_a_i,
     input  logic [((NUM_SLAVES > 1) ? $clog2(NUM_SLAVES) : 1)-1:0] mst_sel_i,
     output logic               mst_gnt_o,
     output logic               mst_rvalid_o,
     output logic [31:0]        mst_rdata_o,
     output logic               mst_err_o,

     // Target ports (one per slave)
     output logic               slv_req_o    [NUM_SLAVES],
     output obi_pkg::obi_a_t    slv_a_o      [NUM_SLAVES],
     input  logic               slv_gnt_i    [NUM_SLAVES],
     input  logic               slv_rvalid_i [NUM_SLAVES],
     input  logic [31:0]        slv_rdata_i  [NUM_SLAVES],
     input  logic               slv_err_i    [NUM_SLAVES],

     input  logic clk,
     input  logic rst
    );

    // -------------------------------------------------------------------------
    // Parameter sanity checks
    // -------------------------------------------------------------------------
    initial begin
        if (NUM_SLAVES < 1)
            $fatal(1, "obi_demux: NUM_SLAVES must be >= 1");
        if (MAX_OUTSTANDING < 2 || (MAX_OUTSTANDING & (MAX_OUTSTANDING - 1)) != 0)
            $fatal(1, "obi_demux: MAX_OUTSTANDING must be a power of 2 >= 2 (got %0d)",
                   MAX_OUTSTANDING);
    end

    localparam int unsigned SLV_W = (NUM_SLAVES > 1) ? $clog2(NUM_SLAVES) : 1;

    // -------------------------------------------------------------------------
    // Address decode — select slave based on (addr & mask) == base.
    // Last match wins; slave 0 is the implicit default.
    //
    // sel_slave depends on mst_req_i.a.addr.  When addr itself comes from a
    // combinational source (e.g. the DM system-bus-access master), Verilator
    // may report sel_slave as part of a combinational loop via the variable-
    // indexed slv_resp_i[sel_slave].gnt below.  The loop is broken by pipeline
    // flip-flops or registered state in the upstream master; suppress here.
    // -------------------------------------------------------------------------
    logic [SLV_W-1:0] sel_slave;
    logic nn_sel_valid;
    // Reject unused predecode values in hardware and keep array indices safe.
    assign nn_sel_valid = !PREDECODE || (int'(mst_sel_i) < NUM_SLAVES);

`ifndef SYNTHESIS
    // Check the predecode contract independently of the selected datapath.
    // This logic is verification-only and must not restore a hardware decode.
    always @(posedge clk) begin : check_predecode
        logic [SLV_W-1:0] expected_slave;
        expected_slave = '0;
        for (int i = 0; i < NUM_SLAVES; i++) begin
            if ((mst_a_i.addr & ADDR_MASK[i]) == ADDR_BASE[i])
                expected_slave = SLV_W'(i);
        end
        if (!rst && PREDECODE && mst_req_i)
            assert (mst_sel_i == expected_slave)
                else $fatal(1, "obi_demux: predecoded destination/address mismatch");
    end
`endif

    always_comb begin
        sel_slave = '0;
        if (PREDECODE) begin
            if (nn_sel_valid) sel_slave = mst_sel_i;
        end else begin
            for (int i = 0; i < NUM_SLAVES; i++) begin
                if ((mst_a_i.addr & ADDR_MASK[i]) == ADDR_BASE[i])
                    sel_slave = SLV_W'(i);
            end
        end
    end

    // -------------------------------------------------------------------------
    // Response-routing FIFO  (SLV_W bits per entry)
    // Records, in acceptance order, which slave owns each in-flight transaction
    // so that rvalid / rdata / err can be steered back to the initiator.
    // -------------------------------------------------------------------------
    localparam int unsigned FIFO_DEPTH = MAX_OUTSTANDING;
    localparam int unsigned PTR_W      = ($clog2(FIFO_DEPTH) > 0) ? $clog2(FIFO_DEPTH) : 1;

    logic [SLV_W-1:0] id_fifo [FIFO_DEPTH];
    logic [PTR_W-1:0] wr_ptr;
    logic [PTR_W-1:0] rd_ptr;
    logic [PTR_W:0]   cnt;

    logic fifo_full;
    assign fifo_full = cnt[PTR_W];

    // -------------------------------------------------------------------------
    // Sticky-slave gate — only switch to a different slave once all current
    // in-flight transactions have received their responses.  This guarantees
    // that responses are always available from the FIFO-head slave and no
    // per-slave response buffering is required.
    // -------------------------------------------------------------------------
    logic [SLV_W-1:0] cur_slave_q;   // slave selected by the most recent accepted req

    logic can_issue;
    assign can_issue = nn_sel_valid & ~fifo_full & (cnt == '0 | cur_slave_q == sel_slave);

    // -------------------------------------------------------------------------
    // A-channel forwarding
    // These combinational assignments form part of a req→gnt→stall→req path.
    // The path is broken by flip-flops inside the LM pipeline; suppress here.
    // -------------------------------------------------------------------------
    logic                    sel_gnt;
    logic                    a_accepted;
    obi_pkg::obi_a_t         slv_req_payload_out [NUM_SLAVES];

    assign sel_gnt    = can_issue & slv_gnt_i[sel_slave];
    assign a_accepted = mst_req_i & sel_gnt;
    assign mst_gnt_o  = sel_gnt;

    // Per-slave request valid: using separate assigns instead of a packed
    // vector with dynamic indexing lets Verilator track per-slave
    // dependencies independently.
    // verilator lint_off UNOPTFLAT
    for (genvar j = 0; j < NUM_SLAVES; j++) begin : gen_slv_req_valid
        assign slv_req_o[j] = mst_req_i & can_issue &
                               (sel_slave == SLV_W'(j));
    end
    // verilator lint_on UNOPTFLAT

    always_comb begin
        for (int j = 0; j < NUM_SLAVES; j++) begin
            slv_req_payload_out[j] = '0;
        end
        if (can_issue) begin
            slv_req_payload_out[sel_slave] = mst_a_i;
        end
    end

    for (genvar j = 0; j < NUM_SLAVES; j++) begin : gen_slv_a
        assign slv_a_o[j] = slv_req_payload_out[j];
    end

    // -------------------------------------------------------------------------
    // FIFO sequential logic  (push on accept, pop on response)
    // -------------------------------------------------------------------------
    logic rsp_rvalid;
    assign rsp_rvalid = (cnt != '0) & slv_rvalid_i[id_fifo[rd_ptr]];
`ifndef SYNTHESIS
    for (genvar j = 0; j < NUM_SLAVES; j++) begin : gen_response_contract
        always @(posedge clk) begin
            if (!rst && slv_rvalid_i[j])
                assert (cnt != '0 && cur_slave_q == SLV_W'(j))
                    else $fatal(1, "obi_demux: response without earlier grant on target %0d", j);
        end
    end
`endif

    always_ff @(posedge clk) begin
        if (rst) begin
            wr_ptr      <= '0;
            rd_ptr      <= '0;
            cnt         <= '0;
            cur_slave_q <= '0;
        end else begin
            if (a_accepted) begin
                id_fifo[wr_ptr] <= sel_slave;
                wr_ptr          <= wr_ptr + PTR_W'(1);
                cur_slave_q     <= sel_slave;
            end
            if (rsp_rvalid)
                rd_ptr <= rd_ptr + PTR_W'(1);
            cnt <= cnt
                  + (PTR_W+1)'(a_accepted)
                  - (PTR_W+1)'(rsp_rvalid);
        end
    end

    // -------------------------------------------------------------------------
    // R-channel routing  (FIFO head selects which slave response to forward)
    // -------------------------------------------------------------------------
    logic [SLV_W-1:0] resp_sel;
    assign resp_sel = id_fifo[rd_ptr];

    assign mst_rvalid_o = rsp_rvalid;
    assign mst_rdata_o  = slv_rdata_i[resp_sel];
    assign mst_err_o    = slv_err_i[resp_sel];

endmodule

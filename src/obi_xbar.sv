`include "obi_pkg.sv"

// =============================================================================
// obi_xbar — N-master × M-slave OBI crossbar
//
// Connects NUM_MASTERS OBI initiator ports to NUM_SLAVES OBI target ports via
// address-based routing.  Intended as the system-bus fabric for SoC integration
// of the LM core together with an external debug module (riscv.debug):
//
//   Typical 2 × 2 configuration
//   ────────────────────────────
//   Master 0 — LM CPU  (merged instr + data via obi_mux / LM_obi_wrapper)
//   Master 1 — DM SBA  (Debug Module system-bus access port)
//
//   Slave 0  — Main memory / MMIO  (default: catches all unmatched addresses)
//   Slave 1  — Debug Module registers
//
// Architecture
// ────────────
// Each master port has a dedicated obi_demux that decodes the request address
// and forwards it to one of the NUM_SLAVES cross-connect channels.  Each slave
// port has a dedicated obi_mux that arbitrates among the NUM_MASTERS
// cross-connect channels and drives the slave.
//
//   mst[0] ─┬─ demux[0] ─┬──── ch[0][0] ────┬─ mux[0] ──── slv[0]
//            │             └──── ch[0][1] ──┐  │
//   mst[1] ─┴─ demux[1] ─┬──── ch[1][0] ──┤  └─ mux[1] ──── slv[1]
//                          └──── ch[1][1] ──┘
//
// Address routing
// ───────────────
// Slave j is selected when  (addr & ADDR_MASK[j]) == ADDR_BASE[j].
// Slaves are evaluated in ascending index order; the last match wins.
// If no slave matches, slave 0 is used as the default catch-all.
//
// Arbitration
// ───────────
// Static priority within each per-slave arbiter: master[NUM_MASTERS-1] has
// the highest priority; master[0] has the lowest.
//
// Parameters
// ──────────
//   NUM_MASTERS     Number of initiator ports (≥ 1).
//   NUM_SLAVES      Number of target ports (≥ 1).
//   MAX_OUTSTANDING Maximum simultaneous in-flight transactions per
//                   master–slave pair.  Must be a power of 2 and ≥ 2.
//   ADDR_BASE       Base address array, one entry per slave.
//   ADDR_MASK       Address mask array, one entry per slave.
//                   A mask bit of 1 means the corresponding address bit must
//                   equal the corresponding ADDR_BASE bit.
// =============================================================================
module obi_xbar
    #(
      parameter int unsigned NUM_MASTERS     = 2,
      parameter int unsigned NUM_SLAVES      = 2,
      parameter int unsigned MAX_OUTSTANDING = 8,
      parameter logic [31:0] ADDR_BASE [NUM_SLAVES] = '{default: '0},
      parameter logic [31:0] ADDR_MASK [NUM_SLAVES] = '{default: '0},
      // Per-master speculative grant flag passed to each per-slave obi_mux.
      // See obi_mux FAST_GNT parameter description.
      parameter logic [NUM_MASTERS-1:0] FAST_GNT_MST = '0,
      parameter logic [NUM_MASTERS-1:0] PREDECODE_MST = '0,
      localparam int unsigned MST_W = (NUM_MASTERS > 1) ? $clog2(NUM_MASTERS) : 1,
      localparam int unsigned SLV_W = (NUM_SLAVES > 1) ? $clog2(NUM_SLAVES) : 1
     )
    (
     // Initiator ports
     input  logic               mst_req_i    [NUM_MASTERS],
     input  obi_pkg::obi_a_t    mst_a_i      [NUM_MASTERS],
     input  logic [NUM_MASTERS-1:0][SLV_W-1:0] mst_sel_i,
     output logic               mst_gnt_o    [NUM_MASTERS],
     output logic               mst_rvalid_o [NUM_MASTERS],
     output logic [31:0]        mst_rdata_o  [NUM_MASTERS],
     output logic               mst_err_o    [NUM_MASTERS],

     // Target ports
     output logic               slv_req_o    [NUM_SLAVES],
     output obi_pkg::obi_a_t    slv_a_o      [NUM_SLAVES],
     input  logic               slv_gnt_i    [NUM_SLAVES],
     input  logic               slv_rvalid_i [NUM_SLAVES],
     input  logic [31:0]        slv_rdata_i  [NUM_SLAVES],
     input  logic               slv_err_i    [NUM_SLAVES],

     // Optional multi-request exclusion sideband.  While lock_req is
     // asserted, requests from masters other than lock_mst are held away
     // from lock_slv.  lock_gnt rises only after all previously presented
     // transactions for that slave have returned.
     input  logic               lock_req,
     input  logic [MST_W-1:0]   lock_mst,
     input  logic [SLV_W-1:0]   lock_slv,
     output logic               lock_gnt,

     // Stop new offers during warm reset. The mux retains stalled offers.
     input  logic               quiesce_i,
     output logic               idle_o,

     input  logic clk,
     input  logic rst
    );

    // -------------------------------------------------------------------------
    // Cross-connect matrix:  ch_req[i][j]  / ch_resp[i][j]
    //   [i] — master index (source)
    //   [j] — slave  index (destination)
    // -------------------------------------------------------------------------
    logic            ch_req_out    [NUM_MASTERS][NUM_SLAVES];
    obi_pkg::obi_a_t ch_a_out      [NUM_MASTERS][NUM_SLAVES];
    logic            ch_gnt_in     [NUM_MASTERS][NUM_SLAVES];
    logic            ch_rvalid_in  [NUM_MASTERS][NUM_SLAVES];
    logic [31:0]     ch_rdata_in   [NUM_MASTERS][NUM_SLAVES];
    logic            ch_err_in     [NUM_MASTERS][NUM_SLAVES];
    logic [NUM_SLAVES-1:0] arb_idle;

    logic             lock_active_q;
    logic [MST_W-1:0] lock_mst_q;
    logic [SLV_W-1:0] lock_slv_q;

    assign lock_gnt = lock_active_q;
    assign idle_o = &arb_idle;

    // A pending request immediately blocks competing new requests.  The
    // selected arbiter can therefore drain to idle without another master
    // continuously refilling its response-owner FIFO.  Once granted, retain
    // ownership until the requester drops lock_req and the final response
    // has returned.
    always_ff @(posedge clk) begin
        if (rst) begin
            lock_active_q <= 1'b0;
            lock_mst_q    <= '0;
            lock_slv_q    <= '0;
        end else if (!lock_active_q) begin
            if (lock_req && arb_idle[lock_slv]) begin
                lock_active_q <= 1'b1;
                lock_mst_q    <= lock_mst;
                lock_slv_q    <= lock_slv;
            end
        end else if (!lock_req && arb_idle[lock_slv_q]) begin
            lock_active_q <= 1'b0;
        end
    end
    // -------------------------------------------------------------------------
    // Per-master address demux
    // -------------------------------------------------------------------------
    for (genvar i = 0; i < NUM_MASTERS; i++) begin : gen_demux
        // Local wires so the unpacked-array slice ch_req[i] can be passed
        // to the demux port as a 1-D array.
        // verilator lint_off UNOPTFLAT
        logic            demux_slv_req_out    [NUM_SLAVES];
        // verilator lint_on UNOPTFLAT
        obi_pkg::obi_a_t demux_slv_a_out      [NUM_SLAVES];
        logic            demux_slv_gnt_in     [NUM_SLAVES];
        logic            demux_slv_rvalid_in  [NUM_SLAVES];
        logic [31:0]     demux_slv_rdata_in   [NUM_SLAVES];
        logic            demux_slv_err_in     [NUM_SLAVES];

        for (genvar j = 0; j < NUM_SLAVES; j++) begin : gen_ch_connect
            assign ch_req_out[i][j]       = demux_slv_req_out[j];
            assign ch_a_out[i][j]         = demux_slv_a_out[j];
            assign demux_slv_gnt_in[j]    = ch_gnt_in[i][j];
            assign demux_slv_rvalid_in[j] = ch_rvalid_in[i][j];
            assign demux_slv_rdata_in[j]  = ch_rdata_in[i][j];
            assign demux_slv_err_in[j]    = ch_err_in[i][j];
        end

        obi_demux #(
            .NUM_SLAVES     (NUM_SLAVES),
            .MAX_OUTSTANDING(MAX_OUTSTANDING),
            .PREDECODE     (PREDECODE_MST[i]),
            .ADDR_BASE      (ADDR_BASE),
            .ADDR_MASK      (ADDR_MASK)
        ) u_demux (
            .mst_req_i    (mst_req_i[i]),
            .mst_a_i      (mst_a_i[i]),
            .mst_sel_i    (mst_sel_i[i]),
            .mst_gnt_o    (mst_gnt_o[i]),
            .mst_rvalid_o (mst_rvalid_o[i]),
            .mst_rdata_o  (mst_rdata_o[i]),
            .mst_err_o    (mst_err_o[i]),
            .slv_req_o    (demux_slv_req_out),
            .slv_a_o      (demux_slv_a_out),
            .slv_gnt_i    (demux_slv_gnt_in),
            .slv_rvalid_i (demux_slv_rvalid_in),
            .slv_rdata_i  (demux_slv_rdata_in),
            .slv_err_i    (demux_slv_err_in),
            .clk          (clk),
            .rst          (rst)
        );
    end

    // -------------------------------------------------------------------------
    // Per-slave mux (arbiter)
    // -------------------------------------------------------------------------
    for (genvar j = 0; j < NUM_SLAVES; j++) begin : gen_arb
        // Local wires so the unpacked-array column ch_req[][j] can be passed
        // to the mux port as a 1-D array.
        logic            arb_mst_req_in    [NUM_MASTERS];
        obi_pkg::obi_a_t arb_mst_a_in      [NUM_MASTERS];
        logic            arb_mst_gnt_out   [NUM_MASTERS];
        logic            arb_mst_rvalid_out[NUM_MASTERS];
        logic [31:0]     arb_mst_rdata_out [NUM_MASTERS];
        logic            arb_mst_err_out   [NUM_MASTERS];

        for (genvar i = 0; i < NUM_MASTERS; i++) begin : gen_ch_connect
            logic lock_blocks_master;
            assign lock_blocks_master = lock_active_q ?
                ((lock_slv_q == SLV_W'(j)) && (lock_mst_q != MST_W'(i))) :
                (lock_req && (lock_slv == SLV_W'(j)) &&
                 (lock_mst != MST_W'(i)));
            assign arb_mst_req_in[i]     = ch_req_out[i][j] & ~lock_blocks_master & ~quiesce_i;
            assign arb_mst_a_in[i]       = ch_a_out[i][j];
            assign ch_gnt_in[i][j]       = arb_mst_gnt_out[i];
            assign ch_rvalid_in[i][j]    = arb_mst_rvalid_out[i];
            assign ch_rdata_in[i][j]     = arb_mst_rdata_out[i];
            assign ch_err_in[i][j]       = arb_mst_err_out[i];
        end

        obi_mux #(
            .NUM_MASTERS    (NUM_MASTERS),
            .MAX_OUTSTANDING(MAX_OUTSTANDING),
            .FAST_GNT       (FAST_GNT_MST)
        ) u_arb (
            .mst_req_i    (arb_mst_req_in),
            .mst_a_i      (arb_mst_a_in),
            .mst_gnt_o    (arb_mst_gnt_out),
            .mst_rvalid_o (arb_mst_rvalid_out),
            .mst_rdata_o  (arb_mst_rdata_out),
            .mst_err_o    (arb_mst_err_out),
            .idle         (arb_idle[j]),
            .slv_req_o    (slv_req_o[j]),
            .slv_a_o      (slv_a_o[j]),
            .slv_gnt_i    (slv_gnt_i[j]),
            .slv_rvalid_i (slv_rvalid_i[j]),
            .slv_rdata_i  (slv_rdata_i[j]),
            .slv_err_i    (slv_err_i[j]),
            .clk          (clk),
            .rst          (rst)
        );
    end

`ifndef SYNTHESIS
    property p_lock_grant_is_quiescent;
        @(posedge clk) disable iff (rst)
        !lock_active_q && lock_req && arb_idle[lock_slv]
        |=> lock_active_q;
    endproperty
    assert property (p_lock_grant_is_quiescent);

    property p_lock_owner_stable;
        @(posedge clk) disable iff (rst)
        lock_active_q && lock_req |=>
        lock_active_q && $stable(lock_mst_q) && $stable(lock_slv_q);
    endproperty
    assert property (p_lock_owner_stable);
`endif

endmodule

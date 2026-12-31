`include "LMtop_pkg.sv"
`include "axi_pkg.sv"
`include "lm_region_pkg.sv"

module LM_axi_wrapper #
(
  // Compatibility parameters. The axi_pkg ports and LM are fixed at 32 bits.
  parameter int unsigned AXI_AW = 32,
  parameter int unsigned AXI_DW = 32,
  parameter logic [31:0] RESET_VECTOR = 32'h80000000,
  parameter int unsigned MAX_OUTSTANDING_R = 8,
  parameter bit          ENABLE_BEXT = 1,
  parameter bit          ENABLE_ZICOND = 1,
  parameter bit          ENABLE_AEXT = 0,
  parameter bit          ENABLE_UMODE = 0,
  parameter bit          ENABLE_PMA = 0,
  parameter bit          ENABLE_PRECISE_MEMORY = 0,
  parameter bit          ENABLE_SMODE = 0,
  parameter bit          ENABLE_PMP = 0,
  parameter bit ENABLE_SV32 = 0,
  parameter bit ENABLE_ICACHE = 0,
  parameter bit ENABLE_DCACHE = 0,
      parameter bit ENABLE_ZICBOM = 0,
  parameter int unsigned ICACHE_SET_BITS = LMtop_pkg::DEFAULT_ICACHE_SET_BITS,
  parameter int unsigned DCACHE_SET_BITS = 6,
  parameter int unsigned LSU_STOREBUF_DEPTH = 4,
  parameter logic [31:0] LSU_FORWARD_BASE = 32'h8000_0000,
  parameter logic [31:0] LSU_FORWARD_MASK = 32'hFFE0_0000,
  parameter logic [31:0] ATOMIC_BASE = LSU_FORWARD_BASE,
  parameter logic [31:0] ATOMIC_MASK = LSU_FORWARD_MASK,
  parameter bit          ATOMIC_REGION2_ENABLE = 0,
  parameter logic [31:0] ATOMIC_REGION2_BASE = 32'h0000_0000,
  parameter logic [31:0] ATOMIC_REGION2_MASK = 32'h0000_0000,
  // Integration contract: LM exclusively owns the configured atomic region.
  parameter bit          ASSUME_SINGLE_MASTER_ATOMIC_REGION = 0,
  parameter lm_region_pkg::region_map_t REGIONS = lm_region_pkg::legacy_map(
      LSU_FORWARD_BASE, LSU_FORWARD_MASK, 32'b0, 32'b0, 32'b0, 32'b0,
      ATOMIC_BASE, ATOMIC_MASK, ATOMIC_REGION2_ENABLE, ATOMIC_REGION2_BASE, ATOMIC_REGION2_MASK,
      LSU_FORWARD_BASE, LSU_FORWARD_MASK),
  parameter bit          ENABLE_MEXT = 1,
  parameter bit          ENABLE_ZMMUL = 0,
  parameter bit          ENABLE_ZBA = ENABLE_BEXT,
  parameter bit          ENABLE_ZBB = ENABLE_BEXT,
  parameter bit          ENABLE_ZBS = ENABLE_BEXT,
  parameter bit          ENABLE_ZILX = 0,
  // P draft 0.61: PADD.H, PMULH.H, PSRLI.H, SATI, PACK and xsat/xcsr.
  parameter bit          ENABLE_PEXT_SMALL_DSP = 0
)
(
  // AXI4-Lite Interface
  output axi_pkg::aw_master_t aw_master_o,
  output axi_pkg::w_master_t  w_master_o,
  input  axi_pkg::b_slave_t  b_slave_i,
  output axi_pkg::ar_master_t ar_master_o,
  input  axi_pkg::r_slave_t  r_slave_i,

  input  axi_pkg::aw_slave_t aw_slave_i,
  input  axi_pkg::w_slave_t  w_slave_i,
  output axi_pkg::b_master_t  b_master_o,
  input  axi_pkg::ar_slave_t ar_slave_i,
  output axi_pkg::r_master_t  r_master_o,

  // Interrupt interface
  input  logic mtime_irq,
  input  logic mexternal_irq,
  input  logic msoftware_irq,
  input  logic sexternal_irq,

  // Debug interface
  input  logic        debug_req,
  input  logic [31:0] dm_halt_addr,
  input  logic [31:0] dm_exception_addr,
  output logic        debug_halted,
  output logic        debug_resuming,

  // System Signals
  input  logic clk,
  input  logic rst,
  input  logic quiet
);

  // Internal signals for connecting to the LM core (request/response protocol)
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
  logic        atomic_lock_req;

  // Instantiate the LM core
  LM #(.RESET_VECTOR(RESET_VECTOR),
       .ENABLE_BEXT(ENABLE_BEXT),
       .ENABLE_ZBA(ENABLE_ZBA), .ENABLE_ZBB(ENABLE_ZBB), .ENABLE_ZBS(ENABLE_ZBS),
       .ENABLE_ZILX(ENABLE_ZILX),
       .ENABLE_PEXT_SMALL_DSP(ENABLE_PEXT_SMALL_DSP),
       .ENABLE_ZICOND(ENABLE_ZICOND),
       .ENABLE_AEXT(ENABLE_AEXT),
       .ENABLE_MEXT(ENABLE_MEXT), .ENABLE_ZMMUL(ENABLE_ZMMUL),
       .ENABLE_UMODE(ENABLE_UMODE),
       .ENABLE_PMA(ENABLE_PMA),
       .ENABLE_PRECISE_MEMORY(ENABLE_PRECISE_MEMORY),
       .ENABLE_SMODE(ENABLE_SMODE),
        .ENABLE_PMP(ENABLE_PMP),
        .ENABLE_SV32(ENABLE_SV32),
        .ENABLE_ICACHE(ENABLE_ICACHE),
        .ENABLE_DCACHE(ENABLE_DCACHE),
        .ENABLE_ZICBOM(ENABLE_ZICBOM),
        .ICACHE_SET_BITS(ICACHE_SET_BITS),
        .DCACHE_SET_BITS(DCACHE_SET_BITS),
       .LSU_STOREBUF_DEPTH(LSU_STOREBUF_DEPTH),
       .LSU_FORWARD_BASE(LSU_FORWARD_BASE),
       .LSU_FORWARD_MASK(LSU_FORWARD_MASK),
       .ATOMIC_BASE(ATOMIC_BASE),
       .ATOMIC_MASK(ATOMIC_MASK),
       .ATOMIC_REGION2_ENABLE(ATOMIC_REGION2_ENABLE),
       .ATOMIC_REGION2_BASE(ATOMIC_REGION2_BASE),
       .ATOMIC_REGION2_MASK(ATOMIC_REGION2_MASK),
       .REGIONS(REGIONS)) lm_core (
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
    .atomic_lock_gnt(atomic_lock_gnt),
    .reservation_snoop_valid(1'b0),
    .reservation_snoop_addr(32'b0),
    .reservation_snoop_strb(4'b0),
    .external_write_pending(1'b0),
    .mtime_irq (mtime_irq),
    .mexternal_irq (mexternal_irq),
    .msoftware_irq (msoftware_irq),
    .sexternal_irq (sexternal_irq),
    .mtime_value(64'b0), .mtime_stop(),
    .debug_req        (debug_req),
    .dm_halt_addr     (dm_halt_addr),
    .dm_exception_addr(dm_exception_addr),
    .debug_halted     (debug_halted),
    .debug_resuming   (debug_resuming),
    .clk       (clk),
    .rst       (rst)
  );

  // =========================================================================
  // Bus adapter — multiple-outstanding read support (in-order return)
  //
  // A counter (r_inflight_cnt) and a small FIFO (r_type_fifo) replace the
  // single-outstanding r_inflight flag.  The FIFO records whether each
  // accepted AR was a data load (1) or an instruction fetch (0) so that the
  // returning R-channel data is routed to irvalid/irdata or drvalid/drdata.
  //
  // Read-pipeline state:
  //   r_inflight_cnt  : number of accepted ARs awaiting R response.
  //   r_type_fifo     : per-slot 1-bit FIFO (1=data, 0=instruction).
  //   ar_pending      : ARVALID is being held, awaiting arready.
  //
  // One LSU write is owned from acceptance through the B handshake.
  // aw_pending and w_pending mark only the channels still waiting for READY.
  //
  // Arbitration rules:
  //   1. The LSU may issue multiple in-order data reads; data accesses take
  //      priority over instruction fetches on the AR channel.
  //   2. Instruction fetches can be pipelined: a new ARVALID is issued in the
  //      same cycle an earlier RVALID is accepted (no wasted IDLE cycle).
  //   3. Data reads and instruction fetches are serialised with data writes
  //      until the write B response is observed, preserving the LM core's
  //      single ordered drvalid response stream.
  // =========================================================================

  localparam int unsigned R_CNT_W = $clog2(MAX_OUTSTANDING_R + 1);
  localparam int unsigned R_IDX_W = $clog2(MAX_OUTSTANDING_R);
  localparam int unsigned R_FIFO_DEPTH = 2**R_IDX_W;  // Round up to power-of-2 for pointer wrapping.

  // Reject mismatches during elaboration and again at time zero for tools
  // that downgrade elaboration diagnostics (e.g. Verilator -Wno-fatal).
  if (AXI_AW != 32 || axi_pkg::AXI_AW != 32) begin : gen_invalid_axi_aw
    $fatal(1, "LM_axi_wrapper requires AXI_AW=32");
    initial $fatal(1, "LM_axi_wrapper requires AXI_AW=32");
  end
  if (AXI_DW != 32 || axi_pkg::AXI_DW != 32) begin : gen_invalid_axi_dw
    $fatal(1, "LM_axi_wrapper requires AXI_DW=32");
    initial $fatal(1, "LM_axi_wrapper requires AXI_DW=32");
  end

  initial begin
    if (MAX_OUTSTANDING_R < 2) begin
      $fatal(1, "LM_axi_wrapper requires MAX_OUTSTANDING_R >= 2");
    end
    if (ENABLE_AEXT && !ASSUME_SINGLE_MASTER_ATOMIC_REGION) begin
      $fatal(1,
             "LM_axi_wrapper: ENABLE_AEXT=1 requires ASSUME_SINGLE_MASTER_ATOMIC_REGION=1; otherwise set ENABLE_AEXT=0");
    end
  end

  // ---- Read pipeline state ----
  logic [R_CNT_W-1:0]           r_inflight_cnt;
  logic [R_FIFO_DEPTH-1:0]      r_type_fifo;
  logic [R_IDX_W-1:0]           r_type_wptr;
  logic [R_IDX_W-1:0]           r_type_rptr;
  logic                         ar_pending;
  logic                         ar_pending_dread;
  logic [31:0]                  ar_addr_q;

  // ---- Write pipeline state (single outstanding) ----
  logic        w_inflight;
  logic        aw_pending;
  logic        w_pending;
  logic [31:0] aw_addr_q;
  logic [31:0] aw_data_q;
  logic [3:0]  aw_strb_q;

  // Hold ownership after the wrapper drains its pre-atomic AXI traffic.
  // The AMO's own read/write transactions make the adapter non-quiescent, so
  // the grant must remain latched until amo_unit releases atomic_lock_req.
  logic atomic_lock_owned;
  logic atomic_lock_gnt;
  logic atomic_bus_quiescent;
  assign atomic_bus_quiescent = (r_inflight_cnt == '0) & ~ar_pending & ~w_inflight;
  assign atomic_lock_gnt = atomic_lock_req &
                           (atomic_lock_owned | atomic_bus_quiescent);

  // -----------------------------------------------------------------------
  // Handshake-ready signals
  // -----------------------------------------------------------------------
  logic rready;
  assign rready = (r_inflight_cnt != '0);

  logic bready;
  assign bready = w_inflight;

  // -----------------------------------------------------------------------
  // Completion signals (AXI transfer = VALID & READY both asserted)
  // -----------------------------------------------------------------------
  logic r_inflight_completing;
  assign r_inflight_completing = r_slave_i.rvalid & rready;

  logic w_inflight_completing;
  assign w_inflight_completing = b_slave_i.bvalid & bready;

  // -----------------------------------------------------------------------
  // Channel availability
  // -----------------------------------------------------------------------
  // ar_available: no pending AR AND (FIFO not full OR a slot is being freed).
  logic ar_available;
  assign ar_available = ~ar_pending &
                        (r_inflight_cnt < R_CNT_W'(MAX_OUTSTANDING_R) | r_inflight_completing);

  // aw_available: AW+W channel is free (no write in flight, or current write completing).
  logic aw_available;
  assign aw_available = ~w_inflight | w_inflight_completing;

  // -----------------------------------------------------------------------
  // Response routing (FIFO head determines data vs instruction)
  // -----------------------------------------------------------------------
  logic r_resp_dread;
  assign r_resp_dread = r_type_fifo[r_type_rptr];

  // -----------------------------------------------------------------------
  // Request qualifiers
  //
  // The LSU de-asserts dreq after the bus accepts the request, so stale
  // dreq on the drvalid cycle is no longer possible.  Multiple data reads
  // are allowed; the read FIFO preserves instruction/data response routing.
  // -----------------------------------------------------------------------

  // Genuine new data read needed.
  logic data_read_needed;
  assign data_read_needed = dreq & ~dwrite;

  // Genuine new data write needed.
  logic data_write_needed;
  assign data_write_needed = dreq & dwrite;

  // Instruction fetch is allowed when:
  //   - no data read is needed (data reads have priority on the AR channel), AND
  //   - no data write is in progress or starting (serialise AR and AW+W), AND
  //   - the AR channel has capacity.
  //
  // Note: r_data_inflight is intentionally NOT checked here.  The FIFO
  // correctly tracks which returning R-channel response is data vs
  // instruction, so instruction fetches may safely overlap with an
  // outstanding data read.  Blocking on r_data_inflight would add an
  // extra stall cycle after every load (the FF clears one cycle after
  // drvalid), defeating the purpose of the multiple-outstanding design.
  logic instr_fetch_ok;
  assign instr_fetch_ok = ar_available & ~atomic_lock_req & ~data_read_needed &
                          ~data_write_needed & aw_available & ireq;

  logic data_read_ready;
  logic data_write_ready;
  logic data_accept;
  logic data_read_order_safe;
  // The LM core observes both data-read R responses and write B responses as
  // one ordered drvalid stream.  Do not accept a younger data read while an
  // older write response can still return later on the independent B channel.
  // Accepting the read in the same cycle as B completion is safe: the LSU pops
  // the store response and enqueues the read response token in that cycle.
  // Same-cycle B completion is safe: the LSU pops the store response on
  // drvalid while the wrapper accepts a new, younger read request.
  assign data_read_order_safe = ~w_inflight | w_inflight_completing;
  assign data_read_ready  = ar_available & ~ar_pending &
                            data_read_order_safe;
  assign data_write_ready = aw_available;
  assign data_accept = dreq & (dwrite ? data_write_ready : data_read_ready);
  assign dready = data_accept;

  // -----------------------------------------------------------------------
  // AR handshake detection (used by sequential logic for FIFO/counter)
  // -----------------------------------------------------------------------
  logic arvalid_driven;
  assign arvalid_driven = ar_pending |
                          (ar_available & data_read_needed & data_read_order_safe) |
                          instr_fetch_ok;

  logic ar_handshake;
  assign ar_handshake = arvalid_driven & ar_slave_i.arready;

  logic ar_handshake_dread;
  assign ar_handshake_dread = ar_pending ? ar_pending_dread :
                              (data_read_needed & data_read_order_safe);

  // -----------------------------------------------------------------------
  // irvalid / irdata — isolated from the main combinational block to prevent
  // a combinational loop through the LM pipeline:
  //   irvalid → if_icvld → lmskid (FF) → if_icwrrdy → ireq → this block
  // lmskid.wrrdy is a FF output, so the loop is already broken, but
  // keeping this block separate is good practice.
  // -----------------------------------------------------------------------
  always_comb begin : irvalid_gen
    irvalid = 1'b0;
    irdata  = 32'h0;
    if (r_inflight_completing & ~r_resp_dread) begin
      irvalid = 1'b1;
      irdata  = r_slave_i.rdata;
    end
  end

  // -----------------------------------------------------------------------
  // drvalid / drdata — combinational: data transaction completes this cycle.
  //   drvalid → mm_lddone → id_gprbusy → id_dpvld → ireq
  // All nodes in that path are FFs so there is no combinational loop.
  // -----------------------------------------------------------------------
  assign drvalid = (r_inflight_completing & r_resp_dread) | w_inflight_completing;
  assign drdata  = r_slave_i.rdata;
  assign derror  = (r_inflight_completing & r_resp_dread &
                    r_slave_i.rresp[1]) |
                   (w_inflight_completing & b_slave_i.bresp[1]);
  assign ierror = ENABLE_PRECISE_MEMORY & r_inflight_completing &
                  ~r_resp_dread & r_slave_i.rresp[1];

  // -----------------------------------------------------------------------
  // Sequential logic
  // -----------------------------------------------------------------------
  always_ff @(posedge clk) begin
    if (rst) begin
      r_inflight_cnt     <= '0;
      r_type_wptr        <= '0;
      r_type_rptr        <= '0;
      ar_pending         <= 1'b0;
      ar_pending_dread <= 1'b0;
      ar_addr_q          <= '0;
      w_inflight         <= 1'b0;
      aw_pending         <= 1'b0;
      w_pending          <= 1'b0;
      aw_addr_q          <= '0;
      aw_data_q          <= '0;
      aw_strb_q          <= '0;
      atomic_lock_owned  <= 1'b0;
    end else begin

      if (~atomic_lock_req)
        atomic_lock_owned <= 1'b0;
      else if (atomic_bus_quiescent)
        atomic_lock_owned <= 1'b1;

      // ---- Read counter (increment on AR accept, decrement on R complete) ----
      r_inflight_cnt <= r_inflight_cnt
                       + R_CNT_W'(ar_handshake)
                       - R_CNT_W'(r_inflight_completing);

      // ---- FIFO push (AR accepted) ----
      if (ar_handshake) begin
        r_type_fifo[r_type_wptr] <= ar_handshake_dread;
        r_type_wptr              <= r_type_wptr + R_IDX_W'(1);
      end

      // ---- FIFO pop (R completing) ----
      if (r_inflight_completing)
        r_type_rptr <= r_type_rptr + R_IDX_W'(1);

      // ---- AR pending tracking ----
      if (ar_pending) begin
        if (ar_slave_i.arready)
          ar_pending <= 1'b0;
      end else if (ar_available) begin
        if (data_read_needed & data_read_order_safe) begin
          if (~ar_slave_i.arready) begin
            ar_pending         <= 1'b1;
            ar_pending_dread <= 1'b1;
            ar_addr_q          <= daddr;
          end
          if (!quiet) $display("Time %0t: LM_axi_wrapper: start data-read AR, daddr=%h",
                               $time, daddr);
        end else if (instr_fetch_ok) begin
          if (~ar_slave_i.arready) begin
            ar_pending         <= 1'b1;
            ar_pending_dread <= 1'b0;
            ar_addr_q          <= iaddr;
          end
          if (!quiet) $display("Time %0t: LM_axi_wrapper: start instr-fetch AR, iaddr=%h",
                               $time, iaddr);
        end
      end

      // A completing B can free the slot for a new write on the same edge.
      // On the first cycle both VALIDs are driven directly from the LSU.
      if (aw_available && data_write_needed) begin
        w_inflight <= 1'b1;
        aw_pending <= !aw_slave_i.awready;
        w_pending  <= !w_slave_i.wready;
        aw_addr_q  <= daddr;
        aw_data_q  <= dwdata;
        aw_strb_q  <= dstrb;
        if (!quiet) $display("Time %0t: LM_axi_wrapper: start data-write AW+W, daddr=%h, dwdata=%h",
                             $time, daddr, dwdata);
      end else begin
        if (aw_slave_i.awready) aw_pending <= 1'b0;
        if (w_slave_i.wready)   w_pending  <= 1'b0;
        if (w_inflight_completing) w_inflight <= 1'b0;
      end
    end
  end

  // -----------------------------------------------------------------------
  // AXI channel drivers (combinational)
  // -----------------------------------------------------------------------
  always_comb begin
    // Defaults
    iready              = 1'b0;
    aw_master_o.awvalid = 1'b0;
    aw_master_o.awaddr  = '0;
    aw_master_o.awprot  = '0;
    w_master_o.wvalid   = 1'b0;
    w_master_o.wdata    = '0;
    w_master_o.wstrb    = '0;
    b_master_o.bready   = 1'b0;
    ar_master_o.arvalid = 1'b0;
    ar_master_o.araddr  = '0;
    ar_master_o.arprot  = '0;
    r_master_o.rready   = 1'b0;

    // ---- AR channel ----
    if (ar_pending) begin
      // Slow-slave path: hold ARVALID until address phase completes.
      ar_master_o.arvalid = 1'b1;
      ar_master_o.araddr  = ar_addr_q;
      ar_master_o.arprot  = axi_pkg::AXI_PROT_DEFAULT;
    end else if (ar_available) begin
      // New AR: data read > instruction fetch.
      if (data_read_needed & data_read_order_safe) begin
        ar_master_o.arvalid = 1'b1;
        ar_master_o.araddr  = daddr;
        ar_master_o.arprot  = axi_pkg::AXI_PROT_DEFAULT;
      end else if (instr_fetch_ok) begin
        ar_master_o.arvalid = 1'b1;
        ar_master_o.araddr  = iaddr;
        ar_master_o.arprot  = axi_pkg::AXI_PROT_DEFAULT;
        iready = 1'b1;  // Accept the instruction request immediately.
      end
    end

    // ---- R channel ----
    r_master_o.rready = rready;

    // Each stalled channel retains its own payload. Never reissue the
    // accepted half of a write while waiting for the other half or B.
    if (aw_pending) begin
      aw_master_o.awvalid = 1'b1;
      aw_master_o.awaddr  = aw_addr_q;
      aw_master_o.awprot  = axi_pkg::AXI_PROT_DEFAULT;
    end else if (aw_available && data_write_needed) begin
      aw_master_o.awvalid = 1'b1;
      aw_master_o.awaddr  = daddr;
      aw_master_o.awprot  = axi_pkg::AXI_PROT_DEFAULT;
    end
    if (w_pending) begin
      w_master_o.wvalid = 1'b1;
      w_master_o.wdata  = aw_data_q;
      w_master_o.wstrb  = aw_strb_q;
    end else if (aw_available && data_write_needed) begin
      w_master_o.wvalid = 1'b1;
      w_master_o.wdata  = dwdata;
      w_master_o.wstrb  = dstrb;
    end

    // ---- B channel ----
    b_master_o.bready = bready;

  end

endmodule

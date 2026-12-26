module lmdff
  #(
    parameter WIDTH = 1
    )
   (
    output logic [WIDTH-1:0] dout,
    input logic [WIDTH-1:0]  din,
    input logic          clk
    );

   always_ff @(posedge clk) begin
      dout[WIDTH-1:0] <= din[WIDTH-1:0];
   end

endmodule // lmdff

module lmdffe
  #(
    parameter WIDTH = 1
    )
   (
    output logic [WIDTH-1:0] dout,
    input logic [WIDTH-1:0]  din,
    input logic          en,
    input logic          clk
    );

   always_ff @(posedge clk) begin
      if (en) dout[WIDTH-1:0] <= din[WIDTH-1:0];
   end

endmodule // lmdffe

// FWFT skid buffer with fully registered output.
//
// Architecture:
//   Output register (out_vld / out_data):
//     rdrdy = out_vld  — driven directly from a flip-flop.
//     dout  = out_data — driven directly from a flip-flop.
//     Zero combinatorial path from internal storage to output pins.
//
//   Internal circular FIFO (BUF_SZ = DEPTH-1 entries):
//     Absorbs write bursts while the output register is occupied.
//     The oldest buffered entry advances to the output register in
//     exactly one clock cycle after the output register becomes ready,
//     regardless of how many entries are buffered (no traversal latency).
//
//   Bypass path:
//     When the internal buffer is empty and the output register can
//     accept, incoming data bypasses the buffer and is written directly
//     into the output register (FWFT: 1-cycle latency from write to
//     dout visibility).
//
// Interface (unchanged):
//   Write side: din / wrvld (upstream valid) / wrrdy (upstream ready)
//   Read  side: dout / rdrdy (output valid)  / rdvld (downstream ready)
//
// By default, wrrdy has a combinatorial path from rdvld when the internal
// buffer is full, matching the standard skid-buffer backpressure topology.
// Set REGISTER_READY=1 to make wrrdy depend only on registered occupancy.
// This removes the rdvld -> wrrdy path at the cost of one write-side bubble
// when a full skid buffer is drained.
//
// Set GATE_WRITES_ON_RESET=0 for flush/reset domains where a same-cycle stale
// write is harmless because valid/counter state is cleared.  This keeps reset
// out of the internal RAM write-enable path.
//
// Set PREWRITE_BUFFER=1 to remove upstream valid from the internal payload
// write enable. Unowned slots may then be overwritten speculatively; queue
// ownership, handshakes and latency are unchanged. This increases switching.
// The output payload also captures whenever its slot is available, without
// waiting for valid/flush; the output-valid state remains authoritative.
//
// Supported range: DEPTH >= 2.
//
module lmskid
  #(
    parameter WIDTH = 1,
    parameter DEPTH = 2,  // total entries (>= 2); DEPTH=2 = 1 output FF + 1 skid slot
    parameter bit REGISTER_READY = 1'b0,
    parameter bit GATE_WRITES_ON_RESET = 1'b1,
    parameter bit PREWRITE_BUFFER = 1'b0
    )
   (
    output logic [WIDTH-1:0] dout,
    output logic         rdrdy,
    input logic          rdvld,
    input logic [WIDTH-1:0]  din,
    input logic          wrvld,
    output logic         wrrdy,
    input logic          clk,
    input logic          rst
    );

    // -----------------------------------------------------------------------
    // Internal circular buffer: capacity is DEPTH-1 entries. Prewrite mode
    // reserves an additional physical slot when ready can depend on a same-
    // cycle drain. REGISTER_READY forbids writes while the buffer is full,
    // so buf_wr already points outside all owned entries whenever ready is
    // asserted and needs no spare slot.
    // Invalid DEPTH values use safe fallback sizes so elaboration reaches the
    // fatal check below instead of creating invalid array ranges.
    // PTR_W is sized to represent indices 0..BUF_SZ-1.  For BUF_SZ=1 we
    // force PTR_W=1 (since $clog2(1)=0 in most tools); the wrap-back
    // condition (ptr == 0) then always fires, keeping the pointer at 0.
    // -----------------------------------------------------------------------
    localparam int unsigned BUF_CAPACITY = (DEPTH < 2) ? 1 : DEPTH - 1;
    localparam int unsigned BUF_SZ = BUF_CAPACITY +
        ((PREWRITE_BUFFER && !REGISTER_READY) ? 1 : 0);
    // Count only internal owned entries, not the output or spare physical slot.
    localparam int unsigned CNT_W  = $clog2(BUF_CAPACITY + 1);
    localparam int unsigned PTR_W  = (BUF_SZ <= 1) ? 1 : $clog2(BUF_SZ);

    initial begin
        if (DEPTH < 2) begin
            $fatal(1, "lmskid DEPTH must be >= 2");
        end
    end

    logic [WIDTH-1:0]  mem     [0:BUF_SZ-1];
    logic [CNT_W-1:0]  buf_cnt;
    logic [PTR_W-1:0]  buf_wr;
    logic [PTR_W-1:0]  buf_rd;

    // Modular-increment helper for circular pointer.
    function automatic logic [PTR_W-1:0] ptr_incr(input logic [PTR_W-1:0] p);
        return (p == PTR_W'(BUF_SZ - 1)) ? '0 : p + PTR_W'(1);
    endfunction

    // -----------------------------------------------------------------------
    // Output register — the sole driver of dout and rdrdy.
    // -----------------------------------------------------------------------
    logic             out_vld;
    logic [WIDTH-1:0] out_data;

    assign dout  = out_data;
    assign rdrdy = out_vld;

    // -----------------------------------------------------------------------
    // Combinatorial control (all computed from registered state + inputs).
    // -----------------------------------------------------------------------
    wire buf_empty = (buf_cnt == '0);
    wire buf_full  = (buf_cnt == CNT_W'(BUF_CAPACITY));

    // out_rdy: output register can accept a new entry this cycle.
    wire out_rdy = ~out_vld | rdvld;

    // wr_fire: upstream write is accepted only on ready/valid handshake.
    wire wr_fire = wrvld & wrrdy;

    // bypass: din goes directly to the output register when the internal
    //   buffer is empty and the output register is ready.
    wire bypass = wr_fire & buf_empty & out_rdy;

    // buf_wr_en: write din into the internal buffer (all non-bypass writes).
    wire buf_wr_en = wr_fire & ~bypass;

    // buf_rd_en: transfer the oldest buffer entry to the output register.
    wire buf_rd_en = ~buf_empty & out_rdy;

    // wrrdy: upstream can write if the internal skid buffer has room.
    //   Default mode also accepts when buf_full but out_rdy, allowing a
    //   simultaneous read/write of the buffer.
    //   REGISTER_READY mode intentionally blocks that same-cycle write so
    //   wrrdy has no combinatorial dependency on rdvld.
    assign wrrdy = REGISTER_READY ? ~buf_full : (~buf_full | out_rdy);

    // The registered-full gate or the spare physical slot keeps speculative
    // writes outside owned entries without a late wrvld payload enable.
    // Ownership advances only on buf_wr_en; accepted capacity is unchanged.
    wire mem_wr_en = PREWRITE_BUFFER ? wrrdy : buf_wr_en;

    // -----------------------------------------------------------------------
    // Sequential update.
    // -----------------------------------------------------------------------
    always_ff @(posedge clk) begin
        if (rst) begin
            out_vld <= 1'b0;
            buf_cnt <= '0;
            buf_wr  <= '0;
            buf_rd  <= '0;
        end else begin
            // --- Output register ---
            // Priority: fill from buffer > bypass from din > drain to empty.
            if (out_rdy) begin
                if (buf_rd_en) begin
                    out_vld  <= 1'b1;
                end else if (bypass) begin
                    out_vld  <= 1'b1;
                end else begin
                    out_vld  <= 1'b0;
                end
            end
            // else: out FF stalled, hold current value.

            // --- Internal buffer write ---
            if (buf_wr_en) begin
                buf_wr <= ptr_incr(buf_wr);
            end

            // --- Internal buffer read (advance oldest entry to output FF) ---
            if (buf_rd_en) begin
                buf_rd <= ptr_incr(buf_rd);
            end

            // --- Internal buffer occupancy counter ---
            if      (buf_wr_en & ~buf_rd_en) buf_cnt <= buf_cnt + CNT_W'(1);
            else if (~buf_wr_en &  buf_rd_en) buf_cnt <= buf_cnt - CNT_W'(1);
        end
    end

    generate
        if (PREWRITE_BUFFER) begin : gen_prewrite_output
            // An available output slot owns no data that must be preserved.
            // Keep late valid/flush decisions on ownership, not payload enable.
            always_ff @(posedge clk) begin
                if (out_rdy)
                    out_data <= buf_empty ? din : mem[buf_rd];
            end
        end else begin : gen_normal_output
            always_ff @(posedge clk) begin
                if (!rst && out_rdy) begin
                    if (buf_rd_en) out_data <= mem[buf_rd];
                    else if (bypass) out_data <= din;
                end
            end
        end
        if (GATE_WRITES_ON_RESET) begin : gen_reset_gated_mem_write
            always_ff @(posedge clk) begin
                if (!rst && mem_wr_en)
                    mem[buf_wr] <= din;
            end
        end else begin : gen_reset_independent_mem_write
            always_ff @(posedge clk) begin
                if (mem_wr_en)
                    mem[buf_wr] <= din;
            end
        end
    endgenerate

endmodule // lmskid

// Two-entry FIFO. Read and write positions carry a wrap bit, so the
// payload stays in its original slot until consumed by the reader.
module lmskid_slots #(parameter int WIDTH = 1) (
    output logic [WIDTH-1:0] dout,
    output logic             rdrdy,
    input  logic             rdvld,
    input  logic [WIDTH-1:0] din,
    input  logic             wrvld,
    output logic             wrrdy,
    input  logic             clk,
    input  logic             rst
);
    logic [1:0] read_pos, write_pos;
    logic [WIDTH-1:0] payload [2];

    assign rdrdy = read_pos != write_pos;
    assign wrrdy = read_pos != (write_pos ^ 2'b10);
    assign dout = payload[read_pos[0]];

    always_ff @(posedge clk) begin
        if (rst) begin
            read_pos <= '0;
            write_pos <= '0;
        end else begin
            if (rdrdy && rdvld) read_pos <= read_pos + 2'd1;
            if (wrrdy && wrvld) write_pos <= write_pos + 2'd1;
        end
    end

    // Ready already guarantees that the write position is unowned. Late
    // valid and flush affect ownership only, including on a full queue.
    for (genvar slot = 0; slot < 2; slot++) begin : gen_slot
        always_ff @(posedge clk) begin
            if (wrrdy && write_pos[0] == 1'(slot)) payload[slot] <= din;
        end
    end
endmodule

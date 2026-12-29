// obi_cut — OBI A-channel register slice (timing cut)
//
// Inserts a 1-deep register stage in the OBI A-channel to break
// combinatorial timing paths between peripheral logic (gnt, address
// decoding) and the CPU-side OBI bus.
//
// Architecture:
//   Subordinate (sbr) side — receives requests from the CPU (pre-cut)
//   Manager     (mgr) side — drives peripherals with registered requests
//
//   A-channel: 1-deep buffer register (a_buf).
//     sbr_resp.gnt = ~a_buf_valid | mgr_resp.gnt
//     - When buffer is empty (a_buf_valid=0): gnt=1, CPU gets immediate grant
//       with NO combinatorial path through peripheral logic.
//     - When buffer is full (a_buf_valid=1): gnt=mgr_resp.gnt, CPU is stalled
//       until the peripheral grants the buffered request.
//
//   R-channel: passthrough (caller may also construct rvalid externally).
//
// Latency effect:
//   - IDLE path (buffer empty): gnt fires immediately (cycle 0, from register)
//   - Peripheral sees request 1 cycle after CPU issues it
//   - rvalid latency increases by 1 cycle relative to without this cut
//
// Usage in lm_fpga_top:
//   Only SRAM bypasses this cut.  All MMIO peripherals (BootROM, UART, GPIO,
//   LCD SPI, SPI Flash XIP) are driven from mgr_req (registered).
//   The caller constructs obi_resp.rvalid externally using mmio_mgr_accepted.

`include "obi_pkg.sv"

module obi_cut (
    input  logic               clk,
    input  logic               rst,

    // Subordinate side — connected to the CPU OBI master (pre-cut)
    input  obi_pkg::obi_req_t  sbr_req,
    output obi_pkg::obi_resp_t sbr_resp,

    // Manager side — drives peripherals with registered (stable) address
    output obi_pkg::obi_req_t  mgr_req,
    input  obi_pkg::obi_resp_t mgr_resp
);

    // ---------------------------------------------------------------
    // A-channel: 1-deep register buffer
    // ---------------------------------------------------------------
    logic            a_buf_valid;
    obi_pkg::obi_a_t a_buf;

    always_ff @(posedge clk or posedge rst) begin
        if (rst) begin
            a_buf_valid <= 1'b0;
            a_buf       <= '0;
        end else if (~a_buf_valid | mgr_resp.gnt) begin
            // Load new request when buffer is empty OR peripheral just granted
            // (buffer can be replaced atomically as it releases).
            a_buf_valid <= sbr_req.req & sbr_resp.gnt;
            a_buf       <= sbr_req.a;
        end
    end

    assign mgr_req.req  = a_buf_valid;
    assign mgr_req.a    = a_buf;

    // gnt: immediate from register — no combinatorial peripheral path when idle
    assign sbr_resp.gnt = ~a_buf_valid | mgr_resp.gnt;

    // ---------------------------------------------------------------
    // R-channel: passthrough
    // Note: lm_fpga_top constructs rvalid/rdata externally using
    //       mmio_mgr_accepted, so mgr_resp.rvalid is typically 0.
    // ---------------------------------------------------------------
    assign sbr_resp.rvalid = mgr_resp.rvalid;
    assign sbr_resp.rdata  = mgr_resp.rdata;
    assign sbr_resp.err    = mgr_resp.err;

endmodule

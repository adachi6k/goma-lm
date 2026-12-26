`include "LMtop_pkg.sv"

// RV32A word AMO read-modify-write sequencer.
//
// The caller must connect lock_req/lock_gnt to an exclusion mechanism that
// drains older traffic and prevents other masters from accessing the target
// memory while the lock is held.  The lock remains asserted through the write
// response, so the externally visible operation is indivisible.
//
// A mem_rvalid response must correspond to an earlier mem_req && mem_ready
// acceptance.  Returning a response for a newly accepted request in the same
// cycle is not supported.  mem_rvalid covers both read data and write
// completion; mem_error is valid only with mem_rvalid.
module amo_unit (
    input  logic        clk,
    input  logic        rst,

    input  logic        start,
    input  logic [4:0]  funct5,
    input  logic [31:0] addr,
    input  logic [31:0] operand,
    input  logic        sc_reservation,
    output logic        busy,
    output logic        done,
    output logic        fault,
    output logic [31:0] result,
    output logic        lr_done,
    output logic        sc_done,
    output logic        ex_sc_consume,

    output logic lock_req,
    input  logic lock_gnt,

    output logic        mem_req,
    output logic        mem_write,
    output logic [31:0] mem_addr,
    output logic [3:0]  mem_strb,
    output logic [31:0] mem_wdata,
    input  logic        mem_ready,   // request accepted (mem_req && mem_ready)
    input  logic        mem_rvalid,  // read data / write completion response
    input  logic        mem_error,   // access error (valid only with mem_rvalid)
    input  logic [31:0] mem_rdata
);
    typedef enum logic [2:0] {
        IDLE,
        WAIT_LOCK,
        SC_CHECK,
        READ_REQ,
        READ_RESP,
        WRITE_REQ,
        WRITE_RESP,
        COMPLETE
    } state_e;

    state_e nn_state;
    logic [4:0]  nn_op_q;
    logic [31:0] nn_addr_q;
    logic [31:0] nn_operand_q;
    logic [31:0] nn_old_q;
    logic [31:0] nn_updated;
    logic        nn_fault_q;
    logic        nn_is_lr;
    logic        nn_is_sc;

    localparam logic [31:0] SC_SUCCESS = 32'd0;
    localparam logic [31:0] SC_FAILURE = 32'd1;
    localparam logic [3:0] WORD_STRB = 4'b1111;

    assign nn_is_lr = nn_op_q == LMtop_pkg::AMO_OP_LR;
    assign nn_is_sc = nn_op_q == LMtop_pkg::AMO_OP_SC;

    always_comb begin
        unique case (nn_op_q)
            LMtop_pkg::AMO_OP_ADD:  nn_updated = nn_old_q + nn_operand_q;
            LMtop_pkg::AMO_OP_SWAP: nn_updated = nn_operand_q;
            LMtop_pkg::AMO_OP_SC:   nn_updated = nn_operand_q;
            LMtop_pkg::AMO_OP_XOR:  nn_updated = nn_old_q ^ nn_operand_q;
            LMtop_pkg::AMO_OP_OR:   nn_updated = nn_old_q | nn_operand_q;
            LMtop_pkg::AMO_OP_AND:  nn_updated = nn_old_q & nn_operand_q;
            LMtop_pkg::AMO_OP_MIN:
                nn_updated = ($signed(nn_old_q) < $signed(nn_operand_q)) ? nn_old_q : nn_operand_q;
            LMtop_pkg::AMO_OP_MAX:
                nn_updated = ($signed(nn_old_q) > $signed(nn_operand_q)) ? nn_old_q : nn_operand_q;
            LMtop_pkg::AMO_OP_MINU: nn_updated = (nn_old_q < nn_operand_q) ? nn_old_q : nn_operand_q;
            LMtop_pkg::AMO_OP_MAXU: nn_updated = (nn_old_q > nn_operand_q) ? nn_old_q : nn_operand_q;
            default:  nn_updated = nn_old_q;
        endcase
    end

    assign busy          = nn_state != IDLE;
    assign done          = nn_state == COMPLETE;
    assign fault         = done & nn_fault_q;
    assign result        = nn_old_q;
    assign lr_done       = done && !nn_fault_q && nn_is_lr;
    assign sc_done       = done && nn_is_sc;
    assign ex_sc_consume = (nn_state == SC_CHECK) && lock_gnt && nn_is_sc;
    assign lock_req      = (nn_state != IDLE) && (nn_state != COMPLETE);
    assign mem_req       = (nn_state == READ_REQ) || (nn_state == WRITE_REQ);
    assign mem_write     = nn_state == WRITE_REQ;
    assign mem_addr      = nn_addr_q;
    assign mem_strb      = WORD_STRB;
    assign mem_wdata     = nn_updated;

    always_ff @(posedge clk) begin
        if (rst) begin
            nn_state     <= IDLE;
            nn_op_q      <= '0;
            nn_addr_q    <= '0;
            nn_operand_q <= '0;
            nn_old_q     <= '0;
            nn_fault_q   <= 1'b0;
        end else begin
            unique case (nn_state)
                IDLE: begin
                    if (start) begin
                        nn_op_q      <= funct5;
                        nn_addr_q    <= addr;
                        nn_operand_q <= operand;
                        nn_old_q     <= '0;
                        nn_fault_q   <= 1'b0;
                        nn_state     <= WAIT_LOCK;
                    end
                end
                WAIT_LOCK: begin
                    if (lock_gnt) begin
                        if (nn_is_sc) begin
                            nn_state <= SC_CHECK;
                        end else begin
                            nn_state <= READ_REQ;
                        end
                    end
                end
                SC_CHECK: begin
                    // Keep exclusion while the monitor reflects captured
                    // write events. Never decide using a pre-grant snapshot.
                    if (lock_gnt) begin
                        nn_old_q <= sc_reservation ? SC_SUCCESS : SC_FAILURE;
                        nn_state <= sc_reservation ? WRITE_REQ : COMPLETE;
                    end
                end
                READ_REQ:  if (mem_ready) nn_state <= READ_RESP;
                READ_RESP: begin
                    if (mem_rvalid) begin
                        if (mem_error) begin
                            nn_fault_q <= 1'b1;
                            nn_state   <= COMPLETE;
                        end else begin
                            nn_old_q <= mem_rdata;
                            nn_state <= nn_is_lr ? COMPLETE : WRITE_REQ;
                        end
                    end
                end
                WRITE_REQ:  if (mem_ready) nn_state <= WRITE_RESP;
                WRITE_RESP: begin
                    if (mem_rvalid) begin
                        nn_fault_q <= mem_error;
                        nn_state   <= COMPLETE;
                    end
                end
                COMPLETE: nn_state <= IDLE;
                default: nn_state <= IDLE;
            endcase
        end
    end

`ifndef SYNTHESIS
    always_ff @(posedge clk) begin
        if (!rst && (nn_state == IDLE) && start) begin
            assert (LMtop_pkg::amo_op_supported(funct5))
                else $fatal(1, "unsupported AMO funct5: %05b", funct5);
        end
    end
`endif
endmodule

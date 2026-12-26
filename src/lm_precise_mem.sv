`ifndef LM_PRECISE_MEM_SV
`define LM_PRECISE_MEM_SV
`include "LMtop_pkg.sv"

// One irrevocable, aligned LD/ST transaction. The caller drains older work and
// checks permissions before start, then retains the instruction until done.
// Completion is a held packet, not an architectural writeback or retirement.
module lm_precise_mem (
    input logic clk,
    input logic rst,
    input logic start,
    input logic consume,
    input logic [31:0] addr,
    input logic [31:0] wdata,
    input logic [2:0] funct3,
    input logic write,
    output logic busy,
    output logic done,
    output logic fault,
    output logic [31:0] rdata,
    output logic mem_req,
    input logic mem_ready,
    output logic [31:0] mem_addr,
    output logic [31:0] mem_wdata,
    output logic [3:0] mem_strb,
    output logic mem_write,
    input logic mem_rvalid,
    input logic [31:0] mem_rdata,
    input logic mem_error
);
    typedef enum logic [1:0] {Idle, Request, Response, Complete} state_e;
    state_e nn_state;
    logic [31:0] nn_addr;
    logic [31:0] nn_wdata;
    logic [2:0] nn_funct3;
    logic nn_write;
    logic [31:0] nn_result;
    logic nn_fault;

    assign busy = nn_state != Idle;
    assign done = nn_state == Complete;
    assign fault = nn_fault;
    assign rdata = nn_result;
    assign mem_req = (nn_state == Request) && !rst;
    assign mem_addr = nn_addr;
    assign mem_wdata = nn_wdata;
    assign mem_write = nn_write;
    assign mem_strb = (nn_funct3[1:0] == 0 ? 4'b0001 :
                       nn_funct3[1:0] == 1 ? 4'b0011 : 4'b1111) << nn_addr[1:0];

    always_ff @(posedge clk) begin
        if (rst) begin
            nn_state <= Idle;
            nn_addr <= '0;
            nn_wdata <= '0;
            nn_funct3 <= '0;
            nn_write <= 1'b0;
            nn_result <= '0;
            nn_fault <= 1'b0;
        end else begin
            case (nn_state)
                Idle: if (start) begin
                    nn_addr <= addr;
                    nn_wdata <= wdata << {addr[1:0], 3'b0};
                    nn_funct3 <= funct3;
                    nn_write <= write;
                    nn_fault <= 1'b0;
                    nn_state <= Request;
                end
                Request: if (mem_ready) nn_state <= Response;
                Response: if (mem_rvalid) begin
                    nn_fault <= mem_error;
                    nn_result <= LMtop_pkg::load_extend(mem_rdata, nn_addr, nn_funct3);
                    nn_state <= Complete;
                end
                Complete: if (consume) nn_state <= Idle;
                default: nn_state <= Idle;
            endcase
        end
    end

`ifndef SYNTHESIS
    always_ff @(posedge clk) begin
        if (!rst) begin
            assert (!start || nn_state == Idle) else $fatal(1, "precise memory duplicate start");
            assert (!consume || done) else $fatal(1, "precise memory consumed before completion");
            assert (!mem_rvalid || nn_state == Response)
                else $fatal(1, "precise memory response without accepted owner");
        end
    end
    request_stable: assert property (@(posedge clk) disable iff (rst)
        mem_req && !mem_ready |=> mem_req && $stable({mem_addr, mem_wdata, mem_strb, mem_write}));
    completion_stable: assert property (@(posedge clk) disable iff (rst)
        done && !consume |=> done && $stable({rdata, fault}));
`endif
endmodule
`endif

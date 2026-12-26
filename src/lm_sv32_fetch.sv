`ifndef LM_SV32_FETCH_SV
`define LM_SV32_FETCH_SV
// IFU owns the PC/generation; this adapter owns translation then the physical
// fetch gate. Every admitted fetch produces one response, including cancelled
// owners (local NOP). IFU rejects responses from superseded generations.
module lm_sv32_fetch (
    input logic clk,
    input logic rst,
    input logic stop_new,
    input logic cancel,
    input logic if_req,
    output logic if_ready,
    input logic [1:0] if_privilege,
    output logic if_valid,
    output logic [31:0] if_data,
    output logic if_error,
    output logic if_page_fault,
    output logic busy,
    output logic translate_req,
    input logic translate_ready,
    input logic translate_valid,
    output logic translate_consume,
    input logic translate_page_fault,
    input logic translate_access_fault,
    input logic translate_cancelled,
    output logic physical_req,
    input logic physical_ready,
    output logic [1:0] physical_privilege,
    input logic physical_valid,
    input logic [31:0] physical_data,
    input logic physical_error
);
    typedef enum logic [1:0] {Idle, Translate, Physical, LocalResponse} state_e;
    state_e nn_state;
    logic nn_cancelled, nn_error, nn_page_fault;
    wire nn_discard = nn_cancelled || cancel || translate_cancelled;
    wire nn_local = nn_discard || translate_page_fault || translate_access_fault;
    wire nn_owned_local = nn_cancelled || translate_cancelled ||
                          translate_page_fault || translate_access_fault;
    assign busy = nn_state != Idle;
    assign if_ready = nn_state == Idle && translate_ready && !stop_new && !cancel && !rst;
    assign translate_req = nn_state == Idle && if_req && !stop_new && !cancel && !rst;
    assign translate_consume = nn_state == Translate && translate_valid && (nn_local || physical_ready);
    // Only registered translation/owner state qualifies this internal PMP
    // request. A same-edge cancel may still acquire the physical gate; that
    // gate must capture cancel on acceptance and return a drained local reply.
    // This removes the branch/IRQ cancellation cone from PMP arbitration.
    assign physical_req = nn_state == Translate && translate_valid && !nn_owned_local && !rst;
    assign if_valid = !rst && (nn_state == LocalResponse || (nn_state == Physical && physical_valid));
    assign if_data = nn_state == LocalResponse ? 32'h00000013 : physical_data;
    assign if_error = if_valid && !nn_cancelled && !cancel &&
                      (nn_state == LocalResponse ? nn_error : physical_error);
    assign if_page_fault = if_valid && nn_state == LocalResponse && nn_page_fault &&
                           !nn_cancelled && !cancel;
    always_ff @(posedge clk) begin
        if (rst) begin
            nn_state <= Idle;
            nn_cancelled <= 1'b0;
        end else begin
            if (nn_state != Idle && cancel) nn_cancelled <= 1'b1;
            case (nn_state)
                Idle: if (if_req && if_ready) begin
                    physical_privilege <= if_privilege;
                    nn_cancelled <= 1'b0;
                    nn_error <= 1'b0;
                    nn_page_fault <= 1'b0;
                    nn_state <= Translate;
                end
                Translate: if (translate_valid) begin
                    // An accepted gate owns a response even when cancellation
                    // arrives on this edge. Never also produce a local reply.
                    if (physical_req && physical_ready) nn_state <= Physical;
                    else if (nn_local) begin
                        nn_error <= !nn_discard && (translate_page_fault || translate_access_fault);
                        nn_page_fault <= !nn_discard && translate_page_fault;
                        nn_state <= LocalResponse;
                    end
                end
                Physical: if (physical_valid) nn_state <= Idle;
                LocalResponse: nn_state <= Idle;
                default: nn_state <= Idle;
            endcase
        end
    end
`ifndef SYNTHESIS
    physical_reply_owned: assert property (@(posedge clk) disable iff (rst)
        physical_valid |-> nn_state == Physical);
    translation_owned: assert property (@(posedge clk) disable iff (rst)
        translate_valid |-> nn_state == Translate);
    page_fault_is_error: assert property (@(posedge clk) disable iff (rst) if_page_fault |-> if_error);
`endif
endmodule

`endif

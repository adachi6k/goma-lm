// Single-hart RV32A load-reservation monitor (word granularity).
module reservation_monitor (
    input  logic        clk,
    input  logic        rst,
    input  logic        set_valid,
    input  logic [31:0] set_addr,
    input  logic        clear_all,
    input  logic        ex_sc_consume,
    input  logic        write_valid,
    input  logic [31:0] write_addr,
    input  logic [ 3:0] write_strb,
    input  logic [31:0] check_addr,
    output logic        match
);
    logic        valid_q;
    logic [29:0] word_q;
    logic        nn_write_conflict;
    logic        nn_event_set_q, nn_event_clear_q, nn_event_write_q;
    logic [29:0] nn_event_set_word_q, nn_event_write_word_q;
    logic        nn_visible_valid;
    logic [29:0] nn_visible_word;

    // Stage the complete ordered event, not just the write: a delayed write
    // must not invalidate a newer LR. Conflict retains the original priority
    // and compares against the reservation before that event's LR update.
    // An inactive reservation address must not veto a new LR.
    assign nn_write_conflict = valid_q && nn_event_write_q && (word_q == nn_event_write_word_q);
    assign nn_visible_word = nn_event_set_q ? nn_event_set_word_q : word_q;
    assign nn_visible_valid = (valid_q || nn_event_set_q) &&
                           !nn_event_clear_q && !nn_write_conflict;
    // No combinational bypass from a newly arriving write. Consumers must
    // drain/lock writers and sample after the event capture (SC_CHECK).
    // Flush remains an immediate veto; SC consumption is visible after edge.
    assign match = nn_visible_valid && (nn_visible_word == check_addr[31:2]) && !clear_all;

    always_ff @(posedge clk) begin
        if (rst) begin
            valid_q <= 1'b0;
            word_q  <= '0;
            nn_event_set_q <= 1'b0;
            nn_event_clear_q <= 1'b0;
            nn_event_write_q <= 1'b0;
        end else begin
            valid_q <= nn_visible_valid;
            word_q <= nn_visible_word;
            nn_event_set_q <= set_valid;
            nn_event_clear_q <= clear_all || ex_sc_consume;
            nn_event_write_q <= write_valid && (write_strb != 4'b0000);
        end
    end

    // Payload is observed only when its resettable event-valid bit is set.
    // Avoid distributing reset to these address registers; capture remains
    // unconditional so the write acceptance path does not become an enable.
    always_ff @(posedge clk) begin
        nn_event_set_word_q <= set_addr[31:2];
        nn_event_write_word_q <= write_addr[31:2];
    end
endmodule

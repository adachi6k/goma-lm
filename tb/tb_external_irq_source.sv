// Directed CPU tests reuse the CLINT comparator as a controllable external
// interrupt level. This is a test fixture, not a platform interrupt controller.
`ifndef TB_EXTERNAL_IRQ_SOURCE_SV
`define TB_EXTERNAL_IRQ_SOURCE_SV
module tb_external_irq_source (
    input  logic clk,
    input  logic rst,
    input  logic mm_irq_candidate,
    input  logic timer_irq,
    output logic core_timer_irq,
    output logic core_external_irq
);
    bit external_only;
    bit external_also;
    bit swap_timer_to_external;
    bit swap_external_to_timer;
    logic swapped;
    initial begin
        external_only = $test$plusargs("TIMER_AS_EXTERNAL_IRQ");
        external_also = $test$plusargs("TIMER_ALSO_EXTERNAL_IRQ");
        swap_timer_to_external = $test$plusargs("SWAP_TIMER_TO_EXTERNAL_IRQ");
        swap_external_to_timer = $test$plusargs("SWAP_EXTERNAL_TO_TIMER_IRQ");
    end
    always_ff @(posedge clk) begin
        if (rst) swapped <= 1'b0;
        else if (mm_irq_candidate && (swap_timer_to_external | swap_external_to_timer))
            swapped <= 1'b1;
    end
    assign core_timer_irq = timer_irq & ~external_only &
        ~(swap_external_to_timer & ~swapped) & ~(swap_timer_to_external & swapped);
    assign core_external_irq = timer_irq & (external_only | external_also |
        (swap_external_to_timer & ~swapped) | (swap_timer_to_external & swapped));
    final begin
        if ((swap_timer_to_external | swap_external_to_timer) && !swapped)
            $fatal(1, "external IRQ source swap did not reach an MM candidate");
    end
endmodule
`endif

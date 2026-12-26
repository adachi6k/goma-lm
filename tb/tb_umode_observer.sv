`ifndef TB_UMODE_OBSERVER_SV
`define TB_UMODE_OBSERVER_SV

// Passive retirement evidence; core configuration is not execution privilege.
module tb_umode_observer (
    input logic clk,
    input logic rst,
    input logic retire_valid,
    input logic [1:0] exec_priv,
    input logic debug_mode
);
    longint unsigned nn_retired_user = 0;
    longint unsigned nn_retired_machine = 0;
    longint unsigned nn_retired_supervisor = 0;
    bit nn_report = 0;

    initial nn_report = $test$plusargs("REPORT_UMODE");

    always @(posedge clk) begin
        if (rst) begin
            nn_retired_user = 0;
            nn_retired_machine = 0;
            nn_retired_supervisor = 0;
        end else if (retire_valid && !debug_mode) begin
            case (exec_priv)
                0: nn_retired_user++;
                1: nn_retired_supervisor++;
                3: nn_retired_machine++;
                default: $fatal(1, "PRIVILEGE_OBSERVER: reserved execution privilege");
            endcase
        end
    end

    final begin
        if (nn_report) begin
            $display("UMODE_OBSERVATION: retired_u=%0d retired_m=%0d",
                     nn_retired_user, nn_retired_machine);
            $display("SMODE_OBSERVATION: retired_s=%0d", nn_retired_supervisor);
        end
    end
endmodule

`endif

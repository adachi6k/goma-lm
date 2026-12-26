`ifndef LM_BRANCH_TARGET_SV
`define LM_BRANCH_TARGET_SV

// One enabled register boundary, like the original resolved-target register.
// ID computes byte sums independently; EX adds each selected carry locally.
// All pieces belong to the same EX owner and use the same update enable.
module lm_branch_target (
    input wire clk,
    input wire en,
    input wire [31:0] base,
    input wire [31:0] offset,
    output wire [31:0] target
);
    logic [3:0][8:0] nn_zero;
    logic [3:0] nn_propagate;
    wire [3:0] nn_carry;
    assign nn_carry[0] = 1'b0;
    assign nn_carry[1] = nn_zero[0][8];
    assign nn_carry[2] = nn_zero[1][8] | (nn_propagate[1] & nn_zero[0][8]);
    assign nn_carry[3] = nn_zero[2][8] | (nn_propagate[2] & nn_zero[1][8]) |
                        (nn_propagate[2] & nn_propagate[1] & nn_zero[0][8]);
    wire [31:0] nn_sum;
    for (genvar octet = 0; octet < 4; octet++) begin : gen_octet
        always_ff @(posedge clk) begin
            if (en) begin
                nn_zero[octet] <= {1'b0, base[octet*8 +: 8]} +
                                  {1'b0, offset[octet*8 +: 8]};
                nn_propagate[octet] <= &(base[octet*8 +: 8] | offset[octet*8 +: 8]);
            end
        end
        assign nn_sum[octet*8 +: 8] = nn_zero[octet][7:0] + {7'b0, nn_carry[octet]};
    end
    assign target = {nn_sum[31:1], 1'b0};
endmodule
`endif

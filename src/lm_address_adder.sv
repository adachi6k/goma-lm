`ifndef LM_ADDRESS_ADDER_SV
`define LM_ADDRESS_ADDER_SV

// Address adders follow the late register bypass. Compute byte sums in
// parallel, then select their carry-in without a 32-bit serial carry path.
// Pure modulo-2^32 addition: no new state, instruction latency or RF changes.
module lm_address_adder #(parameter bit CARRY_SELECT = 1'b1) (
    input wire [31:0] a,
    input wire [31:0] b,
    output wire [31:0] sum
);
    if (!CARRY_SELECT) begin : gen_direct
        assign sum = a + b;
    end else begin : gen_carry_select
        (* syn_keep = 1 *) wire [3:0][8:0] sum_zero;
        (* syn_keep = 1 *) wire [3:0][8:0] sum_one;
        (* syn_keep = 1 *) wire [3:0] propagate;
        wire [3:0] carry;
        assign carry[0] = 1'b0;
        assign carry[1] = sum_zero[0][8];
        assign carry[2] = sum_zero[1][8] | (propagate[1] & sum_zero[0][8]);
        assign carry[3] = sum_zero[2][8] | (propagate[2] & sum_zero[1][8]) |
                         (propagate[2] & propagate[1] & sum_zero[0][8]);
        for (genvar octet = 0; octet < 4; octet++) begin : gen_octet
            assign sum_zero[octet] = {1'b0, a[octet*8 +: 8]} +
                                      {1'b0, b[octet*8 +: 8]};
            assign sum_one[octet] = {1'b0, a[octet*8 +: 8]} +
                                     {1'b0, b[octet*8 +: 8]} + 9'd1;
            assign propagate[octet] = &(a[octet*8 +: 8] | b[octet*8 +: 8]);
            assign sum[octet*8 +: 8] = carry[octet] ? sum_one[octet][7:0] :
                                                               sum_zero[octet][7:0];
        end
    end
endmodule

`endif

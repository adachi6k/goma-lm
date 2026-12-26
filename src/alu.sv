module alu #(parameter bit CHUNKED_COMPARE = 1'b0)
    (
     output logic [31:0] ex_aldata,
     output logic [31:0] ex_result_adder,
     input logic [31:0]  ex_aop,
     input logic [31:0]  ex_bop,
     input logic [2:0]   ex_funct3,
     input logic         ex_subsra
     );

    logic [31:0]         ex_result_shftl;
    logic [31:0]         ex_result_shftr;
    logic [31:0]         ex_result_shftrl;
    logic [31:0]         ex_result_shftra;
    logic [31:0]         ex_result_slt;
    logic [31:0]         ex_result_sltu;
    logic [31:0]         ex_result_lgxor;
    logic [31:0]         ex_result_lgand;
    logic [31:0]         ex_result_lgor;

    /* verilator lint_off WIDTH */
    assign ex_result_adder = ex_aop + (ex_bop ^ {32{ex_subsra}}) + ex_subsra;
    /* verilator lint_on WIDTH */
    assign ex_result_shftl =  ex_aop << ex_bop[4:0];

    assign ex_result_shftrl =  (ex_aop >> ex_bop[4:0]);
    assign ex_result_shftra =  ($signed(ex_aop) >>> ex_bop[4:0]);
    assign ex_result_shftr =  ex_subsra ? ex_result_shftra : ex_result_shftrl;
//    assign ex_result_shftr =  ex_subsra ? ($signed(ex_aop) >>> ex_bop[4:0]) : (ex_aop >> ex_bop[4:0]);

    if (CHUNKED_COMPARE) begin : gen_chunked_compare
        logic nn_signed_lt, nn_unsigned_lt;
        // Share the branch comparator's short lexicographic LUT tree.
        lm_compare32 #(.LUT_COMPARE(1'b1)) compare_operands (
            .ex_a(ex_aop), .ex_b(ex_bop), .ex_equal(),
            .ex_signed_lt(nn_signed_lt), .ex_unsigned_lt(nn_unsigned_lt));
        assign ex_result_slt = {31'b0, nn_signed_lt};
        assign ex_result_sltu = {31'b0, nn_unsigned_lt};
    end else begin : gen_direct_compare
        assign ex_result_slt   = ($signed(ex_aop) <  $signed(ex_bop)) ? 32'h00000001 : 32'h00000000;
        assign ex_result_sltu  = (ex_aop <  ex_bop) ? 32'h00000001 : 32'h00000000;
    end
    assign ex_result_lgxor =  ex_aop ^  ex_bop;
    assign ex_result_lgor  =  ex_aop |  ex_bop;
    assign ex_result_lgand =  ex_aop &  ex_bop;

    always_comb begin
        case (ex_funct3[2:0])
            3'd0:    ex_aldata = ex_result_adder;
            3'd1:    ex_aldata = ex_result_shftl;
            3'd2:    ex_aldata = ex_result_slt;
            3'd3:    ex_aldata = ex_result_sltu;
            3'd4:    ex_aldata = ex_result_lgxor;
            3'd5:    ex_aldata = ex_result_shftr;
            3'd6:    ex_aldata = ex_result_lgor;
            3'd7:    ex_aldata = ex_result_lgand;
            default: ex_aldata = 32'hdeadbeef;
        endcase // case (ex_funct3[2:0])
    end

endmodule // alu

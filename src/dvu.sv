module dvu
    (
     // EX stage control
     output logic        ea_dvbusy,     // divider busy (stall upstream)
     input logic         ea_dvinstvld,  // divide instruction valid
     input logic [4:0]   ea_dvdst,      // destination register index
     input logic [31:0]  ea_aop,        // operand A (dividend)
     input logic [31:0]  ea_bop,        // operand B (divisor)
     input logic [2:0]   ea_funct3,     // funct3: div/divu/rem/remu

     // Result outputs (to writeback)
     output logic        ex_dvdonePPP,  // done in 3 cycles (pre-pre-pre)
     output logic        ex_dvdonePP,   // done in 2 cycles (pre-pre)
     output logic        ex_dvdoneP,    // done in 1 cycle (pre)
     output logic        ex_dvdone,     // done this cycle
     output logic [4:0]  ex_dvdst,      // result destination register
     output logic [31:0] ex_dvdata,     // result data (quotient or remainder)

     input logic         clk,
     input logic         rst
     );

    wire                 ea_opcode = ~ea_funct3[0];
    wire                 ea_divrem =  ea_funct3[1];
    logic                ex_divrem;

    lmdffe #(.WIDTH(5))  reg_ex_dvdst     (.dout(ex_dvdst),  .din(ea_dvdst),  .en(ea_dvinstvld), .clk(clk));
    lmdffe #(.WIDTH(1))  reg_ex_divrem    (.dout(ex_divrem), .din(ea_divrem), .en(ea_dvinstvld), .clk(clk));

    logic [31:0]         ex_dvdata_div;
    logic [31:0]         ex_dvdata_rem;

    logic [31:0] ex_dvdata_div_mux, ex_dvdata_rem_mux;
    // The special large-unsigned result is known at dispatch. Capture it
    // then so the completed result's RF/ID bypass avoids a late 32-bit
    // compare and subtract. Division latency and valid pulses are unchanged.
    logic nn_both_large, nn_quotient;
    logic [31:0] nn_remainder;
    always_ff @(posedge clk) begin
        if (ea_dvinstvld) begin
            nn_both_large <= ea_funct3[0] && ea_aop[31] && ea_bop[31];
            nn_quotient <= ea_aop >= ea_bop;
            nn_remainder <= ea_aop >= ea_bop ? ea_aop - ea_bop : ea_aop;
        end
    end
    assign ex_dvdata_div_mux = nn_both_large ? {31'b0, nn_quotient} : ex_dvdata_div;
    assign ex_dvdata_rem_mux = nn_both_large ? nn_remainder : ex_dvdata_rem;

    assign ex_dvdata = ex_divrem ? ex_dvdata_rem_mux : ex_dvdata_div_mux;

    div div
        (
         // Outputs
         .run       (ea_dvbusy),
         .res_vldPPP    (ex_dvdonePPP),
         .res_vldPP (ex_dvdonePP),
         .res_vldP  (ex_dvdoneP),
         .res_vld   (ex_dvdone),
         .res_div   (ex_dvdata_div[31:0]),
         .res_rem   (ex_dvdata_rem[31:0]),
         // Inputs
         .op_vld    (ea_dvinstvld),
         .op_code   (ea_opcode),
         .op_src    (ea_bop[31:0]),   // rs2 = divisor
         .op_tgt    (ea_aop[31:0]),   // rs1 = dividend
         .clk       (clk),
         .rst       (rst)
         );


endmodule // dvu

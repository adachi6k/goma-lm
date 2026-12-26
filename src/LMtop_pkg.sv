`ifndef LMTOP_PKG_SV
`define LMTOP_PKG_SV

package LMtop_pkg;

`ifdef LM_VIPT_LOAD_FORWARD
    localparam int unsigned DEFAULT_ICACHE_SET_BITS = 7;
    localparam int unsigned DEFAULT_BTB_ENTRIES = 32;
`else
    localparam int unsigned DEFAULT_ICACHE_SET_BITS = 6;
    localparam int unsigned DEFAULT_BTB_ENTRIES = 16;
`endif

    function automatic logic [31:0] load_extend(
        input logic [31:0] rdata,
        input logic [31:0] addr,
        input logic [2:0]  funct3
    );
        logic [31:0] shifted;
        begin
            shifted = rdata >> (8 * addr[1:0]);
            case (funct3)
                3'd0:    load_extend = {{24{shifted[7]}},  shifted[7:0]};   // lb
                3'd1:    load_extend = {{16{shifted[15]}}, shifted[15:0]};  // lh
                3'd2:    load_extend = shifted;                             // lw
                3'd4:    load_extend = {24'b0, shifted[7:0]};               // lbu
                3'd5:    load_extend = {16'b0, shifted[15:0]};              // lhu
                default: load_extend = shifted;
            endcase
        end
    endfunction


    typedef enum logic [4:0] {
        AMO_OP_ADD  = 5'b00000,
        AMO_OP_SWAP = 5'b00001,
        AMO_OP_LR   = 5'b00010,
        AMO_OP_SC   = 5'b00011,
        AMO_OP_XOR  = 5'b00100,
        AMO_OP_OR   = 5'b01000,
        AMO_OP_AND  = 5'b01100,
        AMO_OP_MIN  = 5'b10000,
        AMO_OP_MAX  = 5'b10100,
        AMO_OP_MINU = 5'b11000,
        AMO_OP_MAXU = 5'b11100
    } amo_op_e;

    function automatic logic amo_op_supported(input logic [4:0] op);
        unique case (op)
            AMO_OP_ADD, AMO_OP_SWAP, AMO_OP_LR, AMO_OP_SC,
            AMO_OP_XOR, AMO_OP_OR, AMO_OP_AND, AMO_OP_MIN,
            AMO_OP_MAX, AMO_OP_MINU, AMO_OP_MAXU:
                amo_op_supported = 1'b1;
            default: amo_op_supported = 1'b0;
        endcase
    endfunction

    function automatic logic address_in_region(input logic [31:0] addr, input logic [31:0] base,
                                               input logic [31:0] mask);
        address_in_region = (addr & mask) == (base & mask);
    endfunction

    typedef enum logic [2:0] {R_type, I_type, S_type, B_type, U_type, J_type } ifmt_e;

    typedef struct packed {
        logic [4:0] rs1,rs2,rs3,rd;
        logic [11:0] imm12;
        logic [19:0] imm20;
        logic        rs2imm;
        logic        rs2four;
        logic        rs1zero;
        logic        rs1pc;
        logic        rs1imm;
        logic        dstv;
        logic        subsra;
        logic        jalr;
        logic        fencei;
        logic        ldinst;
        logic        stinst;
        logic        mlinst;
        logic        dvinst;
        logic        csinst;
        logic        epinst;
        logic        ilinst;
        logic        bminst;
        logic        czinst;
        logic        amoinst;
        ifmt_e       ifmt;
    } rvdec_t;
    // Yosys read_verilog cannot parse $bits(type_name) in a localparam
    // initialiser, so the width is hardcoded here.  If rvdec_t is modified,
    // update this constant to match; the !SYNTHESIS assertion in
    // rvdasm_synth.sv will flag a mismatch at Verilator elaboration time.
    localparam int         RVDEC_WIDTH               = 74;

    // RISC-V Machine-mode exception codes (mcause)
    localparam logic [3:0] MCAUSE_INST_MISALIGN      = 4'd0;
    localparam logic [3:0] MCAUSE_ILLEGAL_INST       = 4'd2;
    localparam logic [3:0] MCAUSE_BREAKPOINT         = 4'd3;
    localparam logic [3:0] MCAUSE_LOAD_MISALIGN      = 4'd4;
    localparam logic [3:0] MCAUSE_INST_ACCESS_FAULT  = 4'd1;
    localparam logic [3:0] MCAUSE_LOAD_ACCESS_FAULT  = 4'd5;
    localparam logic [3:0] MCAUSE_STORE_MISALIGN     = 4'd6;
    localparam logic [3:0] MCAUSE_STORE_ACCESS_FAULT = 4'd7;
    localparam logic [3:0] MCAUSE_ECALL_U            = 4'd8;
    localparam logic [3:0] MCAUSE_ECALL_M            = 4'd11;

    // Machine-mode interrupt codes (mcause[30:0])
    localparam logic [3:0] MCAUSE_M_SOFTWARE_IRQ     = 4'd3;
    localparam logic [3:0] MCAUSE_M_TIMER_IRQ        = 4'd7;
    localparam logic [3:0] MCAUSE_M_EXTERNAL_IRQ     = 4'd11;

endpackage
`endif

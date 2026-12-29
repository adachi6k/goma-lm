`include "LMtop_pkg.sv"

// Synthesis-oriented replacement for src/rvdasm.sv.
// Keep this module decode-equivalent to src/rvdasm.sv and check with:
//     python3 scripts/check_rvdasm_equiv.py
module rvdasm #(
    parameter bit ENABLE_SMODE  = 0,
    parameter bit ENABLE_ZICBOM = 0,
    parameter bit HAS_MUL       = 1,
    parameter bit HAS_DIV       = 1
    )
    (
     output logic [LMtop_pkg::RVDEC_WIDTH-1:0] rvdec,
`ifndef SYNTHESIS
     output logic [(8*32)-1:0]                 dasm,
`endif
     input  logic [31:0]                       icode
     );

    LMtop_pkg::rvdec_t d;
    assign rvdec = d;

`ifndef SYNTHESIS
    // Match the simulation interface without formatting disassembly text.
    assign dasm = '0;
    initial begin
        if (LMtop_pkg::RVDEC_WIDTH != $bits(LMtop_pkg::rvdec_t)) begin
            $fatal(1,
                   "LMtop_pkg::RVDEC_WIDTH (%0d) must match $bits(LMtop_pkg::rvdec_t) (%0d)",
                   LMtop_pkg::RVDEC_WIDTH,
                   $bits(LMtop_pkg::rvdec_t));
        end
    end
`endif

    wire [6:0] opcode = icode[6:0];
    wire [2:0] funct3 = icode[14:12];
    wire [6:0] funct7 = icode[31:25];
    wire [4:0] shamt  = icode[24:20];

    always @* begin
        d.rs3     = icode[31:27];
        d.rs2     = icode[24:20];
        d.rs1     = icode[19:15];
        d.rd      = icode[11:7];
        d.imm12   = icode[31:20];
        d.imm20   = icode[31:12];
        d.subsra  = 1'b0;
        d.jalr    = 1'b0;
        d.fencei  = 1'b0;
        d.ldinst  = 1'b0;
        d.stinst  = 1'b0;
        d.mlinst  = 1'b0;
        d.dvinst  = 1'b0;
        d.csinst  = 1'b0;
        d.epinst  = 1'b0;
        d.ilinst  = 1'b0;
        d.bminst  = 1'b0;
        d.czinst  = 1'b0;
        d.amoinst = 1'b0;
        d.dstv    = 1'b0;
        d.rs1zero = 1'b0;
        d.rs1pc   = 1'b0;
        d.rs1imm  = 1'b0;
        d.rs2imm  = 1'b0;
        d.rs2four = 1'b0;
        d.ifmt    = LMtop_pkg::R_type;

        case (opcode)
            7'b0110011: decode_op;
            7'b0010011: decode_op_imm;
            7'b0000011: decode_load;
            7'b0100011: decode_store;
            // Detailed AMO legality is checked from the registered instruction
            // in EX; ID only needs the common opcode candidate metadata.
            7'b0101111: t_amo_inst;
            7'b1100011: decode_branch;
            7'b1101111: t_jal;
            7'b1100111: begin
                if (funct3 == 3'b000) begin
                    t_jalr;
                end else begin
                    t_udef;
                end
            end
            7'b0110111: t_lui;
            7'b0010111: t_auipc;
            7'b0001111: decode_fence;
            7'b1110011: decode_system;
            default:    t_udef;
        endcase
    end

    task decode_op;
        begin
            casez ({funct7, funct3})
                10'b0000000_000,
                10'b0000000_111,
                10'b0000000_110,
                10'b0000000_001,
                10'b0000000_010,
                10'b0000000_011,
                10'b0000000_101,
                10'b0000000_100: t_alu_r(1'b0);

                10'b0100000_000,
                10'b0100000_101: t_alu_r(1'b1);

                10'b0000001_000,
                10'b0000001_001,
                10'b0000001_010,
                10'b0000001_011: t_mul_inst;

                10'b0000001_100,
                10'b0000001_101,
                10'b0000001_110,
                10'b0000001_111: t_div_inst;

                10'b0010000_010,
                10'b0010000_100,
                10'b0010000_110,
                10'b0100000_111,
                10'b0100000_110,
                10'b0100000_100,
                10'b0000101_100,
                10'b0000101_101,
                10'b0000101_110,
                10'b0000101_111,
                10'b0110000_001,
                10'b0110000_101,
                10'b0100100_001,
                10'b0100100_101,
                10'b0110100_001,
                10'b0010100_001: t_bm_r;

                10'b0000100_100: begin
                    if (d.rs2 == 5'b00000) begin
                        t_bm_r;
                    end else begin
                        t_udef;
                    end
                end

                10'b0000111_101,
                10'b0000111_111: t_czero;

                default: t_udef;
            endcase
        end
    endtask

    task decode_op_imm;
        begin
            case (funct3)
                3'b000,
                3'b111,
                3'b110,
                3'b010,
                3'b011,
                3'b100: t_alu_i(1'b0);

                3'b001: begin
                    if (funct7 == 7'b0000001) begin
                        t_udef;
                    end else if (icode[31:26] == 6'b000000) begin
                        t_alu_i(1'b0);
                    end else if (funct7 == 7'b0110000 &&
                                 (shamt == 5'b00000 || shamt == 5'b00001 ||
                                  shamt == 5'b00010 || shamt == 5'b00100 ||
                                  shamt == 5'b00101)) begin
                        t_bm_i;
                    end else if (funct7 == 7'b0100100 || funct7 == 7'b0110100 ||
                                 funct7 == 7'b0010100) begin
                        t_bm_i;
                    end else begin
                        t_udef;
                    end
                end

                3'b101: begin
                    if (funct7 == 7'b0000001 || funct7 == 7'b0100001) begin
                        t_udef;
                    end else if (icode[31:26] == 6'b000000) begin
                        t_alu_i(1'b0);
                    end else if (icode[31:26] == 6'b010000) begin
                        t_alu_i(1'b1);
                    end else if (icode[31:20] == 12'b001010000111 ||
                                 icode[31:20] == 12'b011010011000) begin
                        t_bm_i;
                    end else if (funct7 == 7'b0110000 ||
                                 funct7 == 7'b0100100) begin
                        t_bm_i;
                    end else begin
                        t_udef;
                    end
                end

                default: t_udef;
            endcase
        end
    endtask

    task decode_load;
        begin
            case (funct3)
                3'b000,
                3'b001,
                3'b010,
                3'b100,
                3'b101: t_load_inst;
                default: t_udef;
            endcase
        end
    endtask

    task decode_store;
        begin
            case (funct3)
                3'b000,
                3'b001,
                3'b010: t_store_inst;
                default: t_udef;
            endcase
        end
    endtask

    task decode_branch;
        begin
            case (funct3)
                3'b000,
                3'b001,
                3'b100,
                3'b101,
                3'b110,
                3'b111: t_branch;
                default: t_udef;
            endcase
        end
    endtask

    task decode_fence;
        begin
            case (funct3)
                3'b000:  t_fence;
                3'b001:  t_fencei;
                3'b010: begin
                    if (ENABLE_ZICBOM && icode[11:7] == 0 && icode[31:20] <= 12'd2) begin
                        d.ifmt = LMtop_pkg::I_type;
                        d.rs2imm = 1'b1;
                    end else t_udef;
                end
                default: t_udef;
            endcase
        end
    endtask

    task decode_system;
        begin
            case (funct3)
                3'b000: begin
                    case (icode)
                        32'h00000073: t_ecall;
                        32'h00100073: t_ebreak;
                        32'h30200073: t_mret;
                        32'h10200073: t_sret;
                        32'h7b200073: t_dret;
                        32'h10500073: t_wfi;
                        default: begin
                            // funct3/opcode are already checked. rs1/rs2 are
                            // unrestricted; rd must remain zero.
                            if (funct7 == 7'b0001001 && icode[11:7] == 5'b0)
                                t_sfence_vma;
                            else t_udef;
                        end
                    endcase
                end
                3'b001,
                3'b010,
                3'b011: t_csr_rw;
                3'b101,
                3'b110,
                3'b111: t_csr_rwi;
                default: t_udef;
            endcase
        end
    endtask

    task t_udef;
        d.ilinst = 1'b1;
    endtask

    task t_branch;
        d.ifmt = LMtop_pkg::B_type;
    endtask

    task automatic t_alu_i;
        input logic sub;
        d.ifmt   = LMtop_pkg::I_type;
        d.dstv   = 1'b1;
        d.rs2imm = 1'b1;
        d.subsra = sub;
    endtask

    task automatic t_alu_r;
        input logic sub;
        d.ifmt   = LMtop_pkg::R_type;
        d.dstv   = 1'b1;
        d.subsra = sub;
    endtask

    task t_bm_r;
        d.ifmt   = LMtop_pkg::R_type;
        d.dstv   = 1'b1;
        d.bminst = 1'b1;
    endtask

    task t_czero;
        d.ifmt   = LMtop_pkg::R_type;
        d.dstv   = 1'b1;
        d.czinst = 1'b1;
    endtask

    task t_amo_inst;
        d.ifmt    = LMtop_pkg::R_type;
        d.dstv    = 1'b1;
        d.amoinst = 1'b1;
    endtask

    task t_bm_i;
        d.ifmt   = LMtop_pkg::I_type;
        d.dstv   = 1'b1;
        d.bminst = 1'b1;
        d.rs2imm = 1'b1;
    endtask

    task t_load_inst;
        d.ifmt   = LMtop_pkg::I_type;
        d.dstv   = 1'b1;
        d.ldinst = 1'b1;
        d.rs2imm = 1'b1;
    endtask

    task t_store_inst;
        d.ifmt   = LMtop_pkg::S_type;
        d.stinst = 1'b1;
        d.rs2imm = 1'b1;
    endtask

    task t_mul_inst;
        if (HAS_MUL) begin
            d.ifmt   = LMtop_pkg::I_type;
            d.dstv   = 1'b1;
            d.mlinst = 1'b1;
        end else t_udef;
    endtask

    task t_div_inst;
        if (HAS_DIV) begin
            d.ifmt   = LMtop_pkg::I_type;
            d.dstv   = 1'b1;
            d.dvinst = 1'b1;
        end else t_udef;
    endtask

    task t_csr_rw;
        d.ifmt   = LMtop_pkg::I_type;
        d.dstv   = 1'b1;
        d.rs2imm = 1'b1;
        d.csinst = 1'b1;
    endtask

    task t_jalr;
        d.ifmt    = LMtop_pkg::I_type;
        d.dstv    = 1'b1;
        d.rs1pc   = 1'b1;
        d.rs2four = 1'b1;
        d.jalr    = 1'b1;
    endtask

    task t_jal;
        d.ifmt    = LMtop_pkg::J_type;
        d.dstv    = 1'b1;
        d.rs1pc   = 1'b1;
        d.rs2four = 1'b1;
    endtask

    task t_lui;
        d.ifmt    = LMtop_pkg::U_type;
        d.dstv    = 1'b1;
        d.rs1zero = 1'b1;
        d.rs2imm  = 1'b1;
    endtask

    task t_auipc;
        d.ifmt   = LMtop_pkg::U_type;
        d.dstv   = 1'b1;
        d.rs1pc  = 1'b1;
        d.rs2imm = 1'b1;
    endtask

    task t_fence;
        d.ifmt = LMtop_pkg::I_type;
    endtask

    task t_fencei;
        d.ifmt    = LMtop_pkg::I_type;
        d.fencei  = 1'b1;
        d.rs1zero = 1'b1;
        d.rs2imm  = 1'b1;
    endtask

    task t_ecall;
        d.ifmt   = LMtop_pkg::I_type;
        d.epinst = 1'b1;
    endtask

    task t_ebreak;
        d.ifmt   = LMtop_pkg::I_type;
        d.epinst = 1'b1;
    endtask

    task t_mret;
        d.ifmt   = LMtop_pkg::I_type;
        d.epinst = 1'b1;
    endtask

    task t_sret;
        if (ENABLE_SMODE) begin
            d.ifmt = LMtop_pkg::I_type;
            d.epinst = 1'b1;
        end else t_udef;
    endtask

    task t_sfence_vma;
        if (ENABLE_SMODE) begin
            d.ifmt = LMtop_pkg::R_type;
            d.epinst = 1'b1;
        end else t_udef;
    endtask

    task t_dret;
        d.ifmt   = LMtop_pkg::I_type;
        d.epinst = 1'b1;
    endtask

    task t_wfi;
        d.ifmt = LMtop_pkg::I_type;
        d.epinst = 1'b1;
    endtask

    task t_csr_rwi;
        d.ifmt   = LMtop_pkg::I_type;
        d.dstv   = 1'b1;
        d.rs2imm = 1'b1;
        d.rs1imm = 1'b1;
        d.csinst = 1'b1;
    endtask


endmodule

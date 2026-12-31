// bitmanip.sv — RISC-V B extension (Zba/Zbb/Zbs) execution unit
//
// Purely combinational, same latency as the base ALU.
// Operation is selected by funct7, funct3, and rs2idx (for unary ops).
// opbit5 distinguishes R-type (opcode[5]=1, 0110011) from I-type
// (opcode[5]=0, 0010011) to resolve encoding overlaps
// (e.g., ROL vs CLZ share funct7=0110000, funct3=001).

module bitmanip #(parameter bit CHUNKED_COMPARE = 1'b0,
                  parameter bit COMPACT_DATAPATH = 1'b0,
                  parameter bit OMIT_COMPACT_CPOP = 1'b0,
                  parameter bit QUALIFIED_RESULT = 1'b0,
                  parameter bit COFACTORED_MINMAX = 1'b0,
                  parameter bit ENABLE_ZBA = 1'b1,
                  parameter bit ENABLE_ZBB = 1'b1,
                  parameter bit ENABLE_ZBS = 1'b1)
    (
     output logic [31:0] ex_bmdata,
     input logic [31:0]  ex_aop,
     input logic [31:0]  ex_bop,
     input logic [6:0]   ex_funct7,
     input logic [2:0]   ex_funct3,
     input logic [4:0]   ex_rs2idx,
     input logic         ex_opbit5,
     input logic         ex_result_active
     );

    // Optional instruction-class qualification is available before the
    // operand result. Defaults retain the independent execution-unit API.
    wire nn_result_gate = !QUALIFIED_RESULT || ex_result_active;
    logic [4:0] shamt;
    assign shamt = ex_bop[4:0];

    // ----------------------------------------------------------------
    // Zba: address generation
    // ----------------------------------------------------------------
    logic [31:0] nn_shifted_addend, nn_shadd;
    assign nn_shifted_addend = ex_funct3 == 3'b010 ? (ex_aop << 1) :
        ex_funct3 == 3'b100 ? (ex_aop << 2) : (ex_aop << 3);
    assign nn_shadd = nn_shifted_addend + ex_bop;

    // ----------------------------------------------------------------
    // Zbb: bitwise with complement
    // ----------------------------------------------------------------
    logic [31:0] bm_andn, bm_orn, bm_xnor;
    assign bm_andn = ex_aop & ~ex_bop;
    assign bm_orn  = ex_aop | ~ex_bop;
    assign bm_xnor = ~(ex_aop ^ ex_bop);

    // ----------------------------------------------------------------
    // Zbb: min / max
    // ----------------------------------------------------------------
    logic        bm_signed_lt;
    logic        bm_unsigned_lt;
    if (CHUNKED_COMPARE) begin : gen_chunked_compare
        // Share the branch comparator's short lexicographic LUT tree.
        lm_compare32 #(.LUT_COMPARE(1'b1)) compare_operands (
            .ex_a(ex_aop), .ex_b(ex_bop), .ex_equal(),
            .ex_signed_lt(bm_signed_lt), .ex_unsigned_lt(bm_unsigned_lt));

    end else begin : gen_direct_compare
        assign bm_signed_lt   = $signed(ex_aop) < $signed(ex_bop);
        assign bm_unsigned_lt = ex_aop < ex_bop;
    end

    logic [31:0] bm_min, bm_minu, bm_max, bm_maxu;
    assign bm_min  = bm_signed_lt   ? ex_aop : ex_bop;
    assign bm_minu = bm_unsigned_lt ? ex_aop : ex_bop;
    assign bm_max  = bm_signed_lt   ? ex_bop : ex_aop;
    assign bm_maxu = bm_unsigned_lt ? ex_bop : ex_aop;

    // ----------------------------------------------------------------
    // Zbb: rotate
    // ----------------------------------------------------------------
    logic [31:0] bm_rol, bm_ror;
    assign bm_rol = (ex_aop << shamt) | (ex_aop >> (5'd0 - shamt));
    assign bm_ror = (ex_aop >> shamt) | (ex_aop << (5'd0 - shamt));

    // ----------------------------------------------------------------
    // Zbb: count leading/trailing zeros, popcount
    // ----------------------------------------------------------------
    logic [31:0] bm_clz, bm_ctz, bm_cpop;

    always_comb begin
        bm_clz = 32'd32;
        for (int i = 31; i >= 0; i--)
            if (ex_aop[i]) begin
                bm_clz = 31 - i;
                break;
            end
    end

    always_comb begin
        bm_ctz = 32'd32;
        for (int i = 0; i < 32; i++)
            if (ex_aop[i]) begin
                bm_ctz = 32'(i);
                break;
            end
    end

    always_comb begin
        bm_cpop = 32'd0;
        for (int i = 0; i < 32; i++)
            bm_cpop = bm_cpop + {31'b0, ex_aop[i]};
    end

    // ----------------------------------------------------------------
    // Zbb: sign / zero extend
    // ----------------------------------------------------------------
    logic [31:0] bm_sextb, bm_sexth, bm_zexth;
    assign bm_sextb = {{24{ex_aop[7]}},  ex_aop[7:0]};
    assign bm_sexth = {{16{ex_aop[15]}}, ex_aop[15:0]};
    assign bm_zexth = {16'b0, ex_aop[15:0]};

    // ----------------------------------------------------------------
    // Zbb: byte-reverse and or-combine
    // ----------------------------------------------------------------
    logic [31:0] bm_rev8, bm_orcb;
    assign bm_rev8 = {ex_aop[7:0], ex_aop[15:8], ex_aop[23:16], ex_aop[31:24]};
    assign bm_orcb = {{8{|ex_aop[31:24]}}, {8{|ex_aop[23:16]}},
                      {8{|ex_aop[15:8]}},  {8{|ex_aop[7:0]}}};

    // ----------------------------------------------------------------
    // Zbs: single-bit operations
    // ----------------------------------------------------------------
    logic [31:0] bm_bset, bm_bclr, bm_binv, bm_bext;
    assign bm_bset = ex_aop |  (32'd1 << shamt);
    assign bm_bclr = ex_aop & ~(32'd1 << shamt);
    assign bm_binv = ex_aop ^  (32'd1 << shamt);
    assign bm_bext = {31'b0, ex_aop[shamt]};

    // ----------------------------------------------------------------
    // Unary operation select (funct7=0110000, funct3=001, I-type)
    // ----------------------------------------------------------------
    logic [31:0] bm_unary;
    always_comb begin
        case (ex_rs2idx)
            5'b00000: bm_unary = bm_clz;
            5'b00001: bm_unary = bm_ctz;
            5'b00010: bm_unary = bm_cpop;
            5'b00100: bm_unary = bm_sextb;
            5'b00101: bm_unary = bm_sexth;
            default:  bm_unary = 32'b0;
        endcase
    end

    // ----------------------------------------------------------------
    // Top-level operation select
    // ----------------------------------------------------------------
    if (COMPACT_DATAPATH) begin : gen_compact
        // The instruction fields are available independently of operand data.
        // Share mutually exclusive arithmetic/rotate operations and combine
        // their selected results in parallel. No valid/latency contract changes.
        logic [31:0] nn_rotate;
        logic [4:0] nn_rotate_amount;
        logic [63:0] nn_rotate_pair;
        logic nn_minmax_lt, nn_minmax_a;
        (* syn_keep = 1 *) logic nn_take_minmax_a, nn_take_minmax_b;
        (* syn_keep = 1 *) logic [7:0][2:0] nn_pop4;
        (* syn_keep = 1 *) logic [3:0][3:0] nn_pop8;
        (* syn_keep = 1 *) logic [1:0][4:0] nn_pop16;
        logic [5:0] nn_pop32;
        assign nn_rotate_amount = ex_funct3 == 3'b001 ? (5'd0 - shamt) : shamt;
        assign nn_rotate_pair = {ex_aop, ex_aop} >> nn_rotate_amount;
        assign nn_rotate = nn_rotate_pair[31:0];
        assign nn_minmax_lt = ex_funct3[0] ? bm_unsigned_lt : bm_signed_lt;
        assign nn_minmax_a = nn_minmax_lt ^ ex_funct3[1];
        (* syn_keep = 1 *) wire nn_minmax_class = ENABLE_ZBB && nn_result_gate &&
            ex_funct7 == 7'b0000101 && ex_funct3[2];
        if (COFACTORED_MINMAX) begin : gen_minmax_select
            // Signedness, min/max direction and class are known before the
            // wide comparison. Precompute both outcomes so the late result
            // crosses only the final source selection.
            wire nn_use_unsigned = ex_funct3[0] || !(ex_aop[31] ^ ex_bop[31]);
            wire nn_a_if_less = (nn_use_unsigned || ex_aop[31]) ^ ex_funct3[1];
            wire nn_a_if_ge = (!nn_use_unsigned && ex_aop[31]) ^ ex_funct3[1];
            (* syn_keep = 1 *) wire [1:0] nn_if_less =
                {nn_minmax_class && nn_a_if_less, nn_minmax_class && !nn_a_if_less};
            (* syn_keep = 1 *) wire [1:0] nn_if_ge =
                {nn_minmax_class && nn_a_if_ge, nn_minmax_class && !nn_a_if_ge};
            assign {nn_take_minmax_a, nn_take_minmax_b} =
                bm_unsigned_lt ? nn_if_less : nn_if_ge;
        end else begin : gen_shared_minmax_select
            assign nn_take_minmax_a = nn_minmax_class && nn_minmax_a;
            assign nn_take_minmax_b = nn_minmax_class && !nn_minmax_a;
        end
        for (genvar i = 0; i < 8; i++) begin : gen_pop4
            // A nibble count is three independent four-input truth tables.
            // Preserve each sum boundary so mapping cannot reassociate the
            // balanced tree into a long word-wide serial addition chain.
            localparam logic [15:0] COUNT_MIDDLE = 16'h7ee8;
            assign nn_pop4[i][0] = ^ex_aop[4*i +: 4];
            assign nn_pop4[i][1] = COUNT_MIDDLE[ex_aop[4*i +: 4]];
            assign nn_pop4[i][2] = &ex_aop[4*i +: 4];
        end
        for (genvar i = 0; i < 4; i++) begin : gen_pop8
            assign nn_pop8[i] = {1'b0, nn_pop4[2*i]} + {1'b0, nn_pop4[2*i+1]};
        end
        for (genvar i = 0; i < 2; i++) begin : gen_pop16
            assign nn_pop16[i] = {1'b0, nn_pop8[2*i]} + {1'b0, nn_pop8[2*i+1]};
        end
        assign nn_pop32 = {1'b0, nn_pop16[0]} + {1'b0, nn_pop16[1]};
        logic nn_select_0;
        assign nn_select_0 = ENABLE_ZBA && nn_result_gate && (ex_funct7 == 7'b0010000 && (ex_funct3 == 3'b010 || ex_funct3 == 3'b100 || ex_funct3 == 3'b110));
        logic nn_select_1;
        assign nn_select_1 = ENABLE_ZBB && nn_result_gate && (ex_funct7 == 7'b0100000 && ex_funct3 == 3'b111);
        logic nn_select_2;
        assign nn_select_2 = ENABLE_ZBB && nn_result_gate && (ex_funct7 == 7'b0100000 && ex_funct3 == 3'b110);
        logic nn_select_3;
        assign nn_select_3 = ENABLE_ZBB && nn_result_gate && (ex_funct7 == 7'b0100000 && ex_funct3 == 3'b100);
        logic nn_select_4;
        assign nn_select_4 = nn_take_minmax_a;
        logic nn_select_5;
        assign nn_select_5 = nn_take_minmax_b;
        logic nn_select_6;
        assign nn_select_6 = ENABLE_ZBB && nn_result_gate && (ex_funct7 == 7'b0110000 && ((ex_funct3 == 3'b001 && ex_opbit5) || ex_funct3 == 3'b101));
        logic nn_select_7;
        assign nn_select_7 = ENABLE_ZBB && nn_result_gate && (ex_funct7 == 7'b0110000 && ex_funct3 == 3'b001 && !ex_opbit5 && ex_rs2idx == 5'd0);
        logic nn_select_8;
        assign nn_select_8 = ENABLE_ZBB && nn_result_gate && (ex_funct7 == 7'b0110000 && ex_funct3 == 3'b001 && !ex_opbit5 && ex_rs2idx == 5'd1);
        logic nn_select_9;
        assign nn_select_9 = ENABLE_ZBB && !OMIT_COMPACT_CPOP && nn_result_gate && (ex_funct7 == 7'b0110000 && ex_funct3 == 3'b001 && !ex_opbit5 && ex_rs2idx == 5'd2);
        logic nn_select_10;
        assign nn_select_10 = ENABLE_ZBB && nn_result_gate && (ex_funct7 == 7'b0110000 && ex_funct3 == 3'b001 && !ex_opbit5 && ex_rs2idx == 5'd4);
        logic nn_select_11;
        assign nn_select_11 = ENABLE_ZBB && nn_result_gate && (ex_funct7 == 7'b0110000 && ex_funct3 == 3'b001 && !ex_opbit5 && ex_rs2idx == 5'd5);
        logic nn_select_12;
        assign nn_select_12 = ENABLE_ZBB && nn_result_gate && (ex_funct7 == 7'b0000100 && ex_funct3 == 3'b100);
        logic nn_select_13;
        assign nn_select_13 = ENABLE_ZBS && nn_result_gate && (ex_funct7 == 7'b0010100 && ex_funct3 == 3'b001);
        logic nn_select_14;
        assign nn_select_14 = ENABLE_ZBB && nn_result_gate && (ex_funct7 == 7'b0010100 && ex_funct3 == 3'b101);
        logic nn_select_15;
        assign nn_select_15 = ENABLE_ZBS && nn_result_gate && (ex_funct7 == 7'b0100100 && ex_funct3 == 3'b001);
        logic nn_select_16;
        assign nn_select_16 = ENABLE_ZBS && nn_result_gate && (ex_funct7 == 7'b0100100 && ex_funct3 == 3'b101);
        logic nn_select_17;
        assign nn_select_17 = ENABLE_ZBS && nn_result_gate && (ex_funct7 == 7'b0110100 && ex_funct3 == 3'b001);
        logic nn_select_18;
        assign nn_select_18 = ENABLE_ZBB && nn_result_gate && (ex_funct7 == 7'b0110100 && ex_funct3 == 3'b101);
        assign ex_bmdata =
            ({32{nn_select_0}} & nn_shadd) |
            ({32{nn_select_1}} & bm_andn) |
            ({32{nn_select_2}} & bm_orn) |
            ({32{nn_select_3}} & bm_xnor) |
            ({32{nn_select_4}} & ex_aop) |
            ({32{nn_select_5}} & ex_bop) |
            ({32{nn_select_6}} & nn_rotate) |
            ({32{nn_select_7}} & bm_clz) |
            ({32{nn_select_8}} & bm_ctz) |
            ({32{nn_select_9}} & {26'b0, nn_pop32}) |
            ({32{nn_select_10}} & bm_sextb) |
            ({32{nn_select_11}} & bm_sexth) |
            ({32{nn_select_12}} & bm_zexth) |
            ({32{nn_select_13}} & bm_bset) |
            ({32{nn_select_14}} & bm_orcb) |
            ({32{nn_select_15}} & bm_bclr) |
            ({32{nn_select_16}} & bm_bext) |
            ({32{nn_select_17}} & bm_binv) |
            ({32{nn_select_18}} & bm_rev8);
    end else begin : gen_legacy
        logic [31:0] nn_legacy_result;
        assign ex_bmdata = nn_result_gate ? nn_legacy_result : 32'b0;
        always_comb begin
            nn_legacy_result = 32'b0;
            case (ex_funct7)
                // Zba: sh1add / sh2add / sh3add
                7'b0010000: if (ENABLE_ZBA) begin
                    case (ex_funct3)
                        3'b010, 3'b100, 3'b110: nn_legacy_result = nn_shadd;
                        default: nn_legacy_result = 32'b0;
                    endcase
                end

                // Zbb: andn / orn / xnor  (funct7 same as SUB/SRA, but
                //       funct3 values are distinct from SUB=000 / SRA=101)
                7'b0100000: if (ENABLE_ZBB) begin
                    case (ex_funct3)
                        3'b111:  nn_legacy_result = bm_andn;
                        3'b110:  nn_legacy_result = bm_orn;
                        3'b100:  nn_legacy_result = bm_xnor;
                        default: nn_legacy_result = 32'b0;
                    endcase
                end

                // Zbb: min / minu / max / maxu
                7'b0000101: if (ENABLE_ZBB) begin
                    case (ex_funct3)
                        3'b100:  nn_legacy_result = bm_min;
                        3'b101:  nn_legacy_result = bm_minu;
                        3'b110:  nn_legacy_result = bm_max;
                        3'b111:  nn_legacy_result = bm_maxu;
                        default: nn_legacy_result = 32'b0;
                    endcase
                end

                // Zbb: rol / ror / rori / clz / ctz / cpop / sext.b / sext.h
                7'b0110000: if (ENABLE_ZBB) begin
                    case (ex_funct3)
                        3'b001: begin
                            // R-type (opbit5=1) → rol
                            // I-type (opbit5=0) → unary (clz/ctz/cpop/sext.b/sext.h)
                            nn_legacy_result = ex_opbit5 ? bm_rol : bm_unary;
                        end
                        3'b101:  nn_legacy_result = bm_ror;   // ror (R) / rori (I)
                        default: nn_legacy_result = 32'b0;
                    endcase
                end

                // Zbb: zext.h  (R-type, rs2=00000)
                7'b0000100: if (ENABLE_ZBB) begin
                    if (ex_funct3 == 3'b100)
                        nn_legacy_result = bm_zexth;
                end

                // Zbs: bset / bseti  +  Zbb: orc.b (I-type, rs2idx=00111, funct3=101)
                7'b0010100: begin
                    case (ex_funct3)
                        3'b001:  if (ENABLE_ZBS) nn_legacy_result = bm_bset;
                        3'b101:  if (ENABLE_ZBB) nn_legacy_result = bm_orcb;  // orc.b (I-type only)
                        default: nn_legacy_result = 32'b0;
                    endcase
                end

                // Zbs: bclr / bclri / bext / bexti
                7'b0100100: if (ENABLE_ZBS) begin
                    case (ex_funct3)
                        3'b001:  nn_legacy_result = bm_bclr;
                        3'b101:  nn_legacy_result = bm_bext;
                        default: nn_legacy_result = 32'b0;
                    endcase
                end

                // Zbs: binv / binvi  +  Zbb: rev8 (I-type, rs2idx=11000, funct3=101)
                7'b0110100: begin
                    case (ex_funct3)
                        3'b001:  if (ENABLE_ZBS) nn_legacy_result = bm_binv;
                        3'b101:  if (ENABLE_ZBB) nn_legacy_result = bm_rev8;  // rev8 (I-type only)
                        default: nn_legacy_result = 32'b0;
                    endcase
                end

                default: nn_legacy_result = 32'b0;
            endcase
        end
    end

endmodule // bitmanip

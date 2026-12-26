// Hierarchical branch comparator. Keep short carry comparisons independent
// instead of mapping the EX redirect decision onto a full-width carry chain.
module lm_compare32 #(
    parameter bit LUT_COMPARE = 1'b0,
    parameter bit FAST_EQUAL = 1'b0
) (
    input  logic [31:0] ex_a,
    input  logic [31:0] ex_b,
    output logic        ex_equal,
    output logic        ex_unsigned_lt,
    output logic        ex_signed_lt
);
    if (LUT_COMPARE) begin : gen_lut_compare
        // Each two-bit comparison fits one four-input LUT. Kept boundaries
        // form a balanced lexicographic tree, avoiding a carry chain.
        (* syn_keep = 1 *) wire [15:0] nn_equal2, nn_less2;
        (* syn_keep = 1 *) wire [7:0] nn_equal4, nn_less4;
        (* syn_keep = 1 *) wire [3:0] nn_equal8, nn_less8;
        (* syn_keep = 1 *) wire [1:0] nn_equal16, nn_less16;
        for (genvar pair = 0; pair < 16; pair++) begin : gen_pair
            localparam logic [15:0] EQUAL_TABLE = 16'h9009;
            localparam logic [15:0] LESS_TABLE = 16'h20f2;
            wire [3:0] nn_index = {ex_a[pair*2+1], ex_b[pair*2+1],
                                  ex_a[pair*2], ex_b[pair*2]};
            assign nn_equal2[pair] = EQUAL_TABLE[nn_index];
            assign nn_less2[pair] = LESS_TABLE[nn_index];
        end
        for (genvar part = 0; part < 8; part++) begin : gen_word4
            assign nn_equal4[part] = nn_equal2[part*2+1] && nn_equal2[part*2];
            assign nn_less4[part] = nn_less2[part*2+1] ||
                (nn_equal2[part*2+1] && nn_less2[part*2]);
        end
        for (genvar part = 0; part < 4; part++) begin : gen_word8
            assign nn_equal8[part] = nn_equal4[part*2+1] && nn_equal4[part*2];
            assign nn_less8[part] = nn_less4[part*2+1] ||
                (nn_equal4[part*2+1] && nn_less4[part*2]);
        end
        for (genvar part = 0; part < 2; part++) begin : gen_word16
            assign nn_equal16[part] = nn_equal8[part*2+1] && nn_equal8[part*2];
            assign nn_less16[part] = nn_less8[part*2+1] ||
                (nn_equal8[part*2+1] && nn_less8[part*2]);
        end
        if (FAST_EQUAL) begin : gen_fast_equal
            // Equality needs only an AND reduction. Do not force it through
            // every two-way merge used by the lexicographic ordering tree.
            (* syn_keep = 1 *) wire [3:0] nn_equal_group;
            for (genvar group = 0; group < 4; group++) begin : gen_group
                assign nn_equal_group[group] = &nn_equal2[group*4 +: 4];
            end
            assign ex_equal = &nn_equal_group;
        end else begin : gen_shared_equal
            assign ex_equal = &nn_equal16;
        end
        assign ex_unsigned_lt = nn_less16[1] || (nn_equal16[1] && nn_less16[0]);
        assign ex_signed_lt = (ex_a[31] ^ ex_b[31]) ? ex_a[31] : ex_unsigned_lt;
    end else begin : gen_legacy
    (* syn_keep = 1 *) logic [3:0] ex_chunk_equal, ex_chunk_lt;
    for (genvar c = 0; c < 4; c++) begin : gen_chunk
        assign ex_chunk_equal[c] = ex_a[c*8 +: 8] == ex_b[c*8 +: 8];
        assign ex_chunk_lt[c] = ex_a[c*8 +: 8] < ex_b[c*8 +: 8];
    end
    assign ex_equal = &ex_chunk_equal;
    assign ex_unsigned_lt = ex_chunk_lt[3] |
        (ex_chunk_equal[3] & ex_chunk_lt[2]) |
        (ex_chunk_equal[3] & ex_chunk_equal[2] & ex_chunk_lt[1]) |
        (ex_chunk_equal[3] & ex_chunk_equal[2] & ex_chunk_equal[1] & ex_chunk_lt[0]);
    assign ex_signed_lt = (ex_a[31] ^ ex_b[31]) ? ex_a[31] : ex_unsigned_lt;
    end
endmodule

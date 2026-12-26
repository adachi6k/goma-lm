`ifndef LM_PMP_PARALLEL_CHECK_SV
`define LM_PMP_PARALLEL_CHECK_SV
// The precise memory clients issue naturally aligned byte, halfword, word or
// 32-byte line requests. Compare all 16 entries, then resolve their priority.
module lm_pmp_parallel_check (
    input logic clk, rst,
    input logic [15:0][7:0] pmp_cfg,
    input logic [15:0][31:0] pmp_addr,
    input logic req_valid,
    output logic req_ready,
    input logic [33:0] req_address,
    input logic [5:0] req_bytes,
    input logic [1:0] req_priv,
    input logic [2:0] req_access,
    output logic busy, rsp_valid,
    input logic rsp_ready,
    output logic rsp_allow, rsp_reachable32, rsp_match, rsp_partial,
    output logic [3:0] rsp_index,
    output logic [33:0] rsp_address,
    output logic [5:0] rsp_bytes,
    output logic [1:0] rsp_priv,
    output logic [2:0] rsp_access,
    output logic [1:0] rsp_exec
);
    typedef enum logic [1:0] {Idle, Match, Resolve, Complete} state_e;
    state_e state;
    wire [33:0] address = rsp_address;
    wire [5:0] bytes = rsp_bytes;
    wire [1:0] privilege = rsp_priv;
    wire [2:0] access = rsp_access;
    wire line = bytes == 32;
    wire valid_shape = bytes == 1 || (bytes == 2 && !address[0]) ||
                       (bytes == 4 && address[1:0] == 0) || (line && address[4:0] == 0);
    wire valid_request = valid_shape && privilege != 2'b10 && |access;
    wire [28:0] block_address = address[33:5];
    wire [2:0] word_in_block = address[4:2];
    logic [15:0] first_ge, last_ge, overlaps, covers;

    for (genvar i = 0; i < 16; i++) begin : entry
        wire [31:0] upper = pmp_addr[i];
        wire [31:0] lower = i == 0 ? '0 : pmp_addr[i-1];
        wire [7:0] cfg = pmp_cfg[i];
        wire tor = cfg[4:3] == 2'b01;
        wire napot = cfg[4:3] == 2'b11;
        wire block_equal, block_greater, natural_block_hit;

        // Compare 2-bit pieces; share exact equality between TOR and NAPOT.
        // Each subtree describes its own contiguous slice of the address.
        wire [31:0] q = {3'b0, block_address};
        wire [31:0] p = {3'b0, upper[31:3]};
        wire [30:0] same, greater, napot_hit, all_ones;
        for (genvar k = 0; k < 16; k++) begin : leaf
            wire [1:0] a = q[2*k +: 2];
            wire [1:0] b = p[2*k +: 2];
            assign same[15+k] = a == b;
            assign greater[15+k] = a > b;
            assign napot_hit[15+k] = (a[1] == b[1]) || b[0];
            assign all_ones[15+k] = &b;
        end
        for (genvar k = 0; k < 15; k++) begin : node
            localparam int LO = 2*k+1, HI = 2*k+2;
            assign same[k] = same[HI] && same[LO];
            assign greater[k] = greater[HI] || (same[HI] && greater[LO]);
            assign napot_hit[k] = (same[HI] && napot_hit[LO]) ||
                                 (all_ones[LO] && napot_hit[HI]);
            assign all_ones[k] = all_ones[HI] && all_ones[LO];
        end
        assign block_equal = same[0];
        assign block_greater = greater[0];
        assign natural_block_hit = same[0] || (napot && (&upper[2:0]) && napot_hit[0]);

        assign first_ge[i] = block_greater || (block_equal && word_in_block >= upper[2:0]);
        assign last_ge[i] = first_ge[i] || (line && block_equal);
        wire first_ge_lower = i == 0 ? 1'b1 : first_ge[i-1];
        wire last_ge_lower = i == 0 ? 1'b1 : last_ge[i-1];
        // If neither endpoint is covered, an intersecting TOR has both bounds
        // inside this one line; their 3-bit word offsets decide strict order.
        wire ordered = first_ge_lower || !last_ge[i] || upper[2:0] > lower[2:0];
        wire tor_overlap = !first_ge[i] && last_ge_lower && ordered;
        wire tor_full = first_ge_lower && !last_ge[i];
        wire [2:0] ignore_word = napot ? {(&upper[1:0]), upper[0], 1'b1} : 3'b0;
        wire natural_word_hit = ~|((word_in_block ^ upper[2:0]) & ~ignore_word);
        wire natural_overlap = natural_block_hit && (line || natural_word_hit);
        wire natural_full = natural_block_hit && (line ? (&ignore_word) : natural_word_hit);
        assign overlaps[i] = tor ? tor_overlap : cfg[4] && natural_overlap;
        assign covers[i] = tor ? tor_full : natural_full;
    end

    logic [15:0] overlap_q, cover_q;
    logic [15:0] winner, allowed, exec_m, exec_su;
    for (genvar i = 0; i < 16; i++) begin : priority_entry
        if (i == 0) assign winner[i] = overlap_q[i];
        else assign winner[i] = overlap_q[i] && !(|overlap_q[i-1:0]);
        wire use_entry = winner[i] && cover_q[i];
        assign allowed[i] = use_entry &&
            ((privilege == 2'b11 && !pmp_cfg[i][7]) || (pmp_cfg[i][2:0] & access) == access);
        assign exec_su[i] = use_entry && pmp_cfg[i][2];
        assign exec_m[i] = use_entry && (!pmp_cfg[i][7] || pmp_cfg[i][2]);
    end
    logic [3:0] selected_index;
    always_comb begin
        selected_index = '0;
        for (int i = 0; i < 16; i++) selected_index |= {4{winner[i]}} & 4'(i);
    end
    assign req_ready = state == Idle && !rst;
    assign busy = state != Idle;
    assign rsp_valid = state == Complete && !rst;
    always_ff @(posedge clk) begin
        if (rst) state <= Idle;
        else case (state)
            Idle: if (req_valid) begin
                rsp_address <= req_address;
                rsp_bytes <= req_bytes;
                rsp_priv <= req_priv;
                rsp_access <= req_access;
                state <= Match;
            end
            Match: begin
                overlap_q <= overlaps;
                cover_q <= covers;
                state <= Resolve;
            end
            Resolve: begin
                rsp_match <= valid_request && |winner;
                rsp_index <= valid_request ? selected_index : '0;
                rsp_partial <= valid_request && |winner && !(|(winner & cover_q));
                rsp_allow <= valid_request && ((|allowed) || (!(|winner) && privilege == 2'b11));
                rsp_reachable32 <= valid_request && address[33:32] == 0;
                rsp_exec <= valid_request ? {!(|winner) || (|exec_m), |exec_su} : 2'b00;
                state <= Complete;
            end
            Complete: if (rsp_ready) state <= Idle;
        endcase
    end
`ifndef SYNTHESIS
    stable_result: assert property (@(posedge clk) disable iff (rst)
        rsp_valid && !rsp_ready |=> rsp_valid && $stable({rsp_address, rsp_bytes, rsp_priv,
            rsp_access, rsp_allow, rsp_reachable32, rsp_match, rsp_partial, rsp_index, rsp_exec}));
`endif
endmodule
`endif

`ifndef LM_SV32_TLB_SV
`define LM_SV32_TLB_SV
`include "lm_sv32_pkg.sv"

// Eight fully associative entries, ASIDLEN=0, round-robin insertion.
// A query owns its context until its response is consumed. Flush requests
// wait for that owner to drain, then invalidate every entry (including G).
// Fill and query are serialized; a pending flush takes priority over both.
// The caller drains old PTW reads before asking for the flush handshake.
module lm_sv32_tlb #(parameter bit PIPE_FETCH = 0) (
`ifdef LM_VIPT_FETCH_PAGED
    input logic fetch_lookup, fetch_available,
    input logic [19:0] fetch_vpn,
    output logic fetch_hit, fetch_level,
    output logic [21:0] fetch_ppn,
    output logic [7:0] fetch_flags,
`endif
    input logic clk,
    input logic rst,
    input logic flush_valid,
    output logic flush_ready,
    input logic fill_valid,
    output logic fill_ready,
    input logic [31:0] fill_va,
    input logic [21:0] fill_ppn,
    input logic [7:0] fill_flags,
    input logic fill_level,
    input logic req_valid,
    output logic req_ready,
    input logic [31:0] req_va,
    input logic [1:0] req_privilege,
    input logic [2:0] req_access,
    input logic req_sum,
    input logic req_mxr,
    output logic busy,
    output logic rsp_valid,
    input logic rsp_ready,
    output logic rsp_hit,
    output lm_sv32_pkg::pte_result_t rsp_result
);
    typedef enum logic [1:0] {Idle, Lookup, Evaluate, Complete} state_e;
    typedef struct packed {
        logic [19:0] vpn;
        logic level;
    } entry_t;
    state_e nn_state;
    entry_t [7:0] nn_entries;
    logic [7:0] nn_valid, nn_matches;
    logic [2:0] nn_insert;
    logic [31:0] nn_va;
    logic [1:0] nn_privilege;
    logic [2:0] nn_access;
    logic nn_sum, nn_mxr;
    logic nn_found;
    logic [2:0] nn_selected_index;
    logic nn_selected_level;
    logic [31:0] nn_pte;
    logic nn_level, nn_hit;

    // One packed payload per word; tags remain in packed storage with static
    // writes. Lookup already has a registered read boundary, so a synchronous
    // RAM replaces the payload mux without changing request/response latency.
    (* syn_ramstyle = "block_ram", ram_style = "block" *) logic [29:0] nn_payload [0:7];
    logic [29:0] nn_read_payload;
`ifdef LM_VIPT_FETCH_PAGED
    wire nn_fetch_read = fetch_lookup && fetch_available && nn_state == Idle && !flush_valid;
`endif
    always_ff @(posedge clk) begin
        if (fill_valid && fill_ready) nn_payload[nn_insert] <= {fill_ppn, fill_flags};
        if (nn_state == Lookup
`ifdef LM_VIPT_FETCH_PAGED
            || nn_fetch_read
`endif
        ) nn_read_payload <= nn_payload[nn_selected_index];
    end
    assign nn_pte = {nn_read_payload[29:8], 2'b00, nn_read_payload[7:0]};

    assign busy = nn_state != Idle;
    assign flush_ready = nn_state == Idle && !rst;
    assign fill_ready = nn_state == Idle && !flush_valid && !rst;
    assign req_ready = nn_state == Idle && !flush_valid && !fill_valid && !rst;
    assign rsp_valid = nn_state == Complete && !rst;

    // Lookup and fill are mutually exclusive owners. In Idle the comparators
    // serve overlap removal; in Lookup they serve the captured request.
    logic [19:0] nn_compare_vpn;
`ifdef LM_VIPT_FETCH_PAGED
    if (PIPE_FETCH) assign nn_compare_vpn = fetch_vpn;
    else
`endif
    assign nn_compare_vpn = nn_state == Idle ? fill_va[31:12] : nn_va[31:12];

`ifdef LM_VIPT_FETCH_PAGED
    // IA reads the same payload port as the slow owner. Its IF output holds
    // alongside the VIPT RAM outputs while the front end is stalled.
    always_ff @(posedge clk) if (fetch_lookup) begin
        fetch_hit <= nn_fetch_read && nn_found;
        fetch_level <= nn_selected_level;
    end
    assign {fetch_ppn, fetch_flags} = nn_read_payload;
`ifndef SYNTHESIS
    fetch_owns_read_port: assert property (@(posedge clk) disable iff (rst)
        nn_fetch_read |-> !req_valid && $onehot0(nn_matches));
`endif
`endif

    // Share ten four-input equalities per entry between lookup and fill.
    (* syn_keep = 1 *) wire [7:0] nn_upper_equal, nn_lower_equal;
    for (genvar entry = 0; entry < 8; entry++) begin : gen_compare
        (* syn_keep = 1 *) wire [9:0] pair_equal;
        for (genvar pair = 0; pair < 10; pair++) begin : gen_pair
            localparam logic [15:0] MATCH_TABLE = 16'h9009;
            assign pair_equal[pair] = MATCH_TABLE[{
                nn_entries[entry].vpn[pair*2+1], nn_compare_vpn[pair*2+1],
                nn_entries[entry].vpn[pair*2], nn_compare_vpn[pair*2]}];
        end
        assign nn_upper_equal[entry] = &pair_equal[9:5];
        assign nn_lower_equal[entry] = &pair_equal[4:0];
    end

    always_comb begin
        nn_found = 1'b0;
        nn_selected_index = '0;
        nn_selected_level = 1'b0;
        for (int i = 0; i < 8; i++) begin
            nn_matches[i] = nn_valid[i] && nn_upper_equal[i] &&
                (nn_entries[i].level || nn_lower_equal[i]);
            // Overlapping entries are removed at fill. The one-hot hit mask
            // selects the synchronous payload RAM read address.
            nn_found |= nn_matches[i];
            nn_selected_index |= 3'(i) & {3{nn_matches[i]}};
            nn_selected_level |= nn_entries[i].level && nn_matches[i];
        end
    end

    always_ff @(posedge clk) begin
        if (rst) begin
            nn_state <= Idle;
            nn_valid <= '0;
            nn_insert <= '0;
        end else begin
            if (flush_valid && flush_ready) begin
                nn_valid <= '0;
                nn_insert <= '0;
            end else if (fill_valid && fill_ready) begin
                nn_insert <= nn_insert + 1'b1;
                for (int i = 0; i < 8; i++) begin
                    if (3'(i) == nn_insert) begin
                        nn_entries[i] <= {fill_va[31:12], fill_level};
                        nn_valid[i] <= 1'b1;
                    end
                    else if (nn_upper_equal[i] &&
                             (fill_level || nn_entries[i].level || nn_lower_equal[i])) nn_valid[i] <= 1'b0;
                end
            end
            case (nn_state)
                Idle: if (req_valid && req_ready) begin
                    nn_va <= req_va;
                    nn_privilege <= req_privilege;
                    nn_access <= req_access;
                    nn_sum <= req_sum;
                    nn_mxr <= req_mxr;
                    nn_state <= Lookup;
                end
                Lookup: begin
                    nn_hit <= nn_found;
                    nn_level <= nn_selected_level;
                    nn_state <= Evaluate;
                end
                Evaluate: begin
                    rsp_hit <= nn_hit;
                    rsp_result <= nn_hit ? lm_sv32_pkg::evaluate_pte(nn_va, nn_pte, nn_level,
                        nn_privilege, nn_access, nn_sum, nn_mxr, 1'b0) : '0;
                    nn_state <= Complete;
                end
                Complete: if (rsp_ready) nn_state <= Idle;
                default: nn_state <= Idle;
            endcase
        end
    end

`ifndef SYNTHESIS
    lookup_context: assert property (@(posedge clk) disable iff (rst)
        nn_state == Lookup |-> nn_compare_vpn == nn_va[31:12]);
    fill_context: assert property (@(posedge clk) disable iff (rst)
        fill_valid && fill_ready |-> nn_compare_vpn == fill_va[31:12]);
    unique_match: assert property (@(posedge clk) disable iff (rst)
        nn_state == Lookup |-> $onehot0(nn_matches));
    lookup_index: assert property (@(posedge clk) disable iff (rst)
        nn_state == Lookup && nn_found |-> nn_matches[nn_selected_index]);
    response_stable: assert property (@(posedge clk) disable iff (rst)
        rsp_valid && !rsp_ready |=> rsp_valid && $stable({rsp_hit, rsp_result}));
    serialize_updates: assert property (@(posedge clk) disable iff (rst)
        busy |-> !flush_ready && !fill_ready && !req_ready);
    leaf_fill: assert property (@(posedge clk) disable iff (rst)
        fill_valid && fill_ready |-> fill_flags[0] && (fill_flags[1] || fill_flags[3]) &&
            !(fill_flags[2] && !fill_flags[1]) && fill_flags[6] &&
            (!fill_level || fill_ppn[9:0] == 10'b0));
`endif
endmodule

`endif

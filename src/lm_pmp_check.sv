`ifndef LM_PMP_CHECK_SV
`define LM_PMP_CHECK_SV

// One owned PMP query. Request capture, byte-span calculation, entry
// comparison (one entry per cycle) and result selection have separate boundaries.
// Config must remain stable from acceptance through result consumption.
// PMA and PA32 reachability are separate from the architectural PMP verdict.
module lm_pmp_check #(
    parameter bit PREFETCH_ENTRY = 1'b0
) (
    input logic clk,
    input logic rst,
    input logic [15:0][7:0] pmp_cfg,
    input logic [15:0][31:0] pmp_addr,
    input logic req_valid,
    output logic req_ready,
    input logic [33:0] req_address,
    input logic [5:0] req_bytes,
    input logic [1:0] req_priv,
    input logic [2:0] req_access,
    output logic busy,
    output logic rsp_valid,
    input logic rsp_ready,
    output logic rsp_allow,
    output logic rsp_reachable32,
    output logic rsp_match,
    output logic [3:0] rsp_index,
    output logic rsp_partial,
    output logic [33:0] rsp_address,
    output logic [5:0] rsp_bytes,
    output logic [1:0] rsp_priv,
    output logic [2:0] rsp_access
);
    typedef enum logic [2:0] {Idle, Span, Compare, Resolve, Complete} state_e;
    state_e nn_state;
    logic [33:0] nn_address;
    logic [5:0] nn_bytes;
    logic [1:0] nn_priv;
    logic [2:0] nn_access;
    logic [34:0] nn_last;
    logic nn_shape_ok, nn_reachable32;
    wire [34:0] nn_last_next = {1'b0, nn_address} + 35'(nn_bytes) - 35'd1;
    wire nn_shape_next = nn_bytes != 0 && nn_bytes <= 32 &&
                         nn_priv != 2'b10 && (|nn_access) && !nn_last_next[34];
    logic nn_match_found, nn_match_full, nn_match_permissions;
    logic [3:0] nn_match_index;
    logic [3:0] nn_group;
    logic [31:0] nn_previous_address;
    logic [39:0] nn_entry;
    if (PREFETCH_ENTRY) begin : gen_prefetch_entry
        // Span fetches entry zero while calculating the request's byte span.
        // Each comparison fetches its successor for the following cycle.
        // Configuration stays fixed for the query, so the selected entry
        // and TOR predecessor remain aligned without adding a scan cycle.
        wire [3:0] nn_next_group = nn_group + 1'b1;
        always_ff @(posedge clk) begin
            if (nn_state == Span) nn_entry <= {pmp_cfg[0], pmp_addr[0]};
            else if (nn_state == Compare)
                nn_entry <= {pmp_cfg[nn_next_group], pmp_addr[nn_next_group]};
        end
`ifndef SYNTHESIS
        prefetched_entry_owned: assert property (@(posedge clk) disable iff (rst)
            nn_state == Compare |-> nn_entry == {pmp_cfg[nn_group], pmp_addr[nn_group]});
`endif
    end else begin : gen_live_entry
        assign nn_entry = {pmp_cfg[nn_group], pmp_addr[nn_group]};
    end
    wire [0:0] nn_overlap_next, nn_full_next, nn_permissions_next;

    assign req_ready = nn_state == Idle && !rst;
    assign busy = nn_state != Idle;
    assign rsp_valid = nn_state == Complete && !rst;
    assign rsp_address = nn_address;
    assign rsp_bytes = nn_bytes;
    assign rsp_priv = nn_priv;
    assign rsp_access = nn_access;

    for (genvar lane = 0; lane < 1; lane++) begin : gen_compare
        wire [31:0] nn_pmp_address = nn_entry[31:0];
        wire [7:0] nn_cfg = nn_entry[39:32];
        // Every PMP boundary is word aligned at G=0. Compare the first and
        // last addressed words; shape/overflow still use the full byte PA.
        // TOR keeps its exclusive upper boundary, avoiding a wide subtract.
        wire nn_tor = nn_cfg[4:3] == 2'b01;
        wire [31:0] nn_napot_mask;
        assign nn_napot_mask[0] = &nn_cfg[4:3];
        for (genvar bit_index = 1; bit_index < 32; bit_index++) begin : gen_napot
            assign nn_napot_mask[bit_index] = (&nn_cfg[4:3]) &&
                                                (&nn_pmp_address[bit_index-1:0]);
        end
        wire [31:0] nn_first = nn_tor ? nn_previous_address :
                                        nn_pmp_address & ~nn_napot_mask;
        wire [31:0] nn_limit = nn_pmp_address | nn_napot_mask;
        wire nn_enabled = nn_tor ? nn_pmp_address > nn_previous_address : nn_cfg[4];
        wire nn_start_below = nn_address[33:2] < nn_limit ||
                                (!nn_tor && nn_address[33:2] == nn_limit);
        wire nn_last_below = nn_last[33:2] < nn_limit ||
                                (!nn_tor && nn_last[33:2] == nn_limit);
        assign nn_overlap_next[lane] = nn_shape_ok && nn_enabled &&
            nn_start_below && nn_last[33:2] >= nn_first;
        assign nn_full_next[lane] = nn_address[33:2] >= nn_first && nn_last_below;
        assign nn_permissions_next[lane] = (nn_priv == 2'b11 && !nn_cfg[7]) ||
                                             ((nn_cfg[2:0] & nn_access) == nn_access);
    end
    always_ff @(posedge clk) begin
        if (rst) begin
            nn_state <= Idle;
        end else begin
            case (nn_state)
                Idle: if (req_valid) begin
                    nn_address <= req_address;
                    nn_bytes <= req_bytes;
                    nn_priv <= req_priv;
                    nn_access <= req_access;
                    nn_state <= Span;
                end
                Span: begin
                    nn_last <= nn_last_next;
                    nn_shape_ok <= nn_shape_next;
                    nn_reachable32 <= !(|nn_address[33:32]) && !(|nn_last_next[34:32]);
                    nn_group <= 4'b0;
                    nn_match_found <= 1'b0;
                    nn_match_full <= 1'b0;
                    nn_match_permissions <= 1'b0;
                    nn_match_index <= '0;
                    nn_previous_address <= '0;
                    nn_state <= Compare;
                end
                Compare: begin
                    // Ascending entry order gives the first overlap ownership.
                    // Later full/allow matches cannot replace an earlier partial
                    // or denied match. Keep all 16 scan cycles for fixed latency.
                    if (nn_overlap_next[0] && !nn_match_found) begin
                        nn_match_found <= 1'b1;
                        nn_match_full <= nn_full_next[0];
                        nn_match_permissions <= nn_permissions_next[0];
                        nn_match_index <= nn_group;
                    end
                    nn_group <= nn_group + 1'b1;
                    // The previous entry's address is needed even when its
                    // mode is OFF. Preserve it independently of match bits.
                    nn_previous_address <= nn_entry[31:0];
                    if (&nn_group) nn_state <= Resolve;
                end
                Resolve: begin
                    rsp_allow <= nn_shape_ok && (nn_match_found ?
                        (nn_match_full && nn_match_permissions) : nn_priv == 2'b11);
                    rsp_reachable32 <= nn_shape_ok && nn_reachable32;
                    rsp_match <= nn_match_found;
                    rsp_index <= nn_match_index;
                    rsp_partial <= nn_match_found && !nn_match_full;
                    nn_state <= Complete;
                end
                Complete: if (rsp_ready) nn_state <= Idle;
                default: nn_state <= Idle;
            endcase
        end
    end

`ifndef SYNTHESIS
    config_stable: assert property (@(posedge clk) disable iff (rst)
        (busy || (req_valid && req_ready)) |=> $stable({pmp_cfg, pmp_addr}));
    result_stable: assert property (@(posedge clk) disable iff (rst)
        rsp_valid && !rsp_ready |=> rsp_valid && $stable({rsp_allow, rsp_reachable32,
            rsp_match, rsp_index, rsp_partial, rsp_address, rsp_bytes, rsp_priv, rsp_access}));
    first_match_held: assert property (@(posedge clk) disable iff (rst)
        nn_state == Compare && nn_match_found |=> nn_match_found &&
            $stable({nn_match_index, nn_match_full, nn_match_permissions}));
`endif
endmodule
`endif

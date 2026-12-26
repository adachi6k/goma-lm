`ifndef LM_DCACHE_SV
`define LM_DCACHE_SV
`include "lm_region_pkg.sv"

// Two-way physically tagged cache. The blocking port owns misses, fills,
// maintenance, and uncached transfers. The optional EX port reads both ways
// by virtual page offset; only a certified physical match can complete in MM.
// In WRITEBACK mode, a certified stream-store hit marked local updates the
// resident line and marks it dirty. Other stores write through to memory;
// PIPE_DATA also updates a resident word after a successful external response.
module lm_dcache #(
    parameter int unsigned SET_BITS = 6,
    parameter bit PIPE_DATA = 0,
    parameter bit PIPE_STORES = 0,
    parameter bit WRITEBACK = 0,
    parameter lm_region_pkg::region_map_t REGIONS = '0
) (
`ifdef LM_VIPT_DATA_PIPELINE
    input logic stream_lookup,
    input logic [SET_BITS+2:0] stream_word,
    input logic [31:0] stream_pa,
    input logic stream_machine,
    input logic stream_write,
    input logic [3:0] line_rights,
    output logic stream_hit,
    output logic [31:0] stream_data,
`endif
`ifdef LM_VIPT_STORE_PIPELINE
    input logic stream_hold, stream_store, stream_local_store,
    output logic stream_store_hit,
    input logic [31:0] stream_store_data,
    input logic [3:0] stream_strb,
`endif
    input logic clk,
    input logic rst,
    input logic invalidate,
    input logic pmp_invalidate,
    input logic external_write_pending,
    output logic invalidate_done,
    output logic busy,
    // Page-offset set from the current virtual address. Only RAM reads use it.
    input logic [SET_BITS-1:0] virtual_set,
    input logic req_valid,
    output logic req_ready,
    input logic [31:0] req_address,
    input logic [1:0] req_privilege,
    input logic req_write,
    input logic req_pte,
    input logic [31:0] req_data,
    input logic [3:0] req_strb,
    output logic rsp_valid,
    output logic [31:0] rsp_data,
    output logic rsp_error,
    // Accepted only after normal work drains; completion is held for consume.
    // A dirty line is written back before maintenance completes. CLEAN keeps
    // it valid; INVAL/FLUSH set maint_invalidate to remove it. In WRITEBACK
    // mode maint_all cleans all dirty lines and preserves their validity.
    // External readers require a clean before consuming dirty CPU stores.
    input logic maint_req,
    output logic maint_ready,
    input logic [31:0] maint_address,
    input logic maint_invalidate,
    input logic maint_all,
    output logic maint_done,
    input logic maint_consume,
    output logic check_req,
    output logic [33:0] check_address,
    output logic [1:0] check_privilege,
    input logic check_ready,
    input logic check_valid,
    input logic check_allow,
    output logic check_consume,
    output logic bus_req,
    output logic [31:0] bus_address,
    output logic bus_write,
    output logic [31:0] bus_data,
    output logic [3:0] bus_strb,
    input logic bus_ready,
    input logic bus_valid,
    input logic [31:0] bus_rdata,
    input logic bus_error,
    output logic event_hit,
    output logic event_miss,
    output logic event_fill,
    output logic event_bypass,
    output logic event_store,
    output logic [1:0] writeback_owner
);
    localparam int unsigned SETS = 1 << SET_BITS;
    localparam int unsigned TAG_BITS = 27 - SET_BITS;
    // A whole-line read permission belongs to the effective PMP class that
    // filled it. M and S/U can have different rights to the same PA.
    localparam int unsigned META_MSB = TAG_BITS + 1 + 4*int'(PIPE_DATA);
    typedef enum logic [4:0] {
        Idle, Lookup, Pma, CheckRequest, CheckResponse, FillRequest, FillResponse,
        DemandRequest, DemandResponse, ReplyCached, ReplyUncached, Restart,
        MaintLookup, MaintComplete, HitData, Install,
        WritebackRead, WritebackOffer, WritebackReply, WritebackFinish,
        ScanRead, ScanCheck, ScanNext
    } state_e;
    state_e nn_state;
    // Dirty lines hold data from stores authorized at admission. This trial
    // uses the cache RAM's existing read port to drain one 32-bit word at a time.
    logic [SETS-1:0] nn_dirty [2];
    logic nn_wb_way, nn_wb_maint;
    logic nn_maint_all, nn_scan_way;

    wire nn_wb_active = WRITEBACK && (nn_state == WritebackRead ||
        nn_state == WritebackOffer || nn_state == WritebackReply || nn_state == WritebackFinish);
    // 1 is a demand victim; 2 is a line operation or a full clean.
    // This remains stable from the offer through the response.
    assign writeback_owner = nn_wb_active ? (nn_wb_maint ? 2'd2 : 2'd1) : 2'd0;
    logic [31:0] nn_address, nn_data, nn_result;
    logic [3:0] nn_strb;
    logic [1:0] nn_privilege;
    logic nn_pte;
    logic nn_write, nn_error, nn_invalidated, nn_victim, nn_invalidate_q;
    logic nn_maint_invalidate, nn_clearing;
    logic [SET_BITS-1:0] nn_clear_set;
    logic [2:0] nn_beat;
    logic [4:0] nn_pma_byte;
    lm_region_pkg::request_attr_t nn_attr, nn_first_attr;
    logic [1:0][31:0] nn_data_q;
    logic [1:0][META_MSB:0] nn_tag_q;
    logic [META_MSB:0] nn_meta0;
    logic nn_touch_q, nn_touch_way;
    wire [1:0] nn_valid_q = {nn_tag_q[1][TAG_BITS], nn_tag_q[0][TAG_BITS]};
    wire [SET_BITS-1:0] nn_set = nn_address[SET_BITS+4:5];
    wire [TAG_BITS-1:0] nn_tag = nn_address[31:SET_BITS+5];
    wire [TAG_BITS-1:0] nn_compare_tag = nn_state == Idle ? req_address[31:SET_BITS+5] : nn_tag;
    wire [1:0] nn_hit = nn_valid_q &
        {nn_tag_q[1][TAG_BITS-1:0] == nn_compare_tag, nn_tag_q[0][TAG_BITS-1:0] == nn_compare_tag};
    wire nn_accept = req_valid && req_ready;
    wire nn_maint_accept = maint_req && maint_ready;
    wire nn_poison = nn_invalidated || invalidate || nn_invalidate_q;
    wire nn_available = nn_state == Idle && !nn_clearing && !invalidate &&
                        !nn_invalidate_q && !external_write_pending && !rst;
    logic nn_probed;
    logic [SET_BITS-1:0] nn_probed_set;
    wire nn_stream_read;
`ifdef LM_VIPT_DATA_PIPELINE
    logic [1:0][31:0] nn_stream_data;
    logic [1:0] nn_stream_match;
    logic [1:0] stream_tag_match;
`ifdef LM_VIPT_LOAD_FORWARD
    logic [1:0][3:0] word_rights;
`endif
    logic [3:0] nn_install_rights;
    // The PMA scan precedes the PMP check. All bytes of an installed line
    // are ordinary readable memory; a write also needs idempotent writable RAM.
    always_ff @(posedge clk) if (check_consume && check_allow)
        nn_install_rights <= {line_rights[3:2] & {2{nn_first_attr.pma.writable &&
                              nn_first_attr.pma.write_idempotent}}, line_rights[1:0]};
    logic nn_stream_read_q;
    assign nn_stream_read = PIPE_DATA && stream_lookup && nn_available &&
                            !req_valid && !maint_req && !nn_touch_q;
    wire hold_operands;
`ifdef LM_VIPT_STORE_PIPELINE
    assign hold_operands = PIPE_STORES && stream_hold;
`else
    assign hold_operands = 1'b0;
`endif
    always_ff @(posedge clk) begin
        if (!hold_operands) nn_stream_read_q <= nn_stream_read;
        else if (!nn_available) nn_stream_read_q <= 1'b0;
    end
`ifdef LM_VIPT_STORE_PIPELINE
    // A WT does not consume the old data architecturally. The debugger
    // interlocks its offer before grant. A same-edge invalidate discards the
    // local update; only an acknowledged write can subsequently retire.
    wire write_available = nn_state == Idle && !nn_clearing && !nn_invalidate_q &&
                           !external_write_pending && !rst;
    assign stream_store_hit = nn_stream_read_q && write_available && |nn_stream_match;
`endif
    assign stream_hit = nn_stream_read_q && nn_available && |nn_stream_match;
`ifdef LM_VIPT_LOAD_FORWARD
    // The physical tag selects a word. The separate permission-qualified hit
    // controls whether that word may be forwarded or committed.
    assign stream_data = stream_tag_match[1] ? nn_stream_data[1] : nn_stream_data[0];
`else
    assign stream_data = nn_stream_match[1] ? nn_stream_data[1] : nn_stream_data[0];
`endif
`else
    assign nn_stream_read = 1'b0;
`endif
    wire nn_wb_replace = WRITEBACK && nn_dirty[nn_victim][nn_set];
    wire nn_wb_maintenance = WRITEBACK &&
        ((nn_hit[0] && nn_dirty[0][nn_set]) || (nn_hit[1] && nn_dirty[1][nn_set]));
    wire nn_wb_victim_done = nn_state == WritebackFinish && !nn_wb_maint && !nn_poison;
    wire nn_wb_maint_done = nn_state == WritebackFinish && nn_wb_maint && !nn_maint_all;
`ifdef LM_VIPT_STORE_PIPELINE
    if (WRITEBACK) begin : gen_dirty
        wire finish = nn_state == WritebackFinish;
        wire [SET_BITS-1:0] dirty_set = finish ? nn_set : stream_pa[SET_BITS+4:5];
        wire mark_dirty = stream_store && stream_local_store && !invalidate;
        wire [1:0] dirty_we = finish ? (2'b01 << nn_wb_way) :
            (nn_stream_match & {2{mark_dirty}});
        for (genvar set_idx=0; set_idx<SETS; set_idx++) begin : gen_dirty_set
            wire selected = dirty_set == SET_BITS'(set_idx);
            for (genvar way=0; way<2; way++) begin : gen_way_dirty
                always_ff @(posedge clk)
                    if (rst || (selected && dirty_we[way]))
                        nn_dirty[way][set_idx] <= !rst && !finish;
            end
        end
`ifndef SYNTHESIS
        // A board-wide invalidate or warm reset cannot discard dirty state.
        // This benchmark profile excludes those operations while dirty.
        assert property (@(posedge clk) !rst && invalidate |-> !(|nn_dirty[0]) && !(|nn_dirty[1]));
        assert property (@(posedge clk) !rst && nn_state == WritebackReply && bus_valid |-> !bus_error);
`endif
    end else
`endif
    if (1'b1) begin : gen_clean_only
        assign nn_dirty[0] = '0;
        assign nn_dirty[1] = '0;
    end

    wire nn_probe = nn_available && !req_valid && !maint_req && !nn_stream_read;
    wire nn_use_probe = nn_accept && !req_write && nn_probed &&
                        nn_probed_set == req_address[SET_BITS+4:5];
    wire nn_lookup = nn_state == Lookup || nn_use_probe;
    wire nn_write_data = nn_state == FillResponse && bus_valid && !bus_error;
    // Tag publication gets its own RAM cycle after the eighth data write.
    wire nn_write_tag = nn_state == Install;
    wire nn_install = nn_write_tag && !nn_poison && !external_write_pending && !nn_clearing;
    wire nn_remove_victim = nn_wb_victim_done ||
        (nn_state == CheckResponse && check_valid && check_allow && !nn_wb_replace);
    wire nn_remove_hit = (!PIPE_DATA && nn_state == Lookup && nn_write) ||
                         ((nn_state == MaintLookup && !nn_wb_maintenance || nn_wb_maint_done) && nn_maint_invalidate);
    logic [1:0] nn_store_hit;
    wire nn_finish_store = PIPE_DATA && nn_state == DemandResponse && nn_write && bus_valid;
    wire nn_drop_store_line = bus_error || nn_poison || external_write_pending;
    wire [31:0] nn_lane_mask = {{8{nn_strb[3]}}, {8{nn_strb[2]}}, {8{nn_strb[1]}}, {8{nn_strb[0]}}};
    wire nn_read_lookup = (nn_state == Lookup && !nn_write && !nn_poison && !external_write_pending) || nn_use_probe;
    wire nn_touch = nn_read_lookup && |nn_hit;
    wire [31:0] nn_next_address = maint_req ? maint_address : req_address;
    wire [SET_BITS+2:0] nn_ram_word = nn_state == Idle ? nn_next_address[SET_BITS+4:2] :
        (nn_state == FillRequest || nn_state == FillResponse || nn_wb_active) ? {nn_set, nn_beat} : nn_address[SET_BITS+4:2];
    wire [SET_BITS-1:0] nn_ram_set = nn_clearing ? nn_clear_set : nn_state != Idle ? nn_set :
        (req_valid || maint_req) ? nn_next_address[SET_BITS+4:5] : virtual_set;

    function automatic logic uniform_map(input lm_region_pkg::region_map_t map);
        logic uniform;
        uniform = 1'b1;
        for (int i = 0; i < lm_region_pkg::REGION_RULES; i++)
            uniform &= !map[i].region.enabled || map[i].region.mask[4:0] == 0;
        return uniform;
    endfunction
`ifdef LM_VIPT_LOAD_FORWARD
    localparam bit UNIFORM_MAP = lm_region_pkg::uniform_cacheable_lines(REGIONS);
    wire uniform_line = UNIFORM_MAP || lm_region_pkg::line_uniform(nn_address, REGIONS);
    // On this map a cacheable demand certifies the whole line. A word-only
    // bypass still needs the descriptor of the exact demand address.
    assign nn_attr = lm_region_pkg::decode(UNIFORM_MAP ? nn_address : {nn_address[31:5], nn_pma_byte}, REGIONS);
`else
    localparam bit UNIFORM_MAP = uniform_map(REGIONS);
    wire uniform_line = UNIFORM_MAP;
    assign nn_attr = lm_region_pkg::decode({nn_address[31:5], nn_pma_byte}, REGIONS);
`endif
    // Executability is irrelevant for data: ordinary non-executable RAM caches.
    wire nn_pma_ok = nn_attr.pma.kind == lm_region_pkg::MEM_MAIN &&
        nn_attr.pma.read_idempotent && nn_attr.pma.cacheable && !nn_attr.pma.word_only &&
        (UNIFORM_MAP || nn_pma_byte == 0 ||
         ({nn_attr.pma.readable, nn_attr.pma.writable, nn_attr.pma.executable,
           nn_attr.pma.write_idempotent, nn_attr.pma.amo_word, nn_attr.pma.lrsc_word, nn_attr.route} ==
          {nn_first_attr.pma.readable, nn_first_attr.pma.writable, nn_first_attr.pma.executable,
           nn_first_attr.pma.write_idempotent, nn_first_attr.pma.amo_word, nn_first_attr.pma.lrsc_word,
           nn_first_attr.route}));

    // Each port addresses one way of an 18-bit dual-port block. Both tags
    // have the same virtual set, even when either way updates its metadata.
`ifdef LM_VIPT_STORE_PIPELINE
    logic [1:0] tag_we;
    logic [1:0][SET_BITS-1:0] tag_set;
    logic [1:0][17:0] tag_low_in, tag_low_out;
    if (PIPE_STORES) begin : gen_tag_bank
`ifdef LM_GW5A_DTAG_BSRAM
        // A and B occupy disjoint word ranges, so there is no mixed-port
        // collision. ADA/B[1:0] enable both 9-bit lanes when writing.
        DPX9B #(.READ_MODE0(1'b0), .READ_MODE1(1'b0),
              .WRITE_MODE0(2'b01), .WRITE_MODE1(2'b01), .BIT_WIDTH_0(18), .BIT_WIDTH_1(18)) low_tags_ram (
            .CLKA(clk), .CLKB(clk), .CEA(!hold_operands || tag_we[0]), .CEB(!hold_operands || tag_we[1]),
            .OCEA(1'b1), .OCEB(1'b1), .RESETA(1'b0), .RESETB(1'b0), .BLKSELA(3'b0), .BLKSELB(3'b0),
            .ADA({10'({1'b0, tag_set[0]}), 4'b0011}), .ADB({10'({1'b1, tag_set[1]}), 4'b0011}),
            .WREA(tag_we[0]), .WREB(tag_we[1]), .DIA(tag_low_in[0]), .DIB(tag_low_in[1]),
            .DOA(tag_low_out[0]), .DOB(tag_low_out[1]));
`else
        (* syn_ramstyle = "block_ram", ram_style = "block" *)
            logic [17:0] low_tags [0:2*SETS-1];
        for (genvar port = 0; port < 2; port++) begin : gen_port
            wire [SET_BITS:0] addr = {1'(port), tag_set[port]};
            always_ff @(posedge clk) begin
                if (tag_we[port]) begin
                    low_tags[addr] <= tag_low_in[port];
                    tag_low_out[port] <= tag_low_in[port];
                end else if (!hold_operands) tag_low_out[port] <= low_tags[addr];
            end
        end
`endif
    end
    // Only addresses matching a positive cacheability rule can install a
    // line. Bits fixed across *all* such rules can be wired at readout.
    // The incoming PA still participates in a full-width tag comparison.
    function automatic logic [31:0] constant_cache_bits(input bit value);
        logic [31:0] fixed;
        fixed = '1;
        for (int r = 0; r < lm_region_pkg::REGION_RULES; r++)
            if (REGIONS[r].region.enabled && REGIONS[r].update_fields.cacheable &&
                REGIONS[r].value.pma.cacheable)
                fixed &= REGIONS[r].region.mask & (value ? REGIONS[r].region.base : ~REGIONS[r].region.base);
        return fixed;
    endfunction
    localparam logic [31:0] CACHE_ONES = constant_cache_bits(1);
    localparam logic [31:0] CACHE_FIXED = CACHE_ONES | constant_cache_bits(0);
    localparam logic [META_MSB:0] META_VARIABLE = ~((META_MSB+1)'(CACHE_FIXED >> (SET_BITS+5)) &
                                                     (META_MSB+1)'({TAG_BITS{1'b1}}));
    localparam logic [TAG_BITS-1:0] TAG_ONES = CACHE_ONES[31:SET_BITS+5];
`endif
    for (genvar way = 0; way < 2; way++) begin : gen_way
        // A single port serves both payload and metadata. Data occupies the
        // first SETS*8 words; the blocking implementation packs metadata
        // after the operands. A simultaneous WT write needs independent tag
        // and operand read ports.
`ifdef LM_VIPT_LOAD_FORWARD
        localparam int WORD_BITS = PIPE_STORES ? 36 : 32;
`else
        localparam int WORD_BITS = 32;
`endif
        (* syn_ramstyle = "block_ram", ram_style = "block" *)
            logic [WORD_BITS-1:0] nn_words [0:SETS*(PIPE_STORES ? 8 : 16)-1];
        logic [31:0] nn_ram_q;
        logic nn_tag_write;
        logic [META_MSB:0] nn_tag_data;
        wire nn_tag_read = (nn_state == Idle && !nn_use_probe) || nn_state == Restart;
        wire [SET_BITS-1:0] read_set;
`ifdef LM_VIPT_DATA_PIPELINE
        if (PIPE_DATA) begin : gen_stream_read
            assign read_set = nn_stream_read ? stream_word[SET_BITS+2:3] : nn_ram_set;
            if (PIPE_STORES) assign nn_stream_data[way] = nn_ram_q;
            else always_ff @(posedge clk) if (nn_stream_read)
                nn_stream_data[way] <= nn_words[{1'b0, stream_word}];
`ifdef LM_VIPT_LOAD_FORWARD
            wire [3:0] rights = PIPE_STORES ? word_rights[way] : nn_tag_q[way][META_MSB -: 4];
`else
            wire [3:0] rights = nn_tag_q[way][META_MSB -: 4];
`endif
            wire tag_equal;
            if (PIPE_STORES) begin : gen_physical_compare
                localparam int unsigned GROUPS = (TAG_BITS+3)/4;
                (* syn_keep = 1 *) wire [GROUPS-1:0] equal_group;
                for (genvar g=0; g<GROUPS; g++) begin
                    localparam int N = TAG_BITS-4*g < 4 ? TAG_BITS-4*g : 4;
                    assign equal_group[g] = nn_tag_q[way][4*g+:N] == stream_pa[SET_BITS+5+4*g+:N];
                end
                assign tag_equal = &equal_group;
            end else assign tag_equal = nn_tag_q[way][TAG_BITS-1:0] == stream_pa[31:SET_BITS+5];
            assign stream_tag_match[way] = nn_valid_q[way] && tag_equal;
            wire pmp_current;
            if (WRITEBACK) begin : gen_pmp_current
                // Permissions in the data RAM certify a whole fill. An old
                // certificate cannot be refreshed by a single-word update.
                logic [SETS-1:0] certified;
                for (genvar set_idx=0; set_idx<SETS; set_idx++) begin : gen_set
                    always_ff @(posedge clk)
                        if (rst || invalidate || pmp_invalidate)
                            certified[set_idx] <= 1'b0;
                        else if (nn_install && nn_victim == 1'(way) && nn_set == SET_BITS'(set_idx))
                            certified[set_idx] <= 1'b1;
                end
                logic [SET_BITS-1:0] stream_set_q;
                always_ff @(posedge clk)
                    if (nn_stream_read && !hold_operands) stream_set_q <= read_set;
                assign pmp_current = certified[stream_set_q] && !pmp_invalidate;
            end else assign pmp_current = 1'b1;
            assign nn_stream_match[way] = stream_tag_match[way] && pmp_current &&
                                          rights[{stream_write, stream_machine}];
        end else begin : gen_no_stream_read
            assign read_set = nn_ram_set;
            assign nn_stream_data[way] = '0;
            assign stream_tag_match[way] = 1'b0;
            assign nn_stream_match[way] = 1'b0;
        end
`else
        assign read_set = nn_ram_set;
`endif
        wire [SET_BITS+3:0] nn_tag_address = {1'b1, 3'b000, read_set};
        wire [SET_BITS+3:0] nn_ram_address = nn_tag_write || nn_tag_read ?
            nn_tag_address : {1'b0, nn_ram_word};
        wire update_store_word = nn_finish_store && nn_store_hit[way] && !nn_drop_store_line;
        wire nn_ram_write = nn_tag_write || (nn_write_data && nn_victim == 1'(way)) || update_store_word;
        wire [31:0] merged_store_word = (nn_ram_q & ~nn_lane_mask) | (nn_data & nn_lane_mask);
        wire [31:0] nn_ram_data = nn_tag_write ? 32'(nn_tag_data) :
                                  update_store_word ? merged_store_word : bus_rdata;
        assign nn_data_q[way] = nn_ram_q;
        // A prepared load can consume these tags at admission. Slow lookups
        // and maintenance use the same output and corresponding way snapshot.
        always_comb begin
            nn_tag_write = 1'b0;
            // An invalid line has no observable tag or LRU value. Way one
            // needs no read/modify/write feedback; only way zero preserves
            // the other resident line while updating the shared LRU bit.
            nn_tag_data = way == 0 ? nn_meta0 : '0;
            if (nn_clearing) begin
                nn_tag_write = 1'b1;
                nn_tag_data = '0;
            end else if ((nn_remove_hit && nn_hit[way]) ||
                         (nn_finish_store && nn_store_hit[way] && nn_drop_store_line)) begin
                nn_tag_write = 1'b1;
                nn_tag_data = '0;
            end else if (nn_remove_victim && nn_victim == 1'(way)) begin
                nn_tag_write = 1'b1;
                nn_tag_data = '0;
            end else if (nn_write_tag) begin
                if (nn_victim == 1'(way)) begin
                    nn_tag_write = 1'b1;
                    nn_tag_data[TAG_BITS:0] = {nn_install, nn_tag};
`ifdef LM_VIPT_DATA_PIPELINE
                    if (PIPE_DATA) nn_tag_data[META_MSB -: 4] = nn_install_rights;
`endif
                end
                if (way == 0) begin
                    nn_tag_write = 1'b1;
                    nn_tag_data[TAG_BITS+1] = !nn_victim;
                end
            end else if (way == 0 && nn_touch_q) begin
                nn_tag_write = 1'b1;
                nn_tag_data[TAG_BITS+1] = !nn_touch_way;
            end
        end
`ifndef SYNTHESIS
        wire [TAG_BITS+1:0] nn_tags [0:SETS-1];
`endif
`ifdef LM_VIPT_DATA_PIPELINE
        if (PIPE_STORES) begin : gen_stream_memory
`ifdef LM_VIPT_STORE_PIPELINE
`ifdef LM_VIPT_LOAD_FORWARD
            logic [TAG_BITS-1:16] tag_high [0:SETS-1];
            logic [TAG_BITS-1:16] high_q;
            wire [META_MSB:0] writable_tag = nn_tag_data & META_VARIABLE;
            assign tag_we[way] = nn_tag_write;
            assign tag_set[way] = read_set;
            assign tag_low_in[way] = {writable_tag[TAG_BITS+1:TAG_BITS], writable_tag[15:0]};
            assign nn_tag_q[way] = {word_rights[way], tag_low_out[way][17:16], high_q, tag_low_out[way][15:0]} | (META_MSB+1)'(TAG_ONES);
            always_ff @(posedge clk) begin
                if (nn_tag_write) begin
                    tag_high[read_set] <= writable_tag[TAG_BITS-1:16];
                    high_q <= writable_tag[TAG_BITS-1:16];
                end else if (!hold_operands) high_q <= tag_high[read_set];
            end
`else
            logic [META_MSB:18] tag_high [0:SETS-1];
            logic [META_MSB:18] high_q;
            wire [META_MSB:0] writable_tag = nn_tag_data & META_VARIABLE;
            assign tag_we[way] = nn_tag_write;
            assign tag_set[way] = read_set;
            assign tag_low_in[way] = {writable_tag[META_MSB], writable_tag[TAG_BITS], writable_tag[15:0]};
            wire [META_MSB:18] high_in = {writable_tag[META_MSB-1:TAG_BITS+1], writable_tag[TAG_BITS-1:16]};
            assign nn_tag_q[way] = {tag_low_out[way][17], high_q[META_MSB:TAG_BITS+2],
                                    tag_low_out[way][16], high_q[TAG_BITS+1:18], tag_low_out[way][15:0]} | (META_MSB+1)'(TAG_ONES);
            always_ff @(posedge clk) begin
                if (nn_tag_write) begin
                    tag_high[read_set] <= high_in;
                    high_q <= high_in;
                end else if (!hold_operands) high_q <= tag_high[read_set];
            end
`endif
`endif
            wire [SET_BITS+2:0] read_word = nn_stream_read ? stream_word : nn_ram_word;
`ifdef LM_VIPT_STORE_PIPELINE
            wire update_hit = stream_store && nn_stream_match[way] && !invalidate;
            wire [31:0] lane_mask = {{8{stream_strb[3]}}, {8{stream_strb[2]}},
                                     {8{stream_strb[1]}}, {8{stream_strb[0]}}};
            wire [31:0] store_word = (nn_stream_data[way] & ~lane_mask) | (stream_store_data & lane_mask);
`else
            wire update_hit = 1'b0;
            wire [31:0] store_word = '0;
`endif
            wire write_word = update_hit || update_store_word || (nn_write_data && nn_victim == 1'(way));
            wire [SET_BITS+2:0] write_index = update_hit ? stream_pa[SET_BITS+4:2] : nn_ram_word;
            wire [31:0] write_value = update_hit ? store_word : update_store_word ? merged_store_word : bus_rdata;
`ifdef LM_VIPT_LOAD_FORWARD
            // Four spare bits of each 36-bit RAM word carry the fill's PMP
            // certificate. A partial WT preserves those bits. Collision bypass
            // forwards the word and its certificate from the same write.
            logic [35:0] read_q, forwarded_q;
            wire [35:0] payload = {nn_write_data ? nn_install_rights : word_rights[way], write_value};
`ifdef LM_GW5A_DTAG_BSRAM
            if (SET_BITS <= 6) begin : gen_native_payload
                SDPX9B #(.READ_MODE(1'b0), .BIT_WIDTH_0(36), .BIT_WIDTH_1(36)) data_ram (
                    .CLKA(clk), .CLKB(clk), .CEA(write_word), .CEB(!hold_operands), .OCE(1'b1), .RESET(1'b0),
                    .BLKSELA(3'b0), .BLKSELB(3'b0), .ADA({9'(write_index), 5'b01111}),
                    .ADB({9'(read_word), 5'b00000}), .DI(payload), .DO(read_q));
            end else
`endif
            if (1'b1) begin : gen_inferred_payload
                always_ff @(posedge clk) begin
                    if (write_word) nn_words[write_index] <= payload;
                    if (!hold_operands) read_q <= nn_words[read_word];
                end
            end
            logic collision_q;
            always_ff @(posedge clk) if (!hold_operands) begin
                collision_q <= write_word && write_index == read_word;
                if (write_word) forwarded_q <= payload;
            end
            assign {word_rights[way], nn_ram_q} = collision_q ? forwarded_q : read_q;
`else
            logic [31:0] read_q, forwarded_q;
            logic collision_q;
            always_ff @(posedge clk) begin
                if (write_word) nn_words[write_index] <= write_value;
                if (!hold_operands) begin
                    read_q <= nn_words[read_word];
                    collision_q <= write_word && write_index == read_word;
                    if (write_word) forwarded_q <= write_value;
                end
            end
            assign nn_ram_q = collision_q ? forwarded_q : read_q;
`endif
`ifndef SYNTHESIS
`ifdef LM_VIPT_STORE_PIPELINE
`ifndef LM_GW5A_DTAG_BSRAM
            for (genvar idx = 0; idx < SETS; idx++)
`ifdef LM_VIPT_LOAD_FORWARD
                assign nn_tags[idx] = {gen_tag_bank.low_tags[way*SETS+idx][17:16],
                                       tag_high[idx], gen_tag_bank.low_tags[way*SETS+idx][15:0]} |
                                      (TAG_BITS+2)'(TAG_ONES);
`else
                assign nn_tags[idx] = {tag_high[idx][TAG_BITS+2], gen_tag_bank.low_tags[way*SETS+idx][16],
                                       tag_high[idx][TAG_BITS+1:18], gen_tag_bank.low_tags[way*SETS+idx][15:0]} |
                                      (TAG_BITS+2)'(TAG_ONES);
`endif
`endif
`endif
`endif
        end else
`endif
        if (1'b1) begin : gen_shared_memory
            assign nn_tag_q[way] = nn_ram_q[META_MSB:0];
            always_ff @(posedge clk) begin
                if (nn_ram_write) begin
                    nn_words[nn_ram_address] <= nn_ram_data;
                    nn_ram_q <= nn_ram_data;
                end else nn_ram_q <= nn_words[nn_ram_address];
            end
`ifndef SYNTHESIS
            for (genvar idx = 0; idx < SETS; idx++)
                assign nn_tags[idx] = nn_words[SETS*8+idx][TAG_BITS+1:0];
`endif
        end
    end
    always_ff @(posedge clk) begin
        // A tag pair may only be consumed on the cycle after a read-only
        // probe. A stalled translation simply probes the same set again.
        nn_probed <= nn_probe;
        nn_probed_set <= virtual_set;
        if (nn_state == Lookup && nn_write) nn_store_hit <= nn_hit;
        if (nn_lookup || nn_state == MaintLookup) begin
            nn_meta0 <= nn_tag_q[0];
            nn_touch_way <= nn_hit[1];
        end
        if (rst || invalidate || nn_invalidate_q) nn_meta0[TAG_BITS] <= 1'b0;
        if (rst) nn_touch_q <= 1'b0;
        else nn_touch_q <= nn_touch;
        if (rst) begin
            nn_clearing <= 1'b1;
            nn_clear_set <= '0;
        end else if (invalidate && !nn_invalidate_q && !nn_clearing) begin
            nn_clearing <= 1'b1;
            nn_clear_set <= '0;
        end else if (nn_clearing) begin
            if (&nn_clear_set) nn_clearing <= 1'b0;
            else nn_clear_set <= nn_clear_set + 1'b1;
        end
        if (nn_state == Idle || nn_state == Restart) nn_pma_byte <= 0;
        else if (nn_state == Pma) nn_pma_byte <= nn_pma_byte + 1'b1;
    end

    assign busy = nn_state != Idle || nn_clearing;
    assign req_ready = nn_available && !maint_req;
    assign maint_ready = nn_available;
    assign maint_done = nn_state == MaintComplete && !nn_clearing && !external_write_pending && !rst;
    assign invalidate_done = nn_invalidate_q && !busy && !external_write_pending && !rst;
    assign rsp_valid = !rst && (nn_state == ReplyUncached ||
        (nn_state == ReplyCached && !nn_poison && !external_write_pending));
    assign rsp_data = nn_result;
    assign rsp_error = rsp_valid && nn_error;
    assign check_req = nn_state == CheckRequest && !rst;
    assign check_address = {2'b00, nn_address[31:5], 5'b00000};
    assign check_privilege = nn_privilege;
    assign check_consume = nn_state == CheckResponse && check_valid && !rst;
    assign bus_req = !rst && (nn_state == FillRequest || nn_state == DemandRequest || nn_state == WritebackOffer);
    wire nn_wb_offer = WRITEBACK && nn_state == WritebackOffer;
    wire nn_line_offer = nn_wb_offer || nn_state == FillRequest;
    wire [TAG_BITS-1:0] nn_wb_tag_out = nn_wb_way ? nn_tag_q[1][TAG_BITS-1:0] :
                                                   nn_tag_q[0][TAG_BITS-1:0];
    wire nn_data_read_way = nn_wb_offer ? nn_wb_way : nn_touch_way;
    wire [31:0] nn_data_read = nn_data_read_way ? nn_data_q[1] : nn_data_q[0];

    // A fill and a writeback walk the same set and word counter.
    assign bus_address = {
        nn_wb_offer ? nn_wb_tag_out : nn_address[31:SET_BITS+5],
        nn_address[SET_BITS+4:5],
        nn_line_offer ? nn_beat : nn_address[4:2],
        nn_line_offer ? 2'b00 : nn_address[1:0]
    };
    assign bus_write = nn_state == WritebackOffer || (nn_state == DemandRequest && nn_write);
    assign bus_data = nn_wb_offer ? nn_data_read : nn_data;
    assign bus_strb = nn_state == FillRequest || nn_state == WritebackOffer ? 4'b1111 : nn_strb;
    assign event_hit = nn_read_lookup && |nn_hit && !rst;
    assign event_miss = nn_read_lookup && !(|nn_hit) && !rst;
    assign event_fill = nn_install && !rst;
    assign event_bypass = nn_state == DemandRequest && !nn_write && bus_ready && !rst;
    assign event_store = nn_state == DemandRequest && nn_write && bus_ready && !rst;

    always_ff @(posedge clk) begin
        if (rst) begin
            nn_state <= Idle;
            nn_error <= 1'b0;
            nn_invalidated <= 1'b0;
            nn_invalidate_q <= 1'b0;
        end else begin
            nn_invalidate_q <= invalidate;
            if (nn_state != Idle && (invalidate || nn_invalidate_q)) nn_invalidated <= 1'b1;
            if (nn_lookup)
                nn_victim <= !nn_valid_q[0] ? 1'b0 : !nn_valid_q[1] ? 1'b1 : nn_tag_q[0][TAG_BITS+1];
            case (nn_state)
                Idle: if (nn_maint_accept) begin
                    nn_address <= WRITEBACK && maint_all ? 32'b0 : maint_address;
                    nn_maint_invalidate <= maint_invalidate && !(WRITEBACK && maint_all);
                    nn_maint_all <= WRITEBACK && maint_all;
                    nn_scan_way <= 1'b0;
                    nn_state <= WRITEBACK && maint_all ? ScanRead : MaintLookup;
                end else if (nn_accept) begin
                    nn_address <= req_address;
                    nn_data <= req_data;
                    nn_strb <= req_strb;
                    nn_privilege <= req_privilege;
                    nn_write <= req_write;
                    nn_error <= 1'b0;
                    nn_invalidated <= 1'b0;
                    nn_pte <= req_pte;
                    nn_state <= nn_use_probe ? ((|nn_hit) ? HitData : req_pte ? DemandRequest : Pma) : Lookup;
                end
                Lookup: begin
                    if (nn_write) nn_state <= DemandRequest;
                    else if (nn_poison || external_write_pending) nn_state <= Restart;
                    else if (|nn_hit) nn_state <= HitData;
                    else nn_state <= nn_pte ? DemandRequest : Pma;
                end
                HitData: begin
                    nn_result <= nn_data_read;
                    if (nn_poison || external_write_pending) nn_state <= Restart;
                    else nn_state <= ReplyCached;
                end
                Pma: begin
                    if (nn_pma_byte == 0) nn_first_attr <= nn_attr;
                    if (nn_poison || external_write_pending) nn_state <= Restart;
                    else if (!nn_pma_ok) nn_state <= DemandRequest;
                    else if (uniform_line || nn_pma_byte == 31) nn_state <= CheckRequest;
                end
                CheckRequest: if (check_ready) nn_state <= CheckResponse;
                CheckResponse: if (check_valid) begin
                    nn_beat <= 0;
                    if (nn_poison || external_write_pending) nn_state <= Restart;
                    else if (check_allow && nn_wb_replace) begin
                        nn_wb_way <= nn_victim;
                        nn_wb_maint <= 1'b0;
                        nn_state <= WritebackRead;
                    end else if (check_allow) nn_state <= FillRequest;
                    else nn_state <= DemandRequest;
                end
                FillRequest: if (bus_ready) nn_state <= FillResponse;
                FillResponse: if (bus_valid) begin
                    if (nn_poison || external_write_pending) nn_state <= Restart;
                    else if (bus_error) begin
                        if (nn_beat == nn_address[4:2]) begin
                            nn_error <= 1'b1;
                            nn_state <= ReplyCached;
                        end else nn_state <= DemandRequest;
                    end else begin
                        if (nn_beat == nn_address[4:2]) nn_result <= bus_rdata;
                        if (nn_beat == 7) nn_state <= Install;
                        else begin
                            nn_beat <= nn_beat + 1'b1;
                            nn_state <= FillRequest;
                        end
                    end
                end
                Install: begin
                    if (nn_poison || external_write_pending) nn_state <= Restart;
                    else nn_state <= ReplyCached;
                end
                DemandRequest: if (bus_ready) nn_state <= DemandResponse;
                DemandResponse: if (bus_valid) begin
                    nn_result <= bus_rdata;
                    nn_error <= bus_error;
                    nn_state <= ReplyUncached;
                end
                ReplyUncached: nn_state <= Idle;
                ReplyCached: if (rsp_valid) nn_state <= Idle;
                    else if (nn_poison || external_write_pending) nn_state <= Restart;
                Restart: if (!invalidate && !nn_invalidate_q && !nn_clearing && !external_write_pending) begin
                    nn_invalidated <= 1'b0;
                    nn_error <= 1'b0;
                    // Re-read metadata; a cleared other way cannot be revived.
                    nn_state <= Lookup;
                end
                MaintLookup: if (nn_wb_maintenance) begin
                    nn_wb_way <= nn_hit[1];
                    nn_wb_maint <= 1'b1;
                    nn_beat <= 0;
                    nn_state <= WritebackRead;
                end else nn_state <= MaintComplete;
                WritebackRead: nn_state <= WritebackOffer;
                WritebackOffer: if (bus_ready) nn_state <= WritebackReply;
                WritebackReply: if (bus_valid) begin
                    if (nn_beat == 7) nn_state <= WritebackFinish;
                    else begin
                        nn_beat <= nn_beat + 1'b1;
                        nn_state <= WritebackRead;
                    end
                end
                WritebackFinish: begin
                    nn_beat <= 0;
                    if (nn_wb_maint) nn_state <= nn_maint_all ? ScanNext : MaintComplete;
                    else nn_state <= nn_poison ? Restart : FillRequest;
                end
                ScanRead: nn_state <= ScanCheck;
                ScanCheck: if (nn_dirty[nn_scan_way][nn_set]) begin
                    nn_wb_way <= nn_scan_way;
                    nn_wb_maint <= 1'b1;
                    nn_beat <= 0;
                    nn_state <= WritebackRead;
                end else nn_state <= ScanNext;
                ScanNext: begin
                    nn_scan_way <= !nn_scan_way;
                    if (nn_scan_way && (&nn_set))
                        nn_state <= MaintComplete;
                    else begin
                        if (nn_scan_way) nn_address[SET_BITS+4:5] <= nn_set + 1'b1;
                        nn_state <= ScanRead;
                    end
                end
                MaintComplete: if (maint_done && maint_consume) nn_state <= Idle;
                default: nn_state <= Idle;
            endcase
        end
    end
    initial begin
        if (SET_BITS < 1 || SET_BITS > 8) $fatal(1, "D-cache set count unsupported");
        if (!lm_region_pkg::valid_map(REGIONS)) $fatal(1, "D-cache invalid PMA map");
    end
`ifndef SYNTHESIS
    bus_offer_held: assert property (@(posedge clk) disable iff (rst)
        bus_req && !bus_ready |=> bus_req && $stable({bus_address, bus_write, bus_data, bus_strb}));
    check_offer_held: assert property (@(posedge clk) disable iff (rst)
        check_req && !check_ready |=> check_req && $stable({check_address, check_privilege}));
    bus_reply_owned: assert property (@(posedge clk) disable iff (rst)
        bus_valid |-> nn_state == FillResponse || nn_state == DemandResponse || nn_state == WritebackReply);
    check_reply_owned: assert property (@(posedge clk) disable iff (rst)
        check_valid |-> nn_state == CheckResponse);
    request_payload_held: assert property (@(posedge clk) disable iff (rst)
        nn_state != Idle && nn_state != ScanNext && !rsp_valid && !maint_done |=> $stable(nn_address));
    completion_held: assert property (@(posedge clk) disable iff (rst)
        maint_done && !maint_consume |=> nn_state == MaintComplete);
    valid_request: assert property (@(posedge clk) disable iff (rst) nn_accept |-> |req_strb);
    no_duplicate_tag: assert property (@(posedge clk) disable iff (rst)
        nn_state == Lookup || nn_state == MaintLookup |-> nn_hit != 2'b11);
    complete_line_only: assert property (@(posedge clk) disable iff (rst)
        event_fill |-> nn_state == Install && nn_beat == 7 && !nn_write && !nn_poison && !nn_clearing);
    tag_after_payload: assert property (@(posedge clk) disable iff (rst)
        nn_state == Install |-> $past(nn_state == FillResponse && bus_valid && !bus_error && nn_beat == 7));
    no_two_ram_writes: assert property (@(posedge clk) disable iff (rst)
        nn_write_tag |-> !nn_write_data);
    initialization_excludes_admission: assert property (@(posedge clk) disable iff (rst)
        nn_clearing |-> !nn_accept && !nn_maint_accept && !event_fill);
    maintenance_excludes_bus: assert property (@(posedge clk) disable iff (rst)
        nn_state == MaintLookup || nn_state == MaintComplete |-> !bus_req && !rsp_valid);
`endif
endmodule
`endif

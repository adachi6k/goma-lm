`ifndef LM_ICACHE_SV
`define LM_ICACHE_SV
`include "lm_region_pkg.sv"

// Two-way instruction cache with physical tags, optional VIPT and 32-byte lines.
// EXEC_TAGS stores whole-line execute permission, otherwise the upstream gate
// has already checked each physical demand word.
// Every miss checks the whole line before speculative reads. Bus requests are
// irrevocable once offered and responses arrive no earlier than the next cycle.
module lm_icache #(
    parameter int unsigned SET_BITS = 6,
`ifdef LM_VIPT_FETCH_STREAM
    parameter bit STREAM = 1'b0,
`endif
`ifdef LM_VIPT_FETCH_PIPELINE
    parameter bit EXEC_TAGS = 1'b0,
`endif
`ifdef FPGA_PIPT_ICACHE
    parameter lm_region_pkg::region_map_t REGIONS = '0
`else
    parameter lm_region_pkg::region_map_t REGIONS = '0,
    parameter bit VIRTUAL_INDEX = 1'b0
`endif
) (
    input logic clk,
    input logic rst,
    input logic cancel,
    input logic invalidate,
    input logic external_write_pending,
    output logic invalidate_done,
    output logic busy,
`ifdef LM_VIPT_FETCH_STREAM
    output logic [1:0][29-SET_BITS:0] stream_tags,
    output logic [1:0][31:0] stream_data,
    input logic stream_touch, stream_way,
    input logic [SET_BITS-1:0] stream_set,
`endif
    input logic if_req,
    input logic [31:0] if_addr,
`ifndef FPGA_PIPT_ICACHE
    input logic [SET_BITS+2:0] virtual_word,
`endif
`ifdef LM_VIPT_FETCH_PIPELINE
    input logic if_pa_reachable,
    input logic [1:0] check_exec,
    output logic check_word,
    output lm_region_pkg::request_attr_t bus_region,
`endif
    input logic [1:0] if_priv,
    output logic if_ready,
    output logic if_rvalid,
    output logic [31:0] if_rdata,
    output logic if_error,
    output logic check_req,
    output logic [33:0] check_address,
    output logic [1:0] check_priv,
    input logic check_ready,
    input logic check_valid,
    input logic check_allow,
    output logic check_consume,
    output logic bus_req,
    output logic [31:0] bus_addr,
    input logic bus_ready,
    input logic bus_rvalid,
    input logic [31:0] bus_rdata,
    input logic bus_error,
    output logic event_hit,
    output logic event_miss,
    output logic event_fill,
    output logic event_bypass
);
`ifndef LM_VIPT_FETCH_STREAM
    localparam bit STREAM = 1'b0;
`endif
`ifndef LM_VIPT_FETCH_PIPELINE
    localparam bit EXEC_TAGS = 1'b0;
    wire if_pa_reachable = 1'b1;
    wire [1:0] check_exec = '0;
`endif
    localparam int unsigned SETS = 1 << SET_BITS;
    localparam int unsigned TAG_BITS = 27 - SET_BITS;
    typedef enum logic [3:0] {
        Idle, Lookup, Pma, CheckRequest, CheckResponse,
        FillRequest, FillResponse, BypassRequest, BypassResponse, Reply, Restart, WordRequest, WordResponse
    } state_e;
    state_e nn_state;
    logic [31:0] nn_address, nn_result;
    logic [1:0] nn_priv;
    logic nn_error, nn_cancelled, nn_invalidated, nn_victim, nn_invalidate_q;
    logic [2:0] nn_beat;
    logic [4:0] nn_pma_byte;
    lm_region_pkg::request_attr_t nn_attr, nn_first_attr;
    logic nn_clearing;
    logic [SET_BITS-1:0] nn_clear_set;
    logic [1:0][31:0] nn_data_q;
    // Tag RAM also owns validity and either the execute bits or the legacy LRU. These
    // fields are read/written as one packed word, never parallel unpacked RAMs.
    localparam int unsigned META_TOP = TAG_BITS + (EXEC_TAGS ? 2 : 1);
    logic [1:0][META_TOP:0] nn_tag_q;
`ifdef LM_VIPT_FETCH_STREAM
    assign stream_data = nn_data_q;
    for (genvar w = 0; w < 2; w++)
        assign stream_tags[w] = (TAG_BITS+3)'(nn_tag_q[w]);
`endif
    logic [1:0] nn_fill_exec;
    logic nn_hit_denied;
    logic nn_bad_address;
    wire nn_request_reachable = !EXEC_TAGS || (if_pa_reachable && if_addr[1:0] == 0);
    logic [META_TOP:0] nn_meta0;
    logic nn_touch_q, nn_touch_way;
    wire [1:0] nn_valid_q = {nn_tag_q[1][TAG_BITS], nn_tag_q[0][TAG_BITS]};
    logic nn_replace_q;
    wire [SET_BITS-1:0] nn_set = nn_address[SET_BITS+4:5];
    wire [TAG_BITS-1:0] nn_tag = nn_address[31:SET_BITS+5];
`ifndef FPGA_PIPT_ICACHE
    wire [TAG_BITS-1:0] nn_compare_tag = VIRTUAL_INDEX && nn_state == Idle ?
                                         if_addr[31:SET_BITS+5] : nn_tag;
`endif
    wire [1:0] nn_hit = nn_valid_q &
`ifdef FPGA_PIPT_ICACHE
        {nn_tag_q[1][TAG_BITS-1:0] == nn_tag, nn_tag_q[0][TAG_BITS-1:0] == nn_tag};
`else
        {nn_tag_q[1][TAG_BITS-1:0] == nn_compare_tag, nn_tag_q[0][TAG_BITS-1:0] == nn_compare_tag};
`endif
    wire nn_accept = if_req && if_ready;
    if (EXEC_TAGS) begin : gen_execute_permission
        wire mode_m = (nn_state == Idle ? if_priv : nn_priv) == 2'b11;
        wire [1:0] executable;
        for (genvar way = 0; way < 2; way++)
            assign executable[way] = mode_m ? nn_tag_q[way][TAG_BITS+2] : nn_tag_q[way][TAG_BITS+1];
        assign nn_hit_denied = |(nn_hit & ~executable);
    end else assign nn_hit_denied = 1'b0;
`ifndef FPGA_PIPT_ICACHE
    // The virtual read has no owner or side effects. Only the later physical
    // handshake can consume it. Match the word as well as the set: two words
    // in one physical line share a tag but contain different instructions.
    logic nn_probed;
    logic [SET_BITS+2:0] nn_probed_word;
    wire nn_probe = VIRTUAL_INDEX && if_ready && !if_req && (EXEC_TAGS || !nn_touch_q);
    wire nn_use_probe = nn_accept && nn_probed && nn_probed_word == if_addr[SET_BITS+4:2];
    wire nn_lookup = nn_state == Lookup || nn_use_probe;
`endif
    wire nn_drop = nn_cancelled || cancel;
    wire nn_poison = nn_invalidated || invalidate || nn_invalidate_q;
    // The victim is invalid for the entire refill. Writing its unobservable
    // payload is harmless after cancellation; only valid publication needs
    // live cancel/invalidate qualification. Keep that long path off RAM WE.
    wire nn_write_data = nn_state == FillResponse && bus_rvalid && !bus_error;
    wire nn_write_tag = nn_write_data && nn_beat == 7;
    wire nn_install = nn_write_tag && !nn_drop && !nn_poison && !external_write_pending && !nn_clearing;
    wire nn_remove_victim = nn_state == CheckResponse && check_valid && check_allow;
    // A cancelled lookup may still update replacement state. It never creates
    // validity or changes the tag/data, and avoids a branch-cancel path to WE.
`ifdef FPGA_PIPT_ICACHE
    wire nn_touch = nn_state == Lookup && |nn_hit;
    wire [SET_BITS+2:0] nn_ram_word = nn_state == Idle ? if_addr[SET_BITS+4:2] : {nn_set, nn_beat};
    wire [SET_BITS-1:0] nn_ram_set = nn_clearing ? nn_clear_set :
                                    nn_state == Idle ? if_addr[SET_BITS+4:5] : nn_set;
`else
    wire nn_touch = nn_lookup && |nn_hit;
    wire [SET_BITS+2:0] nn_idle_word = VIRTUAL_INDEX && !if_req ? virtual_word : if_addr[SET_BITS+4:2];
    wire [SET_BITS+2:0] nn_ram_word = nn_state == Idle ? nn_idle_word : {nn_set, nn_beat};
    wire [SET_BITS-1:0] nn_ram_set = nn_clearing ? nn_clear_set :
                                    nn_state == Idle ? nn_idle_word[SET_BITS+2:3] : nn_set;
`endif

    if (EXEC_TAGS) begin : gen_replacement
        // In the single-owner cache, lookup and fill update the same set as
        // the tag port. Write-through forwarding defines the next lookup of
        // that set while allowing Gowin to implement this bit per set in RAM.
`ifdef LM_VIPT_LOAD_FORWARD
        (* syn_ramstyle = "distributed_ram", ram_style = "distributed" *)
`else
        (* syn_ramstyle = "block_ram", ram_style = "block" *)
`endif
        logic replace_way [0:SETS-1];
        wire next_victim = nn_install ? !nn_victim : !nn_hit[1];
`ifdef LM_VIPT_FETCH_STREAM
        if (STREAM) begin : gen_stream_lru
            // A dispatched hit can belong to a different set from the IA
            // read. The slow lookup reads its own set before choosing a victim.
            wire [SET_BITS-1:0] write_set = stream_touch ? stream_set : nn_ram_set;
            wire write_way = stream_touch ? !stream_way : next_victim;
            always_ff @(posedge clk) begin
                if (stream_touch || nn_install || nn_touch) replace_way[write_set] <= write_way;
                nn_replace_q <= replace_way[nn_ram_set];
                if (nn_state == CheckResponse && check_valid) nn_fill_exec <= check_exec;
            end
        end else
`endif
        always_ff @(posedge clk) begin
            if (nn_install || nn_touch) begin
                replace_way[nn_ram_set] <= next_victim;
                nn_replace_q <= next_victim;
            end else nn_replace_q <= replace_way[nn_ram_set];
            if (nn_state == CheckResponse && check_valid) nn_fill_exec <= check_exec;
        end
    end else begin : gen_embedded_replacement
        assign nn_replace_q = nn_tag_q[0][TAG_BITS+1];
        assign nn_fill_exec = 2'b00;
    end

    // If every enabled rule ignores the byte-within-line bits, decode is
    // constant throughout an aligned line. Otherwise inspect ALL 32 bytes;
    // checking just the endpoints misses holes in non-contiguous masks.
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
`ifdef LM_VIPT_FETCH_PIPELINE
    if (EXEC_TAGS && UNIFORM_MAP) begin : gen_line_region
        // All beats and the fallback word have the identical full descriptor.
        // Capture it before requesting the bus so OBI does not decode the
        // instruction address on the arbitration-to-SRAM path.
        always_ff @(posedge clk) if (nn_state == Pma) bus_region <= nn_attr;
    end else assign bus_region = lm_region_pkg::decode(bus_addr, REGIONS);
`endif
    wire nn_pma_ok = nn_attr.pma.kind == lm_region_pkg::MEM_MAIN &&
        nn_attr.pma.executable && nn_attr.pma.read_idempotent &&
        nn_attr.pma.cacheable && !nn_attr.pma.word_only &&
        (UNIFORM_MAP || nn_pma_byte == 0 ||
         (nn_attr.pma == nn_first_attr.pma && nn_attr.route == nn_first_attr.route));

    // Each way is an independent fixed-port memory. Reset/invalidation walks
    // the metadata port; data RAM has no reset. Admission remains blocked until
    // every set has been cleared, so a generation counter cannot wrap/alias.
`ifdef LM_GW5A_ITAG_BSRAM
    // Two 18-bit ports hold both 8 KiB I-cache tags in one block. A cached
    // PA has 14 variable tag bits below bit 26. Its high six bits can share
    // one bit of storage only if the configured PMA map proves losslessness.
    function automatic logic [5:0] cache_prefix(input logic half);
        logic [5:0] prefix;
        prefix = '0;
        for (int i = 0; i < lm_region_pkg::REGION_RULES; i++)
            if (REGIONS[i].region.enabled && REGIONS[i].update_fields.cacheable &&
                REGIONS[i].value.pma.cacheable && REGIONS[i].region.base[31] == half)
                prefix = REGIONS[i].region.base[31:26];
        return prefix;
    endfunction
    function automatic bit prefixes_cover_map();
        bit covered;
        covered = 1;
        for (int i = 0; i < lm_region_pkg::REGION_RULES; i++)
            if (REGIONS[i].region.enabled && REGIONS[i].update_fields.cacheable && REGIONS[i].value.pma.cacheable)
                covered &= (&REGIONS[i].region.mask[31:26]) &&
                    (REGIONS[i].region.base[31:26] == cache_prefix(REGIONS[i].region.base[31]));
        return covered;
    endfunction
    localparam logic [5:0] LOW_PREFIX = cache_prefix(0), HIGH_PREFIX = cache_prefix(1);
    localparam bit PACKED_TAGS = STREAM && EXEC_TAGS && SET_BITS == 7 && prefixes_cover_map();
    logic [1:0] itag_we;
    logic [1:0][17:0] itag_in, itag_out;
    if (PACKED_TAGS) begin : gen_tag_bank
        DPX9B #(.READ_MODE0(1'b0), .READ_MODE1(1'b0), .WRITE_MODE0(2'b01), .WRITE_MODE1(2'b01),
                .BIT_WIDTH_0(18), .BIT_WIDTH_1(18)) tags_ram (
            .CLKA(clk), .CLKB(clk), .CEA(1'b1), .CEB(1'b1), .OCEA(1'b1), .OCEB(1'b1),
            .RESETA(1'b0), .RESETB(1'b0), .BLKSELA(3'b0), .BLKSELB(3'b0),
            .ADA({10'({1'b0, nn_ram_set}), 4'b0011}), .ADB({10'({1'b1, nn_ram_set}), 4'b0011}),
            .WREA(itag_we[0]), .WREB(itag_we[1]), .DIA(itag_in[0]), .DIB(itag_in[1]),
            .DOA(itag_out[0]), .DOB(itag_out[1]));
    end
`endif
    for (genvar way = 0; way < 2; way++) begin : gen_way
        (* syn_ramstyle = "block_ram", ram_style = "block" *)
        logic [31:0] nn_data [0:SETS*8-1];
        (* syn_ramstyle = "block_ram", ram_style = "block" *)
        logic [META_TOP:0] nn_tags [0:SETS-1];
        logic nn_tag_write;
        logic [META_TOP:0] nn_tag_data;
        always_comb begin
            nn_tag_write = 1'b0;
            // A separate owner snapshot breaks tag-output/write-data feedback
            // on way zero. Gowin otherwise expands the LRU read/modify/write
            // RAM to FFs. Invalidation clears this copy's valid bit as well.
            nn_tag_data = way == 0 ? nn_meta0 : '0;
            nn_tag_data[TAG_BITS] &= !nn_poison;
            if (nn_clearing) begin
                nn_tag_write = 1'b1;
                nn_tag_data = '0;
            end else if (nn_remove_victim && nn_victim == 1'(way)) begin
                nn_tag_write = 1'b1;
                nn_tag_data = '0;
            end else if (nn_write_tag) begin
                if (nn_victim == 1'(way)) begin
                    nn_tag_write = 1'b1;
                    if (EXEC_TAGS) nn_tag_data = (META_TOP+1)'({nn_fill_exec, nn_install, nn_tag});
                    else nn_tag_data[TAG_BITS:0] = {nn_install, nn_tag};
                end
                if (!EXEC_TAGS && way == 0) begin
                    nn_tag_write = 1'b1;
                    nn_tag_data[TAG_BITS+1] = !nn_victim;
                end
            end else if (!EXEC_TAGS && way == 0 && nn_touch_q) begin
                nn_tag_write = 1'b1;
                nn_tag_data[TAG_BITS+1] = !nn_touch_way;
            end
        end
        always_ff @(posedge clk) begin
            // Lookup and refill never overlap: one physical RAM port suffices.
            // Write-through output explicitly defines same-address read/write
            // without asking Gowin to replicate a read-before-write SDP RAM.
            // The write-cycle output is not consumed by a lookup owner.
            if (nn_write_data && nn_victim == 1'(way)) begin
                nn_data[nn_ram_word] <= bus_rdata;
                nn_data_q[way] <= bus_rdata;
            end else nn_data_q[way] <= nn_data[nn_ram_word];
        end
`ifdef LM_GW5A_ITAG_BSRAM
        if (PACKED_TAGS) begin : gen_packed_tag
            assign itag_we[way] = nn_tag_write;
            assign itag_in[way] = {nn_tag_data[META_TOP -: 3], nn_tag_data[TAG_BITS-1], nn_tag_data[13:0]};
            wire [5:0] prefix = itag_out[way][14] ? HIGH_PREFIX : LOW_PREFIX;
            assign nn_tag_q[way] = {itag_out[way][17:15], prefix, itag_out[way][13:0]};
`ifndef SYNTHESIS
            always_ff @(posedge clk) if (nn_tag_write) nn_tags[nn_ram_set] <= nn_tag_data;
            assert property (@(posedge clk) nn_install && nn_victim == 1'(way) |->
                nn_address[31:26] == (nn_address[31] ? HIGH_PREFIX : LOW_PREFIX));
`endif
        end else
`endif
        always_ff @(posedge clk) begin
            if (nn_tag_write) begin
                nn_tags[nn_ram_set] <= nn_tag_data;
                nn_tag_q[way] <= nn_tag_data;
            end else nn_tag_q[way] <= nn_tags[nn_ram_set];
        end
    end
    always_ff @(posedge clk) begin
`ifdef FPGA_PIPT_ICACHE
        if (nn_state == Lookup) begin
`else
        nn_probed <= nn_probe;
        nn_probed_word <= virtual_word;
        if (nn_lookup) begin
`endif
            nn_meta0 <= nn_tag_q[0];
            nn_touch_way <= nn_hit[1];
        end
        // A restarted owner does not repeat Lookup. Never let its saved other
        // way restore a valid bit after the RAM clear has already passed it.
        if (rst || invalidate || nn_invalidate_q) nn_meta0[TAG_BITS] <= 1'b0;
        if (rst) nn_touch_q <= 1'b0;
        else nn_touch_q <= nn_touch;
    end
    always_ff @(posedge clk) begin
        if (rst) begin
            nn_clearing <= 1'b1;
            nn_clear_set <= '0;
        end else begin
            // FENCE.I holds invalidate until ack; SBA supplies a pulse. A
            // second pulse during the walk needs no restart: no valid line
            // can be published and no lookup can be admitted during clearing.
            if (invalidate && !nn_invalidate_q && !nn_clearing) begin
                nn_clearing <= 1'b1;
                nn_clear_set <= '0;
            end else if (nn_clearing) begin
                if (&nn_clear_set) nn_clearing <= 1'b0;
                else nn_clear_set <= nn_clear_set + 1'b1;
            end
        end
    end

    assign busy = nn_state != Idle;
    assign if_ready = nn_state == Idle && !invalidate && !nn_invalidate_q &&
                      !nn_clearing && !external_write_pending && !rst;
    assign invalidate_done = nn_invalidate_q && !nn_clearing && !busy && !external_write_pending && !rst;
    assign if_rvalid = nn_state == Reply && !rst &&
                      (nn_drop || (!nn_poison && !external_write_pending));
    assign if_rdata = nn_drop ? 32'h0000_0013 : nn_result;
    assign if_error = if_rvalid && !nn_drop && nn_error;
    wire word_check = EXEC_TAGS && (nn_state == WordRequest || nn_state == WordResponse);
`ifdef LM_VIPT_FETCH_PIPELINE
    assign check_word = word_check;
`endif
    assign check_req = (nn_state == CheckRequest || (EXEC_TAGS && nn_state == WordRequest)) && !rst;
    assign check_address = word_check ? {2'b00, nn_address} : {2'b00, nn_address[31:5], 5'b00000};
    assign check_priv = nn_priv;
    assign check_consume = (nn_state == CheckResponse || (EXEC_TAGS && nn_state == WordResponse)) &&
                           check_valid && !rst;
`ifdef LM_VIPT_LOAD_FORWARD
    // The retiring beat releases the sole outstanding slot on this edge.
    // A rejected offer is held in FillRequest using the incremented beat.
    wire next_fill = STREAM && nn_state == FillResponse && bus_rvalid && !bus_error &&
                     !nn_drop && !nn_poison && !external_write_pending && nn_beat != 7;
`else
    wire next_fill = 1'b0;
`endif
    wire [2:0] bus_beat = next_fill ? nn_beat + 3'd1 : nn_beat;
    assign bus_req = (nn_state == FillRequest || nn_state == BypassRequest || next_fill) && !rst;
    assign bus_addr = (nn_state == FillRequest || next_fill) ? {nn_address[31:5], bus_beat, 2'b00} : nn_address;
`ifdef FPGA_PIPT_ICACHE
    assign event_hit = nn_state == Lookup && |nn_hit && !nn_drop && !nn_poison && !rst;
    assign event_miss = nn_state == Lookup && !(|nn_hit) && !nn_drop && !nn_poison && !rst;
`else
    wire nn_live_lookup = (nn_use_probe && !cancel && nn_request_reachable) ||
                          (nn_state == Lookup && !nn_drop && !nn_poison && !rst);
    assign event_hit = nn_live_lookup && |nn_hit;
    assign event_miss = nn_live_lookup && !(|nn_hit);
`endif
    assign event_fill = nn_install && !rst;
    assign event_bypass = nn_state == BypassRequest && bus_ready && !rst;

    // The scan position is meaningful only in Pma. Reset it before either
    // a new owner or a restarted owner enters that state, and advance on
    // every scan cycle. Cancellation/invalidation can discard the position
    // without putting their late control path on this five-bit counter.
    always_ff @(posedge clk) begin
        if (nn_state == Idle || nn_state == Restart) nn_pma_byte <= 0;
        else if (nn_state == Pma) nn_pma_byte <= nn_pma_byte + 1'b1;
    end

    // Payload capture is independent of branch cancellation/invalidation.
    // Only Reply publishes it: cancelled requests return NOP, poisoned ones
    // restart and overwrite it, and faulting responses do not expose data.
    // This keeps the late branch-compare path off the 32 result-register CEs.
    always_ff @(posedge clk) begin
`ifdef FPGA_PIPT_ICACHE
        if (nn_state == Lookup) nn_result <= nn_hit[1] ? nn_data_q[1] : nn_data_q[0];
`else
        if (nn_lookup) nn_result <= nn_hit[1] ? nn_data_q[1] : nn_data_q[0];
`endif
        else if (bus_rvalid && (nn_state == BypassResponse ||
                 (nn_state == FillResponse && nn_beat == nn_address[4:2]))) nn_result <= bus_rdata;
    end

    always_ff @(posedge clk) begin
        if (rst) begin
            nn_state <= Idle;
            nn_cancelled <= 1'b0;
            nn_invalidated <= 1'b0;
            nn_error <= 1'b0;
            nn_invalidate_q <= 1'b0;
        end else begin
            nn_invalidate_q <= invalidate;
            if (busy && cancel) nn_cancelled <= 1'b1;
            if (busy && (invalidate || nn_invalidate_q)) nn_invalidated <= 1'b1;
`ifndef FPGA_PIPT_ICACHE
            if (nn_lookup)
                nn_victim <= !nn_valid_q[0] ? 1'b0 : !nn_valid_q[1] ? 1'b1 : nn_replace_q;
`endif
            case (nn_state)
                Idle: if (nn_accept) begin
                    nn_address <= if_addr;
                    nn_bad_address <= !nn_request_reachable;
                    nn_priv <= if_priv;
                    nn_cancelled <= cancel;
                    nn_invalidated <= 1'b0;
                    nn_error <= 1'b0;
`ifndef FPGA_PIPT_ICACHE
                    if (EXEC_TAGS && !nn_request_reachable) begin
                        nn_error <= 1'b1;
                        nn_state <= Reply;
                    end else if (nn_use_probe) begin
                        nn_error <= nn_hit_denied;
                        nn_state <= (cancel || |nn_hit) ? Reply : Pma;
                    end
                    else
`endif
                        nn_state <= Lookup;
                end
                Lookup: begin
`ifdef FPGA_PIPT_ICACHE
                    nn_victim <= !nn_valid_q[0] ? 1'b0 :
                                 !nn_valid_q[1] ? 1'b1 : nn_replace_q;
`endif
                    if (nn_drop) nn_state <= Reply;
                    else if (nn_poison || external_write_pending) nn_state <= Restart;
                    else if (|nn_hit) begin
                        nn_error <= nn_hit_denied;
                        nn_state <= Reply;
                    end else nn_state <= Pma;
                end
                Pma: begin
                    if (nn_pma_byte == 0) nn_first_attr <= nn_attr;
                    if (nn_drop) nn_state <= Reply;
                    else if (nn_poison || external_write_pending) nn_state <= Restart;
                    else if (!nn_pma_ok) nn_state <= EXEC_TAGS ? WordRequest : BypassRequest;
                    else if (uniform_line || nn_pma_byte == 31) nn_state <= CheckRequest;
                end
                CheckRequest: if (check_ready) nn_state <= CheckResponse;
                CheckResponse: if (check_valid) begin
                    nn_beat <= 0;
                    if (nn_drop) nn_state <= Reply;
                    else if (nn_poison || external_write_pending) nn_state <= Restart;
                    else if (check_allow) nn_state <= FillRequest;
                    else nn_state <= EXEC_TAGS ? WordRequest : BypassRequest;
                end
                WordRequest: if (check_ready) nn_state <= WordResponse;
                WordResponse: if (check_valid) begin
                    if (nn_drop) nn_state <= Reply;
                    else if (nn_poison || external_write_pending) nn_state <= Restart;
                    else if (check_allow && lm_region_pkg::physical_span_allowed(
                            {2'b0, nn_address}, 6'd4, 1'b0, 1'b0, 1'b1, REGIONS)) nn_state <= BypassRequest;
                    else begin
                        nn_error <= 1'b1;
                        nn_state <= Reply;
                    end
                end
                FillRequest: if (bus_ready) nn_state <= FillResponse;
                FillResponse: if (bus_rvalid) begin
                    if (nn_drop) nn_state <= Reply;
                    else if (nn_poison || external_write_pending) nn_state <= Restart;
                    else if (bus_error) begin
                        // Only an error on the requested word is its fault.
                        // A failed speculative word discards the line and falls
                        // back once to the already-permitted idempotent word.
                        if (nn_beat == nn_address[4:2]) begin
                            nn_error <= 1'b1;
                            nn_state <= Reply;
                        end else nn_state <= BypassRequest;
                    end else begin
                        if (nn_beat == 7) nn_state <= Reply;
                        else begin
                            nn_beat <= nn_beat + 1'b1;
                            nn_state <= next_fill && bus_ready ? FillResponse : FillRequest;
                        end
                    end
                end
                BypassRequest: if (bus_ready) nn_state <= BypassResponse;
                BypassResponse: if (bus_rvalid) begin
                    nn_error <= bus_error;
                    nn_state <= Reply;
                end
                Reply: begin
                    if (if_rvalid) nn_state <= Idle;
                    else if (nn_poison || external_write_pending) nn_state <= Restart;
                end
                Restart: begin
                    // No bus/checker owner remains. A debug write must actually
                    // complete before fresh reads; an accept pulse is not enough.
                    if (nn_drop) nn_state <= Reply;
                    else if (!invalidate && !nn_invalidate_q && !nn_clearing && !external_write_pending) begin
                        nn_invalidated <= 1'b0;
                        nn_error <= EXEC_TAGS && nn_bad_address;
                        nn_state <= EXEC_TAGS && nn_bad_address ? Reply : Pma;
                    end
                end
                default: nn_state <= Idle;
            endcase
        end
    end

    initial begin
`ifndef FPGA_PIPT_ICACHE
        if (VIRTUAL_INDEX && SET_BITS > 7) $fatal(1, "I-cache VIPT index exceeds the Sv32 page offset");
`endif
        if (SET_BITS < 1 || SET_BITS > 8) $fatal(1, "I-cache set count unsupported");
        if (!lm_region_pkg::valid_map(REGIONS)) $fatal(1, "I-cache invalid PMA map");
    end
`ifndef SYNTHESIS
    request_stable: assert property (@(posedge clk) disable iff (rst)
        bus_req && !bus_ready |=> bus_req && $stable(bus_addr));
    check_stable: assert property (@(posedge clk) disable iff (rst)
        check_req && !check_ready |=> check_req && $stable({check_address, check_priv}));
    response_owned: assert property (@(posedge clk) disable iff (rst)
        bus_rvalid |-> nn_state == FillResponse || nn_state == BypassResponse);
    checker_owned: assert property (@(posedge clk) disable iff (rst)
        check_valid |-> nn_state == CheckResponse || (EXEC_TAGS && nn_state == WordResponse));
    aligned_word: assert property (@(posedge clk) disable iff (rst)
        nn_accept |-> if_addr[1:0] == 0);
    metadata_clear_blocks_publication: assert property (@(posedge clk) disable iff (rst)
        nn_clearing |-> !nn_accept && !event_fill);
    owner_payload_held: assert property (@(posedge clk) disable iff (rst)
        busy && !if_rvalid |=> $stable({nn_address, nn_priv}));
    no_duplicate_tag: assert property (@(posedge clk) disable iff (rst)
`ifdef FPGA_PIPT_ICACHE
        nn_state == Lookup |-> nn_hit != 2'b11);
`else
        nn_lookup |-> nn_hit != 2'b11);
    speculative_read_only: assert property (@(posedge clk) disable iff (rst)
        nn_probe |-> !(nn_touch || event_hit || event_miss || check_req || bus_req || if_rvalid));
    virtual_index_read: assert property (@(posedge clk) disable iff (rst)
        nn_probe |-> nn_ram_word == virtual_word && nn_ram_set == virtual_word[SET_BITS+2:3]);
`endif
    full_line_before_publish: assert property (@(posedge clk) disable iff (rst)
        event_fill |-> nn_beat == 7 && !bus_error && !nn_poison && !nn_drop);
`endif
endmodule
`endif

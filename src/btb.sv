module btb #(
    parameter bit          ENABLE_BTB  = 1,
    parameter bit          SYNC_TARGET_RAM = 1'b0,
    parameter bit          SYNC_TAG_RAM = 1'b0,
    parameter bit          EARLY_UPDATE_INDEX = 1'b0,
    parameter int unsigned BTB_ENTRIES = 16,
    // Number of tag bits stored per entry (word-aligned PC upper bits).
    // 0 = auto: (30 - INDEX_W), which excludes the INDEX_W index bits from
    // the tag, giving a fully-disambiguating direct-mapped tag.  Smaller
    // values reduce storage at the cost of more aliasing.
    parameter int unsigned BTB_TAG_W   = 0
) (
    // Pipeline-internal IA request and EX update interfaces keep stage prefixes.
    input logic        ia_btb_req_valid,
    input logic [31:0] ia_btb_req_pc,
    // Required only with SYNC_TARGET_RAM: the value captured by the caller's
    // request-PC register at the next rising edge, including every redirect.
    input logic [31:0] ia_btb_prefetch_pc,
    // Raw ID PC and its EX capture enable for the early update index.
    // With SYNC_TAG_RAM these inputs also prefetch the update tag.
    // The synchronous tag port previews the raw ID PC every clock. The
    // enable marks that preview as belonging to the new EX owner.
    input logic [31:0] id_btb_prefetch_update_pc,
    input logic        id_btb_prefetch_update_enable,

     output logic        ia_btb_pred_taken,
     output logic [31:0] ia_btb_pred_target,

    input logic        ex_btb_upd_valid,
    input logic [31:0] ex_btb_upd_pc,
    input logic        ex_btb_upd_taken,
    input logic [31:0] ex_btb_upd_target,
    input logic        ex_btb_upd_tgtvld,

    input logic clk,
    input logic rst
);

    localparam int unsigned INDEX_W = (BTB_ENTRIES <= 1) ? 1 : $clog2(BTB_ENTRIES);
    // Actual tag width: use BTB_TAG_W when non-zero, otherwise auto (30-INDEX_W).
    // pc[31:2] is 30 bits; the lower INDEX_W bits are the index, so the minimum
    // fully-disambiguating tag is the remaining 30-INDEX_W upper bits.
    localparam int unsigned TAG_W = (BTB_TAG_W != 0) ? BTB_TAG_W : (30 - INDEX_W);

    function automatic logic [INDEX_W-1:0] btb_index(input logic [31:0] pc);
        logic [INDEX_W-1:0] lower_bits;
        logic [INDEX_W-1:0] upper_bits;
        // Fold a more distant PC field to reduce conflicts between nearby
        // basic blocks that share the same low word-address bits.
        lower_bits = pc[2+:INDEX_W];
        upper_bits = pc[8+:INDEX_W];
        return lower_bits ^ upper_bits;
    endfunction

    function automatic logic [1:0] btb_counter_next(input logic [1:0] counter, input logic taken);
        begin
            if (taken) return (counter == 2'b11) ? counter : counter + 2'b01;
            else return (counter == 2'b00) ? counter : counter - 2'b01;
        end
    endfunction

// Elaboration-time parameter checks: the generate conditions are evaluated
// at elaborate time, so invalid parameters are caught in both simulation and
// synthesis tools that respect IEEE 1800 generate semantics.
generate
    if (ENABLE_BTB && (BTB_ENTRIES < 4 || BTB_ENTRIES > 32 || (BTB_ENTRIES & (BTB_ENTRIES - 1)) != 0)) begin : gen_btb_entries_chk
        initial $fatal(1, "BTB_ENTRIES must be a power of two in the range 4..32");
    end
    if (ENABLE_BTB && BTB_TAG_W > 30) begin : gen_btb_tag_w_chk
        initial $fatal(1, "BTB_TAG_W must be <= 30");
    end
endgenerate

    if (ENABLE_BTB && SYNC_TARGET_RAM) begin : gen_bram_btb
        // Synchronous reads advance beside the caller's PC registers. Valid
        // and counters remain packed FFs; optional tag RAM has one replica
        // for lookup and one for update, each with one read and one write port.
        logic [BTB_ENTRIES-1:0] nn_valid;
        logic [TAG_W-1:0] nn_lookup_tag;
        logic [BTB_ENTRIES-1:0][1:0] nn_count;
        logic [INDEX_W-1:0] nn_lookup_index, nn_update_index, nn_prefetch_index;
        logic nn_lookup_hit, nn_update_hit, nn_target_write;
        logic nn_lookup_tag_match, nn_update_tag_match;
        (* syn_ramstyle = "block_ram", ram_style = "block" *) logic [31:0] nn_targets [0:BTB_ENTRIES-1];
        logic [31:0] nn_read_target, nn_written_target;
        logic nn_target_written;
        logic [INDEX_W-1:0] nn_written_index;
        wire nn_write_bypass = nn_target_written && nn_written_index == nn_lookup_index;
        wire [31:0] nn_selected_target = nn_write_bypass ? nn_written_target : nn_read_target;

        assign nn_lookup_index = btb_index(ia_btb_req_pc);
        assign nn_update_index = btb_index(ex_btb_upd_pc);
        assign nn_prefetch_index = btb_index(ia_btb_prefetch_pc);
        assign nn_lookup_hit = nn_valid[nn_lookup_index] && nn_lookup_tag_match;
        assign nn_update_hit = nn_valid[nn_update_index] && nn_update_tag_match;
        assign nn_target_write = !rst && ex_btb_upd_valid && ex_btb_upd_tgtvld &&
            (nn_update_hit || ex_btb_upd_taken);
        wire nn_tag_allocate = !rst && ex_btb_upd_valid && !nn_update_hit &&
                               ex_btb_upd_taken && ex_btb_upd_tgtvld;
`ifdef LM_DCACHE_WRITEBACK
        if (SYNC_TAG_RAM) begin : gen_sync_tags
            (* syn_ramstyle = "block_ram", ram_style = "block" *)
                logic [TAG_W-1:0] nn_lookup_tags [0:BTB_ENTRIES-1];
            (* syn_ramstyle = "block_ram", ram_style = "block" *)
                logic [TAG_W-1:0] nn_update_tags [0:BTB_ENTRIES-1];
            logic [TAG_W-1:0] nn_read_lookup_tag, nn_read_update_tag, nn_written_tag;
            logic [INDEX_W-1:0] nn_written_index;
            logic nn_tag_written;
            (* syn_keep = 1 *) wire [INDEX_W-1:0] nn_id_update_index =
                btb_index(id_btb_prefetch_update_pc);
            // The synchronous update port previews ID every clock. Dispatch
            // only selects the result used by the EX owner after the edge.
            logic nn_update_read_owned;
            logic nn_held_update_match;
            logic nn_update_base_match;
            always_ff @(posedge clk) begin
                if (nn_tag_allocate) begin
                    nn_lookup_tags[nn_update_index] <= ex_btb_upd_pc[31-:TAG_W];
                    nn_update_tags[nn_update_index] <= ex_btb_upd_pc[31-:TAG_W];
                    nn_written_tag <= ex_btb_upd_pc[31-:TAG_W];
                end
                nn_read_lookup_tag <= nn_lookup_tags[nn_prefetch_index];
                nn_read_update_tag <= nn_update_tags[nn_id_update_index];
                nn_update_read_owned <= id_btb_prefetch_update_enable;
                if (nn_update_read_owned || (nn_tag_written && nn_written_index == nn_update_index))
                    nn_held_update_match <= nn_update_tag_match;
                nn_tag_written <= nn_tag_allocate;
                nn_written_index <= nn_update_index;
            end
            // Explicit forwarding covers both synchronous-port collisions.
            // Compare after registration to keep next-PC generation out of
            // a wide RAM-data selection path before the clock edge.
            assign nn_lookup_tag = nn_tag_written && nn_written_index == nn_lookup_index ?
                                   nn_written_tag : nn_read_lookup_tag;
            // Compare the registered RAM and forwarded tags in parallel.
            // Only the final one-bit choice depends on the folded PC index;
            // that late choice no longer precedes a full-width comparison.
            (* syn_keep = 1 *) wire nn_lookup_ram_match =
                nn_read_lookup_tag == ia_btb_req_pc[31-:TAG_W];
            (* syn_keep = 1 *) wire nn_lookup_forward_match =
                nn_written_tag == ia_btb_req_pc[31-:TAG_W];
            (* syn_keep = 1 *) wire nn_update_ram_match =
                nn_read_update_tag == ex_btb_upd_pc[31-:TAG_W];
            (* syn_keep = 1 *) wire nn_update_forward_match =
                nn_written_tag == ex_btb_upd_pc[31-:TAG_W];
            assign nn_lookup_tag_match = nn_tag_written && nn_written_index == nn_lookup_index ?
                nn_lookup_forward_match : nn_lookup_ram_match;
            assign nn_update_base_match = nn_update_read_owned ? nn_update_ram_match : nn_held_update_match;
            assign nn_update_tag_match = nn_tag_written && nn_written_index == nn_update_index ?
                nn_update_forward_match : nn_update_base_match;
`ifndef SYNTHESIS
            lookup_tag_choice_equivalent: assert property (@(posedge clk) disable iff (rst)
                nn_valid[nn_lookup_index] |->
                    nn_lookup_tag_match == (nn_lookup_tag == ia_btb_req_pc[31-:TAG_W]));
            // Independent asynchronous reference for the training port.
            logic [TAG_W-1:0] verification_update_tags [BTB_ENTRIES];
            always_ff @(posedge clk)
                if (nn_tag_allocate)
                    verification_update_tags[nn_update_index] <= ex_btb_upd_pc[31-:TAG_W];
            update_tag_choice_equivalent: assert property (@(posedge clk) disable iff (rst)
                ex_btb_upd_valid && nn_valid[nn_update_index] |->
                    nn_update_tag_match ==
                        (verification_update_tags[nn_update_index] == ex_btb_upd_pc[31-:TAG_W]));
`endif
`else
        if (SYNC_TAG_RAM) begin : gen_sync_tags
            logic [TAG_W-1:0] nn_update_tag;
            (* syn_ramstyle = "block_ram", ram_style = "block" *)
                logic [TAG_W-1:0] nn_lookup_tags [0:BTB_ENTRIES-1];
            (* syn_ramstyle = "block_ram", ram_style = "block" *)
                logic [TAG_W-1:0] nn_update_tags [0:BTB_ENTRIES-1];
            logic [TAG_W-1:0] nn_read_lookup_tag, nn_read_update_tag, nn_written_tag;
            logic [INDEX_W-1:0] nn_written_index;
            logic nn_tag_written;
            (* syn_keep = 1 *) wire [INDEX_W-1:0] nn_id_update_index =
                btb_index(id_btb_prefetch_update_pc);
            wire [INDEX_W-1:0] nn_update_prefetch_index =
                id_btb_prefetch_update_enable ? nn_id_update_index : nn_update_index;
            always_ff @(posedge clk) begin
                if (nn_tag_allocate) begin
                    nn_lookup_tags[nn_update_index] <= ex_btb_upd_pc[31-:TAG_W];
                    nn_update_tags[nn_update_index] <= ex_btb_upd_pc[31-:TAG_W];
                    nn_written_tag <= ex_btb_upd_pc[31-:TAG_W];
                end
                nn_read_lookup_tag <= nn_lookup_tags[nn_prefetch_index];
                nn_read_update_tag <= nn_update_tags[nn_update_prefetch_index];
                nn_tag_written <= nn_tag_allocate;
                nn_written_index <= nn_update_index;
            end
            // Explicit forwarding covers both synchronous-port collisions.
            // Compare after registration to keep next-PC generation out of
            // a wide RAM-data selection path before the clock edge.
            assign nn_lookup_tag = nn_tag_written && nn_written_index == nn_lookup_index ?
                                   nn_written_tag : nn_read_lookup_tag;
            assign nn_update_tag = nn_tag_written && nn_written_index == nn_update_index ?
                                   nn_written_tag : nn_read_update_tag;
            // Compare the registered RAM and forwarded tags in parallel.
            // Only the final one-bit choice depends on the folded PC index;
            // that late choice no longer precedes a full-width comparison.
            (* syn_keep = 1 *) wire nn_lookup_ram_match =
                nn_read_lookup_tag == ia_btb_req_pc[31-:TAG_W];
            (* syn_keep = 1 *) wire nn_lookup_forward_match =
                nn_written_tag == ia_btb_req_pc[31-:TAG_W];
            (* syn_keep = 1 *) wire nn_update_ram_match =
                nn_read_update_tag == ex_btb_upd_pc[31-:TAG_W];
            (* syn_keep = 1 *) wire nn_update_forward_match =
                nn_written_tag == ex_btb_upd_pc[31-:TAG_W];
            assign nn_lookup_tag_match = nn_tag_written && nn_written_index == nn_lookup_index ?
                nn_lookup_forward_match : nn_lookup_ram_match;
            assign nn_update_tag_match = nn_tag_written && nn_written_index == nn_update_index ?
                nn_update_forward_match : nn_update_ram_match;
`ifndef SYNTHESIS
            lookup_tag_choice_equivalent: assert property (@(posedge clk) disable iff (rst)
                nn_valid[nn_lookup_index] |->
                    nn_lookup_tag_match == (nn_lookup_tag == ia_btb_req_pc[31-:TAG_W]));
            update_tag_choice_equivalent: assert property (@(posedge clk) disable iff (rst)
                nn_valid[nn_update_index] |->
                    nn_update_tag_match == (nn_update_tag == ex_btb_upd_pc[31-:TAG_W]));
            logic [31:0] nn_expected_update_pc;
            logic nn_expected_update_valid = 1'b0;
            always_ff @(posedge clk) begin
                if (nn_expected_update_valid) assert(ex_btb_upd_pc == nn_expected_update_pc)
                    else $fatal(1, "BTB tag RAM prefetch/update PC mismatch");
                nn_expected_update_pc <= id_btb_prefetch_update_enable ?
                    id_btb_prefetch_update_pc : ex_btb_upd_pc;
                nn_expected_update_valid <= 1'b1;
            end
`endif
`endif
        end else begin : gen_ff_tags
            logic [BTB_ENTRIES-1:0][TAG_W-1:0] nn_tags;
            always_ff @(posedge clk) begin
                if (rst) nn_tags <= '0;
                else if (nn_tag_allocate) nn_tags[nn_update_index] <= ex_btb_upd_pc[31-:TAG_W];
            end
            assign nn_lookup_tag = nn_tags[nn_lookup_index];
            assign nn_lookup_tag_match = nn_lookup_tag == ia_btb_req_pc[31-:TAG_W];
            assign nn_update_tag_match = nn_tags[nn_update_index] == ex_btb_upd_pc[31-:TAG_W];
        end
        always_ff @(posedge clk) begin
            if (nn_target_write) nn_targets[nn_update_index] <= ex_btb_upd_target;
            nn_read_target <= nn_targets[nn_prefetch_index];
            // Resolve a simultaneous read/write explicitly, independent of
            // the primitive's mixed-port collision value.
            nn_target_written <= nn_target_write;
            nn_written_index <= nn_update_index;
            if (nn_target_write) nn_written_target <= ex_btb_upd_target;
        end
        always_ff @(posedge clk) begin
            if (rst) begin
                nn_valid <= '0;
                nn_count <= '0;
            end else if (ex_btb_upd_valid) begin
                if (nn_update_hit)
                    nn_count[nn_update_index] <= btb_counter_next(nn_count[nn_update_index], ex_btb_upd_taken);
                else if (ex_btb_upd_taken && ex_btb_upd_tgtvld) begin
                    nn_valid[nn_update_index] <= 1'b1;
                    nn_count[nn_update_index] <= 2'b10;
                end
            end
        end
        assign ia_btb_pred_taken = ia_btb_req_valid && nn_lookup_hit && nn_count[nn_lookup_index][1];
        assign ia_btb_pred_target = ia_btb_req_valid && nn_lookup_hit ? nn_selected_target : 32'b0;
`ifndef SYNTHESIS
        logic [31:0] nn_expected_pc;
        logic nn_expected_valid = 1'b0;
        always_ff @(posedge clk) begin
            if (nn_expected_valid) assert(ia_btb_req_pc == nn_expected_pc)
                else $fatal(1, "BTB target RAM prefetch/request PC mismatch");
            nn_expected_pc <= ia_btb_prefetch_pc;
            nn_expected_valid <= 1'b1;
        end
`endif
    end else if (ENABLE_BTB) begin : gen_btb
        // Direct-mapped BTB entry arrays.  These are table-local state rather
        // than pipeline-stage signals.  The tag stores the top TAG_W bits of
        // the word-aligned PC (pc[31:32-TAG_W]).  By default TAG_W = 30-INDEX_W,
        // which excludes the INDEX_W index bits and fully disambiguates entries.
        // Smaller BTB_TAG_W values reduce storage at the cost of aliasing.
        // Only valid state needs reset. A newly valid slot receives its tag,
        // target and initial count on the same edge. Unpacked payload arrays
        // allow an asynchronous-read distributed RAM implementation.
        logic [BTB_ENTRIES-1:0] btb_entry_valid;
        // Only the Arty synthesis recipe opts into the Xilinx LUT RAM layout.
`ifdef LM_ARTY_A7_BTB_LUTRAM
        (* ram_style = "distributed" *) logic [TAG_W-1:0] btb_entry_tag [0:BTB_ENTRIES-1];
        (* ram_style = "distributed" *) logic [31:0] btb_entry_target [0:BTB_ENTRIES-1];
        (* ram_style = "distributed" *) logic [1:0] btb_entry_count [0:BTB_ENTRIES-1];
`else
        // Gowin requires packed arrays for dynamically indexed slot writes.
        logic [BTB_ENTRIES-1:0][TAG_W-1:0] btb_entry_tag;
        logic [BTB_ENTRIES-1:0][31:0] btb_entry_target;
        logic [BTB_ENTRIES-1:0][1:0] btb_entry_count;
`endif

        logic [INDEX_W-1:0] ia_btb_req_index;
        logic [INDEX_W-1:0] ex_btb_upd_index;
        logic               ia_btb_tag_hit;
        logic               ex_btb_upd_tag_hit;
        logic               ia_btb_pred_hit;

        assign ia_btb_req_index = btb_index(ia_btb_req_pc);
        if (EARLY_UPDATE_INDEX) begin : gen_early_index
            always_ff @(posedge clk) begin
                if (id_btb_prefetch_update_enable)
                    ex_btb_upd_index <= btb_index(id_btb_prefetch_update_pc);
            end
`ifndef SYNTHESIS
            update_index_matches_pc: assert property (@(posedge clk) disable iff (rst)
                ex_btb_upd_valid |-> ex_btb_upd_index == btb_index(ex_btb_upd_pc));
`endif
        end else begin : gen_ex_index
            assign ex_btb_upd_index = btb_index(ex_btb_upd_pc);
        end

        assign ia_btb_tag_hit = btb_entry_valid[ia_btb_req_index] &&
                                (btb_entry_tag[ia_btb_req_index] == ia_btb_req_pc[31-:TAG_W]);
        assign ex_btb_upd_tag_hit = btb_entry_valid[ex_btb_upd_index] &&
                                    (btb_entry_tag[ex_btb_upd_index] == ex_btb_upd_pc[31-:TAG_W]);

        assign ia_btb_pred_hit = ia_btb_req_valid && ia_btb_tag_hit;
        assign ia_btb_pred_taken = ia_btb_pred_hit && btb_entry_count[ia_btb_req_index][1];
        assign ia_btb_pred_target = ia_btb_pred_hit ? btb_entry_target[ia_btb_req_index] : 32'b0;

        wire write_target = !rst && ex_btb_upd_valid &&
                            ex_btb_upd_taken && ex_btb_upd_tgtvld;
        wire allocate_entry = write_target && !ex_btb_upd_tag_hit;
        wire write_counter = allocate_entry || (!rst && ex_btb_upd_valid && ex_btb_upd_tag_hit);
        wire [1:0] next_count = ex_btb_upd_tag_hit ?
            btb_counter_next(btb_entry_count[ex_btb_upd_index], ex_btb_upd_taken) : 2'b10;

        always_ff @(posedge clk) begin
            if (rst)
                btb_entry_valid <= '0;
            else if (allocate_entry)
                btb_entry_valid[ex_btb_upd_index] <= 1'b1;

            if (write_target)
                btb_entry_target[ex_btb_upd_index] <= ex_btb_upd_target;
            if (allocate_entry)
                btb_entry_tag[ex_btb_upd_index] <= ex_btb_upd_pc[31-:TAG_W];
            if (write_counter)
                btb_entry_count[ex_btb_upd_index] <= next_count;
        end
    end else begin : gen_no_btb
        assign ia_btb_pred_taken  = 1'b0;
        assign ia_btb_pred_target = 32'b0;
    end

endmodule  // btb

// SPDX-License-Identifier: MIT
// Copyright (c) 2026 adachi6k
//
// Gowin GW_JTAG-backed replacement for PULP riscv-dbg dmi_jtag.
//
// This module keeps the PULP dmi_jtag pin shape, reuses PULP dmi_cdc, and
// implements DTMCS/DMIACCESS directly on Gowin GW_JTAG USER chains:
//
//   ER1 / USER1 / IR 0x42 -> DTMCS
//   ER2 / USER2 / IR 0x43 -> DMIACCESS
//
// The separate dmi_jtag_tap adapter (experiments/adapter_probe/gowin_dmi_bscan_tap.sv)
// is useful for probes, but the tested Gowin hardware does not expose enough
// BSCANE2-like phase information for a fully transparent PULP TAP replacement.
// In particular, ER2 update/enable behavior is not reliable for DMIACCESS, so
// this full bridge treats completion of a 41-bit USER DR shift as the DMI
// update point.

module dmi_jtag #(
    parameter logic [31:0] IdcodeValue = 32'h0000_0DB3,
    // Gowin GW_JTAG USER2 presents tdi_o too late for posedge sampling on the
    // tested Tang devices.  Sample it on the falling TCK edge, then realign
    // the completed DR by one bit before decoding the DMI request.
    parameter bit GowinUser2NegedgeTdi = 1'b1
) (
    input  logic         clk_i,
    input  logic         rst_ni,
    input  logic         testmode_i,

    output logic         dmi_rst_no,
    output dm::dmi_req_t dmi_req_o,
    output logic         dmi_req_valid_o,
    input  logic         dmi_req_ready_i,

    input  dm::dmi_resp_t dmi_resp_i,
    output logic          dmi_resp_ready_o,
    input  logic          dmi_resp_valid_i,

    input  logic         tck_i,
    input  logic         tms_i,
    input  logic         trst_ni,
    input  logic         td_i,
    output logic         td_o,
    output logic         tdo_oe_o
);

    typedef enum logic [1:0] {
        DMINoError = 2'h0,
        DMIReservedError = 2'h1,
        DMIOPFailed = 2'h2,
        DMIBusy = 2'h3
    } dmi_error_e;

    typedef enum logic [2:0] {
        Idle,
        Read,
        WaitReadValid,
        Write,
        WaitWriteValid
    } state_e;

    localparam int unsigned DmiOpStatusWidth = 2;
    localparam int unsigned DmiDataWidth = 32;
    localparam int unsigned DmiAddressWidth = 7;
    localparam int unsigned DmiOpStatusLsb = 0;
    localparam int unsigned DmiOpStatusMsb =
        DmiOpStatusLsb + DmiOpStatusWidth - 1;
    localparam int unsigned DmiDataLsb = DmiOpStatusMsb + 1;
    localparam int unsigned DmiDataMsb = DmiDataLsb + DmiDataWidth - 1;
    localparam int unsigned DmiAddressLsb = DmiDataMsb + 1;
    localparam int unsigned DmiAddressMsb =
        DmiAddressLsb + DmiAddressWidth - 1;
    localparam int unsigned DmiWidth = DmiAddressMsb + 1;

    logic jtck;
    logic jtdi;
    logic jreset;
    logic jidle_er1;
    logic jidle_er2;
    logic jshift_capture;
    logic jshift_capture_q;
    logic jshift_done;
    logic jupdate;
    logic jtag_update;
    logic jen_er1;
    logic jen_er2;
    logic dtmcs_tdo;
    logic dmi_tdo;
    logic jtdi_negedge_q;

    // jreset is Gowin test_logic_reset_o.  On Tang Nano 9K hardware it can be
    // asserted during OpenOCD scans; using it as trst_ni or DMI clear made
    // DTMCS read back 0, so it is observed but not used as bridge reset.
    gowin_jtag_shim u_jtag (
        .jtck           (jtck),
        .jtdi           (jtdi),
        .jreset         (jreset),
        .jidle_er1      (jidle_er1),
        .jidle_er2      (jidle_er2),
        .jshift_capture (jshift_capture),
        .jupdate        (jupdate),
        .jen_er1        (jen_er1),
        .jen_er2        (jen_er2),
        .jtdo_er1       (dtmcs_tdo),
        .jtdo_er2       (dmi_tdo)
    );

    logic dtmcs_selected;
    logic er1_active;
    logic er2_active;
    logic dtmcs_select;

    assign jshift_done = ~jshift_capture & jshift_capture_q;
    assign jtag_update = jupdate | jshift_done;
    assign er1_active = jen_er1 | jidle_er1;
    assign er2_active = jen_er2 | jidle_er2;
    assign dtmcs_select = er1_active | (dtmcs_selected & ~er2_active);

    logic [31:0] dtmcs_dr_q;
    dmi_error_e error_q;
    dmi_error_e next_error;
    logic [31:0] dtmcs_read;
    wire dtmcs_hard_reset_req /* synthesis syn_keep = 1 */;
    wire dmi_cdc_hard_reset_req /* synthesis syn_keep = 1 */;
    // Preserve the two predecodes so the saved ER selection reaches the
    // high-fanout synchronous clear through only the final selection gate.
    // This is the distributed form of dtmcs_select & update & hardreset;
    // it adds no state and preserves the cycle of the CDC clear sequence.
    wire dtmcs_hard_reset_er1 /* synthesis syn_keep = 1 */;
    wire dtmcs_hard_reset_saved_enable /* synthesis syn_keep = 1 */;
    logic dtmcs_error_reset_req;
    logic dmi_clear;

    assign dtmcs_read = {
        14'b0,
        1'b0,
        1'b0,
        1'b0,
        3'd1,
        error_q,
        6'd7,
        4'd1
    };

    assign dtmcs_tdo = dtmcs_dr_q[0];
    assign dtmcs_hard_reset_er1 = er1_active & jtag_update & dtmcs_dr_q[17];
    assign dtmcs_hard_reset_saved_enable =
        ~er2_active & jtag_update & dtmcs_dr_q[17];
    // Resolve ER selection and the hard-reset bit before the late shift-done
    // decision. The local and CDC clears still occur on the identical edge.
    wire dtmcs_hard_reset_qualified /* synthesis syn_keep = 1 */;
    assign dtmcs_hard_reset_qualified = dtmcs_select & dtmcs_dr_q[17];
    assign dtmcs_hard_reset_req = dtmcs_hard_reset_qualified & jtag_update;
    // The CDC clear must occur on the same edge as the local clear. Use
    // the existing early ER predecodes so the saved selection reaches the
    // CDC through one gate, without the wide local-clear fanout.
    assign dmi_cdc_hard_reset_req = dtmcs_hard_reset_er1 |
        (dtmcs_selected & dtmcs_hard_reset_saved_enable);
    assign dtmcs_error_reset_req = dtmcs_select & jtag_update & dtmcs_dr_q[16];
    assign dmi_clear = dtmcs_hard_reset_req;

    always_ff @(posedge jtck or negedge trst_ni) begin
        if (!trst_ni) begin
            jshift_capture_q <= 1'b0;
            dtmcs_selected <= 1'b0;
        end else begin
            jshift_capture_q <= jshift_capture;
            if (er1_active) begin
                dtmcs_selected <= 1'b1;
            end else if (er2_active) begin
                dtmcs_selected <= 1'b0;
            end
        end
    end

    always_ff @(posedge jtck or negedge trst_ni) begin
        if (!trst_ni) begin
            dtmcs_dr_q <= '0;
        end else if (dmi_clear) begin
            dtmcs_dr_q <= '0;
        end else if (dtmcs_select & ~jshift_capture & ~jupdate) begin
            dtmcs_dr_q <= dtmcs_read;
        end else if (dtmcs_select & jshift_capture) begin
            dtmcs_dr_q <= {jtdi, dtmcs_dr_q[31:1]};
        end
    end

    state_e state_q;
    state_e next_state;
    logic [DmiWidth-1:0] dmi_dr_q;
    logic [DmiAddressWidth-1:0] address_q;
    logic [DmiAddressWidth-1:0] next_address;
    logic [DmiDataWidth-1:0] data_q;
    logic [DmiDataWidth-1:0] next_data;
    dmi_error_e capture_status;
    dm::dmi_req_t jtag_dmi_req;
    dm::dmi_resp_t jtag_dmi_resp;
    (* syn_keep = 1 *) logic jtag_dmi_req_valid;
    (* syn_keep = 1 *) logic dmi_request_state;
    logic jtag_dmi_req_ready;
    logic jtag_dmi_resp_valid;
    logic jtag_dmi_resp_ready;
    logic [31:0] response_data;
    dmi_error_e response_status;
    // Hard reset is itself qualified by update. The scan counter already
    // clears on every update, so it need not wait for ER/reset-bit decoding.
    wire dmi_scan_clear;
    assign dmi_scan_clear = jtag_update;
    logic [5:0] dmi_shift_count_q;
    logic dmi_update;
    logic [DmiWidth-1:0] dmi_update_dr;
    logic dmi_resp_pending_q;
    dm::dtm_op_e dmi_update_op;

    assign capture_status = (state_q == Idle) ? error_q : DMIBusy;
    assign dmi_tdo = dmi_dr_q[0];
    assign dmi_update_dr =
        GowinUser2NegedgeTdi ? {jtdi_negedge_q, dmi_dr_q[DmiWidth-1:1]} : dmi_dr_q;
    logic dmi_shift_full_q;
    assign dmi_update = jtag_update & dmi_shift_full_q;
    // ER2 enable can arrive after the first TCK. Save the status shifted
    // out, then qualify it by the same full scan that permits a DMI update.
    // A 32-bit DTMCS scan must not make an outstanding request sticky.
    logic dmi_scan_busy_q;
    wire dmi_last_shift = jshift_capture && dmi_shift_count_q == 6'(DmiWidth-1);
    wire dmi_busy_capture = dmi_last_shift && !dmi_scan_clear && dmi_scan_busy_q;

    always_ff @(posedge jtck or negedge trst_ni) begin
        if (!trst_ni) dmi_scan_busy_q <= 1'b0;
        else if (dmi_scan_clear) dmi_scan_busy_q <= 1'b0;
        else if (jshift_capture && !jshift_capture_q)
            dmi_scan_busy_q <= dmi_dr_q[DmiOpStatusMsb:DmiOpStatusLsb] == DMIBusy;
    end

    assign dmi_update_op =
        dm::dtm_op_e'(dmi_update_dr[DmiOpStatusMsb:DmiOpStatusLsb]);

    always_ff @(negedge jtck or negedge trst_ni) begin
        if (!trst_ni) begin
            jtdi_negedge_q <= 1'b0;
        end else begin
            jtdi_negedge_q <= jtdi;
        end
    end

    always_comb begin
        response_data = data_q;
        response_status = DMINoError;
        unique case (jtag_dmi_resp.resp)
            dm::DTM_SUCCESS: begin
                if (state_q == WaitReadValid) begin
                    response_data = jtag_dmi_resp.data;
                end
            end
            dm::DTM_ERR: begin
                response_data = 32'hDEAD_BEEF;
                response_status = DMIOPFailed;
            end
            dm::DTM_BUSY: begin
                response_data = 32'hB051_B051;
                response_status = DMIBusy;
            end
            default: begin
                response_data = 32'hBAAD_C0DE;
                response_status = DMIOPFailed;
            end
        endcase
    end

    always_ff @(posedge jtck or negedge trst_ni) begin
        if (!trst_ni) begin
            dmi_shift_count_q <= '0;
        end else if (dmi_scan_clear) begin
            dmi_shift_count_q <= '0;
        end else if (jshift_capture &&
                     (dmi_shift_count_q < 6'(DmiWidth))) begin
            dmi_shift_count_q <= dmi_shift_count_q + 6'd1;
        end
    end

    // Saturation occurs at exactly the 41st shifted bit. Keep that predicate
    // beside the counter so request/data selection does not decode six bits
    // after the final edge. Partial scans and clear/update retain their policy.
    always_ff @(posedge jtck or negedge trst_ni) begin
        if (!trst_ni) dmi_shift_full_q <= 1'b0;
        else if (dmi_scan_clear) dmi_shift_full_q <= 1'b0;
        else if (dmi_last_shift) dmi_shift_full_q <= 1'b1;
    end

`ifdef FPGA_DMI_PARALLEL_CAPTURE
    // Decode the early priorities before the late CDC response-valid signal.
    // The parallel data mux preserves clear > update > shift > response >
    // local capture, including hold when jtag_update has no full DMI update.
    wire dmi_dr_update_sel /* synthesis syn_keep = 1 */;
    wire dmi_dr_shift_sel /* synthesis syn_keep = 1 */;
    wire dmi_dr_capture_ready /* synthesis syn_keep = 1 */;
    logic dmi_dr_response_sel, dmi_dr_local_sel, dmi_dr_enable;
    logic [DmiWidth-1:0] dmi_dr_next;
    // Form the wide parallel selection before the late synchronous clear.
    // The clear is independent of each source-selection qualifier.
    wire [DmiWidth-1:0] dmi_dr_selected;
`ifdef FPGA_ENABLE_SV32
    (* syn_keep = 1 *) wire [DmiWidth-1:0] dmi_dr_held;
`endif
    // BEGIN DMI_PARALLEL_CAPTURE_COMB (also checked by the equivalence miter)
    assign dmi_dr_update_sel = dmi_update;
    assign dmi_dr_shift_sel = ~dmi_update & jshift_capture;
    assign dmi_dr_capture_ready = ~dmi_update & ~jshift_capture;
    assign dmi_dr_response_sel = dmi_dr_capture_ready &
        dmi_resp_pending_q & jtag_dmi_resp_valid;
    assign dmi_dr_local_sel = dmi_dr_capture_ready &
        ~(dmi_resp_pending_q & jtag_dmi_resp_valid) & ~jtag_update;
    assign dmi_dr_enable = dmi_clear | dmi_update | jshift_capture |
        (dmi_resp_pending_q & jtag_dmi_resp_valid) | ~jtag_update;
    assign dmi_dr_next = dmi_clear ? '0 : dmi_dr_selected;
    if (GowinUser2NegedgeTdi) begin : gen_serial_capture
        // The final USER2 falling edge supplies address bit 6 at update.
        // Shift and realignment share the payload, only status is cleared.
        wire serial_select /* synthesis syn_keep = 1 */;
        logic [DmiWidth-1:0] serial_data, capture_data;
        assign serial_select = dmi_update | jshift_capture;
        assign serial_data = {jtdi_negedge_q,
            dmi_dr_q[DmiWidth-1:3], dmi_dr_q[2:1] & {2{~dmi_update}}};
        assign capture_data = (dmi_resp_pending_q & jtag_dmi_resp_valid) ?
            {address_q, response_data, response_status} : {address_q, data_q, capture_status};
        assign dmi_dr_selected = serial_select ? serial_data : capture_data;
`ifdef FPGA_ENABLE_SV32
        // Serial transfer already implies the global transfer predicate.
        // Resolve response/local-capture versus hold in parallel, so the
        // late USER2 update decision selects the serial payload only once.
        wire capture_enable = (dmi_resp_pending_q & jtag_dmi_resp_valid) | ~jtag_update;
        wire [DmiWidth-1:0] capture_or_hold = capture_enable ? capture_data : dmi_dr_q;
        assign dmi_dr_held = serial_select ? serial_data : capture_or_hold;
`endif
    end else begin : gen_original_capture
    assign dmi_dr_selected =
        ({DmiWidth{dmi_dr_update_sel}} &
            {dmi_update_dr[DmiAddressMsb:DmiAddressLsb],
             dmi_update_dr[DmiDataMsb:DmiDataLsb], DMINoError}) |
        ({DmiWidth{dmi_dr_shift_sel}} &
            {GowinUser2NegedgeTdi ? jtdi_negedge_q : jtdi,
             dmi_dr_q[DmiWidth-1:1]}) |
        ({DmiWidth{dmi_dr_response_sel}} &
            {address_q, response_data, response_status}) |
        ({DmiWidth{dmi_dr_local_sel}} &
            {address_q, data_q, capture_status});
`ifdef FPGA_ENABLE_SV32
        wire transfer = dmi_update | jshift_capture |
            (dmi_resp_pending_q & jtag_dmi_resp_valid) | ~jtag_update;
        assign dmi_dr_held = transfer ? dmi_dr_selected : dmi_dr_q;
`endif
    end
    // END DMI_PARALLEL_CAPTURE_COMB
    // Hold selection is resolved before the late hard-reset predicate.
    // Keep that boundary so reset reaches the data pin directly instead of
    // crossing the high-fanout parallel-capture clock-enable reduction.
`ifndef FPGA_ENABLE_SV32
    wire dmi_dr_transfer = dmi_update | jshift_capture |
        (dmi_resp_pending_q & jtag_dmi_resp_valid) | ~jtag_update;
    (* syn_keep = 1 *) wire [DmiWidth-1:0] dmi_dr_held =
        dmi_dr_transfer ? dmi_dr_selected : dmi_dr_q;
`endif
    always_ff @(posedge jtck or negedge trst_ni) begin
        if (!trst_ni) dmi_dr_q <= '0;
        else dmi_dr_q <= dmi_clear ? '0 : dmi_dr_held;
    end

`ifndef SYNTHESIS
    logic [DmiWidth-1:0] dmi_dr_reference;
    always_comb begin
        dmi_dr_reference = dmi_dr_q;
        if (dmi_clear) dmi_dr_reference = '0;
        else if (dmi_update) dmi_dr_reference =
            {dmi_update_dr[DmiAddressMsb:DmiAddressLsb],
             dmi_update_dr[DmiDataMsb:DmiDataLsb], DMINoError};
        else if (jshift_capture) dmi_dr_reference =
            {GowinUser2NegedgeTdi ? jtdi_negedge_q : jtdi,
             dmi_dr_q[DmiWidth-1:1]};
        else if (dmi_resp_pending_q & jtag_dmi_resp_valid)
            dmi_dr_reference = {address_q, response_data, response_status};
        else if (~jtag_update)
            dmi_dr_reference = {address_q, data_q, capture_status};
    end
    dmi_parallel_matches_priority: assert property (@(posedge jtck)
        disable iff (!trst_ni)
        (dmi_dr_enable ? dmi_dr_next : dmi_dr_q) == dmi_dr_reference);
    dmi_held_matches_priority: assert property (@(posedge jtck)
        disable iff (!trst_ni)
        (dmi_clear ? '0 : dmi_dr_held) == dmi_dr_reference);
    dmi_parallel_selection_exclusive: assert property (@(posedge jtck)
        disable iff (!trst_ni) $onehot0({dmi_dr_update_sel,
            dmi_dr_shift_sel, dmi_dr_response_sel, dmi_dr_local_sel}));
`endif
`else
    always_ff @(posedge jtck or negedge trst_ni) begin
        if (!trst_ni) begin
            dmi_dr_q <= '0;
        end else if (dmi_clear) begin
            dmi_dr_q <= '0;
        end else if (dmi_update) begin
            dmi_dr_q <= {
                dmi_update_dr[DmiAddressMsb:DmiAddressLsb],
                dmi_update_dr[DmiDataMsb:DmiDataLsb],
                DMINoError
            };
        end else if (jshift_capture) begin
            dmi_dr_q <= {
                GowinUser2NegedgeTdi ? jtdi_negedge_q : jtdi,
                dmi_dr_q[DmiWidth-1:1]
            };
        end else if (dmi_resp_pending_q & jtag_dmi_resp_valid) begin
            dmi_dr_q <= {address_q, response_data, response_status};
        end else if (~jtag_update) begin
            dmi_dr_q <= {address_q, data_q, capture_status};
        end
    end
`endif

    always_ff @(posedge jtck or negedge trst_ni) begin
        if (!trst_ni) begin
            dmi_resp_pending_q <= 1'b0;
        end else if (dmi_clear) begin
            dmi_resp_pending_q <= 1'b0;
        end else if (dmi_update & (state_q == Idle) &
                     (error_q == DMINoError)) begin
            dmi_resp_pending_q <= (dmi_update_op == dm::DTM_READ) |
                                  (dmi_update_op == dm::DTM_WRITE);
        end else if (dmi_resp_pending_q & jtag_dmi_resp_valid) begin
            dmi_resp_pending_q <= 1'b0;
        end
    end

    always_comb begin
        next_state = state_q;
        next_address = address_q;
        next_data = data_q;
        next_error = error_q;
        if (dmi_clear) begin
            next_state = Idle;
            next_address = '0;
            next_data = '0;
            next_error = DMINoError;
        end else begin
            unique case (state_q)
                Idle: begin
                    if (dmi_update & (error_q == DMINoError)) begin
                        next_address =
                            dmi_update_dr[DmiAddressMsb:DmiAddressLsb];
                        next_data = dmi_update_dr[DmiDataMsb:DmiDataLsb];
                        unique case (dmi_update_op)
                            dm::DTM_READ: next_state = Read;
                            dm::DTM_WRITE: next_state = Write;
                            default: next_state = Idle;
                        endcase
                    end
                end

                Read: begin
                    if (jtag_dmi_req_ready) begin
                        next_state = WaitReadValid;
                    end
                end

                WaitReadValid: begin
                    if (jtag_dmi_resp_valid) begin
                        unique case (jtag_dmi_resp.resp)
                            dm::DTM_SUCCESS: begin
                                next_data = jtag_dmi_resp.data;
                            end
                            dm::DTM_ERR: begin
                                next_data = 32'hDEAD_BEEF;
                                if (error_q == DMINoError) begin
                                    next_error = DMIOPFailed;
                                end
                            end
                            dm::DTM_BUSY: begin
                                next_data = 32'hB051_B051;
                                if (error_q == DMINoError) begin
                                    next_error = DMIBusy;
                                end
                            end
                            default: begin
                                next_data = 32'hBAAD_C0DE;
                            end
                        endcase
                        next_state = Idle;
                    end
                end

                Write: begin
                    if (jtag_dmi_req_ready) begin
                        next_state = WaitWriteValid;
                    end
                end

                WaitWriteValid: begin
                    if (jtag_dmi_resp_valid) begin
                        unique case (jtag_dmi_resp.resp)
                            dm::DTM_ERR: begin
                                if (error_q == DMINoError) begin
                                    next_error = DMIOPFailed;
                                end
                            end
                            dm::DTM_BUSY: begin
                                if (error_q == DMINoError) begin
                                    next_error = DMIBusy;
                                end
                            end
                            default: begin
                            end
                        endcase
                        next_state = Idle;
                    end
                end

                default: begin
                    next_state = Idle;
                end
            endcase

            // Busy was already shifted out before any mid-scan response error.
            if (dmi_busy_capture || (dmi_update && state_q != Idle && error_q == DMINoError)) begin
                next_error = DMIBusy;
            end

            if (dtmcs_error_reset_req) begin
                next_error = DMINoError;
            end

        end
    end

    // Compute the next sticky status independently of reset fanout.
    // An update while busy still overrides a simultaneous response error.
    (* syn_keep = 1 *) dmi_error_e error_uncleared;
    always_comb begin
        error_uncleared = error_q;
        if ((state_q == WaitReadValid || state_q == WaitWriteValid) &&
            jtag_dmi_resp_valid && error_q == DMINoError) begin
            case (jtag_dmi_resp.resp)
                dm::DTM_ERR: error_uncleared = DMIOPFailed;
                dm::DTM_BUSY: error_uncleared = DMIBusy;
                default: begin end
            endcase
        end
        if (dmi_busy_capture || (dmi_update && state_q != Idle && error_q == DMINoError))
            error_uncleared = DMIBusy;
    end
    // Both DTMCS reset bits clear this status; neither changes that edge.
    (* syn_keep = 1 *) wire error_reset_qualified =
        dtmcs_select && (dtmcs_dr_q[16] || dtmcs_dr_q[17]);
    wire error_clear = jtag_update && error_reset_qualified;

    always_ff @(posedge jtck or negedge trst_ni) begin
        if (!trst_ni) begin
            state_q <= Idle;
            address_q <= '0;
            data_q <= '0;
        end else if (dmi_clear) begin
            state_q <= Idle;
            address_q <= '0;
            data_q <= '0;
        end else begin
            state_q <= next_state;
            address_q <= next_address;
            data_q <= next_data;
        end
    end

    always_ff @(posedge jtck or negedge trst_ni) begin
        if (!trst_ni) error_q <= DMINoError;
        else error_q <= error_clear ? DMINoError : error_uncleared;
    end
`ifndef SYNTHESIS
    error_next_equivalent: assert property (@(posedge jtck) disable iff (!trst_ni)
        (error_clear ? DMINoError : error_uncleared) == next_error);
`endif

    assign jtag_dmi_req.addr = address_q;
    assign jtag_dmi_req.data = data_q;
    assign jtag_dmi_req.op = (state_q == Write) ? dm::DTM_WRITE : dm::DTM_READ;
    // Keep the four-input request permission separate from the high-fanout
    // local clear. De Morgan expansion preserves clear-cycle suppression
    // without requiring that shared clear net on the CDC request path.
    assign dmi_request_state = (state_q == Read) | (state_q == Write);
    assign jtag_dmi_req_valid = dmi_request_state & ~dtmcs_hard_reset_er1 &
        ~(dtmcs_selected & dtmcs_hard_reset_saved_enable);
    assign jtag_dmi_resp_ready = 1'b1;

`ifdef FPGA_DMI_RESPONSE_STAGE
    // Optional TCK-domain response stage after the unchanged CDC. The local
    // FSM, pending owner, and scan capture all consume this same delayed
    // response. Data has no reset obligation while its valid owner is clear.
    dm::dmi_resp_t jtag_dmi_resp_raw;
    logic jtag_dmi_resp_valid_raw;
    always_ff @(posedge jtck) begin
        jtag_dmi_resp <= jtag_dmi_resp_raw;
    end
    always_ff @(posedge jtck or negedge trst_ni) begin
        if (!trst_ni) jtag_dmi_resp_valid <= 1'b0;
        else if (dmi_clear) jtag_dmi_resp_valid <= 1'b0;
        else jtag_dmi_resp_valid <= jtag_dmi_resp_valid_raw;
    end
`endif

`ifndef SYNTHESIS
    cdc_clear_matches_local_clear: assert property (@(posedge jtck)
        dmi_cdc_hard_reset_req === dmi_clear);
    request_valid_matches_original_fsm: assert property (@(posedge jtck)
        disable iff (!trst_ni) !$isunknown(state_q) |->
            jtag_dmi_req_valid ===
                (((state_q == Read) | (state_q == Write)) & ~dmi_clear));
`endif

    dmi_cdc i_dmi_cdc (
        .tck_i                (jtck),
        .trst_ni              (trst_ni),
        .jtag_dmi_req_i       (jtag_dmi_req),
        .jtag_dmi_ready_o     (jtag_dmi_req_ready),
        .jtag_dmi_valid_i     (jtag_dmi_req_valid),
        .jtag_dmi_cdc_clear_i (dmi_cdc_hard_reset_req),
`ifdef FPGA_DMI_RESPONSE_STAGE
        .jtag_dmi_resp_o      (jtag_dmi_resp_raw),
        .jtag_dmi_valid_o     (jtag_dmi_resp_valid_raw),
`else
        .jtag_dmi_resp_o      (jtag_dmi_resp),
        .jtag_dmi_valid_o     (jtag_dmi_resp_valid),
`endif
        .jtag_dmi_ready_i     (jtag_dmi_resp_ready),
        .clk_i                (clk_i),
        .rst_ni               (rst_ni),
        .core_dmi_rst_no      (dmi_rst_no),
        .core_dmi_req_o       (dmi_req_o),
        .core_dmi_valid_o     (dmi_req_valid_o),
        .core_dmi_ready_i     (dmi_req_ready_i),
        .core_dmi_resp_i      (dmi_resp_i),
        .core_dmi_ready_o     (dmi_resp_ready_o),
        .core_dmi_valid_i     (dmi_resp_valid_i)
    );

    assign td_o = 1'b0;
    assign tdo_oe_o = 1'b0;

    logic [6:0] unusedcompat;
    assign unusedcompat = {
        tck_i,
        tms_i,
        td_i,
        testmode_i,
        jreset,
        jidle_er1 ^ jidle_er2,
        ^IdcodeValue
    };

endmodule

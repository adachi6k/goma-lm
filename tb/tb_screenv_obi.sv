// SPDX-License-Identifier: Apache-2.0
// Model only the Gowin USER2 primitive. Exercise the shipped shim, DTM,
// clock crossing, Debug Module and SBA logic without a vendor simulator.
module GW_JTAG (
    input wire tck_pad_i, tms_pad_i, tdi_pad_i,
    output wire tdo_pad_o,
    output bit tck_o = 1, tdi_o,
    output wire test_logic_reset_o, run_test_idle_er1_o, run_test_idle_er2_o,
    output bit shift_dr_capture_dr_o,
    output wire pause_dr_o, update_dr_o, enable_er1_o, enable_er2_o,
    input wire tdo_er1_i, tdo_er2_i
);
    assign {tdo_pad_o, test_logic_reset_o, run_test_idle_er1_o,
            pause_dr_o, update_dr_o, enable_er1_o} = '0;
    assign enable_er2_o = 1'b1;
    assign run_test_idle_er2_o = !shift_dr_capture_dr_o;

    task automatic cycle(input bit serial = 0);
        tdi_o = serial;
        #3 tck_o = 0;
        #7 tck_o = 1;
        #4;
    endtask

    task automatic scan_dmi(input logic [6:0] address, input logic [31:0] value,
                            input dm::dtm_op_e op);
        logic [40:0] request;
        request = {address, value, op};
        // In negedge mode the final address bit arrives at shift-done.
        shift_dr_capture_dr_o = 1;
        cycle();
        for (int i = 0; i < 40; i++) cycle(request[i]);
        shift_dr_capture_dr_o = 0;
        cycle(request[40]);
        repeat (16) cycle();
    endtask
endmodule

// Minimal ScreenV bus fixture. No graphics RTL or FPGA tools required.
module tb_screenv_obi;
    import lm_fpga_region_pkg::*;
`ifdef SYNTHESIS
    initial $fatal(1, "screenv-obi requires the simulation assertions");
`endif
    localparam logic [31:0] RAM = 32'h2000_0000, MASK = 32'hffff_0000;
    localparam logic [31:0] REPORT = 32'h1000_0020;
    localparam lm_region_pkg::region_map_t MAP = platform_map(
        0, 'h10000, RAM, MASK, 'h10000000, REPORT, 0, 0, 0, 0, 0, 0, 0, 0, 0);

    bit clk, rst = 1;
    always #5 clk = !clk;
    logic [31:0] mem [0:16383];
    string image;
    initial begin
        if (!$value$plusargs("hex=%s", image)) $fatal(1, "Missing firmware");
        $readmemh(image, mem);
        repeat (5) @(negedge clk);
        rst = 0;
        repeat (4000) @(posedge clk);
        $fatal(1, "No valid ScreenV report");
    end

    obi_pkg::obi_req_t cpu, bus;
    obi_pkg::obi_resp_t resp, result;
    LM_obi_wrapper #(
        .RESET_VECTOR(RAM), .ENABLE_DEBUG(1), .ENABLE_BEXT(0),
        .ENABLE_ZICOND(0), .ENABLE_AEXT(0), .ENABLE_UMODE(1),
        .ENABLE_PMA(1), .ENABLE_PRECISE_MEMORY(1),
        .LSU_FORWARD_BASE(RAM), .LSU_FORWARD_MASK(MASK),
        .SRAM_BASE(RAM), .SRAM_MASK(MASK), .REGIONS(MAP)
    ) lm (
        .clk, .rst, .obi_req_o(cpu), .obi_resp_i(resp),
        // Hardware uses the internal USER chains. Release TRST_N after POR.
        .jtag_tck(1'b0), .jtag_tms(1'b0), .jtag_tdi(1'b0), .jtag_trst_n(!rst),
        .jtag_tdo(), .ndmreset_o(), .mtime_irq(1'b0), .mtime_stop(),
        .mexternal_irq(1'b0), .msoftware_irq(1'b0), .sexternal_irq(1'b0),
        .mtime_value(64'b0)
    );
    wire peripheral_rst = rst || lm.ndmreset_o;
    obi_cut cut (.clk, .rst(peripheral_rst), .sbr_req(cpu), .sbr_resp(resp),
                 .mgr_req(bus), .mgr_resp(result));

    // DMI polling cannot distinguish adjacent clocks. Check the pins sampled
    // by the hart and DM, including short requests and held resets.
    reset_ack_on_hart_reset: assert property (@(posedge clk) disable iff (rst)
        lm.gen_debug.u_dm_top.ndmreset_ack_i == $rose(lm.lm_core.rst))
        else $fatal(1, "DM must acknowledge exactly the first hart reset cycle");

    // Fetch from the disabled DM window through the real OBI cut.
    // The stub must respond on the cycle after each manager-side request.
    LM_obi_wrapper #(
        .RESET_VECTOR(0), .DM_BASE_ADDR(0), .ENABLE_DEBUG(0)
    ) stub (
        .clk, .rst, .obi_req_o(), .obi_resp_i('0),
        .jtag_tck(1'b0), .jtag_tms(1'b0), .jtag_tdi(1'b0), .jtag_trst_n(1'b0),
        .jtag_tdo(), .ndmreset_o(), .mtime_irq(1'b0), .mtime_stop(),
        .mexternal_irq(1'b0), .msoftware_irq(1'b0), .sexternal_irq(1'b0),
        .mtime_value(64'b0)
    );
    bit expect_response, stub_returned;
    always_ff @(posedge clk) begin
        if (!rst) begin
            if (!stub.dm_slv_gnt || stub.dm_slv_rvalid != expect_response)
                $fatal(1, "disabled DM lost or duplicated an OBI transfer");
            expect_response <= stub.dm_cut_mgr_req.req;
            if (stub.xbar_mst_rvalid_out[0]) stub_returned <= 1;
        end
    end
    initial begin
        if (!stub.LM_HARTINFO.dataaccess || stub.LM_HARTINFO.datasize != 2 ||
            stub.LM_HARTINFO.dataaddr != 12'h380 || lm.LM_HARTINFO.datasize != 0)
            $fatal(1, "incorrect debug data window in hartinfo");
    end

    task automatic dmi_write(input logic [6:0] address, input logic [31:0] value);
        lm.gen_debug.u_dmi_jtag.u_jtag.u_gw_jtag.scan_dmi(address, value, dm::DTM_WRITE);
        if (lm.gen_debug.u_dmi_jtag.error_q != 0)
            $fatal(1, "DMI write failed at %h", address);
    endtask

    // Read through the USER2 bridge and check the completed DTM response.
    task automatic check_dmi(input logic [6:0] address, input logic [31:0] mask,
                             input logic [31:0] expected);
        lm.gen_debug.u_dmi_jtag.u_jtag.u_gw_jtag.scan_dmi(address, 0, dm::DTM_READ);
        if (lm.gen_debug.u_dmi_jtag.error_q != 0 ||
            lm.gen_debug.u_dmi_jtag.dmi_resp_pending_q ||
            (lm.gen_debug.u_dmi_jtag.data_q & mask) !== expected)
            $fatal(1, "DMI %h got %h mask %h expected %h", address,
                   lm.gen_debug.u_dmi_jtag.data_q, mask, expected);
    endtask

    localparam logic [31:0] SBA_ADDR = RAM + 32'hff00;
    localparam logic [31:0] BYTE_ADDR = SBA_ADDR + 1;
    bit byte_granted, byte_written, byte_replied;
    bit stall = 1, testing_reset = 1;
    int unsigned fetches, fetch_replies, writes, write_replies, transfers;
    assert property (@(posedge clk) disable iff (rst)
        bus.req && !result.gnt |=> bus.req && $stable(bus.a))
        else $fatal(1, "external offer changed before acceptance");
    always_ff @(posedge clk) begin
        if (!rst && testing_reset) begin
            if (lm.xbar_mst_gnt_out[0]) fetches <= fetches + 1;
            if (lm.xbar_mst_rvalid_out[0]) fetch_replies <= fetch_replies + 1;
            if (lm.dm_sba_ext_write_accept) writes <= writes + 1;
            if (lm.xbar_mst_rvalid_out[2]) write_replies <= write_replies + 1;
            if (bus.req && result.gnt) transfers <= transfers + 1;
            if (lm.ndmreset_o && (stall || fetches == 0 || fetch_replies != fetches ||
                writes != 1 || write_replies != 1 || transfers != fetches + writes ||
                !lm.lm_core.rst || !lm.u_obi_xbar.rst))
                $fatal(1, "reset before all CPU and SBA transfers drained");
        end else if (!rst) begin
            if (lm.xbar_mst_gnt_out[2]) begin
                if (byte_granted || !lm.reservation_snoop_valid ||
                    lm.reservation_snoop_addr != BYTE_ADDR || lm.reservation_snoop_strb != 4'b0010)
                    $fatal(1, "wrong or duplicate SBA grant after dmactive clear");
                byte_granted <= 1;
            end
            if (lm.xbar_mst_rvalid_out[2]) begin
                if (!byte_written || byte_replied) $fatal(1, "unexpected SBA response");
                byte_replied <= 1;
            end
        end
    end

    initial begin : debug_reset
        obi_pkg::obi_a_t offered;
        repeat (3) lm.gen_debug.u_dmi_jtag.u_jtag.u_gw_jtag.cycle();
        wait (!rst);
        repeat (16) lm.gen_debug.u_dmi_jtag.u_jtag.u_gw_jtag.cycle();
        while (!bus.req) @(negedge clk);
        offered = bus.a;
        if (offered.we || offered.addr != RAM) $fatal(1, "missing stalled reset fetch");
        dmi_write(7'h10, 1);
        dmi_write(7'h10, 32'h1000_0001); // acknowledge power-on reset
        check_dmi(7'h11, 32'h000c_0000, 0);
        // Unsupported post-increment must fail before attempting a transfer.
        dmi_write(7'h17, 32'h002a_1005);
        check_dmi(7'h16, 32'h1700, 32'h200);
        // A supported read on this running hart would set Halt/Resume (4).
        // It must be ignored until the debugger clears Not Supported (2).
        dmi_write(7'h17, 32'h0022_1005);
        check_dmi(7'h16, 32'h1700, 32'h200);
        dmi_write(7'h16, 32'h700);
        dmi_write(7'h17, 32'h0022_1005);
        check_dmi(7'h16, 32'h1700, 32'h400);
        dmi_write(7'h16, 32'h700);
        check_dmi(7'h16, 32'h1700, 0);
        dmi_write(7'h38, 32'h0004_0000);
        dmi_write(7'h39, SBA_ADDR);
        dmi_write(7'h3c, 32'hbad0_cafe);
        if (writes != 1 || !lm.xbar_slv_req_out[0] || lm.xbar_slv_gnt_in[0] ||
            !lm.xbar_slv_a_out[0].we || lm.xbar_slv_a_out[0].addr != SBA_ADDR)
            $fatal(1, "SBA write did not stall behind outstanding CPU fetches");
        dmi_write(7'h10, 3);
        check_dmi(7'h11, 32'h000c_0000, 0); // drain pending, no hart reset yet
        repeat (4) begin
            @(negedge clk);
            if (!lm.nn_dm_ndmreset || lm.ndmreset_o || !bus.req || bus.a !== offered ||
                fetches == 0 || fetch_replies != 0 || writes != 1 || write_replies != 0)
                $fatal(1, "stalled fetch or SBA ownership lost during reset request");
        end
        stall = 0;
        while (!lm.ndmreset_o) @(negedge clk);
        if (mem[SBA_ADDR[15:2]] != 32'hbad0_cafe) $fatal(1, "SBA write lost");
        repeat (2) @(negedge clk);
        if (!lm.ndmreset_o) $fatal(1, "reset dropped before debugger release");
        check_dmi(7'h11, 32'h000c_0000, 32'h000c_0000);
        // A held reset is one event. Acknowledging it must not re-arm it.
        dmi_write(7'h10, 32'h1000_0003);
        check_dmi(7'h11, 32'h000c_0000, 0);
        // While ndmreset blocks new grants, issue a byte write. Clearing
        // dmactive releases reset and clears the live SBA CSRs together.
        dmi_write(7'h38, 0);
        dmi_write(7'h39, BYTE_ADDR);
        dmi_write(7'h3c, 32'h5a);
        if (!lm.ndmreset_o || !lm.dm_mst_req || lm.xbar_mst_gnt_out[2] ||
            !lm.dm_mst_we || lm.dm_mst_addr != BYTE_ADDR || lm.dm_mst_be != 4'b0010 ||
            lm.dm_mst_wdata != 32'h5a00)
            $fatal(1, "missing ungranted SBA byte write during reset");
        testing_reset = 0;
        stall = 1;
        dmi_write(7'h10, 0);
        if (lm.gen_debug.u_dm_top.dmactive_o || lm.ndmreset_o)
            $fatal(1, "dmactive clear did not release reset");
        @(negedge clk);
        stall = 0;
        $display("PASS ScreenV debugger reset after stalled fetch and SBA write");
    end

    bit fetched, stored, loaded;
    logic valid;
    logic [31:0] data;
    wire [31:0] addr = bus.a.addr;
    assign result = '{gnt: !peripheral_rst && !stall, rvalid: valid, rdata: data, err: 1'b0};
    always_ff @(posedge clk) begin
        valid <= bus.req && result.gnt;
        if (bus.req && result.gnt && testing_reset) begin
            if (bus.a.we) begin
                if (addr != SBA_ADDR || bus.a.wdata != 32'hbad0_cafe || bus.a.be != 4'hf)
                    $fatal(1, "bad SBA transfer");
                mem[addr[15:2]] <= bus.a.wdata;
            end else data <= 32'h0000_0013; // NOP until the supervised restart
        end else if (bus.req && result.gnt && bus.a.we && addr == BYTE_ADDR) begin
            if (!byte_granted || byte_written || bus.a.be != 4'b0010 || bus.a.wdata != 32'h5a00)
                $fatal(1, "bad SBA byte write after dmactive clear");
            mem[addr[15:2]][15:8] <= bus.a.wdata[15:8];
            byte_written <= 1;
        end else if (bus.req && result.gnt) begin
            if (!fetched && (addr != RAM || bus.a.we)) $fatal(1, "Bad reset fetch");
            fetched <= 1;
            if (addr == REPORT) begin
                if (!stored || !loaded || !bus.a.we || bus.a.be != 4'hf ||
                    bus.a.wdata != 42) $fatal(1, "Bad report or missing SRAM traffic");
                if (!stub_returned) $fatal(1, "no disabled DM fetch response");
                if (!byte_replied || mem[SBA_ADDR[15:2]] != 32'hbad0_5afe)
                    $fatal(1, "lost SBA byte write across dmactive clear");
                $display("PASS ScreenV OBI: SRAM store/load and MMIO report 42");
                $finish;
            end else if ((addr & MASK) != RAM) begin
                $fatal(1, "Unexpected address %h", addr);
            end else if (bus.a.we) begin
                if (addr != RAM + 65532 || bus.a.be != 4'hf || bus.a.wdata != 42)
                    $fatal(1, "Bad SRAM store");
                mem[addr[15:2]] <= bus.a.wdata;
                stored <= 1;
            end else begin
                data <= mem[addr[15:2]];
                if (stored && addr == RAM + 65532) loaded <= 1;
            end
        end
    end
endmodule

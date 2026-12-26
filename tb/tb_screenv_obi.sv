// SPDX-License-Identifier: Apache-2.0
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
        repeat (2000) @(posedge clk);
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
        // Non-JTAG fixture only. Keep TRST_N high for Gowin hardware debug.
        .jtag_tck(1'b0), .jtag_tms(1'b0), .jtag_tdi(1'b0), .jtag_trst_n(1'b0),
        .jtag_tdo(), .ndmreset_o(), .mtime_irq(1'b0), .mtime_stop(),
        .mexternal_irq(1'b0), .msoftware_irq(1'b0), .sexternal_irq(1'b0),
        .mtime_value(64'b0)
    );
    obi_cut cut (.clk, .rst, .sbr_req(cpu), .sbr_resp(resp),
                 .mgr_req(bus), .mgr_resp(result));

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

    bit fetched, stored, loaded;
    logic valid;
    logic [31:0] data;
    wire [31:0] addr = bus.a.addr;
    assign result = '{gnt: !rst, rvalid: valid, rdata: data, err: 1'b0};
    always_ff @(posedge clk) begin
        valid <= bus.req && result.gnt;
        if (bus.req && result.gnt) begin
            if (!fetched && (addr != RAM || bus.a.we)) $fatal(1, "Bad reset fetch");
            fetched <= 1;
            if (addr == REPORT) begin
                if (!stored || !loaded || !bus.a.we || bus.a.be != 4'hf ||
                    bus.a.wdata != 42) $fatal(1, "Bad report or missing SRAM traffic");
                if (!stub_returned) $fatal(1, "no disabled DM fetch response");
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

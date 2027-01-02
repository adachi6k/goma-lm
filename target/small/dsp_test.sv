`include "tb_tohost_pkg.sv"

module tb;
    localparam bit ENABLE_MEXT = 0;
    bit clk, rst = 1;
    obi_pkg::obi_req_t bus;
    obi_pkg::obi_resp_t resp;
`ifdef TEST_BASE
    core dut(.clk(clk), .rst(rst), .*);
`elsif TEST_FULL
    core_dsp dut(.clk(clk), .rst(rst), .*);
`else
    core_dsp #(
`ifdef TEST_ZBB
        .ENABLE_ZBB(1),
`endif
`ifdef TEST_ZBS
        .ENABLE_ZBS(1),
`endif
`ifndef TEST_ZBA
        .ENABLE_ZBA(0),
`endif
`ifndef TEST_ZICOND
        .ENABLE_ZICOND(0),
`endif
`ifndef TEST_PEXT_SMALL_DSP
        .ENABLE_PEXT_SMALL_DSP(0),
`endif
`ifdef TEST_ZILX
        .ENABLE_ZILX(1)
`else
        .ENABLE_ZILX(0)
`endif
    ) dut(.clk(clk), .rst(rst), .*);
`endif
    `include "checks.svh"

    always @(posedge clk) if (!rst && $test$plusargs("trace") && dut.cpu.cm_cmvld)
        $display("pc=%08x instruction=%08x", dut.cpu.cm_instpc, dut.cpu.cm_icode);

    // The only permitted store is the final status. The cancelled indexed
    // load uses a sentinel address. Even a discarded read is wrong.
    always @(posedge clk) if (!rst && dut.dreq) begin
        if (dut.dwrite && dut.daddr != 32'h1000_0000)
            $fatal(1, "unexpected store %x", dut.daddr);
        if (!dut.dwrite && dut.daddr == 32'h8000_3ffc)
            $fatal(1, "cancelled or illegal load reached the bus");
    end
`ifdef TEST_ZILX
    // Reads may have device side effects even when rd is x0. Require
    // exactly one request at the reserved address, and full byte enables.
    bit zero_read;
    always @(posedge clk) begin
        if (rst) zero_read <= 0;
        else if (dut.dreq && dut.daddr == 32'h8000_3ff8) begin
            if (zero_read || dut.dstrb != 4'hf)
                $fatal(1, "invalid or duplicate indexed read to x0");
            zero_read <= 1;
        end else if (dut.dreq && dut.dwrite && !zero_read)
            $fatal(1, "indexed load to x0 suppressed");
    end
`endif
`ifdef TEST_PEXT_SMALL_DSP
    // Require SATI a2..a5, a0, 16 (encoded width minus one) on
    // successive accepted EX slots, independent of fetch/retire counts.
    int unsigned cycles;
    logic [2:0] sati_run;
    wire [31:0] sati_word = dut.cpu.ex_icode;
    always @(posedge clk) begin
        if (rst) begin
            cycles <= 0;
            sati_run <= 0;
        end else begin
            cycles <= cycles + 1;
            if (sati_run < 4) begin
                if (dut.cpu.ex_mlinstvld && dut.cpu.ex_idone &&
                    sati_word[31:12] == 20'he2f54 && sati_word[6:0] == 7'h1b &&
                    sati_word[11:7] == (5'd12 + {2'b0, sati_run})) begin
                    sati_run <= sati_run + 1'b1;
                    if (sati_run == 3)
                        $display("PASS SATI x4 in EX cycles %0d..%0d", cycles - 3, cycles);
                end else begin
                    sati_run <= 0;
                end
            end
            if (dut.dreq && dut.dwrite && sati_run != 4)
                $fatal(1, "missing four consecutive SATI issue cycles");
        end
    end

    // Reset after accepting a packed multiply and before its writeback.
    // A stale result must not reach the register file on restart.
    bit restarted;
    initial begin
        do @(posedge clk); while (rst || !dut.cpu.ex_mlinstvld ||
            dut.cpu.ex_icode[6:0] != 7'h3b || dut.cpu.ex_icode[14:12] != 7 ||
            dut.cpu.ex_icode[31:25] != 7'h40);
        @(negedge clk);
        rst = 1;
        repeat (2) @(negedge clk);
        rst = 0;
        restarted = 1;
    end
    bit first_write;
    always @(posedge clk) if (!rst) begin
        if (restarted && !first_write && (dut.cpu.wb_wbwren || dut.cpu.wb_ldwren)) begin
            if (!dut.cpu.wb_wbwren || dut.cpu.wb_wbdst != 5'd8 || dut.cpu.wb_wbdata != 32'h123)
                $fatal(1, "unexpected first write after reset");
            first_write <= 1;
        end
        if (dut.dreq && dut.dwrite && !first_write)
            $fatal(1, "missing packed multiply reset test");
    end
`endif
endmodule

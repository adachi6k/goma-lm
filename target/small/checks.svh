    logic [31:0] mem [0:4095];
    string image;
    initial begin
        if (!$value$plusargs("hex=%s", image)) $fatal;
        $readmemh(image, mem);
        repeat (8) @(negedge clk);
        rst = 0;
    end
    always #1 clk = !clk;
    logic valid; logic [31:0] data;
    assign resp.rvalid = valid;
    assign resp.rdata = data;
    assign resp.gnt = !rst;
    assign resp.err = 0;
    wire [11:0] word_idx = bus.a.addr[13:2];
    always @(posedge clk) if (!rst) begin
        if (dut.cpu.cm_ld_commit && (!dut.cpu.mm_lddone ||
            dut.cpu.cm_icode[11:7] != dut.cpu.mm_lddst))
            $fatal(1, "load response not aligned to commit");
    end
    if (ENABLE_MEXT) begin : check_dual_write
        always @(posedge clk) if (!rst && dut.cpu.ex_dvdone && dut.cpu.cm_ld_commit) begin
            if (dut.cpu.gen_rf_2r2w.gpr.wen0 !== 1'b1 ||
                dut.cpu.gen_rf_2r2w.gpr.wen1 !== 1'b1 ||
                dut.cpu.gen_rf_2r2w.gpr.widx0 !== 5'd12 ||
                dut.cpu.gen_rf_2r2w.gpr.wdata0 !== 32'd14 ||
                dut.cpu.gen_rf_2r2w.gpr.widx1 !== 5'd13 ||
                dut.cpu.gen_rf_2r2w.gpr.wdata1 !== 32'h5a5)
                $fatal(1, "incorrect simultaneous DIV and load writeback");
            $display("PASS simultaneous DIV and load writeback");
        end
    end else begin : check_single_write
        // Model the two producers separately, before LM merges the write port.
        // Read the array outputs before same-cycle forwarding can hide a bad write.
        logic [31:0] expected [0:31];
        logic [31:0] known;
        wire [4:0] rs1 = dut.cpu.id_rvdec.rs1;
        wire [4:0] rs2 = dut.cpu.id_rvdec.rs2;
        always @(posedge clk) begin
            if (rst) begin
                known <= 32'b1;
                expected[0] <= 0;
            end else begin
                if (dut.cpu.wb_wbwren && dut.cpu.wb_ldwren)
                    $fatal(1, "simultaneous writes to single port");
                if (known[rs1] && dut.cpu.gen_rf_2r1w.raw0 !== expected[rs1])
                    $fatal(1, "2R1W read port 0 mismatch at x%0d", rs1);
                if (known[rs2] && dut.cpu.gen_rf_2r1w.raw1 !== expected[rs2])
                    $fatal(1, "2R1W read port 1 mismatch at x%0d", rs2);
                if (dut.cpu.wb_wbwren && dut.cpu.wb_wbdst != 0) begin
                    known[dut.cpu.wb_wbdst] <= 1;
                    expected[dut.cpu.wb_wbdst] <= dut.cpu.wb_wbdata;
                end
                if (dut.cpu.wb_ldwren && dut.cpu.wb_lddst != 0) begin
                    known[dut.cpu.wb_lddst] <= 1;
                    expected[dut.cpu.wb_lddst] <= dut.cpu.wb_lddata;
                end
            end
        end
    end
    always @(posedge clk) begin
        if ($time > 2000000) $fatal(1, "timeout");
        valid <= bus.req && !rst;
        if (bus.req && !rst) begin
            data <= mem[word_idx];
            if (bus.a.we && bus.a.be == 4'hf)
                $display("store %08x %08x", bus.a.addr, bus.a.wdata);
            if (bus.a.we && bus.a.addr == 32'h10000000) begin
                if (!tb_tohost_pkg::success(bus.a.wdata, bus.a.be))
                    $fatal(1, "result requires a full-word store of 1, be=%b, data=%08x", bus.a.be, bus.a.wdata);
                $display("result %08x", bus.a.wdata);
                $finish;
            end else if (bus.a.addr[31:14] != 18'h20000)
                $fatal(1, "address %x", bus.a.addr);
            else if (bus.a.we)
                for (int i=0; i<4; i++)
                    if (bus.a.be[i]) mem[word_idx][8*i+:8] <= bus.a.wdata[8*i+:8];
        end
    end

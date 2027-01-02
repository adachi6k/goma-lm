module tb #(parameter bit DSP = 0);
    bit clk, rst = 1;
    obi_pkg::obi_req_t ibus, dbus;
    obi_pkg::obi_resp_t iresp, dresp;
    core_dual #(.DSP(DSP)) dut(.clk(clk), .rst(rst), .*);

    localparam logic [31:0] Base = 32'h8000_0000;
    localparam logic [31:0] Data = Base + 'h3000;
    logic [31:0] mem [0:4095];
    wire [11:0] iw = ibus.a.addr[13:2];
    wire [11:0] dw = dbus.a.addr[13:2];
    string image;
    initial begin
        if (!$value$plusargs("hex=%s", image)) $fatal;
        $readmemh(image, mem);
        repeat (8) @(negedge clk);
        rst = 0;
    end
    always #1 clk = !clk;
    logic iv, dv;
    logic [31:0] idata, ddata;
    assign iresp.rvalid = iv;
    assign dresp.rvalid = dv;
    assign iresp.rdata = idata;
    assign dresp.rdata = ddata;
    assign iresp.gnt = !rst;
    assign dresp.gnt = !rst;
    assign iresp.err = 0;
    assign dresp.err = 0;

    // Each accepted request, including a store, has one response next cycle.
    always @(posedge clk) begin
        if ($time > 2000) $fatal(1, "timeout");
        iv <= ibus.req && !rst;
        dv <= dbus.req && !rst;
        if (!rst && ibus.req) begin
            if (ibus.a.we || ibus.a.addr[31:14] != Base[31:14] || ibus.a.addr[1:0] != 0)
                $fatal(1, "invalid fetch %08x", ibus.a.addr);
            idata <= mem[iw];
        end
        if (!rst && dbus.req) begin
            ddata <= mem[dw];
            if (dbus.a.we) begin
                if (ibus.req && iw == dw) $fatal(1, "mixed-port read/write collision");
                for (int i = 0; i < 4; i++)
                    if (dbus.a.be[i]) mem[dw][8*i+:8] <= dbus.a.wdata[8*i+:8];
            end
        end
    end

    int unsigned txn;
    task automatic check_data(input logic we, input logic [31:0] addr,
                              input logic [3:0] be, input logic [31:0] data);
        if (dbus.a.we !== we || dbus.a.addr !== addr || dbus.a.be !== be)
            $fatal(1, "txn %0d we %b addr %08x be %b", txn, dbus.a.we, dbus.a.addr, dbus.a.be);
        for (int i = 0; i < 4; i++)
            if (we && be[i] && dbus.a.wdata[8*i+:8] !== data[8*i+:8])
                $fatal(1, "txn %0d data %08x expected %08x", txn, dbus.a.wdata, data);
    endtask

    bit same_read, byte_overlap, stalled;
    logic [31:0] expected_pc = Base;
    always @(posedge clk) if (!rst) begin
        if (dbus.req) begin
            $display("access %08x %08x %b %b %08x", ibus.req ? ibus.a.addr : 0, dbus.a.addr,
                     ibus.req, dbus.a.we, dbus.a.we ? dbus.a.wdata : 0);
            if (ibus.req && !dbus.a.we && iw == dw) same_read <= 1;
            if (ibus.req && dbus.a.we && dbus.a.be == 4'b0010) byte_overlap <= 1;
            case (txn)
                0: check_data(1, Data, 15, 'h12345678);
                1: check_data(1, Data+1, 2, 'hab00);
                2: check_data(0, Data, 15, 0);
                3: check_data(0, Base+'h44, 15, 0);
                4: check_data(1, Data+4, 15, 'h1234ac23);
                5: check_data(1, Data+12, 15, mem['h44/4]);
                6: check_data(1, Data+28, 15, 4);
                7: check_data(0, Data+4, 15, 0);
                8: check_data(1, Data+20, 15, 'h1234ac23);
                9: check_data(1, Data+24, 15, 1);
                default: $fatal(1, "extra data transaction");
            endcase
            txn <= txn + 1;
        end
        if (dut.cpu.id_vld && dut.cpu.id_gprbusy && dut.cpu.id_instpc == Base+'h28)
            stalled <= 1;

        // Compare the complete ordered retirement stream, not speculative fetches.
        if (dut.cpu.cm_retire_valid || dut.cpu.cm_exception) begin
            $display("commit %08x %08x %b", dut.cpu.cm_instpc, dut.cpu.cm_icode, dut.cpu.cm_exception);
            if (dut.cpu.cm_instpc !== expected_pc ||
                dut.cpu.cm_icode !== mem[expected_pc[13:2]] ||
                dut.cpu.cm_exception !== (expected_pc == Base+'h50) ||
                dut.cpu.cm_retire_valid === dut.cpu.cm_exception)
                $fatal(1, "incorrect retirement or trap, expected PC %08x", expected_pc);
            case (expected_pc - Base)
                'h44: expected_pc <= Base+'h4c; // taken branch
                'h50: expected_pc <= Base+'h80; // misaligned load
                'h94: expected_pc <= Base+'h58; // mret
                'h64: begin
                    if (txn != 10 || !same_read || !byte_overlap || !stalled)
                        $fatal(1, "missing coverage txn=%0d same=%b byte=%b stall=%b",
                               txn, same_read, byte_overlap, stalled);
                    $display("PASS concurrent ports");
                    $finish;
                end
                default: expected_pc <= expected_pc + 4;
            endcase
        end
    end
endmodule

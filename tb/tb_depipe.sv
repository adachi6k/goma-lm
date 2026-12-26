module tb_depipe (
    input clk,
    input rst,
    input quiet,
    input depipe_filter_debug_mode,
    input [31:0] iaddr,
    input ireq,
    input iready,
    input [31:0] irdata,
    input irvalid,
    input if_outstanding,
    input id_dpvld,
    input ex_exvld,
    input ex_idone,
    input mm_cmvld,
    input mm_instvld,
    input cm_cmvld,
    input wb_wbwren,
    input ex_brflush,
    input [4:0] wb_wbdst,
    input [31:0] wb_wbdata,
    input mm_lddone,
    input [4:0] mm_lddst,
    input [31:0] mm_lddata,
    input wb_ldwren,
    input [4:0] wb_lddst,
    input [31:0] wb_lddata,
    input [31:0] cm_instpc,
    input [32*8-1:0] dasm,
    input [31:0] daddr,
    input [3:0]  dstrb,
    input [31:0] dwdata,
    input        dwrite,
    input        dreq,
    input        dready,
    input [31:0] drdata,
    input        drvalid,
    input        derror,
    input [31:0] csr_time,
    input        debug_mode
);

    integer file;
    initial begin
        file = $fopen("depipe_out.txt", "w");
    end

    final begin
        $fclose(file);
    end

    // Pipeline delay for disassembly string (ID → EX → MM → CM)
    reg [32*8-1:0] ex_dasm, mm_dasm, cm_dasm;
    // mm_lddone includes the LSU response skid/FIFO read for loads.
    // The drvalid term is the backend OBI data response; without mm_lddone,
    // it marks the in-order store response cycle.
    wire mm_complete = mm_lddone | (drvalid & ~mm_lddone & mm_instvld);

    always @(posedge clk) begin
        if (id_dpvld) ex_dasm <= dasm;
        if (ex_idone) mm_dasm <= ex_dasm;
        if (mm_cmvld) cm_dasm <= mm_dasm;
    end

    // depipe view
    always @(posedge clk) begin
        if (!quiet && !(depipe_filter_debug_mode && debug_mode)) begin
            if (rst) begin $fwrite(file, "---rst---"); end
            $fwrite(file, "%d: ", csr_time);
            $fwrite(file, "|%s", (ireq & iready) ? "IA" : (ireq ? "ia" : "  "));
            $fwrite(file, "|%s", irvalid ? "IF" : (if_outstanding ? "if" : "  "));
            $fwrite(file, "|%s", id_dpvld  ? "ID" : "  ");
            $fwrite(file, "|%s", ex_exvld  ? "EX" : "  ");
            $fwrite(file, "|%s", mm_complete ? "MM" : (mm_instvld ? "mm" : "  "));
            $fwrite(file, "|%s", cm_cmvld  ? "CM" : "  ");
            $fwrite(file, "|%s", wb_wbwren ? "WB" : "  ");
            $fwrite(file, "|%s", ex_brflush? "BR" : "  ");
            $fwrite(file, "|%s", debug_mode ? "D" : "M");
            $fwrite(file, "|%08x:", cm_cmvld ? cm_instpc : 32'h00000000);
            $fwrite(file, "%s", cm_cmvld ? cm_dasm : "                          ");
            if (wb_wbwren) begin
                $fwrite(file, "|x%02d<=%08x", wb_wbdst, wb_wbdata);
            end else begin
                $fwrite(file, "|             ");
            end
            if (wb_ldwren) begin
                $fwrite(file, "|x%02d<=%08x", wb_lddst, wb_lddata);
            end else begin
                $fwrite(file, "|             ");
            end

            if (dreq & dready & dwrite) begin
                $fwrite(file, "|(%08x)<=%08x", daddr, dwdata);
            end else if (dreq & dready & ~dwrite) begin
                $fwrite(file, "|(%08x)=>        ", daddr);
            end else begin
                $fwrite(file, "|                    ");
            end

            $fwrite(file, "\n");
            if (depipe_filter_debug_mode) begin
                $fflush(file);
            end
        end
    end
endmodule

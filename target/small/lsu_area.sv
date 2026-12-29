// Area-optimized single-entry Load/Store Unit.
//
// LM Small and Tang Nano 9K share this single-entry implementation. It
// accepts one load/store at a time and keeps the request in the MEM stage until
// the corresponding bus response is handled.  It intentionally omits the
// throughput-oriented issue/response FIFOs and committed store buffer used by
// src/lsu.sv.
//
// File-swap convention: this file defines module lsu to replace src/lsu.sv in
// target-specific filelists.  It is intentionally placed under target/small/
// rather than src/ to avoid accidental inclusion in flows that glob src/*.sv.
`include "lm_region_pkg.sv"
module lsu
    #(parameter int unsigned STOREBUF_DEPTH = 4,
      // Admission/ordering is enforced by LM. This LSU has no forwarding path.
      parameter bit ENABLE_PMA = 0,
      parameter logic [31:0] FORWARD_BASE = 32'h8000_0000,
      parameter logic [31:0] FORWARD_MASK = 32'hFFE0_0000,
      parameter logic [31:0] EX_DIRECT_EXCLUDE_BASE = 32'h0000_0000,
      parameter logic [31:0] EX_DIRECT_EXCLUDE_MASK = 32'h0000_0000,
      parameter logic [31:0] ROUTE_BASE = 32'h0000_0000,
      parameter logic [31:0] ROUTE_MASK = 32'h0000_0000,
      parameter lm_region_pkg::region_map_t REGIONS = lm_region_pkg::legacy_map(
          FORWARD_BASE, FORWARD_MASK, EX_DIRECT_EXCLUDE_BASE, EX_DIRECT_EXCLUDE_MASK,
          ROUTE_BASE, ROUTE_MASK, FORWARD_BASE, FORWARD_MASK, 1'b0, 32'b0, 32'b0,
          FORWARD_BASE, FORWARD_MASK),
      parameter bit REGISTERED_STORE_READY = 0,
      // Interface compatibility. This area-oriented LSU uses binary rd.
      parameter bit PREDECODE_WB_QUERY = 0,
      // The single-entry LSU supports CM-aligned loads on a one-cycle bus.
      parameter bit LOCAL_RAM_1CYCLE = 0)
    (
     input logic         ex_lsinstvld,
     input logic         ex_ldissuevld,
     input logic [31:0]  ex_lsaddr,
     input logic         ex_ldinst,
     input logic [4:0]   ex_lddst,
     input logic         ex_stinst,
     input logic [31:0]  ex_stdata,
     input logic [2:0]   ex_funct3,
     input logic         cm_store_commit,
     input logic         cm_flushpipe,

     output logic [31:0] mem_addr,
     output lm_region_pkg::request_attr_t mm_region,
     output logic [3:0]  mem_strb,
     output logic [31:0] mem_wdata,
     output logic        mem_write,
     output logic        mem_dreq,
     input  logic        mem_dready,

     input  logic [31:0] mem_rdata,
     input  logic        mem_drvalid,

     output logic        mm_lsinstvld,
     output logic        mm_stinstvld,
     output logic        mm_lddone,
     output logic [4:0]  mm_lddst,
     output logic [31:0] mm_lddata,
     output logic        mm_st_resp_pending,
     output logic        nn_stores_pending,
     output logic        nn_loads_pending,
     output logic        ex_lsready,
     output logic [31:0] mm_ldbusy,
     input  logic [4:0]  wb_query_rd,
     input  logic [3:0]  wb_query_rd_lo,
     input  logic [7:0]  wb_query_rd_hi,
     output logic        wb_query_load_busy,

     output logic        ex_lsma,
     output logic        ex_lsma_store,

     input logic         clk,
     input logic         rst
     );

    logic        mm_ldinst;
    logic        mm_stinst;
    logic [2:0]  mm_funct3;
    logic [31:0] mm_lsaddr;
    logic [31:0] mm_saldata;

    // Interface-compatibility inputs not used by this area LSU:
    //   ex_ldissuevld   — load early-issue path not implemented.
    //   cm_store_commit — stores not held until commit in this implementation.
    //   EX_DIRECT_EXCLUDE_* — no EX-stage direct-load issue path.
    // Tie them off to suppress lint warnings.
    logic _unused_area_lsu;
    assign _unused_area_lsu = &{1'b0, LOCAL_RAM_1CYCLE, ex_ldissuevld, cm_store_commit,
                                FORWARD_BASE[0], FORWARD_MASK[0],
                                EX_DIRECT_EXCLUDE_BASE[0],
                                EX_DIRECT_EXCLUDE_MASK[0]};

    logic ex_mis_halfword;
    logic ex_mis_word;
    assign ex_mis_halfword = (ex_funct3[1:0] == 2'b01) & ex_lsaddr[0];
    assign ex_mis_word     = (ex_funct3[1:0] == 2'b10) & (ex_lsaddr[1:0] != 2'b0);

    logic ex_lsma_load_det;
    logic ex_lsma_store_det;
    assign ex_lsma_load_det  = ex_ldinst & ex_lsinstvld & (ex_mis_halfword | ex_mis_word);
    assign ex_lsma_store_det = ex_stinst & ex_lsinstvld & (ex_mis_halfword | ex_mis_word);
    assign ex_lsma           = ex_lsma_load_det | ex_lsma_store_det;
    assign ex_lsma_store     = ex_lsma_store_det;

    // mm_flush: cancel a pending (not-yet-sent) LD/ST on a pipeline flush.
    // Once a request is on the bus (mm_reqsent=1) it cannot be withdrawn;
    // the response must be awaited and discarded silently.
    logic mm_flush;

    always_ff @(posedge clk) begin
        if (rst)
            mm_st_resp_pending <= 1'b0;
        else if (mm_stinst & mm_stinstvld & mem_dreq & mem_dready)
            mm_st_resp_pending <= 1'b1;
        else if (mem_drvalid & mm_st_resp_pending)
            mm_st_resp_pending <= 1'b0;
    end

    logic mm_drvalid_eff;
    assign mm_drvalid_eff = mem_drvalid & ~mm_st_resp_pending;

    always_ff @(posedge clk) begin
        if (rst | mm_flush)                            mm_lsinstvld <= 1'b0;
        else if (ex_ldinst & ex_lsinstvld & ~ex_lsma) mm_lsinstvld <= 1'b1;
        else if (mm_drvalid_eff)                       mm_lsinstvld <= 1'b0;
    end

    always_ff @(posedge clk) begin
        if (rst | mm_flush)                            mm_stinstvld <= 1'b0;
        else if (ex_stinst & ex_lsinstvld & ~ex_lsma) mm_stinstvld <= 1'b1;
        else if (mem_drvalid & mm_st_resp_pending)     mm_stinstvld <= 1'b0;
    end

    lmdffe #(.WIDTH(1))  reg_mm_ldinst  (.dout(mm_ldinst),  .din(ex_ldinst),  .en(ex_lsinstvld), .clk(clk));
    lmdffe #(.WIDTH(1))  reg_mm_stinst  (.dout(mm_stinst),  .din(ex_stinst),  .en(ex_lsinstvld), .clk(clk));
    lmdffe #(.WIDTH(3))  reg_mm_funct3  (.dout(mm_funct3),  .din(ex_funct3),  .en(ex_lsinstvld), .clk(clk));
    lmdffe #(.WIDTH(32)) reg_mm_lsaddr  (.dout(mm_lsaddr),  .din(ex_lsaddr),  .en(ex_lsinstvld), .clk(clk));
    lmdffe #(.WIDTH(5))  reg_mm_lddst   (.dout(mm_lddst),   .din(ex_lddst),   .en(ex_lsinstvld), .clk(clk));

    logic [31:0] ex_saldata;
    assign ex_saldata = ex_stdata << (8 * ex_lsaddr[1:0]);
    lmdffe #(.WIDTH(32)) reg_mm_saldata (.dout(mm_saldata), .din(ex_saldata), .en(ex_lsinstvld), .clk(clk));

    assign mm_lddone = mm_ldinst & mm_lsinstvld & mm_drvalid_eff;
    assign nn_loads_pending = mm_lsinstvld;

    logic mm_reqsent;
    always_ff @(posedge clk) begin
        if (rst)
            mm_reqsent <= 1'b0;
        else if (ex_lsinstvld & ~ex_lsma)
            mm_reqsent <= 1'b0;
        else if (mem_dreq & mem_dready)
            mm_reqsent <= 1'b1;
        else if (mem_drvalid)
            mm_reqsent <= 1'b0;
    end

    // mm_flush: safe to cancel only before the bus request is sent.
    assign mm_flush = cm_flushpipe & ~mm_reqsent;

    assign mem_dreq  = ((mm_ldinst & mm_lsinstvld) | (mm_stinst & mm_stinstvld)) & ~mm_reqsent & ~mm_flush & ~rst;
    assign mem_write = mm_stinst;
    assign mem_addr  = mm_lsaddr;
    // This area-oriented LSU already issues from a registered address.
    initial begin
        if ((ROUTE_BASE & ~ROUTE_MASK) != 0)
            $fatal(1, "lsu_area: non-canonical route base");
        if (!lm_region_pkg::valid_map(REGIONS))
            $fatal(1, "lsu_area: noncanonical or invalid region configuration");
    end
    // Capture attributes with the single-entry issue register's address.
    always_ff @(posedge clk) begin
        if (ex_lsinstvld) mm_region <= lm_region_pkg::decode(ex_lsaddr, REGIONS);
    end
    assign mem_wdata = mm_saldata;

    logic [31:0] mm_rdata_shifted;
    assign mm_rdata_shifted = mem_rdata >> (8 * mm_lsaddr[1:0]);

    always_comb begin
        case (mm_funct3)
            3'd0:    mm_lddata = {{24{mm_rdata_shifted[7]}},  mm_rdata_shifted[7:0]};
            3'd1:    mm_lddata = {{16{mm_rdata_shifted[15]}}, mm_rdata_shifted[15:0]};
            3'd2:    mm_lddata = mm_rdata_shifted;
            3'd4:    mm_lddata = {24'b0, mm_rdata_shifted[7:0]};
            3'd5:    mm_lddata = {16'b0, mm_rdata_shifted[15:0]};
            default: mm_lddata = mm_rdata_shifted;
        endcase
    end

    always_comb begin
        case (mm_funct3[1:0])
            2'd0:    mem_strb = 4'b0001 << mm_lsaddr[1:0];
            2'd1:    mem_strb = 4'b0011 << mm_lsaddr[1:0];
            2'd2:    mem_strb = 4'b1111;
            default: mem_strb = 4'b0000;
        endcase
    end

    // LSU is ready once no LD/ST is in-flight, or on the cycle the current
    // transaction's response arrives (loads: mm_drvalid_eff; stores: mem_drvalid
    // & mm_st_resp_pending).  Both cases are captured by ~mem_drvalid being 0.
    assign ex_lsready = ~((mm_lsinstvld | mm_stinstvld) & ~mem_drvalid);

    // Keep FENCE.I ordered behind an accepted store until its response arrives.
    assign nn_stores_pending = mm_stinstvld;

    // Preserve the area implementation's existing mask/response-cycle rules;
    // the parallel FIFO comparison optimization belongs to src/lsu.sv only.
    assign wb_query_load_busy = mm_ldbusy[wb_query_rd];

    always_comb begin
        mm_ldbusy = 32'b0;
        if (mm_lsinstvld & ~mm_lddone)
            mm_ldbusy[mm_lddst] = 1'b1;
    end

endmodule

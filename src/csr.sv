module csr
    #(parameter bit ENABLE_AEXT = 1'b1,
      parameter bit ENABLE_BEXT = 1'b1,
      parameter bit ENABLE_UMODE = 1'b0,
      parameter bit ENABLE_SMODE = 1'b0,
      parameter bit ENABLE_PMP = 1'b0,
      parameter bit ENABLE_SV32 = 1'b0,
      parameter bit ENABLE_ZICBOM = 1'b0,
      // Caller has applied the same owned trap/xRET write priority. Standalone
      // users retain the internal qualifier unless this contract is explicit.
      parameter bit PREQUALIFIED_CSR_WRITE = 1'b0,
      // With this core contract, cm_excp_code carries the synchronous cause;
      // interrupt entry uses this CSR's live IRQ selector. Default users
      // continue to supply the actual cause for either kind of trap.
      parameter bit INTERNAL_IRQ_CAUSE = 1'b0,
      parameter bit EXTERNAL_TIME = 1'b0,
      parameter bit ENABLE_MEXT = 1,
      parameter bit MINIMAL_CSR = 0,
      // P draft 0.61: PADD.H, PMULH.H, PSRLI.H, SATI, PACK and xsat/xcsr.
      parameter bit ENABLE_PEXT_SMALL_DSP = 0)
    (
     // CSR read/write interface
     output logic [31:0] csr_mtvec_out,   // mtvec register value (trap vector)
     output logic [31:0] csr_mepc_out,    // mepc register value (exception PC)
     output logic [31:0] csrrdata,        // CSR read data (EX-stage timing)
     output logic [63:0] csr_minstret_out, // minstret raw value (for WB-stage late read)

     // Interrupt enable outputs (for interrupt gating in LM core)
     output logic        csr_mstatus_mie, // mstatus.MIE
     output logic        csr_mie_msie,
     output logic        csr_mie_mtie,    // mie.MTIE
     output logic        csr_mie_meie,    // mie.MEIE
     output logic        csr_is_user_priv,      // current execution privilege, not MPP
     output logic        csr_data_is_user_priv, // effective data privilege (MPRV)
     output logic        csr_counter_illegal,
     output logic [1:0]  csr_exec_priv,
     output logic [1:0]  csr_data_priv,
     output logic [31:0] csr_stvec_out,
     output logic [31:0] csr_sepc_out,
     output logic [1:0]  csr_trap_target_priv,
     output logic [31:0] csr_trap_vector,
     output logic        csr_irq_pending,
     output logic [3:0]  csr_irq_code,
     output logic        csr_tvm, csr_tsr, csr_tw,
     output logic        csr_sum, csr_mxr,
     output logic [31:0] csr_satp,
     output logic [2:0] csr_menvcfg_cbo, csr_senvcfg_cbo,
     output logic [15:0][7:0] csr_pmp_cfg,
     output logic [15:0][31:0] csr_pmp_addr,

     // Debug CSR outputs
     output logic [31:0] csr_dpc_out,     // dpc register value (debug return PC)
     output logic        csr_dcsr_ebreakm, // dcsr.ebreakm (ebreak enters debug in M-mode)
     output logic        csr_dcsr_ebreaku,
     output logic        csr_dcsr_ebreaks,
     output logic        csr_dcsr_step,   // dcsr.step (single-step mode)

     // Read port (EX-stage timing)
     input logic [11:0]  ex_csraddr,      // CSR address for read (12-bit)
     input logic [31:0]  cm_pmp_old_data, // owned EX read, required when PMP is enabled

     // Write port (CM-stage timing — writes only at commit)
     input logic         cm_saturate,     // retired P instruction reported saturation
     input logic         cm_csinstvld,    // CSR write valid at commit
     input logic [11:0]  cm_csraddr,      // CSR address for write (12-bit)
     input logic [2:0]   cm_funct3,       // funct3: W(01)/S(10)/C(11)
     input logic [31:0]  cm_srcop,        // CSR source operand (rs1 or uimm)

     // Exception interface (from commit stage)
     input logic         cm_excp_vld,     // exception valid
     input logic         cm_excp_int,     // interrupt flag
     input logic [3:0]   cm_excp_code,    // exception cause code
     input logic [31:0]  cm_excp_pc,      // exception PC

     // mret interface (from commit stage)
     input logic         cm_mret,         // mret at CM stage
     input logic         cm_sret,
     input logic         cm_dret,

     // mtval interface (from commit stage)
     input logic [31:0]  cm_mtval,        // exception value (bad addr/instruction)

     // Debug interface (from commit stage)
     input logic         cm_debug_entry,  // debug entry valid (auto-save dpc/dcsr)
     input logic [31:0]  cm_debug_entry_pc, // PC to save to dpc on debug entry
     input logic [2:0]   cm_debug_cause,  // debug entry cause (1=ebreak, 3=haltreq)
     input logic         debug_mode,      // high while the hart is executing Debug Mode code

     // Timer interrupt (from external CLINT)
     input logic         mtime_irq,       // timer interrupt pending
     input logic         mexternal_irq,   // level-sensitive machine external interrupt
     input logic         msoftware_irq,
     input logic         sexternal_irq,
     input logic [63:0]  mtime_value,     // shared platform time when EXTERNAL_TIME
     output logic        mtime_stop,      // single-hart platform timer debug freeze

     input logic         instret,         // instruction retired pulse

     input logic         clk,
     input logic         rst
     );

    // Write data/mask computation from CM-stage signals
    wire cm_csr_w = (cm_funct3[1:0] == 2'b01);
    wire cm_csr_s = (cm_funct3[1:0] == 2'b10);
    wire cm_csr_c = (cm_funct3[1:0] == 2'b11);

    wire [31:0] cm_csr_setclr;
    wire [31:0] cm_csr_upmask;
    assign cm_csr_setclr[31:0] = cm_csr_c ? 32'h0 :  cm_srcop[31:0];
    assign cm_csr_upmask[31:0] = cm_csr_w ? 32'h0 : ~cm_srcop[31:0];


    // A synchronous trap wins over xRET, and either wins over CSR writes.
    // Debug entry can accompany a stepped trap/xRET and saves its next privilege.
    // Keep the legacy write decode unchanged when S-mode is disabled.
    wire cm_csr_write_enable = PREQUALIFIED_CSR_WRITE ? cm_csinstvld :
        cm_csinstvld && (!ENABLE_SMODE || !(cm_excp_vld || cm_mret || cm_sret));

    // P draft 0.61. Both CSR views share one sticky bit in both CSR
    // profiles. A retired saturating instruction and a CSR write cannot
    // share the single commit slot. A non-saturating result has no effect.
    logic csr_xsat;
    if (ENABLE_PEXT_SMALL_DSP) begin : gen_xsat
        wire cm_xsat_write = cm_csr_write_enable &&
            (cm_csraddr == 12'h019 || cm_csraddr == 12'h01f);
        always_ff @(posedge clk) begin
            if (rst)
                csr_xsat <= 1'b0;
            else if (cm_saturate)
                csr_xsat <= 1'b1;
            else if (cm_xsat_write)
                csr_xsat <= (csr_xsat & cm_csr_upmask[0]) |
                            (cm_csr_setclr[0] & ~cm_csr_upmask[0]);
        end
    end else begin : gen_no_xsat
        assign csr_xsat = 1'b0;
    end

    logic [31:0] ex_pmp_rdata;
    generate
        if (ENABLE_PMP) begin : gen_pmp
            lm_pmp_csr bank (
                .clk(clk),
                .rst(rst),
                .ex_csraddr(ex_csraddr),
                .ex_rdata(ex_pmp_rdata),
                .cm_write(cm_csr_write_enable),
                .cm_csraddr(cm_csraddr),
                .cm_setclr(cm_csr_setclr),
                .cm_upmask(cm_csr_upmask),
                .cm_old_data(cm_pmp_old_data),
                .pmp_cfg(csr_pmp_cfg),
                .pmp_addr(csr_pmp_addr)
            );
        end else begin : gen_no_pmp
            assign ex_pmp_rdata = '0;
            assign csr_pmp_cfg = '0;
            assign csr_pmp_addr = '0;
        end
    endgenerate

    // CSR Write enables (CM-stage timing)
    logic                csr_mstatus_wr;
    logic                csr_mie_wr;
    logic                csr_mtvec_wr;
    logic                csr_mscratch_wr;
    logic                csr_mepc_wr;
    logic                csr_mcause_wr;
    logic                csr_mtval_wr;
    logic                csr_mcountinhibit_wr;
    logic                csr_mcycle_wr, csr_mcycleh_wr;
    logic                csr_minstret_wr;
    logic                csr_minstreth_wr;
    logic                csr_dcsr_wr;
    logic                csr_dpc_wr;
    logic                csr_dscratch0_wr;
    logic                csr_dscratch1_wr;

    assign csr_mstatus_wr      = (cm_csraddr[11:0] == 12'h300) & cm_csr_write_enable;
    assign csr_mie_wr          = (cm_csraddr[11:0] == 12'h304) & cm_csr_write_enable;
    assign csr_mtvec_wr        = (cm_csraddr[11:0] == 12'h305) & cm_csr_write_enable;
    assign csr_mscratch_wr     = (cm_csraddr[11:0] == 12'h340) & cm_csr_write_enable;
    assign csr_mepc_wr         = (cm_csraddr[11:0] == 12'h341) & cm_csr_write_enable;
    assign csr_mcause_wr       = (cm_csraddr[11:0] == 12'h342) & cm_csr_write_enable;
    assign csr_mtval_wr        = (cm_csraddr[11:0] == 12'h343) & cm_csr_write_enable;
    assign csr_mcountinhibit_wr = (cm_csraddr[11:0] == 12'h320) & cm_csr_write_enable;
    assign csr_mcycle_wr       = (cm_csraddr[11:0] == 12'hB00) & cm_csr_write_enable;
    assign csr_mcycleh_wr      = (cm_csraddr[11:0] == 12'hB80) & cm_csr_write_enable;
    assign csr_minstret_wr     = (cm_csraddr[11:0] == 12'hB02) & cm_csr_write_enable;
    assign csr_minstreth_wr    = (cm_csraddr[11:0] == 12'hB82) & cm_csr_write_enable;
    assign csr_dcsr_wr         = (cm_csraddr[11:0] == 12'h7B0) & cm_csr_write_enable;
    assign csr_dpc_wr          = (cm_csraddr[11:0] == 12'h7B1) & cm_csr_write_enable;
    assign csr_dscratch0_wr    = (cm_csraddr[11:0] == 12'h7B2) & cm_csr_write_enable;
    assign csr_dscratch1_wr    = (cm_csraddr[11:0] == 12'h7B3) & cm_csr_write_enable;



    // CSR Body

    localparam logic [1:0] PRIV_U = 2'b00;
    localparam logic [1:0] PRIV_S = 2'b01;
    localparam logic [1:0] PRIV_M = 2'b11;

    function automatic logic [1:0] legal_priv(input logic [1:0] requested);
        return (ENABLE_UMODE && requested == PRIV_U) ? PRIV_U :
               (ENABLE_SMODE && requested == PRIV_S) ? PRIV_S : PRIV_M;
    endfunction

    // For M/U, normalize unsupported MPP encodings to U like Spike.
    // Debug return privilege uses its own existing normalization.
    function automatic logic [1:0] legal_mpp(input logic [1:0] requested);
        return (ENABLE_UMODE && !ENABLE_SMODE && requested != PRIV_M) ?
               PRIV_U : legal_priv(requested);
    endfunction

    // Current privilege is independent of the software-writable return privilege.
    logic [1:0] priv_mode;
    logic [1:0] dcsr_prv;
    logic [1:0] csr_mstatus_mpp;
    logic csr_mstatus_mprv;
    logic csr_mstatus_mpie;
    logic csr_mstatus_sie, csr_mstatus_spie, csr_mstatus_spp;
    logic [31:0] csr_medeleg, csr_mideleg, csr_scounteren;
    wire irq_selected_to_s;
    wire [3:0] trap_code = (INTERNAL_IRQ_CAUSE && cm_excp_int) ?
                           csr_irq_code : cm_excp_code;
    wire trap_to_s = ENABLE_SMODE && (priv_mode != PRIV_M) &&
        (cm_excp_int ? (INTERNAL_IRQ_CAUSE ? irq_selected_to_s :
                        csr_mideleg[{1'b0, cm_excp_code}]) :
                       csr_medeleg[{1'b0, cm_excp_code}]);
    assign csr_trap_target_priv = trap_to_s ? PRIV_S : PRIV_M;
    wire [1:0] mpp_write = (csr_mstatus_mpp & cm_csr_upmask[12:11]) |
                           (cm_csr_setclr[12:11] & ~cm_csr_upmask[12:11]);

    always_ff @(posedge clk) begin
        if (rst)                  priv_mode <= PRIV_M;
        else if (cm_debug_entry)  priv_mode <= PRIV_M;
        else if (cm_dret)         priv_mode <= dcsr_prv;
        else if (cm_excp_vld)     priv_mode <= csr_trap_target_priv;
        else if (cm_mret)         priv_mode <= csr_mstatus_mpp;
        else if (ENABLE_SMODE && cm_sret)
            priv_mode <= csr_mstatus_spp ? PRIV_S : PRIV_U;
    end
    assign csr_is_user_priv = (priv_mode == PRIV_U);
    // Debug has mprven=0 and always accesses memory with M privilege.
    assign csr_data_is_user_priv = ~debug_mode &
        (csr_mstatus_mprv ? (csr_mstatus_mpp == PRIV_U) : csr_is_user_priv);
    assign csr_exec_priv = priv_mode;
    assign csr_data_priv = debug_mode ? PRIV_M :
        csr_mstatus_mprv ? csr_mstatus_mpp : priv_mode;

    always_ff @(posedge clk) begin
        if (rst) begin
            csr_mstatus_mie  <= 1'b0;
            csr_mstatus_mpie <= 1'b0;
            csr_mstatus_mpp  <= PRIV_M;
            csr_mstatus_mprv <= 1'b0;
        end else if (cm_excp_vld && !trap_to_s) begin
            // Trap entry: save MIE to MPIE, disable interrupts
            csr_mstatus_mpie <= csr_mstatus_mie;
            csr_mstatus_mie  <= 1'b0;
            csr_mstatus_mpp  <= priv_mode;
        end else if (cm_mret && (!ENABLE_SMODE || !cm_excp_vld)) begin
            // mret: restore MIE from MPIE, set MPIE to 1
            csr_mstatus_mie  <= csr_mstatus_mpie;
            csr_mstatus_mpie <= 1'b1;
            csr_mstatus_mpp  <= ENABLE_UMODE ? PRIV_U : PRIV_M;
            if (ENABLE_SMODE ? (csr_mstatus_mpp != PRIV_M) :
                               (csr_mstatus_mpp == PRIV_U)) csr_mstatus_mprv <= 1'b0;
        end else if (ENABLE_SMODE && cm_sret && !cm_excp_vld) begin
            csr_mstatus_mprv <= 1'b0;
        end else if (csr_mstatus_wr) begin
            csr_mstatus_mpp <= legal_mpp(mpp_write);
            csr_mstatus_mprv <= ENABLE_UMODE &
                ((csr_mstatus_mprv & cm_csr_upmask[17]) |
                 (cm_csr_setclr[17] & ~cm_csr_upmask[17]));
            csr_mstatus_mie  <= (csr_mstatus_mie  & cm_csr_upmask[3]) |
                                (cm_csr_setclr[3]  & ~cm_csr_upmask[3]);
            csr_mstatus_mpie <= (csr_mstatus_mpie & cm_csr_upmask[7]) |
                                (cm_csr_setclr[7] & ~cm_csr_upmask[7]);
        end
    end

    wire [31:0] csr_mstatus =
        {10'b0, csr_tw, 3'b0, csr_mstatus_mprv, 4'b0, csr_mstatus_mpp,
         3'b0, csr_mstatus_mpie, 3'b0, csr_mstatus_mie, 3'b0} |
        (ENABLE_SMODE ? {9'b0, csr_tsr, 1'b0, csr_tvm, csr_mxr,
                        csr_sum, 9'b0, csr_mstatus_spp, 2'b0, csr_mstatus_spie,
                        3'b0, csr_mstatus_sie, 1'b0} : 32'b0);

    // SUM is writable when paging is implemented, including while satp.MODE
    // currently selects Bare. With paging disabled it remains read-only zero.
    always_ff @(posedge clk) begin
        if (rst) begin
            csr_mstatus_sie <= 1'b0;
            csr_mstatus_spie <= 1'b0;
            csr_mstatus_spp <= 1'b0;
            csr_mxr <= 1'b0;
            csr_sum <= 1'b0;
            csr_tvm <= 1'b0;
            csr_tsr <= 1'b0;
        end else if (ENABLE_SMODE) begin
            if (cm_excp_vld && trap_to_s) begin
                csr_mstatus_spie <= csr_mstatus_sie;
                csr_mstatus_sie <= 1'b0;
                csr_mstatus_spp <= (priv_mode == PRIV_S);
            end else if (cm_sret && !cm_excp_vld && !cm_mret) begin
                csr_mstatus_sie <= csr_mstatus_spie;
                csr_mstatus_spie <= 1'b1;
                csr_mstatus_spp <= 1'b0;
            end else if ((csr_mstatus_wr ||
                         (cm_csr_write_enable && cm_csraddr == 12'h100)) &&
                         !cm_excp_vld && !cm_mret) begin
                csr_mstatus_sie <= (csr_mstatus_sie & cm_csr_upmask[1]) |
                                  (cm_csr_setclr[1] & ~cm_csr_upmask[1]);
                csr_mstatus_spie <= (csr_mstatus_spie & cm_csr_upmask[5]) |
                                   (cm_csr_setclr[5] & ~cm_csr_upmask[5]);
                csr_mstatus_spp <= (csr_mstatus_spp & cm_csr_upmask[8]) |
                                  (cm_csr_setclr[8] & ~cm_csr_upmask[8]);
                csr_mxr <= (csr_mxr & cm_csr_upmask[19]) |
                           (cm_csr_setclr[19] & ~cm_csr_upmask[19]);
                csr_sum <= ENABLE_SV32 &&
                           ((csr_sum & cm_csr_upmask[18]) |
                            (cm_csr_setclr[18] & ~cm_csr_upmask[18]));
            end
            if (csr_mstatus_wr && !cm_excp_vld && !cm_mret && !cm_sret) begin
                csr_tvm <= (csr_tvm & cm_csr_upmask[20]) |
                           (cm_csr_setclr[20] & ~cm_csr_upmask[20]);
                csr_tsr <= (csr_tsr & cm_csr_upmask[22]) |
                           (cm_csr_setclr[22] & ~cm_csr_upmask[22]);
            end
        end
    end

    // TW is writable when a less privileged execution mode is present.
    always_ff @(posedge clk) begin
        if (rst)
            csr_tw <= 1'b0;
        else if ((ENABLE_UMODE || ENABLE_SMODE) && csr_mstatus_wr &&
                 !cm_excp_vld && !cm_mret && !(ENABLE_SMODE && cm_sret))
            csr_tw <= (csr_tw & cm_csr_upmask[21]) |
                      (cm_csr_setclr[21] & ~cm_csr_upmask[21]);
    end

    // Sv32/Bare, ASIDLEN=0, full 22-bit root PPN (34-bit physical address).
    // Normalize a Bare write to zero. The core drains translations and TLBs
    // before this commit; the CSR bank owns only architectural storage.
    wire [31:0] nn_satp_write = (csr_satp & cm_csr_upmask) |
                                (cm_csr_setclr & ~cm_csr_upmask);
    always_ff @(posedge clk) begin
        if (rst) csr_satp <= '0;
        else if (ENABLE_SMODE && ENABLE_SV32 && cm_csr_write_enable && cm_csraddr == 12'h180)
            csr_satp <= nn_satp_write[31] ? (nn_satp_write & 32'h803fffff) : 32'b0;
    end

    // [6:4] = CBCFE, CBIE. Reserved CBIE=2 normalizes to 0 (WARL).
    // No FIOM/CBZE/ADUE is advertised; the high half remains RAZ/WI.
    function automatic logic [2:0] cbo_envcfg_warl(input logic [2:0] value);
        return {value[2], value[1:0] == 2'b10 ? 2'b00 : value[1:0]};
    endfunction
    if (ENABLE_ZICBOM) begin : gen_cbo_envcfg
        wire [2:0] nn_menvcfg_write = (csr_menvcfg_cbo & cm_csr_upmask[6:4]) |
                                        (cm_csr_setclr[6:4] & ~cm_csr_upmask[6:4]);
        wire [2:0] nn_senvcfg_write = (csr_senvcfg_cbo & cm_csr_upmask[6:4]) |
                                        (cm_csr_setclr[6:4] & ~cm_csr_upmask[6:4]);
        always_ff @(posedge clk) begin
            if (rst) begin
                csr_menvcfg_cbo <= '0;
                csr_senvcfg_cbo <= '0;
            end else begin
                if (cm_csr_write_enable && cm_csraddr == 12'h30a)
                    csr_menvcfg_cbo <= cbo_envcfg_warl(nn_menvcfg_write);
                if (ENABLE_SMODE && cm_csr_write_enable && cm_csraddr == 12'h10a)
                    csr_senvcfg_cbo <= cbo_envcfg_warl(nn_senvcfg_write);
            end
        end
    end else begin : gen_no_cbo_envcfg
        assign csr_menvcfg_cbo = '0;
        assign csr_senvcfg_cbo = '0;
    end

    csreg #(32'h0000b3ff, 32'b0) csreg_medeleg
        (.dout(csr_medeleg), .en(ENABLE_SMODE && cm_csr_write_enable && cm_csraddr == 12'h302),
         .din(cm_csr_setclr), .mask(cm_csr_upmask), .rst(rst), .clk(clk));
    csreg #(32'h00000222, 32'b0) csreg_mideleg
        (.dout(csr_mideleg), .en(ENABLE_SMODE && cm_csr_write_enable && cm_csraddr == 12'h303),
         .din(cm_csr_setclr), .mask(cm_csr_upmask), .rst(rst), .clk(clk));
    csreg #(32'h00000007, 32'b0) csreg_scounteren
        (.dout(csr_scounteren), .en(ENABLE_SMODE && cm_csr_write_enable && cm_csraddr == 12'h106),
         .din(cm_csr_setclr), .mask(cm_csr_upmask), .rst(rst), .clk(clk));

    logic [31:0] csr_mcounteren;
    csreg #(32'h00000007, 32'h00000000) csreg_mcounteren
        (.dout(csr_mcounteren),
         .en(ENABLE_UMODE & cm_csr_write_enable & (cm_csraddr == 12'h306)),
         .din(cm_csr_setclr), .mask(cm_csr_upmask), .rst(rst), .clk(clk));
    wire [31:0] counter_permissions = csr_mcounteren &
        ((ENABLE_SMODE && csr_is_user_priv) ? csr_scounteren : 32'hffffffff);
    assign csr_counter_illegal = (csr_is_user_priv ||
        (ENABLE_SMODE && priv_mode == PRIV_S)) & ~debug_mode &
        (((ex_csraddr == 12'hC00 || ex_csraddr == 12'hC80) & ~counter_permissions[0]) |
         ((ex_csraddr == 12'hC01 || ex_csraddr == 12'hC81) & ~counter_permissions[1]) |
         ((ex_csraddr == 12'hC02 || ex_csraddr == 12'hC82) & ~counter_permissions[2]));

    // 0x304: mie — MSIE (bit 3), MTIE (bit 7), MEIE (bit 11)
    logic [31:0] csr_mie;
    wire csr_sie_wr = ENABLE_SMODE && cm_csr_write_enable && cm_csraddr == 12'h104;
    wire [31:0] mie_upmask = csr_sie_wr ?
        (cm_csr_upmask | ~csr_mideleg) : cm_csr_upmask;
    csreg #(ENABLE_SMODE ? 32'h00000aaa : 32'h00000888, 32'h00000000) csreg_mie
        (.dout(csr_mie),         .en(csr_mie_wr | csr_sie_wr),
         .din(cm_csr_setclr),    .mask(mie_upmask), .rst(rst), .clk(clk));

    assign csr_mie_msie = csr_mie[3];
    assign csr_mie_mtie = csr_mie[7];
    assign csr_mie_meie = csr_mie[11];

    // 0x344: mip — machine interrupt levels come from the platform.
    wire csr_mip_wr = (cm_csraddr[11:0] == 12'h344) & cm_csr_write_enable;

    logic csr_mip_ssip, csr_mip_stip, csr_mip_seip_sw;
    always_ff @(posedge clk) begin
        if (rst) begin
            csr_mip_ssip <= 1'b0;
            csr_mip_stip <= 1'b0;
            csr_mip_seip_sw <= 1'b0;
        end else if (ENABLE_SMODE) begin
            if (csr_mip_wr || (cm_csr_write_enable && cm_csraddr == 12'h144 && csr_mideleg[1]))
                csr_mip_ssip <= (csr_mip_ssip & cm_csr_upmask[1]) |
                                (cm_csr_setclr[1] & ~cm_csr_upmask[1]);
            if (csr_mip_wr) begin
                csr_mip_stip <= (csr_mip_stip & cm_csr_upmask[5]) |
                                (cm_csr_setclr[5] & ~cm_csr_upmask[5]);
                // External SEIP is read as an OR, but must never be latched
                // by CSRRS/CSRRC. Only the software bit participates in RMW.
                csr_mip_seip_sw <= (csr_mip_seip_sw & cm_csr_upmask[9]) |
                                   (cm_csr_setclr[9] & ~cm_csr_upmask[9]);
            end
        end
    end
    wire [31:0] csr_mip = ENABLE_SMODE ?
        {20'b0, mexternal_irq, 1'b0, (csr_mip_seip_sw | sexternal_irq), 1'b0,
         mtime_irq, 1'b0, csr_mip_stip, 1'b0, msoftware_irq, 1'b0, csr_mip_ssip, 1'b0} :
        {20'b0, mexternal_irq, 3'b0, mtime_irq, 3'b0, msoftware_irq, 3'b0};

    // First select the destination privilege, then that privilege's fixed
    // priority order. Delegated interrupts remain masked while executing M.
    wire [31:0] irq_enabled = csr_mie & csr_mip;
    wire [31:0] irq_machine = irq_enabled & ~csr_mideleg &
        {32{!debug_mode && (priv_mode != PRIV_M || csr_mstatus_mie)}};
    wire [31:0] irq_supervisor = irq_enabled & csr_mideleg &
        {32{ENABLE_SMODE && !debug_mode &&
            (priv_mode == PRIV_U || (priv_mode == PRIV_S && csr_mstatus_sie))}};
    // Destination privilege is independent of the within-privilege cause
    // priority encoder. Resolve it alongside that encoder, before the core's
    // acceptance/cause mux, to avoid selecting mideleg again on the late cause.
    assign irq_selected_to_s = !(|irq_machine) && (|irq_supervisor);
`ifndef SYNTHESIS
    selected_irq_has_owner: assert property (@(posedge clk) disable iff (rst)
        INTERNAL_IRQ_CAUSE && cm_excp_int |->
            csr_irq_pending &&
            irq_selected_to_s == csr_mideleg[{1'b0, csr_irq_code}]);
`endif
    wire [3:0] nn_machine_irq_code, nn_supervisor_irq_code;
    wire nn_machine_irq_pending = |irq_machine;
    wire nn_supervisor_irq_pending = !(|irq_machine) && (|irq_supervisor);
    if (ENABLE_SV32) begin : gen_qualified_irq_cause
        // Privilege/debug enable is common to every cause at a destination.
        // Resolve its raw cause in parallel with that late common qualifier.
        wire [31:0] nn_machine_raw = irq_enabled & ~csr_mideleg;
        wire [31:0] nn_supervisor_raw = irq_enabled & csr_mideleg;
        wire [5:0] nn_machine_request = {nn_machine_raw[11], nn_machine_raw[3],
            nn_machine_raw[7], nn_machine_raw[9], nn_machine_raw[1], nn_machine_raw[5]};
        wire [2:0] nn_supervisor_request = {nn_supervisor_raw[9],
            nn_supervisor_raw[1], nn_supervisor_raw[5]};
        (* syn_keep = 1 *) wire [5:0] nn_machine_select;
        (* syn_keep = 1 *) wire [2:0] nn_supervisor_select;
        for (genvar i = 0; i < 6; i++) begin : gen_machine_priority
            assign nn_machine_select[i] = nn_machine_request[i] &&
                !(|(nn_machine_request >> (i + 1)));
        end
        for (genvar i = 0; i < 3; i++) begin : gen_supervisor_priority
            assign nn_supervisor_select[i] = nn_supervisor_request[i] &&
                !(|(nn_supervisor_request >> (i + 1)));
        end
        assign nn_machine_irq_code = {
            nn_machine_select[5] | nn_machine_select[2],
            nn_machine_select[3] | nn_machine_select[0],
            nn_machine_select[5] | nn_machine_select[4] | nn_machine_select[3],
            |nn_machine_request};
        assign nn_supervisor_irq_code = {nn_supervisor_select[2],
            nn_supervisor_select[0], 1'b0, |nn_supervisor_request};
        assign csr_irq_pending = nn_machine_irq_pending || nn_supervisor_irq_pending;
        assign csr_irq_code = ({4{nn_machine_irq_pending}} & nn_machine_irq_code) |
            ({4{nn_supervisor_irq_pending}} & nn_supervisor_irq_code);
    end else begin : gen_priority_irq_cause
        assign nn_machine_irq_code = 4'b0;
        assign nn_supervisor_irq_code = 4'b0;
        always_comb begin
            csr_irq_pending = 1'b1;
            if      (irq_machine[11]) csr_irq_code = 4'd11;
            else if (irq_machine[3])  csr_irq_code = 4'd3;
            else if (irq_machine[7])  csr_irq_code = 4'd7;
            else if (irq_machine[9])  csr_irq_code = 4'd9;
            else if (irq_machine[1])  csr_irq_code = 4'd1;
            else if (irq_machine[5])  csr_irq_code = 4'd5;
            else if (irq_supervisor[9]) csr_irq_code = 4'd9;
            else if (irq_supervisor[1]) csr_irq_code = 4'd1;
            else if (irq_supervisor[5]) csr_irq_code = 4'd5;
            else begin
                csr_irq_pending = 1'b0;
                csr_irq_code = 4'b0;
            end
        end
    end

    // 0x305: mtvec — bit 1 always 0 (WARL: only mode=0/1 supported)
    logic [31:0] csr_mtvec;
    csreg #(32'hfffffffd, 32'h00000000) csreg_mtvec
        (.dout(csr_mtvec),   .en(csr_mtvec_wr),
         .din(cm_csr_setclr), .mask(cm_csr_upmask), .rst(rst), .clk(clk));

    // 0x340: mscratch
    logic [31:0] csr_mscratch;
    csreg #(32'hffffffff, 32'h00000000) csreg_mscratch
        (.dout(csr_mscratch), .en(csr_mscratch_wr),
         .din(cm_csr_setclr), .mask(cm_csr_upmask), .rst(rst), .clk(clk));

    // 0x341: mepc — bits 1:0 always 0 (WARL: IALIGN=32, no C extension, 4-byte aligned only)
    logic [31:0] csr_mepc;
    csreg2 #(32'hfffffffc, 32'h00000000) csreg_mepc
        (.dout(csr_mepc),     .en(csr_mepc_wr),
         .din(cm_csr_setclr), .mask(cm_csr_upmask),
         .din2(cm_excp_pc),   .en2(cm_excp_vld && !trap_to_s),
         .rst(rst), .clk(clk));

    // 0x342: mcause — auto-saved on exception
    logic [31:0] csr_mcause;
    csreg2 #(32'hffffffff, 32'h00000000) csreg_mcause
        (.dout(csr_mcause),   .en(csr_mcause_wr),
         .din(cm_csr_setclr), .mask(cm_csr_upmask),
         .din2({cm_excp_int, 27'b0, trap_code[3:0]}), .en2(cm_excp_vld && !trap_to_s),
         .rst(rst), .clk(clk));

    // 0x343: mtval — auto-saved on exception
    logic [31:0] csr_mtval;
    csreg2 #(32'hffffffff, 32'h00000000) csreg_mtval
        (.dout(csr_mtval),    .en(csr_mtval_wr),
         .din(cm_csr_setclr), .mask(cm_csr_upmask),
         .din2(cm_mtval),     .en2(cm_excp_vld && !trap_to_s),
         .rst(rst), .clk(clk));

    logic [31:0] csr_stvec, csr_sscratch, csr_sepc, csr_scause, csr_stval;
    wire [31:0] stvec_write = (csr_stvec & cm_csr_upmask) |
                             (cm_csr_setclr & ~cm_csr_upmask);
    always_ff @(posedge clk) begin
        if (rst) csr_stvec <= 32'b0;
        else if (ENABLE_SMODE && cm_csr_write_enable && cm_csraddr == 12'h105)
            csr_stvec <= {stvec_write[31:2], 1'b0,
                          stvec_write[0] & ~stvec_write[1]};
    end
    csreg #(32'hffffffff, 32'b0) csreg_sscratch
        (.dout(csr_sscratch), .en(ENABLE_SMODE && cm_csr_write_enable && cm_csraddr == 12'h140),
         .din(cm_csr_setclr), .mask(cm_csr_upmask), .rst(rst), .clk(clk));
    csreg2 #(32'hfffffffc, 32'b0) csreg_sepc
        (.dout(csr_sepc), .en(ENABLE_SMODE && cm_csr_write_enable && cm_csraddr == 12'h141),
         .din(cm_csr_setclr), .mask(cm_csr_upmask),
         .din2(cm_excp_pc), .en2(cm_excp_vld && trap_to_s), .rst(rst), .clk(clk));
    csreg2 #(32'hffffffff, 32'b0) csreg_scause
        (.dout(csr_scause), .en(ENABLE_SMODE && cm_csr_write_enable && cm_csraddr == 12'h142),
         .din(cm_csr_setclr), .mask(cm_csr_upmask),
         .din2({cm_excp_int, 27'b0, trap_code}), .en2(cm_excp_vld && trap_to_s),
         .rst(rst), .clk(clk));
    csreg2 #(32'hffffffff, 32'b0) csreg_stval
        (.dout(csr_stval), .en(ENABLE_SMODE && cm_csr_write_enable && cm_csraddr == 12'h143),
         .din(cm_csr_setclr), .mask(cm_csr_upmask),
         .din2(cm_mtval), .en2(cm_excp_vld && trap_to_s), .rst(rst), .clk(clk));
    assign csr_stvec_out = csr_stvec;
    assign csr_sepc_out = csr_sepc;
    wire [31:0] trap_tvec = trap_to_s ? csr_stvec : csr_mtvec;
    generate
        if (ENABLE_SMODE) begin : gen_smode_trap_vector
            // The cause adds at most 15 words. Compute each mode's vector
            // independently so cause arithmetic and delegation run in parallel.
            // The late delegation decision selects only the completed vector.
            (* syn_keep = 1 *) wire [25:0] mtvec_high_next = csr_mtvec[31:6] + 26'd1;
            (* syn_keep = 1 *) wire [25:0] stvec_high_next = csr_stvec[31:6] + 26'd1;
            // Only interrupts use the vector offset. Resolve their cause
            // before the core's late acceptance decision; synchronous traps
            // select BASE regardless of this unused offset. Keep the legacy
            // profile's mapped logic unchanged.
            wire [3:0] vector_code = (ENABLE_SV32 && INTERNAL_IRQ_CAUSE) ?
                                     csr_irq_code : trap_code;
            // Each destination's offset precedes common IRQ eligibility.
            // If no IRQ is eligible, code zero still produces BASE exactly.
            wire [3:0] machine_vector_code = (ENABLE_SV32 && INTERNAL_IRQ_CAUSE) ?
                nn_machine_irq_code : vector_code;
            wire [3:0] supervisor_vector_code = (ENABLE_SV32 && INTERNAL_IRQ_CAUSE) ?
                nn_supervisor_irq_code : vector_code;
            (* syn_keep = 1 *) wire [4:0] mtvec_low =
                {1'b0, csr_mtvec[5:2]} + {1'b0, machine_vector_code};
            (* syn_keep = 1 *) wire [4:0] stvec_low =
                {1'b0, csr_stvec[5:2]} + {1'b0, supervisor_vector_code};
            wire mtvec_vectored = (ENABLE_SV32 || cm_excp_int) && csr_mtvec[0] &&
                (!(ENABLE_SV32 && INTERNAL_IRQ_CAUSE) || nn_machine_irq_pending);
            wire stvec_vectored = (ENABLE_SV32 || cm_excp_int) && csr_stvec[0] &&
                (!(ENABLE_SV32 && INTERNAL_IRQ_CAUSE) || nn_supervisor_irq_pending);
            wire [31:0] m_trap_vector = {
                (mtvec_vectored && mtvec_low[4]) ? mtvec_high_next : csr_mtvec[31:6],
                mtvec_vectored ? mtvec_low[3:0] : csr_mtvec[5:2], 2'b0};
            wire [31:0] s_trap_vector = {
                (stvec_vectored && stvec_low[4]) ? stvec_high_next : csr_stvec[31:6],
                stvec_vectored ? stvec_low[3:0] : csr_stvec[5:2], 2'b0};
            if (ENABLE_SV32) begin : gen_late_trap_kind
                // Admission/drain decides interrupt acceptance late. Prepare
                // both complete targets before that decision; synchronous
                // exceptions always select BASE, even in vectored mode.
                wire nn_irq_to_s = (priv_mode != PRIV_M) &&
                    (INTERNAL_IRQ_CAUSE ? irq_selected_to_s :
                     csr_mideleg[{1'b0, cm_excp_code}]);
                wire nn_exception_to_s = (priv_mode != PRIV_M) &&
                    csr_medeleg[{1'b0, cm_excp_code}];
                (* syn_keep = 1 *) wire [31:0] nn_irq_vector =
                    nn_irq_to_s ? s_trap_vector : m_trap_vector;
                (* syn_keep = 1 *) wire [31:0] nn_exception_vector =
                    nn_exception_to_s ? {csr_stvec[31:2], 2'b0} : {csr_mtvec[31:2], 2'b0};
                assign csr_trap_vector = cm_excp_int ? nn_irq_vector : nn_exception_vector;
            end else begin : gen_legacy_trap_kind
                assign csr_trap_vector = trap_to_s ? s_trap_vector : m_trap_vector;
            end
        end else begin : gen_legacy_trap_vector
            assign csr_trap_vector = {trap_tvec[31:2], 2'b0} +
                ((cm_excp_int && trap_tvec[0]) ? {26'b0, trap_code, 2'b0} : 32'b0);
        end
    endgenerate

    logic [31:0] csr_mcountinhibit;
    logic        dcsr_stopcount;
    logic        dcsr_stoptime;
    logic [63:0] csr_cycle;
    logic [63:0] csr_time;
    logic [63:0] csr_minstret;
    logic [31:0] csr_mhartid;
    logic [2:0]  dcsr_cause;
    logic        dcsr_ebreakm;
    logic        dcsr_ebreaku;
    logic        dcsr_ebreaks;
    logic        dcsr_step;
    logic [31:0] csr_dpc;
    logic [31:0] csr_dscratch0;
    logic [31:0] csr_dscratch1;
    logic [31:0] csr_dcsr;

    if (MINIMAL_CSR) begin : gen_minimal_csr
        assign mtime_stop = 1'b0;
        assign csr_dcsr_ebreakm = 1'b0;
        assign csr_dcsr_ebreaku = 1'b0;
        assign csr_dcsr_ebreaks = 1'b0;
        assign csr_dcsr_step = 1'b0;
        assign dcsr_prv = PRIV_M;
        assign {csr_mhartid, csr_dpc, csr_minstret, csr_mcountinhibit,
                csr_dcsr, csr_dscratch0, csr_dscratch1, csr_cycle, csr_time} = '0;
    end else begin : gen_full_csr
        // 0x320: mcountinhibit — CY (bit 0), IR (bit 2); M=0x00000005 masks to bits 0,2
        csreg #(32'h00000005, 32'h00000000) csreg_mcountinhibit
            (.dout(csr_mcountinhibit), .en(csr_mcountinhibit_wr),
             .din(cm_csr_setclr), .mask(cm_csr_upmask), .rst(rst), .clk(clk));

        // Machine counter halves are writable; cycle/cycleh are read-only aliases.
        // A write takes priority over counting and preserves the unwritten half,
        // including during mcountinhibit.CY and debug stopcount.
        always_ff @(posedge clk) begin
            if (rst) begin
                csr_cycle <= 64'b0;
            end else if (csr_mcycleh_wr) begin
                csr_cycle[63:32] <= (csr_cycle[63:32] & cm_csr_upmask) |
                                    (cm_csr_setclr & ~cm_csr_upmask);
            end else if (csr_mcycle_wr) begin
                csr_cycle[31:0] <= (csr_cycle[31:0] & cm_csr_upmask) |
                                   (cm_csr_setclr & ~cm_csr_upmask);
            end else if (!csr_mcountinhibit[0] && !(debug_mode & dcsr_stopcount)) begin
                csr_cycle <= csr_cycle + 1;
            end
        end
        // 0xC01: time
        assign mtime_stop = debug_mode & dcsr_stoptime;
        if (EXTERNAL_TIME) begin : gen_external_time
            assign csr_time = mtime_value;
        end else begin : gen_internal_time
            always_ff @(posedge clk) begin
                if (rst)
                    csr_time <= 64'b0;
                else if (!mtime_stop)
                    csr_time <= csr_time + 1;
            end
        end

        // 0xB02/0xC02: minstret/instret — 64-bit retire counter
        // minstret (0xB02/0xB82) is M-mode R/W; instret/instreth (0xC02/0xC82) are read-only shadows.
        // Write to minstret/minstreth takes priority over the retire auto-increment.
        // mcountinhibit.IR (bit 2) suppresses the auto-increment when set.
        always_ff @(posedge clk) begin
            if (rst) begin
                csr_minstret <= 64'b0;
            end else if (csr_minstreth_wr) begin
                csr_minstret[63:32] <= (csr_minstret[63:32] & cm_csr_upmask) |
                                       (cm_csr_setclr & ~cm_csr_upmask);
            end else if (csr_minstret_wr) begin
                csr_minstret[31:0]  <= (csr_minstret[31:0] & cm_csr_upmask) |
                                       (cm_csr_setclr & ~cm_csr_upmask);
            end else if (!csr_mcountinhibit[2] && !(debug_mode & dcsr_stopcount) && instret) begin
                csr_minstret <= csr_minstret + 64'd1;
            end
        end
        // 0xF14: mhartid
        assign csr_mhartid = 32'b0;

        // ================================================================
        // Debug CSRs
        // ================================================================

        // 0x7B0: dcsr — Debug Control and Status Register
        // Writable fields: ebreakm (bit 15), stopcount (bit 10),
        // stoptime (bit 9), step (bit 2), prv (bits 1:0)
        // Read-only fields: xdebugver (bits 31:28) = 4, cause (bits 8:6)

        always_ff @(posedge clk) begin
            if (rst) begin
                dcsr_cause   <= 3'b0;
                dcsr_ebreakm <= 1'b0;
                dcsr_ebreaku <= 1'b0;
                dcsr_ebreaks <= 1'b0;
                dcsr_prv    <= PRIV_M;
                dcsr_stopcount <= 1'b0;
                dcsr_stoptime  <= 1'b0;
                dcsr_step    <= 1'b0;
            end else if (cm_debug_entry) begin
                dcsr_cause <= cm_debug_cause;  // 1=ebreak, 3=haltreq, 4=step
                // Single-step saves the privilege at the NEXT instruction, including
                // MRET and synchronous traps, even when entry shares their commit.
                dcsr_prv <= cm_excp_vld ? csr_trap_target_priv :
                            cm_mret ? csr_mstatus_mpp :
                            (ENABLE_SMODE && cm_sret) ?
                                (csr_mstatus_spp ? PRIV_S : PRIV_U) : priv_mode;
            end else if (csr_dcsr_wr) begin
                dcsr_prv <= legal_priv((dcsr_prv & cm_csr_upmask[1:0]) |
                                       (cm_csr_setclr[1:0] & ~cm_csr_upmask[1:0]));
                dcsr_ebreaku <= ENABLE_UMODE &
                    ((dcsr_ebreaku & cm_csr_upmask[12]) |
                     (cm_csr_setclr[12] & ~cm_csr_upmask[12]));
                dcsr_ebreaks <= ENABLE_SMODE &
                    ((dcsr_ebreaks & cm_csr_upmask[13]) |
                     (cm_csr_setclr[13] & ~cm_csr_upmask[13]));
                dcsr_ebreakm   <= (dcsr_ebreakm   & cm_csr_upmask[15]) |
                                  (cm_csr_setclr[15] & ~cm_csr_upmask[15]);
                dcsr_stopcount <= (dcsr_stopcount & cm_csr_upmask[10]) |
                                  (cm_csr_setclr[10] & ~cm_csr_upmask[10]);
                dcsr_stoptime  <= (dcsr_stoptime  & cm_csr_upmask[9])  |
                                  (cm_csr_setclr[9]  & ~cm_csr_upmask[9]);
                dcsr_step      <= (dcsr_step      & cm_csr_upmask[2])  |
                                  (cm_csr_setclr[2]  & ~cm_csr_upmask[2]);
            end
        end

        assign csr_dcsr = {4'd4,           // [31:28] xdebugver
                                12'b0,          // [27:16] reserved
                                dcsr_ebreakm,   // [15]    ebreakm
                                1'b0,           // [14]    reserved
                                dcsr_ebreaks,   // [13]    ebreaks
                                dcsr_ebreaku,   // [12]    ebreaku
                                1'b0,           // [11]    reserved (stepie)
                                dcsr_stopcount, // [10]    stopcount
                                dcsr_stoptime,  // [9]     stoptime
                                dcsr_cause,     // [8:6]   cause
                                2'b0,           // [5:4]   reserved / mprven
                                1'b0,           // [3]     nmip
                                dcsr_step,      // [2]     step (single-step mode)
                                dcsr_prv};      // [1:0]   return privilege

        assign csr_dcsr_ebreakm = dcsr_ebreakm;
        assign csr_dcsr_ebreaku = dcsr_ebreaku;
        assign csr_dcsr_ebreaks = dcsr_ebreaks;
        assign csr_dcsr_step    = dcsr_step;

        // 0x7B1: dpc — Debug PC (WARL: IALIGN=32, bits 1:0 always zero)
        if (ENABLE_SV32) begin : gen_late_dpc
            (* syn_keep = 1 *) wire [31:0] nn_local_dpc = csr_dpc_wr ?
                (((csr_dpc & cm_csr_upmask) | (cm_csr_setclr & ~cm_csr_upmask)) &
                 32'hfffffffc) : csr_dpc;
            always_ff @(posedge clk) begin
                if (rst) csr_dpc <= 32'b0;
                else csr_dpc <= cm_debug_entry ? {cm_debug_entry_pc[31:2], 2'b00} : nn_local_dpc;
            end
        end else begin : gen_legacy_dpc
            always_ff @(posedge clk) begin
                if (rst)
                    csr_dpc <= 32'b0;
                else if (cm_debug_entry)
                    csr_dpc <= {cm_debug_entry_pc[31:2], 2'b00};
                else if (csr_dpc_wr)
                    csr_dpc <= ((csr_dpc & cm_csr_upmask) |
                                (cm_csr_setclr & ~cm_csr_upmask)) &
                               32'hfffffffc;
            end
        end

        // 0x7B2: dscratch0 — Debug scratch register 0
        csreg #(32'hffffffff, 32'h00000000) csreg_dscratch0
            (.dout(csr_dscratch0), .en(csr_dscratch0_wr),
             .din(cm_csr_setclr), .mask(cm_csr_upmask), .rst(rst), .clk(clk));

        // 0x7B3: dscratch1 — Debug scratch register 1
        csreg #(32'hffffffff, 32'h00000000) csreg_dscratch1
            (.dout(csr_dscratch1), .en(csr_dscratch1_wr),
             .din(cm_csr_setclr), .mask(cm_csr_upmask), .rst(rst), .clk(clk));
    end

    // CSR Read Selector (EX-stage timing)
    always_comb begin
        casez (ex_csraddr[11:0])
            12'h019, 12'h01f: csrrdata = {31'b0, csr_xsat};
            12'h100: csrrdata = ENABLE_SMODE ? (csr_mstatus & 32'h000c0122) : 32'b0;
            12'h104: csrrdata = ENABLE_SMODE ? (csr_mie & csr_mideleg) : 32'b0;
            12'h105: csrrdata = csr_stvec;
            12'h106: csrrdata = csr_scounteren;
            12'h10A: csrrdata = {25'b0, csr_senvcfg_cbo, 4'b0};
            12'h140: csrrdata = csr_sscratch;
            12'h141: csrrdata = csr_sepc;
            12'h142: csrrdata = csr_scause;
            12'h143: csrrdata = csr_stval;
            12'h144: csrrdata = ENABLE_SMODE ? (csr_mip & csr_mideleg) : 32'b0;
            12'h180: csrrdata = csr_satp;
            12'h300: csrrdata = csr_mstatus;
            // misa: RV32I with optional M/A/B/S/U. Zmmul alone leaves M clear.
            // B (bit 1) covers Zba, Zbb and Zbs, excluding Zbc.
            12'h301: csrrdata = 32'h40000100 |
                                (ENABLE_MEXT ? 32'h00001000 : 32'b0) |
                                (ENABLE_AEXT ? 32'h00000001 : 32'b0) |
                                (ENABLE_BEXT ? 32'h00000002 : 32'b0) |
                                (ENABLE_UMODE ? 32'h00100000 : 32'b0) |
                                (ENABLE_SMODE ? 32'h00040000 : 32'b0);
            12'h304: csrrdata = csr_mie;
            12'h302: csrrdata = csr_medeleg;
            12'h303: csrrdata = csr_mideleg;
            12'h305: csrrdata = csr_mtvec[31:0];
            12'h306: csrrdata = csr_mcounteren;
            12'h30A: csrrdata = {25'b0, csr_menvcfg_cbo, 4'b0};
            // Little endian and Svade: upper environment bits are RAZ/WI.
            12'h310, 12'h31A: csrrdata = 32'b0;
            12'h320: csrrdata = csr_mcountinhibit[31:0];
            12'h340: csrrdata = csr_mscratch[31:0];
            12'h341: csrrdata = csr_mepc[31:0];
            12'h342: csrrdata = csr_mcause[31:0];
            12'h343: csrrdata = csr_mtval[31:0];
            12'h344: csrrdata = csr_mip;
            12'h7B0: csrrdata = csr_dcsr;
            12'h7B1: csrrdata = csr_dpc;
            12'h7B2: csrrdata = csr_dscratch0;
            12'h7B3: csrrdata = csr_dscratch1;
            12'hB00,
            12'hC00: csrrdata = csr_cycle[31:0];
            12'hC01: csrrdata = csr_time[31:0];
            12'hB02,
            12'hC02: csrrdata = csr_minstret[31:0];
            12'hB80,
            12'hC80: csrrdata = csr_cycle[63:32];
            12'hC81: csrrdata = csr_time[63:32];
            12'hB82,
            12'hC82: csrrdata = csr_minstret[63:32];
            12'hF11: csrrdata = 32'b0;              // mvendorid
            12'hF12: csrrdata = 32'b0;              // marchid
            12'hF13: csrrdata = 32'b0;              // mimpid
            12'hF14: csrrdata = csr_mhartid[31:0];
            12'hF15: csrrdata = 32'b0;              // mconfigptr: no configuration structure
            default: csrrdata = ex_pmp_rdata;
        endcase // casez (csraddr[11:0])
    end

    // Direct outputs
    assign csr_mtvec_out = csr_mtvec;
    assign csr_mepc_out  = csr_mepc;
    assign csr_minstret_out = csr_minstret;
    assign csr_dpc_out   = csr_dpc;

endmodule // csr

module csreg
    #(
      parameter M = 32'hffffffff,
      parameter I = 32'h00000000
      )
    (
     output logic [31:0] dout,
     input logic [31:0]  din,
     input logic [31:0]  mask,
     input logic         en,
     input logic         rst,
     input logic         clk
     );

    logic [31:0]              data;

    always_ff @(posedge clk) begin
        if (rst) begin
            data <= I;
        end else if(en) begin
            data <= (data &  mask) |
                    (din  & ~mask) ;
        end
    end

    assign dout = (M & data) | (~M & I);

endmodule // csreg

module csreg2
    #(
      parameter M = 32'hffffffff,
      parameter I = 32'h00000000
      )
    (
     output logic [31:0] dout,
     input logic [31:0]  din,
     input logic [31:0]  mask,
     input logic         en,
     input logic [31:0]  din2,  //back door (should be rewritten without this)
     input logic         en2,   //back door (should be rewritten without this)
     input logic         rst,
     input logic         clk
     );

    logic [31:0]              data;

    always_ff @(posedge clk) begin
        if (rst) begin
            data <= I;
        end else if(en) begin
            data <= (data &  mask) |
                    (din  & ~mask) ;
        end else if (en2) begin
            data <= din2;
        end
    end

    assign dout = (M & data) | (~M & I);

endmodule // csreg2

`include "lm_pmp_csr.sv"

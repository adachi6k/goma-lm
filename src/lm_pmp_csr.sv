`ifndef LM_PMP_CSR_SV
`define LM_PMP_CSR_SV

// RV32 PMP, 16 entries, G=0. The caller supplies the shared CSR RMW mask
// and suppresses writes for traps and instructions without write intent.
module lm_pmp_csr (
    input logic clk,
    input logic rst,
    input logic [11:0] ex_csraddr,
    output logic [31:0] ex_rdata,
    input logic cm_write,
    input logic [11:0] cm_csraddr,
    input logic [31:0] cm_setclr,
    input logic [31:0] cm_upmask,
    input logic [31:0] cm_old_data,
    output logic [15:0][7:0] pmp_cfg,
    output logic [15:0][31:0] pmp_addr
);
    function automatic logic [31:0] read_csr(input logic [11:0] address);
        logic [31:0] value;
        value = '0;
        if (address[11:2] == 10'h0e8)
            value = pmp_cfg[address[1:0]*4 +: 4];
        if (address[11:4] == 8'h3b)
            value = pmp_addr[address[3:0]];
        return value;
    endfunction
    assign ex_rdata = read_csr(ex_csraddr);
    // CSR serialization preserves the EX read value through CM. Reuse that
    // owned value instead of adding a second 16-entry read mux. Each register
    // retains its static write enable and checks its lock at the commit edge.
    wire [31:0] cm_rmw_data = (cm_old_data & cm_upmask) |
                              (cm_setclr & ~cm_upmask);

    for (genvar entry = 0; entry < 16; entry++) begin : gen_entry
        wire [7:0] cm_cfg_value = cm_rmw_data[(entry%4)*8 +: 8];
        // Reserved bits are zero. W without R normalizes both to zero.
        wire [7:0] cm_cfg_warl = {cm_cfg_value[7], 2'b00, cm_cfg_value[4:2],
                                  cm_cfg_value[0] ? cm_cfg_value[1:0] : 2'b00};
        wire nn_addr_locked;
        if (entry < 15) begin : gen_next_tor
            assign nn_addr_locked = pmp_cfg[entry][7] |
                (pmp_cfg[entry+1][7] && pmp_cfg[entry+1][4:3] == 2'b01);
        end else begin : gen_last
            assign nn_addr_locked = pmp_cfg[entry][7];
        end
        // Static indices and packed storage keep each selected field together
        // on Gowin. L also locks address and config while A is OFF.
        always_ff @(posedge clk) begin
            if (rst) begin
                pmp_cfg[entry] <= '0;
                pmp_addr[entry] <= '0;
            end else begin
                if (cm_write && cm_csraddr == 12'h3a0 + 12'(entry/4) && !pmp_cfg[entry][7])
                    pmp_cfg[entry] <= cm_cfg_warl;
                if (cm_write && cm_csraddr == 12'h3b0 + 12'(entry) && !nn_addr_locked)
                    pmp_addr[entry] <= cm_rmw_data;
            end
        end
    end
`ifndef SYNTHESIS
    rmw_owner: assert property (@(posedge clk) disable iff (rst)
        cm_write && (cm_csraddr[11:2] == 10'h0e8 || cm_csraddr[11:4] == 8'h3b) |->
            (cm_old_data & cm_upmask) == (read_csr(cm_csraddr) & cm_upmask));
`endif
endmodule
`endif

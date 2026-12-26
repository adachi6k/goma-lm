`ifndef LM_SV32_PKG_SV
`define LM_SV32_PKG_SV

package lm_sv32_pkg;
    typedef enum logic [1:0] {PteFault, PtePointer, PteLeaf} pte_kind_e;
    typedef struct packed {
        pte_kind_e kind;
        logic [33:0] address;
        logic [21:0] ppn;
        logic [7:0] flags;
    } pte_result_t;

    // Supervisor 1.13 Sv32 + Svade. The caller owns the request context.
    // This function neither performs physical protection nor reads memory.
    // PtePointer.address is the next table base; PteLeaf.address is the PA.
    // Physical-width checks occur later, before any narrowing to the bus.
    function automatic pte_result_t evaluate_pte(
        input logic [31:0] va,
        input logic [31:0] pte,
        input logic level,
        input logic [1:0] privilege,
        input logic [2:0] access,
        input logic sum,
        input logic mxr,
        input logic inherited_global
    );
        pte_result_t result;
        logic valid_context, valid_encoding, leaf, privilege_ok, permission_ok;
        result = '0;
        result.ppn = pte[31:10];
        result.flags = pte[7:0];
        result.flags[5] = pte[5] || inherited_global;
        valid_context = (privilege == 2'b00 || privilege == 2'b01) &&
            (access == 3'b001 || access == 3'b010 || access == 3'b011 || access == 3'b100);
        valid_encoding = pte[0] && !(pte[2] && !pte[1]);
        leaf = pte[1] || pte[3];
        privilege_ok = privilege == 2'b00 ? pte[4] :
                       (!pte[4] || (sum && !access[2]));
        permission_ok = (!access[0] || pte[1] || (mxr && pte[3])) &&
                        (!access[1] || pte[2]) && (!access[2] || pte[3]);
        if (valid_context && valid_encoding) begin
            if (!leaf) begin
                // U/A/D are reserved in non-leaf entries; RSW and G are legal.
                if (level && !pte[4] && !pte[6] && !pte[7]) begin
                    result.kind = PtePointer;
                    result.address = {pte[31:10], 12'b0};
                end
            end else if (privilege_ok && permission_ok &&
                         (!level || pte[19:10] == 10'b0) && pte[6] &&
                         (!access[1] || pte[7])) begin
                result.kind = PteLeaf;
                result.address = level ? {pte[31:20], va[21:0]} : {pte[31:10], va[11:0]};
            end
        end
        return result;
    endfunction
endpackage

`endif

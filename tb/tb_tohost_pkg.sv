`ifndef TB_TOHOST_PKG_SV
`define TB_TOHOST_PKG_SV

// Each bus decides when the result store commits and checks any response
// errors. A narrow store can still present the value 1 on the data bus.
package tb_tohost_pkg;
    function automatic bit success(input logic [31:0] data, input logic [3:0] byte_enable);
        return byte_enable === 4'hf && data === 32'd1;
    endfunction
endpackage

`endif

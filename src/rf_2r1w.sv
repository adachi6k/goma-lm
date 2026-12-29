`ifndef LM_RF_2R1W_SV
`define LM_RF_2R1W_SV

// Two asynchronous reads and one synchronous write. LM handles forwarding.
module rf_2r1w (
    output logic [31:0] rdata0, rdata1,
    input  logic [4:0]  ridx0, ridx1,
    input  logic        wen,
    input  logic [4:0]  widx,
    input  logic [31:0] wdata,
    input  logic        clk
);
    // Preserve the post-write value if Gowin folds a read address FF into RAM.
    (* syn_ramstyle = "rw_check" *) logic [31:0] rf [0:31];

    always_ff @(posedge clk) begin
        if (wen && widx != 0) rf[widx] <= wdata;
    end

    assign rdata0 = ridx0 == 0 ? 32'b0 : rf[ridx0];
    assign rdata1 = ridx1 == 0 ? 32'b0 : rf[ridx1];
endmodule

`endif

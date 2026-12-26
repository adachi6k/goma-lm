`ifndef TB_MTIME_WRITE_CHECK_SV
`define TB_MTIME_WRITE_CHECK_SV

module tb_mtime_write_check (
    input logic clk,
    input logic rst,
    input logic accepted,
    input logic error,
    input logic high_word,
    input logic [3:0] strobe,
    input logic [31:0] data,
    input logic [63:0] mtime
);
    // Derive the expected value from the bus handshake, not next_mtime.
    wire [31:0] word_mask = {{8{strobe[3]}}, {8{strobe[2]}},
                             {8{strobe[1]}}, {8{strobe[0]}}};
    wire [63:0] mask = high_word ? {word_mask, 32'b0} : {32'b0, word_mask};
    wire [63:0] write_data = high_word ? {data, 32'b0} : {32'b0, data};
    wire [63:0] expected = error || !(|strobe) ? mtime + 64'd1 :
        (mtime & ~mask) | (write_data & mask);

    write_replaces_tick: assert property (@(posedge clk) disable iff (rst)
        accepted |=> mtime == $past(expected))
        else $fatal(1, "mtime write edge: got %h, expected %h", mtime, $past(expected));
endmodule
`endif

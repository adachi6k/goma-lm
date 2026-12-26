// Non-restoring 32-bit divider

module div
    (
     output logic        run,          // divider is running
     output logic        res_vldPPP,   // result valid in 3 cycles (pre-pre-pre)
     output logic        res_vldPP,    // result valid in 2 cycles (pre-pre)
     output logic        res_vldP,     // result valid in 1 cycle (pre)
     output logic        res_vld,      // result valid this cycle
     output logic [31:0] res_div,      // division quotient
     output logic [31:0] res_rem,      // division remainder
     input logic         op_vld,       // operation start valid
     input logic         op_code,      // 0: unsigned, 1: signed
     input logic [31:0]  op_src,       // dividend (numerator)
     input logic [31:0]  op_tgt,       // divisor (denominator)
     input logic         clk,
     input logic         rst);

    // State
    logic [5:0]          cnt;
    always @(posedge clk) begin
        if (rst) begin
            cnt <= 0;
        end else begin
            if (op_vld) begin
                cnt <= 6'd33;
            end else if (run) begin
                cnt <= cnt - 1;
            end
        end
    end
    assign run       = (cnt != 6'd0);

    // Open a completion window one cycle before the earliest exported
    // indication.  Within the window cnt only takes values 4, 3, 2, and 1,
    // so the exported signals need only a local decode of the low counter bits.
    logic res_vldPPPP;
    logic res_vld_window;
    assign res_vldPPPP = (cnt == 6'd5);

    always_ff @(posedge clk) begin
        if (rst | op_vld) begin
            res_vld_window <= 1'b0;
        end else if (res_vldPPPP) begin
            res_vld_window <= 1'b1;
        end else if (cnt == 6'd1) begin
            res_vld_window <= 1'b0;
        end
    end

    assign res_vldPPP = res_vld_window &  cnt[2];
    assign res_vldPP  = res_vld_window &  cnt[1] &  cnt[0];
    assign res_vldP   = res_vld_window &  cnt[1] & ~cnt[0];
    assign res_vld    = res_vld_window & ~cnt[1] &  cnt[0];

    // Datapath
    logic          res_neg_div;  // quotient sign: XOR of both operand signs
    logic          res_neg_rem;  // remainder sign: dividend sign only

    logic [31:0]   divisor;
    logic [63:0]   dividend;

    logic          sub_sign;
    logic [30:0]   sub_out;

    always_ff @(posedge clk) begin
        if (op_vld) begin
            res_neg_div     <= (op_code  & (op_src[31] ^ op_tgt[31]));
            res_neg_rem     <= (op_code  & op_tgt[31]);
            divisor[31:0]   <= (op_code  & op_src[31]) ? -$signed(op_src[31:0]) : op_src[31:0];
        end
    end

    always_ff @(posedge clk) begin
        if (op_vld) begin
            dividend[63:0] <= {31'b0,
                               ((op_code & op_tgt[31]) ? -$signed(op_tgt[31:0]) : op_tgt[31:0]),
                               1'b0};
        end else begin
            dividend[63:0] <= {(sub_sign ? dividend[62:32] : sub_out[30:0]),
                               dividend[31:0],
                               ~sub_sign};
        end
    end

    // 33-bit unsigned-borrow subtraction: sub_sign = 1 when P < divisor (unsigned).
    // Using a 33-bit operand width avoids the mis-classification of large divisors
    // (D >= 2^31) whose two's-complement subtraction result looks positive in 32 bits.
    logic [32:0] sub33;
    assign sub33           = {1'b0, dividend[63:32]} - {1'b0, divisor[31:0]};
    assign sub_sign        = sub33[32];       // borrow: 1 when P < D (unsigned)
    assign sub_out[30:0]   = sub33[30:0];

    // Division-by-zero: latch original op_tgt and detect D==0.
    logic        divbyzero;
    logic [31:0] op_tgt_saved;
    always_ff @(posedge clk) begin
        if (op_vld) begin
            divbyzero   <= (op_src == 32'b0);
            op_tgt_saved <= op_tgt;
        end
    end

    // Result
    // Quotient: standard sign correction; return all-ones on divide-by-zero.
    // Remainder: algorithm produces 2*R in P, so shift right by 1;
    //            return original dividend on divide-by-zero.
    assign  res_div[31:0] = divbyzero ? 32'hFFFFFFFF
                                      : (res_neg_div ? -$signed(dividend[31:0])
                                                     : dividend[31:0]);
    assign  res_rem[31:0] = divbyzero ? op_tgt_saved
                                      : (res_neg_rem ? -$signed(dividend[63:32] >> 1)
                                                     : dividend[63:32] >> 1);

endmodule // div

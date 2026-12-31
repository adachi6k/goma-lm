module mlu #(parameter bit ENABLE_XDSP = 1'b0)
    (
     input logic         ea_mlinstvld,
     input logic [4:0]   ea_mldst,
     input logic [31:0]  ea_aop,
     input logic [31:0]  ea_bop,
     input logic [2:0]   ea_funct3,
     input logic         ea_dsp_valid,
     input logic [4:0]   ea_dsp_imm,

     output logic        ea_saturate,
     output logic        eb_mldone,
     output logic        eb_mlvld,
     output logic [4:0]  eb_mldst,
     output logic [31:0] eb_mldata,
     output logic        eb_hisel,    // 1 = upper-half (MULH/MULHU/MULHSU); 0 = lower (MUL)

     output logic        ec_mldone,
     output logic [4:0]  ec_mldst,
     output logic [31:0] ec_mldata,

     input logic         cm_flushpipe,
     input logic         clk,
     input logic         rst
     );

    logic [15:0]         ea_aop0;
    logic [15:0]         ea_aop1;
    logic [15:0]         ea_bop0;
    logic [15:0]         ea_bop1;
    logic [31:0]         ea_pp00;
    logic [31:0]         ea_pp01;
    logic [31:0]         ea_pp10;
    logic [31:0]         ea_pp11;
    logic                ea_hisel;
    logic                ea_aop_signed;
    logic                ea_bop_signed;
    logic [32:0]         ea_corr_sum;
    logic [31:0]         eb_pp00;
    logic [31:0]         eb_pp01;
    logic [31:0]         eb_pp10;
    logic [31:0]         eb_pp11;
    logic [32:0]         eb_corr_sum;
    logic [17:0]         eb_low_add;
    logic [17:0]         eb_high_mid;
    logic [31:0]         eb_mullo;
    logic                ec_hisel;
    logic [31:0]         ec_mullo;
    logic [31:0]         ec_pp11;
    logic [17:0]         ec_high_mid;
    logic [1:0]          ec_low_carry;
    logic [32:0]         ec_corr_sum;
    logic [33:0]         ec_high_add;
    logic [33:0]         ec_high_sub;
    logic [31:0]         ec_mulhi;
    logic                ec_mldone_in;

    assign ea_aop0 = ea_aop[15:0];
    assign ea_aop1 = ea_aop[31:16];
    assign ea_bop0 = ea_bop[15:0];
    assign ea_bop1 = ea_bop[31:16];
    assign ea_pp01 = ea_aop0 * ea_bop1;
    assign ea_pp10 = ea_aop1 * ea_bop0;
    // Custom packed operations have MUL's EB forwarding and EC writeback.
    // The raw funct3 is an operation selector, not a high-word request.
    assign ea_hisel = !(ENABLE_XDSP && ea_dsp_valid) && (ea_funct3 != 3'b0);

    if (ENABLE_XDSP) begin : gen_dsp
        logic signed [16:0] ea_x0, ea_x1, ea_y0, ea_y1;
        logic               ea_pmulh, eb_pmulh, eb_dsp;
        logic signed [31:0] ea_limit_hi, ea_limit_lo;
        logic [31:0]        ea_dsp_result, eb_dsp_result;

        // Sign-extend both diagonal products only for packed multiply.
        // Zero extension gives exactly the original unsigned 16x16 products
        // otherwise. Both results fit in 32 bits. Cross products are unchanged.
        assign ea_pmulh = ea_dsp_valid && ea_funct3 == 3'd1;
        assign ea_x0 = {ea_pmulh && ea_aop0[15], ea_aop0};
        assign ea_x1 = {ea_pmulh && ea_aop1[15], ea_aop1};
        assign ea_y0 = {ea_pmulh && ea_bop0[15], ea_bop0};
        assign ea_y1 = {ea_pmulh && ea_bop1[15], ea_bop1};
        assign ea_pp00 = ea_x0 * ea_y0;
        assign ea_pp11 = ea_x1 * ea_y1;

        // Clamp to [-2^n, 2^n-1], including n=0 and n=31. Sticky state is updated at commit.
        assign ea_limit_hi = (32'd1 << ea_dsp_imm) - 32'd1;
        assign ea_limit_lo = ~ea_limit_hi;
        assign ea_saturate = ea_dsp_valid && ea_funct3 == 3'd4 &&
                             ($signed(ea_aop) > ea_limit_hi || $signed(ea_aop) < ea_limit_lo);
        always_comb begin
            case (ea_funct3)
                3'd0: ea_dsp_result = {ea_aop1 + ea_bop1, ea_aop0 + ea_bop0};
                3'd2: ea_dsp_result = {ea_aop1 >> ea_dsp_imm[3:0],
                                       ea_aop0 >> ea_dsp_imm[3:0]};
                3'd3: ea_dsp_result = {ea_bop0, ea_aop0};
                3'd4: ea_dsp_result = $signed(ea_aop) > ea_limit_hi ? ea_limit_hi :
                                      $signed(ea_aop) < ea_limit_lo ? ea_limit_lo : ea_aop;
                default: ea_dsp_result = '0;
            endcase
        end

        // Reuse the registered partial products. Payload and selectors move
        // together, with the existing eb_mlvld/ec_mldone controlling lifetime.
        lmdffe #(.WIDTH(2)) reg_eb_dsp (
            .dout({eb_dsp, eb_pmulh}), .din({ea_dsp_valid, ea_pmulh}),
            .en(ea_mlinstvld), .clk(clk));
        lmdffe #(.WIDTH(32)) reg_eb_dsp_result (
            .dout(eb_dsp_result), .din(ea_dsp_result), .en(ea_mlinstvld), .clk(clk));
        assign eb_mldata = eb_pmulh ? {eb_pp11[31:16], eb_pp00[31:16]} :
                           eb_dsp ? eb_dsp_result : eb_mullo;
    end else begin : gen_scalar
        assign ea_saturate = 0;
        assign ea_pp00 = ea_aop0 * ea_bop0;
        assign ea_pp11 = ea_aop1 * ea_bop1;
        assign eb_mldata = eb_mullo;
    end

    // High-half signed variants are derived from the unsigned partial-product
    // high word: subtract B when A is signed-negative, and subtract A when B is
    // signed-negative.  Keep the two correction terms as one compact sum rather
    // than two full 32-bit pipeline registers.
    assign ea_aop_signed = (ea_funct3[2:0] == 3'd1) | (ea_funct3[2:0] == 3'd2);
    assign ea_bop_signed = (ea_funct3[2:0] == 3'd1);
    assign ea_corr_sum = ({33{ea_bop_signed & ea_bop[31]}} & {1'b0, ea_aop}) +
                         ({33{ea_aop_signed & ea_aop[31]}} & {1'b0, ea_bop});

    lmdff  #(.WIDTH(1))  reg_eb_mlvld     (.dout(eb_mlvld),  .din(ea_mlinstvld & ~rst), .clk(clk));
    lmdffe #(.WIDTH(1))  reg_eb_hisel     (.dout(eb_hisel),  .din(ea_hisel),  .en(ea_mlinstvld), .clk(clk));
    lmdffe #(.WIDTH(32)) reg_eb_pp00      (.dout(eb_pp00),   .din(ea_pp00),   .en(ea_mlinstvld), .clk(clk));
    lmdffe #(.WIDTH(32)) reg_eb_pp01      (.dout(eb_pp01),   .din(ea_pp01),   .en(ea_mlinstvld), .clk(clk));
    lmdffe #(.WIDTH(32)) reg_eb_pp10      (.dout(eb_pp10),   .din(ea_pp10),   .en(ea_mlinstvld), .clk(clk));
    lmdffe #(.WIDTH(32)) reg_eb_pp11      (.dout(eb_pp11),   .din(ea_pp11),   .en(ea_mlinstvld), .clk(clk));
    lmdffe #(.WIDTH(33)) reg_eb_corr_sum  (.dout(eb_corr_sum), .din(ea_corr_sum), .en(ea_mlinstvld), .clk(clk));
    lmdffe #(.WIDTH(5))  reg_eb_mldst     (.dout(eb_mldst),  .din(ea_mldst),  .en(ea_mlinstvld), .clk(clk));

    assign eb_low_add = {2'b0, eb_pp00[31:16]} +
                        {2'b0, eb_pp01[15:0]} +
                        {2'b0, eb_pp10[15:0]};
    assign eb_high_mid = {2'b0, eb_pp01[31:16]} +
                         {2'b0, eb_pp10[31:16]};
    assign eb_mullo = {eb_low_add[15:0], eb_pp00[15:0]};

    assign eb_mldone = eb_mlvld & ~eb_hisel;

    assign ec_mldone_in = eb_mlvld & ~cm_flushpipe & ~rst;

    lmdff  #(.WIDTH(1))  reg_ec_mldone    (.dout(ec_mldone),    .din(ec_mldone_in),               .clk(clk));
    lmdffe #(.WIDTH(1))  reg_ec_hisel     (.dout(ec_hisel),     .din(eb_hisel),     .en(eb_mlvld), .clk(clk));
    lmdffe #(.WIDTH(5))  reg_ec_mldst     (.dout(ec_mldst),     .din(eb_mldst),     .en(eb_mlvld), .clk(clk));
    lmdffe #(.WIDTH(32)) reg_ec_mullo     (.dout(ec_mullo),     .din(eb_mldata),     .en(eb_mlvld), .clk(clk));
    lmdffe #(.WIDTH(32)) reg_ec_pp11      (.dout(ec_pp11),      .din(eb_pp11),      .en(eb_mlvld), .clk(clk));
    lmdffe #(.WIDTH(18)) reg_ec_high_mid  (.dout(ec_high_mid),  .din(eb_high_mid),  .en(eb_mlvld), .clk(clk));
    lmdffe #(.WIDTH(2))  reg_ec_low_carry (.dout(ec_low_carry), .din(eb_low_add[17:16]), .en(eb_mlvld), .clk(clk));
    lmdffe #(.WIDTH(33)) reg_ec_corr_sum  (.dout(ec_corr_sum),  .din(eb_corr_sum),  .en(eb_mlvld), .clk(clk));

    assign ec_high_add = {2'b0, ec_pp11} +
                         {16'b0, ec_high_mid} +
                         {32'b0, ec_low_carry};
    assign ec_high_sub = ec_high_add - {1'b0, ec_corr_sum};
    assign ec_mulhi = ec_high_sub[31:0];
    assign ec_mldata = ec_hisel ? ec_mulhi : ec_mullo;

endmodule // mlu

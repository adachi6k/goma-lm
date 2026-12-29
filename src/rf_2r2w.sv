module rf_2r2w
  (
   output [31:0] rdata0,
   output [31:0] rdata1,
   input [4:0]   ridx0,
   input [4:0]   ridx1,
   input     wen0,
   input     bypass0_en,
   input     wen1,
   input [4:0]   widx0,
   input [4:0]   widx1,
   input [31:0]  wdata0,
   input [31:0]  wdata1,
   input     rd0_wb1_match,
   input     rd1_wb1_match,
   input     clk
   );

   // Preserve post-write reads if Gowin infers RAM. Write priority stays below.
   (* syn_ramstyle = "rw_check" *) logic [31:0] rf[31:0];

   always_ff @(posedge clk) begin
      if (wen1 & (widx1 != 5'b0)) rf[widx1] <= wdata1;
      if (wen0 & (widx0 != 5'b0)) rf[widx0] <= wdata0;
   end

   logic [31:0]  rf_rdata0;
   logic [31:0]  rf_rdata1;

   assign rf_rdata0 = rf[ridx0];
   assign rf_rdata1 = rf[ridx1];

   // Match the write port priority above: wen0 wins same-address collisions.
   assign rdata0 = (ridx0 == 5'b0) ? 32'b0 :
                   (bypass0_en & (widx0 == ridx0)) ? wdata0 :
                   rd0_wb1_match ? wdata1 :
                   rf_rdata0;
   assign rdata1 = (ridx1 == 5'b0) ? 32'b0 :
                   (bypass0_en & (widx0 == ridx1)) ? wdata0 :
                   rd1_wb1_match ? wdata1 :
                   rf_rdata1;

endmodule // gpr


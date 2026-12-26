module rvt
    #(parameter bit READ_CLEAR_BYPASS = 1'b1,
      parameter bit USE_OWNER_ENABLE = 1'b1)
    (
     output logic      rdv,
     output logic      rs1v,
     output logic      rs2v,
     input logic [4:0] rd,
     input logic [4:0] rs1,
     input logic [4:0] rs2,
     input logic       rdwen,
     input logic [4:0] wb0,
     input logic       wb0wen,
     input logic [4:0] wb1,
     input logic       wb1wen,
     // wb2: cancel RVT entry for the exception instruction at CM
     //      (used when a misaligned load takes an exception)
     input logic [4:0] wb2,
     input logic       wb2wen,
     // wb3: cancel RVT entry for a load/DIV squashed in EX by a flush
     //      (WB will never fire for this instruction)
     input logic [4:0] wb3,
     input logic       wb3wen,
     input logic       clk,
     input logic       rst
     );

    // x0 cannot own a pending result.
    logic [31:1] rvt;

    // Optional same-cycle read bypass for a matching WB/cancel. Disabling
    // it observes registered ownership until the next edge; owner updates
    // and new-owner priority remain identical in both read modes.
    function automatic logic clear_match(input logic [4:0] idx);
        clear_match = (idx != 5'b0) &
            (((wb0 == idx) & wb0wen) |
             ((wb1 == idx) & wb1wen) |
             ((wb2 == idx) & wb2wen) |
             ((wb3 == idx) & wb3wen));
    endfunction

    // Each writable GPR has one owner FF. Decode releases independently of the
    // late issue signal; a new owner still wins every simultaneous release.
    // This avoids a dynamic multi-write priority mux at each register enable.
    for (genvar index = 1; index < 32; index++) begin : gen_owner
        wire acquire_owner = rdwen && rd == 5'(index);
        wire release_owner = (wb0wen && wb0 == 5'(index)) ||
                             (wb1wen && wb1 == 5'(index)) ||
                             (wb2wen && wb2 == 5'(index)) ||
                             (wb3wen && wb3 == 5'(index));
        if (USE_OWNER_ENABLE) begin : gen_owner_enable
            always_ff @(posedge clk) begin
                if (rst) rvt[index] <= 1'b0;
                else if (acquire_owner || release_owner) rvt[index] <= acquire_owner;
            end
        end else begin : gen_owner_data
            // Decode the destination and retained owner independently of
            // late issue. The final FF input is a four-input Boolean function
            // of reset, issue, destination match and retained ownership.
            (* syn_keep = 1 *) wire destination_match = rd == 5'(index);
            (* syn_keep = 1 *) wire retain_owner = rvt[index] && !release_owner;
            always_ff @(posedge clk) begin
                rvt[index] <= !rst && ((rdwen && destination_match) || retain_owner);
            end
        end
    end

    assign rdv  = (rd  != 5'b0) ? (rvt[rd]  & ~(READ_CLEAR_BYPASS & clear_match(rd)))  : 1'b0;
    assign rs1v = (rs1 != 5'b0) ? (rvt[rs1] & ~(READ_CLEAR_BYPASS & clear_match(rs1))) : 1'b0;
    assign rs2v = (rs2 != 5'b0) ? (rvt[rs2] & ~(READ_CLEAR_BYPASS & clear_match(rs2))) : 1'b0;

`ifndef SYNTHESIS
    // A new owner wins a simultaneous release of the previous owner.
    // x0 is never a read-side dependency.
    // Keep an independent vector scoreboard. A generated local-wire SVA
    // antecedent is incorrectly shared across instances by Verilator 5.050.
    logic [31:0] nn_expected_owners = 0;
    logic nn_owner_check_valid = 0;
    wire [31:0] nn_release_mask = (wb0wen ? (32'b1 << wb0) : 0) |
                              (wb1wen ? (32'b1 << wb1) : 0) |
                              (wb2wen ? (32'b1 << wb2) : 0) |
                              (wb3wen ? (32'b1 << wb3) : 0);
    always @(posedge clk) begin
        if (rst) begin
            nn_expected_owners <= 0;
            nn_owner_check_valid <= 1;
        end else begin
            if (nn_owner_check_valid)
                assert (rvt[31:1] === nn_expected_owners[31:1])
                    else $fatal(1, "RVT ownership capture/release/hold mismatch");
            nn_expected_owners <= (nn_expected_owners & ~nn_release_mask) |
                               (rdwen ? (32'b1 << rd) : 0);
        end
    end
    owner_reuse: cover property (@(posedge clk) disable iff (rst)
        rdwen && rd != 0 && nn_release_mask[rd]);
    zero_rs1: assert property (@(posedge clk) rs1 == 0 |-> !rs1v);
    zero_rs2: assert property (@(posedge clk) rs2 == 0 |-> !rs2v);
`endif
endmodule // rvt

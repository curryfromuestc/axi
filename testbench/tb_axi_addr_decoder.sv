// Standalone self-checking test for axi_addr_decoder (AC-2 boundaries).
`timescale 1ns/1ps
module tb_axi_addr_decoder;
    localparam ADDR_W = 32, N_S = 4;
    reg  [ADDR_W-1:0] addr;
    wire [N_S:0]      sel;
    integer errors = 0;

    axi_addr_decoder #(.ADDR_W(ADDR_W), .N_S(N_S), .SLV_ADDR_BITS(24)) dut (
        .addr(addr), .target_onehot(sel)
    );

    task chk(input [ADDR_W-1:0] a, input [N_S:0] exp);
        begin
            addr = a; #1;
            if (sel !== exp) begin
                $display("[FAIL] addr=%h sel=%b exp=%b", a, sel, exp);
                errors = errors + 1;
            end
        end
    endtask

    initial begin
        // S0..S3 one-hot at indices 0..3, ERR at index 4 (bit N_S)
        chk(32'h0000_0000, 5'b00001); // S0
        chk(32'h00FF_FFFF, 5'b00001); // S0 top boundary
        chk(32'h0100_0000, 5'b00010); // S1 base boundary
        chk(32'h01FF_FFFF, 5'b00010); // S1
        chk(32'h0200_0000, 5'b00100); // S2
        chk(32'h0270_0000, 5'b00100); // S2 mid (negative: must NOT be ERR)
        chk(32'h0300_0000, 5'b01000); // S3
        chk(32'h03FF_FFFF, 5'b01000); // S3 top
        chk(32'h0400_0000, 5'b10000); // ERR (negative: must NOT be a real slave)
        chk(32'hFFFF_FFFF, 5'b10000); // ERR
        chk(32'h1000_0000, 5'b10000); // ERR
        if (errors == 0) $display("DECODER_TEST: PASS");
        else             $display("DECODER_TEST: FAIL (%0d errors)", errors);
        $finish;
    end
endmodule

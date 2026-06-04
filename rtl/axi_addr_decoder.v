// -----------------------------------------------------------------------------
// axi_addr_decoder
//
// Combinational address decode for the interconnect target space.
// Compares the high address tag (addr[ADDR_W-1:SLV_ADDR_BITS]) against each
// slave base tag and produces a one-hot select over N_S+1 targets:
//   bit [i]   (i < N_S) -> real slave i
//   bit [N_S]           -> error target (address not mapped to any slave)
//
// Bases are non-overlapping by construction, so at most one real-slave bit is
// set; a miss reduces to the error bit. No $clog2, no `include, no `define.
// -----------------------------------------------------------------------------
module axi_addr_decoder #(
    parameter ADDR_W        = 32,
    parameter N_S           = 4,
    parameter SLV_ADDR_BITS = 24,
    // Flattened slave base addresses: slave i base occupies [i*ADDR_W +: ADDR_W].
    // Default map: S0=0x0000_0000, S1=0x0100_0000, S2=0x0200_0000, S3=0x0300_0000.
    parameter [N_S*ADDR_W-1:0] SLV_BASE =
        {32'h0300_0000, 32'h0200_0000, 32'h0100_0000, 32'h0000_0000}
) (
    input  wire [ADDR_W-1:0] addr,
    output wire [N_S:0]      target_onehot
);
    localparam TAG_W = ADDR_W - SLV_ADDR_BITS;

    wire [TAG_W-1:0] addr_tag = addr[ADDR_W-1:SLV_ADDR_BITS];
    wire [N_S-1:0]   hit;

    genvar i;
    generate
        for (i = 0; i < N_S; i = i + 1) begin : g_slave_hit
            assign hit[i] =
                (addr_tag == SLV_BASE[(i*ADDR_W)+SLV_ADDR_BITS +: TAG_W]);
        end
    endgenerate

    assign target_onehot[N_S-1:0] = hit;        // real slaves
    assign target_onehot[N_S]     = ~(|hit);    // unmapped -> error target
endmodule

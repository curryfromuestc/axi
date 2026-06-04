// -----------------------------------------------------------------------------
// axi_rr_arbiter
//
// Generic N-way round-robin arbiter with a last-grant pointer.
//
// - grant is a one-hot combinational function of req and the rotating pointer.
// - grant_valid = |req.
// - When the caller asserts `update` (the granted transfer/burst has completed),
//   the pointer advances to just past the granted index, so a continuously
//   requesting source can be bypassed at most N-1 times before it is granted
//   (bounded fairness, no starvation, no fixed priority).
//
// The pointer is held in `base_mask`: bits with index >= pointer are 1.
// Reset state is all-ones (pointer = 0). No $clog2, no `include, no `define.
// -----------------------------------------------------------------------------
module axi_rr_arbiter #(
    parameter N = 4
) (
    input  wire         aclk,
    input  wire         aresetn,
    input  wire [N-1:0] req,
    input  wire         update,
    output wire [N-1:0] grant,
    output wire         grant_valid
);
    localparam [N-1:0] ONE = {{(N-1){1'b0}}, 1'b1};

    reg  [N-1:0] base_mask;                       // bits with index >= pointer

    wire [N-1:0] req_hi   = req & base_mask;       // requests at/above pointer
    wire [N-1:0] grant_hi = req_hi & (~req_hi + ONE);  // lowest at/above pointer
    wire [N-1:0] grant_lo = req    & (~req    + ONE);  // lowest overall (wrap)

    assign grant_valid = |req;
    assign grant       = (|req_hi) ? grant_hi : grant_lo;

    // Bits strictly above the granted index; wrap to all-ones if the top bit won.
    wire [N-1:0] above_grant = ~((grant - ONE) | grant);
    wire [N-1:0] next_mask    = (|above_grant) ? above_grant : {N{1'b1}};

    always @(posedge aclk or negedge aresetn) begin
        if (!aresetn)
            base_mask <= {N{1'b1}};
        else if (update)               // callers assert update only with a valid grant
            base_mask <= next_mask;
    end
endmodule

// -----------------------------------------------------------------------------
// axi_slave_model -- behavioral AXI slave for verification (extended SID_W id).
//
// * Multi-outstanding, in-order, NO read-data interleaving (returns one burst at
//   a time in AR-acceptance order) -> satisfies the downstream slave contract.
// * Write data consumed in AW order (matches interconnect's per-slave W order);
//   byte strobes honored.
// * Optional random stalls on every READY/VALID to exercise back-pressure.
// * Sparse memory; unwritten locations read as 0.
//
// Always returns OKAY (error responses come from the interconnect's err target,
// never from a mapped slave).
// -----------------------------------------------------------------------------
`timescale 1ns/1ps
module axi_slave_model #(
    parameter ADDR_W  = 32,
    parameter DATA_W  = 128,
    parameter SID_W   = 6,
    parameter STRB_W  = DATA_W/8,
    parameter CAP     = 64,      // outstanding capacity
    parameter STALL   = 1        // 1 = inject random stalls
) (
    input  wire               aclk,
    input  wire               aresetn,
    input  wire [SID_W-1:0]   s_arid,
    input  wire [ADDR_W-1:0]  s_araddr,
    input  wire [7:0]         s_arlen,
    input  wire [2:0]         s_arsize,
    input  wire [1:0]         s_arburst,
    input  wire               s_arvalid,
    output reg                s_arready,
    output reg  [SID_W-1:0]   s_rid,
    output reg  [DATA_W-1:0]  s_rdata,
    output reg  [1:0]         s_rresp,
    output reg                s_rlast,
    output reg                s_rvalid,
    input  wire               s_rready,
    input  wire [SID_W-1:0]   s_awid,
    input  wire [ADDR_W-1:0]  s_awaddr,
    input  wire [7:0]         s_awlen,
    input  wire [2:0]         s_awsize,
    input  wire [1:0]         s_awburst,
    input  wire               s_awvalid,
    output reg                s_awready,
    input  wire [DATA_W-1:0]  s_wdata,
    input  wire [STRB_W-1:0]  s_wstrb,
    input  wire               s_wlast,
    input  wire               s_wvalid,
    output reg                s_wready,
    output reg  [SID_W-1:0]   s_bid,
    output reg  [1:0]         s_bresp,
    output reg                s_bvalid,
    input  wire               s_bready
);
    localparam OKAY = 2'b00;

    // sparse memory keyed by 16-byte word index
    logic [DATA_W-1:0] mem [int];

    // -------- read command queue (in-order) --------
    typedef struct packed { logic [SID_W-1:0] id; logic [7:0] len; logic [ADDR_W-1:0] addr; } cmd_t;
    cmd_t rd_q[$];
    cmd_t aw_q[$];

    function automatic int stall_cycles(int lo, int hi);
        if (!STALL) return 0;
        return lo + ($urandom % (hi - lo + 1));
    endfunction

    // ---------------- AR accept ----------------
    initial begin
        s_arready = 1'b0;
        @(posedge aresetn);
        forever begin
            @(posedge aclk);
            if (STALL && ($urandom % 4 == 0)) begin
                s_arready <= 1'b0;
            end else begin
                s_arready <= (rd_q.size() < CAP);
            end
            // capture on accepted handshake
            if (s_arvalid && s_arready) begin
                rd_q.push_back('{s_arid, s_arlen, s_araddr});
            end
        end
    end
    // re-evaluate accept the cycle after a push to honor CAP precisely
    // (handled by sampling s_arready above each clock)

    // ---------------- R response (one whole burst at a time) ----------------
    initial begin
        cmd_t c; integer b; integer ws;
        s_rvalid = 1'b0; s_rlast = 1'b0; s_rid = '0; s_rdata = '0; s_rresp = OKAY;
        @(posedge aresetn);
        forever begin
            if (rd_q.size() == 0) begin @(posedge aclk); end
            else begin
                c = rd_q.pop_front();
                for (b = 0; b <= c.len; b = b + 1) begin
                    ws = stall_cycles(0, 3);
                    repeat (ws) @(posedge aclk);
                    s_rvalid <= 1'b1;
                    s_rid    <= c.id;
                    s_rdata  <= mem.exists((c.addr >> 4) + b) ? mem[(c.addr >> 4) + b] : '0;
                    s_rresp  <= OKAY;
                    s_rlast  <= (b == c.len);
                    @(posedge aclk);
                    while (!s_rready) @(posedge aclk);
                    s_rvalid <= 1'b0; s_rlast <= 1'b0;
                end
            end
        end
    end

    // ---------------- AW accept ----------------
    initial begin
        s_awready = 1'b0;
        @(posedge aresetn);
        forever begin
            @(posedge aclk);
            if (STALL && ($urandom % 4 == 0)) s_awready <= 1'b0;
            else s_awready <= (aw_q.size() < CAP);
            if (s_awvalid && s_awready) begin
                aw_q.push_back('{s_awid, s_awlen, s_awaddr});
            end
        end
    end

    // ---------------- W consume + B response (in AW order) ----------------
    initial begin
        cmd_t c; integer widx; integer i; logic [DATA_W-1:0] cur;
        s_wready = 1'b0; s_bvalid = 1'b0; s_bid = '0; s_bresp = OKAY;
        @(posedge aresetn);
        forever begin
            if (aw_q.size() == 0) begin @(posedge aclk); end
            else begin
                c = aw_q.pop_front();
                widx = 0;
                // consume the W burst for this AW
                forever begin
                    if (STALL && ($urandom % 4 == 0)) begin
                        s_wready <= 1'b0; @(posedge aclk);
                    end else begin
                        s_wready <= 1'b1; @(posedge aclk);
                        if (s_wvalid && s_wready) begin
                            cur = mem.exists((c.addr >> 4) + widx) ? mem[(c.addr >> 4) + widx] : '0;
                            for (i = 0; i < STRB_W; i = i + 1)
                                if (s_wstrb[i]) cur[i*8 +: 8] = s_wdata[i*8 +: 8];
                            mem[(c.addr >> 4) + widx] = cur;
                            widx = widx + 1;
                            if (s_wlast) begin s_wready <= 1'b0; break; end
                        end
                    end
                end
                // B response
                repeat (stall_cycles(0,2)) @(posedge aclk);
                s_bvalid <= 1'b1; s_bid <= c.id; s_bresp <= OKAY;
                @(posedge aclk);
                while (!s_bready) @(posedge aclk);
                s_bvalid <= 1'b0;
            end
        end
    end
endmodule

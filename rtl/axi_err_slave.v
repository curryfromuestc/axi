// -----------------------------------------------------------------------------
// axi_err_slave  -- DECERR responder for unmapped addresses
//
// Presents a standard AXI slave interface (extended id width) and sits behind
// axi_slv_rd / axi_slv_wr at target index N_S. Behaviour:
//   * Read : accept AR, return ARLEN+1 beats with RDATA=0, RRESP=DECERR, RLAST
//            on the final beat, RID echoing the extended id.
//   * Write: accept AW, swallow the whole W burst (WREADY high) up to WLAST,
//            then return a single B with BRESP=DECERR and the extended id.
//   * Bounded AR/AW queues (depth N_M*MAX_OT); full -> back-pressure AxREADY.
//   * Bounded liveness: never stalls except waiting on the master's RREADY/BREADY,
//     so every accepted access completes -- the bus is never hung.
//
// Pure Verilog-2001. AW/W ordering matches axi_slv_wr (AW forwarded before its
// W burst, W bursts in AW order), so the k-th B pairs with the k-th AW.
// -----------------------------------------------------------------------------
module axi_err_slave #(
    parameter ADDR_W = 32,
    parameter DATA_W = 128,
    parameter N_M    = 4,
    parameter MAX_OT = 16,
    parameter IDX_W  = 2,
    parameter MID_W  = 4,
    parameter SID_W  = MID_W + IDX_W,
    parameter STRB_W = DATA_W/8
) (
    input  wire               aclk,
    input  wire               aresetn,

    // AR (driven by axi_slv_rd)
    input  wire [SID_W-1:0]   s_arid,
    input  wire [ADDR_W-1:0]  s_araddr,
    input  wire [7:0]         s_arlen,
    input  wire [2:0]         s_arsize,
    input  wire [1:0]         s_arburst,
    input  wire               s_arvalid,
    output wire               s_arready,

    // R (to axi_slv_rd)
    output wire [SID_W-1:0]   s_rid,
    output wire [DATA_W-1:0]  s_rdata,
    output wire [1:0]         s_rresp,
    output wire               s_rlast,
    output wire               s_rvalid,
    input  wire               s_rready,

    // AW (driven by axi_slv_wr)
    input  wire [SID_W-1:0]   s_awid,
    input  wire [ADDR_W-1:0]  s_awaddr,
    input  wire [7:0]         s_awlen,
    input  wire [2:0]         s_awsize,
    input  wire [1:0]         s_awburst,
    input  wire               s_awvalid,
    output wire               s_awready,

    // W (driven by axi_slv_wr)
    input  wire [DATA_W-1:0]  s_wdata,
    input  wire [STRB_W-1:0]  s_wstrb,
    input  wire               s_wlast,
    input  wire               s_wvalid,
    output wire               s_wready,

    // B (to axi_slv_wr)
    output wire [SID_W-1:0]   s_bid,
    output wire [1:0]         s_bresp,
    output wire               s_bvalid,
    input  wire               s_bready
);
    function integer clogb2;
        input integer value;
        integer i;
        begin
            clogb2 = 0;
            for (i = value-1; i > 0; i = i >> 1) clogb2 = clogb2 + 1;
        end
    endfunction

    localparam DECERR = 2'b11;
    localparam DEPTH  = N_M * MAX_OT;
    localparam PTR_W  = clogb2(DEPTH);
    localparam CNT_W  = clogb2(DEPTH+1);

    // ---------------- AR queue {extID, len} ----------------
    reg  [SID_W-1:0] arq_id  [0:DEPTH-1];
    reg  [7:0]       arq_len [0:DEPTH-1];
    reg  [PTR_W-1:0] arq_head, arq_tail;
    reg  [CNT_W-1:0] arq_cnt;
    reg  [7:0]       r_beat;

    wire arq_full  = (arq_cnt == DEPTH[CNT_W-1:0]);
    wire arq_empty = (arq_cnt == {CNT_W{1'b0}});

    assign s_arready = !arq_full;
    wire ar_fire = s_arvalid && s_arready;

    assign s_rvalid = !arq_empty;
    assign s_rid    = arq_id[arq_head];
    assign s_rdata  = {DATA_W{1'b0}};
    assign s_rresp  = DECERR;
    assign s_rlast  = (r_beat == arq_len[arq_head]);
    wire r_fire      = s_rvalid && s_rready;
    wire r_last_fire = r_fire && s_rlast;

    // ---------------- AW queue {extID} + W swallow + B ----------------
    reg  [SID_W-1:0] awq_id [0:DEPTH-1];
    reg  [PTR_W-1:0] awq_head, awq_tail;
    reg  [CNT_W-1:0] awq_cnt;
    reg  [CNT_W-1:0] wlast_avail;   // completed W bursts awaiting a B

    wire awq_full  = (awq_cnt == DEPTH[CNT_W-1:0]);
    wire awq_empty = (awq_cnt == {CNT_W{1'b0}});

    assign s_awready = !awq_full;
    wire aw_fire = s_awvalid && s_awready;

    assign s_wready = 1'b1;                      // always swallow W (never hang)
    wire w_last_fire = s_wvalid && s_wlast;     // s_wready is constantly 1

    // wlast_avail counts completed W bursts whose AW is still queued (wlast_avail <= awq_cnt),
    // so wlast_avail != 0 already implies the AW queue is non-empty.
    assign s_bvalid = (wlast_avail != {CNT_W{1'b0}});
    assign s_bid    = awq_id[awq_head];
    assign s_bresp  = DECERR;
    wire b_fire = s_bvalid && s_bready;

    // ---------------- sequential ----------------
    always @(posedge aclk or negedge aresetn) begin
        if (!aresetn) begin
            arq_head <= {PTR_W{1'b0}};
            arq_tail <= {PTR_W{1'b0}};
            arq_cnt  <= {CNT_W{1'b0}};
            r_beat   <= 8'd0;
            awq_head <= {PTR_W{1'b0}};
            awq_tail <= {PTR_W{1'b0}};
            awq_cnt  <= {CNT_W{1'b0}};
            wlast_avail <= {CNT_W{1'b0}};
        end else begin
            // AR queue push
            if (ar_fire) begin
                arq_id [arq_tail] <= s_arid;
                arq_len[arq_tail] <= s_arlen;
                arq_tail <= (arq_tail == DEPTH-1) ? {PTR_W{1'b0}} : (arq_tail + 1'b1);
            end
            // R beat / AR queue pop
            if (r_last_fire) begin
                r_beat   <= 8'd0;
                arq_head <= (arq_head == DEPTH-1) ? {PTR_W{1'b0}} : (arq_head + 1'b1);
            end else if (r_fire) begin
                r_beat <= r_beat + 8'd1;
            end
            case ({ar_fire, r_last_fire})
                2'b10:   arq_cnt <= arq_cnt + 1'b1;
                2'b01:   arq_cnt <= arq_cnt - 1'b1;
                default: arq_cnt <= arq_cnt;
            endcase

            // AW queue push
            if (aw_fire) begin
                awq_id[awq_tail] <= s_awid;
                awq_tail <= (awq_tail == DEPTH-1) ? {PTR_W{1'b0}} : (awq_tail + 1'b1);
            end
            // B / AW queue pop
            if (b_fire)
                awq_head <= (awq_head == DEPTH-1) ? {PTR_W{1'b0}} : (awq_head + 1'b1);
            case ({aw_fire, b_fire})
                2'b10:   awq_cnt <= awq_cnt + 1'b1;
                2'b01:   awq_cnt <= awq_cnt - 1'b1;
                default: awq_cnt <= awq_cnt;
            endcase
            // completed W bursts awaiting B
            case ({w_last_fire, b_fire})
                2'b10:   wlast_avail <= wlast_avail + 1'b1;
                2'b01:   wlast_avail <= wlast_avail - 1'b1;
                default: wlast_avail <= wlast_avail;
            endcase
        end
    end

    // consume unused inputs (address/size/burst/strobe/data not needed for DECERR)
    wire _unused_ok = &{1'b0, s_araddr, s_arsize, s_arburst,
                        s_awaddr, s_awsize, s_awburst, s_awlen,
                        s_wdata, s_wstrb};
endmodule

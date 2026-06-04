// -----------------------------------------------------------------------------
// axi_mst_wr  -- per master-port write engine
//
//   * Decode AW address to one of N_S+1 targets.
//   * Single active write-slave lock: while any write is in flight (wr_cnt>0),
//     only AW to the current active slave is accepted; AW to a different slave
//     is held (m_awready low) until wr_cnt returns to 0. This serializes a
//     master's cross-slave writes and is the basis of the deadlock-free proof.
//   * AW acceptance is also gated by command-buffer allocation (wr_cnt<MAX_OT).
//   * W data is routed to the active slave and consumed only when the target's
//     WSRC FIFO selects this master (mw_w_ready) -- i.e. after the AW routing
//     is established downstream.
//   * B return mux: round-robin among targets returning B; retire (wr_cnt--) at
//     the master-facing B handshake, so the next active slave is not selectable
//     until the prior writes' responses are visible to the master (B ordering).
//
// Pure Verilog-2001, synthesizable, single clock, async active-low reset.
// -----------------------------------------------------------------------------
module axi_mst_wr #(
    parameter ADDR_W        = 32,
    parameter DATA_W        = 128,
    parameter MID_W         = 4,
    parameter N_S           = 4,
    parameter MAX_OT        = 16,
    parameter SLV_ADDR_BITS = 24,
    parameter STRB_W        = DATA_W/8,
    parameter [N_S*ADDR_W-1:0] SLV_BASE =
        {32'h0300_0000, 32'h0200_0000, 32'h0100_0000, 32'h0000_0000}
) (
    input  wire                 aclk,
    input  wire                 aresetn,

    // Master-facing AW
    input  wire [MID_W-1:0]     m_awid,
    input  wire [ADDR_W-1:0]    m_awaddr,
    input  wire [7:0]           m_awlen,
    input  wire [2:0]           m_awsize,
    input  wire [1:0]           m_awburst,
    input  wire                 m_awvalid,
    output wire                 m_awready,

    // Master-facing W
    input  wire [DATA_W-1:0]    m_wdata,
    input  wire [STRB_W-1:0]    m_wstrb,
    input  wire                 m_wlast,
    input  wire                 m_wvalid,
    output wire                 m_wready,

    // Master-facing B
    output wire [MID_W-1:0]     m_bid,
    output wire [1:0]           m_bresp,
    output wire                 m_bvalid,
    input  wire                 m_bready,

    // Fabric AW to targets (one-hot to decoded target)
    output wire [N_S:0]         mw_aw_req,
    output wire [MID_W-1:0]     mw_aw_id,
    output wire [ADDR_W-1:0]    mw_aw_addr,
    output wire [7:0]           mw_aw_len,
    output wire [2:0]           mw_aw_size,
    output wire [1:0]           mw_aw_burst,
    input  wire [N_S:0]         mw_aw_gnt,

    // Fabric W to targets (one-hot active target)
    output wire [N_S:0]         mw_w_valid,
    output wire [DATA_W-1:0]    mw_w_data,
    output wire [STRB_W-1:0]    mw_w_strb,
    output wire                 mw_w_last,
    input  wire [N_S:0]         mw_w_ready,

    // Fabric B from targets
    input  wire [N_S:0]             mw_b_valid,
    input  wire [(N_S+1)*MID_W-1:0] mw_b_id,
    input  wire [(N_S+1)*2-1:0]     mw_b_resp,
    output wire [N_S:0]             mw_b_ready
);
    function integer clogb2;
        input integer value;
        integer i;
        begin
            clogb2 = 0;
            for (i = value-1; i > 0; i = i >> 1) clogb2 = clogb2 + 1;
        end
    endfunction

    localparam T     = N_S + 1;
    localparam CNT_W = clogb2(MAX_OT+1);
    localparam TGT_W = clogb2(T);

    // ---------------- AW decode + single-active lock ----------------
    wire [T-1:0] dec_oh;
    axi_addr_decoder #(
        .ADDR_W(ADDR_W), .N_S(N_S), .SLV_ADDR_BITS(SLV_ADDR_BITS), .SLV_BASE(SLV_BASE)
    ) u_dec (
        .addr(m_awaddr), .target_onehot(dec_oh)
    );

    reg  [CNT_W-1:0] wr_cnt;
    reg  [T-1:0]     wr_active_oh;

    wire lock_ok   = (wr_cnt == {CNT_W{1'b0}}) || (wr_active_oh == dec_oh);
    wire cap_ok    = (wr_cnt < MAX_OT[CNT_W-1:0]);
    wire can_alloc = m_awvalid && lock_ok && cap_ok;

    assign mw_aw_req   = can_alloc ? dec_oh : {T{1'b0}};
    assign mw_aw_id    = m_awid;
    assign mw_aw_addr  = m_awaddr;
    assign mw_aw_len   = m_awlen;
    assign mw_aw_size  = m_awsize;
    assign mw_aw_burst = m_awburst;

    wire aw_fire = |(mw_aw_req & mw_aw_gnt);
    assign m_awready = aw_fire;

    // ---------------- W routing to the active slave ----------------
    wire active = (wr_cnt != {CNT_W{1'b0}});
    assign mw_w_valid = active ? (wr_active_oh & {T{m_wvalid}}) : {T{1'b0}};
    assign mw_w_data  = m_wdata;
    assign mw_w_strb  = m_wstrb;
    assign mw_w_last  = m_wlast;
    assign m_wready   = active ? |(wr_active_oh & mw_w_ready) : 1'b0;

    // ---------------- B return mux ----------------
    wire [T-1:0] b_grant;
    wire         b_gv;

    axi_rr_arbiter #(.N(T)) u_barb (
        .aclk(aclk), .aresetn(aresetn),
        .req(mw_b_valid), .update(m_bvalid & m_bready),
        .grant(b_grant), .grant_valid(b_gv)
    );

    integer bi;
    reg [TGT_W-1:0] sel_b;
    always @(*) begin
        sel_b = {TGT_W{1'b0}};
        for (bi = 0; bi < T; bi = bi + 1)
            if (b_grant[bi]) sel_b = bi[TGT_W-1:0];
    end

    assign m_bvalid   = |(b_grant & mw_b_valid);
    assign m_bid      = mw_b_id  [sel_b*MID_W +: MID_W];
    assign m_bresp    = mw_b_resp[sel_b*2     +: 2];
    assign mw_b_ready = b_grant & {T{m_bready}};

    wire b_fire = m_bvalid && m_bready;

    // ---------------- state update ----------------
    always @(posedge aclk or negedge aresetn) begin
        if (!aresetn) begin
            wr_cnt       <= {CNT_W{1'b0}};
            wr_active_oh <= {T{1'b0}};
        end else begin
            case ({aw_fire, b_fire})
                2'b10:   wr_cnt <= wr_cnt + 1'b1;
                2'b01:   wr_cnt <= wr_cnt - 1'b1;
                default: wr_cnt <= wr_cnt;
            endcase
            if (aw_fire)
                wr_active_oh <= dec_oh;
        end
    end
endmodule

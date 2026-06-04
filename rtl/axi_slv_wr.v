// -----------------------------------------------------------------------------
// axi_slv_wr  -- per target-port write arbiter
//
//   * Round-robin arbitrate AW among masters targeting this slave. On accept,
//     forward AW with extended id {master_idx, original_id} and push the source
//     master index into the WSRC (write-source) order FIFO.
//   * W mux: serve W from the WSRC head master as a whole burst (until WLAST),
//     then pop. So the slave sees W in exactly AW-acceptance order, and a W is
//     only consumed once its AW routing is in the FIFO. Head-of-line by design;
//     deadlock-free because each master's in-flight writes all target its single
//     active slave, so the head master's W is always destined here.
//   * WSRC depth N_M*MAX_OT covers the reachable maximum; full -> AW back-pressure
//     (never overflows under legal traffic).
//   * B routing: returning B is routed to the originating master by idx prefix.
//
// Pure Verilog-2001. IDX_W/SID_W explicit params (fixed 4x4 -> 2/6).
// -----------------------------------------------------------------------------
module axi_slv_wr #(
    parameter ADDR_W = 32,
    parameter DATA_W = 128,
    parameter MID_W  = 4,
    parameter N_M    = 4,
    parameter MAX_OT = 16,
    parameter IDX_W  = 2,
    parameter SID_W  = MID_W + IDX_W,
    parameter STRB_W = DATA_W/8
) (
    input  wire                  aclk,
    input  wire                  aresetn,

    // From master write engines (AW)
    input  wire [N_M-1:0]        sw_aw_req,
    input  wire [N_M*MID_W-1:0]  sw_aw_id,
    input  wire [N_M*ADDR_W-1:0] sw_aw_addr,
    input  wire [N_M*8-1:0]      sw_aw_len,
    input  wire [N_M*3-1:0]      sw_aw_size,
    input  wire [N_M*2-1:0]      sw_aw_burst,
    output wire [N_M-1:0]        sw_aw_gnt,

    // To slave (AW, extended id)
    output wire [SID_W-1:0]      s_awid,
    output wire [ADDR_W-1:0]     s_awaddr,
    output wire [7:0]            s_awlen,
    output wire [2:0]            s_awsize,
    output wire [1:0]            s_awburst,
    output wire                  s_awvalid,
    input  wire                  s_awready,

    // From master write engines (W)
    input  wire [N_M-1:0]         sw_w_valid,
    input  wire [N_M*DATA_W-1:0]  sw_w_data,
    input  wire [N_M*STRB_W-1:0]  sw_w_strb,
    input  wire [N_M-1:0]         sw_w_last,
    output wire [N_M-1:0]         sw_w_ready,

    // To slave (W)
    output wire [DATA_W-1:0]     s_wdata,
    output wire [STRB_W-1:0]     s_wstrb,
    output wire                  s_wlast,
    output wire                  s_wvalid,
    input  wire                  s_wready,

    // From slave (B, extended id)
    input  wire [SID_W-1:0]      s_bid,
    input  wire [1:0]            s_bresp,
    input  wire                  s_bvalid,
    output wire                  s_bready,

    // To master write engines (B)
    output wire [N_M-1:0]        sw_b_valid,
    output wire [MID_W-1:0]      sw_b_id,
    output wire [1:0]            sw_b_resp,
    input  wire [N_M-1:0]        sw_b_ready
);
    function integer clogb2;
        input integer value;
        integer i;
        begin
            clogb2 = 0;
            for (i = value-1; i > 0; i = i >> 1) clogb2 = clogb2 + 1;
        end
    endfunction

    localparam DEPTH = N_M * MAX_OT;       // reachable maximum outstanding here
    localparam PTR_W = clogb2(DEPTH);
    localparam CNT_W = clogb2(DEPTH+1);

    // ---------------- AW arbitration ----------------
    wire [N_M-1:0] aw_grant;
    wire           aw_gv;

    // Hold the granted master while the AW is presented but not yet accepted,
    // so s_awid/s_awaddr/... stay stable and the correct source goes to WSRC.
    reg            aw_hold_v;
    reg  [N_M-1:0] aw_hold_oh;
    wire [N_M-1:0] aw_req_eff = aw_hold_v ? aw_hold_oh : sw_aw_req;

    axi_rr_arbiter #(.N(N_M)) u_awarb (
        .aclk(aclk), .aresetn(aresetn),
        .req(aw_req_eff), .update(s_awvalid & s_awready),
        .grant(aw_grant), .grant_valid(aw_gv)
    );

    always @(posedge aclk or negedge aresetn) begin
        if (!aresetn) begin
            aw_hold_v  <= 1'b0;
            aw_hold_oh <= {N_M{1'b0}};
        end else if (s_awvalid && s_awready) begin
            aw_hold_v  <= 1'b0;
        end else if (s_awvalid && !aw_hold_v) begin
            aw_hold_v  <= 1'b1;
            aw_hold_oh <= aw_grant;
        end
    end

    integer gi;
    reg [IDX_W-1:0] gm;
    always @(*) begin
        gm = {IDX_W{1'b0}};
        for (gi = 0; gi < N_M; gi = gi + 1)
            if (aw_grant[gi]) gm = gi[IDX_W-1:0];
    end

    // ---------------- WSRC order FIFO ----------------
    reg  [IDX_W-1:0] wsrc_mem [0:DEPTH-1];
    reg  [PTR_W-1:0] wsrc_head;
    reg  [PTR_W-1:0] wsrc_tail;
    reg  [CNT_W-1:0] wsrc_cnt;

    wire wsrc_full  = (wsrc_cnt == DEPTH[CNT_W-1:0]);
    wire wsrc_empty = (wsrc_cnt == {CNT_W{1'b0}});
    wire [IDX_W-1:0] hm = wsrc_mem[wsrc_head];

    assign s_awvalid = aw_gv && !wsrc_full;
    assign s_awid    = {gm, sw_aw_id[gm*MID_W +: MID_W]};
    assign s_awaddr  = sw_aw_addr [gm*ADDR_W +: ADDR_W];
    assign s_awlen   = sw_aw_len  [gm*8      +: 8];
    assign s_awsize  = sw_aw_size [gm*3      +: 3];
    assign s_awburst = sw_aw_burst[gm*2      +: 2];

    wire aw_fire = s_awvalid && s_awready;
    assign sw_aw_gnt = aw_grant & {N_M{aw_fire}};

    // ---------------- W mux (WSRC-ordered, whole burst) ----------------
    wire [N_M-1:0] hm_oh = ({{(N_M-1){1'b0}}, 1'b1} << hm);

    assign s_wvalid = !wsrc_empty && sw_w_valid[hm];
    assign s_wdata  = sw_w_data[hm*DATA_W +: DATA_W];
    assign s_wstrb  = sw_w_strb[hm*STRB_W +: STRB_W];
    assign s_wlast  = sw_w_last[hm];
    assign sw_w_ready = hm_oh & {N_M{(!wsrc_empty) && s_wready}};

    wire w_fire      = s_wvalid && s_wready;
    wire w_last_fire = w_fire && s_wlast;

    // ---------------- B routing ----------------
    wire [IDX_W-1:0] b_idx   = s_bid[SID_W-1 -: IDX_W];
    wire [N_M-1:0]   b_route = ({{(N_M-1){1'b0}}, 1'b1} << b_idx);

    assign sw_b_valid = b_route & {N_M{s_bvalid}};
    assign sw_b_id    = s_bid[MID_W-1:0];
    assign sw_b_resp  = s_bresp;
    assign s_bready   = s_bvalid & |(b_route & sw_b_ready);

    // ---------------- FIFO state ----------------
    always @(posedge aclk or negedge aresetn) begin
        if (!aresetn) begin
            wsrc_head <= {PTR_W{1'b0}};
            wsrc_tail <= {PTR_W{1'b0}};
            wsrc_cnt  <= {CNT_W{1'b0}};
        end else begin
            if (aw_fire) begin
                wsrc_mem[wsrc_tail] <= gm;
                wsrc_tail <= (wsrc_tail == DEPTH-1) ? {PTR_W{1'b0}} : (wsrc_tail + 1'b1);
            end
            if (w_last_fire)
                wsrc_head <= (wsrc_head == DEPTH-1) ? {PTR_W{1'b0}} : (wsrc_head + 1'b1);
            case ({aw_fire, w_last_fire})
                2'b10:   wsrc_cnt <= wsrc_cnt + 1'b1;
                2'b01:   wsrc_cnt <= wsrc_cnt - 1'b1;
                default: wsrc_cnt <= wsrc_cnt;
            endcase
        end
    end
endmodule

// -----------------------------------------------------------------------------
// axi_interconnect  -- 4x4 AXI full crossbar (simplified AXI4 subset)
//
// Topology fixed at N_M=4 masters x N_S=4 slaves plus one internal error target
// (index N_S). Read and write channels are fully independent. Per master port a
// read engine (axi_mst_rd) and a write engine (axi_mst_wr); per target a read
// arbiter (axi_slv_rd) and a write arbiter (axi_slv_wr); the error target's
// arbiters feed an axi_err_slave that always returns DECERR (the bus is never
// hung). All ports are flattened vectors: port i occupies [i*W +: W]. Master
// ports carry MID_W ids; slave ports carry the extended SID_W id {idx, id}.
//
// Pure Verilog-2001, synthesizable, single aclk, async active-low aresetn.
// No $clog2, no `include, no global `define.
// -----------------------------------------------------------------------------
module axi_interconnect #(
    parameter ADDR_W        = 32,
    parameter DATA_W        = 128,
    parameter MID_W         = 4,
    parameter MAX_OT        = 16,
    parameter SLV_ADDR_BITS = 24,
    parameter [4*ADDR_W-1:0] SLV_BASE =
        {32'h0300_0000, 32'h0200_0000, 32'h0100_0000, 32'h0000_0000}
) (
    input  wire aclk,
    input  wire aresetn,

    // ---------------- Master ports (m_*, MID_W id) ----------------
    input  wire [4*MID_W-1:0]   m_awid,
    input  wire [4*ADDR_W-1:0]  m_awaddr,
    input  wire [4*8-1:0]       m_awlen,
    input  wire [4*3-1:0]       m_awsize,
    input  wire [4*2-1:0]       m_awburst,
    input  wire [4-1:0]         m_awvalid,
    output wire [4-1:0]         m_awready,

    input  wire [4*DATA_W-1:0]  m_wdata,
    input  wire [4*(DATA_W/8)-1:0] m_wstrb,
    input  wire [4-1:0]         m_wlast,
    input  wire [4-1:0]         m_wvalid,
    output wire [4-1:0]         m_wready,

    output wire [4*MID_W-1:0]   m_bid,
    output wire [4*2-1:0]       m_bresp,
    output wire [4-1:0]         m_bvalid,
    input  wire [4-1:0]         m_bready,

    input  wire [4*MID_W-1:0]   m_arid,
    input  wire [4*ADDR_W-1:0]  m_araddr,
    input  wire [4*8-1:0]       m_arlen,
    input  wire [4*3-1:0]       m_arsize,
    input  wire [4*2-1:0]       m_arburst,
    input  wire [4-1:0]         m_arvalid,
    output wire [4-1:0]         m_arready,

    output wire [4*MID_W-1:0]   m_rid,
    output wire [4*DATA_W-1:0]  m_rdata,
    output wire [4*2-1:0]       m_rresp,
    output wire [4-1:0]         m_rlast,
    output wire [4-1:0]         m_rvalid,
    input  wire [4-1:0]         m_rready,

    // ---------------- Slave ports (s_*, SID_W id) ----------------
    output wire [4*6-1:0]       s_awid,
    output wire [4*ADDR_W-1:0]  s_awaddr,
    output wire [4*8-1:0]       s_awlen,
    output wire [4*3-1:0]       s_awsize,
    output wire [4*2-1:0]       s_awburst,
    output wire [4-1:0]         s_awvalid,
    input  wire [4-1:0]         s_awready,

    output wire [4*DATA_W-1:0]  s_wdata,
    output wire [4*(DATA_W/8)-1:0] s_wstrb,
    output wire [4-1:0]         s_wlast,
    output wire [4-1:0]         s_wvalid,
    input  wire [4-1:0]         s_wready,

    input  wire [4*6-1:0]       s_bid,
    input  wire [4*2-1:0]       s_bresp,
    input  wire [4-1:0]         s_bvalid,
    output wire [4-1:0]         s_bready,

    output wire [4*6-1:0]       s_arid,
    output wire [4*ADDR_W-1:0]  s_araddr,
    output wire [4*8-1:0]       s_arlen,
    output wire [4*3-1:0]       s_arsize,
    output wire [4*2-1:0]       s_arburst,
    output wire [4-1:0]         s_arvalid,
    input  wire [4-1:0]         s_arready,

    input  wire [4*6-1:0]       s_rid,
    input  wire [4*DATA_W-1:0]  s_rdata,
    input  wire [4*2-1:0]       s_rresp,
    input  wire [4-1:0]         s_rlast,
    input  wire [4-1:0]         s_rvalid,
    output wire [4-1:0]         s_rready
);
    localparam N_M    = 4;
    localparam N_S    = 4;
    localparam T      = N_S + 1;      // targets incl. error target (index N_S)
    localparam IDX_W  = 2;            // ceil(log2(N_M))
    localparam SID_W  = MID_W + IDX_W;
    localparam STRB_W = DATA_W/8;

    genvar m, t;

    // ============================================================
    // Read fabric nets
    // ============================================================
    // master-engine side
    wire [T-1:0]       mr_ar_req  [0:N_M-1];
    wire [T-1:0]       mr_ar_gnt  [0:N_M-1];
    wire [MID_W-1:0]   mr_ar_id   [0:N_M-1];
    wire [ADDR_W-1:0]  mr_ar_addr [0:N_M-1];
    wire [7:0]         mr_ar_len  [0:N_M-1];
    wire [2:0]         mr_ar_size [0:N_M-1];
    wire [1:0]         mr_ar_burst[0:N_M-1];
    wire [T-1:0]       mr_r_valid [0:N_M-1];
    wire [T-1:0]       mr_r_ready [0:N_M-1];
    // target-arbiter side
    wire [N_M-1:0]     sr_ar_req  [0:T-1];
    wire [N_M-1:0]     sr_ar_gnt  [0:T-1];
    wire [N_M-1:0]     sr_r_valid [0:T-1];
    wire [N_M-1:0]     sr_r_ready [0:T-1];
    wire [MID_W-1:0]   sr_r_id    [0:T-1];
    wire [DATA_W-1:0]  sr_r_data  [0:T-1];
    wire [1:0]         sr_r_resp  [0:T-1];
    wire               sr_r_last  [0:T-1];
    // broadcast buses
    wire [N_M*MID_W-1:0]  all_ar_id;
    wire [N_M*ADDR_W-1:0] all_ar_addr;
    wire [N_M*8-1:0]      all_ar_len;
    wire [N_M*3-1:0]      all_ar_size;
    wire [N_M*2-1:0]      all_ar_burst;
    wire [T*MID_W-1:0]    all_r_id;
    wire [T*DATA_W-1:0]   all_r_data;
    wire [T*2-1:0]        all_r_resp;
    wire [T-1:0]          all_r_last;

    // ============================================================
    // Write fabric nets
    // ============================================================
    wire [T-1:0]       mw_aw_req  [0:N_M-1];
    wire [T-1:0]       mw_aw_gnt  [0:N_M-1];
    wire [MID_W-1:0]   mw_aw_id   [0:N_M-1];
    wire [ADDR_W-1:0]  mw_aw_addr [0:N_M-1];
    wire [7:0]         mw_aw_len  [0:N_M-1];
    wire [2:0]         mw_aw_size [0:N_M-1];
    wire [1:0]         mw_aw_burst[0:N_M-1];
    wire [T-1:0]       mw_w_valid [0:N_M-1];
    wire [T-1:0]       mw_w_ready [0:N_M-1];
    wire [DATA_W-1:0]  mw_w_data  [0:N_M-1];
    wire [STRB_W-1:0]  mw_w_strb  [0:N_M-1];
    wire               mw_w_last  [0:N_M-1];
    wire [T-1:0]       mw_b_valid [0:N_M-1];
    wire [T-1:0]       mw_b_ready [0:N_M-1];

    wire [N_M-1:0]     sw_aw_req  [0:T-1];
    wire [N_M-1:0]     sw_aw_gnt  [0:T-1];
    wire [N_M-1:0]     sw_w_valid [0:T-1];
    wire [N_M-1:0]     sw_w_ready [0:T-1];
    wire [N_M-1:0]     sw_b_valid [0:T-1];
    wire [N_M-1:0]     sw_b_ready [0:T-1];
    wire [MID_W-1:0]   sw_b_id    [0:T-1];
    wire [1:0]         sw_b_resp  [0:T-1];

    wire [N_M*MID_W-1:0]  all_aw_id;
    wire [N_M*ADDR_W-1:0] all_aw_addr;
    wire [N_M*8-1:0]      all_aw_len;
    wire [N_M*3-1:0]      all_aw_size;
    wire [N_M*2-1:0]      all_aw_burst;
    wire [N_M*DATA_W-1:0] all_w_data;
    wire [N_M*STRB_W-1:0] all_w_strb;
    wire [N_M-1:0]        all_w_last;
    wire [T*MID_W-1:0]    all_b_id;
    wire [T*2-1:0]        all_b_resp;

    // ============================================================
    // Slave-facing nets per target (real slave or error target)
    // ============================================================
    wire [SID_W-1:0]  td_arid   [0:T-1];
    wire [ADDR_W-1:0] td_araddr [0:T-1];
    wire [7:0]        td_arlen  [0:T-1];
    wire [2:0]        td_arsize [0:T-1];
    wire [1:0]        td_arburst[0:T-1];
    wire              td_arvalid[0:T-1];
    wire              td_arready[0:T-1];
    wire [SID_W-1:0]  td_rid    [0:T-1];
    wire [DATA_W-1:0] td_rdata  [0:T-1];
    wire [1:0]        td_rresp  [0:T-1];
    wire              td_rlast  [0:T-1];
    wire              td_rvalid [0:T-1];
    wire              td_rready [0:T-1];

    wire [SID_W-1:0]  td_awid   [0:T-1];
    wire [ADDR_W-1:0] td_awaddr [0:T-1];
    wire [7:0]        td_awlen  [0:T-1];
    wire [2:0]        td_awsize [0:T-1];
    wire [1:0]        td_awburst[0:T-1];
    wire              td_awvalid[0:T-1];
    wire              td_awready[0:T-1];
    wire [DATA_W-1:0] td_wdata  [0:T-1];
    wire [STRB_W-1:0] td_wstrb  [0:T-1];
    wire              td_wlast  [0:T-1];
    wire              td_wvalid [0:T-1];
    wire              td_wready [0:T-1];
    wire [SID_W-1:0]  td_bid    [0:T-1];
    wire [1:0]        td_bresp  [0:T-1];
    wire              td_bvalid [0:T-1];
    wire              td_bready [0:T-1];

    // ============================================================
    // Master engines
    // ============================================================
    generate
        for (m = 0; m < N_M; m = m + 1) begin : g_mst
            axi_mst_rd #(
                .ADDR_W(ADDR_W), .DATA_W(DATA_W), .MID_W(MID_W), .N_S(N_S),
                .MAX_OT(MAX_OT), .SLV_ADDR_BITS(SLV_ADDR_BITS), .SLV_BASE(SLV_BASE)
            ) u_mst_rd (
                .aclk(aclk), .aresetn(aresetn),
                .m_arid   (m_arid   [m*MID_W  +: MID_W]),
                .m_araddr (m_araddr [m*ADDR_W +: ADDR_W]),
                .m_arlen  (m_arlen  [m*8      +: 8]),
                .m_arsize (m_arsize [m*3      +: 3]),
                .m_arburst(m_arburst[m*2      +: 2]),
                .m_arvalid(m_arvalid[m]),
                .m_arready(m_arready[m]),
                .m_rid    (m_rid    [m*MID_W  +: MID_W]),
                .m_rdata  (m_rdata  [m*DATA_W +: DATA_W]),
                .m_rresp  (m_rresp  [m*2      +: 2]),
                .m_rlast  (m_rlast  [m]),
                .m_rvalid (m_rvalid [m]),
                .m_rready (m_rready [m]),
                .mr_ar_req  (mr_ar_req  [m]),
                .mr_ar_id   (mr_ar_id   [m]),
                .mr_ar_addr (mr_ar_addr [m]),
                .mr_ar_len  (mr_ar_len  [m]),
                .mr_ar_size (mr_ar_size [m]),
                .mr_ar_burst(mr_ar_burst[m]),
                .mr_ar_gnt  (mr_ar_gnt  [m]),
                .mr_r_valid (mr_r_valid [m]),
                .mr_r_id    (all_r_id),
                .mr_r_data  (all_r_data),
                .mr_r_resp  (all_r_resp),
                .mr_r_last  (all_r_last),
                .mr_r_ready (mr_r_ready [m])
            );

            axi_mst_wr #(
                .ADDR_W(ADDR_W), .DATA_W(DATA_W), .MID_W(MID_W), .N_S(N_S),
                .MAX_OT(MAX_OT), .SLV_ADDR_BITS(SLV_ADDR_BITS), .STRB_W(STRB_W),
                .SLV_BASE(SLV_BASE)
            ) u_mst_wr (
                .aclk(aclk), .aresetn(aresetn),
                .m_awid   (m_awid   [m*MID_W  +: MID_W]),
                .m_awaddr (m_awaddr [m*ADDR_W +: ADDR_W]),
                .m_awlen  (m_awlen  [m*8      +: 8]),
                .m_awsize (m_awsize [m*3      +: 3]),
                .m_awburst(m_awburst[m*2      +: 2]),
                .m_awvalid(m_awvalid[m]),
                .m_awready(m_awready[m]),
                .m_wdata  (m_wdata  [m*DATA_W +: DATA_W]),
                .m_wstrb  (m_wstrb  [m*STRB_W +: STRB_W]),
                .m_wlast  (m_wlast  [m]),
                .m_wvalid (m_wvalid [m]),
                .m_wready (m_wready [m]),
                .m_bid    (m_bid    [m*MID_W  +: MID_W]),
                .m_bresp  (m_bresp  [m*2      +: 2]),
                .m_bvalid (m_bvalid [m]),
                .m_bready (m_bready [m]),
                .mw_aw_req  (mw_aw_req  [m]),
                .mw_aw_id   (mw_aw_id   [m]),
                .mw_aw_addr (mw_aw_addr [m]),
                .mw_aw_len  (mw_aw_len  [m]),
                .mw_aw_size (mw_aw_size [m]),
                .mw_aw_burst(mw_aw_burst[m]),
                .mw_aw_gnt  (mw_aw_gnt  [m]),
                .mw_w_valid (mw_w_valid [m]),
                .mw_w_data  (mw_w_data  [m]),
                .mw_w_strb  (mw_w_strb  [m]),
                .mw_w_last  (mw_w_last  [m]),
                .mw_w_ready (mw_w_ready [m]),
                .mw_b_valid (mw_b_valid [m]),
                .mw_b_id    (all_b_id),
                .mw_b_resp  (all_b_resp),
                .mw_b_ready (mw_b_ready [m])
            );

            // master payloads -> broadcast buses
            assign all_ar_id   [m*MID_W  +: MID_W]  = mr_ar_id   [m];
            assign all_ar_addr [m*ADDR_W +: ADDR_W] = mr_ar_addr [m];
            assign all_ar_len  [m*8      +: 8]      = mr_ar_len  [m];
            assign all_ar_size [m*3      +: 3]      = mr_ar_size [m];
            assign all_ar_burst[m*2      +: 2]      = mr_ar_burst[m];
            assign all_aw_id   [m*MID_W  +: MID_W]  = mw_aw_id   [m];
            assign all_aw_addr [m*ADDR_W +: ADDR_W] = mw_aw_addr [m];
            assign all_aw_len  [m*8      +: 8]      = mw_aw_len  [m];
            assign all_aw_size [m*3      +: 3]      = mw_aw_size [m];
            assign all_aw_burst[m*2      +: 2]      = mw_aw_burst[m];
            assign all_w_data  [m*DATA_W +: DATA_W] = mw_w_data  [m];
            assign all_w_strb  [m*STRB_W +: STRB_W] = mw_w_strb  [m];
            assign all_w_last  [m]                  = mw_w_last  [m];
        end
    endgenerate

    // ============================================================
    // Target arbiters (read + write) and error slave
    // ============================================================
    generate
        for (t = 0; t < T; t = t + 1) begin : g_tgt
            axi_slv_rd #(
                .ADDR_W(ADDR_W), .DATA_W(DATA_W), .MID_W(MID_W), .N_M(N_M),
                .IDX_W(IDX_W), .SID_W(SID_W)
            ) u_slv_rd (
                .aclk(aclk), .aresetn(aresetn),
                .sr_ar_req  (sr_ar_req[t]),
                .sr_ar_id   (all_ar_id),
                .sr_ar_addr (all_ar_addr),
                .sr_ar_len  (all_ar_len),
                .sr_ar_size (all_ar_size),
                .sr_ar_burst(all_ar_burst),
                .sr_ar_gnt  (sr_ar_gnt[t]),
                .s_arid   (td_arid   [t]),
                .s_araddr (td_araddr [t]),
                .s_arlen  (td_arlen  [t]),
                .s_arsize (td_arsize [t]),
                .s_arburst(td_arburst[t]),
                .s_arvalid(td_arvalid[t]),
                .s_arready(td_arready[t]),
                .s_rid    (td_rid    [t]),
                .s_rdata  (td_rdata  [t]),
                .s_rresp  (td_rresp  [t]),
                .s_rlast  (td_rlast  [t]),
                .s_rvalid (td_rvalid [t]),
                .s_rready (td_rready [t]),
                .sr_r_valid(sr_r_valid[t]),
                .sr_r_id   (sr_r_id   [t]),
                .sr_r_data (sr_r_data [t]),
                .sr_r_resp (sr_r_resp [t]),
                .sr_r_last (sr_r_last [t]),
                .sr_r_ready(sr_r_ready[t])
            );

            axi_slv_wr #(
                .ADDR_W(ADDR_W), .DATA_W(DATA_W), .MID_W(MID_W), .N_M(N_M),
                .MAX_OT(MAX_OT), .IDX_W(IDX_W), .SID_W(SID_W), .STRB_W(STRB_W)
            ) u_slv_wr (
                .aclk(aclk), .aresetn(aresetn),
                .sw_aw_req  (sw_aw_req[t]),
                .sw_aw_id   (all_aw_id),
                .sw_aw_addr (all_aw_addr),
                .sw_aw_len  (all_aw_len),
                .sw_aw_size (all_aw_size),
                .sw_aw_burst(all_aw_burst),
                .sw_aw_gnt  (sw_aw_gnt[t]),
                .s_awid   (td_awid   [t]),
                .s_awaddr (td_awaddr [t]),
                .s_awlen  (td_awlen  [t]),
                .s_awsize (td_awsize [t]),
                .s_awburst(td_awburst[t]),
                .s_awvalid(td_awvalid[t]),
                .s_awready(td_awready[t]),
                .sw_w_valid(sw_w_valid[t]),
                .sw_w_data (all_w_data),
                .sw_w_strb (all_w_strb),
                .sw_w_last (all_w_last),
                .sw_w_ready(sw_w_ready[t]),
                .s_wdata  (td_wdata  [t]),
                .s_wstrb  (td_wstrb  [t]),
                .s_wlast  (td_wlast  [t]),
                .s_wvalid (td_wvalid [t]),
                .s_wready (td_wready [t]),
                .s_bid    (td_bid    [t]),
                .s_bresp  (td_bresp  [t]),
                .s_bvalid (td_bvalid [t]),
                .s_bready (td_bready [t]),
                .sw_b_valid(sw_b_valid[t]),
                .sw_b_id   (sw_b_id   [t]),
                .sw_b_resp (sw_b_resp [t]),
                .sw_b_ready(sw_b_ready[t])
            );

            // target payloads -> broadcast buses
            assign all_r_id  [t*MID_W  +: MID_W]  = sr_r_id  [t];
            assign all_r_data[t*DATA_W +: DATA_W] = sr_r_data[t];
            assign all_r_resp[t*2      +: 2]      = sr_r_resp[t];
            assign all_r_last[t]                  = sr_r_last[t];
            assign all_b_id  [t*MID_W  +: MID_W]  = sw_b_id  [t];
            assign all_b_resp[t*2      +: 2]      = sw_b_resp[t];
        end
    endgenerate

    // ============================================================
    // Crossbar mesh wiring (transpose between masters and targets)
    // ============================================================
    generate
        for (m = 0; m < N_M; m = m + 1) begin : g_mesh_m
            for (t = 0; t < T; t = t + 1) begin : g_mesh_t
                // read AR / R
                assign sr_ar_req [t][m] = mr_ar_req [m][t];
                assign mr_ar_gnt [m][t] = sr_ar_gnt [t][m];
                assign mr_r_valid[m][t] = sr_r_valid[t][m];
                assign sr_r_ready[t][m] = mr_r_ready[m][t];
                // write AW / W / B
                assign sw_aw_req [t][m] = mw_aw_req [m][t];
                assign mw_aw_gnt [m][t] = sw_aw_gnt [t][m];
                assign sw_w_valid[t][m] = mw_w_valid[m][t];
                assign mw_w_ready[m][t] = sw_w_ready[t][m];
                assign mw_b_valid[m][t] = sw_b_valid[t][m];
                assign sw_b_ready[t][m] = mw_b_ready[m][t];
            end
        end
    endgenerate

    // ============================================================
    // Target slave-facing connections: real slaves (t<N_S) to s_* ports,
    // error target (t==N_S) to axi_err_slave.
    // ============================================================
    generate
        for (t = 0; t < N_S; t = t + 1) begin : g_real_slv
            // read
            assign s_arid   [t*SID_W  +: SID_W]  = td_arid   [t];
            assign s_araddr [t*ADDR_W +: ADDR_W] = td_araddr [t];
            assign s_arlen  [t*8      +: 8]      = td_arlen  [t];
            assign s_arsize [t*3      +: 3]      = td_arsize [t];
            assign s_arburst[t*2      +: 2]      = td_arburst[t];
            assign s_arvalid[t]                  = td_arvalid[t];
            assign td_arready[t]                 = s_arready[t];
            assign td_rid   [t] = s_rid  [t*SID_W  +: SID_W];
            assign td_rdata [t] = s_rdata[t*DATA_W +: DATA_W];
            assign td_rresp [t] = s_rresp[t*2      +: 2];
            assign td_rlast [t] = s_rlast[t];
            assign td_rvalid[t] = s_rvalid[t];
            assign s_rready [t] = td_rready[t];
            // write
            assign s_awid   [t*SID_W  +: SID_W]  = td_awid   [t];
            assign s_awaddr [t*ADDR_W +: ADDR_W] = td_awaddr [t];
            assign s_awlen  [t*8      +: 8]      = td_awlen  [t];
            assign s_awsize [t*3      +: 3]      = td_awsize [t];
            assign s_awburst[t*2      +: 2]      = td_awburst[t];
            assign s_awvalid[t]                  = td_awvalid[t];
            assign td_awready[t]                 = s_awready[t];
            assign s_wdata  [t*DATA_W +: DATA_W] = td_wdata [t];
            assign s_wstrb  [t*STRB_W +: STRB_W] = td_wstrb [t];
            assign s_wlast  [t]                  = td_wlast [t];
            assign s_wvalid [t]                  = td_wvalid[t];
            assign td_wready[t]                  = s_wready[t];
            assign td_bid   [t] = s_bid  [t*SID_W +: SID_W];
            assign td_bresp [t] = s_bresp[t*2     +: 2];
            assign td_bvalid[t] = s_bvalid[t];
            assign s_bready [t] = td_bready[t];
        end
    endgenerate

    // error target at index N_S
    axi_err_slave #(
        .ADDR_W(ADDR_W), .DATA_W(DATA_W), .N_M(N_M), .MAX_OT(MAX_OT),
        .IDX_W(IDX_W), .MID_W(MID_W), .SID_W(SID_W), .STRB_W(STRB_W)
    ) u_err_slave (
        .aclk(aclk), .aresetn(aresetn),
        .s_arid   (td_arid   [N_S]),
        .s_araddr (td_araddr [N_S]),
        .s_arlen  (td_arlen  [N_S]),
        .s_arsize (td_arsize [N_S]),
        .s_arburst(td_arburst[N_S]),
        .s_arvalid(td_arvalid[N_S]),
        .s_arready(td_arready[N_S]),
        .s_rid    (td_rid    [N_S]),
        .s_rdata  (td_rdata  [N_S]),
        .s_rresp  (td_rresp  [N_S]),
        .s_rlast  (td_rlast  [N_S]),
        .s_rvalid (td_rvalid [N_S]),
        .s_rready (td_rready [N_S]),
        .s_awid   (td_awid   [N_S]),
        .s_awaddr (td_awaddr [N_S]),
        .s_awlen  (td_awlen  [N_S]),
        .s_awsize (td_awsize [N_S]),
        .s_awburst(td_awburst[N_S]),
        .s_awvalid(td_awvalid[N_S]),
        .s_awready(td_awready[N_S]),
        .s_wdata  (td_wdata  [N_S]),
        .s_wstrb  (td_wstrb  [N_S]),
        .s_wlast  (td_wlast  [N_S]),
        .s_wvalid (td_wvalid [N_S]),
        .s_wready (td_wready [N_S]),
        .s_bid    (td_bid    [N_S]),
        .s_bresp  (td_bresp  [N_S]),
        .s_bvalid (td_bvalid [N_S]),
        .s_bready (td_bready [N_S])
    );
endmodule

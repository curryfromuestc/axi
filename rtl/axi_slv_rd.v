// -----------------------------------------------------------------------------
// axi_slv_rd  -- per target-port read arbiter
//
//   * Round-robin arbitrate AR among the masters that target this slave.
//   * Forward the granted AR, extending the id to {master_idx, original_id}.
//   * Route returning R beats back to the originating master by the idx prefix,
//     restoring the original id. R payload passes through; the master-side
//     engine performs whole-burst merging/locking.
//
// Used uniformly for real slaves and for the error target. Pure Verilog-2001.
// IDX_W/SID_W are explicit parameters (fixed 4x4 -> IDX_W=2, SID_W=6).
// -----------------------------------------------------------------------------
module axi_slv_rd #(
    parameter ADDR_W = 32,
    parameter DATA_W = 128,
    parameter MID_W  = 4,
    parameter N_M    = 4,
    parameter IDX_W  = 2,                 // ceil(log2(N_M))
    parameter SID_W  = MID_W + IDX_W      // extended id width
) (
    input  wire                  aclk,
    input  wire                  aresetn,

    // From master read engines
    input  wire [N_M-1:0]        sr_ar_req,
    input  wire [N_M*MID_W-1:0]  sr_ar_id,
    input  wire [N_M*ADDR_W-1:0] sr_ar_addr,
    input  wire [N_M*8-1:0]      sr_ar_len,
    input  wire [N_M*3-1:0]      sr_ar_size,
    input  wire [N_M*2-1:0]      sr_ar_burst,
    output wire [N_M-1:0]        sr_ar_gnt,

    // To slave (extended id)
    output wire [SID_W-1:0]      s_arid,
    output wire [ADDR_W-1:0]     s_araddr,
    output wire [7:0]            s_arlen,
    output wire [2:0]            s_arsize,
    output wire [1:0]            s_arburst,
    output wire                  s_arvalid,
    input  wire                  s_arready,

    // From slave (extended id)
    input  wire [SID_W-1:0]      s_rid,
    input  wire [DATA_W-1:0]     s_rdata,
    input  wire [1:0]            s_rresp,
    input  wire                  s_rlast,
    input  wire                  s_rvalid,
    output wire                  s_rready,

    // To master read engines
    output wire [N_M-1:0]        sr_r_valid,
    output wire [MID_W-1:0]      sr_r_id,
    output wire [DATA_W-1:0]     sr_r_data,
    output wire [1:0]            sr_r_resp,
    output wire                  sr_r_last,
    input  wire [N_M-1:0]        sr_r_ready
);
    // ---------------- AR arbitration ----------------
    wire [N_M-1:0] ar_grant;
    wire           ar_gv;

    // Hold the granted master while the AR is presented but not yet accepted,
    // so s_arid/s_araddr/... stay stable under asserted s_arvalid (AXI rule).
    reg            ar_hold_v;
    reg  [N_M-1:0] ar_hold_oh;
    wire [N_M-1:0] ar_req_eff = ar_hold_v ? ar_hold_oh : sr_ar_req;

    axi_rr_arbiter #(.N(N_M)) u_aarb (
        .aclk(aclk), .aresetn(aresetn),
        .req(ar_req_eff), .update(s_arvalid & s_arready),
        .grant(ar_grant), .grant_valid(ar_gv)
    );

    always @(posedge aclk or negedge aresetn) begin
        if (!aresetn) begin
            ar_hold_v  <= 1'b0;
            ar_hold_oh <= {N_M{1'b0}};
        end else if (s_arvalid && s_arready) begin
            ar_hold_v  <= 1'b0;
        end else if (s_arvalid && !ar_hold_v) begin
            ar_hold_v  <= 1'b1;
            ar_hold_oh <= ar_grant;
        end
    end

    integer gi;
    reg [IDX_W-1:0] gm;
    always @(*) begin
        gm = {IDX_W{1'b0}};
        for (gi = 0; gi < N_M; gi = gi + 1)
            if (ar_grant[gi]) gm = gi[IDX_W-1:0];
    end

    assign s_arvalid = ar_gv;
    assign s_arid    = {gm, sr_ar_id[gm*MID_W +: MID_W]};
    assign s_araddr  = sr_ar_addr [gm*ADDR_W +: ADDR_W];
    assign s_arlen   = sr_ar_len  [gm*8      +: 8];
    assign s_arsize  = sr_ar_size [gm*3      +: 3];
    assign s_arburst = sr_ar_burst[gm*2      +: 2];
    assign sr_ar_gnt = ar_grant & {N_M{s_arready}};

    // ---------------- R routing ----------------
    wire [IDX_W-1:0] r_idx   = s_rid[SID_W-1 -: IDX_W];
    wire [N_M-1:0]   r_route = ({{(N_M-1){1'b0}}, 1'b1} << r_idx);

    assign sr_r_valid = r_route & {N_M{s_rvalid}};
    assign sr_r_id    = s_rid[MID_W-1:0];
    assign sr_r_data  = s_rdata;
    assign sr_r_resp  = s_rresp;
    assign sr_r_last  = s_rlast;
    assign s_rready   = s_rvalid & |(r_route & sr_r_ready);
endmodule

// -----------------------------------------------------------------------------
// axi_mst_rd  -- per master-port read engine
//
// Responsibilities:
//   * Decode AR address to one of N_S+1 targets (real slaves + error target).
//   * Per-ID interlock: an AR for an id already outstanding to a DIFFERENT
//     target is held (m_arready low) until that id fully drains. Same id to the
//     SAME target is allowed (concurrent, in-order by the downstream slave).
//     Different ids are independent (free cross-slave reordering).
//   * Bound per-master outstanding reads to MAX_OT (back-pressure when full).
//   * R return mux: among targets that have R for this master, round-robin pick
//     one and lock onto it until RLAST (whole-burst, no interleave).
//   * Retirement (count decrement) happens at the master-facing last beat
//     (m_rvalid && m_rready && m_rlast), not at slave-side acceptance, so the
//     same id is not unlocked until its data is visible to the master.
//
// The internal "command buffer" is the per-id outstanding accounting: an AR is
// accepted (m_arready) exactly when it is forwarded to its target arbiter and
// accepted there, keeping the tracking table consistent with forwarded traffic.
//
// Pure Verilog-2001, synthesizable, single clock, async active-low reset.
// -----------------------------------------------------------------------------
module axi_mst_rd #(
    parameter ADDR_W        = 32,
    parameter DATA_W        = 128,
    parameter MID_W         = 4,
    parameter N_S           = 4,
    parameter MAX_OT        = 16,
    parameter SLV_ADDR_BITS = 24,
    parameter [N_S*ADDR_W-1:0] SLV_BASE =
        {32'h0300_0000, 32'h0200_0000, 32'h0100_0000, 32'h0000_0000}
) (
    input  wire                 aclk,
    input  wire                 aresetn,

    // Master-facing AR (interconnect acts as AXI slave to the external master)
    input  wire [MID_W-1:0]     m_arid,
    input  wire [ADDR_W-1:0]    m_araddr,
    input  wire [7:0]           m_arlen,
    input  wire [2:0]           m_arsize,
    input  wire [1:0]           m_arburst,
    input  wire                 m_arvalid,
    output wire                 m_arready,

    // Master-facing R
    output wire [MID_W-1:0]     m_rid,
    output wire [DATA_W-1:0]    m_rdata,
    output wire [1:0]           m_rresp,
    output wire                 m_rlast,
    output wire                 m_rvalid,
    input  wire                 m_rready,

    // Fabric AR to targets (one-hot request to the decoded target)
    output wire [N_S:0]         mr_ar_req,
    output wire [MID_W-1:0]     mr_ar_id,
    output wire [ADDR_W-1:0]    mr_ar_addr,
    output wire [7:0]           mr_ar_len,
    output wire [2:0]           mr_ar_size,
    output wire [1:0]           mr_ar_burst,
    input  wire [N_S:0]         mr_ar_gnt,

    // Fabric R from targets (per-target valid/payload, master-facing ready)
    input  wire [N_S:0]             mr_r_valid,
    input  wire [(N_S+1)*MID_W-1:0] mr_r_id,
    input  wire [(N_S+1)*DATA_W-1:0] mr_r_data,
    input  wire [(N_S+1)*2-1:0]     mr_r_resp,
    input  wire [N_S:0]             mr_r_last,
    output wire [N_S:0]             mr_r_ready
);
    function integer clogb2;
        input integer value;
        integer i;
        begin
            clogb2 = 0;
            for (i = value-1; i > 0; i = i >> 1) clogb2 = clogb2 + 1;
        end
    endfunction

    localparam T      = N_S + 1;            // total targets
    localparam NID    = (1 << MID_W);       // id table depth
    localparam CNT_W  = clogb2(MAX_OT+1);   // outstanding counter width
    localparam TGT_W  = clogb2(T);          // target index width

    // ---------------- AR decode + interlock ----------------
    wire [T-1:0] dec_oh;
    axi_addr_decoder #(
        .ADDR_W(ADDR_W), .N_S(N_S), .SLV_ADDR_BITS(SLV_ADDR_BITS), .SLV_BASE(SLV_BASE)
    ) u_dec (
        .addr(m_araddr), .target_onehot(dec_oh)
    );

    reg  [CNT_W-1:0] rd_cnt   [0:NID-1];   // outstanding per id
    reg  [T-1:0]     rd_tgt_oh[0:NID-1];   // target one-hot per id (valid when cnt!=0)
    reg  [CNT_W-1:0] rd_total;             // total outstanding for this master

    wire [MID_W-1:0] ar_id = m_arid;
    wire id_busy_other = (rd_cnt[ar_id] != {CNT_W{1'b0}}) && (rd_tgt_oh[ar_id] != dec_oh);
    wire cap_ok        = (rd_total < MAX_OT[CNT_W-1:0]);
    wire can_alloc     = m_arvalid && !id_busy_other && cap_ok;

    assign mr_ar_req   = can_alloc ? dec_oh : {T{1'b0}};
    assign mr_ar_id    = m_arid;
    assign mr_ar_addr  = m_araddr;
    assign mr_ar_len   = m_arlen;
    assign mr_ar_size  = m_arsize;
    assign mr_ar_burst = m_arburst;

    wire ar_fire = |(mr_ar_req & mr_ar_gnt);
    assign m_arready = ar_fire;

    // ---------------- R return mux (whole-burst lock) ----------------
    reg          r_locked;
    reg  [T-1:0] r_lock_oh;

    wire [T-1:0] arb_req_r = r_locked ? r_lock_oh : mr_r_valid;
    wire [T-1:0] r_grant;
    wire         r_gv;

    // index of granted target (one-hot -> index)
    integer gi;
    reg [TGT_W-1:0] sel_t;
    always @(*) begin
        sel_t = {TGT_W{1'b0}};
        for (gi = 0; gi < T; gi = gi + 1)
            if (r_grant[gi]) sel_t = gi[TGT_W-1:0];
    end

    wire beat_valid = |(r_grant & mr_r_valid);
    assign m_rvalid = beat_valid;
    assign m_rid    = mr_r_id  [sel_t*MID_W  +: MID_W];
    assign m_rdata  = mr_r_data[sel_t*DATA_W +: DATA_W];
    assign m_rresp  = mr_r_resp[sel_t*2      +: 2];
    assign m_rlast  = mr_r_last[sel_t];
    assign mr_r_ready = r_grant & {T{m_rready}};

    wire beat_fire = m_rvalid && m_rready;
    wire last_fire = beat_fire && m_rlast;

    axi_rr_arbiter #(.N(T)) u_rarb (
        .aclk(aclk), .aresetn(aresetn),
        .req(arb_req_r), .update(last_fire),
        .grant(r_grant), .grant_valid(r_gv)
    );

    // retiring id (id of the burst whose last beat fires)
    wire [MID_W-1:0] r_retire_id = m_rid;

    // ---------------- state update ----------------
    integer j;
    always @(posedge aclk or negedge aresetn) begin
        if (!aresetn) begin
            for (j = 0; j < NID; j = j + 1) begin
                rd_cnt[j]    <= {CNT_W{1'b0}};
                rd_tgt_oh[j] <= {T{1'b0}};
            end
            rd_total  <= {CNT_W{1'b0}};
            r_locked  <= 1'b0;
            r_lock_oh <= {T{1'b0}};
        end else begin
            // per-id outstanding counters (handle same-id AR/retire collision)
            if (ar_fire && last_fire && (ar_id == r_retire_id)) begin
                rd_tgt_oh[ar_id] <= dec_oh;        // count net unchanged
            end else begin
                if (ar_fire) begin
                    rd_cnt[ar_id]    <= rd_cnt[ar_id] + 1'b1;
                    rd_tgt_oh[ar_id] <= dec_oh;
                end
                if (last_fire)
                    rd_cnt[r_retire_id] <= rd_cnt[r_retire_id] - 1'b1;
            end

            // total outstanding
            case ({ar_fire, last_fire})
                2'b10:   rd_total <= rd_total + 1'b1;
                2'b01:   rd_total <= rd_total - 1'b1;
                default: rd_total <= rd_total;
            endcase

            // R burst lock: engage as soon as a beat is presented (m_rvalid),
            // not only after acceptance, so the selected target and R payload
            // stay stable while m_rvalid is held and m_rready is low.
            if (last_fire)
                r_locked <= 1'b0;
            else if (m_rvalid && !r_locked) begin
                r_locked  <= 1'b1;
                r_lock_oh <= r_grant;
            end
        end
    end
endmodule

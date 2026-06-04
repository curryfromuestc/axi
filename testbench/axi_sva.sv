// -----------------------------------------------------------------------------
// SVA assertion set, bound to the DUT (axi_interconnect + submodules).
// Covers Sec 11.2 + supplements: AXI handshake stability, VALID->non-X, burst-last
// positioning (RLAST=ARLEN+1, WLAST=AWLEN+1), no spurious B/R, reset clearing of
// state and *VALID, outstanding/FIFO bounds + no underflow, allocation-before-accept,
// routing-before-W, same-id interlock, R-burst lock, and stimulus-legality monitors.
// Properties of response code vs mapped/unmapped target and exact id matching are
// additionally checked by the in-sim scoreboard and the offline FSDB checker.
// -----------------------------------------------------------------------------
`timescale 1ns/1ps

// ============================================================================
// Top-level: handshake stability + VALID->non-X on DUT-driven channels,
// reset clears *VALID, and stimulus-legality monitors on the incoming AR/AW.
// ============================================================================
module axi_sva_top #(
    parameter ADDR_W = 32, parameter DATA_W = 128, parameter MID_W = 4,
    parameter N_M = 4, parameter N_S = 4, parameter SID_W = 6, parameter STRB_W = DATA_W/8
) (
    input aclk, input aresetn,
    input [N_M*ADDR_W-1:0] m_awaddr, input [N_M*8-1:0] m_awlen, input [N_M*3-1:0] m_awsize,
    input [N_M*2-1:0] m_awburst, input [N_M-1:0] m_awvalid, input [N_M-1:0] m_awready,
    input [N_M*ADDR_W-1:0] m_araddr, input [N_M*8-1:0] m_arlen, input [N_M*3-1:0] m_arsize,
    input [N_M*2-1:0] m_arburst, input [N_M-1:0] m_arvalid, input [N_M-1:0] m_arready,
    input [N_M*MID_W-1:0] m_bid, input [N_M*2-1:0] m_bresp, input [N_M-1:0] m_bvalid, input [N_M-1:0] m_bready,
    input [N_M*MID_W-1:0] m_rid, input [N_M*DATA_W-1:0] m_rdata, input [N_M*2-1:0] m_rresp,
    input [N_M-1:0] m_rlast, input [N_M-1:0] m_rvalid, input [N_M-1:0] m_rready,
    input [N_S*SID_W-1:0] s_awid, input [N_S*ADDR_W-1:0] s_awaddr, input [N_S*8-1:0] s_awlen,
    input [N_S*3-1:0] s_awsize, input [N_S*2-1:0] s_awburst, input [N_S-1:0] s_awvalid, input [N_S-1:0] s_awready,
    input [N_S*DATA_W-1:0] s_wdata, input [N_S*STRB_W-1:0] s_wstrb, input [N_S-1:0] s_wlast,
    input [N_S-1:0] s_wvalid, input [N_S-1:0] s_wready,
    input [N_S*SID_W-1:0] s_arid, input [N_S*ADDR_W-1:0] s_araddr, input [N_S*8-1:0] s_arlen,
    input [N_S*3-1:0] s_arsize, input [N_S*2-1:0] s_arburst, input [N_S-1:0] s_arvalid, input [N_S-1:0] s_arready
);
    genvar i;

    // reset clears every DUT-driven *VALID
    a_reset_valids: assert property (@(posedge aclk) (!aresetn) |->
        (m_bvalid == {N_M{1'b0}} && m_rvalid == {N_M{1'b0}} &&
         s_awvalid == {N_S{1'b0}} && s_wvalid == {N_S{1'b0}} && s_arvalid == {N_S{1'b0}}));

    generate
        for (i = 0; i < N_S; i = i + 1) begin : g_slv
            a_sar_hold: assert property (@(posedge aclk) disable iff(!aresetn)
                (s_arvalid[i] && !s_arready[i]) |=> s_arvalid[i]
                && $stable(s_arid[i*SID_W +: SID_W]) && $stable(s_araddr[i*ADDR_W +: ADDR_W])
                && $stable(s_arlen[i*8 +: 8]) && $stable(s_arsize[i*3 +: 3]) && $stable(s_arburst[i*2 +: 2]));
            a_sar_xz:  assert property (@(posedge aclk) disable iff(!aresetn)
                s_arvalid[i] |-> !$isunknown({s_arid[i*SID_W +: SID_W], s_araddr[i*ADDR_W +: ADDR_W],
                                              s_arlen[i*8 +: 8], s_arsize[i*3 +: 3], s_arburst[i*2 +: 2]}));
            a_saw_hold: assert property (@(posedge aclk) disable iff(!aresetn)
                (s_awvalid[i] && !s_awready[i]) |=> s_awvalid[i]
                && $stable(s_awid[i*SID_W +: SID_W]) && $stable(s_awaddr[i*ADDR_W +: ADDR_W])
                && $stable(s_awlen[i*8 +: 8]) && $stable(s_awsize[i*3 +: 3]) && $stable(s_awburst[i*2 +: 2]));
            a_saw_xz:  assert property (@(posedge aclk) disable iff(!aresetn)
                s_awvalid[i] |-> !$isunknown({s_awid[i*SID_W +: SID_W], s_awaddr[i*ADDR_W +: ADDR_W],
                                              s_awlen[i*8 +: 8], s_awsize[i*3 +: 3], s_awburst[i*2 +: 2]}));
            a_sw_hold: assert property (@(posedge aclk) disable iff(!aresetn)
                (s_wvalid[i] && !s_wready[i]) |=> s_wvalid[i]
                && $stable(s_wdata[i*DATA_W +: DATA_W]) && $stable(s_wstrb[i*STRB_W +: STRB_W])
                && $stable(s_wlast[i]));
            a_sw_xz:  assert property (@(posedge aclk) disable iff(!aresetn)
                s_wvalid[i] |-> !$isunknown({s_wdata[i*DATA_W +: DATA_W], s_wstrb[i*STRB_W +: STRB_W], s_wlast[i]}));
        end
        for (i = 0; i < N_M; i = i + 1) begin : g_mst
            a_mr_hold: assert property (@(posedge aclk) disable iff(!aresetn)
                (m_rvalid[i] && !m_rready[i]) |=> m_rvalid[i]
                && $stable(m_rid[i*MID_W +: MID_W]) && $stable(m_rdata[i*DATA_W +: DATA_W])
                && $stable(m_rresp[i*2 +: 2]) && $stable(m_rlast[i]));
            a_mr_xz:  assert property (@(posedge aclk) disable iff(!aresetn)
                m_rvalid[i] |-> !$isunknown({m_rid[i*MID_W +: MID_W], m_rdata[i*DATA_W +: DATA_W],
                                             m_rresp[i*2 +: 2], m_rlast[i]}));
            a_mb_hold: assert property (@(posedge aclk) disable iff(!aresetn)
                (m_bvalid[i] && !m_bready[i]) |=> m_bvalid[i]
                && $stable(m_bid[i*MID_W +: MID_W]) && $stable(m_bresp[i*2 +: 2]));
            a_mb_xz:  assert property (@(posedge aclk) disable iff(!aresetn)
                m_bvalid[i] |-> !$isunknown({m_bid[i*MID_W +: MID_W], m_bresp[i*2 +: 2]}));

            a_arsize: assert property (@(posedge aclk) disable iff(!aresetn)
                m_arvalid[i] |-> (m_arsize[i*3 +: 3] <= 3'b100));
            a_awsize: assert property (@(posedge aclk) disable iff(!aresetn)
                m_awvalid[i] |-> (m_awsize[i*3 +: 3] <= 3'b100));
            a_ar4k: assert property (@(posedge aclk) disable iff(!aresetn)
                (m_arvalid[i] && (m_arburst[i*2 +: 2] == 2'b01)) |->
                ((m_araddr[i*ADDR_W +: 12] + ((m_arlen[i*8 +: 8] + 1) << m_arsize[i*3 +: 3])) <= 13'd4096));
            a_aw4k: assert property (@(posedge aclk) disable iff(!aresetn)
                (m_awvalid[i] && (m_awburst[i*2 +: 2] == 2'b01)) |->
                ((m_awaddr[i*ADDR_W +: 12] + ((m_awlen[i*8 +: 8] + 1) << m_awsize[i*3 +: 3])) <= 13'd4096));
            a_arwrap: assert property (@(posedge aclk) disable iff(!aresetn)
                (m_arvalid[i] && (m_arburst[i*2 +: 2] == 2'b10)) |->
                (m_arlen[i*8 +: 8] inside {8'd1, 8'd3, 8'd7, 8'd15}));
            a_awwrap: assert property (@(posedge aclk) disable iff(!aresetn)
                (m_awvalid[i] && (m_awburst[i*2 +: 2] == 2'b10)) |->
                (m_awlen[i*8 +: 8] inside {8'd1, 8'd3, 8'd7, 8'd15}));
        end
    endgenerate
endmodule

// ============================================================================
// Per master read engine: outstanding bound, reset, R-lock hold+release,
// per-ID interlock, and no spurious R (response implies outstanding).
// ============================================================================
module axi_sva_mst_rd (
    input aclk, input aresetn,
    input [4:0] rd_total,
    input       r_locked, input m_rvalid, input m_rready, input m_rlast, input [4:0] r_lock_oh,
    input       m_arvalid, input m_arready, input id_busy_other
);
    a_rdtotal:   assert property (@(posedge aclk) disable iff(!aresetn) rd_total <= 5'd16);
    a_rd_reset:  assert property (@(posedge aclk) (!aresetn) |=> (rd_total == 5'd0));
    a_rlock_hold: assert property (@(posedge aclk) disable iff(!aresetn)
        (r_locked && !(m_rvalid && m_rready && m_rlast)) |=> (r_locked && $stable(r_lock_oh)));
    a_rlock_release: assert property (@(posedge aclk) disable iff(!aresetn)
        (m_rvalid && m_rready && m_rlast) |=> !r_locked);
    // same-id to a different slave is blocked (interlock)
    a_interlock: assert property (@(posedge aclk) disable iff(!aresetn)
        (m_arvalid && id_busy_other) |-> !m_arready);
    // no spurious R: a returned beat implies an outstanding read
    a_no_spur_r: assert property (@(posedge aclk) disable iff(!aresetn)
        m_rvalid |-> (rd_total != 5'd0));
endmodule

// ============================================================================
// Per master write engine: outstanding bound, reset, allocation-gated AW,
// and no spurious B.
// ============================================================================
module axi_sva_mst_wr (
    input aclk, input aresetn, input [4:0] wr_cnt,
    input m_awvalid, input m_awready, input lock_ok, input cap_ok,
    input m_bvalid
);
    a_wrcnt:    assert property (@(posedge aclk) disable iff(!aresetn) wr_cnt <= 5'd16);
    a_wr_reset: assert property (@(posedge aclk) (!aresetn) |=> (wr_cnt == 5'd0));
    // AW acceptance implies single-active lock allowed it and a command-buffer slot was free
    a_aw_alloc: assert property (@(posedge aclk) disable iff(!aresetn)
        (m_awvalid && m_awready) |-> (lock_ok && cap_ok));
    // no spurious B: a returned B implies an outstanding write
    a_no_spur_b: assert property (@(posedge aclk) disable iff(!aresetn)
        m_bvalid |-> (wr_cnt != 5'd0));
endmodule

// ============================================================================
// Per target read arbiter: BID/RID-free; RLAST exactly at ARLEN+1 (downstream
// returns R in AR order, no interleave at the slave).
// ============================================================================
module axi_sva_slv_rd (
    input aclk, input aresetn,
    input s_arvalid, input s_arready, input [7:0] s_arlen,
    input s_rvalid, input s_rready, input s_rlast
);
    reg [7:0] len_q [$];
    reg [7:0] rbeat;
    always @(posedge aclk or negedge aresetn) begin
        if (!aresetn) begin
            len_q.delete(); rbeat <= 8'd0;
        end else begin
            if (s_arvalid && s_arready) len_q.push_back(s_arlen);
            if (s_rvalid && s_rready) begin
                if (len_q.size() == 0) begin
                    $error("slv_rd: R beat with no outstanding AR @%0t", $time);
                end else begin
                    if (s_rlast !== (rbeat == len_q[0]))
                        $error("slv_rd: RLAST=%b at beat %0d, ARLEN=%0d @%0t",
                               s_rlast, rbeat, len_q[0], $time);
                    if (s_rlast) begin len_q.delete(0); rbeat <= 8'd0; end
                    else rbeat <= rbeat + 8'd1;
                end
            end
        end
    end
endmodule

// ============================================================================
// Per target write arbiter: WSRC FIFO bound, reset, no W consumed before its
// AW routing is enqueued (W -> head valid), no pop when empty, WLAST=AWLEN+1.
// ============================================================================
module axi_sva_slv_wr (
    input aclk, input aresetn, input [6:0] wsrc_cnt,
    input s_awvalid, input s_awready, input [7:0] s_awlen,
    input s_wvalid, input s_wready, input s_wlast, input wsrc_empty
);
    a_wsrc_bound: assert property (@(posedge aclk) disable iff(!aresetn) wsrc_cnt <= 7'd64);
    a_wsrc_reset: assert property (@(posedge aclk) (!aresetn) |=> (wsrc_cnt == 7'd0));
    // W is only forwarded when a routing entry exists (WSRC non-empty)
    a_w_routed: assert property (@(posedge aclk) disable iff(!aresetn)
        s_wvalid |-> !wsrc_empty);
    // no pop on empty FIFO
    a_no_pop_empty: assert property (@(posedge aclk) disable iff(!aresetn)
        wsrc_empty |-> !(s_wvalid && s_wready && s_wlast));

    reg [7:0] awlen_q [$];
    reg [7:0] wbeat;
    always @(posedge aclk or negedge aresetn) begin
        if (!aresetn) begin
            awlen_q.delete(); wbeat <= 8'd0;
        end else begin
            if (s_awvalid && s_awready) awlen_q.push_back(s_awlen);
            if (s_wvalid && s_wready) begin
                if (awlen_q.size() == 0) begin
                    $error("slv_wr: W beat with no outstanding AW @%0t", $time);
                end else begin
                    if (s_wlast !== (wbeat == awlen_q[0]))
                        $error("slv_wr: WLAST=%b at beat %0d, AWLEN=%0d @%0t",
                               s_wlast, wbeat, awlen_q[0], $time);
                    if (s_wlast) begin awlen_q.delete(0); wbeat <= 8'd0; end
                    else wbeat <= wbeat + 8'd1;
                end
            end
        end
    end
endmodule

// ============================================================================
// Error slave: bounded AR/AW queues, reset clears.
// ============================================================================
module axi_sva_err (
    input aclk, input aresetn, input [6:0] arq_cnt, input [6:0] awq_cnt, input [6:0] wlast_avail
);
    a_arq_bound: assert property (@(posedge aclk) disable iff(!aresetn) arq_cnt <= 7'd64);
    a_awq_bound: assert property (@(posedge aclk) disable iff(!aresetn) awq_cnt <= 7'd64);
    a_wl_le_awq: assert property (@(posedge aclk) disable iff(!aresetn) wlast_avail <= awq_cnt);
    a_err_reset: assert property (@(posedge aclk) (!aresetn) |=>
        (arq_cnt == 7'd0 && awq_cnt == 7'd0 && wlast_avail == 7'd0));
endmodule

// ============================================================================
// Bind statements
// ============================================================================
bind axi_interconnect axi_sva_top #(
    .ADDR_W(ADDR_W), .DATA_W(DATA_W), .MID_W(MID_W), .N_M(N_M), .N_S(N_S), .SID_W(SID_W), .STRB_W(STRB_W)
) u_sva_top (
    .aclk(aclk), .aresetn(aresetn),
    .m_awaddr(m_awaddr), .m_awlen(m_awlen), .m_awsize(m_awsize), .m_awburst(m_awburst),
    .m_awvalid(m_awvalid), .m_awready(m_awready),
    .m_araddr(m_araddr), .m_arlen(m_arlen), .m_arsize(m_arsize), .m_arburst(m_arburst),
    .m_arvalid(m_arvalid), .m_arready(m_arready),
    .m_bid(m_bid), .m_bresp(m_bresp), .m_bvalid(m_bvalid), .m_bready(m_bready),
    .m_rid(m_rid), .m_rdata(m_rdata), .m_rresp(m_rresp), .m_rlast(m_rlast),
    .m_rvalid(m_rvalid), .m_rready(m_rready),
    .s_awid(s_awid), .s_awaddr(s_awaddr), .s_awlen(s_awlen), .s_awsize(s_awsize),
    .s_awburst(s_awburst), .s_awvalid(s_awvalid), .s_awready(s_awready),
    .s_wdata(s_wdata), .s_wstrb(s_wstrb), .s_wlast(s_wlast), .s_wvalid(s_wvalid), .s_wready(s_wready),
    .s_arid(s_arid), .s_araddr(s_araddr), .s_arlen(s_arlen), .s_arsize(s_arsize),
    .s_arburst(s_arburst), .s_arvalid(s_arvalid), .s_arready(s_arready)
);

bind axi_mst_rd axi_sva_mst_rd u_sva (
    .aclk(aclk), .aresetn(aresetn), .rd_total(rd_total),
    .r_locked(r_locked), .m_rvalid(m_rvalid), .m_rready(m_rready), .m_rlast(m_rlast),
    .r_lock_oh(r_lock_oh), .m_arvalid(m_arvalid), .m_arready(m_arready), .id_busy_other(id_busy_other)
);
bind axi_mst_wr axi_sva_mst_wr u_sva (
    .aclk(aclk), .aresetn(aresetn), .wr_cnt(wr_cnt),
    .m_awvalid(m_awvalid), .m_awready(m_awready), .lock_ok(lock_ok), .cap_ok(cap_ok),
    .m_bvalid(m_bvalid)
);
bind axi_slv_rd axi_sva_slv_rd u_sva (
    .aclk(aclk), .aresetn(aresetn),
    .s_arvalid(s_arvalid), .s_arready(s_arready), .s_arlen(s_arlen),
    .s_rvalid(s_rvalid), .s_rready(s_rready), .s_rlast(s_rlast)
);
bind axi_slv_wr axi_sva_slv_wr u_sva (
    .aclk(aclk), .aresetn(aresetn), .wsrc_cnt(wsrc_cnt),
    .s_awvalid(s_awvalid), .s_awready(s_awready), .s_awlen(s_awlen),
    .s_wvalid(s_wvalid), .s_wready(s_wready), .s_wlast(s_wlast), .wsrc_empty(wsrc_empty)
);
bind axi_err_slave axi_sva_err u_sva (
    .aclk(aclk), .aresetn(aresetn), .arq_cnt(arq_cnt), .awq_cnt(awq_cnt), .wlast_avail(wlast_avail)
);

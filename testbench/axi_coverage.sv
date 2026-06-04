// -----------------------------------------------------------------------------
// Functional coverage (Sec 11.3), bound to the DUT.
//   axi_cov_top : route matrix (read+write incl err), burst length/size/type,
//                 DECERR read/write, same-slave concurrency, per-channel
//                 back-pressure.
//   axi_cov_mrd : read interlock events (same-id same-slave / same-id different
//                 -slave) and read outstanding-full.
//   axi_cov_mwr : write active-slave switch and write outstanding-full.
// -----------------------------------------------------------------------------
`timescale 1ns/1ps

module axi_cov_top #(
    parameter ADDR_W = 32, parameter MID_W = 4, parameter N_M = 4, parameter N_S = 4
) (
    input aclk, input aresetn,
    input [N_M*MID_W-1:0] m_awid, input [N_M*ADDR_W-1:0] m_awaddr, input [N_M*8-1:0] m_awlen,
    input [N_M*3-1:0] m_awsize, input [N_M*2-1:0] m_awburst, input [N_M-1:0] m_awvalid, input [N_M-1:0] m_awready,
    input [N_M*MID_W-1:0] m_arid, input [N_M*ADDR_W-1:0] m_araddr, input [N_M*8-1:0] m_arlen,
    input [N_M*3-1:0] m_arsize, input [N_M*2-1:0] m_arburst, input [N_M-1:0] m_arvalid, input [N_M-1:0] m_arready,
    input [N_M*MID_W-1:0] m_bid, input [N_M*2-1:0] m_bresp, input [N_M-1:0] m_bvalid, input [N_M-1:0] m_bready,
    input [N_M*MID_W-1:0] m_rid, input [N_M*2-1:0] m_rresp, input [N_M-1:0] m_rlast,
    input [N_M-1:0] m_rvalid, input [N_M-1:0] m_rready,
    input [N_M-1:0] m_wvalid, input [N_M-1:0] m_wready
);
    localparam ERR = N_S;
    function automatic int dec(input [ADDR_W-1:0] a);
        if (a[31:24] <= 8'h03) return a[31:24]; else return ERR;
    endfunction

    covergroup cg_req with function sample(int mst, int tgt, int rw, bit [7:0] len, bit [2:0] size, bit [1:0] burst);
        cp_mst:  coverpoint mst   { bins m[] = {[0:N_M-1]}; }
        cp_tgt:  coverpoint tgt   { bins s0={0}; bins s1={1}; bins s2={2}; bins s3={3}; bins err={ERR}; }
        cp_rw:   coverpoint rw    { bins rd={0}; bins wr={1}; }
        cp_len:  coverpoint len   { bins l1={0}; bins l2={1}; bins l16={15}; bins l256={255}; bins mid=default; }
        cp_size: coverpoint size  { bins b1={0}; bins b2={1}; bins b4={2}; bins b8={3}; bins b16={4}; }
        cp_brst: coverpoint burst { bins incr={2'b01}; bins wrap={2'b10}; }
        x_mst_route: cross cp_mst, cp_tgt, cp_rw;   // 4x4 master-slave pairs + err, read & write
        x_blsz:  cross cp_brst, cp_len, cp_size {
            ignore_bins wrap_illegal_len =
                binsof(cp_brst.wrap) && (binsof(cp_len.l1) || binsof(cp_len.l256));
        }
    endgroup
    covergroup cg_resp with function sample(int rw, bit [1:0] resp);
        cp_rw:   coverpoint rw   { bins rd={0}; bins wr={1}; }
        cp_resp: coverpoint resp { bins okay={2'b00}; bins decerr={2'b11}; }
        x_rr:    cross cp_rw, cp_resp;
    endgroup
    // route x response: which target produced which response code
    covergroup cg_rrt with function sample(int tgt, bit [1:0] resp);
        cp_tgt:  coverpoint tgt  { bins s0={0}; bins s1={1}; bins s2={2}; bins s3={3}; bins err={ERR}; }
        cp_resp: coverpoint resp { bins okay={2'b00}; bins decerr={2'b11}; }
        x_route_resp: cross cp_tgt, cp_resp {
            // mapped slaves return OKAY; the error target returns DECERR (others unreachable)
            ignore_bins mapped_decerr = (binsof(cp_tgt.s0)||binsof(cp_tgt.s1)||binsof(cp_tgt.s2)||binsof(cp_tgt.s3))
                                        && binsof(cp_resp.decerr);
            ignore_bins err_okay      = binsof(cp_tgt.err) && binsof(cp_resp.okay);
        }
    endgroup
    covergroup cg_concur with function sample(int n);
        cp_n: coverpoint n { bins two={2}; bins three={3}; bins four={4}; }
    endgroup
    covergroup cg_bp with function sample(int ch);
        cp_ch: coverpoint ch { bins aw={0}; bins w={1}; bins b={2}; bins ar={3}; bins r={4}; }
    endgroup

    cg_req    rq  = new();
    cg_resp   rsp = new();
    cg_rrt    rrt = new();
    cg_concur cc  = new();
    cg_bp     bp  = new();

    // per-master target tracking for route x response (reads per id, writes in B order)
    int rd_tgt_q [N_M][16][$];
    int wr_tgt_q [N_M][$];

    integer i, s, cnt; int t, id;
    always @(posedge aclk) if (aresetn) begin
        for (i = 0; i < N_M; i = i + 1) begin
            if (m_arvalid[i] && m_arready[i]) begin
                t  = dec(m_araddr[i*ADDR_W +: ADDR_W]);
                id = m_arid[i*MID_W +: MID_W];
                rq.sample(i, t, 0, m_arlen[i*8 +: 8], m_arsize[i*3 +: 3], m_arburst[i*2 +: 2]);
                rd_tgt_q[i][id].push_back(t);
            end
            if (m_awvalid[i] && m_awready[i]) begin
                t = dec(m_awaddr[i*ADDR_W +: ADDR_W]);
                rq.sample(i, t, 1, m_awlen[i*8 +: 8], m_awsize[i*3 +: 3], m_awburst[i*2 +: 2]);
                wr_tgt_q[i].push_back(t);
            end
            if (m_rvalid[i] && m_rready[i] && m_rlast[i]) begin
                rsp.sample(0, m_rresp[i*2 +: 2]);
                id = m_rid[i*MID_W +: MID_W];
                if (rd_tgt_q[i][id].size() > 0) rrt.sample(rd_tgt_q[i][id].pop_front(), m_rresp[i*2 +: 2]);
            end
            if (m_bvalid[i] && m_bready[i]) begin
                rsp.sample(1, m_bresp[i*2 +: 2]);
                if (wr_tgt_q[i].size() > 0) rrt.sample(wr_tgt_q[i].pop_front(), m_bresp[i*2 +: 2]);
            end
            if (m_awvalid[i] && !m_awready[i]) bp.sample(0);
            if (m_wvalid[i]  && !m_wready[i])  bp.sample(1);
            if (m_bvalid[i]  && !m_bready[i])  bp.sample(2);
            if (m_arvalid[i] && !m_arready[i]) bp.sample(3);
            if (m_rvalid[i]  && !m_rready[i])  bp.sample(4);
        end
        for (s = 0; s <= N_S; s = s + 1) begin
            cnt = 0;
            for (i = 0; i < N_M; i = i + 1)
                if (m_arvalid[i] && (dec(m_araddr[i*ADDR_W +: ADDR_W]) == s)) cnt = cnt + 1;
            if (cnt >= 2) cc.sample(cnt);
            cnt = 0;
            for (i = 0; i < N_M; i = i + 1)
                if (m_awvalid[i] && (dec(m_awaddr[i*ADDR_W +: ADDR_W]) == s)) cnt = cnt + 1;
            if (cnt >= 2) cc.sample(cnt);
        end
    end
endmodule

// read interlock events + outstanding full (bound to axi_mst_rd)
module axi_cov_mrd #(parameter N_S = 4) (
    input aclk, input aresetn,
    input m_arvalid, input id_busy_other, input ar_fire, input same_target,
    input [4:0] rd_total
);
    covergroup cg_il with function sample(int ev);   // 0=same-id same-slave, 1=same-id diff-slave
        cp_ev: coverpoint ev { bins same={0}; bins diff={1}; }
    endgroup
    covergroup cg_full with function sample(bit f);  cp_f: coverpoint f { bins full={1}; } endgroup
    cg_il   il = new();
    cg_full fl = new();
    always @(posedge aclk) if (aresetn) begin
        if (m_arvalid && id_busy_other) il.sample(1);   // blocked: same id to a different slave
        if (ar_fire && same_target)     il.sample(0);   // accepted: same id to the same slave
        if (rd_total == 5'd16)          fl.sample(1);
    end
endmodule

// write active-slave switch + outstanding full (bound to axi_mst_wr)
module axi_cov_mwr #(parameter N_S = 4) (
    input aclk, input aresetn, input aw_fire, input [N_S:0] dec_oh, input [4:0] wr_cnt
);
    reg [N_S:0] prev_active;
    covergroup cg_sw with function sample(bit s);    cp_s: coverpoint s { bins sw={1}; } endgroup
    covergroup cg_wfull with function sample(bit f); cp_f: coverpoint f { bins full={1}; } endgroup
    cg_sw    sw = new();
    cg_wfull wf = new();
    always @(posedge aclk or negedge aresetn) begin
        if (!aresetn) prev_active <= {(N_S+1){1'b0}};
        else begin
            if (aw_fire) begin
                if ((dec_oh != prev_active) && (prev_active != {(N_S+1){1'b0}})) sw.sample(1);
                prev_active <= dec_oh;
            end
            if (wr_cnt == 5'd16) wf.sample(1);
        end
    end
endmodule

// ---- binds ----
bind axi_interconnect axi_cov_top #(.ADDR_W(ADDR_W), .MID_W(MID_W), .N_M(N_M), .N_S(N_S)) u_cov_top (
    .aclk(aclk), .aresetn(aresetn),
    .m_awid(m_awid), .m_awaddr(m_awaddr), .m_awlen(m_awlen), .m_awsize(m_awsize), .m_awburst(m_awburst),
    .m_awvalid(m_awvalid), .m_awready(m_awready),
    .m_arid(m_arid), .m_araddr(m_araddr), .m_arlen(m_arlen), .m_arsize(m_arsize), .m_arburst(m_arburst),
    .m_arvalid(m_arvalid), .m_arready(m_arready),
    .m_bid(m_bid), .m_bresp(m_bresp), .m_bvalid(m_bvalid), .m_bready(m_bready),
    .m_rid(m_rid), .m_rresp(m_rresp), .m_rlast(m_rlast), .m_rvalid(m_rvalid), .m_rready(m_rready),
    .m_wvalid(m_wvalid), .m_wready(m_wready)
);
bind axi_mst_rd axi_cov_mrd #(.N_S(N_S)) u_cov (
    .aclk(aclk), .aresetn(aresetn),
    .m_arvalid(m_arvalid), .id_busy_other(id_busy_other), .ar_fire(ar_fire),
    .same_target((rd_cnt[ar_id] != 5'd0) && (rd_tgt_oh[ar_id] == dec_oh)),
    .rd_total(rd_total)
);
bind axi_mst_wr axi_cov_mwr #(.N_S(N_S)) u_cov (
    .aclk(aclk), .aresetn(aresetn), .aw_fire(aw_fire), .dec_oh(dec_oh), .wr_cnt(wr_cnt)
);

// -----------------------------------------------------------------------------
// tb_axi_top -- verification top for axi_interconnect.
//
// Components:
//   * DUT (axi_interconnect), 4 behavioral slave models, internal err target.
//   * Per-master BFM: independent AW/W/AR channel processes fed by txn queues,
//     so writes/reads can be outstanding and pipelined.
//   * Independent reference scoreboard: decodes target, mirrors a golden memory
//     from observed master writes, and checks every B/R for response code, data,
//     burst beat count (RLAST/last B after WLAST), id round-trip, per-id read
//     ordering, and absence of spurious responses.
//
// Stimulus discipline: each master owns a disjoint address window in every slave
// (addr[11:10]==master), so there are no cross-master same-address races and the
// golden memory is deterministic. DECERR is exercised via unmapped addresses.
// -----------------------------------------------------------------------------
`timescale 1ns/1ps
module tb_axi_top;
    localparam ADDR_W = 32, DATA_W = 128, MID_W = 4, MAX_OT = 16;
    localparam N_M = 4, N_S = 4, SID_W = 6, STRB_W = DATA_W/8;
    localparam OKAY = 2'b00, DECERR = 2'b11;
    localparam ERR_TGT = N_S;  // internal error target index

    integer errors;
    integer n_b_checked, n_r_checked;

    reg aclk, aresetn;
    initial aclk = 0;
    always #5 aclk = ~aclk;

    // transaction lifecycle counters (race-free idleness: each element written
    // by exactly one process -> no flicker while a txn is held inside a driver)
    int wpush [N_M]; int wdone [N_M];
    int rpush [N_M]; int rdone [N_M];
    bit force_block = 1'b0;  // when set, hold B/R READY low to build up outstanding to MAX_OT

    // ---------------- master-side signals ----------------
    reg  [N_M*MID_W-1:0]  m_awid;  reg [N_M*ADDR_W-1:0] m_awaddr;
    reg  [N_M*8-1:0]      m_awlen; reg [N_M*3-1:0] m_awsize; reg [N_M*2-1:0] m_awburst;
    reg  [N_M-1:0]        m_awvalid; wire [N_M-1:0] m_awready;
    reg  [N_M*DATA_W-1:0] m_wdata; reg [N_M*STRB_W-1:0] m_wstrb;
    reg  [N_M-1:0]        m_wlast, m_wvalid; wire [N_M-1:0] m_wready;
    wire [N_M*MID_W-1:0]  m_bid; wire [N_M*2-1:0] m_bresp; wire [N_M-1:0] m_bvalid;
    reg  [N_M-1:0]        m_bready;
    reg  [N_M*MID_W-1:0]  m_arid; reg [N_M*ADDR_W-1:0] m_araddr;
    reg  [N_M*8-1:0]      m_arlen; reg [N_M*3-1:0] m_arsize; reg [N_M*2-1:0] m_arburst;
    reg  [N_M-1:0]        m_arvalid; wire [N_M-1:0] m_arready;
    wire [N_M*MID_W-1:0]  m_rid; wire [N_M*DATA_W-1:0] m_rdata; wire [N_M*2-1:0] m_rresp;
    wire [N_M-1:0]        m_rlast, m_rvalid; reg [N_M-1:0] m_rready;

    // ---------------- slave-side signals ----------------
    wire [N_S*SID_W-1:0]  s_awid; wire [N_S*ADDR_W-1:0] s_awaddr;
    wire [N_S*8-1:0]      s_awlen; wire [N_S*3-1:0] s_awsize; wire [N_S*2-1:0] s_awburst;
    wire [N_S-1:0]        s_awvalid; wire [N_S-1:0] s_awready;
    wire [N_S*DATA_W-1:0] s_wdata; wire [N_S*STRB_W-1:0] s_wstrb;
    wire [N_S-1:0]        s_wlast, s_wvalid; wire [N_S-1:0] s_wready;
    wire [N_S*SID_W-1:0]  s_bid; wire [N_S*2-1:0] s_bresp; wire [N_S-1:0] s_bvalid;
    wire [N_S-1:0]        s_bready;
    wire [N_S*SID_W-1:0]  s_arid; wire [N_S*ADDR_W-1:0] s_araddr;
    wire [N_S*8-1:0]      s_arlen; wire [N_S*3-1:0] s_arsize; wire [N_S*2-1:0] s_arburst;
    wire [N_S-1:0]        s_arvalid; wire [N_S-1:0] s_arready;
    wire [N_S*SID_W-1:0]  s_rid; wire [N_S*DATA_W-1:0] s_rdata; wire [N_S*2-1:0] s_rresp;
    wire [N_S-1:0]        s_rlast, s_rvalid; wire [N_S-1:0] s_rready;

    axi_interconnect #(.ADDR_W(ADDR_W), .DATA_W(DATA_W), .MID_W(MID_W), .MAX_OT(MAX_OT)) dut (
        .aclk(aclk), .aresetn(aresetn),
        .m_awid(m_awid), .m_awaddr(m_awaddr), .m_awlen(m_awlen), .m_awsize(m_awsize),
        .m_awburst(m_awburst), .m_awvalid(m_awvalid), .m_awready(m_awready),
        .m_wdata(m_wdata), .m_wstrb(m_wstrb), .m_wlast(m_wlast), .m_wvalid(m_wvalid), .m_wready(m_wready),
        .m_bid(m_bid), .m_bresp(m_bresp), .m_bvalid(m_bvalid), .m_bready(m_bready),
        .m_arid(m_arid), .m_araddr(m_araddr), .m_arlen(m_arlen), .m_arsize(m_arsize),
        .m_arburst(m_arburst), .m_arvalid(m_arvalid), .m_arready(m_arready),
        .m_rid(m_rid), .m_rdata(m_rdata), .m_rresp(m_rresp), .m_rlast(m_rlast),
        .m_rvalid(m_rvalid), .m_rready(m_rready),
        .s_awid(s_awid), .s_awaddr(s_awaddr), .s_awlen(s_awlen), .s_awsize(s_awsize),
        .s_awburst(s_awburst), .s_awvalid(s_awvalid), .s_awready(s_awready),
        .s_wdata(s_wdata), .s_wstrb(s_wstrb), .s_wlast(s_wlast), .s_wvalid(s_wvalid), .s_wready(s_wready),
        .s_bid(s_bid), .s_bresp(s_bresp), .s_bvalid(s_bvalid), .s_bready(s_bready),
        .s_arid(s_arid), .s_araddr(s_araddr), .s_arlen(s_arlen), .s_arsize(s_arsize),
        .s_arburst(s_arburst), .s_arvalid(s_arvalid), .s_arready(s_arready),
        .s_rid(s_rid), .s_rdata(s_rdata), .s_rresp(s_rresp), .s_rlast(s_rlast),
        .s_rvalid(s_rvalid), .s_rready(s_rready)
    );

    // ---------------- slave models ----------------
    genvar gs;
    generate
        for (gs = 0; gs < N_S; gs = gs + 1) begin : g_slv
            axi_slave_model #(.ADDR_W(ADDR_W), .DATA_W(DATA_W), .SID_W(SID_W), .STALL(1)) u_slv (
                .aclk(aclk), .aresetn(aresetn),
                .s_arid(s_arid[gs*SID_W +: SID_W]), .s_araddr(s_araddr[gs*ADDR_W +: ADDR_W]),
                .s_arlen(s_arlen[gs*8 +: 8]), .s_arsize(s_arsize[gs*3 +: 3]),
                .s_arburst(s_arburst[gs*2 +: 2]), .s_arvalid(s_arvalid[gs]), .s_arready(s_arready[gs]),
                .s_rid(s_rid[gs*SID_W +: SID_W]), .s_rdata(s_rdata[gs*DATA_W +: DATA_W]),
                .s_rresp(s_rresp[gs*2 +: 2]), .s_rlast(s_rlast[gs]), .s_rvalid(s_rvalid[gs]),
                .s_rready(s_rready[gs]),
                .s_awid(s_awid[gs*SID_W +: SID_W]), .s_awaddr(s_awaddr[gs*ADDR_W +: ADDR_W]),
                .s_awlen(s_awlen[gs*8 +: 8]), .s_awsize(s_awsize[gs*3 +: 3]),
                .s_awburst(s_awburst[gs*2 +: 2]), .s_awvalid(s_awvalid[gs]), .s_awready(s_awready[gs]),
                .s_wdata(s_wdata[gs*DATA_W +: DATA_W]), .s_wstrb(s_wstrb[gs*STRB_W +: STRB_W]),
                .s_wlast(s_wlast[gs]), .s_wvalid(s_wvalid[gs]), .s_wready(s_wready[gs]),
                .s_bid(s_bid[gs*SID_W +: SID_W]), .s_bresp(s_bresp[gs*2 +: 2]),
                .s_bvalid(s_bvalid[gs]), .s_bready(s_bready[gs])
            );
        end
    endgenerate

    // ---------------- address decode (reference) ----------------
    function automatic int decode_tgt(input [ADDR_W-1:0] a);
        if (a[31:24] <= 8'h03) return a[31:24];
        else return ERR_TGT;
    endfunction

    // ---------------- golden memory ----------------
    logic [DATA_W-1:0] gold [int];   // key = tgt*2**24 + word
    bit                gwr  [int];
    function automatic int gkey(input int tgt, input [ADDR_W-1:0] a);
        return tgt*(1<<24) + (a >> 4);
    endfunction

    // ---------------- reference command type ----------------
    typedef struct packed {
        logic [MID_W-1:0]  id;
        logic [2:0]        tgt;
        logic              mapped;
        logic [ADDR_W-1:0] addr;
        logic [7:0]        len;
        logic [7:0]        beat;
        logic [2:0]        size;
        logic [1:0]        burst;
    } cmd_t;

    cmd_t b_expect [N_M][$];           // per master, awaiting B (issue order)
    cmd_t w_track  [N_M][$];           // per master, awaiting W beats (issue order)
    cmd_t rd_track [N_M][16][$];       // per master, per id, awaiting R (issue order)

    // ---------------- observe master AW/W (writes) ----------------
    genvar gm;
    generate
        for (gm = 0; gm < N_M; gm = gm + 1) begin : g_obs
            // AW accept -> record write command for W tracking and B expectation
            always @(posedge aclk) if (aresetn) begin
                if (m_awvalid[gm] && m_awready[gm]) begin
                    cmd_t c;
                    c.id     = m_awid[gm*MID_W +: MID_W];
                    c.tgt    = decode_tgt(m_awaddr[gm*ADDR_W +: ADDR_W]);
                    c.mapped = (c.tgt != ERR_TGT);
                    c.addr   = m_awaddr[gm*ADDR_W +: ADDR_W];
                    c.len    = m_awlen[gm*8 +: 8];
                    c.beat   = 0;
                    c.size   = m_awsize[gm*3 +: 3];
                    c.burst  = m_awburst[gm*2 +: 2];
                    w_track[gm].push_back(c);
                    b_expect[gm].push_back(c);
                end
                // W beat -> apply to golden (head of w_track)
                if (m_wvalid[gm] && m_wready[gm]) begin
                    if (w_track[gm].size() == 0) begin
                        $display("[FAIL] m%0d W beat with no tracked AW @%0t", gm, $time);
                        errors++;
                    end else begin
                        cmd_t c; int k, i; logic [DATA_W-1:0] d;
                        c = w_track[gm][0];
                        if (c.mapped && c.size == 3'd4 && c.burst == 2'b01) begin
                            k = gkey(c.tgt, c.addr + (c.beat << 4));
                            d = gwr.exists(k) ? gold[k] : '0;
                            for (i = 0; i < STRB_W; i = i + 1)
                                if (m_wstrb[gm*STRB_W + i]) d[i*8 +: 8] = m_wdata[gm*DATA_W + i*8 +: 8];
                            gold[k] = d; gwr[k] = 1'b1;
                        end
                        if (m_wlast[gm]) w_track[gm].delete(0);
                        else w_track[gm][0].beat = c.beat + 1;
                    end
                end
            end
            // B handshake -> check
            always @(posedge aclk) if (aresetn) begin
                if (m_bvalid[gm] && m_bready[gm]) begin
                    if (b_expect[gm].size() == 0) begin
                        $display("[FAIL] m%0d spurious B @%0t", gm, $time); errors++;
                    end else begin
                        cmd_t c; logic [1:0] exp;
                        c = b_expect[gm].pop_front();
                        exp = c.mapped ? OKAY : DECERR;
                        if (m_bresp[gm*2 +: 2] !== exp) begin
                            $display("[FAIL] m%0d B resp got %b exp %b (tgt %0d) @%0t",
                                     gm, m_bresp[gm*2 +: 2], exp, c.tgt, $time); errors++;
                        end
                        if (m_bid[gm*MID_W +: MID_W] !== c.id) begin
                            $display("[FAIL] m%0d B id got %h exp %h @%0t",
                                     gm, m_bid[gm*MID_W +: MID_W], c.id, $time); errors++;
                        end
                        n_b_checked++; wdone[gm] = wdone[gm] + 1;
                    end
                end
            end
            // AR accept -> record read command per id
            always @(posedge aclk) if (aresetn) begin
                if (m_arvalid[gm] && m_arready[gm]) begin
                    cmd_t c; int id;
                    id       = m_arid[gm*MID_W +: MID_W];
                    c.id     = id;
                    c.tgt    = decode_tgt(m_araddr[gm*ADDR_W +: ADDR_W]);
                    c.mapped = (c.tgt != ERR_TGT);
                    c.addr   = m_araddr[gm*ADDR_W +: ADDR_W];
                    c.len    = m_arlen[gm*8 +: 8];
                    c.beat   = 0;
                    c.size   = m_arsize[gm*3 +: 3];
                    c.burst  = m_arburst[gm*2 +: 2];
                    rd_track[gm][id].push_back(c);
                end
                // R beat -> check
                if (m_rvalid[gm] && m_rready[gm]) begin
                    int id; cmd_t c; logic [1:0] exp; int k; logic [DATA_W-1:0] expd;
                    id = m_rid[gm*MID_W +: MID_W];
                    if (rd_track[gm][id].size() == 0) begin
                        $display("[FAIL] m%0d spurious R id %0d @%0t", gm, id, $time); errors++;
                    end else begin
                        c = rd_track[gm][id][0];
                        exp = c.mapped ? OKAY : DECERR;
                        if (m_rresp[gm*2 +: 2] !== exp) begin
                            $display("[FAIL] m%0d R resp got %b exp %b (tgt %0d) @%0t",
                                     gm, m_rresp[gm*2 +: 2], exp, c.tgt, $time); errors++;
                        end
                        if (!c.mapped) begin
                            if (m_rdata[gm*DATA_W +: DATA_W] !== {DATA_W{1'b0}}) begin
                                $display("[FAIL] m%0d DECERR R data nonzero %h @%0t",
                                         gm, m_rdata[gm*DATA_W +: DATA_W], $time); errors++;
                            end
                        end else if (c.size == 3'd4 && c.burst == 2'b01) begin
                            k = gkey(c.tgt, c.addr + (c.beat << 4));
                            if (gwr.exists(k)) begin
                                expd = gold[k];
                                if (m_rdata[gm*DATA_W +: DATA_W] !== expd) begin
                                    $display("[FAIL] m%0d R data beat %0d got %h exp %h @%0t",
                                             gm, c.beat, m_rdata[gm*DATA_W +: DATA_W], expd, $time);
                                    errors++;
                                end
                            end
                        end
                        if (m_rlast[gm] !== (c.beat == c.len)) begin
                            $display("[FAIL] m%0d R last=%b beat %0d len %0d @%0t",
                                     gm, m_rlast[gm], c.beat, c.len, $time); errors++;
                        end
                        if (m_rlast[gm]) begin rd_track[gm][id].delete(0); rdone[gm] = rdone[gm] + 1; end
                        else rd_track[gm][id][0].beat = c.beat + 1;
                        n_r_checked++;
                    end
                end
            end
        end
    endgenerate

    // ---------------- per-master BFM channel queues ----------------
    typedef struct {
        bit [ADDR_W-1:0] addr; bit [MID_W-1:0] id; bit [7:0] len; bit [1:0] burst;
        bit [2:0] size; bit [STRB_W-1:0] strb; bit [31:0] seed;
    } wtxn_t;
    typedef struct { bit [ADDR_W-1:0] addr; bit [MID_W-1:0] id; bit [7:0] len; bit [1:0] burst; bit [2:0] size; } rtxn_t;

    wtxn_t aw_q [N_M][$];   // pending AW
    wtxn_t wd_q [N_M][$];   // pending W (after AW accepted)
    rtxn_t ar_q [N_M][$];

    function automatic [DATA_W-1:0] wdat(input [31:0] seed, input int beat);
        return {seed ^ 32'hAAAA0000, seed + beat, seed ^ 32'h5555, seed + (beat<<8)};
    endfunction

    // per-master channel drivers
    generate
        for (gm = 0; gm < N_M; gm = gm + 1) begin : g_bfm
            // AW driver
            initial begin : aw_drv
                wtxn_t t; int b;
                m_awvalid[gm] = 0; m_awid[gm*MID_W +: MID_W]=0; m_awaddr[gm*ADDR_W +: ADDR_W]=0;
                m_awlen[gm*8 +: 8]=0; m_awsize[gm*3 +: 3]=3'd4; m_awburst[gm*2 +: 2]=2'b01;
                @(posedge aresetn);
                forever begin
                    if (aw_q[gm].size() == 0) @(posedge aclk);
                    else begin
                        t = aw_q[gm].pop_front();
                        @(negedge aclk);
                        m_awid[gm*MID_W +: MID_W] = t.id;
                        m_awaddr[gm*ADDR_W +: ADDR_W] = t.addr;
                        m_awlen[gm*8 +: 8] = t.len;
                        m_awburst[gm*2 +: 2] = t.burst;
                        m_awsize[gm*3 +: 3] = t.size;
                        m_awvalid[gm] = 1'b1;
                        @(posedge aclk); while (!m_awready[gm]) @(posedge aclk);
                        @(negedge aclk); m_awvalid[gm] = 1'b0;
                        wd_q[gm].push_back(t);   // release W after AW accepted
                    end
                end
            end
            // W driver
            initial begin : w_drv
                wtxn_t t; int b;
                m_wvalid[gm]=0; m_wlast[gm]=0; m_wdata[gm*DATA_W +: DATA_W]=0;
                m_wstrb[gm*STRB_W +: STRB_W]={STRB_W{1'b1}};
                @(posedge aresetn);
                forever begin
                    if (wd_q[gm].size() == 0) @(posedge aclk);
                    else begin
                        t = wd_q[gm].pop_front();
                        for (b = 0; b <= t.len; b = b + 1) begin
                            @(negedge aclk);
                            m_wdata[gm*DATA_W +: DATA_W] = wdat(t.seed, b);
                            m_wstrb[gm*STRB_W +: STRB_W] = t.strb;
                            m_wlast[gm] = (b == t.len);
                            m_wvalid[gm] = 1'b1;
                            @(posedge aclk); while (!m_wready[gm]) @(posedge aclk);
                            @(negedge aclk); m_wvalid[gm]=0; m_wlast[gm]=0;
                        end
                    end
                end
            end
            // AR driver
            initial begin : ar_drv
                rtxn_t t;
                m_arvalid[gm]=0; m_arid[gm*MID_W +: MID_W]=0; m_araddr[gm*ADDR_W +: ADDR_W]=0;
                m_arlen[gm*8 +: 8]=0; m_arsize[gm*3 +: 3]=3'd4; m_arburst[gm*2 +: 2]=2'b01;
                @(posedge aresetn);
                forever begin
                    if (ar_q[gm].size() == 0) @(posedge aclk);
                    else begin
                        t = ar_q[gm].pop_front();
                        @(negedge aclk);
                        m_arid[gm*MID_W +: MID_W] = t.id;
                        m_araddr[gm*ADDR_W +: ADDR_W] = t.addr;
                        m_arlen[gm*8 +: 8] = t.len;
                        m_arburst[gm*2 +: 2] = t.burst;
                        m_arsize[gm*3 +: 3] = t.size;
                        m_arvalid[gm] = 1'b1;
                        @(posedge aclk); while (!m_arready[gm]) @(posedge aclk);
                        @(negedge aclk); m_arvalid[gm] = 1'b0;
                    end
                end
            end
            // B/R ready (random backpressure)
            initial begin
                m_bready[gm]=1'b1; m_rready[gm]=1'b1;
                @(posedge aresetn);
                forever begin
                    @(posedge aclk);
                    m_bready[gm] <= force_block ? 1'b0 : ($urandom % 5 != 0);
                    m_rready[gm] <= force_block ? 1'b0 : ($urandom % 5 != 0);
                end
            end
        end
    endgenerate

    // ---------------- helpers to enqueue + wait drain ----------------
    function automatic bit all_idle();
        int m;
        all_idle = 1;
        for (m = 0; m < N_M; m = m + 1)
            if ((wpush[m] != wdone[m]) || (rpush[m] != rdone[m])) all_idle = 0;
    endfunction

    task automatic wait_drain;
        int guard;
        guard = 0;
        while (!all_idle() && guard < 500000) begin @(posedge aclk); guard++; end
        repeat (20) @(posedge aclk);
        if (!all_idle()) begin $display("[FAIL] drain timeout (hang?)"); errors++; end
    endtask

    // master m owns addr[23:22]==m (4 MB) inside each slave region; bursts stay
    // within a single 4 KB page (sw+len <= 255) so they never cross a 4 KB / slave
    // boundary, and master windows never overlap (deterministic golden memory).
    function automatic [ADDR_W-1:0] mk_addr(input int slv, input int m, input int page, input int sw);
        return (slv << 24) | (m << 22) | (page << 12) | (sw << 4);
    endfunction
    function automatic [ADDR_W-1:0] mk_err_addr(input int m, input int page, input int sw);
        return 32'h4000_0000 | (m << 22) | (page << 12) | (sw << 4);
    endfunction

    integer seedctr;
    task automatic push_write(input int m, input logic [ADDR_W-1:0] a, input logic [MID_W-1:0] id,
                              input logic [7:0] len, input logic [2:0] size=3'd4,
                              input logic [1:0] burst=2'b01, input logic [STRB_W-1:0] strb={STRB_W{1'b1}});
        wtxn_t t; t.addr=a; t.id=id; t.len=len; t.burst=burst; t.size=size; t.strb=strb;
        t.seed=seedctr; seedctr++;
        aw_q[m].push_back(t); wpush[m] = wpush[m] + 1;
    endtask
    task automatic push_read(input int m, input logic [ADDR_W-1:0] a, input logic [MID_W-1:0] id,
                             input logic [7:0] len, input logic [2:0] size=3'd4, input logic [1:0] burst=2'b01);
        rtxn_t t; t.addr=a; t.id=id; t.len=len; t.burst=burst; t.size=size;
        ar_q[m].push_back(t); rpush[m] = rpush[m] + 1;
    endtask

    // random legal batch (write then read the same addresses)
    typedef struct { int m; bit [ADDR_W-1:0] addr; bit [3:0] id; bit [7:0] len; } btxn_t;
    btxn_t batch [$];
    task automatic gen_batch(input int count);
        int i, mm, slv, len, sw, pg; bit is_err; btxn_t b;
        batch.delete();
        for (i = 0; i < count; i = i + 1) begin
            mm     = $urandom % N_M;
            is_err = ($urandom % 5 == 0);
            len    = ($urandom % 8 == 0) ? ($urandom % 256) : ($urandom % 16);
            sw     = $urandom % (256 - len);
            pg     = $urandom % 64;
            b.m    = mm;
            b.id   = $urandom % 16;
            b.len  = len[7:0];
            if (is_err) b.addr = mk_err_addr(mm, pg, sw);
            else begin slv = $urandom % N_S; b.addr = mk_addr(slv, mm, pg, sw); end
            batch.push_back(b);
        end
    endtask
    task automatic run_writes; int i;
        for (i = 0; i < batch.size(); i = i + 1)
            push_write(batch[i].m, batch[i].addr, batch[i].id, batch[i].len);
    endtask
    task automatic run_reads; int i;
        for (i = 0; i < batch.size(); i = i + 1)
            push_read(batch[i].m, batch[i].addr, batch[i].id, batch[i].len);
    endtask

    initial begin
        int k, m, s;
        errors = 0; n_b_checked = 0; n_r_checked = 0; seedctr = 32'h1000;
        aresetn = 1'b0;
        repeat (6) @(posedge aclk);
        @(negedge aclk) aresetn = 1'b1;
        repeat (3) @(posedge aclk);

        // directed: each master writes its window in each slave, then reads back
        for (m = 0; m < N_M; m = m + 1)
            for (s = 0; s < N_S; s = s + 1)
                push_write(m, mk_addr(s, m, 0, 0), m[3:0], 8'd3);
        wait_drain();
        for (m = 0; m < N_M; m = m + 1)
            for (s = 0; s < N_S; s = s + 1)
                push_read(m, mk_addr(s, m, 0, 0), m[3:0], 8'd3);
        wait_drain();

        // directed: unmapped read + write -> DECERR
        for (m = 0; m < N_M; m = m + 1) begin
            push_read (m, mk_err_addr(m, 0, 0), 4'd7, 8'd2);
            push_write(m, mk_err_addr(m, 0, 0), 4'd2, 8'd1);
        end
        wait_drain();

        // directed: burst-type x length x size coverage (structural pages 32+)
        begin int sz;
            for (sz = 0; sz <= 4; sz = sz + 1) begin
                push_write(0, mk_addr(0,0,32+sz,0), 4'd1, 8'd0,   sz[2:0], 2'b01);
                push_write(0, mk_addr(0,0,33+sz,0), 4'd1, 8'd1,   sz[2:0], 2'b01);
                push_write(1, mk_addr(1,1,32+sz,0), 4'd1, 8'd15,  sz[2:0], 2'b01);
                push_write(1, mk_addr(1,1,40+sz,0), 4'd1, 8'd255, sz[2:0], 2'b01);
                push_write(2, mk_addr(2,2,32+sz,0), 4'd1, 8'd1,   sz[2:0], 2'b10);
                push_write(2, mk_addr(2,2,33+sz,0), 4'd1, 8'd3,   sz[2:0], 2'b10);
                push_write(3, mk_addr(3,3,32+sz,0), 4'd1, 8'd7,   sz[2:0], 2'b10);
                push_write(3, mk_addr(3,3,40+sz,0), 4'd1, 8'd15,  sz[2:0], 2'b10);
            end
            wait_drain();
            for (sz = 0; sz <= 4; sz = sz + 1) begin
                push_read (0, mk_addr(0,0,32+sz,0), 4'd1, 8'd0,   sz[2:0], 2'b01);
                push_read (0, mk_addr(0,0,33+sz,0), 4'd1, 8'd1,   sz[2:0], 2'b01);
                push_read (1, mk_addr(1,1,32+sz,0), 4'd1, 8'd15,  sz[2:0], 2'b01);
                push_read (1, mk_addr(1,1,40+sz,0), 4'd1, 8'd255, sz[2:0], 2'b01);
                push_read (2, mk_addr(2,2,32+sz,0), 4'd1, 8'd1,   sz[2:0], 2'b10);
                push_read (2, mk_addr(2,2,33+sz,0), 4'd1, 8'd3,   sz[2:0], 2'b10);
                push_read (3, mk_addr(3,3,32+sz,0), 4'd1, 8'd7,   sz[2:0], 2'b10);
                push_read (3, mk_addr(3,3,40+sz,0), 4'd1, 8'd15,  sz[2:0], 2'b10);
            end
            wait_drain();
        end

        // directed: 4 masters contend for ONE slave (concurrency 2/3/4)
        begin int mm;
            for (mm = 0; mm < N_M; mm = mm + 1) push_write(mm, mk_addr(1, mm, 0, mm), mm[3:0], 8'd7);
            wait_drain();
            for (mm = 0; mm < N_M; mm = mm + 1) push_read (mm, mk_addr(1, mm, 0, mm), mm[3:0], 8'd7);
            wait_drain();
        end

        // directed: same-id interlock (page 1 unwritten -> structural) + active-slave switch
        begin
            push_read (0, mk_addr(0,0,1,0), 4'd5, 8'd3);
            push_read (0, mk_addr(0,0,1,4), 4'd5, 8'd3);   // same id, same slave -> concurrent
            push_read (0, mk_addr(1,0,1,0), 4'd5, 8'd1);   // same id, different slave -> interlock
            wait_drain();
            push_write(1, mk_addr(0,1,1,0), 4'd6, 8'd1);
            push_write(1, mk_addr(2,1,1,0), 4'd6, 8'd1);   // active-slave switch (S0 -> S2)
            wait_drain();
        end

        // directed: outstanding full (> MAX_OT to one slave, single id)
        begin int i, mm;
            // reads: block R, fill each master's read outstanding to MAX_OT (rd_total==16)
            force_block = 1'b1;
            for (mm = 0; mm < N_M; mm = mm + 1)
                for (i = 0; i < 18; i = i + 1) push_read(mm, mk_addr(mm, mm, 2, i), 4'd0, 8'd1);
            repeat (400) @(posedge aclk);
            force_block = 1'b0;
            wait_drain();
            // writes: block B, fill each master's write outstanding to MAX_OT (wr_cnt==16)
            force_block = 1'b1;
            for (mm = 0; mm < N_M; mm = mm + 1)
                for (i = 0; i < 18; i = i + 1) push_write(mm, mk_addr(mm, mm, 2, i), 4'd0, 8'd1);
            repeat (400) @(posedge aclk);
            force_block = 1'b0;
            wait_drain();
        end

        // directed: full-width INCR with partial strobe (data-checked); drain W before R
        begin
            push_write(0, mk_addr(0,0,3,0), 4'd2, 8'd0, 3'd4, 2'b01, 16'h00FF);
            wait_drain();
            push_read (0, mk_addr(0,0,3,0), 4'd2, 8'd0);
            wait_drain();
        end

        // directed: fill error-slave AR/AW queues (force_block + many unmapped accesses)
        begin int i, mm;
            force_block = 1'b1;
            for (mm = 0; mm < N_M; mm = mm + 1)
                for (i = 0; i < 18; i = i + 1) push_read(mm, mk_err_addr(mm, 0, i), 4'd1, 8'd1);
            repeat (400) @(posedge aclk);
            force_block = 1'b0;
            wait_drain();
            force_block = 1'b1;
            for (mm = 0; mm < N_M; mm = mm + 1)
                for (i = 0; i < 18; i = i + 1) push_write(mm, mk_err_addr(mm, 0, i), 4'd1, 8'd1);
            repeat (400) @(posedge aclk);
            force_block = 1'b0;
            wait_drain();
        end

        // phased random regression
        for (k = 0; k < 20; k = k + 1) begin
            gen_batch(60);
            run_writes(); wait_drain();
            run_reads();  wait_drain();
        end

        repeat (20) @(posedge aclk);
        $display("CHECKED b=%0d r=%0d", n_b_checked, n_r_checked);
        if (errors == 0) $display("TB_AXI_TOP: PASS");
        else             $display("TB_AXI_TOP: FAIL (%0d errors)", errors);
        $finish;
    end

    // global watchdog
    initial begin
        #20_000_000;
        $display("[FAIL] global watchdog timeout"); 
        $display("TB_AXI_TOP: FAIL (watchdog)");
        $finish;
    end

    // FSDB dump for `make vcs` (DUMP defined) -> feeds the offline waveform review
`ifdef DUMP
    initial begin
        string fsdb_name;
        if (!$value$plusargs("FSDB=%s", fsdb_name)) fsdb_name = "fsdb/RTL.fsdb";
        $fsdbDumpfile(fsdb_name);
        $fsdbDumpvars(0, tb_axi_top);
    end
`endif
endmodule

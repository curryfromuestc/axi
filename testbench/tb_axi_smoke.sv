// -----------------------------------------------------------------------------
// Integration smoke test for axi_interconnect.
// Simple in-order single-outstanding behavioral slaves + directed transactions.
// Validates: mapped read/write data path, DECERR on unmapped, burst beat counts,
// id round-trip, and cross-slave concurrency. Not exhaustive (see full TB).
// -----------------------------------------------------------------------------
`timescale 1ns/1ps
module tb_axi_smoke;
    localparam ADDR_W = 32, DATA_W = 128, MID_W = 4, MAX_OT = 16;
    localparam N_M = 4, N_S = 4, SID_W = 6, STRB_W = DATA_W/8;
    localparam OKAY = 2'b00, DECERR = 2'b11;

    reg aclk, aresetn;
    integer errors = 0;

    // ---- master-side signals ----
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

    // ---- slave-side signals ----
    wire [N_S*SID_W-1:0]  s_awid; wire [N_S*ADDR_W-1:0] s_awaddr;
    wire [N_S*8-1:0]      s_awlen; wire [N_S*3-1:0] s_awsize; wire [N_S*2-1:0] s_awburst;
    wire [N_S-1:0]        s_awvalid; reg [N_S-1:0] s_awready;
    wire [N_S*DATA_W-1:0] s_wdata; wire [N_S*STRB_W-1:0] s_wstrb;
    wire [N_S-1:0]        s_wlast, s_wvalid; reg [N_S-1:0] s_wready;
    reg  [N_S*SID_W-1:0]  s_bid; reg [N_S*2-1:0] s_bresp; reg [N_S-1:0] s_bvalid;
    wire [N_S-1:0]        s_bready;
    wire [N_S*SID_W-1:0]  s_arid; wire [N_S*ADDR_W-1:0] s_araddr;
    wire [N_S*8-1:0]      s_arlen; wire [N_S*3-1:0] s_arsize; wire [N_S*2-1:0] s_arburst;
    wire [N_S-1:0]        s_arvalid; reg [N_S-1:0] s_arready;
    reg  [N_S*SID_W-1:0]  s_rid; reg [N_S*DATA_W-1:0] s_rdata; reg [N_S*2-1:0] s_rresp;
    reg  [N_S-1:0]        s_rlast, s_rvalid; wire [N_S-1:0] s_rready;

    axi_interconnect #(
        .ADDR_W(ADDR_W), .DATA_W(DATA_W), .MID_W(MID_W), .MAX_OT(MAX_OT)
    ) dut (
        .aclk(aclk), .aresetn(aresetn),
        .m_awid(m_awid), .m_awaddr(m_awaddr), .m_awlen(m_awlen), .m_awsize(m_awsize),
        .m_awburst(m_awburst), .m_awvalid(m_awvalid), .m_awready(m_awready),
        .m_wdata(m_wdata), .m_wstrb(m_wstrb), .m_wlast(m_wlast), .m_wvalid(m_wvalid),
        .m_wready(m_wready),
        .m_bid(m_bid), .m_bresp(m_bresp), .m_bvalid(m_bvalid), .m_bready(m_bready),
        .m_arid(m_arid), .m_araddr(m_araddr), .m_arlen(m_arlen), .m_arsize(m_arsize),
        .m_arburst(m_arburst), .m_arvalid(m_arvalid), .m_arready(m_arready),
        .m_rid(m_rid), .m_rdata(m_rdata), .m_rresp(m_rresp), .m_rlast(m_rlast),
        .m_rvalid(m_rvalid), .m_rready(m_rready),
        .s_awid(s_awid), .s_awaddr(s_awaddr), .s_awlen(s_awlen), .s_awsize(s_awsize),
        .s_awburst(s_awburst), .s_awvalid(s_awvalid), .s_awready(s_awready),
        .s_wdata(s_wdata), .s_wstrb(s_wstrb), .s_wlast(s_wlast), .s_wvalid(s_wvalid),
        .s_wready(s_wready),
        .s_bid(s_bid), .s_bresp(s_bresp), .s_bvalid(s_bvalid), .s_bready(s_bready),
        .s_arid(s_arid), .s_araddr(s_araddr), .s_arlen(s_arlen), .s_arsize(s_arsize),
        .s_arburst(s_arburst), .s_arvalid(s_arvalid), .s_arready(s_arready),
        .s_rid(s_rid), .s_rdata(s_rdata), .s_rresp(s_rresp), .s_rlast(s_rlast),
        .s_rvalid(s_rvalid), .s_rready(s_rready)
    );

    initial aclk = 0;
    always #5 aclk = ~aclk;

    // ---------------- behavioral in-order single-outstanding slaves ----------------
    genvar gi;
    generate
        for (gi = 0; gi < N_S; gi = gi + 1) begin : g_slv
            reg [DATA_W-1:0] mem [0:1023];
            // read FSM
            reg        rd_busy; reg [SID_W-1:0] rd_id; reg [7:0] rd_len, rd_beat;
            reg [ADDR_W-1:0] rd_word;
            // write FSM
            reg [1:0]  wr_st; reg [SID_W-1:0] wr_id; reg [ADDR_W-1:0] wr_word; reg [7:0] wr_idx;

            assign s_arready[gi] = !rd_busy;
            assign s_rvalid[gi]  = rd_busy;
            assign s_rid  [gi*SID_W +: SID_W] = rd_id;
            assign s_rdata[gi*DATA_W +: DATA_W] = mem[(rd_word + rd_beat) & 10'h3FF];
            assign s_rresp[gi*2 +: 2] = OKAY;
            assign s_rlast[gi] = (rd_beat == rd_len);

            assign s_awready[gi] = (wr_st == 2'd0);
            assign s_wready [gi] = (wr_st == 2'd1);
            assign s_bvalid [gi] = (wr_st == 2'd2);
            assign s_bid   [gi*SID_W +: SID_W] = wr_id;
            assign s_bresp [gi*2 +: 2] = OKAY;

            always @(posedge aclk or negedge aresetn) begin
                if (!aresetn) begin
                    rd_busy <= 1'b0; rd_beat <= 8'd0;
                    wr_st <= 2'd0; wr_idx <= 8'd0;
                end else begin
                    // read
                    if (!rd_busy) begin
                        if (s_arvalid[gi]) begin
                            rd_busy <= 1'b1;
                            rd_id   <= s_arid [gi*SID_W +: SID_W];
                            rd_len  <= s_arlen[gi*8 +: 8];
                            rd_word <= s_araddr[gi*ADDR_W +: ADDR_W] >> 4;
                            rd_beat <= 8'd0;
                        end
                    end else if (s_rready[gi]) begin
                        if (rd_beat == rd_len) rd_busy <= 1'b0;
                        else rd_beat <= rd_beat + 8'd1;
                    end
                    // write
                    case (wr_st)
                        2'd0: if (s_awvalid[gi]) begin
                                  wr_id   <= s_awid[gi*SID_W +: SID_W];
                                  wr_word <= s_awaddr[gi*ADDR_W +: ADDR_W] >> 4;
                                  wr_idx  <= 8'd0; wr_st <= 2'd1;
                              end
                        2'd1: if (s_wvalid[gi]) begin
                                  mem[(wr_word + wr_idx) & 10'h3FF] <= s_wdata[gi*DATA_W +: DATA_W];
                                  wr_idx <= wr_idx + 8'd1;
                                  if (s_wlast[gi]) wr_st <= 2'd2;
                              end
                        2'd2: if (s_bready[gi]) wr_st <= 2'd0;
                        default: wr_st <= 2'd0;
                    endcase
                end
            end
        end
    endgenerate

    // ---------------- master drivers ----------------
    task idle_masters;
        begin
            m_awvalid=0; m_wvalid=0; m_wlast=0; m_bready={N_M{1'b1}};
            m_arvalid=0; m_rready={N_M{1'b1}};
            m_awid=0; m_awaddr=0; m_awlen=0; m_awsize=3'd4; m_awburst=2'b01;
            m_wdata=0; m_wstrb={N_M*STRB_W{1'b1}};
            m_arid=0; m_araddr=0; m_arlen=0; m_arsize=3'd4; m_arburst=2'b01;
        end
    endtask

    // single-master write burst (INCR), data = base+beat
    task do_write(input integer mm, input [ADDR_W-1:0] addr, input [MID_W-1:0] id,
                  input [7:0] len, input [31:0] base);
        integer b;
        begin
            @(negedge aclk);
            m_awid[mm*MID_W +: MID_W] = id;
            m_awaddr[mm*ADDR_W +: ADDR_W] = addr;
            m_awlen[mm*8 +: 8] = len;
            m_awvalid[mm] = 1'b1;
            @(posedge aclk); while (!m_awready[mm]) @(posedge aclk);
            @(negedge aclk); m_awvalid[mm] = 1'b0;
            for (b = 0; b <= len; b = b + 1) begin
                m_wdata[mm*DATA_W +: DATA_W] = base + b;
                m_wlast[mm] = (b == len);
                m_wvalid[mm] = 1'b1;
                @(posedge aclk); while (!m_wready[mm]) @(posedge aclk);
                @(negedge aclk); m_wvalid[mm] = 1'b0; m_wlast[mm] = 1'b0;
            end
            // wait B
            @(posedge aclk); while (!m_bvalid[mm]) @(posedge aclk);
            if (m_bresp[mm*2 +: 2] !== OKAY) begin
                $display("[FAIL] write B resp m%0d addr=%h got %b", mm, addr, m_bresp[mm*2 +: 2]);
                errors = errors + 1;
            end
            if (m_bid[mm*MID_W +: MID_W] !== id) begin
                $display("[FAIL] write B id m%0d got %h exp %h", mm, m_bid[mm*MID_W +: MID_W], id);
                errors = errors + 1;
            end
        end
    endtask

    // single-master read burst, check resp + (optionally) data, count beats
    task do_read(input integer mm, input [ADDR_W-1:0] addr, input [MID_W-1:0] id,
                 input [7:0] len, input [1:0] exp_resp, input chk_data, input [31:0] base);
        integer b; reg [1:0] rr;
        begin
            @(negedge aclk);
            m_arid[mm*MID_W +: MID_W] = id;
            m_araddr[mm*ADDR_W +: ADDR_W] = addr;
            m_arlen[mm*8 +: 8] = len;
            m_arvalid[mm] = 1'b1;
            @(posedge aclk); while (!m_arready[mm]) @(posedge aclk);
            @(negedge aclk); m_arvalid[mm] = 1'b0;
            for (b = 0; b <= len; b = b + 1) begin
                @(posedge aclk); while (!m_rvalid[mm]) @(posedge aclk);
                rr = m_rresp[mm*2 +: 2];
                if (rr !== exp_resp) begin
                    $display("[FAIL] read resp m%0d addr=%h beat %0d got %b exp %b", mm, addr, b, rr, exp_resp);
                    errors = errors + 1;
                end
                if (m_rid[mm*MID_W +: MID_W] !== id) begin
                    $display("[FAIL] read id m%0d got %h exp %h", mm, m_rid[mm*MID_W +: MID_W], id);
                    errors = errors + 1;
                end
                if (chk_data && (m_rdata[mm*DATA_W +: DATA_W] !== (base + b))) begin
                    $display("[FAIL] read data m%0d addr=%h beat %0d got %h exp %h", mm, addr, b,
                             m_rdata[mm*DATA_W +: DATA_W], base + b);
                    errors = errors + 1;
                end
                if ((m_rlast[mm] !== (b == len))) begin
                    $display("[FAIL] read last m%0d beat %0d rlast=%b", mm, b, m_rlast[mm]);
                    errors = errors + 1;
                end
                @(negedge aclk);
            end
        end
    endtask

    initial begin
        idle_masters;
        aresetn = 1'b0;
        repeat (4) @(posedge aclk);
        @(negedge aclk) aresetn = 1'b1;
        repeat (2) @(posedge aclk);

        // mapped write then read-back, S0, LEN=0
        do_write(0, 32'h0000_0000, 4'h3, 8'd0, 32'hA000);
        do_read (0, 32'h0000_0000, 4'h3, 8'd0, OKAY, 1'b1, 32'hA000);

        // mapped write then read-back, S1, LEN=3 (4-beat burst)
        do_write(1, 32'h0100_0000, 4'h5, 8'd3, 32'hB000);
        do_read (1, 32'h0100_0000, 4'h5, 8'd3, OKAY, 1'b1, 32'hB000);

        // S3 LEN=7
        do_write(2, 32'h0300_0040, 4'h1, 8'd7, 32'hC000);
        do_read (2, 32'h0300_0040, 4'h1, 8'd7, OKAY, 1'b1, 32'hC000);

        // unmapped read -> DECERR, LEN=2 (3 beats)
        do_read (3, 32'h4000_0000, 4'h7, 8'd2, DECERR, 1'b0, 32'd0);

        // unmapped write -> DECERR
        do_write_err(0, 32'h4000_0000, 4'h2, 8'd1);

        // cross-slave concurrency: M0->S0, M1->S2 at once
        fork
            do_read(0, 32'h0000_0000, 4'h3, 8'd0, OKAY, 1'b1, 32'hA000);
            do_write(1, 32'h0200_0000, 4'h6, 8'd1, 32'hD000);
        join

        repeat (5) @(posedge aclk);
        if (errors == 0) $display("SMOKE_TEST: PASS");
        else             $display("SMOKE_TEST: FAIL (%0d errors)", errors);
        $finish;
    end

    // unmapped write: expect DECERR B after WLAST swallowed
    task do_write_err(input integer mm, input [ADDR_W-1:0] addr, input [MID_W-1:0] id, input [7:0] len);
        integer b;
        begin
            @(negedge aclk);
            m_awid[mm*MID_W +: MID_W] = id; m_awaddr[mm*ADDR_W +: ADDR_W] = addr;
            m_awlen[mm*8 +: 8] = len; m_awvalid[mm] = 1'b1;
            @(posedge aclk); while (!m_awready[mm]) @(posedge aclk);
            @(negedge aclk); m_awvalid[mm] = 1'b0;
            for (b = 0; b <= len; b = b + 1) begin
                m_wdata[mm*DATA_W +: DATA_W] = b; m_wlast[mm] = (b == len); m_wvalid[mm] = 1'b1;
                @(posedge aclk); while (!m_wready[mm]) @(posedge aclk);
                @(negedge aclk); m_wvalid[mm] = 1'b0; m_wlast[mm] = 1'b0;
            end
            @(posedge aclk); while (!m_bvalid[mm]) @(posedge aclk);
            if (m_bresp[mm*2 +: 2] !== DECERR) begin
                $display("[FAIL] unmapped write resp m%0d got %b exp DECERR", mm, m_bresp[mm*2 +: 2]);
                errors = errors + 1;
            end
        end
    endtask
endmodule

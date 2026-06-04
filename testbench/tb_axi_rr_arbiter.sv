// -----------------------------------------------------------------------------
// Standalone self-checking test for axi_rr_arbiter.
// Proves: one-hot grant, full-load round-robin rotation, and bounded fairness
// (a continuously-requesting source is bypassed at most N-1 times).
// Run directly: vcs -sverilog rtl/axi_rr_arbiter.v testbench/tb_axi_rr_arbiter.sv -R
// -----------------------------------------------------------------------------
`timescale 1ns/1ps
module tb_axi_rr_arbiter;
    localparam N = 4;

    reg          aclk;
    reg          aresetn;
    reg  [N-1:0] req;
    reg          update;
    wire [N-1:0] grant;
    wire         grant_valid;

    integer errors;

    axi_rr_arbiter #(.N(N)) dut (
        .aclk(aclk), .aresetn(aresetn),
        .req(req), .update(update),
        .grant(grant), .grant_valid(grant_valid)
    );

    // 100 MHz
    initial aclk = 1'b0;
    always #5 aclk = ~aclk;

    // count set bits (one-hot check)
    function integer popcount(input [N-1:0] v);
        integer k;
        begin
            popcount = 0;
            for (k = 0; k < N; k = k + 1) popcount = popcount + v[k];
        end
    endfunction

    function integer onehot2idx(input [N-1:0] v);
        integer k;
        begin
            onehot2idx = -1;
            for (k = 0; k < N; k = k + 1) if (v[k]) onehot2idx = k;
        end
    endfunction

    integer i, g, seen_mask, gi;
    integer victim, others_since_victim, max_gap;

    task do_reset;
        begin
            aresetn = 1'b0; req = {N{1'b0}}; update = 1'b0;
            repeat (3) @(posedge aclk);
            #1 aresetn = 1'b1;
            @(posedge aclk);
        end
    endtask

    initial begin
        errors = 0;
        do_reset;

        // ---- Test 1: full load -> perfect rotation, each index once per N grants
        req = {N{1'b1}};
        update = 1'b1;
        // observe N*3 grants; within every window of N grants, all indices appear
        for (i = 0; i < 3; i = i + 1) begin
            seen_mask = 0;
            for (g = 0; g < N; g = g + 1) begin
                #1; // let combinational grant settle after edge
                if (popcount(grant) !== 1) begin
                    $display("[FAIL] grant not one-hot under full load: %b", grant);
                    errors = errors + 1;
                end
                if (grant_valid !== 1'b1) begin
                    $display("[FAIL] grant_valid low while req=%b", req);
                    errors = errors + 1;
                end
                seen_mask = seen_mask | grant;
                @(posedge aclk);
            end
            if (seen_mask !== {N{1'b1}}) begin
                $display("[FAIL] window did not cover all sources: seen=%b", seen_mask);
                errors = errors + 1;
            end
        end

        // ---- Test 2: no request -> no grant
        req = {N{1'b0}}; update = 1'b0;
        @(posedge aclk); #1;
        if (grant_valid !== 1'b0 || grant !== {N{1'b0}}) begin
            $display("[FAIL] grant asserted with no request: gv=%b g=%b", grant_valid, grant);
            errors = errors + 1;
        end

        // ---- Test 3: bounded fairness for a continuous victim amid noise
        do_reset;
        victim = 2;
        others_since_victim = 0;
        max_gap = 0;
        update = 1'b1;
        for (i = 0; i < 400; i = i + 1) begin
            // victim always requests; others pseudo-randomly request
            req = ($random & ((1<<N)-1)) | (1 << victim);
            #1;
            if (grant_valid) begin
                if (popcount(grant) !== 1) begin
                    $display("[FAIL] grant not one-hot: %b", grant);
                    errors = errors + 1;
                end
                // granted source must have been requesting
                if ((grant & req) !== grant) begin
                    $display("[FAIL] granted a non-requesting source: g=%b req=%b", grant, req);
                    errors = errors + 1;
                end
                gi = onehot2idx(grant);
                if (gi == victim) begin
                    if (others_since_victim > max_gap) max_gap = others_since_victim;
                    others_since_victim = 0;
                end else begin
                    others_since_victim = others_since_victim + 1;
                end
            end
            @(posedge aclk);
        end
        if (max_gap > (N-1)) begin
            $display("[FAIL] fairness violated: victim bypassed %0d times (> %0d)", max_gap, N-1);
            errors = errors + 1;
        end else begin
            $display("[INFO] max victim bypass gap = %0d (<= %0d)", max_gap, N-1);
        end

        if (errors == 0)
            $display("ARBITER_TEST: PASS");
        else
            $display("ARBITER_TEST: FAIL (%0d errors)", errors);
        $finish;
    end
endmodule

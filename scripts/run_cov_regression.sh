#!/usr/bin/env bash
# -----------------------------------------------------------------------------
# Reproducible constrained-random coverage regression for axi_interconnect.
#
# Seed manifest (recorded for reproducibility):
#   main regression (tb_axi_top)      : seeds 1 2 3 4 5
#   standalone arbiter (tb_arbiter)   : seeds 1 2 3
#   standalone decoder (tb_decoder)   : seed  1
#
# Each main-regression seed runs the full directed boundary suite plus a phased
# constrained-random mix; the standalone runs fill the parameterized arbiter and
# the combinational decoder. Coverage from all runs is merged with urg.
#
# Result targets (DUT modules): functional 100%, line 100%, condition >= 95%.
# Run after `source /home/public/eda.rc`.  Tools execute via the proot compat env.
# -----------------------------------------------------------------------------
set -euo pipefail
cd "$(dirname "$0")/.."

RUN="/home/public/app/synopsys/compat/bin/snps-centos7"
CM="-cm line+cond+fsm"
MAIN_SEEDS="1 2 3 4 5"
ARB_SEEDS="1 2 3"
DEC_SEEDS="1"

mkdir -p log/sim
rm -rf csrc simv_cov* simv_arb* simv_dec* urgText

echo "== compile main regression =="
vcs -full64 -sverilog +v2k $CM ./tsk/timescale.v -f rtl/frontend_file.list \
    testbench/axi_slave_model.sv testbench/tb_axi_top.sv \
    testbench/axi_sva.sv testbench/axi_coverage.sv \
    -top tb_axi_top -o simv_cov -l log/sim/cov_compile.log >/dev/null

echo "== run main regression seeds: $MAIN_SEEDS =="
for sd in $MAIN_SEEDS; do
    $RUN ./simv_cov $CM -cm_name s$sd +ntb_random_seed=$sd 2>&1 | grep -E 'TB_AXI_TOP|\[FAIL\]'
done

echo "== compile + run standalone arbiter seeds: $ARB_SEEDS =="
vcs -full64 -sverilog -timescale=1ns/1ps $CM rtl/axi_rr_arbiter.v \
    testbench/tb_axi_rr_arbiter.sv -o simv_arb -l log/sim/arb_compile.log >/dev/null
for sd in $ARB_SEEDS; do
    $RUN ./simv_arb $CM -cm_name a$sd +ntb_random_seed=$sd 2>&1 | grep -E 'ARBITER_TEST'
done

echo "== compile + run standalone decoder seeds: $DEC_SEEDS =="
vcs -full64 -sverilog -timescale=1ns/1ps $CM rtl/axi_addr_decoder.v \
    testbench/tb_axi_addr_decoder.sv -o simv_dec -l log/sim/dec_compile.log >/dev/null
for sd in $DEC_SEEDS; do
    $RUN ./simv_dec $CM -cm_name d$sd +ntb_random_seed=$sd 2>&1 | grep -E 'DECODER_TEST'
done

echo "== merge coverage =="
urg -dir simv_cov.vdb -dir simv_arb.vdb -dir simv_dec.vdb -format text -report urgText >/dev/null
echo "report: urgText/dashboard.txt, urgText/modlist.txt, urgText/groups.txt"

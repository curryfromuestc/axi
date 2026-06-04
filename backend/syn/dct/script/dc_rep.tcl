###############################################################################
# Representative (non-topographical) synthesis of axi_interconnect.
#
# NOTE: The GSMC13 0.13um PDK is not installed on this machine. This run targets
# the locally-available SMIC 55nm LL standard-cell library at the worst-case
# setup sign-off corner (SS, 1.08V, 125C) to exercise DC + Formality end-to-end
# (elaborate, compile, no-latch / no-combinational-loop, single aclk 10ns timing,
# netlist + SVF for equivalence). It is REPRESENTATIVE: 55nm is faster than the
# 0.13um GSMC13 target, so timing closes more easily than the real flow would;
# the GSMC13 0.13um sign-off uses script/dc.tcl + dc_lib.tcl once the PDK is
# provided. Run from backend/syn/dct:
#   <compat> dc_shell -f script/dc_rep.tcl
###############################################################################
set TOP     axi_interconnect
set RTLDIR  /home/yanggl/code/axi/rtl
set SDC     /home/yanggl/code/axi/backend/sdc/topfile.func.sdc
set SYN_LIB /home/public/app/synopsys/syn/O-2018.06-SP1/libraries/syn
set STD_DIR /home/public/PDK/SMIC55LL/Stdcell/SCC55NLL_HS_ECO_RVT_V2p0a/liberty/1.2v
set STD_DB  scc55nll_hs_eco_rvt_ss_v1p08_125c_basic.db

set search_path       [concat $search_path $SYN_LIB $STD_DIR $RTLDIR]
set target_library    [list $STD_DB]
set synthetic_library [list dw_foundation.sldb]
set link_library      [concat "*" $target_library $synthetic_library]

sh rm -rf outputs reports worklib
sh mkdir -p outputs reports worklib
define_design_lib worklib -path ./worklib

set hdlin_enable_rtldrc_info true
set_svf outputs/$TOP.svf

# ---- read RTL ----
analyze -format verilog [glob $RTLDIR/*.v]
elaborate $TOP
current_design $TOP
link

# ---- constraints: single aclk @ 10ns (io.sdc skipped: GSMC13-cell specific) ----
source $SDC

check_design > reports/check_design.rpt
check_timing > reports/check_timing.rpt

# ---- synthesize ----
compile_ultra -no_autoungroup

# ---- netlist + equivalence guidance ----
change_names -rules verilog -hierarchy
write -format ddc     -hierarchy -output outputs/$TOP.ddc
write -format verilog -hierarchy -output outputs/$TOP.netlist.v
write_sdc -version latest outputs/$TOP.mapped.sdc
set_svf -off

# ---- reports / sign-off checks ----
report_qor                                              > reports/qor.rpt
report_constraint -all_violators                        > reports/violators.rpt
report_timing -delay max -nworst 5 -max_paths 20        > reports/timing_max.rpt
report_area -hierarchy                                  > reports/area.rpt
redirect reports/latches.rpt { all_registers -level_sensitive }
report_timing -loops -max_paths 50                      > reports/timing_loops.rpt

# ---- machine-readable PASS/FAIL summary ----
set slack_min [get_attribute -quiet [get_timing_paths -delay max -nworst 1] slack]
set n_latch   [sizeof_collection [all_registers -level_sensitive]]
echo "DC_REP: target=SMIC55_SS_1p08v_125c period=10ns  worst_setup_slack=$slack_min  level_sensitive_latches=$n_latch"
if { $slack_min >= 0 && $n_latch == 0 } {
    echo "DC_REP: PASS (timing met @10ns, no latch)"
} else {
    echo "DC_REP: CHECK (slack=$slack_min latches=$n_latch)"
}
exit

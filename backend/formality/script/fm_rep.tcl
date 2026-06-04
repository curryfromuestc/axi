###############################################################################
# Representative Formality equivalence: RTL (golden) vs the SMIC 55nm LL netlist
# from script/dc_rep.tcl (SS 1.08V 125C setup corner). Uses the DC-generated SVF.
# The GSMC13 sign-off uses script/fm_dct.tcl once the PDK is provided. Run from
# backend/formality:
#   <compat> fm_shell -f script/fm_rep.tcl
###############################################################################
set TOP       axi_interconnect
set DCT       /home/yanggl/code/axi/backend/syn/dct
set SYN_LIB   /home/public/app/synopsys/syn/O-2018.06-SP1/libraries/syn
set RTL_FILES [glob /home/yanggl/code/axi/rtl/*.v]
set NETLIST   $DCT/outputs/$TOP.netlist.v

sh rm -rf rpt_rep
sh mkdir -p rpt_rep

set_host_options -max_cores 1
set_app_var synopsys_auto_setup      true
set sh_new_variable_message          false
set hdlin_unresolved_modules         black_box
set verification_failing_point_limit 999

set_svf $DCT/outputs/$TOP.svf
read_db /home/public/PDK/SMIC55LL/Stdcell/SCC55NLL_HS_ECO_RVT_V2p0a/liberty/1.2v/scc55nll_hs_eco_rvt_ss_v1p08_125c_basic.db

# golden = RTL
read_verilog -container r -libname WORK $RTL_FILES
set_top r:/WORK/$TOP

# implementation = synthesized netlist
read_verilog -container i -libname WORK $NETLIST
set_top i:/WORK/$TOP

match
report_unmatched_points > rpt_rep/unmatched.rpt
report_matched_points   > rpt_rep/matched.rpt

set result [verify r:/WORK/$TOP i:/WORK/$TOP]

report_failing > rpt_rep/failing.rpt
report_aborted > rpt_rep/aborted.rpt
report_passing > rpt_rep/passing.rpt

if { $result == 1 } {
    echo "FM_REP: PASS (RTL == netlist, all compare points verified)"
} else {
    echo "FM_REP: FAIL (result=$result; see rpt_rep/failing.rpt, aborted.rpt)"
}
exit

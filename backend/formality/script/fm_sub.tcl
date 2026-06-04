###############################################################################
# Representative Formality equivalence on one leaf module (axi_rr_arbiter):
# RTL (golden) vs the SMIC 55nm LL netlist from script/dc_sub.tcl. Single-core
# (-max_cores 1) so it does not depend on FM's multicore solver helper, which
# cannot spawn in the proot/compat sandbox. This completes a full RTL==netlist
# proof to demonstrate the DC->FM equivalence flow end-to-end. Run from
# backend/formality/sub:
#   <compat> fm_shell -f ../script/fm_sub.tcl
###############################################################################
set TOP     axi_rr_arbiter
set DCT     /home/yanggl/code/axi/backend/syn/dct
set SYN_LIB /home/public/app/synopsys/syn/O-2018.06-SP1/libraries/syn
set RTL     /home/yanggl/code/axi/rtl/axi_rr_arbiter.v
set NETLIST $DCT/sub_outputs/$TOP.netlist.v
set RPT     /home/yanggl/code/axi/backend/formality/rpt_sub

sh rm -rf $RPT
sh mkdir -p $RPT

set_host_options -max_cores 1
set_app_var synopsys_auto_setup true
set sh_new_variable_message      false

set_svf $DCT/sub_outputs/$TOP.svf
read_db /home/public/PDK/SMIC55LL/Stdcell/SCC55NLL_HS_ECO_RVT_V2p0a/liberty/1.2v/scc55nll_hs_eco_rvt_ss_v1p08_125c_basic.db

read_verilog -container r -libname WORK $RTL
set_top r:/WORK/$TOP

read_verilog -container i -libname WORK $NETLIST
set_top i:/WORK/$TOP

match
report_unmatched_points > $RPT/unmatched.rpt

set result [verify r:/WORK/$TOP i:/WORK/$TOP]
report_failing > $RPT/failing.rpt
report_passing > $RPT/passing.rpt

if { $result == 1 } {
    echo "FM_SUB: PASS (RTL == netlist, all compare points verified)"
} else {
    echo "FM_SUB: FAIL (result=$result; see rpt_sub/failing.rpt)"
}
exit

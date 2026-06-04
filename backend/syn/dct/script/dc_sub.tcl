###############################################################################
# Representative standalone synthesis of one leaf module (axi_rr_arbiter) on the
# SMIC 55nm LL library (SS 1.08V 125C). Purpose: produce a small netlist+SVF so
# Formality can complete a full RTL==netlist equivalence proof quickly in the
# proot/compat sandbox (where FM's multicore solver helper cannot spawn and the
# full 128-bit top is impractically slow). Run from backend/syn/dct:
#   <compat> dc_shell -f script/dc_sub.tcl
###############################################################################
set TOP     axi_rr_arbiter
set RTLDIR  /home/yanggl/code/axi/rtl
set SYN_LIB /home/public/app/synopsys/syn/O-2018.06-SP1/libraries/syn
set STD_DIR /home/public/PDK/SMIC55LL/Stdcell/SCC55NLL_HS_ECO_RVT_V2p0a/liberty/1.2v
set STD_DB  scc55nll_hs_eco_rvt_ss_v1p08_125c_basic.db

set search_path       [concat $search_path $SYN_LIB $STD_DIR $RTLDIR]
set target_library    [list $STD_DB]
set synthetic_library [list dw_foundation.sldb]
set link_library      [concat "*" $target_library $synthetic_library]

sh rm -rf sub_outputs sub_worklib
sh mkdir -p sub_outputs sub_worklib
define_design_lib sub_worklib -path ./sub_worklib
set_svf sub_outputs/$TOP.svf

analyze -format verilog $RTLDIR/axi_rr_arbiter.v
elaborate $TOP
current_design $TOP
link

create_clock -name aclk -period 10 [get_ports aclk]
compile_ultra

change_names -rules verilog -hierarchy
write -format verilog -hierarchy -output sub_outputs/$TOP.netlist.v
set_svf -off
echo "DC_SUB: netlist written for $TOP"
exit

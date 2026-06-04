// RTL simulation file list: testbench top + slave model + SVA bind + all RTL.
// `make fg` regenerates rtl/frontend_file.list; this file references it.
-f rtl/frontend_file.list
testbench/axi_slave_model.sv
testbench/tb_axi_top.sv
testbench/axi_sva.sv
testbench/axi_coverage.sv

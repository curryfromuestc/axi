# set variable
set_max_fanout 32 [current_design]
set_max_transition 0.8 [current_design]

# single clock domain: aclk @ 10ns (100MHz)
create_clock -name aclk [get_ports aclk] -period 10

##########################################################
set_clock_uncertainty -setup 0.3 [all_clocks]
set_clock_uncertainty -hold  0.2 [all_clocks]
set_clock_gating_check -hold 0.2 -setup 0.3 [all_clocks]
set_clock_transition 0.6 [all_clocks]

# I/O delays referenced to aclk (exclude the clock port itself)
set_input_delay  0.5 -clock aclk -add_delay -max [remove_from_collection [all_inputs] [get_ports aclk]]
set_output_delay 0.5 -clock aclk -add_delay -max [all_outputs]

# asynchronous active-low reset: cut from setup/hold timing (recovery/removal only)
set_false_path -from [get_ports aresetn]

#set reset donnot touch
#set_dont_touch [get_cells $rstgen/*rstmux*]
#set_ideal_network [get_pins  $rstgen/*rstmux*/*clkmux*/Z]

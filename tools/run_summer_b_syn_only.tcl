set build [file dirname [file dirname [file normalize [info script]]]]
cd [file join $build candidate_summer_b_variety_c1i0 gw_proj]
open_project summer_b.gprj
set_option -top_module top_causal_summer_b
set_option -synthesis_tool gowinsynthesis
set_option -verilog_std sysv2017
set_option -global_freq 50
run syn
puts SUMMER_B_SYN_ONLY_DONE
exit

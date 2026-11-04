# A-line: E63 KW+V4 piano-only retargeted to GW5AT-LV60PG484AC1/I0 @50MHz
set build [file dirname [file dirname [file normalize [info script]]]]
cd [file join $build candidate_piano_c1i0 gw_proj]
open_project onset_diag_v3.gprj
set_option -top_module top_mic_local_v4_onset_diag_v3
set_option -synthesis_tool gowinsynthesis
set_option -verilog_std sysv2017
set_option -global_freq 50
set_option -timing_driven 1
run syn
puts PIANO_C1I0_SYN_DONE
run pnr
puts PIANO_C1I0_PNR_DONE
exit

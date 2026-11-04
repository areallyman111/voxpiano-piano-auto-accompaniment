# Board oscillator: 50 MHz on V22. Audio sample signals are clock enables.
create_clock -name clk_50m -period 20.000 -waveform {0 10.000} [get_ports {clk_50m}]
# No I/O delays invented: external audio receiver timing and ADC IP/hardware
# requirements remain unestablished. No false paths or multicycle exceptions.
# Report-only probes: preserve global worst-path reports and expose ADC coverage.
report_timing -setup -max_paths 100 -max_common_paths 1
report_timing -hold -max_paths 100 -max_common_paths 1
report_timing -setup -to [get_pins {frontend/u_adc/adc_sar_inst/SOC}] -max_paths 10
report_timing -hold -to [get_pins {frontend/u_adc/adc_sar_inst/SOC}] -max_paths 10
report_timing -setup -from [get_pins {frontend/u_adc/adc_sar_inst/EOC}] -max_paths 10
report_timing -hold -from [get_pins {frontend/u_adc/adc_sar_inst/EOC}] -max_paths 10
report_timing -setup -from [get_pins {frontend/u_adc/adc_sar_inst/ADCBIT*}] -max_paths 30
report_timing -hold -from [get_pins {frontend/u_adc/adc_sar_inst/ADCBIT*}] -max_paths 30

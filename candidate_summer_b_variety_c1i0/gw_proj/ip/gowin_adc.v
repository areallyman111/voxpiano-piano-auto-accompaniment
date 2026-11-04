//Copyright (C)2014-2026 Gowin Semiconductor Corporation.
//All rights reserved.
//File Title: IP file
//Tool Version: V1.9.12.04 (64-bit)
//IP Version: 1.1
//Part Number: GW5AT-LV60PG484AC2/I1
//Device: GW5AT-60
//Device Version: B
//Created Time: Mon Oct 19 15:39:45 2026

module Gowin_ADC (adcbit, clko, eoc, clki, chen, rstn, soc);

output [12:0] adcbit;
output clko;
output eoc;
input clki;
input [6:0] chen;
input rstn;
input soc;

wire adceno;
wire adcrdy;
wire [13:0] adcvalue;
wire [7:0] mdrp_rdata;
wire adc1bit;
wire adcclko;
wire gw_vcc;
wire gw_gnd;

assign gw_vcc = 1'b1;
assign gw_gnd = 1'b0;

ADC_SAR adc_sar_inst (
    .ADCENO(adceno),
    .ADCRDY(adcrdy),
    .ADCVALUE(adcvalue),
    .MDRP_RDATA(mdrp_rdata),
    .ADC1BIT(adc1bit),
    .ADCCLKO(adcclko),
    .ADCBIT(adcbit),
    .CLKO(clko),
    .EOC(eoc),
    .ADCMODE(gw_gnd),
    .VSENCTL({gw_gnd,gw_gnd,gw_gnd}),
    .CLK(gw_gnd),
    .DRSTN(gw_gnd),
    .ADCREQI(gw_gnd),
    .MDRP_CLK(gw_gnd),
    .MDRP_WDATA({gw_gnd,gw_gnd,gw_gnd,gw_gnd,gw_gnd,gw_gnd,gw_gnd,gw_gnd}),
    .MDRP_A_INC(gw_gnd),
    .MDRP_OPCODE({gw_gnd,gw_gnd}),
    .ADCENI(gw_vcc),
    .CLKI(clki),
    .CHEN(chen),
    .RSTN(rstn),
    .SOC(soc)
);

defparam adc_sar_inst.BUF_EN = 29'b00000000010000000000010001001;
defparam adc_sar_inst.CSR_VSEN_CTRL = 3'd0;
defparam adc_sar_inst.ADC_CLK_DIV = 2'b00;
defparam adc_sar_inst.ADC_CLKDIV_EN = 1'b0;
defparam adc_sar_inst.CLK_SRC_SEL = 1'b1;
defparam adc_sar_inst.VREF_BUF_EN = 1'b1;
defparam adc_sar_inst.COUNT_LEN = 5'b10100;
defparam adc_sar_inst.DAC_SAMPLE_END = 5'b10010;
defparam adc_sar_inst.DAC_SAMPLE_START = 5'b01101;
defparam adc_sar_inst.SH_SAMPLE_END = 5'b01011;
defparam adc_sar_inst.SH_SAMPLE_START = 5'b00001;
defparam adc_sar_inst.AUTO_CHOP_EN = 1'b1;
defparam adc_sar_inst.CHOP_CLK_DIV = 4'b0001;

endmodule //Gowin_ADC

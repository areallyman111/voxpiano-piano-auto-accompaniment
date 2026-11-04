// Measured quadrature-node piano: two independent slots, <=32 carriers each.
// 15 clocks/carrier; 16 carriers=496 clocks, 32 carriers=976 including strikes.
// Signed Q8.24 nodes / Q0.32 slopes, continuous phase. ROM generated from fit.
// Steal oldest slot with ~32-sample output correction. Engineered (not fitted)
// release tau=.08s; after final measured node, tau=.35s, forced silent 4s beyond that node.
module voice_piano_soft_change(input wire clk,rst_n,sample_en,gate,
 input wire soft_init, input wire [6:0] midi_note,
 input wire [15:0] breath_pres,input wire [23:0] phase_inc,
 output reg signed [15:0] sample_out,
 output reg busy, output wire attack_observed,
 output reg [31:0] deadline_count,saturation_count,steal_count,
 output reg [9:0] max_cycles);
function [4:0] initial_segment;input [6:0] n;begin case(n)
7'd39:initial_segment=5'd3;
7'd40:initial_segment=5'd3;
7'd41:initial_segment=5'd3;
7'd42:initial_segment=5'd3;
7'd43:initial_segment=5'd3;
7'd44:initial_segment=5'd3;
7'd45:initial_segment=5'd3;
7'd46:initial_segment=5'd3;
7'd47:initial_segment=5'd3;
7'd48:initial_segment=5'd3;
7'd49:initial_segment=5'd3;
7'd50:initial_segment=5'd3;
7'd51:initial_segment=5'd3;
7'd52:initial_segment=5'd3;
7'd53:initial_segment=5'd3;
7'd54:initial_segment=5'd3;
7'd55:initial_segment=5'd3;
7'd56:initial_segment=5'd3;
7'd57:initial_segment=5'd3;
7'd58:initial_segment=5'd3;
7'd59:initial_segment=5'd3;
7'd60:initial_segment=5'd3;
7'd61:initial_segment=5'd2;
7'd62:initial_segment=5'd2;
7'd63:initial_segment=5'd2;
7'd64:initial_segment=5'd2;
7'd65:initial_segment=5'd2;
7'd66:initial_segment=5'd2;
7'd67:initial_segment=5'd2;
7'd68:initial_segment=5'd2;
7'd69:initial_segment=5'd2;
7'd70:initial_segment=5'd4;
7'd71:initial_segment=5'd4;
7'd72:initial_segment=5'd2;
7'd73:initial_segment=5'd2;
7'd74:initial_segment=5'd2;
7'd75:initial_segment=5'd2;
7'd76:initial_segment=5'd2;
7'd77:initial_segment=5'd2;
7'd78:initial_segment=5'd2;
7'd79:initial_segment=5'd2;
7'd80:initial_segment=5'd2;
default:initial_segment=0;endcase end endfunction
 reg [1:0] soft_fresh;
 reg [6:0] slot_midi[0:1];
 reg [7:0] fade_index[0:1];
 wire [95:0] soft_q;wire [31:0] soft_attack;wire [2:0] soft_aseg;
 wire use_soft = soft_init && midi_note>=39 && midi_note<=80;
 reg signed [40:0] fade_product;
 reg [40:0] fade_quotient;
 reg [7:0] fade_remainder;
 reg [5:0] fade_count;
 reg fade_negative;
 wire [8:0] fade_trial = {fade_remainder,fade_quotient[40]};
 wire fade_subtract = fade_trial >= 9'd243;
 wire [8:0] fade_next_remainder = fade_subtract ? fade_trial-9'd243 : fade_trial;
 reg slot,newest,prev_gate,prev_test,diagnostic,chosen;
 reg [4:0] stage,mode;
 piano_soft_snapshot initial_state(clk,slot_midi[slot],mode,soft_q,soft_attack,soft_aseg);
 reg [1:0] valid,released,fresh,boundary;
 reg [23:0] prev_pitch,pitch[0:1];
 assign attack_observed = rst_n && sample_en && !busy && breath_pres!=65535 && gate && (!prev_gate || phase_inc!=prev_pitch || prev_test);
 reg [2:0] reference[0:1],aseg[0:1];
 reg [4:0] segment[0:1];
 reg [17:0] age[0:1];
 reg [31:0] tail_age[0:1];
 reg [15:0] velocity[0:1];
 reg [24:0] release_gain[0:1],fallback_gain[0:1];
 reg signed [31:0] attack[0:1];
 reg signed [15:0] last_output[0:1];
 reg [31:0] diagnostic_phase;
 reg [9:0] cycle_count;
 reg signed [31:0] correction,frame_sum,final_output;
 // Decay also on steal frames. |last_output<<8| <= 2^23, so this
 // leaky recurrence stays within +/-2^28 from reset (no 32-bit wrap).
 wire signed [31:0] decayed_correction = correction>0 ?
   correction-((correction+32'sd31)>>>5) : correction<0 ?
   correction+(((-correction)+32'sd31)>>>5) : 32'sd0;
 reg signed [39:0] mode_sum;
 wire [95:0] node_q;wire [31:0] ratio_q;wire [17:0] end_q;
 wire [81:0] attack_q;wire [4:0] last_mode,last_node;wire [2:0] selected_reference;
 piano_measured_rom coefficients(clk,reference[slot],mode,segment[slot],aseg[slot],phase_inc,
 selected_reference,node_q,ratio_q,end_q,attack_q,last_mode,last_node);
 // Preserve Gowin-supported write-or-read RAM mode (no READ_BEFOREWRITE).
 reg [95:0] state_memory[0:63];reg [95:0] state_q,state_d;reg state_write;
 wire [5:0] address={slot,mode};
 always @(posedge clk) begin
   if(state_write) state_memory[address]<=state_d;
   else state_q<=state_memory[address];
 end
 reg [55:0] frequency_product;
 reg [31:0] phase,frequency,sine_phase;
 reg signed [31:0] c,s,dc,ds;
 wire signed [15:0] sine;
 piano_measured_sine oscillator(clk,sine_phase,sine);
 reg signed [47:0] product_s,product_c;
 wire signed [31:0] sample_c=c;
 wire signed [31:0] sample_s=s;
 wire signed [39:0] term_s={{15{product_s[47]}},product_s[47:23]};
 wire signed [39:0] term_c={{15{product_c[47]}},product_c[47:23]};
 reg [49:0] release_product,fallback_product;
 reg [49:0] gain_product;
 reg [24:0] combined_gain;
 reg [40:0] velocity_product;
 reg [24:0] effective_gain;
 reg signed [57:0] output_product;
 reg signed [57:0] attack_product;
 reg signed [31:0] intermediate,slot_output;
 wire signed [31:0] sum_q24=mode_sum[31:0];
 wire signed [25:0] attack_value=attack[slot][25:0];
 integer i;
 always @(posedge clk or negedge rst_n) begin
 if(!rst_n) begin
 sample_out<=0;busy<=0;soft_fresh<=0;fade_product<=0;fade_quotient<=0;fade_remainder<=0;fade_count<=0;fade_negative<=0;slot<=0;newest<=0;prev_gate<=0;prev_test<=0;diagnostic<=0;chosen<=0;
 stage<=0;mode<=0;valid<=0;released<=0;fresh<=0;boundary<=0;prev_pitch<=0;
 diagnostic_phase<=0;deadline_count<=0;saturation_count<=0;steal_count<=0;cycle_count<=0;max_cycles<=0;
 correction<=0;frame_sum<=0;final_output<=0;mode_sum<=0;state_write<=0;state_d<=0;
 frequency_product<=0;phase<=0;frequency<=0;sine_phase<=0;c<=0;s<=0;dc<=0;ds<=0;
 product_s<=0;product_c<=0;release_product<=0;fallback_product<=0;gain_product<=0;
 combined_gain<=0;velocity_product<=0;effective_gain<=0;output_product<=0;attack_product<=0;
 intermediate<=0;slot_output<=0;
 for(i=0;i<2;i=i+1) begin slot_midi[i]<=0;fade_index[i]<=243;pitch[i]<=0;reference[i]<=0;aseg[i]<=0;segment[i]<=0;age[i]<=0;
 tail_age[i]<=0;velocity[i]<=0;release_gain[i]<=0;fallback_gain[i]<=0;attack[i]<=0;last_output[i]<=0;end
 end else begin
 state_write<=0;
 if(busy)cycle_count<=cycle_count+1'b1;
 if(sample_en && busy)deadline_count<=deadline_count+1'b1;
 if(sample_en && !busy) begin
 busy<=1;stage<=0;slot<=0;mode<=0;cycle_count<=0;frame_sum<=0;mode_sum<=0;fresh<=0;soft_fresh<=0;
 prev_gate<=gate;prev_pitch<=phase_inc;prev_test<=breath_pres==65535;diagnostic<=breath_pres==65535;
 correction<=decayed_correction;
 if(breath_pres==65535) begin
 fade_index[0]<=8'd243;
 valid<=1;fresh<=1;released<=0;boundary<=0;reference[0]<=0;pitch[0]<=phase_inc;
 velocity[0]<=65535;attack[0]<=16777216;release_gain[0]<=16777216;fallback_gain[0]<=16777216;
 correction<=0;if(!prev_test)diagnostic_phase<=0;
 end else begin
 if(prev_test)begin valid<=0;correction<=0;end
 if(!gate && prev_gate)released[newest]<=1;
 if(gate && (!prev_gate || phase_inc!=prev_pitch || prev_test))begin
 if(prev_gate)released[newest]<=1;
 if(!valid[0] || prev_test)chosen=0;else if(!valid[1])chosen=1;else chosen=~newest;
 if(valid[chosen] && !prev_test)begin correction<=decayed_correction+$signed({{8{last_output[chosen][15]}},last_output[chosen],8'b0});steal_count<=steal_count+1'b1;end
 newest<=chosen;valid[chosen]<=1;fresh[chosen]<=1;boundary[chosen]<=1;released[chosen]<=0;
 pitch[chosen]<=phase_inc;velocity[chosen]<=breath_pres;reference[chosen]<=selected_reference;
 age[chosen]<=use_soft?1465:0;tail_age[chosen]<=0;segment[chosen]<=use_soft?initial_segment(midi_note):0;aseg[chosen]<=0;attack[chosen]<=0;
 soft_fresh[chosen]<=use_soft;slot_midi[chosen]<=midi_note;fade_index[chosen]<=use_soft?0:243;
 release_gain[chosen]<=16777216;fallback_gain[chosen]<=16777216;
 end end
 end else if(busy)case(stage)
 0:stage<=1;
 1:stage<=2;
 2:begin frequency_product<=ratio_q*pitch[slot];stage<=3;end
 3:begin
 phase<=soft_fresh[slot]?soft_q[95:64]:(fresh[slot]?0:state_q[95:64]);
 sine_phase<=soft_fresh[slot]?soft_q[95:64]:(fresh[slot]?0:state_q[95:64]);
 frequency<=frequency_product[47:16];
 dc<={{8{node_q[47]}},node_q[47:24]};ds<={{8{node_q[23]}},node_q[23:0]};
 if(!valid[slot] || frequency_product>=56'h00800000000000)begin phase<=0;sine_phase<=0;c<=0;s<=0;dc<=0;ds<=0;end
 else if(diagnostic)begin phase<=diagnostic_phase;sine_phase<=diagnostic_phase;frequency<={pitch[slot],8'b0};c<=0;s<=mode==0?32'sd536870912:0;dc<=0;ds<=0;end
 else if(soft_fresh[slot])begin c<=soft_q[63:32];s<=soft_q[31:0];attack[slot]<=soft_attack;aseg[slot]<=soft_aseg;end
 else if(fresh[slot] || boundary[slot])begin c<={node_q[95:72],8'b0};s<={node_q[71:48],8'b0};end
 else begin c<=state_q[63:32];s<=state_q[31:0];end
 stage<=4;end
 4:stage<=5;
 5:stage<=6;
 6:stage<=7;
 7:begin product_s<=sample_s*sine;sine_phase<=phase+32'h40000000;stage<=8;end
 8:stage<=9;
 9:stage<=10;
 10:stage<=11;
 11:begin product_c<=sample_c*sine;stage<=12;end
 12:begin state_d<={phase+frequency,c+dc,s+ds};state_write<=1;stage<=13;end
 13:begin mode_sum<=mode_sum+term_s+term_c;stage<=14;end
 14:begin if(mode==last_mode)stage<=15;else begin mode<=mode+1'b1;stage<=0;end end
 15:begin
 gain_product<=release_gain[slot]*fallback_gain[slot];
 release_product<=release_gain[slot]*25'd4294;
 fallback_product<=fallback_gain[slot]*25'd982;
 attack_product<=sum_q24*attack_value;stage<=16;end
 16:begin combined_gain<=gain_product[48:24];intermediate<=attack_product[55:24];stage<=17;end
 17:begin velocity_product<=combined_gain*velocity[slot];stage<=18;end
 18:begin effective_gain<=velocity_product[40:16];stage<=19;end
 19:begin output_product<=intermediate*$signed({1'b0,effective_gain});stage<=20;end
 20:begin
 if(fade_index[slot]<243)begin
 fade_product<=$signed({{7{output_product[57]}},output_product[57:33]})*$signed({1'b0,fade_index[slot]});
 stage<=24;
 end else begin slot_output<={{7{output_product[57]}},output_product[57:33]};stage<=21;end
 end
 24:begin
 fade_negative<=fade_product[40];
 fade_quotient<=fade_product[40] ? -fade_product : fade_product;
 fade_remainder<=0;fade_count<=0;stage<=25;
 end
 25:begin
 fade_quotient<={fade_quotient[39:0],fade_subtract};
 fade_remainder<=fade_next_remainder[7:0];
 if(fade_count==40)stage<=26;else fade_count<=fade_count+1'b1;
 end
 26:begin
 slot_output<=fade_negative ? -$signed(fade_quotient) : $signed(fade_quotient);
 stage<=21;
 end
 21:begin
 if(fade_index[slot]<243)fade_index[slot]<=fade_index[slot]+1'b1;
 last_output[slot]<=slot_output[15:0];frame_sum<=frame_sum+slot_output;boundary[slot]<=0;
 if(valid[slot] && !diagnostic)begin
 if(released[slot])begin
 if(release_gain[slot]>((release_product+50'd16777215)>>24))release_gain[slot]<=release_gain[slot]-release_product[48:24]-(|release_product[23:0]);
 else begin release_gain[slot]<=0;valid[slot]<=0;end end
 if(segment[slot]==last_node)begin
 if(tail_age[slot]<195313)tail_age[slot]<=tail_age[slot]+1'b1;else valid[slot]<=0;
 if(fallback_gain[slot]>((fallback_product+50'd16777215)>>24))fallback_gain[slot]<=fallback_gain[slot]-fallback_product[48:24]-(|fallback_product[23:0]);else begin fallback_gain[slot]<=0;valid[slot]<=0;end
 end
 if(age[slot]!=262143)age[slot]<=age[slot]+1'b1;
 if(age[slot]+19'd1>={1'b0,end_q} && segment[slot]!=last_node)begin segment[slot]<=segment[slot]+1'b1;boundary[slot]<=1;end
 if(age[slot]+19'd1>={1'b0,attack_q[81:64]})begin attack[slot]<=attack_q[63:32];if(aseg[slot]!=7)aseg[slot]<=aseg[slot]+1'b1;end
 else attack[slot]<=attack[slot]+$signed(attack_q[31:0]);
 end
 if(!slot)begin slot<=1;mode<=0;mode_sum<=0;stage<=0;end else stage<=22;end
 22:begin final_output<=frame_sum+(correction>>>8);stage<=23;end
 23:begin
 if(final_output>32767)begin sample_out<=32767;saturation_count<=saturation_count+1'b1;end
 else if(final_output < -32768)begin sample_out<=-32768;saturation_count<=saturation_count+1'b1;end
 else sample_out<=final_output[15:0];
 if(diagnostic)diagnostic_phase<=diagnostic_phase+{pitch[0],8'b0};
 busy<=0;if(cycle_count>max_cycles)max_cycles<=cycle_count;
 end
 default:busy<=0;
 endcase
 end end
endmodule

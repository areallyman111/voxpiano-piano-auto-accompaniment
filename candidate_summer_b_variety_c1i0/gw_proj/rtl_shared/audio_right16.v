// Original microphone/P15 framing: right-aligned signed16, stereo32 slots.
module audio_right16(input wire clk,rst_n,input wire signed [15:0] pcm,
 output wire sample_en,adc_trig,output reg bclk,lrck,sdata);
 reg [3:0] phase16;
 reg [5:0] bit_cnt;
 reg [15:0] hold_l,hold_r;
 assign sample_en=(phase16==0)&&(bit_cnt==63);
 assign adc_trig=(phase16==0)&&(bit_cnt[2:0]==0);
 always @(posedge clk or negedge rst_n) begin
  if(!rst_n)begin phase16<=0;bclk<=0;bit_cnt<=0;lrck<=0;hold_l<=0;hold_r<=0;sdata<=0;end
  else begin
   phase16<=phase16+1'b1;
   if(phase16==7)bclk<=1;
   else if(phase16==15)begin
    bclk<=0;bit_cnt<=bit_cnt+1'b1;lrck<=bit_cnt[5];
    if(bit_cnt==0)begin hold_l<=pcm;hold_r<=pcm;end
    if(bit_cnt[4])begin
     if(!bit_cnt[5])sdata<=hold_l[~bit_cnt[3:0]];
     else sdata<=hold_r[~bit_cnt[3:0]];
    end else sdata<=0;
   end
  end
 end
endmodule

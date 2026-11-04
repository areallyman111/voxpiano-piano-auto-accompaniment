// Handshake copied from input top without EOC/data CDC or timing changes.
// No behavioral claim is made for the physical ADC without its model.
module mic_adc_frontend(input wire clk,rst_n,adc_trig,
 output wire [12:0] adcbit,output reg mic_tick);
 localparam [6:0] CHEN_ADCT=7'b0000010;
 reg [6:0] chen; reg soc; wire eoc,clko_u;
 reg [2:0] st; reg [7:0] wait_cnt; reg eoc_d;
 localparam [2:0] ST_IDLE=0,ST_SOC0=1,ST_SOC1=2,ST_WAIT=3,ST_DONE=4;
 Gowin_ADC u_adc(.adcbit(adcbit),.clko(clko_u),.eoc(eoc),.clki(clk),.chen(chen),.rstn(rst_n),.soc(soc));
 always @(posedge clk or negedge rst_n)begin
  if(!rst_n)begin st<=ST_IDLE;chen<=CHEN_ADCT;soc<=0;wait_cnt<=0;eoc_d<=0;mic_tick<=0;end
  else begin
   eoc_d<=eoc;mic_tick<=0;chen<=CHEN_ADCT;
   case(st)
    ST_IDLE:begin soc<=0;wait_cnt<=0;if(adc_trig)st<=ST_SOC0;end
    ST_SOC0:begin soc<=0;st<=ST_SOC1;end
    ST_SOC1:begin soc<=1;st<=ST_WAIT;end
    ST_WAIT:begin soc<=0;if(eoc&&!eoc_d)st<=ST_DONE;
     else if(wait_cnt>=110)st<=ST_IDLE;else wait_cnt<=wait_cnt+1'b1;end
    ST_DONE:begin mic_tick<=1;st<=ST_IDLE;end
    default:st<=ST_IDLE;
   endcase
  end
 end
endmodule

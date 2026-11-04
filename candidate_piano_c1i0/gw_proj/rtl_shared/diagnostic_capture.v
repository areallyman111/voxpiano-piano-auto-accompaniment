// Independent bounded first-16 event capture. No transport/pins invented.
// Simulation observation design: bench reads records hierarchically. No physical
// readout exists; synthesis may prune records. Only overflow/incomplete indication
// is available on board. This is NOT a hardware event acquisition interface.
// Once full all further records are counted lost. Never feeds audio ready.
// Reset starts a new capture epoch.
module diagnostic_capture(input wire clk,rst_n,record_valid,
 input wire [255:0] record_data,
 output reg [4:0] count,output reg incomplete,output reg [31:0] overflow_count);
 reg [255:0] records[0:15];
 always @(posedge clk or negedge rst_n)begin
  if(!rst_n)begin count<=0;incomplete<=0;overflow_count<=0;end
  else if(record_valid)begin
   if(count<16)begin records[count[3:0]]<=record_data;count<=count+1'b1;end
   else begin incomplete<=1;overflow_count<=overflow_count+1'b1;end
  end
 end
endmodule

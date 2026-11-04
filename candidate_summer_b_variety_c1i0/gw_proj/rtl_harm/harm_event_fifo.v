`timescale 1ns / 1ps
// Snoop mel-accepted events. Continuous head peek; pop only after ctrl accepts.
module harm_event_fifo #(
    parameter integer DEPTH = 8
) (
    input  wire        clk,
    input  wire        rst_n,
    input  wire        clear,
    input  wire        push,
    input  wire        push_is_on,
    input  wire [6:0]  push_midi,
    input  wire [15:0] push_vel,
    input  wire [31:0] push_time_ms,
    input  wire        pop_ack,      // consume head after accompany_ctrl took it
    output wire        empty,
    output wire        full,
    output wire        head_valid,   // level: head stable while !empty
    output wire        head_is_on,
    output wire [6:0]  head_midi,
    output wire [15:0] head_vel,
    output wire [31:0] head_time_ms,
    output reg  [31:0] drop_count
);
    reg [6:0]  m [0:DEPTH-1];
    reg [15:0] v [0:DEPTH-1];
    reg        o [0:DEPTH-1];
    reg [31:0] t [0:DEPTH-1];
    reg [2:0]  rd, wr;
    reg [3:0]  cnt;

    assign empty = (cnt == 0);
    assign full  = (cnt == DEPTH);
    assign head_valid   = (cnt != 0);
    assign head_is_on   = o[rd];
    assign head_midi    = m[rd];
    assign head_vel     = v[rd];
    assign head_time_ms = t[rd];

    always @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            rd<=0; wr<=0; cnt<=0; drop_count<=0;
        end else if (clear) begin
            rd<=0; wr<=0; cnt<=0;
        end else begin
            case ({push && !full, pop_ack && !empty})
                2'b10: begin
                    o[wr]<=push_is_on; m[wr]<=push_midi; v[wr]<=push_vel; t[wr]<=push_time_ms;
                    wr <= wr + 1'b1;
                    cnt <= cnt + 1'b1;
                end
                2'b01: begin
                    rd <= rd + 1'b1;
                    cnt <= cnt - 1'b1;
                end
                2'b11: begin
                    o[wr]<=push_is_on; m[wr]<=push_midi; v[wr]<=push_vel; t[wr]<=push_time_ms;
                    wr <= wr + 1'b1;
                    rd <= rd + 1'b1;
                end
                default: ;
            endcase
            if (push && full)
                drop_count <= drop_count + 1'b1;
        end
    end
endmodule

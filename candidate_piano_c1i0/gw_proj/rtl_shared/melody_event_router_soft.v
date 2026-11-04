`timescale 1ns/1ps
// Original event-router timing, plus observational qualification of a soft attack.
// A genuine stop/invalid publication cancels qualification, including on the
// sample edge where the voice observes the next ON. No grace period is added.
module melody_event_router_soft(
    input wire clk, rst_n, clear, recovery_release,
    input wire [31:0] session_id,
    input wire [63:0] time_ticks,
    input wire sample_en, voice_busy,
    input wire event_valid, output wire event_ready,
    input wire event_is_on,
    input wire [6:0] event_midi,
    input wire [15:0] event_velocity,
    input wire [1:0] event_role,
    input wire [31:0] event_session, event_seq, event_note_id,
    input wire [63:0] event_time_ticks,
    input wire phrase_break,
    input wire [63:0] phrase_break_time_ticks,
    output wire soft_init,
    output reg gate,
    output reg [6:0] midi,
    output reg [15:0] velocity,
    output reg [31:0] active_note_id, active_session,
    output reg event_accept, observed_on, observed_off,
    output reg [63:0] last_accept_time_ticks, last_observed_time_ticks,
    output reg [31:0] accepted_count, observed_on_count, observed_off_count,
    output reg [31:0] stale_off_count, rejected_count
);
    localparam IDLE=2'd0, WAIT_ON=2'd1, WAIT_OFF=2'd2;
    reg [1:0] state;
    reg pending_on, seq_valid;
    reg [31:0] last_seq, stream_session;
    reg pair_valid, soft_requested;
    reg [6:0] off_midi;
    reg [31:0] off_session, off_seq;
    reg [63:0] off_source;
    reg break_known;
    reg [63:0] last_break_source;
    wire [63:0] off_after_break = event_time_ticks - last_break_source;
    wire eligible_source = !break_known || (off_after_break!=0 && !off_after_break[63]);
    wire barrier = clear || recovery_release || session_id!=stream_session;
    assign event_ready = !barrier && state==IDLE;
    assign soft_init = soft_requested && !phrase_break && !barrier;
    always @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            gate<=0; midi<=0; velocity<=0; active_note_id<=0; active_session<=0;
            state<=WAIT_OFF; pending_on<=0; seq_valid<=0; last_seq<=0; stream_session<=0;
            event_accept<=0; observed_on<=0; observed_off<=0;
            last_accept_time_ticks<=0; last_observed_time_ticks<=0;
            accepted_count<=0; observed_on_count<=0; observed_off_count<=0;
            stale_off_count<=0; rejected_count<=0;
            pair_valid<=0; soft_requested<=0; off_midi<=0;
            off_session<=0; off_seq<=0; off_source<=0;
            break_known<=0; last_break_source<=0;
        end else begin
            event_accept<=0; observed_on<=0; observed_off<=0;
            if (phrase_break) begin
                pair_valid<=0; soft_requested<=0;
                break_known<=1; last_break_source<=phrase_break_time_ticks;
            end
            if (barrier) begin
                gate<=0; state<=WAIT_OFF; pending_on<=0; seq_valid<=0;
                stream_session<=session_id; active_note_id<=0; active_session<=session_id;
                pair_valid<=0; soft_requested<=0;
                break_known<=0; last_break_source<=0;
            end else if (state==WAIT_ON) begin
                if (sample_en && !voice_busy) begin
                    observed_on<=1; observed_on_count<=observed_on_count+1'b1;
                    last_observed_time_ticks<=time_ticks; state<=IDLE;
                    soft_requested<=0;
                end
            end else if (state==WAIT_OFF) begin
                if (sample_en && !voice_busy) begin
                    observed_off<=1; observed_off_count<=observed_off_count+1'b1;
                    last_observed_time_ticks<=time_ticks;
                    if (pending_on) begin
                        gate<=1; state<=WAIT_ON; pending_on<=0;
                    end else state<=IDLE;
                end
            end else if (event_valid && event_ready) begin
                event_accept<=1; accepted_count<=accepted_count+1'b1;
                last_accept_time_ticks<=time_ticks;
                pair_valid<=0;
                if (event_session!=session_id || event_role!=0 ||
                    (seq_valid && event_seq<=last_seq)) rejected_count<=rejected_count+1'b1;
                else begin
                    last_seq<=event_seq; seq_valid<=1;
                    if (event_is_on) begin
                        midi<=event_midi; velocity<=event_velocity;
                        active_note_id<=event_note_id; active_session<=event_session;
                        soft_requested<=!phrase_break && pair_valid && !gate &&
                            event_session==off_session && event_seq==off_seq+32'd1 &&
                            event_time_ticks==off_source && event_midi!=off_midi;
                        if (gate) begin
                            gate<=0; pending_on<=1; state<=WAIT_OFF;
                        end else begin gate<=1; state<=WAIT_ON; end
                    end else if (gate && event_note_id==active_note_id && event_session==active_session) begin
                        gate<=0; state<=WAIT_OFF; soft_requested<=0;
                        pair_valid<=!phrase_break && eligible_source; off_midi<=midi;
                        off_session<=event_session; off_seq<=event_seq; off_source<=event_time_ticks;
                    end else stale_off_count<=stale_off_count+1'b1;
                end
            end
        end
    end
endmodule

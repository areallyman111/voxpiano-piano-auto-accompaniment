`timescale 1ns/1ps
// Offline candidate articulation adapter. Its legacy control source is the
// unchanged E54 soft router. It uses a change-commit cause that was already
// published before the paired OFF was accepted; it never waits for a future ON
// to decide whether an observed OFF should have released the voice.
// MIDI/velocity timing and the router's matched-pair/invalid qualification stay
// unchanged. Only an already-marked continuous pair can bridge the OFF sample.
module articulation_retune_adapter(
    input wire clk,rst_n,sample_en,voice_busy,
    input wire clear,recovery_release,
    input wire [31:0] session_id,
    input wire change_commit,commit_prior_active,
    input wire [6:0] commit_prior_midi,commit_new_midi,
    input wire [31:0] commit_prior_id,commit_session,commit_off_seq,
    input wire [63:0] commit_source,
    input wire phrase_break,
    input wire [63:0] phrase_break_source,
    input wire accepted_event,event_is_on,
    input wire [6:0] event_midi,
    input wire [1:0] event_role,
    input wire [31:0] event_session,event_seq,event_note_id,
    input wire [63:0] event_source,
    input wire legacy_gate,legacy_soft_init,
    output wire gate,retune_valid,
    output reg bridge_off,
    output reg [31:0] bridged_count,retune_count
);
    reg [31:0] stream_session;
    reg cause_valid;
    reg [63:0] cause_source;
    reg [31:0] cause_session,cause_seq,cause_id;
    reg [6:0] cause_old_midi,cause_new_midi;
    reg [63:0] pair_source,last_break_source;
    reg [31:0] pair_session,pair_seq;
    reg [6:0] pair_old_midi,pair_new_midi;
    reg break_known;
    wire barrier=clear || recovery_release || session_id!=stream_session;
    wire [63:0] cause_after_break=commit_source-last_break_source;
    wire commit_eligible=!break_known || (cause_after_break!=0 && !cause_after_break[63]);
    wire accepted_off_cause=accepted_event && !event_is_on && event_role==0 &&
        event_session==session_id && cause_valid && event_source==cause_source &&
        event_session==cause_session && event_seq==cause_seq &&
        event_note_id==cause_id && event_midi==cause_old_midi;
    wire accepted_pair_on=accepted_event && event_is_on && event_role==0 &&
        event_session==pair_session && event_seq==pair_seq+32'd1 &&
        event_source==pair_source && event_midi!=pair_old_midi && event_midi==pair_new_midi;
    assign gate=!barrier && (legacy_gate || (bridge_off && !phrase_break));
    assign retune_valid=!barrier && !phrase_break && bridge_off && legacy_gate && legacy_soft_init;
    always @(posedge clk or negedge rst_n)begin
        if(!rst_n)begin
            stream_session<=0;cause_valid<=0;cause_source<=0;cause_session<=0;cause_seq<=0;cause_id<=0;
            cause_old_midi<=0;cause_new_midi<=0;bridge_off<=0;pair_source<=0;pair_session<=0;
            pair_seq<=0;pair_old_midi<=0;pair_new_midi<=0;break_known<=0;last_break_source<=0;
            bridged_count<=0;retune_count<=0;
        end else begin
            if(phrase_break)begin
                cause_valid<=0;bridge_off<=0;break_known<=1;last_break_source<=phrase_break_source;
            end
            if(barrier)begin
                stream_session<=session_id;cause_valid<=0;bridge_off<=0;break_known<=0;last_break_source<=0;
            end else begin
                if(change_commit)begin
                    cause_valid<=!phrase_break && commit_prior_active && commit_eligible &&
                        commit_session==session_id && commit_new_midi!=commit_prior_midi;
                    cause_source<=commit_source;cause_session<=commit_session;cause_seq<=commit_off_seq;
                    cause_id<=commit_prior_id;cause_old_midi<=commit_prior_midi;cause_new_midi<=commit_new_midi;
                end
                if(accepted_event)begin
                    cause_valid<=0;
                    if(!event_is_on)begin
                        bridge_off<=!phrase_break && accepted_off_cause && legacy_gate;
                        if(!phrase_break && accepted_off_cause && legacy_gate)begin
                            pair_source<=event_source;pair_session<=event_session;pair_seq<=event_seq;
                            pair_old_midi<=cause_old_midi;pair_new_midi<=cause_new_midi;
                            bridged_count<=bridged_count+1'b1;
                        end
                    end else if(bridge_off && !accepted_pair_on)bridge_off<=0;
                end
                if(sample_en && !voice_busy && bridge_off && legacy_gate)begin
                    if(retune_valid)retune_count<=retune_count+1'b1;
                    bridge_off<=0;
                end
            end
        end
    end
endmodule

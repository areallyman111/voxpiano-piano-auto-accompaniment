`timescale 1ns/1ps
// E61: FIRST 20 ms / CHANGE 65 ms. E67 C1 harden:
// 1) On pitch_publish latch quantizer+state fields into snap_*.
// 2) Next cycle decide and write FIFO using only snap_* (no live active_midi → fifo CE/D).
module stable_note_events_observed (
    input wire clk, rst_n, clear,
    input wire [63:0] time_ticks,
    input wire pitch_publish, pitch_voiced,
    input wire [23:0] pitch_phase_inc,
    input wire [63:0] pitch_time_ticks,
    output wire event_valid, input wire event_ready,
    output wire event_is_on,
    output wire [6:0] event_midi,
    output wire [15:0] event_velocity,
    output wire [1:0] event_role,
    output wire [31:0] event_session, event_seq, event_note_id,
    output wire [63:0] event_time_ticks,
    output wire recovery_release,
    output reg [31:0] session_id,
    output reg [31:0] overflow_count, out_of_range_count,
    output reg [4:0] max_occupancy,
    output wire [4:0] fifo_occupancy,
    output wire held_observed,
    output wire [6:0] held_midi_observed,
    output wire [31:0] held_note_id_observed,
    output wire [31:0] held_session_observed,
    output wire change_commit,
    output wire commit_prior_active,
    output wire [6:0] commit_prior_midi,
    output wire [6:0] commit_new_midi,
    output wire [31:0] commit_prior_id,
    output wire [31:0] commit_session,
    output wire [31:0] commit_off_seq,
    output wire [63:0] commit_source
);
    localparam [63:0] CONFIRM_FIRST_TICKS  = 64'd1000000;
    localparam [63:0] CONFIRM_CHANGE_TICKS = 64'd3250000;
    localparam [63:0] GAP_TICKS = 64'd600000;

    reg [167:0] fifo [0:15];
    reg [3:0] rd_ptr, wr_ptr;
    reg [4:0] count;
    reg overflow_pulse, clear_seen;
    reg active, candidate_valid;
    reg [6:0] active_midi, candidate_midi;
    reg [31:0] active_id, next_id, next_seq;
    reg [63:0] candidate_since;
    reg last_valid;
    reg [63:0] last_ticks;

    wire gap_reset_live = last_valid && pitch_time_ticks - last_ticks > GAP_TICKS;
    wire [6:0] active_quantized_midi, quantized_midi;
    wire in_range;
    phase_note_quantizer active_quantizer(
        .phase_inc(pitch_phase_inc), .held_valid(active),
        .held_midi(active_midi), .midi(active_quantized_midi), .in_range(in_range));
    phase_note_quantizer candidate_quantizer(
        .phase_inc(pitch_phase_inc), .held_valid(candidate_valid && !gap_reset_live),
        .held_midi(candidate_midi), .midi(quantized_midi), .in_range());

    reg        pub_pending;
    reg        snap_voiced, snap_in_range;
    reg [6:0]  snap_aq_midi, snap_q_midi;
    reg        snap_active, snap_cand_valid;
    reg [6:0]  snap_active_midi, snap_cand_midi;
    reg [31:0] snap_active_id, snap_next_id, snap_next_seq, snap_session;
    reg [63:0] snap_cand_since, snap_time, snap_last_ticks;
    reg        snap_last_valid;

    wire snap_gap = snap_last_valid && (snap_time - snap_last_ticks > GAP_TICKS);
    wire snap_invalid = !snap_voiced || !snap_in_range;
    wire snap_held_return = snap_active && (snap_aq_midi == snap_active_midi);
    wire snap_restart = snap_gap || !snap_cand_valid || (snap_cand_midi != snap_q_midi);
    wire [63:0] snap_need = snap_active ? CONFIRM_CHANGE_TICKS : CONFIRM_FIRST_TICKS;
    wire snap_mature = !snap_restart && (snap_time - snap_cand_since >= snap_need);
    wire change_note = pub_pending && !snap_invalid && !snap_held_return && snap_mature;
    wire stop_note = pub_pending && snap_invalid && snap_active;

    assign change_commit = change_note;
    assign commit_prior_active = snap_active;
    assign commit_prior_midi = snap_active_midi;
    assign commit_new_midi = snap_q_midi;
    assign commit_prior_id = snap_active_id;
    assign commit_session = snap_session;
    assign commit_off_seq = snap_next_seq;
    assign commit_source = snap_time;

    assign recovery_release = clear | overflow_pulse;
    assign event_valid = (count != 0) && !recovery_release;
    assign {event_is_on,event_midi,event_session,event_seq,event_note_id,event_time_ticks} = fifo[rd_ptr];
    assign event_velocity = 16'd52429;
    assign event_role = 2'd0;
    assign fifo_occupancy = count;

    wire pop = event_valid && event_ready;
    wire [1:0] needed = change_note ? (snap_active ? 2'd2 : 2'd1) : (stop_note ? 2'd1 : 2'd0);
    wire [5:0] available = 6'd16 - {1'b0,count} + (pop ? 6'd1 : 6'd0);
    wire [4:0] updated_count = count - (pop ? 5'd1 : 5'd0) + {3'd0,needed};
    wire [3:0] wr_next = wr_ptr + 4'd1;
    wire fifo_failure = pub_pending && ({4'd0,needed} > available);

    always @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            rd_ptr<=0; wr_ptr<=0; count<=0; overflow_pulse<=0; clear_seen<=0;
            session_id<=0; overflow_count<=0; out_of_range_count<=0; max_occupancy<=0;
            active<=0; candidate_valid<=0; active_midi<=0; candidate_midi<=0;
            active_id<=0; next_id<=1; next_seq<=0; candidate_since<=0;
            last_valid<=0; last_ticks<=0; pub_pending<=0;
            snap_voiced<=0; snap_in_range<=0; snap_aq_midi<=0; snap_q_midi<=0;
            snap_active<=0; snap_cand_valid<=0; snap_active_midi<=0; snap_cand_midi<=0;
            snap_active_id<=0; snap_next_id<=1; snap_next_seq<=0; snap_session<=0;
            snap_cand_since<=0; snap_time<=0; snap_last_ticks<=0; snap_last_valid<=0;
        end else begin
            overflow_pulse<=0;
            clear_seen<=clear;
            if (clear) begin
                rd_ptr<=0; wr_ptr<=0; count<=0; active<=0; candidate_valid<=0;
                next_id<=1; next_seq<=0; last_valid<=0; pub_pending<=0;
                if (!clear_seen) session_id<=session_id+1'b1;
            end else if (overflow_pulse) begin
                candidate_valid<=0; pub_pending<=0;
            end else begin
                // Capture PUB → snap (FIFO untouched this cycle).
                if (pitch_publish && !pub_pending) begin
                    pub_pending <= 1'b1;
                    snap_voiced <= pitch_voiced;
                    snap_in_range <= in_range;
                    snap_aq_midi <= active_quantized_midi;
                    snap_q_midi <= quantized_midi;
                    snap_active <= active;
                    snap_cand_valid <= candidate_valid;
                    snap_active_midi <= active_midi;
                    snap_cand_midi <= candidate_midi;
                    snap_active_id <= active_id;
                    snap_next_id <= next_id;
                    snap_next_seq <= next_seq;
                    snap_session <= session_id;
                    snap_cand_since <= candidate_since;
                    snap_time <= pitch_time_ticks;
                    snap_last_ticks <= last_ticks;
                    snap_last_valid <= last_valid;
                end else if (pub_pending) begin
                    if (fifo_failure) begin
                        overflow_count<=overflow_count+1'b1; overflow_pulse<=1;
                        session_id<=session_id+1'b1;
                        rd_ptr<=0; wr_ptr<=0; count<=0; active<=0; candidate_valid<=0;
                        next_id<=1; next_seq<=0; last_valid<=0; pub_pending<=0;
                    end else begin
                        if (pop) rd_ptr<=rd_ptr+1'b1;
                        count<=updated_count;
                        if (updated_count>max_occupancy) max_occupancy<=updated_count;

                        last_valid<=1'b1;
                        last_ticks<=snap_time;
                        if (snap_voiced && !snap_in_range)
                            out_of_range_count<=out_of_range_count+1'b1;

                        if (snap_invalid || snap_held_return) begin
                            candidate_valid<=0;
                        end else if (snap_restart) begin
                            candidate_valid<=1'b1;
                            candidate_midi<=snap_q_midi;
                            candidate_since<=snap_time;
                        end

                        // FIFO data/CE driven only by snap_* registers.
                        if (stop_note) begin
                            fifo[wr_ptr]<={1'b0,snap_active_midi,snap_session,snap_next_seq,snap_active_id,snap_time};
                            wr_ptr<=wr_next;
                            next_seq<=snap_next_seq+1'b1;
                            active<=0;
                        end else if (change_note) begin
                            if (snap_active) begin
                                fifo[wr_ptr]<={1'b0,snap_active_midi,snap_session,snap_next_seq,snap_active_id,snap_time};
                                fifo[wr_next]<={1'b1,snap_q_midi,snap_session,snap_next_seq+32'd1,snap_next_id,snap_time};
                                wr_ptr<=wr_ptr+4'd2;
                                next_seq<=snap_next_seq+32'd2;
                            end else begin
                                fifo[wr_ptr]<={1'b1,snap_q_midi,snap_session,snap_next_seq,snap_next_id,snap_time};
                                wr_ptr<=wr_next;
                                next_seq<=snap_next_seq+1'b1;
                            end
                            active<=1'b1;
                            active_midi<=snap_q_midi;
                            active_id<=snap_next_id;
                            next_id<=snap_next_id+1'b1;
                            candidate_valid<=0;
                        end
                        pub_pending<=0;
                    end
                end else if (pop) begin
                    rd_ptr<=rd_ptr+1'b1;
                    count<=count-5'd1;
                end
            end
        end
    end

    assign held_observed = active;
    assign held_midi_observed = active_midi;
    assign held_note_id_observed = active_id;
    assign held_session_observed = session_id;
endmodule

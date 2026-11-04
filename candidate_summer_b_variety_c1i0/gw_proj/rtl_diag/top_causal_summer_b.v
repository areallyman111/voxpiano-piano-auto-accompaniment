`timescale 1ns / 1ps
// Live mic piano (KW+V4, 2 mel slots) + 《夏天的风》B-variety single-inner auto-accomp.
// KEY0 = accomp enable (locks 60 BPM phase); KEY1 = stop/clear. No upper2 / no PIANO12.
// Demo at fixed 60 BPM; no auto tempo follow in this build.
module top_causal_summer_b(
    input  wire        clk_50m,
    input  wire        key0,
    input  wire        key1,
    output wire        hp_bck, hp_ws, hp_din, pa_en, ext_bclk, ext_lrck, ext_sdata,
    output wire        uart_tx,
    output wire [7:0]  led_o
);
    assign pa_en = 1'b0;
    reg [15:0] por_cnt=0; reg rst_n=0;
    always @(posedge clk_50m) begin
        if (por_cnt!=16'hffff) begin por_cnt<=por_cnt+1'b1; rst_n<=0; end
        else rst_n<=1;
    end
    reg [63:0] time_ticks;
    always @(posedge clk_50m or negedge rst_n)
        if (!rst_n) time_ticks<=0; else time_ticks<=time_ticks+1'b1;
    reg [15:0] ms_div; reg [31:0] time_ms_r;
    always @(posedge clk_50m or negedge rst_n) begin
        if (!rst_n) begin ms_div<=0; time_ms_r<=0; end
        else if (ms_div == 16'd49999) begin ms_div<=0; time_ms_r<=time_ms_r+1'b1; end
        else ms_div<=ms_div+1'b1;
    end
    wire [31:0] time_ms_use = time_ms_r;

    // KEY debounce (same mature pattern as E67 follow/cos_live)
    reg [19:0] db0, db1; reg k0_s, k1_s, k0_d, k1_d;
    always @(posedge clk_50m or negedge rst_n) begin
        if (!rst_n) begin db0<=0; db1<=0; k0_s<=1; k1_s<=1; k0_d<=1; k1_d<=1; end
        else begin
            db0 <= key0 ? 20'd0 : ((db0==20'hfffff)?db0:db0+1'b1);
            db1 <= key1 ? 20'd0 : ((db1==20'hfffff)?db1:db1+1'b1);
            if (db0==20'hfffff) k0_s<=0; else if (key0) k0_s<=1;
            if (db1==20'hfffff) k1_s<=0; else if (key1) k1_s<=1;
            k0_d<=k0_s; k1_d<=k1_s;
        end
    end
    wire key0_fall = k0_d & ~k0_s;
    wire key1_fall = k1_d & ~k1_s;

    reg auto_harm;
    always @(posedge clk_50m or negedge rst_n) begin
        if (!rst_n) auto_harm<=0;
        else if (key1_fall) auto_harm<=0;
        else if (key0_fall) auto_harm<=~auto_harm;
    end
    wire path_clear = key1_fall;

    wire sample_en, adc_trig; wire signed [15:0] pcm;
    audio_right16 serial(.clk(clk_50m),.rst_n(rst_n),.pcm(pcm),.sample_en(sample_en),
        .adc_trig(adc_trig),.bclk(hp_bck),.lrck(hp_ws),.sdata(hp_din));
    assign ext_bclk=hp_bck; assign ext_lrck=hp_ws; assign ext_sdata=hp_din;

    wire [12:0] adcbit; wire mic_tick;
    mic_adc_frontend frontend(.clk(clk_50m),.rst_n(rst_n),.adc_trig(adc_trig),
        .adcbit(adcbit),.mic_tick(mic_tick));

    wire pitch_publish, pitch_voiced, voice_valid;
    wire [23:0] pitch_phase_inc, legacy_phase; wire [63:0] pitch_time_ticks;
    voice_pitch_tracker tracker(.clk_50m(clk_50m),.rst_n(rst_n),.sample_tick(mic_tick),
        .mic_adc(adcbit),.out_phase_inc(legacy_phase),.voice_valid(voice_valid),.schmitt_out(),
        .time_ticks(time_ticks),.pitch_publish(pitch_publish),.pitch_voiced(pitch_voiced),
        .pitch_phase_inc(pitch_phase_inc),.pitch_time_ticks(pitch_time_ticks));

    wire event_valid, event_ready, event_is_on, recovery_release;
    wire [6:0] event_midi; wire [15:0] event_velocity; wire [1:0] event_role;
    wire [31:0] event_session, event_seq, event_note_id, session_id, overflow_count, out_of_range_count;
    wire [63:0] event_time_ticks; wire [4:0] max_occupancy, fifo_occupancy;
    wire held_observed;
    wire [6:0] held_midi_observed;
    wire [31:0] held_note_id_observed, held_session_observed;
    wire change_commit, commit_prior_active;
    wire [6:0] commit_prior_midi, commit_new_midi;
    wire [31:0] commit_prior_id, commit_session, commit_off_seq;
    wire [63:0] commit_source;
    stable_note_events_observed events(.clk(clk_50m),.rst_n(rst_n),.clear(path_clear),.time_ticks(time_ticks),
        .pitch_publish(pitch_publish),.pitch_voiced(pitch_voiced),
        .pitch_phase_inc(pitch_phase_inc),.pitch_time_ticks(pitch_time_ticks),
        .event_valid(event_valid),.event_ready(event_ready),.event_is_on(event_is_on),
        .event_midi(event_midi),.event_velocity(event_velocity),.event_role(event_role),
        .event_session(event_session),.event_seq(event_seq),.event_note_id(event_note_id),
        .event_time_ticks(event_time_ticks),.recovery_release(recovery_release),
        .session_id(session_id),.overflow_count(overflow_count),
        .out_of_range_count(out_of_range_count),.max_occupancy(max_occupancy),
        .fifo_occupancy(fifo_occupancy),
        .held_observed(held_observed),.held_midi_observed(held_midi_observed),
        .held_note_id_observed(held_note_id_observed),.held_session_observed(held_session_observed),
        .change_commit(change_commit),.commit_prior_active(commit_prior_active),
        .commit_prior_midi(commit_prior_midi),.commit_new_midi(commit_new_midi),
        .commit_prior_id(commit_prior_id),.commit_session(commit_session),
        .commit_off_seq(commit_off_seq),.commit_source(commit_source));

    wire legacy_gate, voice_busy, attack_observed, soft_init, retune_observed;
    wire [6:0] raw_midi; wire raw_in_range;
    wire [6:0] midi; wire [15:0] velocity;
    wire [31:0] active_note_id, active_session;
    wire phrase_break = pitch_publish && (!pitch_voiced || !raw_in_range);
    melody_event_router_soft router(.clk(clk_50m),.rst_n(rst_n),.clear(path_clear),
        .recovery_release(recovery_release),.session_id(session_id),.time_ticks(time_ticks),
        .sample_en(sample_en),.voice_busy(voice_busy),
        .event_valid(event_valid),.event_ready(event_ready),.event_is_on(event_is_on),
        .event_midi(event_midi),.event_velocity(event_velocity),.event_role(event_role),
        .event_session(event_session),.event_seq(event_seq),.event_note_id(event_note_id),
        .event_time_ticks(event_time_ticks),
        .phrase_break(phrase_break),
        .phrase_break_time_ticks(pitch_time_ticks),.soft_init(soft_init),
        .gate(legacy_gate),.midi(midi),.velocity(velocity),
        .active_note_id(active_note_id),.active_session(active_session),
        .event_accept(),.observed_on(),.observed_off(),
        .last_accept_time_ticks(),.last_observed_time_ticks(),
        .accepted_count(),.observed_on_count(),.observed_off_count(),
        .stale_off_count(),.rejected_count());

    wire event_hs = event_valid && event_ready;
    wire gate, retune_valid, bridge_off;
    wire [31:0] bridged_count, retune_count;
    articulation_retune_adapter adapter(
        .clk(clk_50m),.rst_n(rst_n),.sample_en(sample_en),.voice_busy(voice_busy),
        .clear(path_clear),.recovery_release(recovery_release),.session_id(session_id),
        .change_commit(change_commit),.commit_prior_active(commit_prior_active),
        .commit_prior_midi(commit_prior_midi),.commit_new_midi(commit_new_midi),
        .commit_prior_id(commit_prior_id),.commit_session(commit_session),
        .commit_off_seq(commit_off_seq),.commit_source(commit_source),
        .phrase_break(phrase_break),.phrase_break_source(pitch_time_ticks),
        .accepted_event(event_hs),.event_is_on(event_is_on),.event_midi(event_midi),
        .event_role(event_role),.event_session(event_session),.event_seq(event_seq),
        .event_note_id(event_note_id),.event_source(event_time_ticks),
        .legacy_gate(legacy_gate),.legacy_soft_init(soft_init),
        .gate(gate),.retune_valid(retune_valid),.bridge_off(bridge_off),
        .bridged_count(bridged_count),.retune_count(retune_count));

    phase_note_quantizer raw_quantizer(
        .phase_inc(pitch_phase_inc),.held_valid(1'b0),.held_midi(7'd0),
        .midi(raw_midi),.in_range(raw_in_range));

    wire [23:0] timbre_phase;
    midi_phase_lut lut_mel(.midi(midi),.phase_inc(timbre_phase));
    reg [23:0] held_pub_phase; reg gate_d;
    wire gate_rise = gate && !gate_d;
    wire [23:0] pulled_phase; wire phase_pulled; wire [31:0] pull_count;
    repeat_phase_pull pull_u(
        .clk(clk_50m), .rst_n(rst_n), .clear(path_clear),
        .time_ticks(time_ticks), .strike(gate_rise),
        .phase_in(pitch_phase_inc), .phase_out(pulled_phase),
        .pulled(phase_pulled), .pull_count(pull_count));
    wire [23:0] voice_phase_inc = gate_rise ? pulled_phase : held_pub_phase;
    always @(posedge clk_50m or negedge rst_n) begin
        if (!rst_n) begin held_pub_phase<=0; gate_d<=0; end
        else begin
            if (gate_rise) held_pub_phase<=pulled_phase;
            gate_d<=gate;
        end
    end

    // ---- B-variety accomp path (snoop mel events; never blocks mel event_ready) ----
    wire fifo_empty, fifo_full, head_valid;
    wire [31:0] harm_drop;
    wire head_is_on; wire [6:0] head_midi; wire [15:0] head_vel; wire [31:0] head_tms;
    reg  mel_to_eng, pop_ack, launch_pend, eng_busy_d;
    reg  eng_mel_on; reg [6:0] eng_mel_midi;
    wire eng_busy;

    harm_event_fifo #(.DEPTH(8)) hfifo (
        .clk(clk_50m), .rst_n(rst_n), .clear(path_clear || !auto_harm),
        .push(auto_harm && event_hs),
        .push_is_on(event_is_on), .push_midi(event_midi),
        .push_vel(event_velocity), .push_time_ms(time_ms_use),
        .pop_ack(pop_ack), .empty(fifo_empty), .full(fifo_full),
        .head_valid(head_valid),
        .head_is_on(head_is_on), .head_midi(head_midi), .head_vel(head_vel),
        .head_time_ms(head_tms), .drop_count(harm_drop)
    );

    // Feed engine when idle enough; pop after one-cycle mel_event_valid issued
    always @(posedge clk_50m or negedge rst_n) begin
        if (!rst_n) begin
            mel_to_eng<=0; pop_ack<=0; launch_pend<=0; eng_busy_d<=0;
            eng_mel_on<=0; eng_mel_midi<=0;
        end else begin
            eng_busy_d <= eng_busy;
            mel_to_eng <= 1'b0;
            pop_ack <= 1'b0;
            if (path_clear || !auto_harm) begin
                launch_pend <= 1'b0;
            end else if (!launch_pend && head_valid) begin
                mel_to_eng   <= 1'b1;
                eng_mel_on   <= head_is_on;
                eng_mel_midi <= head_midi;
                launch_pend  <= 1'b1;
                pop_ack      <= 1'b1;
            end else if (launch_pend) begin
                launch_pend <= 1'b0;
            end
        end
    end

    wire strike_valid, release_valid, release_all;
    wire [6:0] strike_midi, release_midi;
    wire [15:0] strike_vel;
    wire chord_valid; wire [7:0] chord_sym_id; wire [11:0] chord_pcs;
    wire [31:0] local_ms, half_idx; wire [1:0] onset_cnt; wire phase_locked;

    b_variety_engine u_eng (
        .clk(clk_50m), .rst_n(rst_n),
        .clear(path_clear), .enable(auto_harm),
        .wall_time_ms(time_ms_use),
        .mel_event_valid(mel_to_eng), .mel_is_on(eng_mel_on), .mel_midi(eng_mel_midi),
        .busy(eng_busy),
        .strike_valid(strike_valid), .strike_midi(strike_midi), .strike_vel(strike_vel),
        .release_valid(release_valid), .release_midi(release_midi), .release_all(release_all),
        .chord_valid(chord_valid), .chord_sym_id(chord_sym_id), .chord_pcs(chord_pcs),
        .local_ms(local_ms), .half_idx(half_idx), .onset_cnt(onset_cnt), .phase_locked(phase_locked)
    );

    wire [23:0] strike_phase;
    midi_phase_lut lut_acc(.midi(strike_midi), .phase_inc(strike_phase));

    wire acc_on, acc_off, acc_off_all, acc_load_hi, force_ow;
    wire [6:0] acc_midi; wire [23:0] acc_phase; wire [15:0] acc_vel;
    wire [31:0] drv_omit; wire slot2_live, slot3_live;
    wire [6:0] slot2_midi, slot3_midi;
    b_acc_one_driver drv (
        .clk(clk_50m), .rst_n(rst_n), .clear_all(path_clear), .enable(auto_harm),
        .strike_valid(strike_valid), .strike_midi(strike_midi),
        .strike_vel(strike_vel), .strike_phase(strike_phase),
        .release_valid(release_valid), .release_midi(release_midi),
        .release_all(release_all || path_clear),
        .acc_on(acc_on), .acc_off(acc_off), .acc_off_all(acc_off_all),
        .acc_load_hi(acc_load_hi), .force_overwrite(force_ow),
        .acc_midi(acc_midi), .acc_phase(acc_phase), .acc_vel(acc_vel),
        .omit_pulse_count(drv_omit),
        .slot2_live(slot2_live), .slot3_live(slot3_live),
        .slot2_midi(slot2_midi), .slot3_midi(slot3_midi)
    );

    wire [31:0] deadline_count, saturation_count, steal_count, omit_count;
    wire [10:0] max_cycles; wire [3:0] dbg_valid;
    voice_piano_demo4 voice(
        .clk(clk_50m), .rst_n(rst_n), .sample_en(sample_en), .clear_all(path_clear),
        .mel_gate(gate), .mel_phase(voice_phase_inc), .mel_vel(velocity),
        .mel_tphase(timbre_phase),
        .acc_on(acc_on), .acc_off(acc_off), .acc_off_all(acc_off_all),
        .acc_load_hi(acc_load_hi), .force_overwrite(force_ow),
        .acc_midi(acc_midi), .acc_phase(acc_phase), .acc_vel(acc_vel),
        .sample_out(pcm), .busy(voice_busy), .attack_observed(attack_observed),
        .deadline_count(deadline_count), .saturation_count(saturation_count),
        .steal_count(steal_count), .omit_count(omit_count),
        .max_cycles(max_cycles), .dbg_valid(dbg_valid)
    );
    assign retune_observed = 1'b0;

    // LED active-low: [0]voiced [1]any [2]deadline [3]auto [4]eng_busy
    // [5]chord [6]fifo_drop [7]heartbeat
    assign led_o = {
        ~time_ticks[24],
        ~(harm_drop != 0),
        ~chord_valid,
        ~eng_busy,
        ~auto_harm,
        ~(deadline_count != 0),
        ~(|dbg_valid),
        ~voice_valid
    };

    assign uart_tx = 1'b1;
endmodule

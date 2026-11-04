// E62 board listen candidate (independent of E60/E61 bitstream/LATEST):
// E61 hammer-hold (20 ms / 65 ms / gate-rise pub.phase / retune=0) plus
// causal past-only approximate-repeat Hz pull (<=30c within ~50c match).
// First note / empty history / true semitone: no pull. No future median.
// MIDI LUT selects timbre bank only. DIAG_BUILD_TAG = E62_LIGHT_REPEAT_PULL_20261102.
module top_mic_local_v4_onset_diag_v3(
    input wire clk_50m,
    output wire hp_bck, hp_ws, hp_din, pa_en, ext_bclk, ext_lrck, ext_sdata,
    output wire uart_tx,
    output wire [7:0] led_o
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
    stable_note_events_observed events(.clk(clk_50m),.rst_n(rst_n),.clear(1'b0),.time_ticks(time_ticks),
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
    wire [6:0] raw_midi;
    wire raw_in_range;
    wire [6:0] midi; wire [15:0] velocity;
    wire [31:0] active_note_id, active_session;
    wire phrase_break = pitch_publish && (!pitch_voiced || !raw_in_range);
    melody_event_router_soft router(.clk(clk_50m),.rst_n(rst_n),.clear(1'b0),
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
    wire [7:0] event_source = 8'd0;
    wire router_busy = !event_ready;

    wire gate, retune_valid, bridge_off;
    wire [31:0] bridged_count, retune_count;
    articulation_retune_adapter adapter(
        .clk(clk_50m),.rst_n(rst_n),.sample_en(sample_en),.voice_busy(voice_busy),
        .clear(1'b0),.recovery_release(recovery_release),.session_id(session_id),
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
    reg prev_pub_valid, prev_pub_voiced, prev_pub_in_range;
    reg [23:0] prev_pub_phase_inc;
    reg [63:0] prev_pub_time_ticks;
    always @(posedge clk_50m or negedge rst_n) begin
        if (!rst_n) begin
            prev_pub_valid<=0; prev_pub_voiced<=0; prev_pub_in_range<=0;
            prev_pub_phase_inc<=0; prev_pub_time_ticks<=0;
        end else if (pitch_publish) begin
            prev_pub_valid<=1; prev_pub_voiced<=pitch_voiced;
            prev_pub_in_range<=raw_in_range;
            prev_pub_phase_inc<=pitch_phase_inc; prev_pub_time_ticks<=pitch_time_ticks;
        end
    end

    wire [23:0] timbre_phase;
    midi_phase_lut lut(.midi(midi),.phase_inc(timbre_phase));
    // Latch continuous (optionally pulled) pub.phase on gate 0→1.
    // Bridged CHANGE keeps gate high so phase is not refreshed → no re-hammer.
    // Combinational mux on the rise edge so the attack sample sees live phase
    // (NBA into held alone would be one cycle late).
    reg [23:0] held_pub_phase;
    reg gate_d;
    wire gate_rise = gate && !gate_d;
    wire [23:0] pulled_phase;
    wire phase_pulled;
    wire [31:0] pull_count;
    // clear=0: only 2s silence expiry (and rst). Do not wipe on phrase_break —
    // release→same-ish reattack is exactly when past-only pull should fire.
    repeat_phase_pull pull_u(
        .clk(clk_50m), .rst_n(rst_n), .clear(1'b0),
        .time_ticks(time_ticks), .strike(gate_rise),
        .phase_in(pitch_phase_inc), .phase_out(pulled_phase),
        .pulled(phase_pulled), .pull_count(pull_count));
    wire [23:0] voice_phase_inc = gate_rise ? pulled_phase : held_pub_phase;
    always @(posedge clk_50m or negedge rst_n) begin
        if (!rst_n) begin
            held_pub_phase <= 24'd0;
            gate_d <= 1'b0;
        end else begin
            if (gate_rise)
                held_pub_phase <= pulled_phase;
            gate_d <= gate;
        end
    end
    wire retune_valid_voice = 1'b0; // hammer-hold: never retune inside a note
    wire [31:0] deadline_count, saturation_count, steal_count; wire [9:0] max_cycles;
    voice_piano_retune voice(.clk(clk_50m),.rst_n(rst_n),.sample_en(sample_en),.gate(gate),
        .retune_valid(retune_valid_voice),.retune_phase(voice_phase_inc),
        .breath_pres(velocity),.phase_inc(voice_phase_inc),.timbre_phase(timbre_phase),
        .sample_out(pcm),
        .busy(voice_busy),.attack_observed(attack_observed),.retune_observed(retune_observed),
        .deadline_count(deadline_count),.saturation_count(saturation_count),
        .steal_count(steal_count),.max_cycles(max_cycles));

    wire export_valid, export_ready, window_active, export_busy, incomplete;
    wire [159:0] export_data;
    wire [31:0] gen_pub, gen_evt, gen_atk, store_pub, store_evt, store_atk;
    wire [31:0] drop_pub, drop_evt, drop_atk, windows_completed, win_id, export_rec_count;
    wire [31:0] uart_bytes; wire uart_busy;

    onset_window_capture_v3 onset_cap(
        .clk(clk_50m), .rst_n(rst_n), .time_ticks(time_ticks),
        .pitch_publish(pitch_publish), .pitch_voiced(pitch_voiced),
        .pitch_phase_inc(pitch_phase_inc), .pitch_time_ticks(pitch_time_ticks),
        .event_hs(event_hs), .event_is_on(event_is_on), .event_midi(event_midi),
        .event_session(event_session), .event_seq(event_seq), .event_note_id(event_note_id),
        .event_time_ticks(event_time_ticks),
        .event_role(event_role), .event_velocity(event_velocity), .event_source(event_source),
        .attack_predicate(attack_observed),
        .prev_pub_valid(prev_pub_valid), .prev_pub_voiced(prev_pub_voiced),
        .prev_pub_in_range(prev_pub_in_range), .prev_pub_phase_inc(prev_pub_phase_inc),
        .prev_pub_time_ticks(prev_pub_time_ticks),
        .held_valid(held_observed), .held_midi(held_midi_observed),
        .held_note_id(held_note_id_observed), .held_session(held_session_observed),
        .router_midi(midi), .router_note_id(active_note_id), .router_session(active_session),
        .router_velocity(velocity), .router_busy(router_busy),
        .attack_observed(attack_observed), .attack_midi(midi),
        .attack_note_id(active_note_id), .attack_session(active_session), .gate(gate),
        .export_ready(export_ready), .export_valid(export_valid), .export_data(export_data),
        .window_active(window_active), .export_busy(export_busy), .incomplete(incomplete),
        .gen_pub(gen_pub), .gen_evt(gen_evt), .gen_atk(gen_atk),
        .store_pub(store_pub), .store_evt(store_evt), .store_atk(store_atk),
        .drop_pub(drop_pub), .drop_evt(drop_evt), .drop_atk(drop_atk),
        .windows_completed(windows_completed), .win_id(win_id),
        .export_rec_count(export_rec_count),
        .pub_capacity(), .evt_capacity(), .atk_capacity());

    diag_uart_tx_v3 #(.CLKS_PER_BIT(200)) uart(
        .clk(clk_50m), .rst_n(rst_n),
        .export_valid(export_valid), .export_data(export_data), .export_ready(export_ready),
        .uart_tx(uart_tx), .bytes_sent(uart_bytes), .framing_busy(uart_busy));

    assign led_o = {
        ~time_ticks[24],
        ~(deadline_count!=0),
        ~(overflow_count!=0),
        ~incomplete,
        ~(|{drop_pub,drop_evt,drop_atk}),
        ~(export_busy||uart_busy),
        ~(|{bridge_off,retune_observed}),
        ~voice_valid
    };
endmodule

`timescale 1ns / 1ps
// B-variety @60BPM. Sequential inner pick (53..67) — no nested unrolled loops.
module b_variety_engine (
    input  wire        clk,
    input  wire        rst_n,
    input  wire        clear,
    input  wire        enable,
    input  wire [31:0] wall_time_ms,
    input  wire        mel_event_valid,
    input  wire        mel_is_on,
    input  wire [6:0]  mel_midi,
    output wire        busy,
    output reg         strike_valid,
    output reg  [6:0]  strike_midi,
    output reg  [15:0] strike_vel,
    output reg         release_valid,
    output reg  [6:0]  release_midi,
    output reg         release_all,
    output wire        chord_valid,
    output wire [7:0]  chord_sym_id,
    output wire [11:0] chord_pcs,
    output reg  [31:0] local_ms,
    output reg  [31:0] half_idx,
    output reg  [1:0]  onset_cnt,
    output reg         phase_locked
);
    localparam [31:0] PERIOD=1000, HALF=500, NONE=32'hFFFF_FFFF;
    localparam integer LO=53, HI=67;
    localparam [1:0] ST_RUN=0, ST_PICK=1, ST_COMMIT=2;

    reg enable_d;
    reg [31:0] wall_ms_d, new_local, next_half_due, last_on_ms, rest_ms, live_deadline;
    reg [31:0] recent_t [0:15];
    reg [3:0] recent_wr;
    reg [4:0] recent_cnt;
    reg tick_10ms, half_fire, half_fire_d, in_rest, live, prev_valid, pending_on;
    reg [3:0] ms10;
    reg [6:0] mel_p [0:7], live_midi, prev_midi, pending_midi, pick_p, best_p;
    reg [7:0] mel_v;
    reg [15:0] pending_vel, pending_gate, pick_gate, pick_vel;
    reg [1:0] pst; // pick state
    reg [31:0] best_sc, sc_i;
    reg pick_have, room_ok;
    integer k, qq;

    wire mel_any = |mel_v;
    wire harm_busy, harm_change;
    wire [3:0] chord_root, chord_pc0, chord_pc1, chord_pc3;
    wire [6:0] chord_bass;
    wire chord_has_pc3;
    wire [11:0] chord_pcs_w;
    wire [7:0] chord_sym_w;
    wire chord_valid_w;
    assign chord_valid=chord_valid_w; assign chord_sym_id=chord_sym_w; assign chord_pcs=chord_pcs_w;

    reg harm_ev_valid, harm_ev_on; reg [6:0] harm_ev_midi; reg [31:0] harm_ev_tms;

    b_harmony_soft u_harm (
        .clk(clk), .rst_n(rst_n),
        .clear(clear || (enable_d && !enable) || !phase_locked),
        .enable(enable && phase_locked),
        .event_valid(harm_ev_valid), .event_is_on(harm_ev_on),
        .event_midi(harm_ev_midi), .event_time_ms(harm_ev_tms),
        .tick_10ms(tick_10ms), .time_ms(local_ms), .busy(harm_busy),
        .chord_valid(chord_valid_w), .chord_sym_id(chord_sym_w), .chord_pcs(chord_pcs_w),
        .chord_root(chord_root), .chord_bass(chord_bass),
        .chord_pc0(chord_pc0), .chord_pc1(chord_pc1), .chord_pc3(chord_pc3),
        .chord_has_pc3(chord_has_pc3), .chord_change(harm_change)
    );

    wire strike_req; wire [15:0] gate_ms, vel_q16;
    wire [3:0] reason_code; wire [2:0] role_code;
    wire [7:0] support_sym_id; wire support_valid;
    wire [31:0] response_beat, last_response_beat;

    b_variety_decide u_dec (
        .clk(clk), .rst_n(rst_n),
        .clear(clear || (enable_d && !enable) || !phase_locked),
        .enable(enable && phase_locked),
        .half_fire(half_fire), .half_idx(half_idx), .time_ms(local_ms),
        .onset_cnt(onset_cnt), .chord_valid(chord_valid_w), .chord_sym_id(chord_sym_w),
        .mel_any(mel_any), .live_inner(live), .last_on_ms(last_on_ms), .recent_cnt(recent_cnt),
        .strike_req(strike_req), .gate_ms(gate_ms), .vel_q16(vel_q16),
        .reason_code(reason_code), .role_code(role_code),
        .support_sym_id(support_sym_id), .support_valid(support_valid),
        .response_beat(response_beat), .last_response_beat(last_response_beat)
    );

    assign busy = harm_busy | (pst != ST_RUN) | pending_on;

    function automatic [0:0] unsafe1;
        input [6:0] midi; input excl;
        reg [6:0] d; integer i;
        begin
            unsafe1 = 0;
            if (!chord_valid_w || !chord_pcs_w[midi%12]) unsafe1=1;
            for (i=0;i<8;i=i+1) if (mel_v[i]) begin
                if (midi>=mel_p[i]) unsafe1=1;
                d=(midi>mel_p[i])?(midi-mel_p[i]):(mel_p[i]-midi);
                if (d==1||d==2||d==13) unsafe1=1;
            end
            if (live && !excl) begin
                d=(midi>live_midi)?(midi-live_midi):(live_midi-midi);
                if (d<5) unsafe1=1;
            end
        end
    endfunction

    always @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            enable_d<=0; wall_ms_d<=0; phase_locked<=0; local_ms<=0; half_idx<=0;
            tick_10ms<=0; half_fire<=0; half_fire_d<=0; next_half_due<=0; ms10<=0;
            mel_v<=0; onset_cnt<=0; last_on_ms<=NONE; rest_ms<=0; in_rest<=0;
            recent_wr<=0; recent_cnt<=0;
            live<=0; live_midi<=0; live_deadline<=0; prev_midi<=60; prev_valid<=0;
            pending_on<=0; pst<=ST_RUN;
            strike_valid<=0; strike_midi<=0; strike_vel<=0;
            release_valid<=0; release_midi<=0; release_all<=0;
            harm_ev_valid<=0; harm_ev_on<=0; harm_ev_midi<=0; harm_ev_tms<=0;
            for (k=0;k<16;k=k+1) recent_t[k]<=NONE;
            for (k=0;k<8;k=k+1) mel_p[k]<=0;
        end else begin
            tick_10ms<=0; half_fire<=0;
            strike_valid<=0; release_valid<=0; release_all<=0; harm_ev_valid<=0;
            half_fire_d<=half_fire;
            enable_d<=enable; wall_ms_d<=wall_time_ms;

            if (clear || (enable_d && !enable)) begin
                if (live||pending_on) release_all<=1;
                phase_locked<=0; local_ms<=0; half_idx<=0; next_half_due<=0;
                mel_v<=0; onset_cnt<=0; last_on_ms<=NONE; in_rest<=0;
                live<=0; pending_on<=0; pst<=ST_RUN; recent_cnt<=0; recent_wr<=0;
                for (k=0;k<16;k=k+1) recent_t[k]<=NONE;
            end else if (!enable_d && enable) begin
                phase_locked<=1; local_ms<=0; half_idx<=0;
                half_fire<=1; next_half_due<=HALF; ms10<=0; half_idx<=0;
                onset_cnt<=0; last_on_ms<=NONE; mel_v<=0; in_rest<=0;
                live<=0; pending_on<=0; prev_valid<=0; prev_midi<=60; pst<=ST_RUN;
                recent_wr<=0; recent_cnt<=0;
                for (k=0;k<16;k=k+1) recent_t[k]<=NONE;
            end else if (enable && phase_locked) begin
                new_local = local_ms;
                if (wall_time_ms != wall_ms_d) begin
                    new_local = local_ms + (wall_time_ms - wall_ms_d);
                    local_ms <= new_local;
                end

                if (pending_on && pst==ST_RUN) begin
                    strike_valid<=1; strike_midi<=pending_midi; strike_vel<=pending_vel;
                    live<=1; live_midi<=pending_midi;
                    live_deadline<=new_local+pending_gate; pending_on<=0;
                end

                if (mel_event_valid) begin
                    harm_ev_valid<=1; harm_ev_on<=mel_is_on;
                    harm_ev_midi<=mel_midi; harm_ev_tms<=new_local;
                    if (mel_is_on) begin
                        if (!mel_v[0]) begin mel_v[0]<=1; mel_p[0]<=mel_midi; end
                        else if (!mel_v[1]) begin mel_v[1]<=1; mel_p[1]<=mel_midi; end
                        else if (!mel_v[2]) begin mel_v[2]<=1; mel_p[2]<=mel_midi; end
                        else if (!mel_v[3]) begin mel_v[3]<=1; mel_p[3]<=mel_midi; end
                        else if (!mel_v[4]) begin mel_v[4]<=1; mel_p[4]<=mel_midi; end
                        else if (!mel_v[5]) begin mel_v[5]<=1; mel_p[5]<=mel_midi; end
                        else if (!mel_v[6]) begin mel_v[6]<=1; mel_p[6]<=mel_midi; end
                        else if (!mel_v[7]) begin mel_v[7]<=1; mel_p[7]<=mel_midi; end
                        if (onset_cnt<2) onset_cnt<=onset_cnt+1'b1;
                        last_on_ms<=new_local; in_rest<=0;
                        recent_t[recent_wr]<=new_local; recent_wr<=recent_wr+1'b1;
                    end else begin
                        for (k=0;k<8;k=k+1)
                            if (mel_v[k] && mel_p[k]==mel_midi) mel_v[k]<=0;
                    end
                end
                if (!mel_any) begin if (!in_rest) begin in_rest<=1; rest_ms<=new_local; end
                end else in_rest<=0;

                if (wall_time_ms != wall_ms_d) begin
                    // Assume +1ms steps (board ms_div); accumulate sub-counters
                    if ((wall_time_ms - wall_ms_d) == 32'd1) begin
                        ms10 <= ms10 + 1'b1;
                        if (ms10 == 4'd9) begin
                            ms10 <= 0;
                            tick_10ms <= 1;
                            recent_cnt = 0;
                            for (k=0;k<16;k=k+1)
                                if (recent_t[k]!=NONE && new_local>=recent_t[k] &&
                                    (new_local-recent_t[k])<(PERIOD*2)) recent_cnt=recent_cnt+1'b1;
                            if (live && !pending_on && pst==ST_RUN) begin
                                if (new_local>=live_deadline || unsafe1(live_midi,1) ||
                                    (!mel_any && in_rest && (new_local-rest_ms)>=500)) begin
                                    release_valid<=1; release_midi<=live_midi; live<=0;
                                end
                            end
                        end
                    end
                    if (new_local >= next_half_due) begin
                        half_fire <= 1;
                        half_idx <= half_idx + 1'b1;
                        next_half_due <= next_half_due + HALF;
                    end
                end

                // start pick one cycle after decide
                if (half_fire_d && strike_req && pst==ST_RUN) begin
                    pst<=ST_PICK; pick_p<=LO; best_sc<=32'h7fffffff; pick_have<=0;
                    pick_gate<=gate_ms; pick_vel<=vel_q16;
                end

                // sequential pick one pitch/cycle
                if (pst==ST_PICK) begin
                    if (chord_pcs_w[pick_p%12] && !unsafe1(pick_p[6:0],1)) begin
                        begin : score
                            integer motion, regist, mdup, miss;
                            reg [11:0] supplied, after, character;
                            motion = ((pick_p>(prev_valid?prev_midi:7'd64))?(pick_p-(prev_valid?prev_midi:7'd64)):((prev_valid?prev_midi:7'd64)-pick_p))*26;
                            regist = ((pick_p>64)?(pick_p-64):(64-pick_p))*6;
                            mdup=0;
                            for (qq=0;qq<8;qq=qq+1)
                                if (mel_v[qq] && (mel_p[qq]%12==pick_p%12)) mdup=mdup+46;
                            character=0; character[chord_pc1]=1;
                            if (chord_has_pc3) character[chord_pc3]=1;
                            supplied=0;
                            for (qq=0;qq<8;qq=qq+1) if (mel_v[qq]) supplied[mel_p[qq]%12]=1;
                            after=supplied; after[pick_p%12]=1; miss=0;
                            if (character[chord_pc1]&&!after[chord_pc1]) miss=miss+56;
                            if (chord_has_pc3&&character[chord_pc3]&&!after[chord_pc3]) miss=miss+56;
                            room_ok=0;
                            // cheap room: check 3 samples instead of full 60..71
                            if (chord_pcs_w[60%12] && !unsafe1(7'd60,0)) room_ok=1;
                            if (chord_pcs_w[64%12] && !unsafe1(7'd64,0)) room_ok=1;
                            if (chord_pcs_w[67%12] && !unsafe1(7'd67,0)) room_ok=1;
                            sc_i = motion+regist+mdup+miss+(room_ok?0:256);
                            if (!pick_have || sc_i < best_sc) begin
                                best_sc<=sc_i; best_p<=pick_p[6:0]; pick_have<=1;
                            end
                        end
                    end
                    if (pick_p==HI) pst<=ST_COMMIT; else pick_p<=pick_p+1'b1;
                end else if (pst==ST_COMMIT) begin
                    pst<=ST_RUN;
                    if (pick_have) begin
                        if (live && live_midi==best_p && new_local<live_deadline && !unsafe1(best_p,1)) begin
                        end else if (live) begin
                            release_valid<=1; release_midi<=live_midi; live<=0;
                            pending_on<=1; pending_midi<=best_p;
                            pending_vel<=pick_vel; pending_gate<=pick_gate;
                            prev_midi<=best_p; prev_valid<=1;
                        end else begin
                            strike_valid<=1; strike_midi<=best_p; strike_vel<=pick_vel;
                            live<=1; live_midi<=best_p;
                            live_deadline<=new_local+pick_gate;
                            prev_midi<=best_p; prev_valid<=1;
                        end
                    end
                end
            end
        end
    end
endmodule

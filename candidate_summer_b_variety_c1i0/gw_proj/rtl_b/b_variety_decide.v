`timescale 1ns / 1ps
// Port of steady_beat_variety.Controller.decide (60 BPM, period=1000ms).
// Evaluates once per half-beat when half_fire pulses; emits strike_req or skip reason.
module b_variety_decide (
    input  wire        clk,
    input  wire        rst_n,
    input  wire        clear,
    input  wire        enable,
    input  wire        half_fire,       // 1-cycle at half-beat boundary
    input  wire [31:0] half_idx,        // next_half value before increment (0,1,2,...)
    input  wire [31:0] time_ms,         // local ms since enable (phase0)
    input  wire [1:0]  onset_cnt,       // saturates at 2
    input  wire        chord_valid,
    input  wire [7:0]  chord_sym_id,    // opaque id for change detect
    input  wire        mel_any,
    input  wire        live_inner,
    input  wire [31:0] last_on_ms,      // local; 0xFFFF_FFFF = none
    input  wire [4:0]  recent_cnt,      // onsets in last 2 beats
    output reg         strike_req,
    output reg  [15:0] gate_ms,         // gate_beats * 1000
    output reg  [15:0] vel_q16,         // velocity * 65536
    output reg  [3:0]  reason_code,
    output reg  [2:0]  role_code,
    output reg  [7:0]  support_sym_id,
    output reg         support_valid,
    output reg  [31:0] response_beat,   // -1 as 0xFFFF_FFFF
    output reg  [31:0] last_response_beat
);
    // reason_code: 0 attack-path clear, 1 insuff onsets, 2 no chord, 3 rest,
    // 4 unselected half, 5 cooldown, 6 busy, 7 live, 8 hold common,
    // 9 space slot1, 10 space slot3, 11 (reserved)
    // role: 0 support, 1 held, 2 short_for_resp, 3 weak, 4 response
    localparam [31:0] NONE = 32'hFFFF_FFFF;
    localparam integer PERIOD = 1000;

    wire [31:0] beat = half_idx >> 1;
    wire        offbeat = half_idx[0];
    wire [1:0]  slot = beat[1:0];
    // held_age_beats = (t-last_on)/period ; compare in ms space
    wire [31:0] age_ms = (last_on_ms == NONE) ? 32'd0 : (time_ms - last_on_ms);
    wire        age_ge_040 = age_ms >= 32'd400;   // 0.4 * 1000
    wire        age_ge_075 = age_ms >= 32'd750;
    wire        changed = !support_valid || (chord_sym_id != support_sym_id);
    wire        resp_ok_beat = (response_beat == beat);
    wire        cooldown_ok = (last_response_beat == NONE) || ((beat - last_response_beat) >= 32'd4);

    reg        do_strike;
    reg [15:0] g_ms, v_q;
    reg [3:0]  why;
    reg [2:0]  role;
    reg        set_resp, clr_resp, set_support, set_last_resp;

    always @(*) begin
        do_strike = 1'b0;
        g_ms = 16'd900; // 0.9*1000
        v_q = 16'd11796; // ~0.18*65536
        why = 4'd0;
        role = 3'd0;
        set_resp = 1'b0; clr_resp = 1'b0; set_support = 1'b0; set_last_resp = 1'b0;
        if (!enable) begin
            why = 4'd3;
        end else if (onset_cnt < 2) begin
            why = 4'd1;
        end else if (!chord_valid) begin
            why = 4'd2;
        end else if (!mel_any) begin
            why = 4'd3;
        end else if (offbeat) begin
            role = 3'd4; g_ms = 16'd380; v_q = 16'd10486; // 0.38, 0.16
            if (!resp_ok_beat) why = 4'd4;
            else if (!cooldown_ok) why = 4'd5;
            else if (!age_ge_040 || recent_cnt > 5'd2) why = 4'd6;
            else if (live_inner) why = 4'd7;
            else do_strike = 1'b1;
        end else if (live_inner) begin
            why = 4'd8;
        end else if (slot == 2'd1 && !changed) begin
            why = 4'd9;
        end else if (slot == 2'd3 && recent_cnt >= 5'd3 && !changed) begin
            why = 4'd10;
        end else begin
            if (slot == 2'd0 && age_ge_075) begin
                g_ms = 16'd1350; role = 3'd1; // held_support
            end else if (slot == 2'd2 && recent_cnt <= 5'd2 && cooldown_ok) begin
                g_ms = 16'd420; role = 3'd2; // short_support_for_conditional_response
            end else if (slot == 2'd1 || slot == 2'd3) begin
                g_ms = 16'd700; v_q = 16'd11141; role = 3'd3; // weak 0.17
            end
            do_strike = 1'b1;
        end
        if (!offbeat) clr_resp = 1'b1;
        if (do_strike) begin
            if (offbeat) set_last_resp = 1'b1;
            else begin
                set_support = 1'b1;
                if (role == 3'd2) set_resp = 1'b1;
            end
        end
    end

    always @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            strike_req<=0; gate_ms<=0; vel_q16<=0; reason_code<=0; role_code<=0;
            support_sym_id<=0; support_valid<=0;
            response_beat<=NONE; last_response_beat<=NONE;
        end else if (clear || !enable) begin
            strike_req<=0;
            support_valid<=0; response_beat<=NONE; last_response_beat<=NONE;
        end else begin
            strike_req <= 1'b0;
            if (half_fire) begin
                reason_code <= why;
                role_code <= role;
                gate_ms <= g_ms;
                vel_q16 <= v_q;
                strike_req <= do_strike;
                if (clr_resp) response_beat <= NONE;
                if (set_resp) response_beat <= beat;
                if (set_last_resp) last_response_beat <= beat;
                if (set_support) begin
                    support_sym_id <= chord_sym_id;
                    support_valid <= 1'b1;
                end
            end
        end
    end
endmodule

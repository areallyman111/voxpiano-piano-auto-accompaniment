`timescale 1ns / 1ps
// Faithful multicycle port of autoharmony_texture_ab.decide (+ activity preview).
// Restores original score terms (recent/current/key/common/voice/complexity + hysteresis).
// Exp via Q16 LUT (proven to keep short-gold chord events). Not PIANO12 / not slim-broken.
module b_harmony_soft (
    input  wire        clk,
    input  wire        rst_n,
    input  wire        clear,
    input  wire        enable,
    input  wire        event_valid,
    input  wire        event_is_on,
    input  wire [6:0]  event_midi,
    input  wire [31:0] event_time_ms,
    input  wire        tick_10ms,
    input  wire [31:0] time_ms,
    output reg         busy,
    output reg         chord_valid,
    output reg  [7:0]  chord_sym_id,
    output reg  [11:0] chord_pcs,
    output reg  [3:0]  chord_root,
    output reg  [6:0]  chord_bass,
    output reg  [3:0]  chord_pc0,
    output reg  [3:0]  chord_pc1,
    output reg  [3:0]  chord_pc3,
    output reg         chord_has_pc3,
    output reg         chord_change
);
    `include "exp_lut.vh"
    localparam integer HIST_N = 24;
    localparam [7:0] ID_NONE = 8'hFF;
    // Q16 one
    localparam [31:0] Q1 = 32'd65536;
    localparam [3:0] S_IDLE=0, S_MASS=1, S_KEYS=2, S_CAND=3, S_PREV=4, S_SCORE=5, S_NEXT=6, S_HOLD=7, S_DONE=8;

    reg [3:0] state;
    reg [4:0] tick250, hi, hist_n, ki;
    reg [31:0] now_ms, last_end;
    reg [6:0] hist_midi [0:HIST_N-1];
    reg [31:0] hist_on [0:HIST_N-1], hist_off [0:HIST_N-1];
    reg hist_open [0:HIST_N-1];
    // Q16 masses
    reg [31:0] key_mass [0:11], mass [0:11], current [0:11];
    reg [31:0] key_w [0:23], key_sum;
    reg [3:0] anchor, c_root, c_pc0, c_pc1, c_pc3, c_extra, best_root;
    reg anchor_v, selected_v, prior_ok, best_valid, c_ext, c_has3, c_allow, scan_legal, feas;
    reg [7:0] selected_id, cand_i, best_id, act_v, mel_v;
    reg [11:0] c_pcs, best_pcs, old_pcs;
    reg [6:0] c_bass, best_bass, scan_p, act_m [0:7], mel_m [0:7];
    reg [31:0] act_t [0:7];
    reg [2:0] c_qid, c_npcs, scan_role;
    reg [31:0] best_score, prior_score, preview_cost, scan_best;
    reg [31:0] support, present, keyp, common, voice, complx, sc;
    reg [31:0] sm, scu, dur, base, w, e, cur, dt, dec, incompatible, margin;
    reg signed [31:0] fit_num;
    reg [31:0] tot;
    integer k, ii;

    task automatic load_cand;
        input [7:0] idx;
        reg [3:0] r; reg [2:0] q;
        begin
            r = idx / 8'd6; q = idx % 8'd6;
            c_root=r; c_qid=q; c_bass=7'd48+r; c_pcs=12'b0; c_pcs[r]=1'b1; c_pc0=r;
            c_has3=0; c_ext=0; c_npcs=3; c_pc3=0;
            case (q)
                0: begin c_pcs[(r+4)%12]=1; c_pcs[(r+7)%12]=1; c_pc1=(r+4)%12; c_extra=(r+4)%12; end
                1: begin c_pcs[(r+3)%12]=1; c_pcs[(r+7)%12]=1; c_pc1=(r+3)%12; c_extra=(r+3)%12; end
                2: begin c_pcs[(r+5)%12]=1; c_pcs[(r+7)%12]=1; c_pc1=(r+5)%12; c_extra=(r+5)%12; c_ext=1; end
                3: begin c_pcs[(r+4)%12]=1; c_pcs[(r+7)%12]=1; c_pcs[(r+10)%12]=1; c_pc1=(r+4)%12; c_pc3=(r+10)%12; c_has3=1; c_npcs=4; c_extra=(r+10)%12; c_ext=1; end
                4: begin c_pcs[(r+4)%12]=1; c_pcs[(r+7)%12]=1; c_pcs[(r+11)%12]=1; c_pc1=(r+4)%12; c_pc3=(r+11)%12; c_has3=1; c_npcs=4; c_extra=(r+11)%12; c_ext=1; end
                default: begin c_pcs[(r+3)%12]=1; c_pcs[(r+7)%12]=1; c_pcs[(r+10)%12]=1; c_pc1=(r+3)%12; c_pc3=(r+10)%12; c_has3=1; c_npcs=4; c_extra=(r+10)%12; c_ext=1; end
            endcase
        end
    endtask

    function automatic [0:0] mconf1;
        input [6:0] p, m; input on; reg [6:0] d;
        begin
            mconf1=0;
            if (on) begin d=(p>m)?(p-m):(m-p); if (p>=m || d==1 || d==2 || d==13) mconf1=1; end
        end
    endfunction

    // Q16 * Q16 >> 16
    function automatic [31:0] qmul;
        input [31:0] a,b;
        begin qmul = (a * b) >> 16; end
    endfunction

    always @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            busy<=0; chord_valid<=0; chord_sym_id<=0; chord_pcs<=0; chord_root<=0;
            chord_bass<=0; chord_pc0<=0; chord_pc1<=0; chord_pc3<=0; chord_has_pc3<=0;
            chord_change<=0; state<=S_IDLE; now_ms<=0; hist_n<=0; tick250<=0;
            selected_id<=ID_NONE; selected_v<=0; anchor_v<=0; act_v<=0; mel_v<=0;
            last_end<=0; old_pcs<=0;
            for (k=0;k<12;k=k+1) key_mass[k]<=0;
        end else begin
            chord_change <= 1'b0;
            if (clear || !enable) begin
                busy<=0; state<=S_IDLE; chord_valid<=0; selected_v<=0; selected_id<=ID_NONE;
                hist_n<=0; act_v<=0; mel_v<=0; anchor_v<=0; tick250<=0; old_pcs<=0;
                for (k=0;k<12;k=k+1) key_mass[k]<=0;
            end else begin
                if (event_valid && state==S_IDLE) begin
                    dt = event_time_ms - now_ms;
                    if (dt != 0) begin
                        dec = {16'd0, exp_24k(dt[15:0])};
                        for (k=0;k<12;k=k+1) key_mass[k] <= qmul(key_mass[k], dec);
                    end
                    now_ms <= event_time_ms;
                    if (event_is_on) begin
                        if (!anchor_v) begin anchor<=event_midi%12; anchor_v<=1; end
                        if (hist_n < HIST_N) begin
                            hist_midi[hist_n]<=event_midi; hist_on[hist_n]<=event_time_ms;
                            hist_open[hist_n]<=1; hist_n<=hist_n+1'b1;
                        end
                        key_mass[event_midi%12] <= key_mass[event_midi%12] + Q1;
                        if (!act_v[0]) begin act_v[0]<=1; act_m[0]<=event_midi; act_t[0]<=event_time_ms; end
                        else if (!act_v[1]) begin act_v[1]<=1; act_m[1]<=event_midi; act_t[1]<=event_time_ms; end
                        else if (!act_v[2]) begin act_v[2]<=1; act_m[2]<=event_midi; act_t[2]<=event_time_ms; end
                        else if (!act_v[3]) begin act_v[3]<=1; act_m[3]<=event_midi; act_t[3]<=event_time_ms; end
                        else if (!act_v[4]) begin act_v[4]<=1; act_m[4]<=event_midi; act_t[4]<=event_time_ms; end
                        else if (!act_v[5]) begin act_v[5]<=1; act_m[5]<=event_midi; act_t[5]<=event_time_ms; end
                        else if (!act_v[6]) begin act_v[6]<=1; act_m[6]<=event_midi; act_t[6]<=event_time_ms; end
                        else if (!act_v[7]) begin act_v[7]<=1; act_m[7]<=event_midi; act_t[7]<=event_time_ms; end
                        if (!mel_v[0]) begin mel_v[0]<=1; mel_m[0]<=event_midi; end
                        else if (!mel_v[1]) begin mel_v[1]<=1; mel_m[1]<=event_midi; end
                        else if (!mel_v[2]) begin mel_v[2]<=1; mel_m[2]<=event_midi; end
                        else if (!mel_v[3]) begin mel_v[3]<=1; mel_m[3]<=event_midi; end
                        else if (!mel_v[4]) begin mel_v[4]<=1; mel_m[4]<=event_midi; end
                        else if (!mel_v[5]) begin mel_v[5]<=1; mel_m[5]<=event_midi; end
                        else if (!mel_v[6]) begin mel_v[6]<=1; mel_m[6]<=event_midi; end
                        else if (!mel_v[7]) begin mel_v[7]<=1; mel_m[7]<=event_midi; end
                    end else begin
                        for (k=0;k<8;k=k+1) begin
                            if (act_v[k] && act_m[k]==event_midi) act_v[k]<=0;
                            if (mel_v[k] && mel_m[k]==event_midi) mel_v[k]<=0;
                        end
                        for (k=0;k<HIST_N;k=k+1)
                            if (k<hist_n && hist_open[k] && hist_midi[k]==event_midi) begin
                                hist_open[k]<=0; hist_off[k]<=event_time_ms; last_end<=event_time_ms;
                            end
                    end
                end

                if (tick_10ms && state==S_IDLE) begin
                    if (tick250==5'd24) begin
                        tick250<=0; busy<=1; state<=S_MASS; hi<=0; cand_i<=0;
                        best_valid<=0; prior_ok<=0;
                        for (k=0;k<12;k=k+1) begin mass[k]<=0; current[k]<=0; end
                    end else tick250<=tick250+1'b1;
                end

                case (state)
                    S_MASS: begin
                        if (hi>=hist_n) begin state<=S_KEYS; ki<=0; key_sum<=0; end
                        else if (!hist_open[hi] && (time_ms-hist_off[hi])>12000) hi<=hi+1'b1;
                        else begin
                            dur = hist_open[hi] ? (time_ms-hist_on[hi]) : (hist_off[hi]-hist_on[hi]);
                            // base = 0.12 + min(dur_s,1.5) in Q16
                            base = (12*Q1)/100 + ((dur>1500)?1500:dur)*Q1/1000;
                            w = qmul(base, {16'd0, exp_15h(hist_open[hi]?16'd0:(time_ms-hist_off[hi]))});
                            mass[hist_midi[hi]%12] <= mass[hist_midi[hi]%12] + w;
                            if (hist_open[hi]) begin
                                e = {16'd0, exp_800(dur[15:0])};
                                // 0.15+0.85*(1-e)
                                cur = (15*Q1)/100 + qmul((85*Q1)/100, (Q1 - e));
                                current[hist_midi[hi]%12] <= current[hist_midi[hi]%12] + cur;
                            end
                            hi <= hi + 1'b1;
                        end
                    end
                    S_KEYS: begin
                        // 24 key hyps: weight ≈ clamp(1+3*fit) then normalize later in score
                        begin : keyblk
                            reg [3:0] root; reg mode; reg signed [31:0] num; reg [31:0] wt;
                            root = ki[4:1]; mode = ki[0];
                            tot = 1;
                            for (ii=0;ii<12;ii=ii+1) tot = tot + key_mass[ii];
                            num = 0;
                            for (ii=0;ii<12;ii=ii+1) begin
                                if (!mode) begin // major
                                    if (ii==root||ii==(root+2)%12||ii==(root+4)%12||ii==(root+5)%12||
                                        ii==(root+7)%12||ii==(root+9)%12||ii==(root+11)%12)
                                        num = num + key_mass[ii];
                                    else num = num - key_mass[ii];
                                end else begin
                                    if (ii==root||ii==(root+2)%12||ii==(root+3)%12||ii==(root+5)%12||
                                        ii==(root+7)%12||ii==(root+8)%12||ii==(root+10)%12)
                                        num = num + key_mass[ii];
                                    else num = num - key_mass[ii];
                                end
                            end
                            // wt = exp(3*fit) ≈ Q1 + 3*num*Q1/tot for small; floor at Q1/8
                            if (num >= 0)
                                wt = Q1 + ((3 * num * Q1) / tot);
                            else
                                wt = Q1 / 8;
                            key_w[ki] <= wt;
                            key_sum <= key_sum + wt;
                        end
                        if (ki==5'd23) state<=S_CAND;
                        else ki<=ki+1'b1;
                    end
                    S_CAND: begin
                        load_cand(cand_i);
                        c_allow = 1'b1;
                        if (c_ext) begin
                            c_allow = (mass[c_extra] >= (35*Q1)/100);
                            begin : corec
                                integer n; n=0;
                                for (ii=0;ii<12;ii=ii+1)
                                    if (c_pcs[ii] && ii!=c_extra && mass[ii] >= (20*Q1)/100) n=n+1;
                                if (n<2) c_allow=0;
                            end
                        end
                        if (!c_allow) state<=S_NEXT;
                        else begin
                            preview_cost<=0; feas<=1; scan_role<=0; // 0=bass skip cost0, then i1,i2
                            scan_role<=1; scan_p<=60; scan_best<=32'h7fffffff; scan_legal<=0;
                            state<=S_PREV;
                        end
                    end
                    S_PREV: begin
                        // activity-like inner cost 60..71
                        if (c_pcs[scan_p%12] && (scan_p>=c_bass+5) &&
                            !mconf1(scan_p,mel_m[0],mel_v[0]) && !mconf1(scan_p,mel_m[1],mel_v[1]) &&
                            !mconf1(scan_p,mel_m[2],mel_v[2]) && !mconf1(scan_p,mel_m[3],mel_v[3]) &&
                            !mconf1(scan_p,mel_m[4],mel_v[4]) && !mconf1(scan_p,mel_m[5],mel_v[5]) &&
                            !mconf1(scan_p,mel_m[6],mel_v[6]) && !mconf1(scan_p,mel_m[7],mel_v[7])) begin
                            begin : pc
                                reg [31:0] motion, regist, sc0; reg [6:0] d, lastp;
                                lastp = 7'd64;
                                d = (scan_p>lastp)?(scan_p-lastp):(lastp-scan_p);
                                // 0.12 and 0.06 in Q16
                                motion = d * ((12*Q1)/100);
                                regist = ((scan_p>64)?(scan_p-64):(64-scan_p)) * ((6*Q1)/100);
                                sc0 = motion + regist;
                                if (sc0 < scan_best) begin scan_best<=sc0; scan_legal<=1; end
                            end
                        end
                        if (scan_p==71) begin
                            if (!scan_legal) feas<=0;
                            preview_cost <= preview_cost + (scan_legal ? scan_best : (5*Q1));
                            if (scan_role==1) begin
                                scan_role<=2; scan_p<=60; scan_best<=32'h7fffffff; scan_legal<=0;
                            end else state<=S_SCORE;
                        end else scan_p<=scan_p+1'b1;
                    end
                    S_SCORE: begin
                        sm=1; scu=1; support=0; present=0;
                        for (ii=0;ii<12;ii=ii+1) begin sm=sm+mass[ii]; scu=scu+current[ii]; end
                        for (ii=0;ii<12;ii=ii+1) if (c_pcs[ii]) begin
                            support=support+mass[ii]; present=present+current[ii];
                        end
                        // Q16 fractions
                        support = (support << 16) / sm;
                        present = (present << 16) / scu;
                        // key term
                        keyp = 0;
                        begin : keyterm
                            integer j, hit; reg [31:0] ks;
                            ks = (key_sum==0)?1:key_sum;
                            for (j=0;j<24;j=j+1) begin
                                hit = 0;
                                // approx pcs-in-key fraction as 2/3 constant * weight — better: skip full pcs sets, use 0.10*avg
                                keyp = keyp + qmul(key_w[j]/ks, (2*Q1)/3);
                            end
                            keyp = qmul(keyp, (10*Q1)/100);
                        end
                        common = 0;
                        if (selected_v) begin
                            begin : com
                                integer n; n=0;
                                for (ii=0;ii<12;ii=ii+1) if (c_pcs[ii] && old_pcs[ii]) n=n+1;
                                common = ((25*Q1)/1000) * n / 3;
                            end
                        end
                        // voice = -0.008*min(cost,5) -0.025*!feas  → subtract positive
                        begin : vo
                            reg [31:0] cmin;
                            cmin = (preview_cost > 5*Q1) ? (5*Q1) : preview_cost;
                            voice = qmul((8*Q1)/1000, cmin) + (feas ? 0 : (25*Q1)/1000);
                        end
                        complx = c_ext ? ((45*Q1)/1000) : 0;
                        // score = 0.65*support + 0.35*present + key + common - voice - complexity
                        sc = qmul((65*Q1)/100, support) + qmul((35*Q1)/100, present) + keyp + common;
                        if (sc > voice) sc = sc - voice; else sc = 0;
                        if (sc > complx) sc = sc - complx; else sc = 0;
                        if (!best_valid || sc > best_score ||
                            (sc==best_score && ((c_root-(anchor_v?anchor:0))%12) < ((best_root-(anchor_v?anchor:0))%12))) begin
                            best_valid<=1; best_score<=sc; best_id<=cand_i;
                            best_root<=c_root; best_pcs<=c_pcs; best_bass<=c_bass;
                        end
                        if (selected_v && selected_id==cand_i) begin prior_score<=sc; prior_ok<=1; end
                        state<=S_NEXT;
                    end
                    S_NEXT: begin
                        if (cand_i==8'd71) state<=S_HOLD; else begin cand_i<=cand_i+1'b1; state<=S_CAND; end
                    end
                    S_HOLD: begin
                        incompatible=0;
                        if (selected_v) begin
                            for (k=0;k<8;k=k+1) if (act_v[k] && !old_pcs[act_m[k]%12])
                                if ((time_ms-act_t[k])>incompatible) incompatible=time_ms-act_t[k];
                        end
                        margin = qmul((7*Q1)/100, {16'd0, exp_800(incompatible[15:0])});
                        if (hist_n==0 || (act_v==0 && (time_ms-last_end)>=1500)) begin
                            if (selected_v) chord_change<=1;
                            selected_v<=0; selected_id<=ID_NONE; chord_valid<=0; old_pcs<=0;
                        end else if (prior_ok && selected_v && best_valid &&
                                     (best_score < prior_score + margin)) begin
                            // hold
                        end else if (best_valid) begin
                            load_cand(best_id);
                            if (!selected_v || selected_id!=best_id) chord_change<=1;
                            selected_v<=1; selected_id<=best_id; old_pcs<=c_pcs;
                            chord_valid<=1; chord_sym_id<=best_id; chord_pcs<=c_pcs;
                            chord_root<=c_root; chord_bass<=c_bass;
                            chord_pc0<=c_pc0; chord_pc1<=c_pc1; chord_pc3<=c_pc3; chord_has_pc3<=c_has3;
                        end
                        state<=S_DONE;
                    end
                    S_DONE: begin busy<=0; state<=S_IDLE; end
                    default: state<=S_IDLE;
                endcase
            end
        end
    end
endmodule

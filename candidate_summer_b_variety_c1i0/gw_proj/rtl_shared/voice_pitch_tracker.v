// =============================================================================
// voice_pitch_tracker.v — 迟滞死区消噪流式 YIN 引擎
// -----------------------------------------------------------------------------
// 1. 增加【音高迟滞死区 (Hysteresis Deadband)】：对于 <0.3% 的 ADC 热噪微颤彻底锁死，
//    斩断 24kHz 高频微调，彻底消除附着在音调周围的“嘘嘘/漏气”调频毛边！
// 2. 停音容错时间从 82ms 精准缩窄至 16ms：既保证连音平稳，又实现松嘴即止的极速响应！
// =============================================================================
module voice_pitch_tracker (
    input  wire        clk_50m,
    input  wire        rst_n,
    input  wire        sample_tick,
    input  wire [12:0] mic_adc,

    output reg  [23:0] out_phase_inc,
    output reg         voice_valid,
    output wire        schmitt_out,

    input  wire [63:0] time_ticks,
    output reg         pitch_publish,
    output reg         pitch_voiced,
    output reg  [23:0] pitch_phase_inc,
    output reg  [63:0] pitch_time_ticks
);

    // -------------------------------------------------------------------------
    // 1. 直流阻断与二阶低通抗混叠
    // -------------------------------------------------------------------------
    reg  [26:0] dc_ref;
    wire [12:0] dc = dc_ref[26:14];
    wire signed [13:0] raw_diff = $signed({1'b0, mic_adc}) - $signed({1'b0, dc});

    reg signed [21:0] aaf1, aaf2;
    wire signed [21:0] x_in = {{2{raw_diff[13]}}, raw_diff, 6'd0};

    always @(posedge clk_50m or negedge rst_n) begin
        if (!rst_n) begin
            dc_ref <= {13'd4096, 14'd0};
            aaf1   <= 22'sd0;
            aaf2   <= 22'sd0;
        end else if (sample_tick) begin
            dc_ref <= dc_ref - (dc_ref >> 14) + {14'd0, mic_adc};
            aaf1   <= aaf1 + ((x_in - aaf1) >>> 5);
            aaf2   <= aaf2 + ((aaf1 - aaf2) >>> 5);
        end
    end

    wire signed [13:0] x_filt = aaf2[19:6];
    assign schmitt_out = 1'b0;

    // -------------------------------------------------------------------------
    // 2. 24.414kHz (50MHz / 2048) YIN 时基与能量检测
    // -------------------------------------------------------------------------
    reg [10:0] yin_div_cnt;
    wire       yin_tick = (yin_div_cnt == 11'd2047);

    reg  [19:0] energy_acc;
    wire [13:0] abs_x    = x_filt[13] ? (~x_filt + 14'd1) : x_filt;
    wire [13:0] sig_e    = energy_acc[19:6];
    wire        e_enough = voice_valid ? (sig_e > 14'd3) : (sig_e > 14'd6);

    always @(posedge clk_50m or negedge rst_n) begin
        if (!rst_n) begin
            yin_div_cnt <= 11'd0;
            energy_acc  <= 20'd0;
        end else begin
            yin_div_cnt <= yin_div_cnt + 11'd1;
            if (yin_tick) begin
                energy_acc <= energy_acc - (energy_acc >> 6) + {6'd0, abs_x};
            end
        end
    end

    // -------------------------------------------------------------------------
    // 3. BSRAM 差分循环缓存
    // -------------------------------------------------------------------------
    localparam [8:0] TAU_MIN = 9'd30;  // ~813.8 Hz
    localparam [8:0] TAU_MAX = 9'd322; // ~75.8 Hz

    reg signed [13:0] x_mem [0:511];
    reg        [23:0] d_mem [0:511];

    reg        [8:0]  wr_ptr;
    reg signed [13:0] x_now;
    reg signed [13:0] x_old;
    reg        [23:0] d_old;

    // -------------------------------------------------------------------------
    // 4. 流式 YIN 计算
    // -------------------------------------------------------------------------
    localparam [2:0]
        S_IDLE        = 3'd0,
        S_READ        = 3'd1,
        S_CALC        = 3'd2,
        S_INTERP_INIT = 3'd3,
        S_INTERP_DIV  = 3'd4,
        S_DONE        = 3'd5;

    reg [2:0]  state;
    reg [8:0]  tau;
    reg [31:0] cum_sum;

    reg [23:0] d_prev2, d_prev1;
    reg        prev1_strict_ok, prev1_weak_ok;

    reg        found_first;
    reg [8:0]  best_tau;
    reg [23:0] best_ym1, best_y0, best_yp1;

    reg        found_weak;
    reg [8:0]  weak_tau;
    reg [23:0] weak_ym1, weak_y0, weak_yp1;
    reg [23:0] min_d_val;

    reg [8:0]  win_tau;
    reg        interp_dir;
    reg [24:0] interp_rem;
    reg [24:0] interp_den;
    reg [4:0]  interp_q;
    reg [2:0]  interp_step;

    wire signed [14:0] diff_s   = $signed({x_now[13], x_now}) - $signed({x_old[13], x_old});
    wire        [13:0] abs_diff = diff_s[14] ? (~diff_s[13:0] + 14'd1) : diff_s[13:0];

    wire [23:0] d_new       = d_old - (d_old >> 7) + {10'd0, abs_diff};
    wire [31:0] new_cum_sum = cum_sum + {8'd0, d_new};

    // Synchronous RAM write, and separately resettable normal-mode read output.
    // Keep the original S_READ/S_CALC edges and leave RAM contents unreset.
    always @(posedge clk_50m) begin
        if (rst_n && state == S_CALC)
            d_mem[tau] <= d_new;
    end
    always @(posedge clk_50m or negedge rst_n) begin
        if (!rst_n)
            d_old <= 24'd0;
        else if (state == S_READ)
            d_old <= d_mem[tau];
    end

    wire [32:0] d_times_tau = d_new * tau;
    wire [32:0] th_strict   = {1'b0, new_cum_sum >> 2}; // θ = 0.25
    wire [32:0] th_weak     = voice_valid ? {1'b0, (new_cum_sum >> 2) + (new_cum_sum >> 3) + (new_cum_sum >> 4)}
                                          : {1'b0, (new_cum_sum >> 2) + (new_cum_sum >> 3)};

    wire cur_strict_ok = (d_times_tau < th_strict);
    wire cur_weak_ok   = (d_times_tau < th_weak);
    wire is_local_dip  = (tau > TAU_MIN) && (d_prev1 <= d_prev2) && (d_prev1 < d_new);
    wire [8:0] rd_addr = wr_ptr - tau;

    reg [23:0] p0, p1, p2;
    wire p0_gt_p1 = (p0 > p1);
    wire p1_gt_p2 = (p1 > p2);
    wire p0_gt_p2 = (p0 > p2);
    wire [23:0] med_period = (p0_gt_p1 == p1_gt_p2) ? p1 :
                             (p0_gt_p1 == p0_gt_p2) ? p2 : p0;

    reg [23:0] locked_period;
    reg [9:0]  unvoiced_cnt;
    // E57: retain an existing lock through low-level periodic continuation only.
    // Do not start a voice, update its pitch, or increase the 400-frame loss timer.
    wire [23:0] continuation_period = {4'd0, weak_tau, 11'd0};
    wire [23:0] continuation_delta = continuation_period > locked_period ?
        continuation_period-locked_period : locked_period-continuation_period;
    wire periodic_continuation = voice_valid && sig_e >= 14'd2 && found_weak &&
        continuation_delta <= (locked_period >> 5);
    reg        div_start;
    wire       div_done;
    wire [23:0] quot_2_30;

    wire [23:0] sel_ym1 = found_first ? best_ym1 : weak_ym1;
    wire [23:0] sel_y0  = found_first ? best_y0  : weak_y0;
    wire [23:0] sel_yp1 = found_first ? best_yp1 : weak_yp1;
    wire [23:0] delta_l = (sel_ym1 > sel_y0) ? (sel_ym1 - sel_y0) : 24'd0;
    wire [23:0] delta_r = (sel_yp1 > sel_y0) ? (sel_yp1 - sel_y0) : 24'd0;

    wire [14:0] tau_base_q6 = {win_tau, 6'd0};
    wire [14:0] tau_interp  = interp_dir ? (tau_base_q6 + {10'd0, interp_q})
                                         : (tau_base_q6 - {10'd0, interp_q});
    wire [23:0] cand_period = {4'd0, tau_interp, 5'd0};

    // -------------------------------------------------------------------------
    // 5. 迟滞死区检测：消除引发“嘘嘘气音”的高频相位微颤
    // -------------------------------------------------------------------------
    wire [23:0] p_delta = (med_period > locked_period) ? (med_period - locked_period)
                                                       : (locked_period - med_period);
    // 死区阈值：当前周期的 1/256 (约 0.39%，约 6 音分以内属于不可闻的本底噪声抖动)
    wire [23:0] deadband = locked_period >> 8;
    wire        exceed_deadband = (p_delta > deadband);

    always @(posedge clk_50m or negedge rst_n) begin
        if (!rst_n) begin
            state           <= S_IDLE;
            wr_ptr          <= 9'd0;
            x_now           <= 14'sd0;
            x_old           <= 14'sd0;
            tau             <= 9'd1;
            cum_sum         <= 32'd0;
            d_prev2         <= 24'hFFFFFF;
            d_prev1         <= 24'hFFFFFF;
            prev1_strict_ok <= 1'b0;
            prev1_weak_ok   <= 1'b0;
            found_first     <= 1'b0;
            best_tau        <= 9'd95;
            best_ym1        <= 24'd0;
            best_y0         <= 24'd0;
            best_yp1        <= 24'd0;
            found_weak      <= 1'b0;
            weak_tau        <= 9'd95;
            weak_ym1        <= 24'd0;
            weak_y0         <= 24'd0;
            weak_yp1        <= 24'd0;
            min_d_val       <= 24'hFFFFFF;
            win_tau         <= 9'd95;
            interp_dir      <= 1'b0;
            interp_rem      <= 25'd0;
            interp_den      <= 25'd1;
            interp_q        <= 5'd0;
            interp_step     <= 3'd0;
            p0              <= 24'd191110;
            p1              <= 24'd191110;
            p2              <= 24'd191110;
            locked_period   <= 24'd191110;
            unvoiced_cnt    <= 10'd0;
            div_start       <= 1'b0;
            voice_valid     <= 1'b0;
            out_phase_inc   <= 24'd89895;
        end else begin
            div_start <= 1'b0;

            case (state)
                S_IDLE: begin
                    if (yin_tick) begin
                        x_mem[wr_ptr]   <= x_filt;
                        x_now           <= x_filt;
                        tau             <= 9'd1;
                        cum_sum         <= 32'd0;
                        d_prev2         <= 24'hFFFFFF;
                        d_prev1         <= 24'hFFFFFF;
                        prev1_strict_ok <= 1'b0;
                        prev1_weak_ok   <= 1'b0;
                        found_first     <= 1'b0;
                        found_weak      <= 1'b0;
                        min_d_val       <= 24'hFFFFFF;
                        state           <= S_READ;
                    end
                end

                S_READ: begin
                    x_old <= x_mem[rd_addr];
                    state <= S_CALC;
                end

                S_CALC: begin
                    cum_sum         <= new_cum_sum;
                    d_prev2         <= d_prev1;
                    d_prev1         <= d_new;
                    prev1_strict_ok <= cur_strict_ok;
                    prev1_weak_ok   <= cur_weak_ok;

                    if (is_local_dip) begin
                        if (prev1_strict_ok && !found_first) begin
                            found_first <= 1'b1;
                            best_tau    <= tau - 9'd1;
                            best_ym1    <= d_prev2;
                            best_y0     <= d_prev1;
                            best_yp1    <= d_new;
                        end
                        if (prev1_weak_ok && (d_prev1 < min_d_val)) begin
                            found_weak <= 1'b1;
                            weak_tau   <= tau - 9'd1;
                            weak_ym1   <= d_prev2;
                            weak_y0    <= d_prev1;
                            weak_yp1   <= d_new;
                            min_d_val  <= d_prev1;
                        end
                    end

                    if (tau == TAU_MAX) begin
                        state <= S_INTERP_INIT;
                    end else begin
                        tau   <= tau + 9'd1;
                        state <= S_READ;
                    end
                end

                S_INTERP_INIT: begin
                    wr_ptr <= wr_ptr + 9'd1;
                    if (e_enough && (found_first || found_weak)) begin
                        win_tau <= found_first ? best_tau : weak_tau;
                        if (delta_l >= delta_r) begin
                            interp_dir <= 1'b1;
                            interp_rem <= {1'b0, delta_l - delta_r};
                        end else begin
                            interp_dir <= 1'b0;
                            interp_rem <= {1'b0, delta_r - delta_l};
                        end
                        interp_den  <= {1'b0, delta_l} + {1'b0, delta_r};
                        interp_q    <= 5'd0;
                        interp_step <= 3'd0;
                        state       <= S_INTERP_DIV;
                    end else begin
                        // 400 拍 @ 24.414kHz ≈ 16ms 极速敏捷落锁：嘴停音停，同步感极强！
                        if (periodic_continuation)
                            unvoiced_cnt <= 10'd0;
                        else if (unvoiced_cnt < 10'd400)
                            unvoiced_cnt <= unvoiced_cnt + 10'd1;
                        else
                            voice_valid <= 1'b0;
                        state <= S_IDLE;
                    end
                end

                S_INTERP_DIV: begin
                    if (interp_den == 25'd0) begin
                        interp_q <= 5'd0;
                        state    <= S_DONE;
                    end else begin
                        if ({interp_rem[23:0], 1'b0} >= interp_den) begin
                            interp_rem <= ({interp_rem[23:0], 1'b0}) - interp_den;
                            interp_q   <= {interp_q[3:0], 1'b1};
                        end else begin
                            interp_rem <= {interp_rem[23:0], 1'b0};
                            interp_q   <= {interp_q[3:0], 1'b0};
                        end

                        if (interp_step == 3'd4)
                            state <= S_DONE;
                        else
                            interp_step <= interp_step + 3'd1;
                    end
                end

                S_DONE: begin
                    unvoiced_cnt <= 10'd0;
                    p0           <= cand_period;
                    p1           <= p0;
                    p2           <= p1;

                    // 死区消噪控制：微小的抖动锁死不动，真唱转音立刻放行
                    if (!voice_valid) begin
                        locked_period <= cand_period;
                        div_start     <= 1'b1;
                    end else if (exceed_deadband) begin
                        locked_period <= med_period;
                        div_start     <= 1'b1;
                    end

                    voice_valid <= 1'b1;
                    state       <= S_IDLE;
                end

                default: state <= S_IDLE;
            endcase

            if (div_done) begin
                out_phase_inc <= {quot_2_30[19:0], 4'd0};
            end
        end
    end

    // Observational publication only: none of this state feeds the legacy engine.
    // A lock epoch starts only after its own requested quotient is committed.
    // The divider completes in 34 clocks, well before the next 2048-clock estimate.
    reg publish_pending;
    reg committed_current_epoch;
    wire estimate_success = (state == S_DONE);
    wire estimate_launch = estimate_success && (!voice_valid || exceed_deadband);
    wire estimate_loss = (state == S_INTERP_INIT) &&
                         !(e_enough && (found_first || found_weak)) &&
                         !periodic_continuation && (unvoiced_cnt >= 10'd400) && voice_valid;

    always @(posedge clk_50m or negedge rst_n) begin
        if (!rst_n) begin
            pitch_publish <= 1'b0;
            pitch_voiced <= 1'b0;
            pitch_phase_inc <= 24'd0;
            pitch_time_ticks <= 64'd0;
            publish_pending <= 1'b0;
            committed_current_epoch <= 1'b0;
        end else begin
            pitch_publish <= 1'b0;
            if (estimate_loss) begin
                pitch_publish <= 1'b1;
                pitch_voiced <= 1'b0;
                pitch_phase_inc <= out_phase_inc;
                pitch_time_ticks <= time_ticks;
                publish_pending <= 1'b0;
                committed_current_epoch <= 1'b0;
            end else if (div_done && publish_pending && voice_valid) begin
                pitch_publish <= 1'b1;
                pitch_voiced <= 1'b1;
                pitch_phase_inc <= {quot_2_30[19:0], 4'd0};
                pitch_time_ticks <= time_ticks;
                publish_pending <= 1'b0;
                committed_current_epoch <= 1'b1;
            end else if (estimate_launch) begin
                publish_pending <= 1'b1;
                if (!voice_valid)
                    committed_current_epoch <= 1'b0;
            end else if (estimate_success && committed_current_epoch && !publish_pending) begin
                pitch_publish <= 1'b1;
                pitch_voiced <= 1'b1;
                pitch_phase_inc <= out_phase_inc;
                pitch_time_ticks <= time_ticks;
            end
        end
    end

    divider_u32 u_div (
        .clk      (clk_50m),
        .rst_n    (rst_n),
        .start    (div_start),
        .dividend (32'h4000_0000), // 2^30
        .divisor  (locked_period),
        .quotient (quot_2_30),
        .done     (div_done)
    );

endmodule

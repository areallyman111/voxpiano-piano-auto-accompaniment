// E67 demo: 4 slots, one piano_measured_rom. Slots 0-1 melody (steal), 2-3 accomp (no steal).
// Skip invalid slots in the frame loop (budget). bank_pitch from per-slot pitch/tphase.
module voice_piano_demo4(
    input  wire        clk, rst_n, sample_en, clear_all,
    // melody (mic)
    input  wire        mel_gate,
    input  wire [23:0] mel_phase,
    input  wire [15:0] mel_vel,
    input  wire [23:0] mel_tphase,
    // accomp: slot2=hi, slot3=lo; overwrite allowed on force (chord restrike)
    input  wire        acc_on,
    input  wire        acc_off,          // midi-match release (legacy)
    input  wire        acc_off_all,      // release both accomp slots by index
    input  wire        acc_load_hi,      // 1→slot2, 0→slot3
    input  wire        force_overwrite,
    input  wire [6:0]  acc_midi,
    input  wire [23:0] acc_phase,
    input  wire [15:0] acc_vel,
    output reg  signed [15:0] sample_out,
    output reg         busy,
    output wire        attack_observed,
    output reg  [31:0] deadline_count, saturation_count, steal_count, omit_count,
    output reg  [10:0] max_cycles,
    output wire [3:0]  dbg_valid
);
    localparam integer NS = 4;
    reg [1:0] slot, newest, chosen;
    reg [4:0] stage, mode;
    reg [3:0] valid, released, fresh, boundary;
    // Per-slot new-note phase init: set on true onset; clear only after all modes
    // of that slot have been initialized (stage21). NOT cleared at frame start.
    // Ordinary envelope boundary updates C/S only; phase keeps accumulating.
    reg [3:0] note_init;
    reg [23:0] prev_pitch, pitch[0:3], tphase[0:3];
    reg [6:0]  smidi[0:3];
    reg        prev_gate, prev_test, diagnostic;
    reg [3:0]  reference[0:3];
    reg [2:0]  aseg[0:3];
    reg [4:0]  segment[0:3];
    reg [17:0] age[0:3];
    reg [31:0] tail_age[0:3];
    reg [15:0] velocity[0:3];
    reg [24:0] release_gain[0:3], fallback_gain[0:3];
    reg signed [31:0] attack[0:3];
    reg signed [15:0] last_output[0:3];
    reg [10:0] cycle_count;
    reg signed [31:0] correction, frame_sum, final_output;
    reg signed [39:0] mode_sum;
    wire signed [31:0] decayed_correction = correction>0 ?
        correction-((correction+32'sd31)>>>5) : correction<0 ?
        correction+(((-correction)+32'sd31)>>>5) : 32'sd0;

    wire [95:0] node_q; wire [31:0] ratio_q; wire [17:0] end_q;
    wire [81:0] attack_q; wire [4:0] last_mode, last_node; wire [3:0] selected_reference;
    localparam [23:0] BASS_PHASE_LO = 24'd30237;
    localparam [23:0] BASS_PHASE_HI = 24'd45037;
    localparam [23:0] V4_C4_PHASE = 24'd89895;
    wire [23:0] sp = pitch[slot];
    wire [23:0] tp = tphase[slot];
    wire in_bass_hz = (sp >= BASS_PHASE_LO) && (sp <= BASS_PHASE_HI);
    wire timbre_in_kw = (tp >= BASS_PHASE_LO) && (tp <= BASS_PHASE_HI);
    wire [23:0] bank_pitch = in_bass_hz ? sp : (timbre_in_kw ? V4_C4_PHASE : tp);

    piano_measured_rom coefficients(clk, reference[slot], mode, segment[slot], aseg[slot], bank_pitch,
        selected_reference, node_q, ratio_q, end_q, attack_q, last_mode, last_node);

    reg [95:0] state_memory[0:127];
    reg [95:0] state_q, state_d; reg state_write;
    wire [6:0] address = {slot, mode};
    always @(posedge clk) begin
        if (state_write) state_memory[address] <= state_d;
        else state_q <= state_memory[address];
    end

    reg [55:0] frequency_product;
    reg [31:0] phase, frequency, sine_phase;
    reg signed [31:0] c, s, dc, ds;
    wire signed [15:0] sine;
    piano_measured_sine oscillator(clk, sine_phase, sine);
    reg signed [47:0] product_s, product_c;
    wire signed [31:0] sample_c = c, sample_s = s;
    wire signed [39:0] term_s = {{15{product_s[47]}}, product_s[47:23]};
    wire signed [39:0] term_c = {{15{product_c[47]}}, product_c[47:23]};
    reg [49:0] release_product, fallback_product, gain_product;
    reg [24:0] combined_gain, effective_gain;
    reg [40:0] velocity_product;
    reg signed [57:0] output_product, attack_product;
    reg signed [31:0] intermediate, slot_output;
    wire signed [31:0] sum_q24 = mode_sum[31:0];
    wire signed [25:0] attack_value = attack[slot][25:0];

    assign attack_observed = rst_n && sample_en && !busy && mel_vel != 16'hFFFF && mel_gate &&
                             (!prev_gate || mel_phase != prev_pitch || prev_test);
    assign dbg_valid = valid;

    integer i;
    reg [1:0] nxt;
    reg found_nxt;

    function automatic [1:0] first_valid;
        input [3:0] v;
        begin
            if (v[0]) first_valid = 2'd0;
            else if (v[1]) first_valid = 2'd1;
            else if (v[2]) first_valid = 2'd2;
            else first_valid = 2'd3;
        end
    endfunction

    // Match piano_measured_rom selected_reference from THIS note's bank pitch.
    function automatic [3:0] f_sel_ref;
        input [23:0] pitch;
        begin
            if (pitch >= BASS_PHASE_LO && pitch <= BASS_PHASE_HI) begin
                if (pitch < 24'd34596) f_sel_ref = 4'd0;
                else if (pitch < 24'd41224) f_sel_ref = 4'd1;
                else f_sel_ref = 4'd2;
            end else if (pitch < 24'd95239) f_sel_ref = 4'd3;
            else if (pitch < 24'd106902) f_sel_ref = 4'd4;
            else if (pitch < 24'd116578) f_sel_ref = 4'd5;
            else if (pitch < 24'd127129) f_sel_ref = 4'd6;
            else if (pitch < 24'd142698) f_sel_ref = 4'd7;
            else if (pitch < 24'd160173) f_sel_ref = 4'd8;
            else if (pitch < 24'd174670) f_sel_ref = 4'd9;
            else f_sel_ref = 4'd10;
        end
    endfunction

    function automatic [23:0] f_bank_pitch;
        input [23:0] spitch, tpitch;
        begin
            if ((spitch >= BASS_PHASE_LO) && (spitch <= BASS_PHASE_HI))
                f_bank_pitch = spitch;
            else if ((tpitch >= BASS_PHASE_LO) && (tpitch <= BASS_PHASE_HI))
                f_bank_pitch = V4_C4_PHASE;
            else
                f_bank_pitch = tpitch;
        end
    endfunction

    wire [23:0] acc_bank = f_bank_pitch(acc_phase, acc_phase);
    wire [3:0]  acc_ref  = f_sel_ref(acc_bank);
    wire [23:0] mel_bank = f_bank_pitch(mel_phase, mel_tphase);
    wire [3:0]  mel_ref  = f_sel_ref(mel_bank);

    always @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            sample_out<=0; busy<=0; slot<=0; newest<=0; chosen<=0;
            stage<=0; mode<=0; valid<=0; released<=0; fresh<=0; boundary<=0; note_init<=0;
            prev_gate<=0; prev_pitch<=0; prev_test<=0; diagnostic<=0;
            deadline_count<=0; saturation_count<=0; steal_count<=0; omit_count<=0;
            cycle_count<=0; max_cycles<=0; correction<=0; frame_sum<=0; final_output<=0;
            mode_sum<=0; state_write<=0; state_d<=0;
            for (i=0;i<NS;i=i+1) begin
                pitch[i]<=0; tphase[i]<=0; smidi[i]<=0; reference[i]<=0; aseg[i]<=0;
                segment[i]<=0; age[i]<=0; tail_age[i]<=0; velocity[i]<=0;
                release_gain[i]<=0; fallback_gain[i]<=0; attack[i]<=0; last_output[i]<=0;
            end
        end else begin
            state_write <= 0;
            if (clear_all) begin
                valid<=0; released<=0; fresh<=0; note_init<=0; busy<=0; sample_out<=0;
            end
            if (busy) cycle_count <= cycle_count + 1'b1;
            if (sample_en && busy) deadline_count <= deadline_count + 1'b1;

            if (acc_off_all) begin
                if (valid[2] && !released[2]) released[2] <= 1'b1;
                if (valid[3] && !released[3]) released[3] <= 1'b1;
            end else if (acc_off) begin
                for (i=2;i<NS;i=i+1)
                    if (valid[i] && !released[i] && smidi[i]==acc_midi)
                        released[i] <= 1'b1;
            end
            // Accomp note-on: directed to slot2 (hi) / slot3 (lo); overwrite on force
            if (acc_on) begin
                if (acc_load_hi) begin
                    if (!valid[2] || released[2] || force_overwrite) begin
                        if (valid[2] && !released[2] && force_overwrite)
                            steal_count <= steal_count + 1'b1;
                        valid[2]<=1; fresh[2]<=1; boundary[2]<=1; note_init[2]<=1; released[2]<=0;
                        pitch[2]<=acc_phase; tphase[2]<=acc_phase; smidi[2]<=acc_midi;
                        velocity[2]<=acc_vel; reference[2]<=acc_ref;
                        age[2]<=0; tail_age[2]<=0; segment[2]<=0; aseg[2]<=0; attack[2]<=0;
                        release_gain[2]<=16777216; fallback_gain[2]<=16777216;
                    end else omit_count <= omit_count + 1'b1;
                end else begin
                    if (!valid[3] || released[3] || force_overwrite) begin
                        if (valid[3] && !released[3] && force_overwrite)
                            steal_count <= steal_count + 1'b1;
                        valid[3]<=1; fresh[3]<=1; boundary[3]<=1; note_init[3]<=1; released[3]<=0;
                        pitch[3]<=acc_phase; tphase[3]<=acc_phase; smidi[3]<=acc_midi;
                        velocity[3]<=acc_vel; reference[3]<=acc_ref;
                        age[3]<=0; tail_age[3]<=0; segment[3]<=0; aseg[3]<=0; attack[3]<=0;
                        release_gain[3]<=16777216; fallback_gain[3]<=16777216;
                    end else omit_count <= omit_count + 1'b1;
                end
            end

            if (sample_en && !busy) begin
                busy<=1; stage<=0; mode<=0; cycle_count<=0; frame_sum<=0; mode_sum<=0; fresh<=0;
                prev_gate<=mel_gate; prev_pitch<=mel_phase; prev_test<=(mel_vel==16'hFFFF);
                diagnostic<=(mel_vel==16'hFFFF); correction<=decayed_correction;

                if (mel_vel==16'hFFFF) begin
                    valid[0]<=1; fresh[0]<=1; note_init[0]<=1; released[0]<=0; boundary[0]<=0;
                    reference[0]<=0; pitch[0]<=mel_phase; tphase[0]<=mel_tphase;
                    velocity[0]<=65535; attack[0]<=16777216;
                    release_gain[0]<=16777216; fallback_gain[0]<=16777216; correction<=0;
                end else begin
                    if (prev_test) begin valid[0]<=0; valid[1]<=0; correction<=0; end
                    if (!mel_gate && prev_gate) released[newest]<=1;
                    if (mel_gate && (!prev_gate || mel_phase!=prev_pitch || prev_test)) begin
                        if (prev_gate) released[newest]<=1;
                        if (!valid[0] || prev_test) chosen=2'd0;
                        else if (!valid[1]) chosen=2'd1;
                        else chosen = newest[0] ? 2'd0 : 2'd1;
                        if (valid[chosen] && !prev_test) begin
                            correction<=decayed_correction+$signed({{8{last_output[chosen][15]}},last_output[chosen],8'b0});
                            steal_count<=steal_count+1'b1;
                        end
                        newest<=chosen;
                        valid[chosen]<=1; fresh[chosen]<=1; boundary[chosen]<=1; note_init[chosen]<=1; released[chosen]<=0;
                        pitch[chosen]<=mel_phase; tphase[chosen]<=mel_tphase; smidi[chosen]<=7'd0;
                        velocity[chosen]<=mel_vel; reference[chosen]<=mel_ref;
                        age[chosen]<=0; tail_age[chosen]<=0; segment[chosen]<=0; aseg[chosen]<=0; attack[chosen]<=0;
                        release_gain[chosen]<=16777216; fallback_gain[chosen]<=16777216;
                    end
                end

                // Start frame even when NBA will fill this cycle. Idle → quick zero out.
                if (valid == 4'b0 &&
                    !(mel_gate && (!prev_gate || mel_phase!=prev_pitch || prev_test)) &&
                    !acc_on) begin
                    frame_sum<=0; stage<=22;
                end else begin
                    if (valid != 4'b0) slot <= first_valid(valid);
                    else slot <= 2'd0; // new attack fills via NBA before stage 3 read
                    stage <= 0;
                end
            end else if (busy) case (stage)
                0: stage<=1;
                1: stage<=2;
                2: begin frequency_product<=ratio_q*pitch[slot]; stage<=3; end
                3: begin
                    // Phase: note_init only (survives frame-start fresh<=0). Boundary must
                    // NOT zero phase — ordinary node switch keeps phase continuous.
                    phase<=note_init[slot]?0:state_q[95:64];
                    sine_phase<=note_init[slot]?0:state_q[95:64];
                    frequency<=frequency_product[47:16];
                    dc<={{8{node_q[47]}},node_q[47:24]}; ds<={{8{node_q[23]}},node_q[23:0]};
                    if (!valid[slot] || frequency_product>=56'h00800000000000) begin
                        phase<=0; sine_phase<=0; c<=0; s<=0; dc<=0; ds<=0;
                    end else if (diagnostic) begin
                        phase<=0; sine_phase<=0; frequency<={pitch[slot],8'b0};
                        c<=0; s<=(mode==0)?32'sd536870912:0; dc<=0; ds<=0;
                    end else if (fresh[slot] || boundary[slot]) begin
                        c<={node_q[95:72],8'b0}; s<={node_q[71:48],8'b0};
                    end else begin
                        c<=state_q[63:32]; s<=state_q[31:0];
                    end
                    stage<=4;
                end
                4: stage<=5;
                5: stage<=6;
                6: stage<=7;
                7: begin product_s<=sample_s*sine; sine_phase<=phase+32'h40000000; stage<=8; end
                8: stage<=9;
                9: stage<=10;
                10: stage<=11;
                11: begin product_c<=sample_c*sine; stage<=12; end
                12: begin state_d<={phase+frequency,c+dc,s+ds}; state_write<=1; stage<=13; end
                13: begin mode_sum<=mode_sum+term_s+term_c; stage<=14; end
                14: begin
                    if (mode==last_mode) stage<=15;
                    else begin mode<=mode+1'b1; stage<=0; end
                end
                15: begin
                    gain_product<=release_gain[slot]*fallback_gain[slot];
                    release_product<=release_gain[slot]*25'd4294;
                    fallback_product<=fallback_gain[slot]*25'd982;
                    attack_product<=sum_q24*attack_value; stage<=16;
                end
                16: begin combined_gain<=gain_product[48:24]; intermediate<=attack_product[55:24]; stage<=17; end
                17: begin velocity_product<=combined_gain*velocity[slot]; stage<=18; end
                18: begin effective_gain<=velocity_product[40:16]; stage<=19; end
                19: begin output_product<=intermediate*$signed({1'b0,effective_gain}); stage<=20; end
                20: begin slot_output<={{7{output_product[57]}},output_product[57:33]}; stage<=21; end
                21: begin
                    last_output[slot]<=slot_output[15:0];
                    frame_sum<=frame_sum+slot_output;
                    boundary[slot]<=0;
                    // All modes of this slot have run (15–21 only after last_mode).
                    note_init[slot]<=0;
                    if (valid[slot] && !diagnostic) begin
                        if (released[slot]) begin
                            if (release_gain[slot]>((release_product+50'd16777215)>>24))
                                release_gain[slot]<=release_gain[slot]-release_product[48:24]-(|release_product[23:0]);
                            else begin release_gain[slot]<=0; valid[slot]<=0; end
                        end
                        if (segment[slot]==last_node) begin
                            if (tail_age[slot]<195313) tail_age[slot]<=tail_age[slot]+1'b1;
                            else valid[slot]<=0;
                            if (fallback_gain[slot]>((fallback_product+50'd16777215)>>24))
                                fallback_gain[slot]<=fallback_gain[slot]-fallback_product[48:24]-(|fallback_product[23:0]);
                            else begin fallback_gain[slot]<=0; valid[slot]<=0; end
                        end
                        if (age[slot]!=262143) age[slot]<=age[slot]+1'b1;
                        if (age[slot]+19'd1>={1'b0,end_q} && segment[slot]!=last_node) begin
                            segment[slot]<=segment[slot]+1'b1; boundary[slot]<=1;
                        end
                        if (age[slot]+19'd1>={1'b0,attack_q[81:64]}) begin
                            attack[slot]<=attack_q[63:32];
                            if (aseg[slot]!=7) aseg[slot]<=aseg[slot]+1'b1;
                        end else attack[slot]<=attack[slot]+$signed(attack_q[31:0]);
                    end
                    // next valid slot or finish
                    found_nxt = 0; nxt = slot;
                    if (slot < 2'd3) begin
                        if (valid[slot+2'd1]) begin nxt=slot+2'd1; found_nxt=1; end
                        else if (slot < 2'd2 && valid[slot+2'd2]) begin nxt=slot+2'd2; found_nxt=1; end
                        else if (slot < 2'd1 && valid[slot+2'd3]) begin nxt=slot+2'd3; found_nxt=1; end
                    end
                    if (found_nxt) begin
                        slot<=nxt; mode<=0; mode_sum<=0; stage<=0;
                    end else stage<=22;
                end
                22: begin final_output<=frame_sum+(correction>>>8); stage<=23; end
                23: begin
                    if (final_output>32767) begin sample_out<=32767; saturation_count<=saturation_count+1'b1; end
                    else if (final_output<-32768) begin sample_out<=-32768; saturation_count<=saturation_count+1'b1; end
                    else sample_out<=final_output[15:0];
                    busy<=0;
                    if (cycle_count>max_cycles) max_cycles<=cycle_count;
                end
                default: busy<=0;
            endcase
        end
    end
endmodule

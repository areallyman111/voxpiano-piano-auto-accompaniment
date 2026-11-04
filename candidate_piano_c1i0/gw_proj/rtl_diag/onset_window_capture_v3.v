`timescale 1ns/1ps
// E41 sparse lifecycle capture. See tools/protocol_spec.json.
// Never controls the functional event/voice path. All snapshots are pre-edge.
module onset_window_capture_v3 #(
    parameter integer PUB_DEPTH = 1024,
    parameter integer EVT_DEPTH = 512,
    parameter integer ATK_DEPTH = 256,
    parameter [63:0] WINDOW_TICKS = 64'd400000000,
    parameter [63:0] REARM_SILENCE_TICKS = 64'd2500000,
    parameter [7:0] PROTO_VER = 8'd41
)(
    input wire clk, rst_n,
    input wire [63:0] time_ticks,
    input wire pitch_publish, pitch_voiced,
    input wire [23:0] pitch_phase_inc,
    input wire [63:0] pitch_time_ticks,
    input wire event_hs, event_is_on,
    input wire [6:0] event_midi,
    input wire [31:0] event_session, event_seq, event_note_id,
    input wire [63:0] event_time_ticks,
    input wire attack_observed,
    input wire [6:0] attack_midi,
    input wire [31:0] attack_note_id, attack_session,
    input wire gate, export_ready,
    output reg export_valid,
    output reg [159:0] export_data,
    output reg window_active, export_busy, incomplete,
    output reg [31:0] gen_pub, gen_evt, gen_atk,
    output reg [31:0] store_pub, store_evt, store_atk,
    output reg [31:0] drop_pub, drop_evt, drop_atk,
    output reg [31:0] windows_completed, win_id, export_rec_count,
    output wire [31:0] pub_capacity, evt_capacity, atk_capacity,
    input wire [1:0] event_role,
    input wire [15:0] event_velocity,
    input wire [7:0] event_source,
    input wire attack_predicate,
    input wire prev_pub_valid, prev_pub_voiced, prev_pub_in_range,
    input wire [23:0] prev_pub_phase_inc,
    input wire [63:0] prev_pub_time_ticks,
    input wire held_valid,
    input wire [6:0] held_midi,
    input wire [31:0] held_note_id, held_session,
    input wire [6:0] router_midi,
    input wire [31:0] router_note_id, router_session,
    input wire [15:0] router_velocity,
    input wire router_busy
);
    localparam integer PAW = (PUB_DEPTH > 1) ? $clog2(PUB_DEPTH) : 1;
    localparam integer EAW = (EVT_DEPTH > 1) ? $clog2(EVT_DEPTH) : 1;
    localparam integer AAW = (ATK_DEPTH > 1) ? $clog2(ATK_DEPTH) : 1;
    localparam [1:0] IDLE=0, CAPTURE=1, EXPORT=2;
    localparam [2:0] ISSUE=0, WAIT_READ=1, LATCH_READ=2, SEND=3, CRC=4, ADVANCE=5;
    localparam [7:0] PUB=1, EVT=2, ATK=3, META=4, TRAILER=5, STATUS=6;
    assign pub_capacity=PUB_DEPTH;
    assign evt_capacity=EVT_DEPTH;
    assign atk_capacity=ATK_DEPTH;

    // Normal synchronous RAM templates: exactly one write path per memory.
    // No RAM reset, no async read, no special trigger write port.
    (* syn_ramstyle = "normal" *) reg [191:0] pub_mem [0:PUB_DEPTH-1];
    (* syn_ramstyle = "normal" *) reg [319:0] evt_mem [0:EVT_DEPTH-1];
    (* syn_ramstyle = "normal" *) reg [191:0] atk_mem [0:ATK_DEPTH-1];
    reg pub_we, evt_we, atk_we;
    reg [PAW-1:0] pub_waddr, pub_raddr;
    reg [EAW-1:0] evt_waddr, evt_raddr;
    reg [AAW-1:0] atk_waddr, atk_raddr;
    reg [191:0] pub_wdata, pub_rdata, atk_wdata, atk_rdata;
    reg [319:0] evt_wdata, evt_rdata;
    always @(posedge clk) begin
        if (pub_we) pub_mem[pub_waddr] <= pub_wdata;
        pub_rdata <= pub_mem[pub_raddr];
    end
    always @(posedge clk) begin
        if (evt_we) evt_mem[evt_waddr] <= evt_wdata;
        evt_rdata <= evt_mem[evt_raddr];
    end
    always @(posedge clk) begin
        if (atk_we) atk_mem[atk_waddr] <= atk_wdata;
        atk_rdata <= atk_mem[atk_raddr];
    end

    reg [1:0] state;
    reg armed, publication_known, last_known_voiced, last_in_range;
    reg [63:0] epoch, unvoiced_since;
    reg [767:0] metadata;
    reg [319:0] record_data;
    reg [2:0] exp_state;
    reg [7:0] exp_type, chunk_index;
    reg [31:0] read_index, crc_run;
    reg [159:0] crc_shift;
    reg [7:0] crc_bit;
    wire [6:0] raw_midi;
    wire raw_in_range;
    phase_note_quantizer qraw(
        .phase_inc(pitch_phase_inc), .held_valid(1'b0), .held_midi(7'd0),
        .midi(raw_midi), .in_range(raw_in_range));
    // Only a real unvoiced PUB establishes silence; missing PUBs retain its last known state.
    wire silence_mature = publication_known && !last_known_voiced &&
        (time_ticks-unvoiced_since)>=REARM_SILENCE_TICKS;
    // Use pre-edge silence too: the returning voiced PUB may itself reach the threshold.
    wire trigger = state==IDLE && (armed || silence_mature) && pitch_publish && pitch_voiced;
    wire in_window = trigger || (state==CAPTURE && (time_ticks-epoch)<WINDOW_TICKS);
    wire pub_fire = in_window && pitch_publish &&
        (trigger || pitch_voiced!=last_known_voiced || raw_in_range!=last_in_range);
    wire evt_fire = in_window && event_hs;
    wire atk_fire = in_window && attack_predicate;
    wire [31:0] relative_ticks = trigger ? 32'd0 : (time_ticks-epoch);
    wire [31:0] pub_index = trigger ? 32'd0 : store_pub;
    wire [31:0] evt_index = trigger ? 32'd0 : store_evt;
    wire [31:0] atk_index = trigger ? 32'd0 : store_atk;
    wire [31:0] flags = {28'd0,(drop_atk!=0),(drop_evt!=0),(drop_pub!=0),incomplete};
    reg [7:0] chunk_count;
    reg [63:0] payload;
    always @* begin
        chunk_count=0; payload=0;
        case (exp_type)
            META: begin chunk_count=12; payload=metadata[chunk_index*64 +: 64]; end
            PUB: begin chunk_count=3; payload=record_data[chunk_index*64 +: 64]; end
            EVT: begin chunk_count=5; payload=record_data[chunk_index*64 +: 64]; end
            ATK: begin chunk_count=3; payload=record_data[chunk_index*64 +: 64]; end
            STATUS: begin
                chunk_count=5;
                case (chunk_index)
                    0: payload={store_pub,gen_pub};
                    1: payload={gen_evt,drop_pub};
                    2: payload={drop_evt,store_evt};
                    3: payload={store_atk,gen_atk};
                    4: payload={flags,drop_atk};
                    default: payload=0;
                endcase
            end
            TRAILER: begin
                chunk_count=2;
                if (chunk_index==0) payload={~crc_run,export_rec_count};
                else payload={export_rec_count+32'd1,store_pub+store_evt+store_atk};
            end
            default: begin chunk_count=0; payload=0; end
        endcase
    end

    always @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            state<=IDLE; armed<=1; publication_known<=0; last_known_voiced<=0; last_in_range<=0;
            epoch<=0; unvoiced_since<=0; metadata<=0; record_data<=0;
            pub_we<=0; evt_we<=0; atk_we<=0;
            pub_waddr<=0; pub_raddr<=0; evt_waddr<=0; evt_raddr<=0; atk_waddr<=0; atk_raddr<=0;
            pub_wdata<=0; evt_wdata<=0; atk_wdata<=0;
            export_valid<=0; export_data<=0; window_active<=0; export_busy<=0; incomplete<=0;
            gen_pub<=0; gen_evt<=0; gen_atk<=0;
            store_pub<=0; store_evt<=0; store_atk<=0;
            drop_pub<=0; drop_evt<=0; drop_atk<=0;
            windows_completed<=0; win_id<=0; export_rec_count<=0;
            exp_state<=SEND; exp_type<=META; chunk_index<=0; read_index<=0;
            crc_run<=32'hffffffff; crc_shift<=0; crc_bit<=0;
        end else begin
            pub_we<=0; evt_we<=0; atk_we<=0;
            if (pitch_publish) begin
                publication_known<=1;
                last_known_voiced<=pitch_voiced;
                last_in_range<=raw_in_range;
                if (!pitch_voiced && (!publication_known || last_known_voiced))
                    unvoiced_since<=time_ticks;
            end
            // A voiced PUB invalidates old silence in EVERY state, including final END.
            // Initial armed survives idle/unknown time until its first voiced trigger.
            if (pitch_publish && pitch_voiced) armed<=0;
            else if (state==IDLE && silence_mature) armed<=1;
            else if (state!=IDLE) armed<=0;
            if (trigger) begin
                state<=CAPTURE; window_active<=1; armed<=0;
                epoch<=time_ticks; win_id<=win_id+1'b1; incomplete<=0;
                gen_pub<=0; gen_evt<=0; gen_atk<=0;
                store_pub<=0; store_evt<=0; store_atk<=0;
                drop_pub<=0; drop_evt<=0; drop_atk<=0;
                metadata[63:0]<=time_ticks;
                metadata[127:64]<=WINDOW_TICKS;
                metadata[191:128]<={REARM_SILENCE_TICKS[31:0],32'd50000000};
                metadata[255:192]<={evt_capacity,pub_capacity};
                metadata[319:256]<={26'd0,router_busy,gate,held_valid,prev_pub_in_range,prev_pub_voiced,prev_pub_valid,atk_capacity};
                metadata[383:320]<=prev_pub_time_ticks;
                metadata[447:384]<={25'd0,held_midi,8'd0,prev_pub_phase_inc};
                metadata[511:448]<={held_session,held_note_id};
                metadata[575:512]<={router_session,router_note_id};
                metadata[639:576]<={16'd0,router_velocity,25'd0,router_midi};
                metadata[703:640]<=pitch_time_ticks;
                metadata[767:704]<={22'd0,raw_in_range,1'b1,1'b0,raw_midi,8'd0,pitch_phase_inc};
            end
            // Trigger and running capture share these exact write controls.
            if (pub_fire) begin
                gen_pub<=trigger ? 32'd1 : gen_pub+1'b1;
                if (pub_index<PUB_DEPTH) begin
                    pub_we<=1; pub_waddr<=pub_index[PAW-1:0];
                    pub_wdata<={25'd0,raw_midi,5'd0,trigger,raw_in_range,pitch_voiced,pitch_phase_inc,
                        pitch_time_ticks,relative_ticks,(trigger ? 32'd0 : gen_pub)};
                    store_pub<=pub_index+1'b1;
                end else begin drop_pub<=trigger ? 32'd1 : drop_pub+1'b1; incomplete<=1; end
            end
            if (evt_fire) begin
                gen_evt<=trigger ? 32'd1 : gen_evt+1'b1;
                if (evt_index<EVT_DEPTH) begin
                    evt_we<=1; evt_waddr<=evt_index[EAW-1:0];
                    evt_wdata<={32'd0,24'd0,event_source,
                        6'd0,event_velocity,event_midi,event_role,event_is_on,event_note_id,
                        event_seq,event_session,event_time_ticks,relative_ticks,(trigger ? 32'd0 : gen_evt)};
                    store_evt<=evt_index+1'b1;
                end else begin drop_evt<=trigger ? 32'd1 : drop_evt+1'b1; incomplete<=1; end
            end
            if (atk_fire) begin
                gen_atk<=trigger ? 32'd1 : gen_atk+1'b1;
                if (atk_index<ATK_DEPTH) begin
                    atk_we<=1; atk_waddr<=atk_index[AAW-1:0];
                    atk_wdata<={32'd0,23'd0,1'b1,attack_midi,gate,attack_session,attack_note_id,
                        relative_ticks,(trigger ? 32'd0 : gen_atk)};
                    store_atk<=atk_index+1'b1;
                end else begin drop_atk<=trigger ? 32'd1 : drop_atk+1'b1; incomplete<=1; end
            end
            if (state==CAPTURE && (time_ticks-epoch)>=WINDOW_TICKS) begin
                state<=EXPORT; window_active<=0; export_busy<=1; export_valid<=0;
                exp_type<=META; exp_state<=SEND; chunk_index<=0; read_index<=0;
                export_rec_count<=0; crc_run<=32'hffffffff;
                windows_completed<=windows_completed+1'b1;
            end
            if (state==EXPORT) begin
                case (exp_state)
                    ISSUE: begin
                        if ((exp_type==PUB && read_index>=store_pub) ||
                            (exp_type==EVT && read_index>=store_evt) ||
                            (exp_type==ATK && read_index>=store_atk)) begin
                            read_index<=0; chunk_index<=0;
                            if (exp_type==PUB) exp_type<=EVT;
                            else if (exp_type==EVT) exp_type<=ATK;
                            else begin exp_type<=STATUS; exp_state<=SEND; end
                        end else begin
                            pub_raddr<=read_index[PAW-1:0];
                            evt_raddr<=read_index[EAW-1:0];
                            atk_raddr<=read_index[AAW-1:0];
                            exp_state<=WAIT_READ;
                        end
                    end
                    WAIT_READ: exp_state<=LATCH_READ;
                    LATCH_READ: begin
                        case (exp_type)
                            PUB: record_data<={128'd0,pub_rdata};
                            EVT: record_data<=evt_rdata;
                            ATK: record_data<={128'd0,atk_rdata};
                            default: record_data<=0;
                        endcase
                        exp_state<=SEND;
                    end
                    SEND: begin
                        if (!export_valid) begin
                            export_data<={PROTO_VER,exp_type,chunk_index,chunk_count,win_id,export_rec_count,payload};
                            export_valid<=1;
                        end else if (export_ready) begin
                            export_valid<=0; export_rec_count<=export_rec_count+1'b1;
                            if (exp_type!=TRAILER) begin
                                crc_shift<=export_data; crc_bit<=0; exp_state<=CRC;
                            end else exp_state<=ADVANCE;
                        end
                    end
                    // One bit per clock bounds CRC logic to a shift/XOR, not a 160-bit combinational chain.
                    CRC: begin
                        crc_run <= (crc_run[0]^crc_shift[0]) ?
                            (crc_run>>1)^32'hedb88320 : (crc_run>>1);
                        crc_shift<=crc_shift>>1;
                        if (crc_bit==159) exp_state<=ADVANCE;
                        else crc_bit<=crc_bit+1'b1;
                    end
                    ADVANCE: begin
                        if (chunk_index+1'b1<chunk_count) begin chunk_index<=chunk_index+1'b1; exp_state<=SEND; end
                        else begin
                            chunk_index<=0;
                            case (exp_type)
                                META: begin exp_type<=PUB; exp_state<=ISSUE; read_index<=0; end
                                PUB,EVT,ATK: begin read_index<=read_index+1'b1; exp_state<=ISSUE; end
                                STATUS: begin exp_type<=TRAILER; exp_state<=SEND; end
                                TRAILER: begin
                                    state<=IDLE; export_busy<=0;
                                    armed<=silence_mature && !(pitch_publish && pitch_voiced);
                                end
                                default: exp_state<=ISSUE;
                            endcase
                        end
                    end
                    default: exp_state<=ISSUE;
                endcase
            end
        end
    end
endmodule

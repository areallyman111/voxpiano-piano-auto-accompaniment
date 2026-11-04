// Causal past-only "approximate repeat" frequency pull (E62 → E67 C1 harden).
// Match ~53c (>>5), pull ~27c (>>6). Multi-cycle hist scan; latched phase_in.
// Strike still commits registered out_r. No ET snap / future median.
module repeat_phase_pull(
    input  wire        clk,
    input  wire        rst_n,
    input  wire        clear,
    input  wire [63:0] time_ticks,
    input  wire        strike,
    input  wire [23:0] phase_in,
    output wire [23:0] phase_out,
    output wire        pulled,
    output reg  [31:0] pull_count
);
    localparam [63:0] EXPIRE_TICKS = 64'd100000000;
    localparam integer DEPTH = 8;

    reg [23:0] hist_phase [0:DEPTH-1];
    reg [63:0] hist_time  [0:DEPTH-1];
    reg [DEPTH-1:0] hist_valid;

    reg [23:0] out_r;
    reg        pulled_r;
    reg [23:0] phase_r;
    reg [2:0]  scan_i;
    reg        scan_found;
    reg [23:0] scan_best;
    reg [2:0]  st;

    localparam [2:0] ST_LOAD = 3'd0, ST_SCAN = 3'd1, ST_PULL = 3'd2, ST_COMMIT = 3'd3;

    integer i;
    reg [23:0] hi_s, lo_s;
    reg        hit_s;
    reg [23:0] cand_s;
    reg        do_pull_s;

    assign phase_out = out_r;
    assign pulled    = pulled_r;

    always @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            hist_valid <= {DEPTH{1'b0}};
            pull_count <= 0;
            out_r <= 0;
            pulled_r <= 0;
            phase_r <= 0;
            scan_i <= 0;
            scan_found <= 0;
            scan_best <= 0;
            st <= ST_LOAD;
            for (i = 0; i < DEPTH; i = i + 1) begin
                hist_phase[i] <= 0;
                hist_time[i] <= 0;
            end
        end else if (clear) begin
            hist_valid <= {DEPTH{1'b0}};
            out_r <= phase_in;
            pulled_r <= 1'b0;
            phase_r <= phase_in;
            scan_i <= 0;
            scan_found <= 0;
            scan_best <= 0;
            st <= ST_LOAD;
        end else begin
            for (i = 0; i < DEPTH; i = i + 1) begin
                if (hist_valid[i] && (time_ticks - hist_time[i]) > EXPIRE_TICKS)
                    hist_valid[i] <= 1'b0;
            end

            case (st)
                ST_LOAD: begin
                    phase_r <= phase_in;
                    scan_i <= 0;
                    scan_found <= 1'b0;
                    scan_best <= 24'd0;
                    st <= ST_SCAN;
                end
                ST_SCAN: begin
                    hit_s = 1'b0;
                    hi_s = phase_r;
                    lo_s = phase_r;
                    if (hist_valid[scan_i] &&
                        (time_ticks - hist_time[scan_i]) <= EXPIRE_TICKS &&
                        !scan_found) begin
                        if (phase_r >= hist_phase[scan_i]) begin
                            hi_s = phase_r;
                            lo_s = hist_phase[scan_i];
                        end else begin
                            hi_s = hist_phase[scan_i];
                            lo_s = phase_r;
                        end
                        if ((hi_s - lo_s) <= (lo_s >> 5))
                            hit_s = 1'b1;
                    end
                    if (hit_s) begin
                        scan_found <= 1'b1;
                        scan_best <= hist_phase[scan_i];
                    end
                    if (scan_i == 3'd7)
                        st <= ST_PULL;
                    else
                        scan_i <= scan_i + 3'd1;
                end
                ST_PULL: begin
                    cand_s = phase_r;
                    do_pull_s = 1'b0;
                    if (scan_found && (phase_r != scan_best)) begin
                        if (phase_r > scan_best) begin
                            cand_s = phase_r - (phase_r >> 6);
                            if (cand_s < scan_best) cand_s = scan_best;
                        end else begin
                            cand_s = phase_r + (phase_r >> 6);
                            if (cand_s > scan_best) cand_s = scan_best;
                        end
                        if (cand_s != phase_r) do_pull_s = 1'b1;
                    end
                    out_r <= do_pull_s ? cand_s : phase_r;
                    pulled_r <= do_pull_s;
                    st <= ST_COMMIT;
                end
                default: begin
                    st <= ST_LOAD;
                end
            endcase

            if (strike) begin
                if (pulled_r) pull_count <= pull_count + 1'b1;
                for (i = DEPTH-1; i > 0; i = i - 1) begin
                    hist_phase[i] <= hist_phase[i-1];
                    hist_time[i]  <= hist_time[i-1];
                    hist_valid[i] <= hist_valid[i-1];
                end
                hist_phase[0] <= out_r;
                hist_time[0]  <= time_ticks;
                hist_valid[0] <= 1'b1;
            end
        end
    end
endmodule

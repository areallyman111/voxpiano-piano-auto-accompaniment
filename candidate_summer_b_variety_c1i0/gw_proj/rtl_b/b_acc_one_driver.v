`timescale 1ns / 1ps
// Single-inner accompaniment → voice slots 2/3.
// No force hard-cut of a live (non-released) tail: prefer free/released slot, else omit.
module b_acc_one_driver (
    input  wire        clk,
    input  wire        rst_n,
    input  wire        clear_all,
    input  wire        enable,
    input  wire        strike_valid,     // 1-cycle: new inner on
    input  wire [6:0]  strike_midi,
    input  wire [15:0] strike_vel,
    input  wire [23:0] strike_phase,
    input  wire        release_valid,    // 1-cycle: release matching midi
    input  wire [6:0]  release_midi,
    input  wire        release_all,
    // voice interface
    output reg         acc_on,
    output reg         acc_off,          // midi-match release
    output reg         acc_off_all,
    output reg         acc_load_hi,      // 1=slot2, 0=slot3
    output reg         force_overwrite,  // only when target already released/empty path
    output reg  [6:0]  acc_midi,
    output reg  [23:0] acc_phase,
    output reg  [15:0] acc_vel,
    output reg  [31:0] omit_pulse_count,
    output reg         slot2_live,
    output reg         slot3_live,
    output reg  [6:0]  slot2_midi,
    output reg  [6:0]  slot3_midi
);
    // Track logical live (pre-release). Release marks !live but voice may still audible.
    always @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            acc_on<=0; acc_off<=0; acc_off_all<=0; acc_load_hi<=0; force_overwrite<=0;
            acc_midi<=0; acc_phase<=0; acc_vel<=0; omit_pulse_count<=0;
            slot2_live<=0; slot3_live<=0; slot2_midi<=0; slot3_midi<=0;
        end else begin
            acc_on<=0; acc_off<=0; acc_off_all<=0; force_overwrite<=0;
            if (clear_all || !enable) begin
                if (slot2_live || slot3_live) acc_off_all <= 1'b1;
                slot2_live<=0; slot3_live<=0; slot2_midi<=0; slot3_midi<=0;
            end else begin
                if (release_all) begin
                    acc_off_all <= 1'b1;
                    slot2_live<=0; slot3_live<=0; slot2_midi<=0; slot3_midi<=0;
                end else if (release_valid) begin
                    acc_off <= 1'b1;
                    acc_midi <= release_midi;
                    if (slot2_live && slot2_midi == release_midi) begin
                        slot2_live <= 1'b0;
                    end
                    if (slot3_live && slot3_midi == release_midi) begin
                        slot3_live <= 1'b0;
                    end
                end else if (strike_valid) begin
                    // Prefer empty logical slot; never force over live.
                    if (!slot2_live) begin
                        acc_on <= 1'b1;
                        acc_load_hi <= 1'b1;
                        force_overwrite <= 1'b0; // empty or releasing voice OK without force
                        acc_midi <= strike_midi;
                        acc_phase <= strike_phase;
                        acc_vel <= strike_vel;
                        slot2_live <= 1'b1;
                        slot2_midi <= strike_midi;
                    end else if (!slot3_live) begin
                        acc_on <= 1'b1;
                        acc_load_hi <= 1'b0;
                        force_overwrite <= 1'b0;
                        acc_midi <= strike_midi;
                        acc_phase <= strike_phase;
                        acc_vel <= strike_vel;
                        slot3_live <= 1'b1;
                        slot3_midi <= strike_midi;
                    end else begin
                        omit_pulse_count <= omit_pulse_count + 1'b1;
                    end
                end
            end
        end
    end
endmodule

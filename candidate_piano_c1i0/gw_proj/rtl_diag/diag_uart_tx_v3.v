`timescale 1ns/1ps
// 8N1 UART TX v3. Frame: A5 5A | 20B LE payload | CRC8(poly=0x07 over payload only).
// Entire 160-bit record latched on accept; payload bytes and final CRC taken from
// frozen snap / crc_latched so the shifter never sees a moving source.
module diag_uart_tx_v3 #(
    parameter integer CLKS_PER_BIT = 50
)(
    input wire clk,
    input wire rst_n,
    input wire export_valid,
    input wire [159:0] export_data,
    output reg export_ready,
    output reg uart_tx,
    output reg [31:0] bytes_sent,
    output reg framing_busy
);
    localparam [7:0] MAGIC0 = 8'hA5, MAGIC1 = 8'h5A;
    reg [4:0] byte_idx;
    reg [3:0] bit_idx;
    reg [15:0] clk_div;
    reg [7:0] pay_rom [0:19];
    reg [7:0] crc_run, crc_latched, tx_byte;
    reg active;
    integer k;
    reg [4:0] nxt;
    reg [7:0] pb;

    function automatic [7:0] crc8_update;
        input [7:0] c, d;
        integer i; reg [7:0] x;
        begin
            x = c ^ d;
            for (i = 0; i < 8; i = i + 1)
                x = x[7] ? {x[6:0], 1'b0} ^ 8'h07 : {x[6:0], 1'b0};
            crc8_update = x;
        end
    endfunction

    always @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            uart_tx <= 1; export_ready <= 1; framing_busy <= 0; bytes_sent <= 0;
            byte_idx <= 0; bit_idx <= 0; clk_div <= 0;
            crc_run <= 0; crc_latched <= 0; tx_byte <= 0; active <= 0;
            for (k = 0; k < 20; k = k + 1) pay_rom[k] <= 0;
        end else if (!active) begin
            uart_tx <= 1; export_ready <= 1; framing_busy <= 0;
            if (export_valid) begin
                for (k = 0; k < 20; k = k + 1)
                    pay_rom[k] <= export_data[8*k +: 8];
                crc_run <= 0;
                crc_latched <= 0;
                byte_idx <= 0;
                bit_idx <= 0;
                clk_div <= 0;
                export_ready <= 0;
                framing_busy <= 1;
                active <= 1;
                tx_byte <= MAGIC0;
                uart_tx <= 0;
            end
        end else begin
            export_ready <= 0;
            framing_busy <= 1;
            if (clk_div + 1 < CLKS_PER_BIT[15:0]) clk_div <= clk_div + 1;
            else begin
                clk_div <= 0;
                if (bit_idx == 0) begin
                    uart_tx <= tx_byte[0];
                    bit_idx <= 1;
                end else if (bit_idx < 8) begin
                    uart_tx <= tx_byte[bit_idx];
                    bit_idx <= bit_idx + 1;
                end else if (bit_idx == 8) begin
                    uart_tx <= 1;
                    bit_idx <= 9;
                end else begin
                    bytes_sent <= bytes_sent + 1;
                    bit_idx <= 0;
                    if (byte_idx == 5'd22) begin
                        active <= 0;
                        framing_busy <= 0;
                        export_ready <= 1;
                        uart_tx <= 1;
                    end else begin
                        nxt = byte_idx + 5'd1;
                        byte_idx <= nxt;
                        if (nxt == 5'd1) begin
                            tx_byte <= MAGIC1;
                        end else if (nxt >= 5'd2 && nxt <= 5'd21) begin
                            pb = pay_rom[nxt - 5'd2];
                            tx_byte <= pb;
                            crc_run <= crc8_update(crc_run, pb);
                            if (nxt == 5'd21)
                                crc_latched <= crc8_update(crc_run, pb);
                        end else begin
                            tx_byte <= crc_latched;
                        end
                        uart_tx <= 0;
                    end
                end
            end
        end
    end
endmodule

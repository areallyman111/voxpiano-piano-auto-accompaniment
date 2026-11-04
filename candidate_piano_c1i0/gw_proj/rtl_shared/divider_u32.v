// =============================================================================
// divider_u32.v — 32 拍无符号恢复除法 quotient = dividend / divisor
// =============================================================================
module divider_u32 (
    input  wire        clk,
    input  wire        rst_n,
    input  wire        start,
    input  wire [31:0] dividend,
    input  wire [23:0] divisor,
    output reg  [23:0] quotient,
    output reg         done
);
    reg        busy;
    reg [5:0]  left;   // remaining steps
    reg [63:0] rq;
    reg [23:0] dvr;

    wire [63:0] shl  = {rq[62:0], 1'b0};
    wire [31:0] top  = shl[63:32];
    wire        take = (top >= {8'd0, dvr});
    wire [63:0] nxt  = take ? {(top - {8'd0, dvr}), shl[31:1], 1'b1}
                            : {top, shl[31:1], 1'b0};

    always @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            busy     <= 1'b0;
            left     <= 6'd0;
            rq       <= 64'd0;
            dvr      <= 24'd0;
            quotient <= 24'd0;
            done     <= 1'b0;
        end else begin
            done <= 1'b0;
            if (start && !busy) begin
                if (divisor == 24'd0) begin
                    quotient <= 24'd0;
                    done     <= 1'b1;
                end else begin
                    busy <= 1'b1;
                    left <= 6'd32;
                    rq   <= {32'd0, dividend};
                    dvr  <= divisor;
                end
            end else if (busy) begin
                rq   <= nxt;
                left <= left - 6'd1;
                if (left == 6'd1) begin
                    busy     <= 1'b0;
                    quotient <= nxt[23:0];
                    done     <= 1'b1;
                end
            end
        end
    end
endmodule

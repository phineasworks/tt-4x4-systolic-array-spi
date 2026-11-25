// input_stager.v -- collect the 2N bytes of one step
//   byte order per step: A lane 0 .. A lane N-1, B lane 0 .. B lane N-1
//   a_vec[8*i +: 8] = A lane i, b_vec[8*j +: 8] = B lane j

`default_nettype none

module input_stager #(
    parameter N = 4                // must make 2N a power of two (N = 2, 4, 8)
) (
    input  wire           clk,
    input  wire           rst_n,
    input  wire [7:0]     strm_byte,
    input  wire           strm_valid,
    input  wire           accept,
    input  wire           clr,
    output wire [8*N-1:0] a_vec,
    output wire [8*N-1:0] b_vec,
    output reg            vec_valid
);

    localparam integer NB   = 2 * N;
    localparam integer IW   = $clog2(NB);
    localparam integer LAST_I = NB - 1;
    localparam [IW-1:0] LAST = LAST_I[IW-1:0];

    reg [8*NB-1:0] vbuf;
    reg [IW-1:0]   idx;

    always @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            vbuf      <= {8*NB{1'b0}};
            idx       <= {IW{1'b0}};
            vec_valid <= 1'b0;
        end else begin
            vec_valid <= 1'b0;
            if (clr) begin
                vbuf <= {8*NB{1'b0}};
                idx  <= {IW{1'b0}};
            end else if (strm_valid && accept) begin
                vbuf[8*idx +: 8] <= strm_byte;
                idx              <= idx + 1'b1;
                if (idx == LAST)
                    vec_valid <= 1'b1;
            end
        end
    end

    assign a_vec = vbuf[8*N-1:0];
    assign b_vec = vbuf[16*N-1:8*N];

endmodule

`default_nettype wire

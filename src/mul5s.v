// mul5s.v -- 5x5 signed multiplier

`default_nettype none

module mul5s (
    input  wire signed [4:0] a,
    input  wire signed [4:0] b,
    output wire signed [9:0] p
);
    assign p = a * b;
endmodule

`default_nettype wire

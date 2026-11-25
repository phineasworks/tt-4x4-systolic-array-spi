// pe.v -- output-stationary processing element, PIPE = 1 (PLAN.md 4.5)

`default_nettype none

module pe #(
    parameter ACC_W = 17           // >= 17
) (
    input  wire                     clk,
    input  wire                     rst_n,
    input  wire                     en,      // advance one step
    input  wire                     clr,     // clear (priority over en)
    input  wire                     mode,
    input  wire [7:0]               a_in,
    input  wire [7:0]               b_in,
    output reg  [7:0]               a_out,
    output reg  [7:0]               b_out,
    output reg  signed [ACC_W-1:0]  acc
);

    wire signed [16:0] prod;

    mac_int8_int4 u_mac (.mode(mode), .a(a_in), .b(b_in), .prod(prod));

    reg signed [16:0] prod_r;

    // sign extension 17 -> ACC_W (a zero-width replication is illegal in Verilog-2005)
    wire signed [ACC_W-1:0] prod_ext;
    generate
        if (ACC_W == 17) begin : g_noext
            assign prod_ext = prod_r;
        end else begin : g_ext
            assign prod_ext = {{(ACC_W-17){prod_r[16]}}, prod_r};
        end
    endgenerate

    always @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            prod_r <= 17'sd0;
            acc    <= {ACC_W{1'b0}};
            a_out  <= 8'd0;
            b_out  <= 8'd0;
        end else if (clr) begin
            prod_r <= 17'sd0;
            acc    <= {ACC_W{1'b0}};
            a_out  <= 8'd0;
            b_out  <= 8'd0;
        end else if (en) begin
            prod_r <= prod;
            acc    <= acc + prod_ext;
            a_out  <= a_in;
            b_out  <= b_in;
        end
    end

endmodule

`default_nettype wire

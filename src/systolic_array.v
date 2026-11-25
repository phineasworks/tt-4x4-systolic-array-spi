// systolic_array.v -- N x N output-stationary array
//
//   A flows left -> right, B flows top -> bottom.
//   Lane i of A and of B is delayed i steps by a skew shift register, so PE(i,j)
//   sees the operands sent at step t during step t + i + j.
//   mode reaches the PEs through an N*N-stage shift chain (one local copy per PE),
//   which avoids a single high-fanout register (Yosys would merge plain copies).
//   c_flat[(i*N+j)*ACC_W +: ACC_W] = C[i][j]

`default_nettype none

module systolic_array #(
    parameter N     = 4,
    parameter ACC_W = 18
) (
    input  wire                   clk,
    input  wire                   rst_n,
    input  wire                   step_en,
    input  wire                   clr,
    input  wire                   mode,
    input  wire [8*N-1:0]         a_vec,     // [8*i +: 8] = lane i
    input  wire [8*N-1:0]         b_vec,
    output wire [N*N*ACC_W-1:0]   c_flat
);

    genvar i, j;

    // ---------------- skew: lane i delayed by i steps ----------------
    wire [8*N-1:0] a_sk, b_sk;

    generate
        for (i = 0; i < N; i = i + 1) begin : g_skew
            if (i == 0) begin : g_d0
                assign a_sk[7:0] = a_vec[7:0];
                assign b_sk[7:0] = b_vec[7:0];
            end else begin : g_dn
                reg [7:0] a_sr [0:i-1];
                reg [7:0] b_sr [0:i-1];
                integer k;
                always @(posedge clk or negedge rst_n) begin
                    if (!rst_n) begin
                        for (k = 0; k < i; k = k + 1) begin
                            a_sr[k] <= 8'd0;
                            b_sr[k] <= 8'd0;
                        end
                    end else if (clr) begin
                        for (k = 0; k < i; k = k + 1) begin
                            a_sr[k] <= 8'd0;
                            b_sr[k] <= 8'd0;
                        end
                    end else if (step_en) begin
                        a_sr[0] <= a_vec[8*i +: 8];
                        b_sr[0] <= b_vec[8*i +: 8];
                        for (k = 1; k < i; k = k + 1) begin
                            a_sr[k] <= a_sr[k-1];
                            b_sr[k] <= b_sr[k-1];
                        end
                    end
                end
                assign a_sk[8*i +: 8] = a_sr[i-1];
                assign b_sk[8*i +: 8] = b_sr[i-1];
            end
        end
    endgenerate

    // ---------------- mode shift chain: PE k = i*N+j gets mode k+1 cycles later ----------------
    reg [N*N-1:0] m;

    always @(posedge clk or negedge rst_n) begin
        if (!rst_n) m <= {N*N{1'b0}};
        else        m <= {m[N*N-2:0], mode};
    end

    // ---------------- clear shift chain: PE k is cleared k+1 cycles after clr ----------------
    // A single clr register driving all N*N PEs (~800 flip-flops) failed setup in the slow
    // corner. Clearing is not time-critical (the first data step comes >= 256 cycles after
    // the header), so each PE gets its own stage of a chain: fanout ~50 per stage, and the
    // stages have different inputs, so synthesis cannot merge them back into one register.
    reg [N*N-1:0] cl;

    always @(posedge clk or negedge rst_n) begin
        if (!rst_n) cl <= {N*N{1'b0}};
        else        cl <= {cl[N*N-2:0], clr};
    end

    // ---------------- PE grid ----------------
    // a_bus[(i*(N+1)+j)*8 +: 8]: a input of PE(i,j); column j = N is the unused right edge
    // b_bus[(i*N+j)*8 +: 8]    : b input of PE(i,j); row i = N is the unused bottom edge
    wire [8*N*(N+1)-1:0] a_bus;
    wire [8*N*(N+1)-1:0] b_bus;

    generate
        for (i = 0; i < N; i = i + 1) begin : g_edge
            assign a_bus[(i*(N+1))*8 +: 8] = a_sk[8*i +: 8];
            assign b_bus[i*8 +: 8]         = b_sk[8*i +: 8];
        end

        for (i = 0; i < N; i = i + 1) begin : g_row
            for (j = 0; j < N; j = j + 1) begin : g_col
                pe #(.ACC_W(ACC_W)) u_pe (
                    .clk  (clk),
                    .rst_n(rst_n),
                    .en   (step_en),
                    .clr  (cl[i*N+j]),
                    .mode (m[i*N+j]),
                    .a_in (a_bus[(i*(N+1)+j)*8 +: 8]),
                    .b_in (b_bus[(i*N+j)*8 +: 8]),
                    .a_out(a_bus[(i*(N+1)+j+1)*8 +: 8]),
                    .b_out(b_bus[((i+1)*N+j)*8 +: 8]),
                    .acc  (c_flat[(i*N+j)*ACC_W +: ACC_W]));
            end
        end
    endgenerate

    // right-column a_out / bottom-row b_out are unused (removed by synthesis)
    /* verilator lint_off UNUSEDSIGNAL */
    wire [8*N-1:0] a_right, b_bottom;
    /* verilator lint_on UNUSEDSIGNAL */
    generate
        for (i = 0; i < N; i = i + 1) begin : g_unused
            assign a_right[8*i +: 8]  = a_bus[(i*(N+1)+N)*8 +: 8];
            assign b_bottom[8*i +: 8] = b_bus[(N*N+i)*8 +: 8];
        end
    endgenerate

endmodule

`default_nettype wire

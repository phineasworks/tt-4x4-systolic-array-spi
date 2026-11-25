// frame_ctrl.v -- header decode, job FSM, result readout (N x N, K = N)
//
//   INT8: 2N*N data bytes, N steps.   INT4: N*N data bytes, N/2 steps (N must be even).
//   FLUSH: 2N-2+PIPE steps.   Readout: N*N results x 3 bytes, little-endian, sign-extended.
//   A job is dropped only if CS rises before all data bytes arrived (byte_cnt < n_bytes).

`default_nettype none

module frame_ctrl #(
    parameter N     = 4,
    parameter ACC_W = 18,          // must be <= 24 (results are sent as 3 bytes)
    parameter PIPE  = 1
) (
    input  wire                   clk,
    input  wire                   rst_n,
    // from spi_slave
    input  wire [7:0]             rx_byte,
    input  wire                   rx_valid,
    input  wire                   cs_active,
    input  wire                   frame_end,
    output reg  [7:0]             tx_byte,
    // to / from input_stager
    output reg  [7:0]             strm_byte,
    output reg                    strm_valid,
    output wire                   accept,
    output wire                   stg_clr,
    input  wire                   vec_valid,
    // to / from systolic_array
    output wire                   step_en,
    output reg                    arr_clr,
    output reg                    mode,          // 0 = INT8, 1 = INT4
    input  wire [N*N*ACC_W-1:0]   c_flat,
    // status pins
    output wire                   busy,
    output reg                    out_valid,
    output wire [1:0]             state_o
);

    // ---------------- sizes ----------------
    localparam integer NB8_I  = 2 * N * N;        // data bytes, INT8
    localparam integer NB4_I  = N * N;            // data bytes, INT4
    localparam integer NL8_I  = N - 1;            // last step index, INT8
    localparam integer NL4_I  = N / 2 - 1;        // last step index, INT4
    localparam integer NFL_I  = 2 * N - 2 + PIPE; // FLUSH steps
    localparam integer NRES_I = N * N * 3;        // result bytes

    localparam integer BW = $clog2(NB8_I + 1);
    localparam integer SW = (N > 2) ? $clog2(N) : 1;
    localparam integer FW = $clog2(NFL_I);
    localparam integer RW = $clog2(NRES_I + 1);

    localparam [BW-1:0] NB8   = NB8_I[BW-1:0];
    localparam [BW-1:0] NB4   = NB4_I[BW-1:0];
    localparam [SW-1:0] NL8   = NL8_I[SW-1:0];
    localparam [SW-1:0] NL4   = NL4_I[SW-1:0];
    localparam integer FL_I = NFL_I - 1;
    localparam [FW-1:0] FLAST = FL_I[FW-1:0];
    localparam [RW-1:0] NRES  = NRES_I[RW-1:0];

    localparam [1:0] S_IDLE  = 2'd0,
                     S_LOAD  = 2'd1,
                     S_FLUSH = 2'd2;

    localparam [7:0] H_WR_INT8 = 8'h00,
                     H_WR_INT4 = 8'h01,
                     H_RD      = 8'h80;

    reg [1:0]    state;
    reg          first;        // next received byte is a header
    reg          is_read;
    reg          ign;          // ignore the rest of this frame
    reg [BW-1:0] byte_cnt;     // data bytes forwarded in this job
    reg [SW-1:0] step_cnt;     // steps completed in this job
    reg [FW-1:0] flush_cnt;
    reg [RW-1:0] res_cnt;      // result bytes consumed in this read frame

    wire [BW-1:0] n_bytes = mode ? NB4 : NB8;
    wire [SW-1:0] n_last  = mode ? NL4 : NL8;

    wire in_load   = (state == S_LOAD);
    wire in_flush  = (state == S_FLUSH);
    wire last_step = in_load && vec_valid && (step_cnt == n_last);
    wire abort     = in_load && frame_end && (byte_cnt < n_bytes);

    assign step_en = (in_load && vec_valid) || in_flush;
    assign accept  = in_load;
    assign stg_clr = arr_clr || last_step || abort;
    assign busy    = in_load || in_flush;
    assign state_o = state;

    // ---------------- FSM ----------------
    always @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            state      <= S_IDLE;
            first      <= 1'b1;
            is_read    <= 1'b0;
            ign        <= 1'b0;
            byte_cnt   <= {BW{1'b0}};
            step_cnt   <= {SW{1'b0}};
            flush_cnt  <= {FW{1'b0}};
            res_cnt    <= {RW{1'b0}};
            mode       <= 1'b0;
            out_valid  <= 1'b0;
            arr_clr    <= 1'b0;
            strm_byte  <= 8'd0;
            strm_valid <= 1'b0;
        end else begin
            arr_clr    <= 1'b0;
            strm_valid <= 1'b0;

            // job progress
            case (state)
                S_LOAD: begin
                    if (abort) begin
                        state <= S_IDLE;                 // out_valid stays 0
                    end else if (vec_valid) begin
                        if (step_cnt == n_last) begin
                            state     <= S_FLUSH;
                            flush_cnt <= {FW{1'b0}};
                        end else begin
                            step_cnt <= step_cnt + 1'b1;
                        end
                    end
                end
                S_FLUSH: begin
                    if (flush_cnt == FLAST) begin
                        state     <= S_IDLE;
                        out_valid <= 1'b1;
                    end else begin
                        flush_cnt <= flush_cnt + 1'b1;
                    end
                end
                default: ;
            endcase

            // received bytes
            if (rx_valid) begin
                if (first) begin
                    first   <= 1'b0;
                    is_read <= (rx_byte == H_RD);
                    ign     <= 1'b0;
                    if (rx_byte == H_RD) begin
                        res_cnt <= {RW{1'b0}};
                    end else if (rx_byte == H_WR_INT8 || rx_byte == H_WR_INT4) begin
                        if (state == S_IDLE) begin
                            state     <= S_LOAD;
                            mode      <= rx_byte[0];
                            arr_clr   <= 1'b1;
                            byte_cnt  <= {BW{1'b0}};
                            step_cnt  <= {SW{1'b0}};
                            out_valid <= 1'b0;
                        end else begin
                            ign <= 1'b1;
                        end
                    end else begin
                        ign <= 1'b1;                     // invalid header
                    end
                end else if (!ign) begin
                    if (is_read) begin
                        if (res_cnt != NRES)
                            res_cnt <= res_cnt + 1'b1;
                    end else if (in_load && byte_cnt < n_bytes) begin
                        strm_byte  <= rx_byte;
                        strm_valid <= 1'b1;
                        byte_cnt   <= byte_cnt + 1'b1;
                    end
                end
            end

            if (!cs_active)
                first <= 1'b1;
        end
    end

    // ---------------- result readout ----------------
    wire [N*N*24-1:0] c_pad;
    genvar e;
    generate
        for (e = 0; e < N*N; e = e + 1) begin : g_pad
            wire [ACC_W-1:0] c = c_flat[e*ACC_W +: ACC_W];
            assign c_pad[e*24 +: 24] = {{(24-ACC_W){c[ACC_W-1]}}, c};
        end
    endgenerate

    always @(*) begin
        if (is_read && !ign && res_cnt < NRES)
            tx_byte = c_pad[8*res_cnt +: 8];
        else
            tx_byte = 8'd0;
    end

endmodule

`default_nettype wire

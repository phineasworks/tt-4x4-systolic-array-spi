// tt_um_sa4x4_int8int4.v -- TinyTapeout top, 4x4 systolic array
//
//   ui_in[0]   SCLK          uo_out[0]   MISO debug copy (always driven, not for the bus)
//   ui_in[1]   MOSI          uo_out[1]   busy
//   ui_in[2]   CS_n          uo_out[2]   out_valid
//                            uo_out[4:3] state (0 IDLE, 1 LOAD, 2 FLUSH)
//   uio[0]     MISO, driven only while CS_n is low (high-Z otherwise)

`default_nettype none

module tt_um_sa4x4_int8int4 (
    input  wire [7:0] ui_in,
    output wire [7:0] uo_out,
    input  wire [7:0] uio_in,
    output wire [7:0] uio_out,
    output wire [7:0] uio_oe,
    input  wire       ena,
    input  wire       clk,
    input  wire       rst_n
);

    localparam N     = 4;
    localparam ACC_W = 18;     // INT8 result range [-65024, 65536] needs 18 bits
    localparam PIPE  = 1;

    // ---------------- reset: asynchronous assert, synchronous release ----------------
    reg rst_m, rst_s;
    always @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            rst_m <= 1'b0;
            rst_s <= 1'b0;
        end else begin
            rst_m <= 1'b1;
            rst_s <= rst_m;
        end
    end
    wire rstn = rst_s;

    // ---------------- interconnect ----------------
    wire               miso, miso_oe;
    wire [7:0]         rx_byte, tx_byte;
    wire               rx_valid, cs_active, frame_end;
    wire [7:0]         strm_byte;
    wire               strm_valid, accept, stg_clr, vec_valid;
    wire [8*N-1:0]     a_vec, b_vec;
    wire               step_en, arr_clr, mode;
    wire [N*N*ACC_W-1:0] c_flat;
    wire               busy, out_valid;
    wire [1:0]         state;

    spi_slave #(.ID_BYTE(8'h5A)) u_spi (
        .clk(clk), .rst_n(rstn),
        .sclk(ui_in[0]), .mosi(ui_in[1]), .cs_n(ui_in[2]),
        .miso(miso), .miso_oe(miso_oe),
        .rx_byte(rx_byte), .rx_valid(rx_valid), .tx_byte(tx_byte),
        .cs_active(cs_active), .frame_end(frame_end));

    frame_ctrl #(.N(N), .ACC_W(ACC_W), .PIPE(PIPE)) u_ctrl (
        .clk(clk), .rst_n(rstn),
        .rx_byte(rx_byte), .rx_valid(rx_valid), .cs_active(cs_active), .frame_end(frame_end),
        .tx_byte(tx_byte),
        .strm_byte(strm_byte), .strm_valid(strm_valid), .accept(accept), .stg_clr(stg_clr),
        .vec_valid(vec_valid),
        .step_en(step_en), .arr_clr(arr_clr), .mode(mode), .c_flat(c_flat),
        .busy(busy), .out_valid(out_valid), .state_o(state));

    input_stager #(.N(N)) u_stg (
        .clk(clk), .rst_n(rstn),
        .strm_byte(strm_byte), .strm_valid(strm_valid), .accept(accept), .clr(stg_clr),
        .a_vec(a_vec), .b_vec(b_vec), .vec_valid(vec_valid));

    systolic_array #(.N(N), .ACC_W(ACC_W)) u_arr (
        .clk(clk), .rst_n(rstn),
        .step_en(step_en), .clr(arr_clr), .mode(mode),
        .a_vec(a_vec), .b_vec(b_vec), .c_flat(c_flat));

    // ---------------- pins ----------------
    assign uo_out  = {3'b000, state, out_valid, busy, miso};
    assign uio_out = {7'b0000000, miso};
    assign uio_oe  = {7'b0000000, miso_oe};

    wire _unused = &{1'b0, ena, ui_in[7:3], uio_in};

endmodule

`default_nettype wire

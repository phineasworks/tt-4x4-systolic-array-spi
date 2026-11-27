// spi_slave.v -- SPI Mode 0 slave, oversampled in the clk domain (PLAN.md 4.1)
//
// - SCLK / MOSI / CS_n pass through 2-FF synchronizers; one more FF gives edge history.
// - frame_end (CS_n 0 -> 1) is reported 2 cycles after the synchronized CS_n edge. SCLK and CS_n
//   are synchronized separately, so either can be seen one cycle early or late; without the delay
//   a frame ended right at the last SCLK edge could be checked before its last byte is counted
//   (a complete job dropped, or a header-only frame left in LOAD). The delay gives 2 cycles of margin.
// - Only the SCLK rising edge is used: MOSI is sampled, then the next MISO bit is shifted out.
// - At a byte boundary tx_shift is loaded from tx_byte one cycle after rx_valid (tx_ld),
//   so frame_ctrl has one cycle to update tx_byte from the byte just received.
// - While CS is not selected tx_shift holds ID_BYTE: the first byte of every frame returns the ID.
// - miso_oe is generated combinationally from the raw CS_n pin (no synchronizer) so MISO is
//   released immediately when CS rises.

`default_nettype none

module spi_slave #(
    parameter [7:0] ID_BYTE = 8'h5A
) (
    input  wire       clk,
    input  wire       rst_n,
    // pins (asynchronous)
    input  wire       sclk,
    input  wire       mosi,
    input  wire       cs_n,
    output wire       miso,
    output wire       miso_oe,
    // byte interface
    output reg  [7:0] rx_byte,
    output reg        rx_valid,
    input  wire [7:0] tx_byte,
    output wire       cs_active,
    output wire       frame_end
);

    // ---------------- synchronizers + edge history ----------------
    reg sclk_m, sclk_s, sclk_d;
    reg mosi_m, mosi_s;
    reg cs_m,   cs_s,   cs_d,   cs_d1, cs_d2;

    always @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            sclk_m <= 1'b0; sclk_s <= 1'b0; sclk_d <= 1'b0;
            mosi_m <= 1'b0; mosi_s <= 1'b0;
            cs_m   <= 1'b1; cs_s   <= 1'b1; cs_d   <= 1'b1;   // CS deselected at reset
            cs_d1  <= 1'b1; cs_d2  <= 1'b1;
        end else begin
            sclk_m <= sclk;   sclk_s <= sclk_m;   sclk_d <= sclk_s;
            mosi_m <= mosi;   mosi_s <= mosi_m;
            cs_m   <= cs_n;   cs_s   <= cs_m;     cs_d   <= cs_s;
            cs_d1  <= cs_d;   cs_d2  <= cs_d1;
        end
    end

    wire rise = sclk_s & ~sclk_d;

    assign cs_active = ~cs_s;
    assign frame_end =  cs_d1 & ~cs_d2;      // CS 0 -> 1, reported 2 cycles late (margin)

    // ---------------- shift registers ----------------
    reg [2:0] bit_cnt;
    reg [6:0] rx_shift;
    reg [7:0] tx_shift;
    reg       tx_ld;                         // rx_valid delayed by one cycle

    always @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            bit_cnt  <= 3'd0;
            rx_shift <= 7'd0;
            rx_byte  <= 8'd0;
            rx_valid <= 1'b0;
            tx_shift <= ID_BYTE;
            tx_ld    <= 1'b0;
        end else begin
            rx_valid <= 1'b0;
            tx_ld    <= rx_valid;

            if (cs_s) begin
                // not selected: drop any partial byte, preload the ID
                bit_cnt  <= 3'd0;
                tx_shift <= ID_BYTE;
            end else begin
                if (rise) begin
                    rx_shift <= {rx_shift[5:0], mosi_s};
                    bit_cnt  <= bit_cnt + 3'd1;
                    if (bit_cnt == 3'd7) begin
                        rx_byte  <= {rx_shift, mosi_s};
                        rx_valid <= 1'b1;
                    end else begin
                        tx_shift <= {tx_shift[6:0], 1'b0};
                    end
                end
                if (tx_ld)
                    tx_shift <= tx_byte;
            end
        end
    end

    assign miso    = tx_shift[7];
    assign miso_oe = ~cs_n;                  // raw pin, combinational

endmodule

`default_nettype wire

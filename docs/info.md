<!---

This file is used to generate your project datasheet. Please fill in the information below and delete any unused
sections.

You can also include images in this folder and reference them in the markdown. Each image must be less than
512 kb in size, and the combined size of all images must be less than 1 MB.
-->

## How it works

A 4x4 output-stationary systolic array that computes one fixed-size matrix product per job,
`C (4x4) = A (4x4) x B (4x4)`, in either INT8 or INT4 precision. The host talks to it over SPI.

- **Precision-scalable PE.** Each of the 16 processing elements has four 5x5 signed multipliers. In INT8 mode
  each 8-bit operand is split into a signed high nibble and an unsigned low nibble, and the four partial products
  form the full 8x8 product. In INT4 mode each byte carries two signed 4-bit values; one step computes
  `a1*b1 + a0*b0` and the two cross multipliers are gated off.
- **Job size.** INT8: 32 data bytes, 4 array steps. INT4: 16 data bytes, 2 array steps. After the last step the
  array is flushed for 7 more steps, then `OUT_VALID` goes high.
- **Accumulators** are 18-bit signed, enough for every INT8 input (range -65024 .. +65536); no overflow is possible.
- **Single clock domain.** SPI signals are oversampled by the 50 MHz system clock.

### SPI frame protocol (Mode 0, MSB first)

The first byte of every frame is a header. On MISO the chip always answers the header byte with its ID `0x5A`.

| Header | Meaning |
|---|---|
| `0x00` | write one job, INT8 |
| `0x01` | write one job, INT4 |
| `0x80` | read the result |
| other  | invalid: the whole frame is ignored and MISO returns 0 |

Each step sends one slice of the shared dimension k: column k of A and row k of B.

**Write, INT8** (1 + 32 bytes). Step t (t = 0..3) sends 8 bytes:

```
A[0][t] A[1][t] A[2][t] A[3][t]  B[t][0] B[t][1] B[t][2] B[t][3]
```

**Write, INT4** (1 + 16 bytes). Step s (s = 0, 1) sends 8 bytes, each `{high nibble, low nibble}`:

```
{A[0][2s+1],A[0][2s]} ... {A[3][2s+1],A[3][2s]}  {B[2s+1][0],B[2s][0]} ... {B[2s+1][3],B[2s][3]}
```

The job starts computing as soon as all data bytes have arrived; extra bytes are ignored. If CS_N goes high
before all data bytes have arrived, the job is dropped and `OUT_VALID` stays low.

**Read** (1 + 48 bytes). Results C00, C01, ..., C33 in row-major order, each sign-extended to 24 bits,
least significant byte first. Reading does not change any state; bytes past the 48th return 0.

## How to test

1. Reset the design, keep CS_N high.
2. Send a write frame (header `0x00` or `0x01` followed by the data bytes).
3. Wait until `OUT_VALID` (uo[2]) is high. This takes only a few clock cycles after the last data byte.
4. Send a read frame (`0x80` followed by 48 dummy bytes) and decode the 16 results.

SPI timing requirements (f_clk = 50 MHz):

- SCLK <= f_clk / 4 for write frames and <= f_clk / 8 for read frames (6.25 MHz at 50 MHz).
- Keep CS_N low for at least half an SCLK period after the last falling edge of SCLK.
- MISO is on uio[0] and is high-impedance while CS_N is high, so the SPI bus can be shared with other devices;
  a weak pull resistor on MISO is recommended. uo[0] is an always-driven copy of MISO for debugging only.

Status outputs: `BUSY` (uo[1]) is high while a job is being loaded or computed; `STATE1:STATE0` (uo[4:3]) is
0 = idle, 1 = loading, 2 = flushing.

## External hardware

Any SPI host, for example the RP2040 on the Tiny Tapeout demo board.

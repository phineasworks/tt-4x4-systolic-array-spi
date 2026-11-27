![](../../workflows/gds/badge.svg) ![](../../workflows/docs/badge.svg) ![](../../workflows/test/badge.svg)

# SPI Precision-Scalable INT8/INT4 4x4 Systolic Array

A [Tiny Tapeout](https://tinytapeout.com) project (sky130, 50 MHz). Extended from an earlier 2x2 design;
the RTL is parameterized by the array size `N` (top module sets `N = 4`).

A 4x4 output-stationary systolic array that computes one 4x4 matrix product per job, `C = A x B`, in INT8 or
INT4 precision. Each processing element is built from four 5x5 signed multipliers shared between the two modes.
The host loads a job and reads the 18-bit results back over SPI (Mode 0).

- **Usage, SPI protocol and pinout:** [docs/info.md](docs/info.md)
- **Design notes** (in Traditional Chinese: differences from the 2x2 design, the end-of-frame margin fix): [PLAN.md](PLAN.md)

## Repository layout

| Path | Contents |
|---|---|
| `src/` | Verilog RTL; top module `tt_um_sa4x4_int8int4` |
| `test/` | cocotb tests (`test.py`, run with `make` in `test/`) |
| `docs/info.md` | Datasheet text |
| `info.yaml` | Tiny Tapeout project configuration |

## Running the tests

Requires Icarus Verilog and cocotb 2.x (see `test/requirements.txt`).

```sh
cd test
make                  # RTL simulation
make GATES=yes        # gate-level simulation (needs gate_level_netlist.v and PDK_ROOT)
```

## License

Apache-2.0, see [LICENSE](LICENSE).

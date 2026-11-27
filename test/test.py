# SPDX-License-Identifier: Apache-2.0
# cocotb tests for tt_um_sa4x4_int8int4 (4x4 systolic array, K = 4)
#
# The SPI host drives real Mode 0 timing, asynchronous to the 50 MHz clk:
#   write frames: SCLK half period HP_WR (just slower than f_clk/4)
#   read  frames: SCLK half period HP_RD (just slower than f_clk/8)

import random

import cocotb
from cocotb.clock import Clock
from cocotb.triggers import ClockCycles, ReadOnly, RisingEdge, Timer

N = 4  # array size and K
CLK_PS = 20_000
HP_WR = 41_300  # ps
HP_RD = 81_700  # ps
ID_BYTE = 0x5A
NRES = N * N * 3  # result bytes


# ---------------------------------------------------------------- helpers
class Spi:
    """SPI Mode 0 host on ui_in[0]=SCLK, ui_in[1]=MOSI, ui_in[2]=CS_n; MISO on uio[0]."""

    def __init__(self, dut):
        self.dut = dut
        self.sclk, self.mosi, self.cs_n = 0, 0, 1
        self._drive()

    def _drive(self):
        self.dut.ui_in.value = (self.cs_n << 2) | (self.mosi << 1) | self.sclk

    def _miso(self):
        return int(self.dut.uio_out.value) & 1

    async def frame(self, tx, hp, tcsh=None):
        """tcsh: delay from the last SCLK falling edge to CS_n rising (default: half period).
        A negative tcsh raises CS_n before the last falling edge (|tcsh| < hp): outside the spec,
        it emulates CS_n being synchronized earlier than SCLK."""
        tcsh = hp if tcsh is None else tcsh
        nbits, n = 8 * len(tx), 0
        rx = []
        self.cs_n = 0
        self._drive()
        await Timer(hp, unit="ps")  # t_CSS
        for byte in tx:
            r = 0
            for k in range(7, -1, -1):
                self.mosi = (byte >> k) & 1
                self._drive()
                await Timer(hp, unit="ps")
                self.sclk = 1
                self._drive()
                r = (r << 1) | self._miso()  # Mode 0: sample on the rising edge
                n += 1
                if n == nbits and tcsh < 0:
                    await Timer(hp + tcsh, unit="ps")
                    self.cs_n = 1
                    self._drive()
                    await Timer(-tcsh, unit="ps")
                else:
                    await Timer(hp, unit="ps")
                self.sclk = 0
                self._drive()
            rx.append(r)
        if tcsh > 0:
            await Timer(tcsh, unit="ps")  # t_CSH
        self.cs_n = 1
        self._drive()
        await Timer(2 * hp, unit="ps")  # inter-frame gap
        return rx


def s(v, w):
    v &= (1 << w) - 1
    return v - (1 << w) if v >> (w - 1) else v


def ref_mm(A, B):
    return [[sum(A[i][k] * B[k][j] for k in range(N)) for j in range(N)] for i in range(N)]


def write_frame(A, B, int4):
    """INT8: step t sends A[0..N-1][t], B[t][0..N-1].
    INT4: step s sends {A[i][2s+1], A[i][2s]} for each i, {B[2s+1][j], B[2s][j]} for each j."""
    if not int4:
        tx = [0x00]
        for t in range(N):
            tx += [A[i][t] & 0xFF for i in range(N)]
            tx += [B[t][j] & 0xFF for j in range(N)]
    else:
        nib = lambda hi, lo: ((hi & 0xF) << 4) | (lo & 0xF)
        tx = [0x01]
        for st in range(N // 2):
            tx += [nib(A[i][2 * st + 1], A[i][2 * st]) for i in range(N)]
            tx += [nib(B[2 * st + 1][j], B[2 * st][j]) for j in range(N)]
    return tx


def rand_mat(int4):
    lo, hi = (-8, 7) if int4 else (-128, 127)
    return [[random.randint(lo, hi) for _ in range(N)] for _ in range(N)]


def full(v):
    return [[v] * N for _ in range(N)]


def status(dut):
    v = int(dut.uo_out.value)
    return {"busy": (v >> 1) & 1, "out_valid": (v >> 2) & 1, "state": (v >> 3) & 3}


async def miso_hiz_monitor(dut):
    """MISO (uio[0]) must be released whenever CS_n is high."""
    while True:
        await RisingEdge(dut.clk)
        await ReadOnly()  # inputs written in this time step have settled
        cs_n = (int(dut.ui_in.value) >> 2) & 1
        if cs_n:
            assert int(dut.uio_oe.value) & 1 == 0, "MISO driven while CS_n high"


async def setup(dut):
    random.seed(4444)
    cocotb.start_soon(Clock(dut.clk, CLK_PS, unit="ps").start())
    dut.ena.value = 1
    dut.uio_in.value = 0
    spi = Spi(dut)
    dut.rst_n.value = 0
    await ClockCycles(dut.clk, 5)
    dut.rst_n.value = 1
    await ClockCycles(dut.clk, 5)
    cocotb.start_soon(miso_hiz_monitor(dut))
    return spi


async def wait_out_valid(dut, max_cycles=200):
    for _ in range(max_cycles):
        if status(dut)["out_valid"]:
            return
        await RisingEdge(dut.clk)
    assert False, "out_valid never asserted"


async def read_results(spi, nbytes=NRES):
    rx = await spi.frame([0x80] + [0x00] * nbytes, HP_RD)
    assert rx[0] == ID_BYTE, f"ID byte {rx[0]:02x}"
    return rx


def decode(rx):
    out = []
    for e in range(N * N):
        b = rx[1 + 3 * e: 4 + 3 * e]
        out.append(s(b[0] | (b[1] << 8) | (b[2] << 16), 24))
    return [out[i * N:(i + 1) * N] for i in range(N)]


async def run_job(dut, spi, A, B, int4, tag=""):
    C = ref_mm(A, B)
    rx = await spi.frame(write_frame(A, B, int4), HP_WR)
    assert rx[0] == ID_BYTE, f"[{tag}] ID byte {rx[0]:02x}"
    await wait_out_valid(dut)
    got = decode(await read_results(spi))
    assert got == C, f"[{tag}] A={A} B={B} int4={int4}: got {got}, expected {C}"
    return C


# ---------------------------------------------------------------- tests
@cocotb.test()
async def test_read_after_reset(dut):
    """Runs first, so it sees the true power-up state: reading before any job returns all zeros (every
    register, accumulators included, has a reset) and no X reaches MISO. Then a first job is exact."""
    spi = await setup(dut)
    rx = await read_results(spi)  # int() on MISO would raise if it were X
    assert rx[1:] == [0] * NRES, f"results after reset: {rx[1:]}"
    await run_job(dut, spi, rand_mat(False), rand_mat(False), False, "first_job")


@cocotb.test()
async def test_examples(dut):
    """Fixed INT8 and INT4 examples, byte-exact on the wire."""
    spi = await setup(dut)

    A = [[1, 2, 3, 4], [5, 6, 7, 8], [9, 10, 11, 12], [13, 14, 15, 16]]
    B = [[1, 0, 0, 0], [0, 2, 0, 0], [0, 0, 3, 0], [0, 0, 0, 4]]  # scales column j by j+1
    C = await run_job(dut, spi, A, B, False, "ex_int8")
    assert C == [[A[i][j] * (j + 1) for j in range(N)] for i in range(N)]
    assert write_frame(A, B, False)[:9] == [0x00, 1, 5, 9, 13, 1, 0, 0, 0]
    rx = await read_results(spi)
    assert rx[1:7] == [0x01, 0, 0, 0x04, 0, 0]  # C00 = 1, C01 = 4

    A = [[1, -2, 3, -4], [-5, 6, -7, 7], [0, 1, 0, -1], [-8, -8, 7, 7]]
    B = [[2, -1, 0, 3], [1, 1, -8, 0], [-3, 4, 5, -6], [7, 0, -2, 1]]
    tx = write_frame(A, B, True)
    assert len(tx) == 1 + N * N
    assert tx[1] == 0xE1  # {A[0][1], A[0][0]} = {-2, 1}
    await run_job(dut, spi, A, B, True, "ex_int4")


@cocotb.test()
async def test_extremes(dut):
    """Range limits: INT8 result reaches +65536 and -65024 (needs 18 bits)."""
    spi = await setup(dut)
    await run_job(dut, spi, full(-128), full(-128), False, "int8_min")   # +65536
    await run_job(dut, spi, full(127), full(127), False, "int8_max")     # +64516
    await run_job(dut, spi, full(-128), full(127), False, "int8_neg")    # -65024
    await run_job(dut, spi, full(-8), full(-8), True, "int4_min")        # +256
    await run_job(dut, spi, full(7), full(-8), True, "int4_neg")         # -224


@cocotb.test()
async def test_random(dut):
    """Random INT8 / INT4 jobs, mode interleaved, against the reference model."""
    spi = await setup(dut)
    for i in range(60):
        int4 = random.random() < 0.5
        await run_job(dut, spi, rand_mat(int4), rand_mat(int4), int4, f"rand{i}")


@cocotb.test()
async def test_abort(dut):
    """Too few data bytes -> job dropped, out_valid stays 0; next job works."""
    spi = await setup(dut)
    A, B = rand_mat(False), rand_mat(False)
    await spi.frame(write_frame(A, B, False)[:13], HP_WR)  # header + 12 of 32 data bytes
    await ClockCycles(dut.clk, 10)
    st = status(dut)
    assert st == {"busy": 0, "out_valid": 0, "state": 0}, f"after abort: {st}"

    await spi.frame([0x01], HP_WR)  # header only
    await ClockCycles(dut.clk, 10)
    st = status(dut)
    assert st == {"busy": 0, "out_valid": 0, "state": 0}, f"after header-only: {st}"

    await run_job(dut, spi, rand_mat(False), rand_mat(False), False, "after_abort")


@cocotb.test()
async def test_invalid_header(dut):
    """Invalid headers (incl. 0x81) are ignored; MISO returns 0; result unchanged."""
    spi = await setup(dut)
    C = await run_job(dut, spi, rand_mat(False), rand_mat(False), False, "before_invalid")

    for hdr in (0x42, 0x81, 0x02, 0xFF):
        rx = await spi.frame([hdr] + [0xFF] * 8, HP_RD)
        assert rx[0] == ID_BYTE
        assert rx[1:] == [0] * 8, f"header {hdr:02x}: MISO {rx[1:]}"
        await ClockCycles(dut.clk, 10)
        st = status(dut)
        assert st == {"busy": 0, "out_valid": 1, "state": 0}, f"header {hdr:02x}: {st}"

    assert decode(await read_results(spi)) == C


@cocotb.test()
async def test_extra_bytes_and_overread(dut):
    """Extra data bytes are ignored; read past the last result byte returns 0; reads repeat."""
    spi = await setup(dut)
    A, B = rand_mat(True), rand_mat(True)
    C = ref_mm(A, B)
    await spi.frame(write_frame(A, B, True) + [0x77] * 6, HP_WR)
    await wait_out_valid(dut)
    rx = await read_results(spi, nbytes=NRES + 4)
    assert decode(rx) == C
    assert rx[1 + NRES:] == [0, 0, 0, 0]
    assert decode(await read_results(spi)) == C


@cocotb.test()
async def test_fast_cs_release(dut):
    """CS_n raised 0..2 ns after the last SCLK falling edge, over many SCLK/clk phases:
    a complete job must still finish, and a job missing one byte must still be dropped."""
    spi = await setup(dut)
    for i in range(20):
        await Timer(random.randrange(100, CLK_PS, 100), unit="ps")  # random phase vs. clk
        tcsh = random.choice([0, 500, 1000, 2000])
        int4 = bool(i & 1)
        A, B = rand_mat(int4), rand_mat(int4)
        C = ref_mm(A, B)
        await spi.frame(write_frame(A, B, int4), HP_WR, tcsh=tcsh)
        await wait_out_valid(dut)
        assert decode(await read_results(spi)) == C, f"complete job #{i} (tcsh={tcsh} ps)"

        await Timer(random.randrange(100, CLK_PS, 100), unit="ps")
        await spi.frame(write_frame(A, B, int4)[:-1], HP_WR, tcsh=tcsh)  # one byte short
        await ClockCycles(dut.clk, 10)
        st = status(dut)
        assert st == {"busy": 0, "out_valid": 0, "state": 0}, f"short job #{i}: {st}"


@cocotb.test()
async def test_cs_release_margin(dut):
    """Margin of the end-of-frame decision (frame_end is reported 2 cycles after the CS_n edge).
    - t_CSH = 0 at the write speed limit, many SCLK/clk phases: complete jobs finish; jobs one byte
      short and header-only frames are dropped and do not stay in LOAD.
    - CS_n raised one Tclk BEFORE the last SCLK falling edge (outside the spec; emulates CS_n being
      synchronized one cycle earlier than SCLK): complete jobs must still finish. Without the 2-cycle
      delay this case drops the job."""
    spi = await setup(dut)
    for i in range(24):
        int4 = bool(i & 1)
        A, B = rand_mat(int4), rand_mat(int4)
        C = ref_mm(A, B)
        tx = write_frame(A, B, int4)
        await Timer(random.randrange(100, CLK_PS, 100), unit="ps")
        await spi.frame(tx, HP_WR, tcsh=0)
        await wait_out_valid(dut)
        assert decode(await read_results(spi)) == C, f"boundary #{i}"
        for cut, what in ((len(tx) - 1, "one byte short"), (1, "header only")):
            await Timer(random.randrange(100, CLK_PS, 100), unit="ps")
            await spi.frame(tx[:cut], HP_WR, tcsh=0)
            await ClockCycles(dut.clk, 16)
            st = status(dut)
            assert st == {"busy": 0, "out_valid": 0, "state": 0}, f"#{i} {what}: {st}"
    for i in range(24):
        int4 = bool(i & 1)
        A, B = rand_mat(int4), rand_mat(int4)
        await Timer(random.randrange(100, CLK_PS, 100), unit="ps")
        await spi.frame(write_frame(A, B, int4), HP_WR, tcsh=-CLK_PS)
        await wait_out_valid(dut)
        assert decode(await read_results(spi)) == ref_mm(A, B), f"early CS #{i}"

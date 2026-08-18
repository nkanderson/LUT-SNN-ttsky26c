# SPDX-FileCopyrightText: © 2026 Niklas Anderson
# SPDX-License-Identifier: Apache-2.0

"""Tests for the runtime-configurable LUT spiking classifier tile.

The input space is only 2**9 = 512 grids, so the equivalence tests do not
sample, they enumerate. That makes them a proof rather than a statistical
argument, and accuracy equality follows: a design mapping all 512 grids
identically to the reference must score identically on any test set drawn from
them.

Everything is driven through top-level ports only, never dut.user_project.*,
because internal names are flattened away in the gate-level netlist and these
same tests run again under GATES=yes.
"""

import json
from pathlib import Path

import cocotb
from cocotb.clock import Clock
from cocotb.triggers import ClockCycles, FallingEdge, RisingEdge

import lut_model as model

# uio_in bit assignments, mirroring the pin map in tt_um_nkanderson_lut_snn.sv
GRID8 = 1 << 0
IN_VALID = 1 << 1
CFG_WE = 1 << 2

# uo_out bit assignments during a run (cfg_we low)
CLASS_BIT = 1 << 0
OUT_VALID_BIT = 1 << 1

LATENCY = 2  # cycles from in_valid to out_valid
N_GRIDS = 512

# Bit 8 is the top-left cell, so cell i is bit (8 - i).
PATTERNS = [
    (0x1C0, 1, "111000000 horizontal"),
    (0x038, 1, "000111000 horizontal"),
    (0x007, 1, "000000111 horizontal"),
    (0x124, 0, "100100100 vertical"),
    (0x092, 0, "010010010 vertical"),
    (0x049, 0, "001001001 vertical"),
]
CLASS_NAMES = {0: "vertical", 1: "horizontal"}


def load_golden():
    path = Path(__file__).resolve().parent / "golden_vectors" / "lut.json"
    return json.loads(path.read_text())


async def setup(dut):
    """Start the clock and reset the DUT.

    The clock is started per test rather than once per simulation because cocotb
    cancels any task a test spawned when that test finishes - a single shared
    clock stops the moment the first test returns, and every later test then
    waits forever on an edge that never comes.

    Reset restores CFG_RESET, so every test begins from the trained default
    regardless of what an earlier test loaded. That keeps the tests independent
    of the order cocotb happens to run them in.
    """
    cocotb.start_soon(Clock(dut.clk, 10, unit="ns").start())

    dut.ena.value = 1
    dut.ui_in.value = 0
    dut.uio_in.value = 0
    dut.rst_n.value = 0
    await ClockCycles(dut.clk, 3)
    dut.rst_n.value = 1
    await ClockCycles(dut.clk, 2)


async def cfg_write(dut, data: bytes) -> bytes:
    """Shift 40 bytes in, returning the 40 bytes displaced out.

    The byte leaving the top of the chain is echoed on uo_out in the same cycle
    it is displaced, so one pass both loads the new weights and reads back the
    old ones. Writing the returned bytes back restores the previous contents.

    Sampling happens on the falling edge: mid-cycle, after the combinational
    outputs have settled and before the rising edge that does the shift.
    """
    assert len(data) == model.CFG_BYTES, f"expected {model.CFG_BYTES} bytes, got {len(data)}"

    displaced = bytearray()
    for byte in data:
        dut.ui_in.value = byte
        dut.uio_in.value = CFG_WE
        await FallingEdge(dut.clk)
        displaced.append(int(dut.uo_out.value))
        await RisingEdge(dut.clk)

    dut.ui_in.value = 0
    dut.uio_in.value = 0
    return bytes(displaced)


async def classify(dut, grid: int) -> int:
    """Drive one grid and return the class, waiting out the fixed latency."""
    dut.ui_in.value = grid & 0xFF
    dut.uio_in.value = IN_VALID | (GRID8 if (grid >> 8) & 1 else 0)
    await RisingEdge(dut.clk)
    dut.uio_in.value = 0

    for _ in range(LATENCY + 4):
        await FallingEdge(dut.clk)
        uo = int(dut.uo_out.value)
        if uo & OUT_VALID_BIT:
            return uo & CLASS_BIT
        await RisingEdge(dut.clk)
    raise TimeoutError(f"no out_valid for grid {grid:#05x}")


async def check_all_grids(dut, anchor_a, anchor_b, tables, label):
    """Every one of the 512 grids against the Python model."""
    mismatches = []
    for grid in range(N_GRIDS):
        want = model.classify(grid, anchor_a, anchor_b, tables)
        got = await classify(dut, grid)
        if got != want:
            mismatches.append((grid, want, got))

    if mismatches:
        detail = ", ".join(f"grid {g:#05x}: expected {e} got {a}" for g, e, a in mismatches[:8])
        raise AssertionError(
            f"{label}: {len(mismatches)} of {N_GRIDS} grids disagree. First few: {detail}"
        )
    dut._log.info(f"{label}: all {N_GRIDS} grids match")


@cocotb.test()
async def test_model_matches_golden(dut):
    """The Python model agrees with a golden vector.

    Run first, because every later test uses the model to predict expected
    output. If this fails, nothing downstream means anything.
    """
    anchor_a, anchor_b, tables = model.load_reference_weights()
    golden = load_golden()

    cfg = golden["config"]
    dut._log.info(
        f"config: n_t={cfg['n_tables']} n_c={cfg['n_anchors']} "
        f"data_width={cfg['data_width']} "
        f"({cfg['n_tables'] * (1 << cfg['n_anchors']) * cfg['out_dim']} stored numbers)"
    )

    vectors = golden["vectors"]
    assert len(vectors) == N_GRIDS, f"expected {N_GRIDS} vectors, got {len(vectors)}"

    wrong = [
        v for v in vectors
        if model.classify(v["grid"], anchor_a, anchor_b, tables) != v["expected_class"]
    ]
    assert not wrong, f"model disagrees with the golden vectors on {len(wrong)} grids"
    dut._log.info(f"Python model matches the golden model on all {N_GRIDS} grids")


@cocotb.test()
async def test_default_weights_clean_six(dut):
    """The six noise-free patterns, straight out of reset with no configuration.

    This is the out-of-the-box behavior a client gets on power-up, and it fails
    legibly when something structural is wrong.
    """
    await setup(dut)

    wrong = []
    for bits, expected, name in PATTERNS:
        got = await classify(dut, bits)
        dut._log.info(
            f"{name}: got {CLASS_NAMES[got]}, want {CLASS_NAMES[expected]}"
            f"{'' if got == expected else '   <-- WRONG'}"
        )
        if got != expected:
            wrong.append(name)

    assert not wrong, f"misclassified: {wrong}"


@cocotb.test()
async def test_exhaustive_default(dut):
    """All 512 grids against the golden vectors, using the power-on default."""
    await setup(dut)
    golden = {v["grid"]: v["expected_class"] for v in load_golden()["vectors"]}

    mismatches = []
    for grid in range(N_GRIDS):
        got = await classify(dut, grid)
        if got != golden[grid]:
            mismatches.append((grid, golden[grid], got))

    if mismatches:
        detail = ", ".join(f"grid {g:#05x}: expected {e} got {a}" for g, e, a in mismatches[:8])
        raise AssertionError(
            f"{len(mismatches)} of {N_GRIDS} grids disagree with the golden model. "
            f"First few: {detail}"
        )
    dut._log.info(f"all {N_GRIDS} grids match the golden model exactly")


@cocotb.test()
async def test_config_readback(dut):
    """The power-on weights read back byte-for-byte as the checked-in .mem files.

    This is what stops CFG_RESET in the RTL and test/weights/ drifting apart:
    edit either one without the other and this fails immediately.
    """
    await setup(dut)
    anchor_a, anchor_b, tables = model.load_reference_weights()
    expected = model.pack_config(anchor_a, anchor_b, tables)

    displaced = await cfg_write(dut, expected)

    assert displaced == expected, (
        f"readback mismatch\n  got      {displaced.hex()}\n  expected {expected.hex()}"
    )
    dut._log.info(f"reset weights read back correctly ({len(expected)} bytes)")


@cocotb.test()
async def test_exhaustive_after_reload(dut):
    """Writing the default weights back in gives bit-identical behavior.

    Proves the config path reaches the layer exactly the way the reset constant
    does - a wiring or bit-order error in the shift chain shows up here even
    though test_exhaustive_default passes.
    """
    await setup(dut)
    anchor_a, anchor_b, tables = model.load_reference_weights()

    await cfg_write(dut, model.pack_config(anchor_a, anchor_b, tables))
    await check_all_grids(dut, anchor_a, anchor_b, tables, "reloaded default weights")


@cocotb.test()
async def test_reconfigure(dut):
    """Load a genuinely different network and check all 512 grids against it.

    This is the test for the feature the tile exists to provide. Exchanging the
    two output columns of every table row is a valid second weight set that
    needs no retraining, and it exercises all 320 config bits: the tables move
    and the anchors are rewritten to the same values through the same path.

    Expected output comes from the model rather than from "every decision must
    invert", because a grid where y[0] == y[1] stays on class 0 either way.
    """
    await setup(dut)
    anchor_a, anchor_b, tables = model.load_reference_weights()
    swapped = model.swap_output_columns(tables)

    displaced = await cfg_write(dut, model.pack_config(anchor_a, anchor_b, swapped))
    assert displaced == model.pack_config(anchor_a, anchor_b, tables), (
        "the bytes displaced during reconfiguration were not the previous weights"
    )

    await check_all_grids(dut, anchor_a, anchor_b, swapped, "swapped-column network")

    # And back again, to show reconfiguration is not one-way.
    await cfg_write(dut, model.pack_config(anchor_a, anchor_b, tables))
    await check_all_grids(dut, anchor_a, anchor_b, tables, "restored default weights")


@cocotb.test()
async def test_pipeline(dut):
    """Reset behavior, the stated latency, and gapless back-to-back inputs."""
    await setup(dut)
    anchor_a, anchor_b, tables = model.load_reference_weights()

    await FallingEdge(dut.clk)
    assert not (int(dut.uo_out.value) & OUT_VALID_BIT), "out_valid must be low after reset"

    # Latency: out_valid should land exactly LATENCY cycles after in_valid.
    dut.ui_in.value = PATTERNS[0][0] & 0xFF
    dut.uio_in.value = IN_VALID | GRID8
    await RisingEdge(dut.clk)
    dut.ui_in.value = 0
    dut.uio_in.value = 0

    for cycle in range(1, LATENCY + 3):
        await FallingEdge(dut.clk)
        if int(dut.uo_out.value) & OUT_VALID_BIT:
            assert cycle == LATENCY, f"out_valid after {cycle} cycles, expected {LATENCY}"
            break
        await RisingEdge(dut.clk)
    else:
        raise AssertionError("out_valid never asserted")

    await ClockCycles(dut.clk, 3)
    await FallingEdge(dut.clk)
    assert not (int(dut.uo_out.value) & OUT_VALID_BIT), "out_valid must be a pulse, not a level"

    # Streaming: drive every pattern on consecutive cycles and collect results.
    await RisingEdge(dut.clk)
    grids = [p[0] for p in PATTERNS]
    got = []
    for i in range(len(grids) + LATENCY + 1):
        if i < len(grids):
            dut.ui_in.value = grids[i] & 0xFF
            dut.uio_in.value = IN_VALID | (GRID8 if (grids[i] >> 8) & 1 else 0)
        else:
            dut.ui_in.value = 0
            dut.uio_in.value = 0
        await FallingEdge(dut.clk)
        uo = int(dut.uo_out.value)
        if uo & OUT_VALID_BIT:
            got.append(uo & CLASS_BIT)
        await RisingEdge(dut.clk)

    expected = [model.classify(g, anchor_a, anchor_b, tables) for g in grids]
    assert got == expected, f"streamed {got}, expected {expected}"
    dut._log.info(f"streamed {len(grids)} back-to-back inputs correctly")

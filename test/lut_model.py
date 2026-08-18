"""Reference model for the LUT spiking network, plus the config byte packer.

This implements a simple, efficient integer forward pass. It supports using
arbitrary weight sets, because the vendored golden vectors only cover separately
trained weights and this tile allows a client to load different ones.
test_reconfigure needs to know the right answer for an arbitrary weight set, so
it needs a model rather than a table.

test_model_matches_golden checks the model against golden_vectors/lut.json
across all 512 grids before any other test relies on it.

Design decisions include:
  - cell i is grid bit (8 - i), so bit 8 is the top-left cell
  - class 0 = vertical, 1 = horizontal
  - earliest spike wins; a tie goes to the lower-numbered class (vertical)
"""

from pathlib import Path

N_IN = 9
N_OUT = 2
N_TABLES = 4
N_ANCHORS = 2
N_ROWS = 1 << N_ANCHORS
DATA_WIDTH = 8

N_ANC = N_TABLES * N_ANCHORS          # 8 anchor pairs
N_ENT = N_TABLES * N_ROWS * N_OUT     # 32 stored entries
CFG_BYTES = 40                        # (2*8*4 + 32*8) bits / 8

WEIGHTS_DIR = Path(__file__).resolve().parent / "weights"


def load_mem(path):
    """One hex value per line."""
    return [int(line, 16) for line in Path(path).read_text().split()]


def load_reference_weights():
    """The trained 4x2 network, as (anchor_a, anchor_b, tables)."""
    a = load_mem(WEIGHTS_DIR / "lut_anchor_a.mem")
    b = load_mem(WEIGHTS_DIR / "lut_anchor_b.mem")
    t = load_mem(WEIGHTS_DIR / "lut_tables.mem")
    assert len(a) == len(b) == N_ANC, f"expected {N_ANC} anchors, got {len(a)}/{len(b)}"
    assert len(t) == N_ENT, f"expected {N_ENT} table entries, got {len(t)}"
    return a, b, t


def signed8(v):
    return v - 256 if v & 0x80 else v


def pack_config(anchor_a, anchor_b, tables):
    """The 40-byte stream the tile expects, MSB-first into the shift chain.

    Anchors pack two 4-bit indices per byte with the earlier entry in the high
    nibble, which makes the stream identical to the .mem files concatenated in
    line order. Tables are one byte each, already two's complement.
    """
    assert len(anchor_a) == len(anchor_b) == N_ANC
    assert len(tables) == N_ENT

    out = bytearray()
    for nibbles in (anchor_a, anchor_b):
        for i in range(0, N_ANC, 2):
            out.append(((nibbles[i] & 0xF) << 4) | (nibbles[i + 1] & 0xF))
    out.extend(v & 0xFF for v in tables)

    assert len(out) == CFG_BYTES, f"packed {len(out)} bytes, expected {CFG_BYTES}"
    return bytes(out)


def classify(grid, anchor_a, anchor_b, tables):
    """Predict the class for one 9-bit grid under the given weights."""
    # A lit cell fires early. Only the ordering matters, so -1 / +1 suffice.
    x = [-1 if (grid >> (N_IN - 1 - i)) & 1 else 1 for i in range(N_IN)]

    y = [0] * N_OUT
    for i in range(N_TABLES):
        idx = 0
        for r in range(N_ANCHORS):
            a = anchor_a[i * N_ANCHORS + r]
            b = anchor_b[i * N_ANCHORS + r]
            if x[a] > x[b]:
                idx |= 1 << r
        for k in range(N_OUT):
            y[k] += signed8(tables[(i * N_ROWS + idx) * N_OUT + k])

    # argmin with a strict improvement, so ties land on the lowest index.
    best = 0
    for k in range(1, N_OUT):
        if y[k] < y[best]:
            best = k
    return best


def swap_output_columns(tables):
    """A second valid weight set, without needing to retrain.

    Exchanging the two output columns of every row exchanges y[0] and y[1], so
    every decision inverts except where the two were already equal. Those ties
    are exactly why test_reconfigure predicts through classify() instead of just
    asserting the bits flipped.
    """
    out = list(tables)
    for row in range(N_TABLES * N_ROWS):
        out[row * N_OUT], out[row * N_OUT + 1] = tables[row * N_OUT + 1], tables[row * N_OUT]
    return out

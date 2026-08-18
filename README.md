![](../../workflows/gds/badge.svg) ![](../../workflows/docs/badge.svg) ![](../../workflows/test/badge.svg) ![](../../workflows/fpga/badge.svg)

# LUT Spiking Network Classifier

A Tiny Tapeout tile implementing a look-up-table (LUT) spiking network that classifies line
orientation in a 3x3 binary grid, with weights a client can rewrite at runtime.

- [Read the documentation for project](docs/info.md)

| | |
| --- | --- |
| task | 3x3 grid -> vertical / horizontal |
| network | 4 tables x 2 anchor pairs, 8-bit entries |
| weights | 320 bits, runtime-writable in 40 clocks |
| latency | 2 cycles, gapless streaming |
| multipliers | zero |
| accuracy | 100% on the clean six, 80.99% at flip=0.1 |
| tile | 1x2 |

## Testing

```sh
cd test && make          # cocotb + Icarus, 7 tests, enumerates all 512 grids
```

Reference weights and golden vectors are vendored under `test/weights/` and
`test/golden_vectors/` so the suite is self-contained. `test/lut_model.py` is a Python
reference model, checked against the golden vectors before anything relies on it, which is
what makes it possible to predict the correct output for *client-supplied* weights.

## Resources

- [FAQ](https://tinytapeout.com/faq/)
- [Digital design lessons](https://tinytapeout.com/digital_design/)
- [Learn how semiconductors work](https://tinytapeout.com/siliwiz/)
- [Join the community](https://tinytapeout.com/discord)
- [Build your design locally](https://www.tinytapeout.com/guides/local-hardening/)


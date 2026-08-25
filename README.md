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

**Note**: Tests may be run locally using Docker (see [Running locally](#running-locally) section below) or in CI with Github Actions. Running the following command directly is unlikely to work on a host machine.

```sh
cd test && make          # cocotb + Icarus, 7 tests, enumerates all 512 grids
```

Reference weights and golden vectors are vendored under `test/weights/` and
`test/golden_vectors/` so the suite is self-contained. `test/lut_model.py` is a Python reference model, checked against the golden vectors before anything relies on it, which is what makes it possible to predict the correct output for *client-supplied* weights.

## Running locally

Run everything inside the image built from `.devcontainer/Dockerfile`. It is ubuntu-24.04 with apt `iverilog` and cocotb pinned by `test/requirements.txt`, which is what `.github/workflows/test.yaml` uses, so local results and CI results mean the same thing. Running `make` straight on a host system is not supported and usually fails, because whichever `iverilog`, `cocotb`, and `python` happen to be on the PATH will disagree with the workflow's.

### docker compose

Start the container once, then open a shell in it whenever needed:

```sh
docker compose up -d            # start it; builds the image on first run (several minutes)
docker compose exec dev bash    # drop into a shell at /work, the repo root
```

Run `exec` as many times as needed against the same container, and from more than
one terminal. Inside the shell:

```sh
cd test && make                 # run the suite
cd test && make -B              # force a rebuild first
cd test && make clean           # remove results.xml
```

When finished:

```sh
docker compose down             # stop and remove the container
```

Nothing is lost on `down`. The repo is bind-mounted rather than copied, so everything the container wrote is already in the working tree.

To run one command without leaving a container behind:

```sh
docker compose run --rm dev make -C test
```

**Note**: `exec` attaches to the container started by `up`, while `run` creates a *new* one each time (and `--rm` deletes it on exit). Use `up` plus `exec` to drop into a shell and run commands directly.

### Waveforms

`docker-compose.yml` bind-mounts the repo at `/work`, so anything the container writes
appears in your working tree immediately. There is no volume to manage and nothing to copy out. After a run, view the dump with tools on the host:

```sh
gtkwave test/tb.fst test/tb.gtkw
surfer  test/tb.fst
```

### Hardening

Hardening is the RTL-to-GDSII flow: synthesis, floorplanning to the `tiles` area, placement, clock tree, routing, and signoff (STA, DRC, LVS), producing the GDS, the gate-level netlist, and the utilization and timing reports.

**This does not currently work in the compose container**. The image ships LibreLane 2.4.2, but LibreLane only orchestrates the EDA tools, it does not contain them. In this image there is no `openroad`, `magic`, `klayout`, `yosys` or `netgen`, no `nix`, and no `docker` for LibreLane to fetch a tool container with. `tt_tool.py --no-docker` does not help either, since that flag only avoids Docker when native tools are already on PATH.

**The CI workflow already hardens on every push.** `.github/workflows/gds.yaml` runs the GDS build and then `precheck`, `gl_test`, and the 3D `viewer`. As such, this work is deferred.

Three ways to get it running locally, none of them wired up here yet:

- **VS Code dev container.** Already configured for this: `devcontainer.json` enables the `docker-in-docker` feature precisely so LibreLane can start its tool container from inside. Reopen in Container, then run the commands below. The PDK downloads again inside the container, so a host copy is not reused.
- **Host install.** Install LibreLane and a PDK on the host and run it there. Docker Desktop or a Nix install can supply the tools. This is the option that can reuse a PDK already downloaded to `~/.volare`.
- **Extend the existing compose file.** Either add docker-in-docker, or bind-mount the host Docker socket. The socket route is the fiddlier of the two: LibreLane would then start *sibling* containers that see host paths, so the bind mount would have to live at the same path inside and out.

Once a working environment exists, the flow itself is:

```sh
/ttsetup/copy_tt_support_tools.sh     # creates ./tt, only needed once
./tt/tt_tool.py --create-user-config
./tt/tt_tool.py --harden
```

Output lands in `runs/`, which is gitignored and excluded from the Docker build context by `.dockerignore`.

See [Hardening Tiny Tapeout Projects Locally ](https://www.tinytapeout.com/guides/local-hardening/) for what the flow does and how to read its output.

### Gate-level simulation

Re-runs the existing tests against the synthesized netlist instead of the RTL:

```sh
cp runs/wokwi/results/final/verilog/gl/tt_um_nkanderson_lut_snn.v test/gate_level_netlist.v
cd test && make -B GATES=yes
```

The tests only touch top-level ports, never `dut.user_project.<internal>`, because internal names do not survive synthesis - which is what lets the same file cover both.

**This does not currently work in the compose container either**, though it is much closer than hardening. Icarus and cocotb are both present, so the simulator side is ready. Two things are missing:

- **A netlist.** `test/gate_level_netlist.v` only exists after a hardening run. It can also be downloaded from the `gds` workflow's artifacts rather than produced locally.
- **A PDK.** `GATES=yes` pulls the cell models from `$PDK_ROOT/sky130A/libs.ref/sky130_fd_sc_hd/verilog/`. The image sets `PDK_ROOT=/home/vscode/ttsetup/pdk` but never populates it, and nothing in the container fetches it.

As with hardening, CI already covers this: the `gl_test` job runs these tests against the netlist on every push.

## Resources

- [FAQ](https://tinytapeout.com/faq/)
- [Digital design lessons](https://tinytapeout.com/digital_design/)
- [Learn how semiconductors work](https://tinytapeout.com/siliwiz/)
- [Join the community](https://tinytapeout.com/discord)
- [Build your design locally](https://www.tinytapeout.com/guides/local-hardening/)


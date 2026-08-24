// Network shape and every width derived from it.
//
// This is the one place the configuration is written down. lut_layer, lut_net
// and the tile wrapper all read these values rather than recomputing them, so
// there is no way for two of them to disagree about how wide a port is.
//
// To resize the network - more tables, wider entries - edit the five constants
// in the first block and everything downstream follows. The weights in
// test/weights/ and the CFG_RESET literal in the wrapper must be regenerated to
// match; test_config_readback fails if they are not.
//
// Everything here is referenced with explicit lut_pkg:: scoping rather than
// `import lut_pkg::*`. That is not a style preference: Yosys rejects an import
// clause both in a module header and in a module body, so an import would build
// under Icarus and Verilator and then fail the GDS run. Modules alias the names
// they use into body localparams to keep the logic readable.

`default_nettype none

package lut_pkg;

    // The network. n_t = 4 tables, n_c = 2 anchor pairs each.
    localparam int N_IN       = 9;   // 3x3 grid, one latency per cell
    localparam int N_OUT      = 2;   // vertical, horizontal
    localparam int N_TABLES   = 4;   // n_t
    localparam int N_ANCHORS  = 2;   // n_c, so 2**N_ANCHORS rows per table
    localparam int DATA_WIDTH = 8;   // bits per stored entry

    // Derived shape.
    localparam int N_ROWS    = 1 << N_ANCHORS;
    localparam int IDX_W     = (N_IN  > 1) ? $clog2(N_IN)  : 1;
    localparam int CLASS_W   = (N_OUT > 1) ? $clog2(N_OUT) : 1;
    // Summing N_TABLES entries needs $clog2(N_TABLES) extra bits to be
    // guaranteed overflow-free.
    localparam int ACC_WIDTH = DATA_WIDTH + $clog2(N_TABLES);

    // Flattened port widths. Ports are packed vectors rather than unpacked
    // arrays because Yosys rejects unpacked array ports outright, so each of
    // these is a whole vector's worth of bits, not one element's.
    //
    // The two latency vectors are the x and y of the layer equations: x is when
    // each input neuron fires, y is when each output class fires. They differ
    // in per-element width because y accumulates N_TABLES entries and needs the
    // extra headroom.
    localparam int IN_LATENCY_W  = N_IN  * DATA_WIDTH;   // x: N_IN  x DATA_WIDTH
    localparam int OUT_LATENCY_W = N_OUT * ACC_WIDTH;    // y: N_OUT x ACC_WIDTH
    localparam int ANC_W         = N_TABLES * N_ANCHORS * IDX_W;
    localparam int TBL_W         = N_TABLES * N_ROWS * N_OUT * DATA_WIDTH;

    // The weight store: anchor_a, then anchor_b, then the tables. Always a
    // whole number of bytes, since ANC_W and TBL_W are both multiples of 8 for
    // any shape, which is what lets the wrapper load it a byte at a time.
    localparam int CFG_BITS = 2*ANC_W + TBL_W;

endpackage

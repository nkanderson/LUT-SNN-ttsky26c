/*
 * Copyright (c) 2026 Niklas Anderson
 * SPDX-License-Identifier: Apache-2.0
 *
 * Tiny Tapeout wrapper for the LUT spiking network: a 3x3 line-orientation
 * classifier whose weights a client can rewrite at runtime.
 *
 * The network itself is in lut_net.sv / lut_layer.sv. What this file adds is
 * the 320-bit configuration register that feeds it, plus the pin mapping.
 *
 * Why a shift chain rather than addressed writes: the whole weight set is only
 * 40 bytes, so random access buys nothing a full reload does not, and a plain
 * shift chain costs no address decoder. The byte leaving the top of the chain
 * is echoed on uo_out during a config write, which gives readback for the price
 * of eight muxes.
 *
 * Reset preloads the trained 4x2 network, so the tile classifies correctly the
 * moment it leaves reset and configuration is optional. This costs no area: the
 * reset constant only decides whether each flop clears or sets.
 *
 * PIN MAP
 *
 * cfg_we (uio[2]) selects between two modes:
 *   RUN  - cfg_we low; classify the grid on the input pins.
 *   LOAD - cfg_we high; shift one config byte per clock.
 *
 * "dir" is from the tile's point of view. Every uio pin is an input here
 * (uio_oe is tied to 0), so the uio rows are all in.
 *
 *   pin       dir   in RUN                  in LOAD
 *   -------   ---   ---------------------   --------------------------------
 *   ui[7:0]   in    grid[7:0]               config byte
 *   uio[0]    in    grid[8], top-left cell  ignored (see note)
 *   uio[1]    in    in_valid                must be held low (see note)
 *   uio[2]    in    cfg_we = 0              cfg_we = 1
 *   uio[7:3]  in    not read
 *   uo[0]     out   selected_class          config byte out, bit 0
 *   uo[1]     out   out_valid               config byte out, bit 1
 *   uo[7:2]   out   driven low              config byte out, bits 7:2
 *
 * NOTE - the input path is not gated on cfg_we. lut_net keeps sampling
 * in_valid and grid throughout a load, so asserting in_valid while shifting
 * clocks a grid through against half-written weights. The result is garbage but
 * invisible, because uo_out is showing config bytes at the time. Hold in_valid
 * low for the whole load. Gating it here would cost logic to prevent something
 * that correct sequencing already avoids.
 *
 * CONFIG BYTE STREAM - 40 bytes, MSB-first into the chain, so the first byte
 * written ends up at cfg[319:312]. The field layout is chosen so this stream is
 * exactly the reference .mem files concatenated in line order:
 *
 *   bytes  0..3   lut_anchor_a.mem lines 0..7, two 4-bit indices per byte,
 *                 earlier line in the high nibble
 *   bytes  4..7   lut_anchor_b.mem lines 0..7, same packing
 *   bytes  8..39  lut_tables.mem   lines 0..31, one signed byte each
 *
 * Hold cfg_we for exactly 40 clocks with a byte on ui_in each cycle. Weights
 * take effect on the next grid presented; nothing needs flushing.
 *
 * A single pass therefore both loads the new weights and reads back the old
 * ones. To read without changing anything, write the captured bytes back in a
 * second pass.
 */

`default_nettype none

module tt_um_nkanderson_lut_snn (
    input  wire [7:0] ui_in,    // Dedicated inputs
    output wire [7:0] uo_out,   // Dedicated outputs
    input  wire [7:0] uio_in,   // IOs: Input path
    output wire [7:0] uio_out,  // IOs: Output path
    output wire [7:0] uio_oe,   // IOs: Enable path (active high: 0=input, 1=output)
    input  wire       ena,      // always 1 when the design is powered, so you can ignore it
    input  wire       clk,      // clock
    input  wire       rst_n     // reset_n - low to reset
);

  // Every width comes from lut_pkg; nothing is recomputed here.
  localparam int CFG_BITS = lut_pkg::CFG_BITS;   // 320
  localparam int ANC_W    = lut_pkg::ANC_W;      //  32
  localparam int TBL_W    = lut_pkg::TBL_W;      // 256

  // Width of the TT data bus, and so how far the chain advances per clock.
  // Fixed at 8 by the harness.
  localparam int BUS_W = 8;

  // The trained 4x2 network, byte-for-byte the reference .mem files:
  //   anchor_a  4 6 0 8 4 3 4 0
  //   anchor_b  1 2 2 2 8 6 3 7
  //   tables    f9 03 ff 02 e1 0f 42 af 1b f0 94 75 71 9f 22 e4
  //             da 17 de 17 ed 10 7f 8e 19 e4 9f 5a f0 13 70 8c
  // test_config_readback asserts this matches test/weights/ at simulation time,
  // so the two cannot drift apart silently. Resizing the network in lut_pkg
  // means regenerating this literal too; the width mismatch fails the lint if
  // regeneration is skipped.
  localparam logic [CFG_BITS-1:0] CFG_RESET = 320'h4608_4340_1222_8637_f903_ff02_e10f_42af_1bf0_9475_719f_22e4_da17_de17_ed10_7f8e_19e4_9f5a_f013_708c;

  wire grid_msb = uio_in[0];
  wire in_valid = uio_in[1];
  wire cfg_we   = uio_in[2];

  wire [lut_pkg::N_IN-1:0] grid = {grid_msb, ui_in};

  // Weight store. Shifts a byte in per clock while cfg_we is high; the byte
  // being displaced off the top appears on uo_out the same cycle.
  logic [CFG_BITS-1:0] cfg;

  always_ff @(posedge clk) begin
    if (!rst_n)      cfg <= CFG_RESET;
    else if (cfg_we) cfg <= {cfg[CFG_BITS-1-BUS_W:0], ui_in};
  end

  wire [ANC_W-1:0] anchor_a_flat = cfg[CFG_BITS-1        -: ANC_W];
  wire [ANC_W-1:0] anchor_b_flat = cfg[CFG_BITS-ANC_W-1  -: ANC_W];
  wire [TBL_W-1:0] tables_flat   = cfg[TBL_W-1           -: TBL_W];

  wire selected_class;
  wire out_valid;

  lut_net u_net (
      .clk            (clk),
      .reset          (~rst_n),   // TT resets active-low; lut_net wants sync active-high
      .in_valid       (in_valid),
      .grid           (grid),
      .anchor_a_flat  (anchor_a_flat),
      .anchor_b_flat  (anchor_b_flat),
      .tables_flat    (tables_flat),
      .selected_class (selected_class),
      .out_valid      (out_valid)
  );

  assign uo_out  = cfg_we ? cfg[CFG_BITS-1 -: BUS_W]
                          : {(BUS_W-2)'(0), out_valid, selected_class};
  assign uio_out = 8'b0;
  assign uio_oe  = 8'b0;   // every uio pin is an input

  // List all unused inputs to prevent warnings
  wire _unused = &{ena, uio_in[7:3], 1'b0};

endmodule

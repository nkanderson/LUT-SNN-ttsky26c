// 3x3 line-orientation classifier: the task-level top around lut_layer.
//
// Takes the raw 3x3 grid as 9 bits, encodes it to firing times, runs the
// look-up layer, and reports which class fires first.
//
// The encoding exploits the fact that only the *order* of firing times is ever
// consulted. A lit cell must fire before a dark one; the actual values are
// arbitrary, so -1 and +1 suffice. That in turn means each anchor comparison
// x[a] > x[b] collapses to "cell a dark and cell b lit" - a single AND gate per
// index bit, with no subtractor or comparator anywhere in the design.
//
// Timing: fixed two-cycle latency, no handshake. The computation is purely
// combinational, so there is nothing to sequence; the registers exist only so
// this drops into clocked logic cleanly. Assert in_valid with a grid, and
// out_valid pulses two cycles later alongside selected_class. Back-to-back
// inputs stream without gaps.
//
// Shape comes from lut_pkg, so this module has no parameters of its own.
//
// Weights are inputs, not constants: they pass straight through to lut_layer
// from the config register in tt_um_nkanderson_lut_snn.sv. Changing them takes
// effect on the next grid presented, with no flush needed, because nothing
// downstream of the layer is pipelined.
//
// Conventions the weights are trained against. Change any of them and results
// diverge silently:
//   - grid bit order: cell i is grid[8-i], bit 8 being top-left
//   - class 0 = vertical, class 1 = horizontal
//   - earliest spike wins, and a tie goes to the lower-numbered class, i.e.
//     vertical; horizontal is picked only on a strict inequality

`default_nettype none

module lut_net (
    input  wire clk,
    input  wire reset,
    input  wire in_valid,
    input  wire [lut_pkg::N_IN-1:0]   grid,

    input  wire [lut_pkg::ANC_W-1:0]  anchor_a_flat,
    input  wire [lut_pkg::ANC_W-1:0]  anchor_b_flat,
    input  wire [lut_pkg::TBL_W-1:0]  tables_flat,

    output logic [lut_pkg::CLASS_W-1:0] selected_class,
    output logic out_valid
);

    // Aliases so the logic below reads without lut_pkg:: on every line.
    localparam int N_IN       = lut_pkg::N_IN;
    localparam int N_OUT      = lut_pkg::N_OUT;
    localparam int DATA_WIDTH = lut_pkg::DATA_WIDTH;
    localparam int ACC_WIDTH  = lut_pkg::ACC_WIDTH;
    localparam int CLASS_W    = lut_pkg::CLASS_W;

    // Any two values with lit < dark behave identically here.
    localparam logic signed [DATA_WIDTH-1:0] LIT_TIME  = -1;
    localparam logic signed [DATA_WIDTH-1:0] DARK_TIME =  1;

    logic [N_IN-1:0] grid_q;
    logic            valid_q, valid_q2;

    logic [lut_pkg::IN_LATENCY_W-1:0]  x_flat;
    logic [lut_pkg::OUT_LATENCY_W-1:0] y_flat;
    logic signed [ACC_WIDTH-1:0]       y [0:N_OUT-1];

    // Cell i is grid[N_IN-1-i]: bit 8 is the top-left cell. Element 0 of the
    // flat vector sits in the high slot, matching lut_layer's convention.
    always_comb begin
        for (int i = 0; i < N_IN; i++) begin
            x_flat[(N_IN-1-i)*DATA_WIDTH +: DATA_WIDTH] =
                grid_q[N_IN-1-i] ? LIT_TIME : DARK_TIME;
        end
    end

    lut_layer u_layer (
        .x_flat        (x_flat),
        .anchor_a_flat (anchor_a_flat),
        .anchor_b_flat (anchor_b_flat),
        .tables_flat   (tables_flat),
        .y_flat        (y_flat)
    );

    always_comb begin
        for (int k = 0; k < N_OUT; k++) begin
            y[k] = y_flat[(N_OUT-1-k)*ACC_WIDTH +: ACC_WIDTH];
        end
    end

    // Earliest spike wins: argmin over the output firing times. Scanning upward
    // and requiring a strict improvement leaves ties with the lowest index,
    // which is the vertical class - the tie-break the weights were trained for.
    logic [CLASS_W-1:0] decision;

    always_comb begin
        decision = '0;
        for (int k = 1; k < N_OUT; k++) begin
            if (y[k] < y[decision]) decision = CLASS_W'(k);
        end
    end

    always_ff @(posedge clk) begin
        if (reset) begin
            grid_q         <= '0;
            valid_q        <= 1'b0;
            valid_q2       <= 1'b0;
            selected_class <= '0;
        end else begin
            grid_q         <= grid;
            valid_q        <= in_valid;
            valid_q2       <= valid_q;
            selected_class <= decision;
        end
    end

    assign out_valid = valid_q2;

endmodule

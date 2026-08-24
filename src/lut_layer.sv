// Look-up-table spiking layer, after Izhikevich, "Spiking Manifesto"
// (arXiv:2512.11843). Combinational: this whole layer is compare, look up, add.
//
// A spiking pattern is a vector of latencies - x[i] is when neuron i fires.
// Each of N_TABLES tables watches N_ANCHORS fixed pairs of neurons; each pair
// contributes one bit, and the bits concatenate into an index selecting one of
// that table's 2**N_ANCHORS rows. The layer output is the element-wise sum of
// the selected rows:
//
//     bit r of table i = (x[a[i][r]] > x[b[i][r]])
//     y[k]             = sum over i of tables[i][j_i][k]
//
// There is no multiplier anywhere, and no activation function. All of the
// nonlinearity is in *which* rows get selected.
//
// Numeric format: plain signed integers, no fixed-point binary point. The only
// thing downstream of this layer is a comparison between the y[] values, and
// scaling every stored number by a positive constant cannot reorder them - so
// there is nothing for a fractional part to mean. DATA_WIDTH = 8 is the
// smallest width that is safe *by construction* for the reference weights:
// y[0]-y[1] is a sum of 2*N_TABLES stored entries, each roundable by half a
// step, and at 8 bits that worst case (0.042) sits below the network's smallest
// decision margin (0.077), so no rounding can flip a decision. That is a
// measured property of one trained network, not a universal one - the safe
// width should be re-measured for any weight set before it is loaded.
//
// The comparison is written x[a] > x[b] rather than (x[a] - x[b]) > 0. The two
// are identical absent overflow, and the direct form costs no subtractor. When
// the driving latencies are binary (as from lut_net) it degenerates further:
// each bit becomes a single AND gate.
//
// Flat field layout, used consistently on every port here: element 0 occupies
// the *most* significant slot. That makes the config byte stream in the wrapper
// come out in the same order as the reference .mem file lines.
//
// Shape comes from lut_pkg, so this module has no parameters of its own and
// cannot disagree with lut_net or the wrapper about a port width.

`default_nettype none

module lut_layer (
    input  wire  [lut_pkg::IN_LATENCY_W-1:0]  x_flat,

    input  wire  [lut_pkg::ANC_W-1:0]         anchor_a_flat,
    input  wire  [lut_pkg::ANC_W-1:0]         anchor_b_flat,
    input  wire  [lut_pkg::TBL_W-1:0]         tables_flat,

    output logic [lut_pkg::OUT_LATENCY_W-1:0] y_flat
);

    // Aliases so the logic below reads without lut_pkg:: on every line.
    localparam int N_IN       = lut_pkg::N_IN;
    localparam int N_OUT      = lut_pkg::N_OUT;
    localparam int N_TABLES   = lut_pkg::N_TABLES;
    localparam int N_ANCHORS  = lut_pkg::N_ANCHORS;
    localparam int DATA_WIDTH = lut_pkg::DATA_WIDTH;
    localparam int ACC_WIDTH  = lut_pkg::ACC_WIDTH;
    localparam int N_ROWS     = lut_pkg::N_ROWS;
    localparam int IDX_W      = lut_pkg::IDX_W;

    localparam int N_ANC = N_TABLES * N_ANCHORS;
    localparam int N_ENT = N_TABLES * N_ROWS * N_OUT;

    logic signed [DATA_WIDTH-1:0] x        [0:N_IN-1];
    logic        [IDX_W-1:0]      anchor_a [0:N_ANC-1];
    logic        [IDX_W-1:0]      anchor_b [0:N_ANC-1];
    logic signed [DATA_WIDTH-1:0] tables   [0:N_ENT-1];
    logic signed [ACC_WIDTH-1:0]  y        [0:N_OUT-1];

    // Element 0 in the high slot, so index i counts down from the MSB end.
    always_comb begin
        for (int i = 0; i < N_IN; i++) begin
            x[i] = x_flat[(N_IN-1-i)*DATA_WIDTH +: DATA_WIDTH];
        end
        for (int i = 0; i < N_ANC; i++) begin
            anchor_a[i] = anchor_a_flat[(N_ANC-1-i)*IDX_W +: IDX_W];
            anchor_b[i] = anchor_b_flat[(N_ANC-1-i)*IDX_W +: IDX_W];
        end
        for (int i = 0; i < N_ENT; i++) begin
            tables[i] = tables_flat[(N_ENT-1-i)*DATA_WIDTH +: DATA_WIDTH];
        end
    end

    // One index per table. Signed comparison, since latencies straddle zero.
    logic [N_ANCHORS-1:0] idx [0:N_TABLES-1];

    always_comb begin
        for (int i = 0; i < N_TABLES; i++) begin
            for (int r = 0; r < N_ANCHORS; r++) begin
                idx[i][r] = x[anchor_a[i*N_ANCHORS + r]] > x[anchor_b[i*N_ANCHORS + r]];
            end
        end
    end

    // Element-wise sum of the selected rows. The cast to ACC_WIDTH is written
    // out rather than left implicit: the entries are signed and narrower than
    // the accumulator, so they must sign-extend, and a stored -2 contributing
    // +14 is exactly the kind of bug a silenced width warning would hide.
    always_comb begin
        for (int k = 0; k < N_OUT; k++) begin
            y[k] = '0;
            for (int i = 0; i < N_TABLES; i++) begin
                // Index into the row computed by the idx within a given table,
                // then multiply by N_OUT to get the the entry number, since each
                // row has N_OUT entries. Add k to get the desired entry for the
                // output class.
                y[k] = y[k] +
                       ACC_WIDTH'(tables[(i*N_ROWS + int'(idx[i]))*N_OUT + k]);
            end
            y_flat[(N_OUT-1-k)*ACC_WIDTH +: ACC_WIDTH] = y[k];
        end
    end

endmodule

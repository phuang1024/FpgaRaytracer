module uint_div #(
    parameter int WIDTH = 24,            // bit width of inputs (24 = Q8.16)
    parameter int FRAC  = 16             // fraction bits (Q8.16 -> 16)
) (
    input  logic                    clk, reset,
    input  logic                    start,      // 1-cycle pulse; dividend & divisor must be valid this cycle
    input  logic signed [WIDTH-1:0] dividend,   // A: number being divided (signed Q8.16)
    input  logic signed [WIDTH-1:0] divisor,    // B: number dividing by (signed Q8.16)
    output logic signed [WIDTH-1:0] quotient,   // QUO with sign applied: valid when done = 1
    output logic        [WIDTH-1:0] remainder,  // ACC (remainder of |A| / |B|): valid when done = 1
    output logic                    overflow,   // divide by zero, or |result| >= 2^(WIDTH-FRAC-1) (128)
    output logic                    done        // high for 1 cycle when result is ready
);


    localparam int ITERS = WIDTH;                 // 24 digits -> 24 steps
    localparam int STEPS = 2;                     // steps per clock cycle (must divide ITERS). 1 = original speed.
    localparam int CW    = $clog2(ITERS + 1);     // counter bit width

    typedef enum logic [1:0] { IDLE, BUSY, FINISH } state_t;
    state_t state, state_next;

    // Registers matching the algorithm table
    logic [WIDTH-1:0] A,     A_next;              // remaining dividend bits to shift out
    logic [WIDTH-1:0] B,     B_next;              // saved copy of |divisor|
    logic [WIDTH:0]   ACC,   ACC_next;            // FIX: 1 bit wider than B, since it no longer starts at 0
    logic [WIDTH-1:0] QUO,   QUO_next;            // |quotient| being built 1 bit at a time
    logic [CW-1:0]    count, count_next;          // tracks which step we are on (0..WIDTH-1)
    logic             NEG,   NEG_next;            // FIX (signs): 1 if result should be negative
    logic             OVF,   OVF_next;            // FIX (overflow): found at load time

    // Combinational helper wires for the shifts in each step
    logic [WIDTH:0]   ACC_shift;                  // ACC after shifting in the MSB of A
    logic [WIDTH-1:0] QUO_shift;                  // QUO after shifting left by 1

    // FIX (signs): magnitudes of the inputs. As unsigned WIDTH bits, |-2^(WIDTH-1)| still fits.
    logic [WIDTH-1:0] dividend_abs, divisor_abs;

    always_comb begin
        // Default: hold everything
        state_next = state;
        A_next     = A;
        B_next     = B;
        ACC_next   = ACC;
        QUO_next   = QUO;
        count_next = count;
        NEG_next   = NEG;
        OVF_next   = OVF;
        done       = 1'b0;

        // FIX (signs): divide magnitudes, apply the sign at the end
        dividend_abs = dividend[WIDTH-1] ? (~dividend + 1'b1) : dividend;
        divisor_abs  = divisor[WIDTH-1]  ? (~divisor  + 1'b1) : divisor;

        // "Left shift A into ACC. Left shift QUO."
        ACC_shift = {ACC[WIDTH-1:0], A[WIDTH-1]}; // pull left-most bit of A into bottom of ACC
        QUO_shift = QUO << 1;                     // shift quotient left, leaving bit 0 as 0

        case (state)
        IDLE: begin
            if (start) begin
                NEG_next = dividend[WIDTH-1] ^ divisor[WIDTH-1];

                // FIX (overflow): divide by zero, or the skipped top quotient bits would not be 0
                // (top FRAC dividend bits = dividend_abs >> (WIDTH-FRAC) must be < |B|)
                if (divisor == '0 || (dividend_abs >> (WIDTH - FRAC)) >= divisor_abs) begin
                    A_next     = '0;
                    B_next     = '0;
                    ACC_next   = '0;
                    QUO_next   = '0;
                    count_next = '0;
                    OVF_next   = 1'b1;
                    state_next = FINISH;
                end else begin
                    // "Starting values."
                    // FIX (widths): ACC starts with the top FRAC dividend bits (the 16 skipped steps),
                    // A holds the remaining WIDTH bits: {low bits of |A|, FRAC zeros}
                    A_next     = dividend_abs << FRAC;
                    B_next     = divisor_abs;     // save |B| so external input doesn't need to stay held
                    ACC_next   = (WIDTH+1)'(dividend_abs >> (WIDTH - FRAC));
                    QUO_next   = '0;              // QUO starts at 0
                    count_next = '0;
                    OVF_next   = 1'b0;
                    state_next = BUSY;
                end
            end
        end

        BUSY: begin
            // STEPS steps chained in one cycle. A_next, ACC_next and QUO_next start
            // as the current values (defaults above), and each step updates them.
            for (int s = 0; s < STEPS; s++) begin
                // "Left shift A into ACC. Left shift QUO."
                ACC_shift = {ACC_next[WIDTH-1:0], A_next[WIDTH-1]};
                QUO_shift = QUO_next << 1;
                // Finish shifting A left since its left-most bit just moved into ACC
                A_next = A_next << 1;

                // "Is ACC >= B?"
                if (ACC_shift >= {1'b0, B}) begin
                    // Yes: "Subtract B from ACC. Set QUO[0] = 1."
                    ACC_next    = ACC_shift - {1'b0, B};
                    QUO_next    = QUO_shift;
                    QUO_next[0] = 1'b1;
                end else begin
                    // No: keep shifted ACC and shifted QUO (QUO[0] stays 0)
                    ACC_next = ACC_shift;
                    QUO_next = QUO_shift;
                end
            end

            // Move to the next cycle; finish after WIDTH steps
            count_next = count + CW'(1);
            if (count == ITERS / STEPS - 1) begin
                state_next = FINISH;
            end
        end

        FINISH: begin
            done       = 1'b1;
            state_next = IDLE;
        end

        default: state_next = IDLE;
        endcase
    end

    always_ff @(posedge clk) begin
        if (reset) begin
            state <= IDLE;
            A     <= '0;
            B     <= '0;
            ACC   <= '0;
            QUO   <= '0;
            count <= '0;
            NEG   <= 1'b0;
            OVF   <= 1'b0;
        end else begin
            state <= state_next;
            A     <= A_next;
            B     <= B_next;
            ACC   <= ACC_next;
            QUO   <= QUO_next;
            count <= count_next;
            NEG   <= NEG_next;
            OVF   <= OVF_next;
        end
    end

    // "The resulting quotient is QUO, and the remainder is ACC."
    // FIX (signs): apply the sign to the magnitude
    assign quotient  = NEG ? -QUO : QUO;
    assign remainder = ACC[WIDTH-1:0];
    // FIX (overflow): also overflow if |result| doesn't fit a positive Q8.16 (top bit set)
    assign overflow  = OVF | QUO[WIDTH-1];

endmodule
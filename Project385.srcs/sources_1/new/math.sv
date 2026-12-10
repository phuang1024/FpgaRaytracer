// calculates square root using a bit shift method



import constants::*;


module fx_sqrt (
    input  logic   clk, reset,
    input  logic   start,          // 1-cycle pulse, v must be valid this cycle
    input  q8_16_t v,              // input, should be >= 0
    output q8_16_t root,           // sqrt(v), valid when done = 1
    output logic   done            // high for 1 cycle when root is ready
);

    localparam int XW    = 40;     // radicand width: 24-bit v + 16 frac bits
    localparam int QW    = XW / 2; // root width: 20 bits
    localparam int AW    = QW + 2; // remainder width: 22 bits
    localparam int ITERS = QW;     // 20 iterations


    typedef enum logic [1:0] { IDLE, BUSY, FINISH } state_t;
    state_t state, state_next;

    logic [XW-1:0] X, X_next;
    logic [AW-1:0] A, A_next;
    logic [QW-1:0] Q, Q_next;
    logic [4:0]    count, count_next;   // counts 0..19


    logic [AW-1:0]       A_shift;       // A after shifting in 2 bits of X
    logic signed [AW:0]  T;             // A_shift - {Q, 01}, 1 extra bit for sign




    always_comb begin
        // Default: hold everything
        state_next = state;
        X_next     = X;
        A_next     = A;
        Q_next     = Q;
        count_next = count;
        done       = 1'b0;


        A_shift = {A[AW-3:0], X[XW-1:XW-2]};     // "Left shift X by two places into A"
        T = {1'b0, A_shift}
          - {1'b0, Q, 2'b01};              // "Set T = A - {Q,01}" ; (zero-extend both sides to AW+1 bits so T[AW] is the sign bit)



        case (state)
        IDLE: begin
            if (start) begin
                if (v[23]) begin  // v < 0
                    X_next = '0;
                end else begin
                    X_next = {24'(unsigned'(v)), 16'b0}; // v << 16
                end
                A_next     = '0;
                Q_next     = '0;
                count_next = '0;
                state_next = BUSY;
            end
        end


        BUSY: begin
            X_next = X << 2;
            if (T[AW] == 1'b0) begin // T >= 0
                A_next = T[AW-1:0];
                Q_next = {Q[QW-2:0], 1'b1};
            end else begin
                A_next = A_shift;
                Q_next = {Q[QW-2:0], 1'b0};
            end
            count_next = count + 5'd1;
            if (count == ITERS - 1) begin
                state_next = FINISH;
            end
        end

        FINISH: begin
            done = 1'b1;
            state_next = IDLE;
        end

        default: state_next = IDLE;
        endcase
    end


    always_ff @(posedge clk) begin
        if (reset) begin
            state <= IDLE;
            X <= 0;
            A <= 0;
            Q <= 0;
            count <= 0;
        end else begin
            state <= state_next;
            X <= X_next;
            A <= A_next;
            Q <= Q_next;
            count <= count_next;
        end
    end


    assign root = {4'b0, Q};

endmodule


// Sequential signed Q8.16 multiplier.
//
// Shift-and-add over 8-bit digits of b (radix 256), most significant digit first:
//     acc = (acc << 8) + |a| * digit
// Each step is one small 24x8 multiply and one 48-bit add, so it fits in one clock
// cycle, instead of a full 24x24 multiply in one cycle.
// Magnitudes are multiplied, and the sign is applied at the end.
// Latency: 5 cycles from start to done.
// A start pulse that arrives while busy is remembered (start_pending) and run next,
// so back-to-back requests can never be dropped.
module fx_mult(
    input  logic   clk, reset,
    input  logic   start,                   // 1-cycle pulse; a and b must be valid this cycle
    output logic   done,                    // high for 1 cycle when the result is ready

    input  q8_16_t a, b,
    output q8_16_t prod,                    // a * b in Q8.16
    output logic signed[47:0] prod_wide     // Full width a * b, Q16.32 (for large products)
);
    typedef enum logic [1:0] {
        S_IDLE,
        S_BUSY,
        S_SIGN
    } state_t;
    state_t state;

    logic[23:0] a_abs, b_abs;   // Magnitudes. b_abs shifts left one digit per step.
    logic[47:0] acc;            // Magnitude of the product, built one digit at a time.
    logic       neg;            // Result is negative.
    logic[1:0]  count;          // Digit being processed, 0..2.
    logic       start_pending;  // Start requested while busy.

    assign prod = prod_wide[39:16];

    always_ff @(posedge clk) begin
        done <= 1'b0;

        if (reset) begin
            state <= S_IDLE;
            start_pending <= 1'b0;

        end else begin
            if (start && state != S_IDLE)
                start_pending <= 1'b1;

            case (state)
                S_IDLE: begin
                    if (start || start_pending) begin
                        start_pending <= 1'b0;
                        a_abs <= a[23] ? -a : a;
                        b_abs <= b[23] ? -b : b;
                        neg   <= a[23] ^ b[23];
                        acc   <= '0;
                        count <= '0;
                        state <= S_BUSY;
                    end
                end

                S_BUSY: begin
                    // Shift in the next digit's partial product.
                    acc   <= (acc << 8) + a_abs * b_abs[23:16];
                    b_abs <= b_abs << 8;
                    count <= count + 1;
                    if (count == 2)
                        state <= S_SIGN;
                end

                S_SIGN: begin
                    prod_wide <= neg ? -acc : acc;
                    done  <= 1'b1;
                    state <= S_IDLE;
                end

                default: state <= S_IDLE;
            endcase
        end
    end
endmodule


// Dot product of two vectors, using one sequential multiplier for x, y, then z.
// a and b must stay valid until done.
// A start pulse that arrives while busy is remembered (start_pending) and run next,
// so back-to-back requests can never be dropped.
module fx_dot(
    input  logic   clk, reset,
    input  logic   start,
    output logic   done,

    input  vec3    a, b,
    output q8_16_t prod
);
    typedef enum logic [1:0] {
        S_IDLE,
        S_MUL_X,
        S_MUL_Y,
        S_MUL_Z
    } state_t;
    state_t state;

    logic mult_start, mult_done;
    q8_16_t mult_a, mult_b, mult_prod;
    fx_mult multiplier(
        .start(mult_start), .done(mult_done),
        .a(mult_a), .b(mult_b), .prod(mult_prod), .prod_wide(),
        .*
    );

    logic start_pending;  // Start requested while busy.

    always_ff @(posedge clk) begin
        done       <= 1'b0;
        mult_start <= 1'b0;

        if (reset) begin
            state <= S_IDLE;
            start_pending <= 1'b0;

        end else begin
            if (start && state != S_IDLE)
                start_pending <= 1'b1;

            case (state)
                S_IDLE: begin
                    if (start || start_pending) begin
                        start_pending <= 1'b0;
                        // a.x * b.x
                        mult_a     <= a.x;
                        mult_b     <= b.x;
                        mult_start <= 1'b1;
                        state      <= S_MUL_X;
                    end
                end
                S_MUL_X: begin
                    if (mult_done) begin
                        // a.y * b.y
                        prod       <= mult_prod;
                        mult_a     <= a.y;
                        mult_b     <= b.y;
                        mult_start <= 1'b1;
                        state      <= S_MUL_Y;
                    end
                end
                S_MUL_Y: begin
                    if (mult_done) begin
                        // a.z * b.z
                        prod       <= prod + mult_prod;
                        mult_a     <= a.z;
                        mult_b     <= b.z;
                        mult_start <= 1'b1;
                        state      <= S_MUL_Z;
                    end
                end
                S_MUL_Z: begin
                    if (mult_done) begin
                        prod  <= prod + mult_prod;
                        done  <= 1'b1;
                        state <= S_IDLE;
                    end
                end
                default: state <= S_IDLE;
            endcase
        end
    end
endmodule


// Compute norm of a vector.
module fx_norm(
    input  logic   clk, reset,
    input  logic   start,
    output logic   done,

    input  vec3    v,
    output q8_16_t norm
);
    logic dot_start, dot_done;
    q8_16_t norm_squared;
    fx_dot dotter(
        .start(dot_start),
        .done(dot_done),
        .a(v),
        .b(v),
        .prod(norm_squared),
        .*
    );

    logic root_start, root_done;
    fx_sqrt rooter(
        .start(root_start),
        .done(root_done),
        .v(norm_squared),
        .root(norm),
        .*
    );

    typedef enum logic [2:0] {
        S_IDLE,
        S_DOT_WAIT,
        S_SQRT_WAIT,
        S_DONE
    } state_t;
    state_t state;

    always_ff @(posedge clk) begin
        // Default single-cycle pulses to 0
        done       <= 1'b0;
        dot_start  <= 1'b0;
        root_start <= 1'b0;

        if (reset) begin
            state <= S_IDLE;

        end else begin
            case (state)
                S_IDLE: begin
                    if (start) begin
                        dot_start <= 1'b1;
                        state     <= S_DOT_WAIT;
                    end
                end

                S_DOT_WAIT: begin
                    if (dot_done) begin
                        root_start <= 1'b1;
                        state      <= S_SQRT_WAIT;
                    end
                end

                S_SQRT_WAIT: begin
                    if (root_done) begin
                        state <= S_DONE;
                    end
                end

                S_DONE: begin
                    done  <= 1'b1;
                    state <= S_IDLE;
                end

                default: state <= S_IDLE;
            endcase
        end
    end
endmodule


// Normalize a vector.
module fx_normalize(
    input logic clk, reset,
    input logic start,
    output logic done,

    input vec3 v,
    output vec3 v_norm
);
endmodule

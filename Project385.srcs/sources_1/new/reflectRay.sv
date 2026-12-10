// Mirror reflection of a ray direction about a surface normal:
//     r = d - 2(d.n)n
// n must be unit length. d need not be; r has the same length as d.
// d and n must stay valid until done.
// One fx_dot, then one fx_mult per component.

import constants::*;


module reflectRay(
    input logic clk, reset,
    input logic start,
    output logic done,

    input vec3 d, n,
    output vec3 r
);
    typedef enum logic[2:0] {
        S_IDLE,
        S_DOT,
        S_X,
        S_Y,
        S_Z
    } state_t;
    state_t state;

    logic dot_start, dot_done;
    q8_16_t dot_prod;
    fx_dot dotter(
        .start(dot_start), .done(dot_done),
        .a(d), .b(n), .prod(dot_prod),
        .*
    );

    logic mult_start, mult_done;
    q8_16_t mult_a, mult_b, mult_prod;
    fx_mult multiplier(
        .start(mult_start), .done(mult_done),
        .a(mult_a), .b(mult_b), .prod(mult_prod), .prod_wide(),
        .*
    );

    always_ff @(posedge clk) begin
        done <= 0;
        dot_start <= 0;
        mult_start <= 0;

        if (reset) begin
            state <= S_IDLE;

        end else if (state == S_IDLE) begin
            if (start) begin
                state <= S_DOT;
                dot_start <= 1;
            end

        end else if (state == S_DOT) begin
            if (dot_done) begin
                // 2(d.n) * nx. Doubling is a shift; mult_a keeps 2(d.n) for all three.
                state <= S_X;
                mult_a <= {dot_prod[22:0], 1'b0};
                mult_b <= n.x;
                mult_start <= 1;
            end

        end else if (state == S_X) begin
            if (mult_done) begin
                state <= S_Y;
                r.x <= d.x - mult_prod;
                mult_b <= n.y;
                mult_start <= 1;
            end

        end else if (state == S_Y) begin
            if (mult_done) begin
                state <= S_Z;
                r.y <= d.y - mult_prod;
                mult_b <= n.z;
                mult_start <= 1;
            end

        end else if (state == S_Z) begin
            if (mult_done) begin
                state <= S_IDLE;
                done <= 1;
                r.z <= d.z - mult_prod;
            end
        end
    end
endmodule

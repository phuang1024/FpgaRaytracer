// Ray-sphere intersection.
//
// Solves |O + tD - C|^2 = r^2 for the nearest t > 0, where
// O = ray origin (camera), D = ray direction, C = sphere center, r = radius.
// With L = O - C, a = D.D, b = D.L, c = L.L - r^2:
//     t = (-b - sqrt(b^2 - a*c)) / a
// Assumes the camera is outside the sphere.
// All multiplies go through sequential modules (fx_dot, fx_mult), one at a time.
// Signs are tested with the sign bit (x[23]) instead of comparing against 0.
// On the board, Vivado built "dot_prod >= 0" as an unsigned compare, so b = -4
// looked positive and every ray was treated as missing the sphere.

import constants::*;


// TODO hardcoded sphere at (0, 0, 1) radius 1.
module sphereSect(
    input logic clk, reset,
    input logic start,
    output logic done,

    output sect_if sect,

    input vec3 primary,
    input q8_16_t cam_y
);
    localparam q8_16_t SPH_X = 0, SPH_Y = 0, SPH_Z = 24'h010000;
    localparam q8_16_t SPH_R2 = 24'h010000;  // Radius squared.

    typedef enum logic[3:0] {
        S_IDLE,
        S_DONE,

        S_DOT_A,
        S_DOT_B,
        S_DOT_C,
        S_MUL_BB,
        S_MUL_AC,
        S_DISC,
        S_SQRT,
        S_DIV
    } state_t;
    state_t state;

    logic dot_start, dot_done;
    vec3 dot_a, dot_b;
    q8_16_t dot_prod;
    fx_dot dotter(
        .start(dot_start), .done(dot_done),
        .a(dot_a), .b(dot_b), .prod(dot_prod),
        .*
    );

    // Multiplier, for b^2 and a*c (full width).
    logic mult_start, mult_done;
    q8_16_t mult_a, mult_b;
    logic signed[47:0] mult_wide;
    fx_mult multiplier(
        .start(mult_start), .done(mult_done),
        .a(mult_a), .b(mult_b), .prod(), .prod_wide(mult_wide),
        .*
    );

    logic sqrt_start, sqrt_done;
    q8_16_t sqrt_v, sqrt_root;
    fx_sqrt rooter(
        .start(sqrt_start), .done(sqrt_done),
        .v(sqrt_v), .root(sqrt_root),
        .*
    );

    logic div_start, div_done;
    q8_16_t div_a, div_b, div_q, div_r;
    logic div_overflow;
    uint_div divider(
        .start(div_start), .done(div_done),
        .dividend(div_a), .divisor(div_b), .quotient(div_q), .remainder(div_r),
        .overflow(div_overflow),
        .*
    );

    // L = O - C, and quadratic coefficients.
    vec3 org_c;
    q8_16_t a, b, c;
    // b^2 and a*c are kept full width. They can be large for far spheres,
    // but their difference is small when the ray hits.
    logic signed[47:0] b_sq, a_c, disc_wide;
    assign disc_wide = b_sq - a_c;

    always_ff @(posedge clk) begin
        done <= 0;
        dot_start <= 0;
        mult_start <= 0;
        sqrt_start <= 0;
        div_start <= 0;

        if (reset) begin
            state <= S_IDLE;
            sect.sect <= 0;

        end else if (state == S_IDLE) begin
            if (start) begin
                // Compute a = D.D
                state <= S_DOT_A;
                org_c.x <= CAM_X - SPH_X;
                org_c.y <= cam_y - SPH_Y;
                org_c.z <= CAM_Z - SPH_Z;
                dot_a <= primary;
                dot_b <= primary;
                dot_start <= 1;
            end

        end else if (state == S_DOT_A) begin
            if (dot_done) begin
                // Compute b = D.L
                state <= S_DOT_B;
                a <= dot_prod;
                dot_b <= org_c;
                dot_start <= 1;
            end

        end else if (state == S_DOT_B) begin
            if (dot_done) begin
                b <= dot_prod;
                if (!dot_prod[23]) begin  // b >= 0 (sign bit, see note at top)
                    // Sphere is behind the ray.
                    state <= S_DONE;
                    sect.sect <= 0;
                end else begin
                    // Compute L.L
                    state <= S_DOT_C;
                    dot_a <= org_c;
                    dot_start <= 1;
                end
            end

        end else if (state == S_DOT_C) begin
            if (dot_done) begin
                // Compute b^2
                state <= S_MUL_BB;
                c <= dot_prod - SPH_R2;
                mult_a <= b;
                mult_b <= b;
                mult_start <= 1;
            end

        end else if (state == S_MUL_BB) begin
            if (mult_done) begin
                // Compute a*c
                state <= S_MUL_AC;
                b_sq <= mult_wide;
                mult_a <= a;
                mult_b <= c;
                mult_start <= 1;
            end

        end else if (state == S_MUL_AC) begin
            if (mult_done) begin
                state <= S_DISC;
                a_c <= mult_wide;
            end

        end else if (state == S_DISC) begin
            if (disc_wide[47]) begin  // disc < 0
                // Ray misses the sphere.
                state <= S_DONE;
                sect.sect <= 0;
            end else begin
                state <= S_SQRT;
                sqrt_v <= disc_wide[39:16];
                sqrt_start <= 1;
            end

        end else if (state == S_SQRT) begin
            if (sqrt_done) begin
                // t = (-b - sqrt(disc)) / a
                state <= S_DIV;
                div_a <= -b - sqrt_root;
                div_b <= a;
                div_start <= 1;
            end

        end else if (state == S_DIV) begin
            if (div_done) begin
                state <= S_DONE;
                sect.sect <= ~div_overflow && !div_q[23] && div_q != 0;  // t > 0
            end

        end else if (state == S_DONE) begin
            state <= S_IDLE;
            done <= 1;
        end
    end
endmodule

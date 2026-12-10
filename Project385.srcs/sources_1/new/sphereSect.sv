// Ray-sphere intersection.
//
// Solves |O + tD - C|^2 = r^2 for the nearest t > 0, where
// O = ray origin, D = ray direction, C = sphere center, r = radius.
// With L = O - C, a = D.D, b = D.L, c = L.L - r^2:
//     t = (-b - sqrt(b^2 - a*c)) / a
// On a hit, outputs the hit point loc = O + tD and the normal nrm = loc - C
// (unit length, since r = 1), and t as t_hit.
// If far is 0, the ray origin must be outside the sphere, and the near hit is found.
// If far is 1, the origin is inside (or on) the sphere, and the far hit
// t = (-b + sqrt(b^2 - a*c)) / a is found: where the ray leaves the sphere.
// The ray must stay valid until done.
// All multiplies go through pipelined modules (fx_dot, fx_mult). b^2 is computed
// while L.L is, and the three t*D products are started on three cycles in a row.
// Signs are tested with the sign bit (x[23]) instead of comparing against 0.
// On the board, Vivado built "dot_prod >= 0" as an unsigned compare, so b = -4
// looked positive and every ray was treated as missing the sphere.

import constants::*;


// Sphere of radius 1 centered at (SPH_X, SPH_Y, SPH_Z).
module sphereSect #(
    parameter q8_16_t SPH_X = 0, SPH_Y = 0, SPH_Z = 24'h010000
) (
    input logic clk, reset,
    input logic start,
    output logic done,

    output sect_if sect,
    output q8_16_t t_hit,  // t of the hit, valid when sect.sect is 1.

    input vec3 ray_org, ray_dir,
    input logic far  // Find the exit point of a ray starting inside the sphere.
);
    localparam q8_16_t SPH_R2 = 24'h010000;  // Radius squared.

    typedef enum logic[3:0] {
        S_IDLE,
        S_DONE,

        S_DOT_A,
        S_DOT_B,
        S_DOT_C,
        S_MUL_AC,
        S_DISC,
        S_SQRT,
        S_DIV,
        S_LOC_X,
        S_LOC_Y,
        S_LOC_Z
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

    // Multiplier, for b^2 and a*c (full width), then t*D for the hit point.
    logic mult_start, mult_done;
    q8_16_t mult_a, mult_b;
    q8_16_t mult_prod;
    logic signed[47:0] mult_wide;
    fx_mult multiplier(
        .start(mult_start), .done(mult_done),
        .a(mult_a), .b(mult_b), .prod(mult_prod), .prod_wide(mult_wide),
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
    q8_16_t t;  // Distance along the ray to the hit.
    assign t_hit = t;
    // b^2 and a*c are kept full width. They can be large for far spheres,
    // but their difference is small when the ray hits.
    logic signed[47:0] b_sq, a_c, disc_wide;
    logic[1:0] loc_n;  // Hit point products received so far.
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
                org_c.x <= ray_org.x - SPH_X;
                org_c.y <= ray_org.y - SPH_Y;
                org_c.z <= ray_org.z - SPH_Z;
                dot_a <= ray_dir;
                dot_b <= ray_dir;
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
                if (!dot_prod[23] && !far) begin  // b >= 0 (sign bit, see note at top)
                    // Sphere is behind the ray.
                    state <= S_DONE;
                    sect.sect <= 0;
                end else begin
                    // Compute L.L, and b^2 at the same time on the other multiplier.
                    state <= S_DOT_C;
                    dot_a <= org_c;
                    dot_start <= 1;
                    mult_a <= dot_prod;
                    mult_b <= dot_prod;
                    mult_start <= 1;
                end
            end

        end else if (state == S_DOT_C) begin
            // b^2 is always done first (4 cycles, vs 8 for the dot product).
            if (mult_done)
                b_sq <= mult_wide;
            if (dot_done) begin
                // Compute a*c
                state <= S_MUL_AC;
                c <= dot_prod - SPH_R2;
                mult_a <= a;
                mult_b <= dot_prod - SPH_R2;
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
                // t = (-b - sqrt(disc)) / a, or (-b + sqrt(disc)) / a for the far hit.
                state <= S_DIV;
                div_a <= far ? -b + sqrt_root : -b - sqrt_root;
                div_b <= a;
                div_start <= 1;
            end

        end else if (state == S_DIV) begin
            if (div_done) begin
                if (~div_overflow && !div_q[23] && div_q != 0) begin  // t > 0
                    // Hit. Compute loc = O + tD, starting with t * Dx.
                    state <= S_LOC_X;
                    loc_n <= 0;
                    sect.sect <= 1;
                    t <= div_q;
                    mult_a <= div_q;
                    mult_b <= ray_dir.x;
                    mult_start <= 1;
                end else begin
                    state <= S_DONE;
                    sect.sect <= 0;
                end
            end

        end else if (state == S_LOC_X) begin
            // t * Dx was started last cycle. Start t * Dy now and t * Dz next
            // cycle; the multiplier takes a new start every cycle.
            state <= S_LOC_Y;
            mult_a <= t;
            mult_b <= ray_dir.y;
            mult_start <= 1;

        end else if (state == S_LOC_Y) begin
            state <= S_LOC_Z;
            mult_a <= t;
            mult_b <= ray_dir.z;
            mult_start <= 1;

        end else if (state == S_LOC_Z) begin
            // The three products come out on three cycles in a row, in order.
            if (mult_done) begin
                loc_n <= loc_n + 1;
                if (loc_n == 0)
                    sect.loc.x <= ray_org.x + mult_prod;
                else if (loc_n == 1)
                    sect.loc.y <= ray_org.y + mult_prod;
                else begin
                    sect.loc.z <= ray_org.z + mult_prod;
                    state <= S_DONE;
                end
            end

        end else if (state == S_DONE) begin
            state <= S_IDLE;
            done <= 1;
            // Normal of the unit sphere.
            sect.nrm.x <= sect.loc.x - SPH_X;
            sect.nrm.y <= sect.loc.y - SPH_Y;
            sect.nrm.z <= sect.loc.z - SPH_Z;
        end
    end
endmodule

// Refraction of a ray direction through a glass surface (Snell's law).
//
// n is the outward unit normal. If d.n < 0 the ray is entering the glass
// (eta = 1/GLASS_IOR), else it is leaving (eta = GLASS_IOR, and n is flipped
// to face the ray). d need not be unit length. With D = d.d and c = -d.n:
//     t = eta*d + (eta*c - sqrt(D - eta^2 (D - c^2))) * n
// This is the usual unit-vector formula scaled by |d|, so no divides are needed,
// and t has the same length as d.
// If the square root's input is negative (total internal reflection), it is
// taken as 0. That never happens for a ray going through a sphere.
// d and n must stay valid until done.

import constants::*;


module refractRay(
    input logic clk, reset,
    input logic start,
    output logic done,

    input vec3 d, n,
    output vec3 t
);
    typedef enum logic[3:0] {
        S_IDLE,
        S_DOT_DN,
        S_DOT_DD,
        S_MUL_CC,
        S_MUL_K,
        S_SQRT,
        S_MUL_EC,
        S_MUL_ED,
        S_MUL_MN
    } state_t;
    state_t state;

    logic dot_start, dot_done;
    vec3 dot_b;
    q8_16_t dot_prod;
    fx_dot dotter(
        .start(dot_start), .done(dot_done),
        .a(d), .b(dot_b), .prod(dot_prod),
        .*
    );

    logic mult_start, mult_done;
    q8_16_t mult_a, mult_b, mult_prod;
    fx_mult multiplier(
        .start(mult_start), .done(mult_done),
        .a(mult_a), .b(mult_b), .prod(mult_prod), .prod_wide(),
        .*
    );

    logic sqrt_start, sqrt_done;
    q8_16_t sqrt_v, sqrt_root;
    fx_sqrt rooter(
        .start(sqrt_start), .done(sqrt_done),
        .v(sqrt_v), .root(sqrt_root),
        .*
    );

    vec3 nn;                // Normal facing against the ray.
    q8_16_t eta, eta2;      // Index ratio, and its square.
    q8_16_t c, dd;          // c = -d.n (with the flipped n), dd = d.d
    q8_16_t m;              // Coefficient of n.
    q8_16_t ed;             // eta * d, current component.

    // Component i (0 = x, 1 = y, 2 = z) of d and nn, for the final loop.
    logic[1:0] i;
    q8_16_t d_i, n_i;
    always_comb begin
        case (i)
            2'd0: begin d_i = d.x; n_i = nn.x; end
            2'd1: begin d_i = d.y; n_i = nn.y; end
            default: begin d_i = d.z; n_i = nn.z; end
        endcase
    end

    always_ff @(posedge clk) begin
        done <= 0;
        dot_start <= 0;
        mult_start <= 0;
        sqrt_start <= 0;

        if (reset) begin
            state <= S_IDLE;

        end else if (state == S_IDLE) begin
            if (start) begin
                // d.n
                state <= S_DOT_DN;
                dot_b <= n;
                dot_start <= 1;
            end

        end else if (state == S_DOT_DN) begin
            if (dot_done) begin
                if (dot_prod[23]) begin
                    // d.n < 0: entering the glass.
                    c <= -dot_prod;
                    nn <= n;
                    eta <= GLASS_ETA;
                    eta2 <= GLASS_ETA2;
                end else begin
                    // Leaving the glass: flip n to face the ray.
                    c <= dot_prod;
                    nn.x <= -n.x;
                    nn.y <= -n.y;
                    nn.z <= -n.z;
                    eta <= GLASS_IOR;
                    eta2 <= GLASS_IOR2;
                end
                // d.d
                state <= S_DOT_DD;
                dot_b <= d;
                dot_start <= 1;
            end

        end else if (state == S_DOT_DD) begin
            if (dot_done) begin
                // c^2
                state <= S_MUL_CC;
                dd <= dot_prod;
                mult_a <= c;
                mult_b <= c;
                mult_start <= 1;
            end

        end else if (state == S_MUL_CC) begin
            if (mult_done) begin
                // eta^2 (D - c^2)
                state <= S_MUL_K;
                mult_a <= eta2;
                mult_b <= dd - mult_prod;
                mult_start <= 1;
            end

        end else if (state == S_MUL_K) begin
            if (mult_done) begin
                // sqrt(D - eta^2 (D - c^2)). fx_sqrt returns 0 for a negative input.
                state <= S_SQRT;
                sqrt_v <= dd - mult_prod;
                sqrt_start <= 1;
            end

        end else if (state == S_SQRT) begin
            if (sqrt_done) begin
                // eta * c
                state <= S_MUL_EC;
                mult_a <= eta;
                mult_b <= c;
                mult_start <= 1;
            end

        end else if (state == S_MUL_EC) begin
            if (mult_done) begin
                // m = eta*c - sqrt(...). Then per component: eta * d_i
                state <= S_MUL_ED;
                m <= mult_prod - sqrt_root;
                i <= 0;
                mult_a <= eta;
                mult_b <= d.x;
                mult_start <= 1;
            end

        end else if (state == S_MUL_ED) begin
            if (mult_done) begin
                // m * n_i
                state <= S_MUL_MN;
                ed <= mult_prod;
                mult_a <= m;
                mult_b <= n_i;
                mult_start <= 1;
            end

        end else if (state == S_MUL_MN) begin
            if (mult_done) begin
                // t_i = eta * d_i + m * n_i
                case (i)
                    2'd0: t.x <= ed + mult_prod;
                    2'd1: t.y <= ed + mult_prod;
                    default: t.z <= ed + mult_prod;
                endcase
                if (i == 2) begin
                    state <= S_IDLE;
                    done <= 1;
                end else begin
                    // Next component: eta * d_(i+1)
                    state <= S_MUL_ED;
                    i <= i + 1;
                    mult_a <= eta;
                    mult_b <= (i == 0) ? d.y : d.z;
                    mult_start <= 1;
                end
            end
        end
    end
endmodule

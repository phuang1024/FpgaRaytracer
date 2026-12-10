// Ray-plane intersection logic.

import constants::*;


// TODO hardcoded plane at Z=0 fixed size.
// For a ray O + tD: t = -Oz / Dz, and the hit point is (Ox + t*Dx, Oy + t*Dy, 0).
// The ray must stay valid until done.
module planeSect(
    input logic clk, reset,
    input logic start,
    output logic done,

    output sect_if sect,
    output q8_16_t t_hit,  // t of the hit, valid when sect.sect is 1.

    input vec3 ray_org, ray_dir
);
    typedef enum logic[2:0] {
        S_IDLE,

        S1,
        S2,
        S_MUL_X,
        S_MUL_Y,
        S3
    } state_t;
    state_t state;

    logic div_start, div_done;
    q8_16_t div_a, div_b, div_q, div_r;
    logic div_overflow;
    uint_div divider(
        .start(div_start), .done(div_done),
        .dividend(div_a), .divisor(div_b), .quotient(div_q), .remainder(div_r),
        .overflow(div_overflow),
        .*
    );

    // Multiplier, for t * Dx and t * Dy.
    logic mult_start, mult_done;
    q8_16_t mult_a, mult_b, mult_prod;
    fx_mult multiplier(
        .start(mult_start), .done(mult_done),
        .a(mult_a), .b(mult_b), .prod(mult_prod), .prod_wide(),
        .*
    );
    // Distance along ray (-Oz / Dz), registered so the multiply starts from a register.
    q8_16_t t;
    assign t_hit = t;

    always_ff @(posedge clk) begin
        done <= 0;
        div_start <= 0;
        mult_start <= 0;

        if (reset) begin
            state <= S_IDLE;

        end else if (state == S_IDLE) begin
            if (start) begin
                // Only intersects if ray is downward (sign bit of Dz).
                if (ray_dir.z[23]) begin
                    state <= S1;
                    // Initiate Oz / Dz.
                    div_a <= ray_org.z;
                    div_b <= ray_dir.z;
                    div_start <= 1;

                end else begin
                    state <= S_IDLE;
                    done <= 1;
                    sect.sect <= 0;
                end
            end

        end else if (state == S1) begin
            // Wait for divider.
            if (div_done) begin
                state <= S2;
                t <= -div_q;
            end

        end else if (state == S2) begin
            // Calculate XY intersection coords, starting with t * Dx.
            state <= S_MUL_X;
            mult_a <= t;
            mult_b <= ray_dir.x;
            mult_start <= 1;
            sect.loc.z <= 0;
            sect.nrm.x <= 0;
            sect.nrm.y <= 0;
            sect.nrm.z <= 24'h010000;

        end else if (state == S_MUL_X) begin
            if (mult_done) begin
                // t * Dy
                state <= S_MUL_Y;
                sect.loc.x <= ray_org.x + mult_prod;
                mult_a <= t;
                mult_b <= ray_dir.y;
                mult_start <= 1;
            end

        end else if (state == S_MUL_Y) begin
            if (mult_done) begin
                state <= S3;
                sect.loc.y <= ray_org.y + mult_prod;
            end

        end else if (state == S3) begin
            state <= S_IDLE;
            done <= 1;

            // Check if in bounds of plane.
            sect.sect <= (~div_overflow
                                && -24'sh050000 < sect.loc.x
                                && sect.loc.x < 24'sh050000
                                && -24'sh050000 < sect.loc.y
                                && sect.loc.y < 24'sh050000);
        end
    end
endmodule

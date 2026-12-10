// Ray-plane intersection logic.

import constants::*;


// TODO hardcoded plane at Z=0 fixed size.
module planeSect(
    input logic clk, reset,
    input logic start,
    output logic done,

    output sect_if sect,

    input vec3 primary,
    input q8_16_t cam_y,

    output logic[3:0] dbg_state  // DEBUG: current state, for the hex display.
);
    typedef enum logic[2:0] {
        S_IDLE,

        S1,
        S2,
        S_MUL,
        S3
    } state_t;
    state_t state;
    assign dbg_state = 4'(state);

    logic div_start, div_done;
    q8_16_t div_a, div_b, div_q, div_r;
    logic div_overflow;
    uint_div divider(
        .start(div_start), .done(div_done),
        .dividend(div_a), .divisor(div_b), .quotient(div_q), .remainder(div_r),
        .overflow(div_overflow),
        .*
    );

    // Multiplier, for t * Rx.
    logic mult_start, mult_done;
    q8_16_t mult_a, mult_b, mult_prod;
    fx_mult multiplier(
        .start(mult_start), .done(mult_done),
        .a(mult_a), .b(mult_b), .prod(mult_prod), .prod_wide(),
        .*
    );
    // Distance along ray (-Cz / Rz), registered so the multiply starts from a register.
    q8_16_t t;

    always @(posedge clk) begin
        done <= 0;
        div_start <= 0;
        mult_start <= 0;

        if (reset) begin
            state <= S_IDLE;

        end else if (state == S_IDLE) begin
            if (start) begin
                // Only intersects if ray is downward.
                if (primary.z < 24'sh0) begin
                    state <= S1;
                    // Initiate Cz / Rz.
                    div_a <= CAM_Z;
                    div_b <= primary.z;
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
            state <= S_MUL;

            // Calculate XY intersection coords. Y direction is 1, so Y needs no multiply.
            sect.loc.y <= t + cam_y;
            mult_a <= t;
            mult_b <= primary.x;
            mult_start <= 1;
            sect.loc.z <= 0;
            sect.nrm.x <= 0;
            sect.nrm.y <= 0;
            sect.nrm.z <= 1;

        end else if (state == S_MUL) begin
            // Wait for t * Rx.
            if (mult_done) begin
                state <= S3;
                sect.loc.x <= mult_prod + CAM_X;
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

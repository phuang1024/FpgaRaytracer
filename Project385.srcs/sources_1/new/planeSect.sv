// Ray-plane intersection logic.

import constants::*;


// TODO hardcoded plane at Z=0 fixed size.
module planeSect(
    input logic clk, reset,
    input logic start,
    output logic done,

    output sect_if sect,

    input vec3 primary,
    input q8_16_t cam_y
);
    typedef enum logic[2:0] {
        S_IDLE,

        S1,
        S2,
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

    // Tmp wire for multiplication.
    logic signed[47:0] sect_x_tmp;
    // Distance along ray (-Cz / Rz), registered so the multiply starts from a register.
    q8_16_t t;

    always @(posedge clk) begin
        done <= 0;
        div_start <= 0;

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
            state <= S3;

            // Calculate XY intersection coords.
            sect.loc.y <= t + cam_y;
            sect_x_tmp = t * primary.x;
            sect.loc.x <= sect_x_tmp[39:16] + CAM_X;
            sect.loc.z <= 0;
            sect.nrm.x <= 0;
            sect.nrm.y <= 0;
            sect.nrm.z <= 1;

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

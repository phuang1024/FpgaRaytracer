// This rendering core renders a given primary ray.
// It computes bounces and interactions with the scene.

import constants::*;


module rayRender(
    input logic clk, reset,
    input logic start,
    output logic done,

    // Primary ray to render.
    input vec3 primary,
    // Camera Y position.
    input q8_16_t cam_y,

    output logic[7:0] out_r, out_g, out_b,

    // DEBUG: {rayRender state, sphereSect state, planeSect state}, for the hex display.
    output logic[31:0] dbg
);
    typedef enum logic[2:0] {
        S_IDLE,
        S_DONE,

        SECT
    } state_t;
    state_t state;
    logic[3:0] plane_dbg, sphere_dbg;
    logic[19:0] sphere_probe;
    assign dbg = {4'(state), sphere_dbg, plane_dbg, sphere_probe};

    logic plane_sect_start, plane_sect_done;
    //divider_if plane_sect_div;
    sect_if plane_sect;
    planeSect planeSect(
        .start(plane_sect_start),
        .done(plane_sect_done),
        //.div_if(plane_sect_div),
        .sect(plane_sect),
        .dbg_state(plane_dbg),
        .*
    );

    logic sphere_sect_done;
    sect_if sphere_sect;
    sphereSect sphereSect(
        .start(plane_sect_start),
        .done(sphere_sect_done),
        .sect(sphere_sect),
        .dbg_state(sphere_dbg),
        .dbg_probe(sphere_probe),
        .*
    );

    // Intersection modules still running. Both start together.
    logic plane_busy, sphere_busy;

    always_ff @(posedge clk) begin
        done <= 0;
        plane_sect_start <= 0;

        if (reset) begin
            state <= S_IDLE;
            out_r <= 0;
            out_g <= 0;
            out_b <= 0;

        end else if (state == S_IDLE) begin
            if (start) begin
                state <= SECT;
                plane_sect_start <= 1;
                plane_busy <= 1;
                sphere_busy <= 1;
            end

        end else if (state == SECT) begin
            // Wait for both intersections.
            if (plane_sect_done)
                plane_busy <= 0;
            if (sphere_sect_done)
                sphere_busy <= 0;
            if (!plane_busy && !sphere_busy)
                state <= S_DONE;

        end else if (state == S_DONE) begin
            state <= S_IDLE;
            done <= 1;

            // Flat green sphere, else checkerboard texture.
            // The sphere sits on the floor, so if a ray hits both, the sphere is closer.
            out_r <= 0;
            out_g <= 0;
            out_b <= 0;
            if (sphere_sect.sect) begin
                out_g <= 255;
            end else if (plane_sect.sect) begin
                if (plane_sect.loc.x[16] ^ plane_sect.loc.y[16])
                    out_r <= 255;
                else
                    out_b <= 255;
            end
        end
    end
endmodule

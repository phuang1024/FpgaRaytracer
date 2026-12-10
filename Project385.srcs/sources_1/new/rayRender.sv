// This rendering core renders a given primary ray.
// It computes bounces and interactions with the scene.
//
// The sphere is a perfect mirror. A ray that hits it is reflected once,
// r = d - 2(d.n)n, and traced again from the hit point against the plane.
// The pixel takes the color of whatever the last ray hits: the checkerboard
// plane, lit by planeShade (ambient + point light, with the sphere's shadow),
// or black for the void.

import constants::*;


module rayRender(
    input logic clk, reset,
    input logic start,
    output logic done,

    // Primary ray to render.
    input vec3 primary,
    // Camera Y position.
    input q8_16_t cam_y,

    output logic[7:0] out_r, out_g, out_b
);
    typedef enum logic[3:0] {
        S_IDLE,
        S_DONE,

        SECT,
        REFLECT_DOT,
        REFLECT_X,
        REFLECT_Y,
        REFLECT_Z,
        BOUNCE,
        SHADE
    } state_t;
    state_t state;

    // Current ray. Held in registers while the intersection modules run.
    vec3 ray_org, ray_dir;

    logic plane_start, plane_sect_done;
    sect_if plane_sect;
    planeSect planeSect(
        .start(plane_start),
        .done(plane_sect_done),
        .sect(plane_sect),
        .*
    );

    logic sphere_start, sphere_sect_done;
    sect_if sphere_sect;
    sphereSect sphereSect(
        .start(sphere_start),
        .done(sphere_sect_done),
        .sect(sphere_sect),
        .t_hit(),
        .*
    );

    // Lighting of the plane hit point.
    logic shade_start, shade_done;
    logic[7:0] shade_level;
    planeShade shader(
        .start(shade_start), .done(shade_done),
        .loc(plane_sect.loc), .level(shade_level),
        .*
    );

    // Reflection math: d.n, then (2 d.n) * n one component at a time.
    logic dot_start, dot_done;
    q8_16_t dot_prod;
    fx_dot dotter(
        .start(dot_start), .done(dot_done),
        .a(ray_dir), .b(sphere_sect.nrm), .prod(dot_prod),
        .*
    );

    logic mult_start, mult_done;
    q8_16_t mult_a, mult_b, mult_prod;
    fx_mult multiplier(
        .start(mult_start), .done(mult_done),
        .a(mult_a), .b(mult_b), .prod(mult_prod), .prod_wide(),
        .*
    );

    // Intersection modules still running.
    logic plane_busy, sphere_busy;

    always_ff @(posedge clk) begin
        done <= 0;
        plane_start <= 0;
        sphere_start <= 0;
        dot_start <= 0;
        mult_start <= 0;
        shade_start <= 0;

        if (reset) begin
            state <= S_IDLE;
            out_r <= 0;
            out_g <= 0;
            out_b <= 0;

        end else if (state == S_IDLE) begin
            if (start) begin
                // Primary ray from the camera, against both objects.
                state <= SECT;
                ray_org.x <= CAM_X;
                ray_org.y <= cam_y;
                ray_org.z <= CAM_Z;
                ray_dir <= primary;
                plane_start <= 1;
                sphere_start <= 1;
                plane_busy <= 1;
                sphere_busy <= 1;
            end

        end else if (state == SECT) begin
            // Wait for both intersections.
            if (plane_sect_done)
                plane_busy <= 0;
            if (sphere_sect_done)
                sphere_busy <= 0;
            if (!plane_busy && !sphere_busy) begin
                // The sphere sits on the floor, so if a ray hits both, the sphere is closer.
                if (sphere_sect.sect) begin
                    // Mirror: compute d.n
                    state <= REFLECT_DOT;
                    dot_start <= 1;
                end else if (plane_sect.sect) begin
                    state <= SHADE;
                    shade_start <= 1;
                end else begin
                    state <= S_DONE;
                end
            end

        end else if (state == REFLECT_DOT) begin
            if (dot_done) begin
                // 2(d.n) * nx. Doubling is a shift; mult_a keeps 2(d.n) for all three.
                state <= REFLECT_X;
                mult_a <= {dot_prod[22:0], 1'b0};
                mult_b <= sphere_sect.nrm.x;
                mult_start <= 1;
            end

        end else if (state == REFLECT_X) begin
            if (mult_done) begin
                state <= REFLECT_Y;
                ray_dir.x <= ray_dir.x - mult_prod;
                mult_b <= sphere_sect.nrm.y;
                mult_start <= 1;
            end

        end else if (state == REFLECT_Y) begin
            if (mult_done) begin
                state <= REFLECT_Z;
                ray_dir.y <= ray_dir.y - mult_prod;
                mult_b <= sphere_sect.nrm.z;
                mult_start <= 1;
            end

        end else if (state == REFLECT_Z) begin
            if (mult_done) begin
                // Bounce: trace the reflected ray from the hit point against the plane.
                state <= BOUNCE;
                ray_dir.z <= ray_dir.z - mult_prod;
                ray_org <= sphere_sect.loc;
                plane_start <= 1;
            end

        end else if (state == BOUNCE) begin
            if (plane_sect_done) begin
                if (plane_sect.sect) begin
                    state <= SHADE;
                    shade_start <= 1;
                end else begin
                    state <= S_DONE;
                end
            end

        end else if (state == SHADE) begin
            if (shade_done)
                state <= S_DONE;

        end else if (state == S_DONE) begin
            state <= S_IDLE;
            done <= 1;

            // Shaded checkerboard where the (last) ray hits the plane, else black.
            out_r <= 0;
            out_g <= 0;
            out_b <= 0;
            if (plane_sect.sect) begin
                if (plane_sect.loc.x[16] ^ plane_sect.loc.y[16])
                    out_r <= shade_level;
                else
                    out_b <= shade_level;
            end
        end
    end
endmodule

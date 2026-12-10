// This rendering core renders a given primary ray.
// It computes bounces and interactions with the scene.
//
// The sphere is glass (or a perfect mirror, see SPHERE_GLASS in constants):
// - Glass: the ray is refracted into the sphere, traced to where it leaves,
//   and refracted out again. A little white (GLASS_ALBEDO) is mixed in.
// - Mirror: the ray is reflected once, r = d - 2(d.n)n.
// Either way, the new ray is then traced against the plane. The pixel takes the
// color of whatever the last ray hits: the checkerboard plane, lit by planeShade
// (ambient + point light, with the sphere's shadow), or black for the void.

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
        REFLECT,
        REFRACT_IN,
        GLASS_SECT,
        REFRACT_OUT,
        BOUNCE,
        SHADE
    } state_t;
    state_t state;

    // Current ray. Held in registers while the intersection modules run.
    vec3 ray_org, ray_dir;
    // The ray went through the glass sphere (mix in its albedo).
    logic through_glass;

    logic plane_start, plane_sect_done;
    sect_if plane_sect;
    planeSect planeSect(
        .start(plane_start),
        .done(plane_sect_done),
        .sect(plane_sect),
        .*
    );

    logic sphere_start, sphere_sect_done;
    logic sphere_far;  // Trace from inside the sphere to where the ray leaves it.
    sect_if sphere_sect;
    sphereSect sphereSect(
        .start(sphere_start),
        .done(sphere_sect_done),
        .sect(sphere_sect),
        .t_hit(),
        .far(sphere_far),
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

    // Mirror material.
    logic reflect_start, reflect_done;
    vec3 reflect_dir;
    reflectRay reflector(
        .start(reflect_start), .done(reflect_done),
        .d(ray_dir), .n(sphere_sect.nrm), .r(reflect_dir),
        .*
    );

    // Glass material.
    logic refract_start, refract_done;
    vec3 refract_dir;
    refractRay refractor(
        .start(refract_start), .done(refract_done),
        .d(ray_dir), .n(sphere_sect.nrm), .t(refract_dir),
        .*
    );

    // Intersection modules still running.
    logic plane_busy, sphere_busy;

    // Pixel color before the glass albedo.
    logic[7:0] base_r, base_b;
    always_comb begin
        base_r = 0;
        base_b = 0;
        if (plane_sect.sect) begin
            if (plane_sect.loc.x[16] ^ plane_sect.loc.y[16])
                base_r = shade_level;
            else
                base_b = shade_level;
        end
    end

    // Glass albedo: color * 7/8 + white * 1/8.
    function automatic logic[7:0] glass_mix(input logic[7:0] color);
        return color - (color >> 3) + 8'd32;
    endfunction

    always_ff @(posedge clk) begin
        done <= 0;
        plane_start <= 0;
        sphere_start <= 0;
        shade_start <= 0;
        reflect_start <= 0;
        refract_start <= 0;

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
                through_glass <= 0;
                sphere_far <= 0;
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
                if (sphere_sect.sect && SPHERE_GLASS) begin
                    state <= REFRACT_IN;
                    refract_start <= 1;
                end else if (sphere_sect.sect) begin
                    state <= REFLECT;
                    reflect_start <= 1;
                end else if (plane_sect.sect) begin
                    state <= SHADE;
                    shade_start <= 1;
                end else begin
                    state <= S_DONE;
                end
            end

        end else if (state == REFLECT) begin
            if (reflect_done) begin
                // Bounce: trace the reflected ray from the hit point against the plane.
                state <= BOUNCE;
                ray_org <= sphere_sect.loc;
                ray_dir <= reflect_dir;
                plane_start <= 1;
            end

        end else if (state == REFRACT_IN) begin
            if (refract_done) begin
                // Trace the refracted ray inside the sphere to where it leaves.
                state <= GLASS_SECT;
                ray_org <= sphere_sect.loc;
                ray_dir <= refract_dir;
                through_glass <= 1;
                sphere_far <= 1;
                sphere_start <= 1;
            end

        end else if (state == GLASS_SECT) begin
            if (sphere_sect_done) begin
                // Refract out at the exit point.
                state <= REFRACT_OUT;
                refract_start <= 1;
            end

        end else if (state == REFRACT_OUT) begin
            if (refract_done) begin
                // Trace the ray leaving the glass against the plane.
                state <= BOUNCE;
                ray_org <= sphere_sect.loc;
                ray_dir <= refract_dir;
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
            if (through_glass) begin
                out_r <= glass_mix(base_r);
                out_g <= glass_mix(8'd0);
                out_b <= glass_mix(base_b);
            end else begin
                out_r <= base_r;
                out_g <= 0;
                out_b <= base_b;
            end
        end
    end
endmodule

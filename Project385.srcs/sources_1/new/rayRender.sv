// This rendering core renders a given primary ray.
// It computes bounces and interactions with the scene.
//
// The ray is traced against the plane and every sphere, and the closest hit
// decides what happens next:
// - Plane: diffuse checkerboard, lit by surfaceShade.
// - Diffuse sphere: solid green, lit by surfaceShade.
// - Mesh (the cube): white, lit by surfaceShade.
// - Mirror sphere: reflected, r = d - 2(d.n)n, and traced again. The pixel
//   gets a gold metal tint (metal_mix), so the sphere stands out from the void.
// - Glass sphere: refracted in, traced to where it leaves the sphere, refracted
//   out, and traced again. A little white (glass albedo) is mixed into the pixel.
// - Nothing: black (the void).
// After MAX_BOUNCES reflections or glass passes, the pixel is black.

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

        TRACE,
        HIT,
        REFLECT,
        REFRACT_IN,
        GLASS_SECT,
        REFRACT_OUT,
        SHADE
    } state_t;
    state_t state;

    // Current ray. Held in registers while the intersection modules run.
    vec3 ray_org, ray_dir;
    logic[2:0] bounces;     // Reflections and glass passes so far.
    logic through_glass;    // The ray went through glass (mix in its albedo).
    logic off_metal;        // The ray reflected off the mirror (mix in the metal tint).

    // Closest hit, and what was hit.
    sect_if hit;
    logic hit_plane;
    logic hit_mesh;
    logic[1:0] hit_id;      // Sphere id, if not the plane.

    logic plane_start, plane_done;
    sect_if plane_sect;
    q8_16_t plane_t;
    planeSect planeSect(
        .start(plane_start),
        .done(plane_done),
        .sect(plane_sect),
        .t_hit(plane_t),
        .*
    );

    logic spheres_start, spheres_done;
    logic spheres_far;      // Trace from inside sphere hit_id to where the ray leaves it.
    sect_if spheres_sect;
    q8_16_t spheres_t;
    logic[1:0] spheres_id;
    spheresSect spheres(
        .start(spheres_start),
        .done(spheres_done),
        .far(spheres_far), .far_id(hit_id),
        .sect(spheres_sect),
        .t_hit(spheres_t),
        .id(spheres_id),
        .*
    );

    // Lighting of the hit point.
    logic shade_start, shade_done;
    logic[7:0] shade_level;
    logic shade_mesh_start;
    vec3 shadow_org, shadow_dir;
    surfaceShade shader(
        .start(shade_start), .done(shade_done),
        .loc(hit.loc), .nrm(hit.nrm), .level(shade_level),
        .mesh_start(shade_mesh_start),
        .shadow_org(shadow_org), .shadow_dir(shadow_dir),
        .mesh_done(mesh_done), .mesh_hit(mesh_sect.sect),
        .*
    );

    // Triangle mesh. One meshSect is shared: TRACE uses it for the ray, and
    // SHADE (surfaceShade) for the shadow ray. The two never run at the same time.
    logic mesh_start, mesh_done;
    logic trace_mesh_start;
    logic mesh_shadow;
    sect_if mesh_sect;
    q8_16_t mesh_t;
    assign mesh_shadow = state == SHADE;
    assign mesh_start = MESH_ON && (trace_mesh_start || shade_mesh_start);
    meshSect mesh(
        .start(mesh_start), .done(mesh_done),
        .ray_org(mesh_shadow ? shadow_org : ray_org),
        .ray_dir(mesh_shadow ? shadow_dir : ray_dir),
        .shadow(mesh_shadow),
        .sect(mesh_sect), .t_hit(mesh_t),
        .clk(clk), .reset(reset)
    );

    // Mirror material.
    logic reflect_start, reflect_done;
    vec3 reflect_dir;
    reflectRay reflector(
        .start(reflect_start), .done(reflect_done),
        .d(ray_dir), .n(hit.nrm), .r(reflect_dir),
        .*
    );

    // Glass material.
    logic refract_start, refract_done;
    vec3 refract_dir;
    refractRay refractor(
        .start(refract_start), .done(refract_done),
        .d(ray_dir), .n(hit.nrm), .t(refract_dir),
        .*
    );

    // Intersection modules still running.
    logic plane_busy, spheres_busy, mesh_busy;

    // Closer of the sphere and plane hits, to compare with the mesh.
    logic sphere_first, near_sect;
    q8_16_t near_t;
    assign sphere_first = spheres_sect.sect && (!plane_sect.sect
                          || unsigned'(spheres_t) < unsigned'(plane_t));
    assign near_sect = spheres_sect.sect || plane_sect.sect;
    assign near_t = sphere_first ? spheres_t : plane_t;

    // Pixel color before the glass albedo.
    logic[7:0] base_r, base_g, base_b;
    always_comb begin
        base_r = 0;
        base_g = 0;
        base_b = 0;
        if (hit.sect && hit_plane) begin
            // Checkerboard.
            if (hit.loc.x[16] ^ hit.loc.y[16])
                base_r = shade_level;
            else
                base_b = shade_level;
        end else if (hit.sect && hit_mesh) begin
            // White cube.
            base_r = shade_level;
            base_g = shade_level;
            base_b = shade_level;
        end else if (hit.sect) begin
            // Diffuse sphere. (Mirror and glass never end a ray.)
            base_g = shade_level;
        end
    end

    // Glass albedo: color * 7/8 + white * 1/8.
    function automatic logic[7:0] glass_mix(input logic[7:0] color);
        return color - (color >> 3) + 8'd32;
    endfunction

    // Metal tint (gold): each channel is scaled down by a shift-and-add fraction
    // and gets a small base color, so even a reflection of the black void shows
    // up as dark gold. Max values 239, 199, 143, so nothing overflows.
    function automatic logic[7:0] metal_r(input logic[7:0] c);  // c * 3/4 + 48
        return c - (c >> 2) + 8'd48;
    endfunction
    function automatic logic[7:0] metal_g(input logic[7:0] c);  // c * 5/8 + 40
        return (c >> 1) + (c >> 3) + 8'd40;
    endfunction
    function automatic logic[7:0] metal_b(input logic[7:0] c);  // c * 1/2 + 16
        return (c >> 1) + 8'd16;
    endfunction

    // Pixel color with the metal tint, then the glass albedo, if the ray met them.
    logic[7:0] metal_r_c, metal_g_c, metal_b_c;
    assign metal_r_c = off_metal ? metal_r(base_r) : base_r;
    assign metal_g_c = off_metal ? metal_g(base_g) : base_g;
    assign metal_b_c = off_metal ? metal_b(base_b) : base_b;

    always_ff @(posedge clk) begin
        done <= 0;
        plane_start <= 0;
        spheres_start <= 0;
        trace_mesh_start <= 0;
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
                // Primary ray from the camera.
                state <= TRACE;
                ray_org.x <= CAM_X;
                ray_org.y <= cam_y;
                ray_org.z <= CAM_Z;
                ray_dir <= primary;
                bounces <= 0;
                through_glass <= 0;
                off_metal <= 0;
                spheres_far <= 0;
                plane_start <= 1;
                spheres_start <= 1;
                trace_mesh_start <= 1;
                plane_busy <= 1;
                spheres_busy <= 1;
                mesh_busy <= MESH_ON;
            end

        end else if (state == TRACE) begin
            // Wait for the plane and the spheres.
            if (plane_done)
                plane_busy <= 0;
            if (spheres_done)
                spheres_busy <= 0;
            if (mesh_done)
                mesh_busy <= 0;
            if (!plane_busy && !spheres_busy && !mesh_busy) begin
                // Closest hit. Every t of a hit is positive, so an unsigned compare is safe.
                state <= HIT;
                hit_mesh <= 0;
                if (mesh_sect.sect && (!near_sect || unsigned'(mesh_t) < unsigned'(near_t))) begin
                    hit <= mesh_sect;
                    hit_plane <= 0;
                    hit_mesh <= 1;
                end else if (sphere_first) begin
                    hit <= spheres_sect;
                    hit_plane <= 0;
                    hit_id <= spheres_id;
                end else begin
                    hit <= plane_sect;
                    hit_plane <= 1;
                end
            end

        end else if (state == HIT) begin
            if (!hit.sect) begin
                // The void.
                state <= S_DONE;
            end else if (hit_plane || hit_mesh || hit_id == DIFFUSE_ID) begin
                state <= SHADE;
                shade_start <= 1;
            end else if (bounces == 3'(MAX_BOUNCES)) begin
                // Too many bounces: give up, black.
                state <= S_DONE;
                hit.sect <= 0;
            end else if (hit_id == MIRROR_ID) begin
                state <= REFLECT;
                reflect_start <= 1;
            end else begin
                state <= REFRACT_IN;
                refract_start <= 1;
            end

        end else if (state == REFLECT) begin
            if (reflect_done) begin
                // Trace the reflected ray from the hit point.
                state <= TRACE;
                ray_org <= hit.loc;
                ray_dir <= reflect_dir;
                bounces <= bounces + 1;
                off_metal <= 1;
                plane_start <= 1;
                spheres_start <= 1;
                trace_mesh_start <= 1;
                plane_busy <= 1;
                spheres_busy <= 1;
                mesh_busy <= MESH_ON;
            end

        end else if (state == REFRACT_IN) begin
            if (refract_done) begin
                // Trace the refracted ray inside the sphere to where it leaves.
                state <= GLASS_SECT;
                ray_org <= hit.loc;
                ray_dir <= refract_dir;
                through_glass <= 1;
                spheres_far <= 1;
                spheres_start <= 1;
            end

        end else if (state == GLASS_SECT) begin
            if (spheres_done) begin
                // Refract out at the exit point.
                state <= REFRACT_OUT;
                hit <= spheres_sect;
                spheres_far <= 0;
                refract_start <= 1;
            end

        end else if (state == REFRACT_OUT) begin
            if (refract_done) begin
                // Trace the ray leaving the glass.
                state <= TRACE;
                ray_org <= hit.loc;
                ray_dir <= refract_dir;
                bounces <= bounces + 1;
                plane_start <= 1;
                spheres_start <= 1;
                trace_mesh_start <= 1;
                plane_busy <= 1;
                spheres_busy <= 1;
                mesh_busy <= MESH_ON;
            end

        end else if (state == SHADE) begin
            if (shade_done)
                state <= S_DONE;

        end else if (state == S_DONE) begin
            state <= S_IDLE;
            done <= 1;
            if (through_glass) begin
                out_r <= glass_mix(metal_r_c);
                out_g <= glass_mix(metal_g_c);
                out_b <= glass_mix(metal_b_c);
            end else begin
                out_r <= metal_r_c;
                out_g <= metal_g_c;
                out_b <= metal_b_c;
            end
        end
    end
endmodule

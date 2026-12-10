// Diffuse shading of a surface point, with shadows from the spheres and the mesh.
//
// level = AMBIENT + (1 - AMBIENT) * cos(angle to light), or just AMBIENT in shadow.
// With l = LIGHT - loc and the unit normal n: cos = l.n / |l|, and 0 if the
// surface faces away from the light.
// AMBIENT is 0.25, so (1 - AMBIENT) * cos = cos - cos/4, a shift instead of a multiply.
//
// Shadow: a ray from loc toward the light (direction l/2, to keep the sphere math
// in range) is tested against the spheres and the mesh. It is blocked if it hits
// before the light, at t < 2. The light math and the shadow tests run in parallel.
// The mesh test uses the rayRender core's meshSect (shared, to save multipliers):
// this module asks for it with mesh_start and gives it the shadow ray.
// loc and nrm must stay valid until done.

import constants::*;


module surfaceShade(
    input logic clk, reset,
    input logic start,
    output logic done,

    input vec3 loc, nrm,         // Surface point and its unit normal.
    output logic[7:0] level,     // Brightness, 0-255.

    // Shadow test against the mesh, run by the shared meshSect in shadow mode.
    output logic mesh_start,
    output vec3 shadow_org, shadow_dir,
    input logic mesh_done, mesh_hit
);
    typedef enum logic[2:0] {
        S_IDLE,
        S_START,
        S_LEN_DOT,
        S_LEN_SQRT,
        S_LN_DOT,
        S_COS_DIV,
        S_WAIT_SHADOW
    } state_t;
    state_t state;

    // Vector to the light, and half of it (arithmetic shift) for the shadow ray.
    vec3 l, l_half;
    assign l_half.x = {l.x[23], l.x[23:1]};
    assign l_half.y = {l.y[23], l.y[23:1]};
    assign l_half.z = {l.z[23], l.z[23:1]};
    assign shadow_org = loc;
    assign shadow_dir = l_half;

    // |l| = sqrt(l.l), then l.n
    logic dot_start, dot_done;
    vec3 dot_b;
    q8_16_t dot_prod;
    fx_dot dotter(
        .start(dot_start), .done(dot_done),
        .a(l), .b(dot_b), .prod(dot_prod),
        .*
    );

    logic sqrt_start, sqrt_done;
    q8_16_t sqrt_v, sqrt_root;
    fx_sqrt rooter(
        .start(sqrt_start), .done(sqrt_done),
        .v(sqrt_v), .root(sqrt_root),
        .*
    );

    // cos = l.n / |l|
    logic div_start, div_done;
    q8_16_t div_a, div_b, div_q, div_r;
    logic div_overflow;
    uint_div divider(
        .start(div_start), .done(div_done),
        .dividend(div_a), .divisor(div_b), .quotient(div_q), .remainder(div_r),
        .overflow(div_overflow),
        .*
    );

    // Shadow ray against the spheres.
    logic shadow_start, shadow_done;
    sect_if shadow_sect;
    q8_16_t shadow_dist;
    spheresSect shadowSect(
        .start(shadow_start), .done(shadow_done),
        .ray_org(loc), .ray_dir(l_half), .far(1'b0), .far_id(2'd0),
        .sect(shadow_sect), .t_hit(shadow_dist), .id(),
        .*
    );

    logic shadow_busy;  // Sphere shadow test still running.
    logic mesh_busy;    // Mesh shadow test still running.
    logic sphere_shadow, mesh_shadow;
    logic shadowed;     // Light is blocked by a sphere or the mesh.
    assign shadowed = sphere_shadow || mesh_shadow;
    q8_16_t cosine, diffuse, brightness;
    assign diffuse = shadowed ? 24'h0 : cosine - {2'b0, cosine[23:2]};
    assign brightness = AMBIENT + diffuse;

    always_ff @(posedge clk) begin
        done <= 0;
        dot_start <= 0;
        sqrt_start <= 0;
        div_start <= 0;
        shadow_start <= 0;
        mesh_start <= 0;

        if (reset) begin
            state <= S_IDLE;
            shadow_busy <= 0;
            mesh_busy <= 0;
            mesh_shadow <= 0;

        end else begin
            // The shadow test finishes on its own; just record the result.
            if (shadow_done) begin
                shadow_busy <= 0;
                // Blocked if it hits before the light (t < 2, i.e. no bits above bit 16).
                sphere_shadow <= shadow_sect.sect && shadow_dist[23:17] == 0;
            end
            if (mesh_done && mesh_busy) begin
                mesh_busy <= 0;
                mesh_shadow <= mesh_hit;
            end

            if (state == S_IDLE) begin
                if (start) begin
                    state <= S_START;
                    l.x <= LIGHT_X - loc.x;
                    l.y <= LIGHT_Y - loc.y;
                    l.z <= LIGHT_Z - loc.z;
                end

            end else if (state == S_START) begin
                // l is ready. Start l.l and the shadow test.
                state <= S_LEN_DOT;
                dot_b <= l;
                dot_start <= 1;
                shadow_start <= 1;
                shadow_busy <= 1;
                mesh_start <= MESH_ON;
                mesh_busy <= MESH_ON;

            end else if (state == S_LEN_DOT) begin
                if (dot_done) begin
                    state <= S_LEN_SQRT;
                    sqrt_v <= dot_prod;
                    sqrt_start <= 1;
                end

            end else if (state == S_LEN_SQRT) begin
                if (sqrt_done) begin
                    // l.n
                    state <= S_LN_DOT;
                    dot_b <= nrm;
                    dot_start <= 1;
                end

            end else if (state == S_LN_DOT) begin
                if (dot_done) begin
                    if (dot_prod[23] || dot_prod == 0) begin
                        // Facing away from the light.
                        state <= S_WAIT_SHADOW;
                        cosine <= 0;
                    end else begin
                        state <= S_COS_DIV;
                        div_a <= dot_prod;
                        div_b <= sqrt_root;
                        div_start <= 1;
                    end
                end

            end else if (state == S_COS_DIV) begin
                if (div_done) begin
                    state <= S_WAIT_SHADOW;
                    cosine <= div_q;
                end

            end else if (state == S_WAIT_SHADOW) begin
                if (!shadow_busy && !mesh_busy) begin
                    state <= S_IDLE;
                    done <= 1;
                    // Scale 0-1.0 to 0-255, saturating at 1.0.
                    level <= brightness[16] ? 8'd255 : brightness[15:8];
                end
            end
        end
    end
endmodule

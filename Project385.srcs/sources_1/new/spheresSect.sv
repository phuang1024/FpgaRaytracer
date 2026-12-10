// Intersection of a ray with all the spheres in the scene (see constants).
//
// The spheres are tested in parallel, and the closest hit is returned with its
// sphere id. If far is 1, the ray starts inside sphere far_id, and the result is
// where it leaves that sphere (the other spheres are ignored: a ray inside a
// sphere always leaves it before reaching another one).
// The ray must stay valid until done.

import constants::*;


module spheresSect(
    input logic clk, reset,
    input logic start,
    output logic done,

    input vec3 ray_org, ray_dir,
    input logic far,
    input logic[1:0] far_id,

    output sect_if sect,
    output q8_16_t t_hit,
    output logic[1:0] id
);
    logic[NUM_SPHERES-1:0] sph_done, sph_far, busy;
    sect_if sph_sect[NUM_SPHERES];
    q8_16_t sph_t[NUM_SPHERES];

    assign sph_far[0] = far && far_id == 0;
    assign sph_far[1] = far && far_id == 1;
    assign sph_far[2] = far && far_id == 2;

    sphereSect #(.SPH_X(SPH0_X), .SPH_Y(SPH0_Y), .SPH_Z(SPH0_Z)) sphere0(
        .start(start), .done(sph_done[0]), .sect(sph_sect[0]), .t_hit(sph_t[0]),
        .far(sph_far[0]), .*
    );
    sphereSect #(.SPH_X(SPH1_X), .SPH_Y(SPH1_Y), .SPH_Z(SPH1_Z)) sphere1(
        .start(start), .done(sph_done[1]), .sect(sph_sect[1]), .t_hit(sph_t[1]),
        .far(sph_far[1]), .*
    );
    sphereSect #(.SPH_X(SPH2_X), .SPH_Y(SPH2_Y), .SPH_Z(SPH2_Z)) sphere2(
        .start(start), .done(sph_done[2]), .sect(sph_sect[2]), .t_hit(sph_t[2]),
        .far(sph_far[2]), .*
    );

    // Closest hit. Every t of a hit is positive, so plain unsigned compares are safe.
    logic[1:0] best;
    always_comb begin
        best = 0;
        for (int i = 1; i < NUM_SPHERES; i++)
            if (sph_sect[i].sect && (!sph_sect[best].sect
                    || unsigned'(sph_t[i]) < unsigned'(sph_t[best])))
                best = 2'(i);
        if (far)
            best = far_id;
    end

    always_ff @(posedge clk) begin
        done <= 0;

        if (reset) begin
            busy <= 0;

        end else if (start) begin
            busy <= '1;

        end else if (busy != 0) begin
            // Wait for every sphere, then report the closest hit.
            busy <= busy & ~sph_done;
            if ((busy & ~sph_done) == 0) begin
                done <= 1;
                sect <= sph_sect[best];
                t_hit <= sph_t[best];
                id <= best;
            end
        end
    end
endmodule

// This module renders the entire frame.
// It samples and computes primary rays,
// and calls ray renderer cores.
//
// NUM_CORES cores work at the same time. Pixels are handed out in order: as
// soon as a core is free, it gets the next pixel. When a core finishes, its
// pixel is written out (px_done), one pixel per cycle.

import constants::*;


module sceneRender(
    input logic clk, reset,
    input logic start,
    output logic done,

    // Camera Y position.
    input q8_16_t cam_y,

    // Finished pixel, valid when px_done is 1.
    output logic[9:0] px_x, px_y,
    output logic[7:0] render_r, render_g, render_b,
    output logic px_done
);
    // Next pixel to hand out, and its primary ray.
    // During sweep, X increases, Z decreases. Y is 1.
    logic feeding;  // Pixels of this frame are left to hand out.
    logic[9:0] next_x, next_y;
    vec3 primary;
    logic[18:0] px_left;  // Pixels of this frame not yet written out.
    logic last_px;        // The last pixel was written out last cycle.

    // Primary ray of the pixel just handed out. A core reads it (and cam_y) on
    // its start cycle, one cycle after the hand-out, when primary has already
    // moved on to the next pixel.
    vec3 start_primary;

    // Ray render cores. A core reads primary (and cam_y) only on its start cycle.
    logic[NUM_CORES-1:0] core_start, core_done;
    logic[NUM_CORES-1:0] busy;     // Rendering.
    logic[NUM_CORES-1:0] finished; // Done, pixel not written out yet.
    logic[9:0] core_x[NUM_CORES], core_y[NUM_CORES];
    logic[7:0] core_r[NUM_CORES], core_g[NUM_CORES], core_b[NUM_CORES];
    genvar i;
    generate
        for (i = 0; i < NUM_CORES; i++) begin : cores
            rayRender render_core(
                .clk(clk), .reset(reset),
                .start(core_start[i]), .done(core_done[i]),
                .primary(start_primary),
                .cam_y(cam_y),
                .out_r(core_r[i]), .out_g(core_g[i]), .out_b(core_b[i])
            );
        end
    endgenerate

    // Lowest numbered free core, and lowest numbered finished core.
    logic free_any, fin_any;
    logic[$clog2(NUM_CORES)-1:0] free_i, fin_i;
    always_comb begin
        free_any = 0;
        free_i = 0;
        fin_any = 0;
        fin_i = 0;
        for (int c = NUM_CORES - 1; c >= 0; c--) begin
            if (!busy[c] && !finished[c] && !core_start[c]) begin
                free_any = 1;
                free_i = c;
            end
            if (finished[c]) begin
                fin_any = 1;
                fin_i = c;
            end
        end
    end

    always_ff @(posedge clk) begin
        px_done <= 0;
        core_start <= 0;
        // Done comes one cycle after the last pixel, as before.
        last_px <= 0;
        done <= last_px;

        if (reset) begin
            feeding <= 0;
            busy <= 0;
            finished <= 0;
            px_left <= 0;

        end else begin
            // Cores that just finished.
            busy <= (busy | core_start) & ~core_done;
            finished <= finished | core_done;

            // Frame start, once the last frame is fully written out.
            if (!feeding && px_left == 0 && start) begin
                feeding <= 1;
                px_left <= 19'(FRAME_W * FRAME_H);
                next_x <= 0;
                next_y <= 0;
                primary.x <= PRIM_MIN_X;
                primary.y <= 24'h010000;
                primary.z <= PRIM_MAX_Y;
            end

            // Hand the next pixel to a free core.
            if (feeding && free_any) begin
                core_start[free_i] <= 1;
                core_x[free_i] <= next_x;
                core_y[free_i] <= next_y;
                start_primary <= primary;

                if (next_x == FRAME_W - 1) begin
                    next_x <= 0;
                    primary.x <= PRIM_MIN_X;
                    primary.z <= primary.z - PX_ANGLE;
                    if (next_y == FRAME_H - 1)
                        feeding <= 0;
                    else
                        next_y <= next_y + 1;
                end else begin
                    next_x <= next_x + 1;
                    primary.x <= primary.x + PX_ANGLE;
                end
            end

            // Write out one finished pixel.
            if (fin_any) begin
                finished[fin_i] <= 0;
                px_done <= 1;
                px_x <= core_x[fin_i];
                px_y <= core_y[fin_i];
                render_r <= core_r[fin_i];
                render_g <= core_g[fin_i];
                render_b <= core_b[fin_i];

                // The frame is done after its last pixel.
                px_left <= px_left - 1;
                if (px_left == 1)
                    last_px <= 1;
            end
        end
    end
endmodule

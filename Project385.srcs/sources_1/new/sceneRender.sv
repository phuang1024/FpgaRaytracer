// This module renders the entire frame.
// It samples and computes primary rays,
// and calls ray renderer cores.
//
// NUM_CORES cores render neighboring pixels of a row at the same time. When all
// of them are done, their pixels are written out one per cycle (px_done), and
// the next group of pixels starts.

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
    typedef enum logic[1:0] {
        S_IDLE,
        S_WAIT_CORES,
        S_WRITE,
        S_NEXT_PX
    } state_t;
    state_t state;

    // First pixel of the current group, and its primary ray.
    // During sweep, X increases, Z decreases. Y is 1.
    logic[9:0] group_x, group_y;
    vec3 primary;

    // Ray render cores. Core i renders pixel group_x + i.
    logic cores_start;
    logic[NUM_CORES-1:0] core_done, busy;
    logic[7:0] core_r[NUM_CORES], core_g[NUM_CORES], core_b[NUM_CORES];
    genvar i;
    generate
        for (i = 0; i < NUM_CORES; i++) begin : cores
            vec3 core_primary;
            assign core_primary.x = primary.x + q8_16_t'(i * PX_ANGLE);
            assign core_primary.y = primary.y;
            assign core_primary.z = primary.z;

            rayRender render_core(
                .clk(clk), .reset(reset),
                .start(cores_start), .done(core_done[i]),
                .primary(core_primary),
                .cam_y(cam_y),
                .out_r(core_r[i]), .out_g(core_g[i]), .out_b(core_b[i])
            );
        end
    endgenerate

    // Core whose pixel is being written.
    logic[$clog2(NUM_CORES+1)-1:0] write_i;

    always_ff @(posedge clk) begin
        done <= 0;
        cores_start <= 0;
        px_done <= 0;

        if (reset) begin
            state <= S_IDLE;
            group_x <= 0;
            group_y <= 0;
            primary <= 0;
            busy <= 0;

        end else if (state == S_IDLE) begin
            if (start) begin
                group_x <= 0;
                group_y <= 0;
                primary.x <= PRIM_MIN_X;
                primary.y <= 24'h010000;
                primary.z <= PRIM_MAX_Y;

                cores_start <= 1;
                busy <= '1;
                state <= S_WAIT_CORES;
            end

        end else if (state == S_WAIT_CORES) begin
            // Wait for every core.
            busy <= busy & ~core_done;
            if ((busy & ~core_done) == 0) begin
                write_i <= 0;
                state <= S_WRITE;
            end

        end else if (state == S_WRITE) begin
            // Write one pixel per cycle.
            px_done <= 1;
            px_x <= group_x + 10'(write_i);
            px_y <= group_y;
            render_r <= core_r[write_i];
            render_g <= core_g[write_i];
            render_b <= core_b[write_i];
            write_i <= write_i + 1;
            if (write_i == NUM_CORES - 1)
                state <= S_NEXT_PX;

        end else if (state == S_NEXT_PX) begin
            cores_start <= 1;
            busy <= '1;
            state <= S_WAIT_CORES;

            if (group_x == FRAME_W - NUM_CORES) begin
                if (group_y == FRAME_H - 1) begin
                    // Done.
                    done <= 1;
                    cores_start <= 0;
                    busy <= 0;
                    state <= S_IDLE;

                end else begin
                    // Next row.
                    group_x <= 0;
                    group_y <= group_y + 1;
                    primary.x <= PRIM_MIN_X;
                    primary.z <= primary.z - PX_ANGLE;
                end

            end else begin
                // Next group in this row.
                group_x <= group_x + NUM_CORES;
                primary.x <= primary.x + q8_16_t'(NUM_CORES * PX_ANGLE);
            end
        end
    end
endmodule

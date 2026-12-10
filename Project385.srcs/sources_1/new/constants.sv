// Global constants.

package constants;
    // Fixed point 8bit int, 16bit frac.
    typedef logic signed [23:0] q8_16_t;
    
    // 3D vector.
    typedef struct packed {
        q8_16_t x, y, z;
    } vec3;

    // Intersection point and normal.
    typedef struct packed {
        logic sect;
        vec3 loc;
        vec3 nrm;
    } sect_if;


    // Dimensions of render result in pixels.
    // 640x480, the full HDMI resolution, stored in the DDR3 frame buffer.
    localparam int FRAME_W = 640,
                   FRAME_H = 480;

    // Primary ray step size for single pixel. Assume Z = 1.
    // Same field of view as the old 320x240 render (step 0x133 there).
    localparam q8_16_t PX_ANGLE = 24'h00009a;
    // Primary ray X and Y components at top left pixel location.
    localparam q8_16_t PRIM_MIN_X = PX_ANGLE * (FRAME_W / 2 - 0.5) * -1,
                       PRIM_MAX_Y = PX_ANGLE * (FRAME_H / 2 - 0.5);


    // Scene objects.
    // Cam location = (0, -3, 1).
    // Cam is facing +y.
    // CAM_Y is the starting value; the camera Y is a register in main, moved by buttons.
    localparam q8_16_t CAM_X = 0, CAM_Y = 24'hfc0000, CAM_Z = 24'h010000;
    // Camera Y movement per frame while a button is held.
    localparam q8_16_t CAM_STEP = 24'h000ccc;  // 0.05

    // Point light at (-2, -2, 4). Every plane point is within distance sqrt(128)
    // of it, so |light - point|^2 fits in Q8.16.
    localparam q8_16_t LIGHT_X = 24'hfe0000, LIGHT_Y = 24'hfe0000, LIGHT_Z = 24'h040000;
    // Ambient light level (0.25). Diffuse light adds up to 1 - AMBIENT on top.
    localparam q8_16_t AMBIENT = 24'h004000;

    // Spheres, all of radius 1, resting on the floor:
    //   0: glass at (0, 0, 1)
    //   1: mirror at (-2, 2, 1)
    //   2: solid green, diffuse, at (2, 2, 1)
    localparam int NUM_SPHERES = 3;
    localparam q8_16_t SPH0_X = 24'h000000, SPH0_Y = 24'h000000, SPH0_Z = 24'h010000;
    localparam q8_16_t SPH1_X = 24'hfe0000, SPH1_Y = 24'h020000, SPH1_Z = 24'h010000;
    localparam q8_16_t SPH2_X = 24'h020000, SPH2_Y = 24'h020000, SPH2_Z = 24'h010000;
    localparam logic[1:0] GLASS_ID = 0, MIRROR_ID = 1, DIFFUSE_ID = 2;
    // Most bounces (mirror reflections and glass passes) per pixel. A ray still
    // bouncing after this many is drawn black.
    localparam int MAX_BOUNCES = 4;

    // Triangle mesh (the cube in meshData.sv, made by tools/make_cube_mesh.py).
    // 0 turns it off: no cube, no cube shadows, and meshSect is removed.
    localparam bit MESH_ON = 1;

    // Ray render cores working at the same time. Each free core takes the next
    // pixel. Each core uses about 36 DSP blocks (the 7s50 has 120), so 3 is the
    // most that fits. Set to 2 if the build runs out of DSPs or LUTs.
    localparam int NUM_CORES = 3;
    // Glass index of refraction (1.5), its inverse, and their squares.
    localparam q8_16_t GLASS_IOR = 24'h018000, GLASS_IOR2 = 24'h024000;
    localparam q8_16_t GLASS_ETA = 24'h00aaab, GLASS_ETA2 = 24'h0071c7;
endpackage

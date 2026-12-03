module fx_dot_pipe (
    input  logic   clk,
    input  logic   in_valid,
    input  vec3_t  a, b,
    output q8_16_t result,
    output logic   out_valid
);
    logic signed [47:0] px, py, pz;      // stage 1: products
    logic signed [49:0] sum;             // stage 2: sum
    logic               v1, v2;

    always_ff @(posedge clk) begin
        // Stage 1: multiply (Vivado maps these into DSP slices)
        px <= a.x * b.x;
        py <= a.y * b.y;
        pz <= a.z * b.z;
        v1 <= in_valid;

        // Stage 2: add
        sum <= px + py + pz;
        v2  <= v1;
    end

    assign result    = sum[16 +: 24];   // same bit slice as the function
    assign out_valid = v2;
endmodule
// Ray intersection with a triangle mesh (meshData.sv, a cube for now).
//
// 1. Bounding sphere: if the ray misses the sphere around the mesh, there is no
//    hit and the triangles are skipped. Most rays end here.
// 2. Each triangle in turn, with its precomputed rows Ru, Rv, Rw (see
//    tools/make_cube_mesh.py). For a point P: u = Ru.P + ku, v = Rv.P + kv,
//    w = Rw.P + kw. w is 0 on the triangle's plane and > 0 outside the mesh.
//    - den = -Rw.D. A triangle is only hit from the front (den > 0), so back
//      faces are skipped after 3 multiplies.
//    - wO = Rw.O + kw: how far the ray origin is in front. t = wO / den.
//    - u * den = uO * den + wO * uD (uO = Ru.O + ku, uD = Ru.D), same for v.
//      The hit is inside the triangle when u*den >= 0, v*den >= 0 and
//      (u + v)*den <= den. No divide is needed for this test.
//    - Only then is t = wO / den divided out and compared with the closest hit.
// 3. On a hit: loc = O + tD, and the triangle's precomputed unit normal.
//
// Shadow mode (shadow = 1): any hit with t < 2 is enough (wO < 2*den). The search
// stops there, and sect.sect is 1. loc, nrm and t_hit are not set.
//
// All multiplies go through one pipelined fx_mult. A batch of products is
// started on back-to-back cycles, and the results come back in order.
// Signs are tested with the sign bit, never by comparing against 0.
// The ray must stay valid until done.

import constants::*;
import meshData::*;


module meshSect(
    input logic clk, reset,
    input logic start,
    output logic done,

    input vec3 ray_org, ray_dir,
    input logic shadow,

    output sect_if sect,
    output q8_16_t t_hit   // t of the hit, valid when sect.sect is 1 (not in shadow mode).
);
    // Slack in the inside test, so rays through a shared edge never fall through
    // the crack between two triangles.
    localparam q8_16_t EDGE_TOL = 24'h000020;
    // A hit must be at least this far in front of the ray origin (w units).
    localparam q8_16_t W_EPS = 24'h000100;

    typedef enum logic[3:0] {
        S_IDLE,
        S_ISSUE,      // Start the products of the current batch.
        S_WAIT,       // Wait for all of them.
        S_BOUND,      // Bounding sphere: a, b, c.
        S_BOUND_DISC, // Bounding sphere: b^2 - a*c.
        S_CULL,       // den = -Rw.D, skip back faces.
        S_SUMS,       // wO, uO, uD, vO, vD.
        S_FRONT,      // wO > 0 (and t < 2 in shadow mode).
        S_UV,         // u*den, v*den
        S_UV_SUM,     // den - (u + v)*den
        S_INSIDE,     // Inside the triangle?
        S_DIV,        // t = wO / den
        S_NEXT,       // Next triangle.
        S_LOC,        // loc = O + tD
        S_DONE
    } state_t;
    state_t state, after;  // after: where to go once the batch is in.

    // Batches of products.
    typedef enum logic[2:0] {
        B_BOUND,      // 9: D.L, L.L, D.D
        B_DISC,       // 2: b*b, a*c (full width)
        B_CULL,       // 3: Rw.D
        B_MAIN,       // 15: Rw.O, Ru.O, Ru.D, Rv.O, Rv.D
        B_UV,         // 4: uO*den, wO*uD, vO*den, wO*vD
        B_LOC         // 3: t*D
    } batch_t;
    batch_t batch;
    logic[3:0] n_issue, n_recv, batch_len;

    logic mult_start, mult_done;
    q8_16_t mult_a, mult_b, mult_prod;
    logic signed[47:0] mult_wide;
    fx_mult multiplier(
        .start(mult_start), .done(mult_done),
        .a(mult_a), .b(mult_b), .prod(mult_prod), .prod_wide(mult_wide),
        .*
    );

    logic div_start, div_done;
    q8_16_t div_a, div_b, div_q, div_r;
    logic div_overflow;
    uint_div divider(
        .start(div_start), .done(div_done),
        .dividend(div_a), .divisor(div_b), .quotient(div_q), .remainder(div_r),
        .overflow(div_overflow),
        .*
    );

    // Products of the current batch, in order. res_wide keeps the full width
    // of the first two (for the bounding sphere discriminant).
    q8_16_t res[15];
    logic signed[47:0] res_wide[2];

    logic[3:0] tri_i;           // Current triangle.
    vec3 lc;                    // O - bounding sphere center.
    q8_16_t a, b, c;            // Bounding sphere quadratic.
    q8_16_t den, den_tol, w_o, u_o, u_d, v_o, v_d, u_den, v_den;
    logic best_valid;
    logic[3:0] best_i;
    q8_16_t best_t;

    // Factors of product number i of the current batch.
    function automatic q8_16_t coef(input logic[3:0] k);
        return mesh_coef(tri_i, k);
    endfunction
    function automatic q8_16_t pick(input vec3 v, input logic[1:0] j);
        return j == 0 ? v.x : (j == 1 ? v.y : v.z);
    endfunction

    q8_16_t op_a, op_b;
    logic[1:0] j3;   // n_issue mod 3
    logic[2:0] g3;   // n_issue / 3
    always_comb begin
        j3 = 2'(n_issue % 3);
        g3 = 3'(n_issue / 3);
        op_a = 0;
        op_b = 0;
        case (batch)
            B_BOUND: begin
                op_a = g3 == 1 ? pick(lc, j3) : pick(ray_dir, j3);
                op_b = g3 == 2 ? pick(ray_dir, j3) : pick(lc, j3);
            end
            B_DISC: begin
                op_a = n_issue == 0 ? b : a;
                op_b = n_issue == 0 ? b : c;
            end
            B_CULL: begin
                op_a = coef(4'(8 + j3));
                op_b = pick(ray_dir, j3);
            end
            B_MAIN: begin
                // Groups: 0 Rw.O, 1 Ru.O, 2 Ru.D, 3 Rv.O, 4 Rv.D
                case (g3)
                    0: op_a = coef(4'(8 + j3));
                    1, 2: op_a = coef(4'(j3));
                    default: op_a = coef(4'(4 + j3));
                endcase
                op_b = (g3 == 2 || g3 == 4) ? pick(ray_dir, j3) : pick(ray_org, j3);
            end
            B_UV: begin
                case (n_issue[1:0])
                    0: begin op_a = u_o; op_b = den; end
                    1: begin op_a = w_o; op_b = u_d; end
                    2: begin op_a = v_o; op_b = den; end
                    default: begin op_a = w_o; op_b = v_d; end
                endcase
            end
            default: begin  // B_LOC
                op_a = best_t;
                op_b = pick(ray_dir, j3);
            end
        endcase
    end

    // Start a batch of len products, then go to state next.
    task automatic run_batch(input batch_t bt, input logic[3:0] len, input state_t next);
        batch <= bt;
        batch_len <= len;
        n_issue <= 0;
        n_recv <= 0;
        after <= next;
        state <= S_ISSUE;
    endtask

    // Sums of each group of 3 products (dot products), added up as the products
    // come out, one add per cycle.
    q8_16_t acc[5];
    q8_16_t sum3_0, sum3_1, sum3_2, sum3_3, sum3_4;
    assign sum3_0 = acc[0];
    assign sum3_1 = acc[1];
    assign sum3_2 = acc[2];
    assign sum3_3 = acc[3];
    assign sum3_4 = acc[4];
    logic[2:0] recv_g;  // n_recv / 3
    logic[1:0] recv_j;  // n_recv mod 3
    assign recv_g = 3'(n_recv / 3);
    assign recv_j = 2'(n_recv % 3);

    q8_16_t c_new;
    assign c_new = sum3_1 - MESH_R2;

    logic signed[47:0] disc_wide;
    assign disc_wide = res_wide[0] - res_wide[1];

    // Inside test values.
    q8_16_t w_front, u_den_tol, v_den_tol;
    assign w_front = w_o - W_EPS;          // > 0 when the plane is in front
    assign u_den_tol = u_den + EDGE_TOL;   // >= 0 when u >= 0
    assign v_den_tol = v_den + EDGE_TOL;
    logic signed[24:0] uv_slack, w_slack;  // uv_slack >= 0 when u + v <= 1 (registered in S_UV_SUM)
    assign w_slack = 25'({den, 1'b0}) - 25'(w_o);                           // > 0 when t < 2

    always_ff @(posedge clk) begin
        done <= 0;
        mult_start <= 0;
        div_start <= 0;

        if (reset) begin
            state <= S_IDLE;
            sect.sect <= 0;

        end else begin
            // Collect products as they come out (in issue order).
            if (mult_done) begin
                res[n_recv] <= mult_prod;
                acc[recv_g] <= (recv_j == 0) ? mult_prod : acc[recv_g] + mult_prod;
                if (n_recv < 2)
                    res_wide[n_recv[0]] <= mult_wide;
                n_recv <= n_recv + 1;
            end

            case (state)
                S_IDLE: begin
                    if (start) begin
                        lc.x <= ray_org.x - MESH_CX;
                        lc.y <= ray_org.y - MESH_CY;
                        lc.z <= ray_org.z - MESH_CZ;
                        sect.sect <= 0;
                        best_valid <= 0;
                        tri_i <= 0;
                        run_batch(B_BOUND, 9, S_BOUND);
                    end
                end

                S_ISSUE: begin
                    mult_a <= op_a;
                    mult_b <= op_b;
                    mult_start <= 1;
                    n_issue <= n_issue + 1;
                    if (n_issue == batch_len - 1)
                        state <= S_WAIT;
                end

                S_WAIT: begin
                    if (n_recv == batch_len)
                        state <= after;
                end

                S_BOUND: begin
                    // b = D.L, c = L.L - r^2, a = D.D
                    b <= sum3_0;
                    c <= c_new;
                    a <= sum3_2;
                    if (!sum3_0[23] && !c_new[23] && c_new != 0)
                        // Origin outside the sphere, heading away: miss.
                        state <= S_DONE;
                    else
                        run_batch(B_DISC, 2, S_BOUND_DISC);
                end

                S_BOUND_DISC: begin
                    if (disc_wide[47] && !c[23])
                        // Misses the bounding sphere (an origin inside always "hits").
                        state <= S_DONE;
                    else
                        run_batch(B_CULL, 3, S_CULL);
                end

                S_CULL: begin
                    // den = -Rw.D must be > 0 (front face).
                    den <= -sum3_0;
                    den_tol <= EDGE_TOL - sum3_0;
                    if (!sum3_0[23] || sum3_0 == 0)
                        state <= S_NEXT;
                    else
                        run_batch(B_MAIN, 15, S_SUMS);
                end

                S_SUMS: begin
                    w_o <= sum3_0 + mesh_coef(tri_i, 11);
                    u_o <= sum3_1 + mesh_coef(tri_i, 3);
                    u_d <= sum3_2;
                    v_o <= sum3_3 + mesh_coef(tri_i, 7);
                    v_d <= sum3_4;
                    state <= S_FRONT;
                end

                S_FRONT: begin
                    // The plane must be in front: wO > W_EPS. In shadow mode it
                    // must also be before the light: wO < 2*den.
                    if (w_front[23] || w_front == 0)
                        state <= S_NEXT;
                    else if (shadow && (w_slack[24] || w_slack == 0))
                        state <= S_NEXT;
                    else
                        run_batch(B_UV, 4, S_UV);
                end

                S_UV: begin
                    u_den <= res[0] + res[1];
                    v_den <= res[2] + res[3];
                    state <= S_UV_SUM;
                end

                S_UV_SUM: begin
                    uv_slack <= 25'(den_tol) - 25'(u_den) - 25'(v_den);
                    state <= S_INSIDE;
                end

                S_INSIDE: begin
                    // u >= 0, v >= 0, u + v <= 1 (all times den, with EDGE_TOL slack).
                    if (u_den_tol[23] || v_den_tol[23] || uv_slack[24]) begin
                        state <= S_NEXT;     // Outside the triangle.
                    end else if (shadow) begin
                        sect.sect <= 1;      // Light is blocked.
                        state <= S_DONE;
                    end else begin
                        state <= S_DIV;
                        div_a <= w_o;
                        div_b <= den;
                        div_start <= 1;
                    end
                end

                S_DIV: begin
                    if (div_done) begin
                        // Keep the closest hit. Every t here is positive, so an
                        // unsigned compare is safe.
                        if (!div_overflow && (!best_valid || unsigned'(div_q) < unsigned'(best_t))) begin
                            best_valid <= 1;
                            best_t <= div_q;
                            best_i <= tri_i;
                            if (MESH_CONVEX)
                                // Convex mesh: this is the only front face hit. Done searching.
                                run_batch(B_LOC, 3, S_LOC);
                            else
                                state <= S_NEXT;
                        end else
                            state <= S_NEXT;
                    end
                end

                S_NEXT: begin
                    if (tri_i == 4'(NUM_TRIS - 1)) begin
                        if (best_valid && !shadow) begin
                            tri_i <= best_i;
                            run_batch(B_LOC, 3, S_LOC);
                        end else
                            state <= S_DONE;
                    end else begin
                        tri_i <= tri_i + 1;
                        run_batch(B_CULL, 3, S_CULL);
                    end
                end

                S_LOC: begin
                    sect.sect <= 1;
                    sect.loc.x <= ray_org.x + res[0];
                    sect.loc.y <= ray_org.y + res[1];
                    sect.loc.z <= ray_org.z + res[2];
                    sect.nrm.x <= mesh_coef(tri_i, 12);
                    sect.nrm.y <= mesh_coef(tri_i, 13);
                    sect.nrm.z <= mesh_coef(tri_i, 14);
                    t_hit <= best_t;
                    state <= S_DONE;
                end

                S_DONE: begin
                    done <= 1;
                    state <= S_IDLE;
                end

                default: state <= S_IDLE;
            endcase
        end
    end
endmodule

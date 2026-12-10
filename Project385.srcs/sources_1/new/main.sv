// Top level module.

import constants::*;

module main(
    input logic clk, reset,
    // Buttons to move camera forward (+Y) and backward (-Y).
    input logic btn_fwd, btn_back,

    //UART
    input logic uart_rtl_0_rxd,
    output logic uart_rtl_0_txd,
    //HDMI
    output logic hdmi_tmds_clk_n,
    output logic hdmi_tmds_clk_p,
    output logic [2:0]hdmi_tmds_data_n,
    output logic [2:0]hdmi_tmds_data_p,

    // DEBUG: hex displays.
    output logic[7:0] hex_segA, hex_segB,
    output logic[3:0] hex_gridA, hex_gridB
);
    // Scene render interface. It will continuously sweep through all pixels.
    logic render_start, render_done;
    logic[31:0] dbg;  // DEBUG: renderer states, shown on hex display A.
    logic[9:0] px_x, px_y;
    logic[7:0] render_r, render_g, render_b;
    logic px_done;

    assign render_start = 1;

    // Renderer reset: the BTN0 input synchronized to clk, so every renderer module
    // leaves reset on the same clock edge. (The raw button is asynchronous, and its
    // large fanout is untimed, so modules could leave reset on different cycles and
    // miss each other's start pulses.) It starts at 1, so the renderer is also reset
    // when the FPGA is programmed.
    logic[1:0] reset_sync = 2'b11;
    logic render_reset;
    always_ff @(posedge clk)
        reset_sync <= {reset_sync[0], reset};
    assign render_reset = reset_sync[1];

    // Camera Y position. Moves once per frame while a button is held.
    q8_16_t cam_y;
    logic[1:0] btn_fwd_s, btn_back_s;  // Buttons synchronized to clk.
    always_ff @(posedge clk) begin
        btn_fwd_s <= {btn_fwd_s[0], btn_fwd};
        btn_back_s <= {btn_back_s[0], btn_back};

        if (render_reset)
            cam_y <= CAM_Y;
        else if (render_done && btn_fwd_s[1])
            cam_y <= cam_y + CAM_STEP;
        else if (render_done && btn_back_s[1])
            cam_y <= cam_y - CAM_STEP;
    end
    sceneRender renderer(.reset(render_reset), .start(render_start), .done(render_done), .*);

    // HDMI pixel clock (25 MHz) and 5x clock, from the clock wizard below.
    logic clk_25MHz, clk_125MHz;

    // DEBUG: show renderer state on the hex displays, read left to right.
    //   Left (A):  rayRender state, sphereSect state, planeSect state, probe value index.
    //   Right (B): sphereSect probe value for the center pixel (see sphereSect).
    // If the renderer freezes, the digits stop changing at the stuck state.
    logic[3:0] frame_count;
    always_ff @(posedge clk)
        if (render_done)
            frame_count <= frame_count + 1;

    hexDriver hexA(
        .clk(clk),
        .digits({dbg[31:20], dbg[19:16]}),  // DEBUG probe: value index in the last digit
        .hex_seg(hex_segA), .hex_grid(hex_gridA)
    );
    hexDriver hexB(
        .clk(clk),
        .digits(dbg[15:0]),  // DEBUG probe: value[23:8]
        .hex_seg(hex_segB), .hex_grid(hex_gridB)
    );

    // Frame buffer. Row major [23:0] RGB pixels.
    logic[16:0] ram_addra, ram_addrb;
    logic[23:0] ram_dataa, ram_datab;
    blk_mem_gen_0 render_result(
        .clka(clk),
        .ena(1),
        .wea(px_done),
        .addra(ram_addra),
        .dina(ram_dataa),
        //.douta(port_a_dout),

        .clkb(clk_25MHz),  // Read port on the pixel clock, same as the VGA controller.
        //.enb(1),
        //.web(0),
        .addrb(ram_addrb),
        //.dinb(port_b_din),
        .doutb(ram_datab)
    );

    // Store render results.
    assign ram_dataa = {render_r, render_g, render_b};
    assign ram_addra = FRAME_W * px_y + px_x;


    // VGA/HDMI output interface.
    logic locked, hsync, vsync, vde;
    logic[9:0] drawX, drawY;
    logic[23:0] draw_rgb;

    // Read render result.
    assign ram_addrb = FRAME_W * drawY[9:1] + drawX[9:1];
    assign draw_rgb = vde ? ram_datab : 0;

    /*
    mb_block mb_block_i
       (.clk_100MHz(clk),
        .reset_rtl_0(~reset),
        .uart_rtl_0_rxd(uart_rtl_0_rxd),
        .uart_rtl_0_txd(uart_rtl_0_txd));
    */

    //clock wizard configured with a 1x and 5x clock for HDMI
    clk_wiz_0 clk_wiz (
        .clk_out1(clk_25MHz),
        .clk_out2(clk_125MHz),
        .reset(reset),
        .locked(locked),
        .clk_in1(clk)
    );

    //VGA Sync signal generator
    vga_controller vga (
        .pixel_clk(clk_25MHz),
        .reset(reset),
        .hs(hsync),
        .vs(vsync),
        .active_nblank(vde),
        .drawX(drawX),
        .drawY(drawY)
    );

    //Real Digital VGA to HDMI converter
    hdmi_tx_0 vga_to_hdmi (
        //Clocking and Reset
        .pix_clk(clk_25MHz),
        .pix_clkx5(clk_125MHz),
        .pix_clk_locked(locked),
        .rst(reset),
        //Color and Sync Signals
        .red(draw_rgb[23:16]),
        .green(draw_rgb[15:8]),
        .blue(draw_rgb[7:0]),
        .hsync(hsync),
        .vsync(vsync),
        .vde(vde),

        //aux Data (unused)
        .aux0_din(4'b0),
        .aux1_din(4'b0),
        .aux2_din(4'b0),
        .ade(1'b0),

        //Differential outputs
        .TMDS_CLK_P(hdmi_tmds_clk_p),
        .TMDS_CLK_N(hdmi_tmds_clk_n),
        .TMDS_DATA_P(hdmi_tmds_data_p),
        .TMDS_DATA_N(hdmi_tmds_data_n)
    );
endmodule


// DEBUG: show 4 hex digits on a display. Segments and grid are active low.
module hexDriver(
    input logic clk,
    input logic[15:0] digits,
    output logic[7:0] hex_seg,
    output logic[3:0] hex_grid
);
    // Cycle through the 4 digits at ~1.5 kHz.
    logic[17:0] counter;
    always_ff @(posedge clk)
        counter <= counter + 1;

    logic[1:0] sel;
    logic[3:0] nibble;
    assign sel = counter[17:16];
    assign nibble = digits[sel * 4 +: 4];
    assign hex_grid = ~(4'b1000 >> sel);

    always_comb begin
        case (nibble)
            4'h0: hex_seg = 8'b11000000;
            4'h1: hex_seg = 8'b11111001;
            4'h2: hex_seg = 8'b10100100;
            4'h3: hex_seg = 8'b10110000;
            4'h4: hex_seg = 8'b10011001;
            4'h5: hex_seg = 8'b10010010;
            4'h6: hex_seg = 8'b10000010;
            4'h7: hex_seg = 8'b11111000;
            4'h8: hex_seg = 8'b10000000;
            4'h9: hex_seg = 8'b10010000;
            4'ha: hex_seg = 8'b10001000;
            4'hb: hex_seg = 8'b10000011;
            4'hc: hex_seg = 8'b11000110;
            4'hd: hex_seg = 8'b10100001;
            4'he: hex_seg = 8'b10000110;
            default: hex_seg = 8'b10001110;
        endcase
    end
endmodule

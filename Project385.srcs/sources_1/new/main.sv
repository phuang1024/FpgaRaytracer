// Top level module.

import constants::*;

module main(
    input logic clk, reset,
    // Buttons to move camera forward (+Y) and backward (-Y).
    input logic btn_fwd, btn_back,

    // USB keyboard (MAX3421E on SPI), from lab 6.2.
    input logic[0:0] gpio_usb_int_tri_i,
    output logic gpio_usb_rst_tri_o,
    input logic usb_spi_miso,
    output logic usb_spi_mosi,
    output logic usb_spi_sclk,
    output logic usb_spi_ss,

    //UART
    input logic uart_rtl_0_rxd,
    output logic uart_rtl_0_txd,
    //HDMI
    output logic hdmi_tmds_clk_n,
    output logic hdmi_tmds_clk_p,
    output logic [2:0]hdmi_tmds_data_n,
    output logic [2:0]hdmi_tmds_data_p,

    // Hex displays: DDR3 frame buffer status (see below).
    output logic[7:0] hex_segA, hex_segB,
    output logic[3:0] hex_gridA, hex_gridB,

    // DDR3 memory, and its own differential reference clock (pins C1/B1).
    input  logic sys_clk_p, sys_clk_n,
    output logic[12:0] ddr3_addr,
    output logic[2:0] ddr3_ba,
    output logic ddr3_cas_n,
    output logic ddr3_ck_n,
    output logic ddr3_ck_p,
    output logic ddr3_cke,
    output logic[1:0] ddr3_dm,
    inout  wire[15:0] ddr3_dq,
    inout  wire[1:0] ddr3_dqs_n,
    inout  wire[1:0] ddr3_dqs_p,
    output logic ddr3_odt,
    output logic ddr3_ras_n,
    output logic ddr3_reset_n,
    output logic ddr3_we_n
);
    // Scene render interface. It will continuously sweep through all pixels.
    logic render_start, render_done;
    logic[9:0] px_x, px_y;
    logic[7:0] render_r, render_g, render_b;
    logic px_done;

    assign render_start = 1;

    // DDR3 calibration done (from the MIG, on ui_clk).
    logic init_calib_complete;

    // Renderer reset: BTN0, or DDR3 not calibrated yet, synchronized to clk, so
    // every renderer module leaves reset on the same clock edge. (The raw button is
    // asynchronous, and its large fanout is untimed, so modules could leave reset
    // on different cycles and miss each other's start pulses.) It starts at 1, so
    // the renderer is also reset when the FPGA is programmed.
    logic[1:0] reset_sync = 2'b11;
    logic render_reset;
    always_ff @(posedge clk)
        reset_sync <= {reset_sync[0], reset || !init_calib_complete};
    assign render_reset = reset_sync[1];

    // Fallback camera Y position, without the keyboard. Moves once per frame
    // while a button is held.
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

    // Camera from the MicroBlaze (keyboard control, see software/camera_main.c).
    // The C code writes two 32-bit GPIO words (the lab 6.2 keycode GPIO):
    //   cam_word0 = {x, y}            each Q8.8 (16 bits)
    //   cam_word1 = {active, 7'b0, z, yaw}   z Q8.8, yaw 0-255 (360/256 degrees per step)
    // active (bit 31) is 1 once the C code runs. Until then, the buttons move the camera.
    logic[31:0] cam_word0_gpio, cam_word1_gpio;  // From the MicroBlaze (same 100 MHz clock).
    logic[31:0] cam_word0, cam_word1;            // Registered.
    logic kb_active;
    vec3 cam_org;
    logic[7:0] cam_yaw;
    always_ff @(posedge clk) begin
        cam_word0 <= cam_word0_gpio;
        cam_word1 <= cam_word1_gpio;
    end
    assign kb_active = cam_word1[31];

    mb_usb mb_block_i(
        .clk_100MHz(clk),
        .reset_rtl_0(~reset),  // Block designs expect an active low reset.
        .gpio_usb_int_tri_i(gpio_usb_int_tri_i),
        .gpio_usb_rst_tri_o(gpio_usb_rst_tri_o),
        .gpio_usb_keycode_0_tri_o(cam_word0_gpio),
        .gpio_usb_keycode_1_tri_o(cam_word1_gpio),
        .usb_spi_miso(usb_spi_miso),
        .usb_spi_mosi(usb_spi_mosi),
        .usb_spi_sclk(usb_spi_sclk),
        .usb_spi_ss(usb_spi_ss),
        .uart_rtl_0_rxd(uart_rtl_0_rxd),
        .uart_rtl_0_txd(uart_rtl_0_txd)
    );

    always_comb begin
        if (kb_active) begin
            cam_org.x = {cam_word0[31:16], 8'h00};
            cam_org.y = {cam_word0[15:0], 8'h00};
            cam_org.z = {cam_word1[23:8], 8'h00};
            cam_yaw = cam_word1[7:0];
        end else begin
            cam_org.x = CAM_X;
            cam_org.y = cam_y;
            cam_org.z = CAM_Z;
            cam_yaw = 0;
        end
    end

    sceneRender renderer(.reset(render_reset), .start(render_start), .done(render_done), .*);

    // HDMI pixel clock (25 MHz) and 5x clock, from the clock wizard below.
    logic clk_25MHz, clk_125MHz;
    // VGA scan position, from the VGA controller below.
    logic locked, hsync, vsync, vde;
    logic[9:0] drawX, drawY;

    // DDR3 memory controller (MIG IP, set up as in the course's "DDR3 in RTL
    // designs" document). Its user interface runs on ui_clk.
    logic ui_clk, ui_rst;
    logic[26:0] app_addr;
    logic[2:0] app_cmd;
    logic app_en, app_rdy;
    logic[63:0] app_wdf_data, app_rd_data;
    logic[7:0] app_wdf_mask;
    logic app_wdf_end, app_wdf_wren, app_wdf_rdy;
    logic app_rd_data_end, app_rd_data_valid;
    mig_7series_0 mig(
        // DDR3 pins.
        .ddr3_addr(ddr3_addr), .ddr3_ba(ddr3_ba), .ddr3_cas_n(ddr3_cas_n),
        .ddr3_ck_n(ddr3_ck_n), .ddr3_ck_p(ddr3_ck_p), .ddr3_cke(ddr3_cke),
        .ddr3_ras_n(ddr3_ras_n), .ddr3_we_n(ddr3_we_n), .ddr3_dq(ddr3_dq),
        .ddr3_dqs_n(ddr3_dqs_n), .ddr3_dqs_p(ddr3_dqs_p), .ddr3_reset_n(ddr3_reset_n),
        .ddr3_dm(ddr3_dm), .ddr3_odt(ddr3_odt),
        .init_calib_complete(init_calib_complete),

        // User interface.
        .app_addr(app_addr), .app_cmd(app_cmd), .app_en(app_en), .app_rdy(app_rdy),
        .app_wdf_data(app_wdf_data), .app_wdf_end(app_wdf_end),
        .app_wdf_wren(app_wdf_wren), .app_wdf_mask(app_wdf_mask), .app_wdf_rdy(app_wdf_rdy),
        .app_rd_data(app_rd_data), .app_rd_data_end(app_rd_data_end),
        .app_rd_data_valid(app_rd_data_valid),
        .app_sr_req(1'b0), .app_ref_req(1'b0), .app_zq_req(1'b0),
        .app_sr_active(), .app_ref_ack(), .app_zq_ack(),
        .ui_clk(ui_clk), .ui_clk_sync_rst(ui_rst),

        // Clocks and reset. The reference clock is the board's 100 MHz clock (as in
        // the course example); BTN0 resets the MIG too.
        .sys_clk_p(sys_clk_p), .sys_clk_n(sys_clk_n),
        .clk_ref_i(clk),
        .device_temp(),
        .sys_rst(reset)
    );

    // Frame buffer in DDR3: 640x480, RGB565.
    logic fb_overflow;
    logic[7:0] fb_late_lines;
    logic[15:0] fb_color;
    ddrFramebuffer framebuffer(
        .clk(clk), .reset(render_reset),
        .px_we(px_done), .px_x(px_x), .px_y(px_y),
        .px_color({render_r[7:3], render_g[7:2], render_b[7:3]}),
        .overflow(fb_overflow),

        .pix_clk(clk_25MHz), .drawX(drawX), .drawY(drawY),
        .pix_color(fb_color),

        .ui_clk(ui_clk), .ui_rst(ui_rst), .calib_done(init_calib_complete),
        .app_addr(app_addr), .app_cmd(app_cmd), .app_en(app_en), .app_rdy(app_rdy),
        .app_wdf_data(app_wdf_data), .app_wdf_mask(app_wdf_mask),
        .app_wdf_end(app_wdf_end), .app_wdf_wren(app_wdf_wren), .app_wdf_rdy(app_wdf_rdy),
        .app_rd_data(app_rd_data), .app_rd_data_valid(app_rd_data_valid),
        .late_lines(fb_late_lines)
    );

    // Status on the hex displays, read left to right:
    //   A: DDR3 calibrated (1 = good), pixel FIFO overflow (0 = good), frame count.
    //   B: line reads that started late (00 = good), and the camera turn (yaw).
    logic[7:0] frame_count;
    always_ff @(posedge clk)
        if (render_done)
            frame_count <= frame_count + 1;
    hexDriver hexA(.clk(clk), .digits({3'b0, init_calib_complete, 3'b0, fb_overflow, frame_count}),
                   .hex_seg(hex_segA), .hex_grid(hex_gridA));
    hexDriver hexB(.clk(clk), .digits({fb_late_lines, cam_yaw}),
                   .hex_seg(hex_segB), .hex_grid(hex_gridB));

    // VGA/HDMI output interface.
    logic[23:0] draw_rgb;

    // Frame buffer pixel, RGB565 widened to 8 bits per channel.
    assign draw_rgb = vde ? {fb_color[15:11], fb_color[15:13],
                             fb_color[10:5], fb_color[10:9],
                             fb_color[4:0], fb_color[4:2]} : 0;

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


// Show 4 hex digits on a display. Segments and grid are active low.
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

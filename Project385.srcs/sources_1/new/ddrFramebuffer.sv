// 640x480 frame buffer in the DDR3, through the MIG user interface (UI).
//
// Pixels are stored as 16-bit RGB565, one DDR3 word each, at word address
// y * 640 + x. One DDR3 burst (8 words, 128 bits) holds 8 neighboring pixels.
//
// Three clock domains:
// - clk (100 MHz): the renderer hands in pixels. They go through an async FIFO.
// - ui_clk (~162 MHz, from the MIG): one state machine drives the MIG.
//     Writes: each pixel is one burst write with a byte mask, so only its own
//       word is written (the same steps as the course's sdcard_init example).
//     Reads: at the start of every display line, the next line (640 pixels,
//       80 bursts) is read into a line buffer. Reads go first, writes wait.
// - pix_clk (25 MHz): the display reads pixels out of the line buffer.
//
// The line buffer holds two lines: line y is in half y[0]. While line y is on
// screen, line y + 1 is read into the other half. A line takes 32 us on screen;
// reading one takes a few us.

import constants::*;


module ddrFramebuffer(
    // Renderer side.
    input  logic clk,
    input  logic reset,             // Renderer reset (clk domain).
    input  logic px_we,
    input  logic[9:0] px_x, px_y,
    input  logic[15:0] px_color,    // RGB565
    output logic overflow,          // Sticky: a pixel was dropped (FIFO full). Should stay 0.

    // Display side.
    input  logic pix_clk,
    input  logic[9:0] drawX, drawY,
    output logic[15:0] pix_color,   // Pixel (drawX, drawY), one pix_clk later.

    // MIG user interface.
    input  logic ui_clk,
    input  logic ui_rst,
    input  logic calib_done,
    output logic[26:0] app_addr,
    output logic[2:0]  app_cmd,
    output logic       app_en,
    input  logic       app_rdy,
    output logic[63:0] app_wdf_data,
    output logic[7:0]  app_wdf_mask,
    output logic       app_wdf_end,
    output logic       app_wdf_wren,
    input  logic       app_wdf_rdy,
    input  logic[63:0] app_rd_data,
    input  logic       app_rd_data_valid,
    output logic[7:0]  late_lines   // Lines requested while the last one was still being read. Should stay 0.
);
    localparam logic[2:0] CMD_WRITE = 3'b000, CMD_READ = 3'b001;
    localparam int BURSTS_PER_LINE = 640 / 8;

    // ---------------- Renderer -> ui_clk: pixel FIFO ----------------
    // Entry: {word address (19 bits), color (16 bits)}.
    logic fifo_full, fifo_empty, fifo_rd;
    logic[34:0] fifo_din, fifo_dout;
    assign fifo_din = {19'(px_y * 640 + px_x), px_color};

    xpm_fifo_async #(
        .FIFO_MEMORY_TYPE("auto"),
        .FIFO_WRITE_DEPTH(512),
        .WRITE_DATA_WIDTH(35),
        .READ_DATA_WIDTH(35),
        .READ_MODE("fwft"),         // dout shows the next entry; rd_en pops it.
        .FIFO_READ_LATENCY(0),
        .CDC_SYNC_STAGES(2),
        .USE_ADV_FEATURES("0000")
    ) pixel_fifo (
        .rst(reset),
        .wr_clk(clk),
        .wr_en(px_we && !fifo_full),
        .din(fifo_din),
        .full(fifo_full),
        .rd_clk(ui_clk),
        .rd_en(fifo_rd),
        .dout(fifo_dout),
        .empty(fifo_empty),
        .sleep(1'b0),
        .injectsbiterr(1'b0),
        .injectdbiterr(1'b0),
        .almost_empty(), .almost_full(), .data_valid(), .dbiterr(), .overflow(),
        .prog_empty(), .prog_full(), .rd_data_count(), .rd_rst_busy(), .sbiterr(),
        .underflow(), .wr_ack(), .wr_data_count(), .wr_rst_busy()
    );

    always_ff @(posedge clk)
        if (reset)
            overflow <= 0;
        else if (px_we && fifo_full)
            overflow <= 1;

    // ---------------- pix_clk -> ui_clk: line requests ----------------
    // At the start of each line (drawX = 0), request the next line to show.
    // req_line is set on the same edge req_toggle flips, and holds for a whole
    // line, so it is stable by the time ui_clk sees the synchronized toggle.
    logic[8:0] req_line;
    logic req_toggle = 0;
    always_ff @(posedge pix_clk) begin
        if (drawX == 0) begin
            if (drawY == 524) begin
                req_line <= 0;
                req_toggle <= ~req_toggle;
            end else if (drawY < 479) begin
                req_line <= 9'(drawY + 1);
                req_toggle <= ~req_toggle;
            end
        end
    end

    logic[2:0] req_sync = 0;  // Toggle synchronizer into ui_clk.
    always_ff @(posedge ui_clk)
        req_sync <= {req_sync[1:0], req_toggle};
    logic req_new;
    assign req_new = req_sync[2] ^ req_sync[1];

    // ---------------- ui_clk: MIG state machine ----------------
    typedef enum logic[2:0] {
        S_IDLE,
        S_RD_CMD,
        S_WR_CMD,
        S_WR_DATA0,
        S_WR_DATA1
    } state_t;
    state_t state;

    logic read_pending;          // A line request is waiting.
    logic[8:0] read_line;        // Line being read.
    logic[6:0] read_burst;       // Next burst of it to request.
    logic[8:0] rd_beat;          // Next returning 64-bit beat of the line (0-159).

    // Pixel being written.
    logic[18:0] wr_word;
    logic[15:0] wr_color;

    // Line buffer: 2 lines x 160 entries x 64 bits (4 pixels each), line y at
    // entries y[0] * 256 + 0..159. Written on ui_clk as read data returns,
    // read on pix_clk. One block RAM.
    logic[63:0] line_buf[512];

    // Command outputs (combinational, from the state), as in the course example.
    always_comb begin
        app_en = 0;
        app_cmd = CMD_READ;
        app_addr = 0;
        app_wdf_wren = 0;
        app_wdf_end = 0;
        app_wdf_data = {4{wr_color}};
        app_wdf_mask = 8'hff;  // 1 = don't write that byte.
        fifo_rd = 0;

        case (state)
            S_RD_CMD: begin
                app_en = 1;
                app_cmd = CMD_READ;
                app_addr = 27'(read_line * 640) + 27'({read_burst, 3'b000});
            end
            S_WR_CMD: begin
                app_en = 1;
                app_cmd = CMD_WRITE;
                app_addr = 27'({wr_word[18:3], 3'b000});
            end
            S_WR_DATA0: begin
                // Words 0-3 of the burst.
                app_wdf_wren = 1;
                if (!wr_word[2])
                    app_wdf_mask = ~(8'b11 << (2 * wr_word[1:0]));
            end
            S_WR_DATA1: begin
                // Words 4-7 of the burst.
                app_wdf_wren = 1;
                app_wdf_end = 1;
                if (wr_word[2])
                    app_wdf_mask = ~(8'b11 << (2 * wr_word[1:0]));
            end
            S_IDLE: begin
                // Take the next pixel, unless a line read is due.
                fifo_rd = calib_done && !read_pending && !req_new && !fifo_empty;
            end
            default: ;
        endcase
    end

    always_ff @(posedge ui_clk) begin
        if (ui_rst) begin
            state <= S_IDLE;
            read_pending <= 0;
            late_lines <= 0;
        end else begin
            if (req_new) begin
                if (read_pending || state == S_RD_CMD)
                    late_lines <= late_lines + 1;
                read_pending <= 1;
                read_line <= req_line;
            end

            case (state)
                S_IDLE: begin
                    if (calib_done && read_pending && !req_new) begin
                        // Read the requested line.
                        read_pending <= 0;
                        read_burst <= 0;
                        rd_beat <= 0;
                        state <= S_RD_CMD;
                    end else if (fifo_rd) begin
                        wr_word <= fifo_dout[34:16];
                        wr_color <= fifo_dout[15:0];
                        state <= S_WR_CMD;
                    end
                end
                S_RD_CMD: begin
                    if (app_rdy) begin
                        read_burst <= read_burst + 1;
                        if (read_burst == BURSTS_PER_LINE - 1)
                            state <= S_IDLE;
                    end
                end
                S_WR_CMD: begin
                    if (app_rdy)
                        state <= S_WR_DATA0;
                end
                S_WR_DATA0: begin
                    if (app_wdf_rdy)
                        state <= S_WR_DATA1;
                end
                S_WR_DATA1: begin
                    if (app_wdf_rdy)
                        state <= S_IDLE;
                end
                default: state <= S_IDLE;
            endcase

            // Read data returns in order, two beats per burst.
            if (app_rd_data_valid)
                rd_beat <= rd_beat + 1;
        end
    end

    always_ff @(posedge ui_clk)
        if (app_rd_data_valid)
            line_buf[{read_line[0], 8'(rd_beat)}] <= app_rd_data;

    // ---------------- pix_clk: display ----------------
    logic[63:0] buf_q;
    logic[1:0] lane;
    always_ff @(posedge pix_clk) begin
        buf_q <= line_buf[{drawY[0], 8'(drawX[9:2])}];
        lane <= drawX[1:0];
    end
    assign pix_color = buf_q[16 * lane +: 16];
endmodule

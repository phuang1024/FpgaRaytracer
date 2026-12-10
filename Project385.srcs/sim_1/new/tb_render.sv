// Render image, and save to bitmap.

import constants::*;

module tb_render();
    logic clk, reset, start, done;
    logic[9:0] px_x, px_y;
    logic[7:0] render_r, render_g, render_b;
    logic px_done;
    // Camera: the start view. Set cam_yaw (0-255, 360/256 degrees per step) to turn it.
    vec3 cam_org = '{CAM_X, CAM_Y, CAM_Z};
    logic[7:0] cam_yaw = 0;
    sceneRender dut(.*);
    //main main(clk, reset, 0);

    // Output image. [23:0] is BGR order.
    logic[23:0] render_result[FRAME_W][FRAME_H];

    // Clock.
    initial begin
        clk = 1;
    end
    always begin
        #5 clk = ~clk;
    end

    // Main test.
    initial begin
        start = 0;
        reset = 1;
        repeat(4) @(posedge clk);
        reset = 0;
        repeat(4) @(posedge clk);

        start = 1;
        @(posedge clk);
        start = 0;

        wait (done);
        save_bmp("render_result.bmp");
        $finish;
    end

    // Extract render result from dut.
    always @(posedge clk) begin
        if (reset) begin
            for (integer j = 0; j < FRAME_H; j++)
                for (integer i = 0; i < FRAME_W; i++)
                    render_result[i][j] <= 24'h0F0F0F;

        end else begin
            if (px_done)
                render_result[px_x][px_y] = {render_b, render_g, render_r};
        end
    end

    // Write output image. From Lab7.
    task save_bmp(string bmp_file_name);
        begin

            integer unsigned        fout_bmp_pointer, BMP_file_size,BMP_row_size,r;
            logic   unsigned [31:0] BMP_header[0:12];

                                      BMP_row_size  = 32'(FRAME_W) & 32'hFFFC;  // When saving a bitmap, the row size/width must be
        if ((FRAME_W & 32'd3) !=0)  BMP_row_size  = BMP_row_size + 4;           // padded to chunks of 4 bytes.

        fout_bmp_pointer= $fopen(bmp_file_name,"wb");
        if (fout_bmp_pointer==0) begin
            $display("Could not open file '%s' for writing",bmp_file_name);
            $stop;
        end
        $display("Saving bitmap '%s'.",bmp_file_name);

        BMP_header[0:12] = '{BMP_file_size,0,0054,40,FRAME_W,FRAME_H,{16'd24,16'd8},0,(BMP_row_size*FRAME_H*3),2835,2835,0,0};

        //Write header out
        $fwrite(fout_bmp_pointer,"BM");
        for (int i =0 ; i <13 ; i++ ) $fwrite(fout_bmp_pointer,"%c%c%c%c",BMP_header[i][7 -:8],BMP_header[i][15 -:8],BMP_header[i][23 -:8],BMP_header[i][31 -:8]); // Better compatibility with Lattice Active_HDL.

        //Write image out (note that image is flipped in Y)
        for (int y=FRAME_H-1;y>=0;y--) begin
          for (int x=0;x<FRAME_W;x++)
            $fwrite(fout_bmp_pointer,"%c%c%c",render_result[x][y][23:16],render_result[x][y][15:8],render_result[x][y][7:0]) ;
        end

        $fclose(fout_bmp_pointer);
        end
    endtask
endmodule

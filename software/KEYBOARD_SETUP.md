# Keyboard camera control: setup

The MicroBlaze from lab 6.2 reads the USB keyboard and writes the camera to the
two 32-bit channels of the lab's `gpio_usb_keycode` GPIO. `main.sv` reads them.
Until the C program runs, the board buttons still move the camera as before.

Keys (hold them down): **W/S** forward/back, **A/D** left/right,
**Left/Right arrows** (or **Q/E**) turn, **R/F** up/down, **Enter** back to the start view.
Hex display B, right two digits: camera turn (00 = start view).

## Vivado

1. **Bring in the lab 6.2 block design.** In your lab 6.2 project, open the block
   design `mb_usb`, then *File > Export > Export Block Design* and save `mb_usb.tcl`.
   In Project385, use *Tools > Run Tcl Script* and pick `mb_usb.tcl`.
   (If Project385 still has the old `mb_block` design, remove it from the project. It is not used.)
2. **Keep the MicroBlaze off the DSPs**, which the renderer needs. Open the block design and
   double-click the MicroBlaze. On the *General* page, set *Enable Integer Multiplier* to
   **NONE**, and keep the FPU off. Then click *Validate Design* (F6).
3. In *Sources*, right-click `mb_usb.bd` and pick *Generate Output Products* (Out of context per IP).
   You don't need an HDL wrapper, because `main.sv` uses `mb_usb` directly, just as the lab 6.2 top did.
   Make sure `main` is still the top module.
4. Add the new source file `yawTable.sv` (*Add Sources > Add or create design sources*).
   `meshData.sv` and `meshSect.sv` must also be in the project, from the cube patch.
   The USB pins are already in `mb_usb_hdmi_top.xdc`.
5. Generate the bitstream. Under *Report Utilization*, check that DSPs are at or below 120.
   If they aren't, set `NUM_CORES = 2` in `constants.sv`.
6. Use *File > Export > Export Hardware*, include the bitstream, and save the `.xsa`.

## Vitis

1. Create a platform from the new `.xsa` and an *Empty Application (C)*, the same way as in lab 6.2.
2. Copy into the app's `src` folder:
   - the `lw_usb` folder from lab 6.2 (unchanged)
   - `software/camera_main.c` and `software/yaw_table.h` from this repo

   Do **not** copy `lw_usb_main.c`, because only one `main()` is allowed.
3. Build, program the FPGA with the bitstream, and run the app (*Run As > Launch Hardware*).
   Plug the keyboard into the board's USB host port. The UART terminal (115200) prints USB status
   if you need it.

## How it works

- `camera_main.c` keeps x, y, z (Q8.16) and a turn `yaw` (0-255, 1.4 degrees per step).
  About 100 times a second it moves them by the held keys and writes:
  - channel 1 = `{x, y}`, each Q8.8
  - channel 2 = `{1, 7'b0, z, yaw}`, with z in Q8.8 and bit 31 = keyboard in control
- `main.sv` uses these values when bit 31 is set. Otherwise it uses the button camera.
- `sceneRender.sv` reads the camera once at the start of each frame. The turned primary rays come
  from `yawTable.sv`: a row start and a per-pixel step for each of the 256 angles, made by
  `tools/make_yaw_table.py`. So turning needs no multipliers. Re-run the script if you change
  `PX_ANGLE` or `FRAME_W`.

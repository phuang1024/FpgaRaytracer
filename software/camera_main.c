// Keyboard camera control for the ray tracer.
//
// Based on the lab 6.2 lw_usb_main.c: same USB (MAX3421E) setup and keyboard
// polling. Instead of showing keycodes, it moves a camera and writes it to the
// two keycode GPIO channels, which main.sv reads:
//   channel 1: {x, y}                     each Q8.8
//   channel 2: {1, 7'b0, z, yaw}          z Q8.8, yaw 0-255 (360/256 degrees per step)
// Bit 31 of channel 2 tells the hardware the keyboard is in control.
//
// Keys (hold them down):
//   W / S        forward / back           A / D        left / right
//   Left / Right arrows (or Q / E)        turn left / right
//   R / F        up / down                Enter        back to the start view
//
// All math is integer (positions in Q8.16, sin/cos in Q2.14 from yaw_table.h),
// so no floating point or math library is needed.
// The loop runs about 100 times a second (usleep(10000)).

#include <stdio.h>
#include "platform.h"
#include "sleep.h"
#include "lw_usb/GenericMacros.h"
#include "lw_usb/GenericTypeDefs.h"
#include "lw_usb/MAX3421E.h"
#include "lw_usb/USB.h"
#include "lw_usb/usb_ch9.h"
#include "lw_usb/transfer.h"
#include "lw_usb/HID.h"

#include "xparameters.h"
#include <xgpio.h>

#include "yaw_table.h"

extern HID_DEVICE hid_device;

static XGpio Gpio_cam;

// From lab 6.2, unchanged: finds the device class (1 = keyboard) once USB is running.
static BYTE addr = 1; 				//hard-wired USB address
const char* const devclasses[] = { " Uninitialized", " HID Keyboard", " HID Mouse", " Mass storage" };

BYTE GetDriverandReport() {
	BYTE i;
	BYTE rcode;
	BYTE device = 0xFF;
	BYTE tmpbyte;

	DEV_RECORD* tpl_ptr;
	xil_printf("Reached USB_STATE_RUNNING (0x40)\n");
	for (i = 1; i < USB_NUMDEVICES; i++) {
		tpl_ptr = GetDevtable(i);
		if (tpl_ptr->epinfo != NULL) {
			xil_printf("Device: %d", i);
			xil_printf("%s \n", devclasses[tpl_ptr->devclass]);
			device = tpl_ptr->devclass;
		}
	}
	//Query rate and protocol
	rcode = XferGetIdle(addr, 0, hid_device.interface, 0, &tmpbyte);
	if (rcode) {   //error handling
		xil_printf("GetIdle Error. Error code: ");
		xil_printf("%x \n", rcode);
	} else {
		xil_printf("Update rate: ");
		xil_printf("%x \n", tmpbyte);
	}
	xil_printf("Protocol: ");
	rcode = XferGetProto(addr, 0, hid_device.interface, &tmpbyte);
	if (rcode) {   //error handling
		xil_printf("GetProto Error. Error code ");
		xil_printf("%x \n", rcode);
	} else {
		xil_printf("%d \n", tmpbyte);
	}
	return device;
}


// USB HID keycodes.
#define KEY_A      0x04
#define KEY_D      0x07
#define KEY_E      0x08
#define KEY_F      0x09
#define KEY_Q      0x14
#define KEY_R      0x15
#define KEY_S      0x16
#define KEY_W      0x1A
#define KEY_ENTER  0x28
#define KEY_RIGHT  0x4F
#define KEY_LEFT   0x50

// Start view: (0, -4, 1), looking along +y. Same as the hardware default.
#define START_X    0
#define START_Y    (-4 << 16)
#define START_Z    (1 << 16)

#define MOVE_STEP  2621    // 0.04 per loop (Q8.16), about 4 units per second
#define TURN_EVERY 2       // Turn one yaw step (1.4 degrees) every 2 loops
#define LIMIT      (100 << 16)  // Keep x, y, z within +-100 (Q8.8 holds +-128)
#define MIN_Z      (1 << 13)    // Stay 0.125 above the floor

static int cam_x = START_X, cam_y = START_Y, cam_z = START_Z;  // Q8.16
static int cam_yaw = 0;                                        // 0-255
static BOOT_KBD_REPORT keys;   // Last keyboard report (keys held down).

static int key_down(BYTE code) {
	for (int i = 0; i < 6; i++)
		if (keys.keycode[i] == code)
			return 1;
	return 0;
}

static int clamp(int v, int lo, int hi) {
	return v < lo ? lo : (v > hi ? hi : v);
}

// Move and turn the camera by the keys held down. Called once per loop.
static void update_camera(void) {
	static int turn_count = 0;
	int s = YAW_SIN[cam_yaw & 255];          // Q2.14
	int c = YAW_SIN[(cam_yaw + 64) & 255];
	// Forward is (-sin, cos), right is (cos, sin).
	int fwd = 0, right = 0;

	if (key_down(KEY_W)) fwd++;
	if (key_down(KEY_S)) fwd--;
	if (key_down(KEY_D)) right++;
	if (key_down(KEY_A)) right--;

	cam_x += (fwd * -s + right * c) * MOVE_STEP >> 14;
	cam_y += (fwd * c + right * s) * MOVE_STEP >> 14;
	if (key_down(KEY_R)) cam_z += MOVE_STEP;
	if (key_down(KEY_F)) cam_z -= MOVE_STEP;

	if (++turn_count >= TURN_EVERY) {
		turn_count = 0;
		if (key_down(KEY_LEFT) || key_down(KEY_Q)) cam_yaw = (cam_yaw + 1) & 255;
		if (key_down(KEY_RIGHT) || key_down(KEY_E)) cam_yaw = (cam_yaw - 1) & 255;
	}

	if (key_down(KEY_ENTER)) {
		cam_x = START_X;
		cam_y = START_Y;
		cam_z = START_Z;
		cam_yaw = 0;
	}

	cam_x = clamp(cam_x, -LIMIT, LIMIT);
	cam_y = clamp(cam_y, -LIMIT, LIMIT);
	cam_z = clamp(cam_z, MIN_Z, LIMIT);
}

// Send the camera to the hardware.
static void write_camera(void) {
	u32 word0 = ((u32)(cam_x >> 8) & 0xFFFF) << 16 | ((u32)(cam_y >> 8) & 0xFFFF);
	u32 word1 = 0x80000000 | ((u32)(cam_z >> 8) & 0xFFFF) << 8 | (cam_yaw & 255);
	XGpio_DiscreteWrite(&Gpio_cam, 1, word0);
	XGpio_DiscreteWrite(&Gpio_cam, 2, word1);
}

int main() {
	init_platform();
	XGpio_Initialize(&Gpio_cam, XPAR_GPIO_USB_KEYCODE_DEVICE_ID);
	XGpio_SetDataDirection(&Gpio_cam, 1, 0x00000000);  // Both channels are outputs
	XGpio_SetDataDirection(&Gpio_cam, 2, 0x00000000);

	BYTE rcode;
	BYTE running = 0;   // Reached USB_STATE_RUNNING and found the device.
	BYTE device = 0;
	BOOT_KBD_REPORT report;

	// Take over the camera right away, at the start view.
	write_camera();

	xil_printf("initializing MAX3421E...\n");
	MAX3421E_init();
	xil_printf("initializing USB...\n");
	USB_init();
	while (1) {
		MAX3421E_Task();
		USB_Task();
		if (GetUsbTaskState() == USB_STATE_RUNNING) {
			if (!running) {
				running = 1;
				device = GetDriverandReport();
			} else if (device == 1) {
				rcode = kbdPoll(&report);
				if (rcode == 0) {
					keys = report;          // New report: these keys are held now.
				} else if (rcode != hrNAK) {
					xil_printf("Rcode: %x\n", rcode);  // NAK just means no change.
				}
			}
		} else if (running) {
			// Keyboard lost: release all keys and restart USB.
			running = 0;
			for (int i = 0; i < 6; i++)
				keys.keycode[i] = 0;
			MAX3421E_init();
			USB_init();
		}

		update_camera();
		write_camera();
		usleep(10000);
	}
	cleanup_platform();
	return 0;
}

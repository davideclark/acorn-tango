#ifndef _BLUETOOTH_H
#define _BLUETOOTH_H

void bluetooth_init(void);  // set up and power on, returns
void bluetooth_run(void);   // runs the btstack loop, never returns
void bluetooth_scan(void);

#include <stdbool.h>
#include <stdint.h>
// the shell's "bt [list|scan|disconnect <id>]" (see bluetooth.c for the reply format); runs in the shell's task
void bluetooth_command(const char *args, void (*out)(void *ctx, const char *s), void *ctx);
// a PS4 controller's status byte -> battery percent and whether it is charging
void bluetooth_ds4_battery(uint8_t raw, int *percent, int *power);   // power: 0 on battery, 1 charging, 2 full on the cable
// the USB controllers for "bt list" (mcu_hw.c): writes "pad u<n> usb ..." lines, returns how many
int mcu_hw_usb_pad_list(void (*out)(void *ctx, const char *s), void *ctx);

#endif // _BLUETOOTH_H

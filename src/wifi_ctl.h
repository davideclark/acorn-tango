/*
  wifi_ctl.h

  The 'wifi' command of the command shell (telnet now, Bluetooth later): look at the WiFi
  state, the saved networks and the networks in range. Output goes through a callback, not a
  socket, so any transport can use it. Nothing here writes to the Amiga's serial port.
*/

#ifndef WIFI_CTL_H
#define WIFI_CTL_H

typedef void (*wifi_out_fn)(void *ctx, const char *s);

// args is the rest of the command line after the word "wifi" (leading spaces allowed).
// Every reply line ends in \r\n.
void wifi_ctl_command(const char *args, wifi_out_fn out, void *ctx);

#endif // WIFI_CTL_H

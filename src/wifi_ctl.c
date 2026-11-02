/*
  wifi_ctl.c

  'wifi status | list | scan | add | forget'. status, list and scan only look; add and forget
  change the saved network list in config.ini (joining comes in a later step).

  Passwords are never printed: nothing needs to read one back.
*/

#if defined(PICO_RP2040) || defined(PICO_RP2350)
#ifdef ENABLE_WIFI

#include <stdio.h>
#include <string.h>
#include <strings.h>
#include <stdint.h>
#include <stdbool.h>

#include "FreeRTOS.h"
#include "task.h"
#include "pico/cyw43_arch.h"
#include "lwip/netif.h"

#include "wifi_ctl.h"
#include "inifile.h"

// small read-only accessors in rp2040/mcu_hw.c
extern bool mcu_hw_wifi_present(void);
extern const char *mcu_hw_wifi_ssid(void);        // NULL unless joined
extern const char *mcu_hw_wifi_auth_str(int authmode);

#define SCAN_MAX 16          // networks kept from a scan (the strongest)
#define SCAN_TIMEOUT_MS 10000

typedef struct {
  char ssid[33];
  int16_t rssi;
  uint8_t channel, auth;
} net_t;

struct scan_ctx {
  net_t *list;
  int n;
};

// is this SSID one of the saved networks? Returns its 1-based position, or 0.
static int saved_index(const char *ssid) {
  const char *s;
  for(int i = 0; (s = inifile_config_get_str_n("wifi", "ssid", i)) != NULL; i++)
    if(!strcmp(s, ssid)) return i + 1;
  return 0;
}

// called from the cyw43 context for every access point seen: only copy, never block or print
static int scan_cb(void *env, const cyw43_ev_scan_result_t *r) {
  struct scan_ctx *c = env;
  if(!r || !r->ssid_len) return 0;                 // hidden network
  int len = r->ssid_len < 32 ? r->ssid_len : 32;

  // the same network is seen once per access point: keep the strongest
  for(int i = 0; i < c->n; i++)
    if(strlen(c->list[i].ssid) == (size_t)len && !memcmp(c->list[i].ssid, r->ssid, len)) {
      if(r->rssi > c->list[i].rssi) {
	c->list[i].rssi = r->rssi;
	c->list[i].channel = r->channel;
	c->list[i].auth = r->auth_mode;
      }
      return 0;
    }

  int slot = c->n;
  if(c->n < SCAN_MAX) {
    c->n++;
  } else {                                         // full: replace the weakest if this one is stronger
    slot = 0;
    for(int i = 1; i < SCAN_MAX; i++)
      if(c->list[i].rssi < c->list[slot].rssi) slot = i;
    if(r->rssi <= c->list[slot].rssi) return 0;
  }
  memcpy(c->list[slot].ssid, r->ssid, len);
  c->list[slot].ssid[len] = '\0';
  c->list[slot].rssi = r->rssi;
  c->list[slot].channel = r->channel;
  c->list[slot].auth = r->auth_mode;
  return 0;
}

static void cmd_status(wifi_out_fn out, void *ctx) {
  int link = cyw43_tcpip_link_status(&cyw43_state, CYW43_ITF_STA);
  if(link != CYW43_LINK_UP) {
    char line[64];
    snprintf(line, sizeof(line), "not connected (link status %d)\r\n", link);
    out(ctx, line);
    return;
  }

  int32_t rssi = 0;
  bool have_rssi = (cyw43_wifi_get_rssi(&cyw43_state, &rssi) == 0);
  const char *ssid = mcu_hw_wifi_ssid();
  char line[112];
  snprintf(line, sizeof(line), "connected: %s  %s",
	   ssid ? ssid : "(network not recorded)",
	   ip4addr_ntoa(netif_ip4_addr(&cyw43_state.netif[CYW43_ITF_STA])));
  out(ctx, line);
  if(have_rssi) {
    snprintf(line, sizeof(line), "  %d dBm", (int)rssi);
    out(ctx, line);
  }
  out(ctx, "\r\n");
}

static void cmd_list(wifi_out_fn out, void *ctx) {
  int n = inifile_config_num_entries("wifi", "ssid");
  if(!n) {
    out(ctx, "no saved networks\r\n");
    return;
  }

  const char *now = mcu_hw_wifi_ssid();
  for(int i = 0; i < n; i++) {
    const char *ssid = inifile_config_get_str_n("wifi", "ssid", i);
    bool has_pass = inifile_config_get_str_n("wifi", "pass", i) != NULL;
    char line[112];
    snprintf(line, sizeof(line), "%2d%c %s%s\r\n", i + 1,
	     (now && ssid && !strcmp(now, ssid)) ? '*' : ' ', ssid ? ssid : "?",
	     has_pass ? "" : "   (no password)");
    out(ctx, line);
  }
  out(ctx, "(* = connected)\r\n");
}

static void cmd_scan(wifi_out_fn out, void *ctx) {
  // The scan calls back into scan_cb() until it is over, so the context must outlive this
  // function if the wait ever gives up: it lives on the heap and is only freed after a
  // scan that really finished.
  struct scan_ctx *sc = pvPortMalloc(sizeof(*sc));
  net_t *list = pvPortMalloc(SCAN_MAX * sizeof(net_t));
  if(!sc || !list) {
    out(ctx, "ERROR: out of memory\r\n");
    if(sc) vPortFree(sc);
    if(list) vPortFree(list);
    return;
  }
  sc->list = list;
  sc->n = 0;

  cyw43_wifi_scan_options_t opts = { 0 };
  if(cyw43_wifi_scan(&cyw43_state, &opts, sc, scan_cb)) {
    out(ctx, "ERROR: scan not possible right now (another scan running?)\r\n");
    vPortFree(list);
    vPortFree(sc);
    return;
  }

  out(ctx, "scanning...\r\n");
  TickType_t start = xTaskGetTickCount();
  while(cyw43_wifi_scan_active(&cyw43_state)) {
    if(xTaskGetTickCount() - start > pdMS_TO_TICKS(SCAN_TIMEOUT_MS)) {
      // give up waiting, but leak the context (about 700 bytes) instead of freeing memory
      // the scan may still write to
      out(ctx, "ERROR: scan did not finish\r\n");
      return;
    }
    vTaskDelay(pdMS_TO_TICKS(10));
  }

  // strongest first
  for(int i = 1; i < sc->n; i++) {
    net_t t = list[i];
    int j = i - 1;
    while(j >= 0 && list[j].rssi < t.rssi) { list[j + 1] = list[j]; j--; }
    list[j + 1] = t;
  }

  if(!sc->n) out(ctx, "no networks found\r\n");
  for(int i = 0; i < sc->n; i++) {
    char line[112];
    snprintf(line, sizeof(line), "%-32s %4d dBm  ch %2d  %-14s%s\r\n", list[i].ssid,
	     (int)list[i].rssi, (int)list[i].channel, mcu_hw_wifi_auth_str(list[i].auth),
	     saved_index(list[i].ssid) ? "  [saved]" : "");
    out(ctx, line);
  }
  vPortFree(list);
  vPortFree(sc);
}

// One argument: "in quotes, with \" and \\ for a quote or a backslash", or a bare word. Returns the
// position after it, or NULL if it is missing, malformed or does not fit in dst.
static const char *next_arg(const char *p, char *dst, size_t max) {
  while(*p == ' ') p++;
  if(!*p) return NULL;
  size_t n = 0;
  if(*p == '"') {
    p++;
    while(*p && *p != '"') {
      if(*p == '\\' && (p[1] == '"' || p[1] == '\\')) p++;
      if(n + 1 >= max) return NULL;
      dst[n++] = *p++;
    }
    if(*p != '"') return NULL;                       // no closing quote
    p++;
  } else {
    while(*p && *p != ' ') {
      if(n + 1 >= max) return NULL;
      dst[n++] = *p++;
    }
  }
  dst[n] = '\0';
  return p;
}

static bool only_spaces(const char *p) {
  while(*p == ' ') p++;
  return !*p;
}

static const char *save_error(int r) {
  switch(r) {
  case INIFILE_WIFI_ERR_FULL:
    return "ERROR: the list is full (10 networks), forget one first\r\n";
  case INIFILE_WIFI_ERR_NOTFOUND:
    return "ERROR: no such saved network\r\n";
  case INIFILE_WIFI_ERR_BADCHAR:
    return "ERROR: SSID 1 to 32 and password 8 to 63 characters, no ';', no space at either end\r\n";
  case INIFILE_WIFI_ERR_INCONSISTENT:
    return "ERROR: config.ini has a different number of SSID and PASS lines, fix it by hand first\r\n";
  case INIFILE_WIFI_ERR_MEM:
    return "ERROR: out of memory\r\n";
  default:
    return "ERROR: config.ini could not be updated\r\n";
  }
}

// wifi add "<ssid>" "<password>": save a network, or change the password of a saved one. Does not connect.
static void cmd_add(const char *args, wifi_out_fn out, void *ctx) {
  char ssid[40], pass[72];                           // longer than allowed, so a too long one is refused, not cut
  const char *p = next_arg(args, ssid, sizeof(ssid));
  p = p ? next_arg(p, pass, sizeof(pass)) : NULL;
  if(!p || !only_spaces(p)) {
    out(ctx, "usage: wifi add \"<ssid>\" \"<password>\"\r\n");
    return;
  }
  int r = inifile_wifi_save(ssid, pass);
  out(ctx, r == INIFILE_WIFI_OK ? "OK\r\n" : save_error(r));
}

// wifi forget "<ssid>": remove a saved network (a connection already up stays up)
static void cmd_forget(const char *args, wifi_out_fn out, void *ctx) {
  char ssid[40];
  const char *p = next_arg(args, ssid, sizeof(ssid));
  if(!p || !only_spaces(p)) {
    out(ctx, "usage: wifi forget \"<ssid>\"\r\n");
    return;
  }
  int r = inifile_wifi_forget(ssid);
  out(ctx, r == INIFILE_WIFI_OK ? "OK\r\n" : save_error(r));
}

void wifi_ctl_command(const char *args, wifi_out_fn out, void *ctx) {
  while(*args == ' ') args++;

  if(!mcu_hw_wifi_present()) {
    out(ctx, "ERROR: this setup has no WiFi\r\n");
    return;
  }

  if(!*args || !strncasecmp(args, "status", 6)) cmd_status(out, ctx);
  else if(!strncasecmp(args, "list", 4))        cmd_list(out, ctx);
  else if(!strncasecmp(args, "scan", 4))        cmd_scan(out, ctx);
  else if(!strncasecmp(args, "add", 3))         cmd_add(args + 3, out, ctx);
  else if(!strncasecmp(args, "forget", 6))      cmd_forget(args + 6, out, ctx);
  else out(ctx, "usage: wifi [status|list|scan|add \"<ssid>\" \"<password>\"|forget \"<ssid>\"]\r\n");
}

#endif // ENABLE_WIFI
#endif // PICO

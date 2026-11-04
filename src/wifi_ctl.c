/*
  wifi_ctl.c

  'wifi status | list | scan | add | forget | connect | join'. status, list and scan only look;
  add and forget change the saved network list in config.ini; connect and join change the
  network the Pico is on (join saves the network only if it joined).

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
extern int mcu_hw_wifi_join_quiet(const char *ssid, const char *key, uint32_t timeout_ms);   // 0 or PICO_ERROR_*

#define JOIN_TIMEOUT_MS 25000
#define JOIN_TRIES      3       // a join that times out is tried again (phone hotspots), see join_with_revert()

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

// Scan and return the networks in range, strongest first, as a heap block the caller frees with
// vPortFree(). NULL (after saying why) if the scan could not run or did not finish.
static net_t *scan_sorted(int *count, wifi_out_fn out, void *ctx) {
  // The scan calls back into scan_cb() until it is over, so the context must outlive this
  // function if the wait ever gives up: it lives on the heap and is only freed after a
  // scan that really finished.
  struct scan_ctx *sc = pvPortMalloc(sizeof(*sc));
  net_t *list = pvPortMalloc(SCAN_MAX * sizeof(net_t));
  if(!sc || !list) {
    out(ctx, "ERROR: out of memory\r\n");
    if(sc) vPortFree(sc);
    if(list) vPortFree(list);
    return NULL;
  }
  sc->list = list;
  sc->n = 0;

  cyw43_wifi_scan_options_t opts = { 0 };
  if(cyw43_wifi_scan(&cyw43_state, &opts, sc, scan_cb)) {
    out(ctx, "ERROR: scan not possible right now (another scan running?)\r\n");
    vPortFree(list);
    vPortFree(sc);
    return NULL;
  }

  out(ctx, "scanning...\r\n");
  TickType_t start = xTaskGetTickCount();
  while(cyw43_wifi_scan_active(&cyw43_state)) {
    if(xTaskGetTickCount() - start > pdMS_TO_TICKS(SCAN_TIMEOUT_MS)) {
      // give up waiting, but leak the context (about 700 bytes) instead of freeing memory
      // the scan may still write to
      out(ctx, "ERROR: scan did not finish\r\n");
      return NULL;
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

  *count = sc->n;
  vPortFree(sc);
  return list;
}

static void cmd_scan(wifi_out_fn out, void *ctx) {
  int n = 0;
  net_t *list = scan_sorted(&n, out, ctx);
  if(!list) return;

  if(!n) out(ctx, "no networks found\r\n");
  for(int i = 0; i < n; i++) {
    char line[112];
    snprintf(line, sizeof(line), "%-32s %4d dBm  ch %2d  %-14s%s\r\n", list[i].ssid,
	     (int)list[i].rssi, (int)list[i].channel, mcu_hw_wifi_auth_str(list[i].auth),
	     saved_index(list[i].ssid) ? "  [saved]" : "");
    out(ctx, line);
  }
  vPortFree(list);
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

static const char *join_error_text(int err) {
  switch(err) {
  case PICO_ERROR_BADAUTH:  return "wrong password";
  case PICO_ERROR_TIMEOUT:  return "no answer (wrong password, WPA2 only, or out of range)";
  default:                  return "the join failed";
  }
}

// the password of a saved network, or NULL if it is not saved
static const char *saved_pass(const char *ssid) {
  int k = saved_index(ssid);
  return k ? inifile_config_get_str_n("wifi", "pass", k - 1) : NULL;
}

// Join a network. If that fails, go back to the one we were on (when it is saved, so its password
// is known). Returns true if the new network was joined. Over WiFi telnet the session of a join to a
// different network is lost; over Bluetooth it is not.
static bool join_with_revert(const char *ssid, const char *pass, wifi_out_fn out, void *ctx) {
  char prev[33] = "";
  const char *cur = mcu_hw_wifi_ssid();
  if(cur) { strncpy(prev, cur, sizeof(prev) - 1); prev[sizeof(prev) - 1] = '\0'; }

  char line[128];
  snprintf(line, sizeof(line), "joining %s...\r\n", ssid);
  out(ctx, line);

  // A phone hotspot often lets the first join or two time out: try again, saying so. Not after a wrong
  // password, which would fail the same way.
  int err = mcu_hw_wifi_join_quiet(ssid, pass, JOIN_TIMEOUT_MS);
  for(int attempt = 2; attempt <= JOIN_TRIES && (err == PICO_ERROR_TIMEOUT || err == PICO_ERROR_CONNECT_FAILED); attempt++) {
    snprintf(line, sizeof(line), "no answer from %s, trying again (%d of %d)...\r\n", ssid, attempt, JOIN_TRIES);
    out(ctx, line);
    vTaskDelay(pdMS_TO_TICKS(1000));
    err = mcu_hw_wifi_join_quiet(ssid, pass, JOIN_TIMEOUT_MS);
  }
  if(!err) {
    // a second look: a join that fails late (the chip reports BADAUTH after the first "up") must never
    // be reported as done, and above all never saved
    vTaskDelay(pdMS_TO_TICKS(1500));
    if(cyw43_tcpip_link_status(&cyw43_state, CYW43_ITF_STA) == CYW43_LINK_UP) {
      cmd_status(out, ctx);
      return true;
    }
    err = PICO_ERROR_BADAUTH;
  }

  snprintf(line, sizeof(line), "ERROR: could not join %s: %s\r\n", ssid, join_error_text(err));
  out(ctx, line);

  // Go back to where we were if that network is saved. Not when we only tried the saved login of that
  // same network (a retry would fail the same way); but a different password for the same name does go back.
  const char *prev_pass = prev[0] ? saved_pass(prev) : NULL;
  if(prev_pass && (strcmp(prev, ssid) || strcmp(prev_pass, pass))) {
    snprintf(line, sizeof(line), "going back to %s...\r\n", prev);
    out(ctx, line);
    if(mcu_hw_wifi_join_quiet(prev, prev_pass, JOIN_TIMEOUT_MS)) out(ctx, "ERROR: could not go back either\r\n");
    else cmd_status(out, ctx);
  }
  return false;
}

// wifi connect ["<ssid>"]: join a saved network, or the strongest saved one in range
static void cmd_connect(const char *args, wifi_out_fn out, void *ctx) {
  char ssid[40];
  if(only_spaces(args)) {
    int n = 0;
    net_t *list = scan_sorted(&n, out, ctx);
    if(!list) return;
    const char *pick = NULL;
    for(int i = 0; i < n && !pick; i++)
      if(saved_pass(list[i].ssid)) pick = list[i].ssid;
    if(!pick) {
      vPortFree(list);
      out(ctx, "ERROR: none of the saved networks is in range\r\n");
      return;
    }
    strncpy(ssid, pick, sizeof(ssid) - 1);
    ssid[sizeof(ssid) - 1] = '\0';
    vPortFree(list);
  } else {
    const char *p = next_arg(args, ssid, sizeof(ssid));
    if(!p || !only_spaces(p)) {
      out(ctx, "usage: wifi connect [\"<ssid>\"]\r\n");
      return;
    }
  }

  const char *pass = saved_pass(ssid);
  if(!pass) {
    out(ctx, "ERROR: not a saved network (use wifi join to try a new one)\r\n");
    return;
  }
  if(join_with_revert(ssid, pass, out, ctx)) out(ctx, "OK\r\n");
}

// wifi join "<ssid>" "<password>": try a new network, and save it only if it joined, so a typo can
// never replace a working entry
static void cmd_join(const char *args, wifi_out_fn out, void *ctx) {
  char ssid[40], pass[72];
  const char *p = next_arg(args, ssid, sizeof(ssid));
  p = p ? next_arg(p, pass, sizeof(pass)) : NULL;
  if(!p || !only_spaces(p)) {
    out(ctx, "usage: wifi join \"<ssid>\" \"<password>\"\r\n");
    return;
  }
  if(!join_with_revert(ssid, pass, out, ctx)) return;

  const char *old = saved_pass(ssid);
  if(!old || strcmp(old, pass)) {
    int r = inifile_wifi_save(ssid, pass);
    if(r != INIFILE_WIFI_OK) {
      out(ctx, "NOTE: joined, but not saved: ");
      out(ctx, save_error(r) + 7);                 // the message without its "ERROR: "
    }
  }
  out(ctx, "OK\r\n");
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
  else if(!strncasecmp(args, "connect", 7))     cmd_connect(args + 7, out, ctx);
  else if(!strncasecmp(args, "join", 4))        cmd_join(args + 4, out, ctx);
  else out(ctx, "usage: wifi [status|list|scan|add|forget|connect|join]\r\n");
}

#endif // ENABLE_WIFI
#endif // PICO

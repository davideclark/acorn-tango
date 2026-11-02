// BLE link to the touchscreen: a serial pipe between the GATT service and the command shell.
//
// Two threads meet here. BTstack's thread gets the radio events and is the only one that may call
// BTstack. The shell's thread (telnetd.c) reads and writes through two small ring buffers; when it
// has output it asks BTstack's thread to send (btstack_run_loop_execute_on_main_thread), and that
// thread sends one MTU-sized notification at a time as the radio is ready.
#ifdef ENABLE_BLE_LINK

#include <string.h>
#include "../debug.h"                  // before btstack.h: BTstack has a header with the same include guard
#include "FreeRTOS.h"
#include "semphr.h"
#include "task.h"
#include "btstack_config.h"
#include <btstack.h>
#include "ble/gatt-service/nordic_spp_service_server.h"
#include "ble_profile.h"
#include "ble_link.h"

#define RX_LEN       256               // client -> shell (a command line is at most 256)
#define TX_LEN       512               // shell -> client
#define CHUNK_MAX    180               // largest single notification we send
#define WRITE_WAIT_MS 3000             // give up on a stalled client after this

static SemaphoreHandle_t lock;         // protects the rings and the state below
static SemaphoreHandle_t rx_sem;       // given when the shell has something to look at

static uint8_t rx[RX_LEN], tx[TX_LEN];
static uint16_t rx_wr, rx_rd, tx_wr, tx_rd;      // free-running; used = wr - rd
static hci_con_handle_t con_handle = HCI_CON_HANDLE_INVALID;
static uint32_t session_id, session_count;
static bool pump_pending, send_requested;

static btstack_context_callback_registration_t pump_reg, send_reg;

// flags (LE general discoverable, no BR/EDR), then the 128-bit UART service UUID
static const uint8_t adv_data[] = {
  2, BLUETOOTH_DATA_TYPE_FLAGS, 0x06,
  17, BLUETOOTH_DATA_TYPE_COMPLETE_LIST_OF_128_BIT_SERVICE_CLASS_UUIDS,
  0x9e, 0xca, 0xdc, 0x24, 0x0e, 0xe5, 0xa9, 0xe0, 0x93, 0xf3, 0xa3, 0xb5, 0x01, 0x00, 0x40, 0x6e,
};
// the name goes in the scan response so the UUID fits in the advertisement
static const uint8_t scan_data[] = {
  17, BLUETOOTH_DATA_TYPE_COMPLETE_LOCAL_NAME,
  'A','m','i','g','a',' ','T','a','n','g','o',' ','P','i','c','o',
};

static inline uint16_t used(uint16_t wr, uint16_t rd) { return (uint16_t)(wr - rd); }

// ---- BTstack thread -------------------------------------------------------------------------

static void send_now(void *ctx);

// send the next chunk once the radio is ready
static void request_send(void) {
  if(send_requested || con_handle == HCI_CON_HANDLE_INVALID) return;
  send_requested = true;
  send_reg.callback = &send_now;
  nordic_spp_service_server_request_can_send_now(&send_reg, con_handle);
}

static void send_now(void *ctx) {
  (void)ctx;
  uint8_t chunk[CHUNK_MAX];
  send_requested = false;
  if(con_handle == HCI_CON_HANDLE_INVALID) return;

  uint16_t max = att_server_get_mtu(con_handle) - 3;
  if(max > CHUNK_MAX) max = CHUNK_MAX;

  xSemaphoreTake(lock, portMAX_DELAY);
  uint16_t n = used(tx_wr, tx_rd);
  if(n > max) n = max;
  for(uint16_t i = 0; i < n; i++) chunk[i] = tx[(tx_rd + i) % TX_LEN];
  xSemaphoreGive(lock);
  if(!n) return;

  if(nordic_spp_service_server_send(con_handle, chunk, n) == 0) {
    xSemaphoreTake(lock, portMAX_DELAY);
    tx_rd += n;                                  // consumed only once the stack took it
    bool more = used(tx_wr, tx_rd) != 0;
    xSemaphoreGive(lock);
    if(more) request_send();
  } else
    request_send();                              // not ready after all: try again when it is
}

static void pump(void *ctx) {
  (void)ctx;
  xSemaphoreTake(lock, portMAX_DELAY);
  pump_pending = false;                          // cleared first: later writes can schedule again
  bool any = used(tx_wr, tx_rd) != 0;
  xSemaphoreGive(lock);
  if(any) request_send();
}

static void spp_handler(uint8_t packet_type, uint16_t channel, uint8_t *packet, uint16_t size) {
  (void)channel;
  switch(packet_type) {
  case HCI_EVENT_PACKET:
    if(hci_event_packet_get_type(packet) != HCI_EVENT_GATTSERVICE_META) break;
    switch(hci_event_gattservice_meta_get_subevent_code(packet)) {
    case GATTSERVICE_SUBEVENT_SPP_SERVICE_CONNECTED:
      xSemaphoreTake(lock, portMAX_DELAY);
      con_handle = gattservice_subevent_spp_service_connected_get_con_handle(packet);
      rx_wr = rx_rd = tx_wr = tx_rd = 0;
      send_requested = false;
      session_id = ++session_count;
      xSemaphoreGive(lock);
      bt_debugf("BLE link connected, handle 0x%04x, session %lu", con_handle, (unsigned long)session_id);
      xSemaphoreGive(rx_sem);
      break;
    case GATTSERVICE_SUBEVENT_SPP_SERVICE_DISCONNECTED:
      bt_debugf("BLE link disconnected");
      xSemaphoreTake(lock, portMAX_DELAY);
      con_handle = HCI_CON_HANDLE_INVALID;
      session_id = 0;
      send_requested = false;
      xSemaphoreGive(lock);
      xSemaphoreGive(rx_sem);
      break;
    }
    break;
  case RFCOMM_DATA_PACKET:
    xSemaphoreTake(lock, portMAX_DELAY);
    for(uint16_t i = 0; i < size && used(rx_wr, rx_rd) < RX_LEN; i++)
      rx[rx_wr++ % RX_LEN] = packet[i];         // a full ring drops the rest: the client sent too much
    xSemaphoreGive(lock);
    xSemaphoreGive(rx_sem);
    break;
  }
}

void ble_link_init(void) {
  lock = xSemaphoreCreateMutex();
  rx_sem = xSemaphoreCreateBinary();
  pump_reg.callback = &pump;

  sm_init();
  att_server_init(profile_data, NULL, NULL);
  nordic_spp_service_server_init(&spp_handler);

  bd_addr_t any;
  memset(any, 0, sizeof(any));
  gap_advertisements_set_params(0x0030, 0x0030, 0, 0, any, 0x07, 0x00);   // 30 ms, connectable
  gap_advertisements_set_data(sizeof(adv_data), (uint8_t *)adv_data);
  gap_scan_response_set_data(sizeof(scan_data), (uint8_t *)scan_data);
  gap_advertisements_enable(1);
}

// ---- the shell's thread ---------------------------------------------------------------------

uint32_t ble_link_session(void) {
  if(!lock) return 0;
  xSemaphoreTake(lock, portMAX_DELAY);
  uint32_t s = session_id;
  xSemaphoreGive(lock);
  return s;
}

int ble_link_read(uint8_t *buf, int max, uint32_t timeout_ms) {
  if(!lock) { vTaskDelay(pdMS_TO_TICKS(timeout_ms)); return 0; }
  if(rx_wr == rx_rd) xSemaphoreTake(rx_sem, pdMS_TO_TICKS(timeout_ms));
  int n = 0;
  xSemaphoreTake(lock, portMAX_DELAY);
  while(n < max && used(rx_wr, rx_rd)) buf[n++] = rx[rx_rd++ % RX_LEN];
  xSemaphoreGive(lock);
  return n;
}

int ble_link_write(const void *buf, int len) {
  const uint8_t *p = buf;
  uint32_t waited = 0;
  while(len > 0) {
    xSemaphoreTake(lock, portMAX_DELAY);
    if(session_id == 0) { xSemaphoreGive(lock); return -1; }
    int room = TX_LEN - used(tx_wr, tx_rd), n = len < room ? len : room;
    for(int i = 0; i < n; i++) tx[tx_wr++ % TX_LEN] = p[i];
    bool schedule = n && !pump_pending;
    if(schedule) pump_pending = true;
    xSemaphoreGive(lock);
    p += n; len -= n;
    if(schedule) btstack_run_loop_execute_on_main_thread(&pump_reg);
    if(len) {                                    // ring full: let the radio drain it
      if(waited >= WRITE_WAIT_MS) return -1;
      vTaskDelay(pdMS_TO_TICKS(10));
      waited += 10;
    }
  }
  return 0;
}

void ble_link_flush(uint32_t timeout_ms) {
  for(uint32_t t = 0; t < timeout_ms; t += 10) {
    xSemaphoreTake(lock, portMAX_DELAY);
    bool empty = used(tx_wr, tx_rd) == 0 || session_id == 0;
    xSemaphoreGive(lock);
    if(empty) return;
    vTaskDelay(pdMS_TO_TICKS(10));
  }
}

#else
void ble_link_init(void) { }
#endif

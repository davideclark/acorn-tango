// BLE link to the touchscreen (spike: advertise, connect, echo).
#ifdef ENABLE_BLE_LINK

#include <string.h>
#include "../debug.h"              // before btstack.h: BTstack has a header with the same include guard
#include "btstack_config.h"
#include <btstack.h>
#include "ble/gatt-service/nordic_spp_service_server.h"
#include "ble_profile.h"
#include "ble_link.h"

#define BLE_ECHO_MAX 64

static hci_con_handle_t con_handle = HCI_CON_HANDLE_INVALID;
static btstack_context_callback_registration_t send_request;
static uint8_t echo_buf[BLE_ECHO_MAX];
static uint16_t echo_len;

// flags (LE general discoverable, no BR/EDR), name, then the 128-bit UART service UUID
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

static void can_send(void *ctx) {
  (void)ctx;
  if(con_handle != HCI_CON_HANDLE_INVALID && echo_len) {
    nordic_spp_service_server_send(con_handle, echo_buf, echo_len);
    echo_len = 0;
  }
}

static void spp_handler(uint8_t packet_type, uint16_t channel, uint8_t *packet, uint16_t size) {
  (void)channel;
  switch(packet_type) {
  case HCI_EVENT_PACKET:
    if(hci_event_packet_get_type(packet) != HCI_EVENT_GATTSERVICE_META) break;
    switch(hci_event_gattservice_meta_get_subevent_code(packet)) {
    case GATTSERVICE_SUBEVENT_SPP_SERVICE_CONNECTED:
      con_handle = gattservice_subevent_spp_service_connected_get_con_handle(packet);
      bt_debugf("BLE link connected, handle 0x%04x", con_handle);
      break;
    case GATTSERVICE_SUBEVENT_SPP_SERVICE_DISCONNECTED:
      bt_debugf("BLE link disconnected");
      con_handle = HCI_CON_HANDLE_INVALID;
      echo_len = 0;
      break;
    }
    break;
  case RFCOMM_DATA_PACKET:
    if(size > BLE_ECHO_MAX) size = BLE_ECHO_MAX;
    memcpy(echo_buf, packet, size);
    echo_len = size;
    bt_debugf("BLE link rx %u bytes", size);
    send_request.callback = &can_send;
    nordic_spp_service_server_request_can_send_now(&send_request, con_handle);
    break;
  }
}

void ble_link_init(void) {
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

#else
void ble_link_init(void) { }
#endif

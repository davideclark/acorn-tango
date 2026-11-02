#ifndef BLE_LINK_H
#define BLE_LINK_H

// BLE peripheral for the touchscreen: one serial-style GATT service (Nordic UART layout).
// Call from bluetooth_init(), after the other BTstack init and before hci_power_control().
void ble_link_init(void);

#endif // BLE_LINK_H

#ifndef BLEBridge_h
#define BLEBridge_h

#include <stdio.h>
#include <stdbool.h>
#include <stdint.h>

#ifdef __OBJC__
    #if __has_feature(modules)
        @import Foundation;
        @import CoreBluetooth;
    #else
        #import <Foundation/Foundation.h>
        #import <CoreBluetooth/CoreBluetooth.h>
    #endif
#endif

#include "libdivecomputer/common.h"
#include "libdivecomputer/iostream.h"
#include "libdivecomputer/custom.h"
#include "libdivecomputer/parser.h"
#include "configuredc.h"
#include "CoreBluetoothManagerProtocol.h"

// Array helper functions
static inline uint16_t array_uint16_le(const unsigned char array[]) {
    return array[0] | (array[1] << 8);
}

static inline uint32_t array_uint32_le(const unsigned char array[]) {
    return array[0] | (array[1] << 8) | (array[2] << 16) | (array[3] << 24);
}

static inline uint16_t array_uint16_be(const unsigned char array[]) {
    return (array[0] << 8) | array[1];
}

static inline uint32_t array_uint32_be(const unsigned char array[]) {
    return (array[0] << 24) | (array[1] << 16) | (array[2] << 8) | array[3];
}

// BLE object
//
// One per connection. `pending` holds the unread tail of a notification that
// was larger than the buffer `ble_read` was asked to fill; it is handed out on
// later reads before the manager is asked for more. Owned by this object:
// allocated by `ble_read`, freed once consumed or by `ble_purge`, `ble_close`
// or `freeBLEObject`. Accessed only from the single thread driving the device.
typedef struct ble_object {
    void* manager;
    unsigned char *pending;         // NULL when nothing is kept
    size_t pending_length;          // total bytes in `pending`
    size_t pending_offset;          // bytes of `pending` already returned
} ble_object_t;

// BLE object functions
ble_object_t* createBLEObject(void);
void freeBLEObject(ble_object_t* obj);

// BLE operations
dc_status_t ble_set_timeout(ble_object_t *io, int timeout);
dc_status_t ble_ioctl(ble_object_t *io, unsigned int request, void *data, size_t size);
dc_status_t ble_sleep(ble_object_t *io, unsigned int milliseconds);
dc_status_t ble_read(ble_object_t *io, void *data, size_t size, size_t *actual);
dc_status_t ble_purge(ble_object_t *io, dc_direction_t direction);
dc_status_t ble_write(ble_object_t *io, const void *data, size_t size, size_t *actual);
dc_status_t ble_close(ble_object_t *io);

// BLE setup functions
void initializeBLEManager(void);
bool ble_manager_is_set(void);  // whether setBLEManager has injected a manager
bool connectToBLEDevice(ble_object_t *io, const char *deviceAddress);
bool discoverServices(ble_object_t *io);
bool enableNotifications(ble_object_t *io);

#endif /* BLEBridge_h */

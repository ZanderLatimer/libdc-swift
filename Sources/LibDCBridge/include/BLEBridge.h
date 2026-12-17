#ifndef BLEBridge_h
#define BLEBridge_h

#include <stdbool.h>
#include <stddef.h>

#ifdef __OBJC__
    #if __has_feature(modules)
        @import Foundation;
    #else
        #import <Foundation/Foundation.h>
    #endif
#endif

#include "libdivecomputer/common.h"
#include "libdivecomputer/device.h"
#include "libdivecomputer/iostream.h"
#include "configuredc.h"
#include "CoreBluetoothManagerProtocol.h"

// BLE object
//
// One per connection. Accessed only from the single thread driving the device.
//
// `pending` holds the unread tail of a notification that was larger than the
// buffer `ble_read` was asked to fill; it is handed out on later reads before
// the manager is asked for more. Allocated by `ble_read`, freed once consumed
// or by `ble_purge`, `ble_close` or `freeBLEObject`.
typedef struct ble_object {
    void *manager;                  // retained until `freeBLEObject`
    char *name;                     // advertised name, owned; NULL if unknown
    dc_cancel_callback_t cancel;    // NULL when the device cannot be cancelled
    void *cancel_userdata;          // owned by whoever set `cancel`
    unsigned char *pending;         // NULL when nothing is kept
    size_t pending_length;          // total bytes in `pending`
    size_t pending_offset;          // bytes of `pending` already returned
} ble_object_t;

// BLE object functions

// Creates an object that uses the manager set with `setBLEManager`, or returns
// NULL if there is none.
ble_object_t* createBLEObject(void);
void freeBLEObject(ble_object_t* obj);

// Stores a copy of the advertised name, which some drivers ask for.
void setBLEObjectName(ble_object_t *obj, const char *name);

// BLE operations
dc_status_t ble_set_timeout(ble_object_t *io, int timeout);
dc_status_t ble_ioctl(ble_object_t *io, unsigned int request, void *data, size_t size);
dc_status_t ble_sleep(ble_object_t *io, unsigned int milliseconds);
dc_status_t ble_read(ble_object_t *io, void *data, size_t size, size_t *actual);
dc_status_t ble_purge(ble_object_t *io, dc_direction_t direction);
dc_status_t ble_write(ble_object_t *io, const void *data, size_t size, size_t *actual);
dc_status_t ble_close(ble_object_t *io);

// BLE setup functions
bool ble_manager_is_set(void);  // whether setBLEManager has injected a manager

// Connects and prepares the peripheral. On failure the manager has been told
// to close.
dc_status_t connectToBLEDevice(ble_object_t *io, const char *deviceAddress);

// Clears the manager set with `setBLEManager` if it is `manager`, which is only
// compared, never used.
void clearBLEManagerIfCurrent(const void *manager);

#endif /* BLEBridge_h */

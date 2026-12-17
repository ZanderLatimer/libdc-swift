#import "BLEBridge.h"
#import "BridgeLog.h"
#import <Foundation/Foundation.h>
#include <libdivecomputer/ble.h>
#include <limits.h>
#include <objc/runtime.h>
#include <os/lock.h>
#include <string.h>

typedef id<CoreBluetoothManagerProtocol> BLEManager;

// The manager for the next device opened. Set and read on different threads,
// so only touched while holding the lock.
static BLEManager nextManager = nil;
static os_unfair_lock nextManagerLock = OS_UNFAIR_LOCK_INIT;

/// Frees any bytes `ble_read` is holding back on `io` and resets the fields to
/// the empty state. Safe to call when nothing is held.
static void discardPendingBytes(ble_object_t *io) {
    free(io->pending);
    io->pending = NULL;
    io->pending_length = 0;
    io->pending_offset = 0;
}

/// The manager this connection was created with.
static BLEManager managerOf(ble_object_t *io) {
    return (__bridge BLEManager)io->manager;
}

static bool isCancelled(ble_object_t *io) {
    return io->cancel && io->cancel(io->cancel_userdata);
}

/// Why the manager produced no data: the user cancelled, the wait ran out, or
/// the connection failed. Only an adapter that applies the driver's timeouts
/// reports one, because drivers answer a timeout by trying again, and retrying
/// an adapter's own long wait would take minutes to fail.
static dc_status_t statusForMissingData(ble_object_t *io) {
    if (isCancelled(io)) {
        return DC_STATUS_CANCELLED;
    }
    BLEManager manager = managerOf(io);
    if ([manager respondsToSelector:@selector(setReadTimeout:)] && [manager getPeripheralReadyState]) {
        return DC_STATUS_TIMEOUT;
    }
    return DC_STATUS_IO;
}

void setBLEManager(BLEManager manager) {
    os_unfair_lock_lock(&nextManagerLock);
    BLEManager previous = nextManager;
    nextManager = manager;
    os_unfair_lock_unlock(&nextManagerLock);
    // Released here, outside the lock, in case its deallocation calls back in
    previous = nil;
}

void clearBLEManagerIfCurrent(const void *manager) {
    os_unfair_lock_lock(&nextManagerLock);
    BLEManager previous = nextManager;
    if ((__bridge const void *)nextManager == manager) {
        nextManager = nil;
    }
    os_unfair_lock_unlock(&nextManagerLock);
    previous = nil;
}

static BLEManager currentManager(void) {
    os_unfair_lock_lock(&nextManagerLock);
    BLEManager manager = nextManager;
    os_unfair_lock_unlock(&nextManagerLock);
    return manager;
}

bool ble_manager_is_set(void) {
    return currentManager() != nil;
}

ble_object_t* createBLEObject(void) {
    BLEManager manager = currentManager();
    if (!manager) {
        bridge_log(DC_LOGLEVEL_ERROR, "No BLE manager has been set; call setBLEManager first");
        return NULL;
    }
    ble_object_t* obj = calloc(1, sizeof(ble_object_t));
    if (!obj) return NULL;
    obj->manager = (__bridge_retained void *)manager;
    return obj;
}

void freeBLEObject(ble_object_t* obj) {
    if (obj) {
        discardPendingBytes(obj);
        free(obj->name);
        if (obj->manager) CFRelease(obj->manager);
        free(obj);
    }
}

void setBLEObjectName(ble_object_t *obj, const char *name) {
    if (!obj) return;
    free(obj->name);
    obj->name = name ? strdup(name) : NULL;
}

/// Runs the connection steps, leaving the caller to close on failure.
static dc_status_t connectManager(ble_object_t *io, NSString *address) {
    BLEManager manager = managerOf(io);

    if (![manager connectToDevice:address]) {
        bridge_log(DC_LOGLEVEL_ERROR, "Failed to connect to the device");
        return DC_STATUS_IO;
    }

    // Wait for connection to complete by checking peripheral ready state
    NSDate *timeout = [NSDate dateWithTimeIntervalSinceNow:10.0];
    while (![manager getPeripheralReadyState]) {
        if (isCancelled(io)) {
            return DC_STATUS_CANCELLED;
        }
        if (timeout.timeIntervalSinceNow <= 0) {
            bridge_log(DC_LOGLEVEL_ERROR, "Timed out waiting for the peripheral to be ready");
            return DC_STATUS_IO;
        }
        [NSThread sleepForTimeInterval:0.1];
    }

    if (![manager discoverServices]) {
        bridge_log(DC_LOGLEVEL_ERROR, "Service discovery failed");
        return DC_STATUS_IO;
    }

    if (![manager enableNotifications]) {
        bridge_log(DC_LOGLEVEL_ERROR, "Failed to enable notifications");
        return DC_STATUS_IO;
    }

    return isCancelled(io) ? DC_STATUS_CANCELLED : DC_STATUS_SUCCESS;
}

dc_status_t connectToBLEDevice(ble_object_t *io, const char *deviceAddress) {
    if (!io || !deviceAddress) {
        return DC_STATUS_INVALIDARGS;
    }

    // Nil if the bytes are not valid UTF-8
    NSString *address = [NSString stringWithUTF8String:deviceAddress];
    if (!address) {
        return DC_STATUS_INVALIDARGS;
    }

    dc_status_t status = connectManager(io, address);
    if (status != DC_STATUS_SUCCESS) {
        [managerOf(io) close];
    }
    return status;
}

dc_status_t ble_set_timeout(ble_object_t *io, int timeout) {
    if (!io) {
        return DC_STATUS_INVALIDARGS;
    }
    BLEManager manager = managerOf(io);
    if ([manager respondsToSelector:@selector(setReadTimeout:)]) {
        [manager setReadTimeout:timeout];
    }
    return DC_STATUS_SUCCESS;
}

/// Whether the manager has an optional method that a driver needs. Logs its
/// absence, because the driver's failure looks like an unsupported computer.
static bool implements(BLEManager manager, SEL method) {
    if ([manager respondsToSelector:method]) {
        return true;
    }
    bridge_log(DC_LOGLEVEL_WARNING, "This computer needs a method the BLE manager does not implement: %s", sel_getName(method));
    return false;
}

/// Copies text into a fixed-size buffer, cutting it short if needed and always
/// terminating it.
static dc_status_t copyText(const char *text, void *data, size_t size) {
    if (!text || text[0] == '\0') {
        return DC_STATUS_UNSUPPORTED;
    }
    memset(data, 0, size);
    strlcpy(data, text, size);
    return DC_STATUS_SUCCESS;
}

/// Reads a characteristic. `data` starts with its UUID and the value goes after
/// it. The value must be exactly the size the driver expects.
static dc_status_t readCharacteristic(ble_object_t *io, void *data, size_t size) {
    BLEManager manager = managerOf(io);
    if (!implements(manager, @selector(readCharacteristic:))) {
        return DC_STATUS_UNSUPPORTED;
    }
    if (size < sizeof(dc_ble_uuid_t)) {
        return DC_STATUS_INVALIDARGS;
    }

    NSUUID *uuid = [[NSUUID alloc] initWithUUIDBytes:data];
    NSData *value = [manager readCharacteristic:uuid];
    if (!value) {
        return statusForMissingData(io);
    }
    if (value.length != size - sizeof(dc_ble_uuid_t)) {
        bridge_log(DC_LOGLEVEL_ERROR, "Characteristic value is %zu bytes, expected %zu",
            (size_t)value.length, size - sizeof(dc_ble_uuid_t));
        return DC_STATUS_DATAFORMAT;
    }
    [value getBytes:(unsigned char *)data + sizeof(dc_ble_uuid_t) length:value.length];
    return DC_STATUS_SUCCESS;
}

/// Answers requests some drivers make beyond reading and writing. Anything the
/// manager cannot provide is DC_STATUS_UNSUPPORTED, which drivers that can do
/// without it accept.
dc_status_t ble_ioctl(ble_object_t *io, unsigned int request, void *data, size_t size) {
    if (!io || !data || size == 0) {
        return DC_STATUS_INVALIDARGS;
    }
    if (isCancelled(io)) {
        return DC_STATUS_CANCELLED;
    }

    BLEManager manager = managerOf(io);
    switch (request) {
    case DC_IOCTL_BLE_GET_NAME:
        return copyText(io->name, data, size);

    case DC_IOCTL_BLE_GET_PINCODE: {
        if (!implements(manager, @selector(requestPINCode))) {
            return DC_STATUS_UNSUPPORTED;
        }
        NSString *code = [manager requestPINCode];
        return code.length > 0 ? copyText(code.UTF8String, data, size) : DC_STATUS_CANCELLED;
    }

    case DC_IOCTL_BLE_GET_ACCESSCODE: {
        if (!implements(manager, @selector(storedAccessCode))) {
            return DC_STATUS_UNSUPPORTED;
        }
        NSData *code = [manager storedAccessCode];
        if (code.length != size) {
            return DC_STATUS_UNSUPPORTED;
        }
        [code getBytes:data length:size];
        return DC_STATUS_SUCCESS;
    }

    case DC_IOCTL_BLE_SET_ACCESSCODE:
        if (!implements(manager, @selector(storeAccessCode:))) {
            return DC_STATUS_UNSUPPORTED;
        }
        [manager storeAccessCode:[NSData dataWithBytes:data length:size]];
        return DC_STATUS_SUCCESS;

    case DC_IOCTL_BLE_CHARACTERISTIC_READ:
        return readCharacteristic(io, data, size);

    default:
        return DC_STATUS_UNSUPPORTED;
    }
}

dc_status_t ble_sleep(ble_object_t *io, unsigned int milliseconds) {
    [NSThread sleepForTimeInterval:milliseconds / 1000.0];
    return DC_STATUS_SUCCESS;
}

/// Reads at most `requested` bytes into `buffer` and reports the number
/// written in `*actual`, which never exceeds `requested`.
///
/// The manager returns whole BLE notifications, which may be larger than the
/// caller's buffer. The part that does not fit is held on `io` and returned
/// by the following reads, before the manager is asked for more. A read that
/// returns held bytes returns only those, so one read never spans two
/// notifications — packet-oriented drivers rely on that to find boundaries.
///
/// If the excess cannot be held because memory is exhausted, the read returns
/// `DC_STATUS_NOMEMORY` and the whole notification is lost; the download is
/// expected to fail rather than continue on a stream with a gap in it.
dc_status_t ble_read(ble_object_t *io, void *buffer, size_t requested, size_t *actual)
{
    if (!io || !buffer || !actual) {
        return DC_STATUS_INVALIDARGS;
    }

    *actual = 0;

    // A zero-byte read must not consume a notification.
    if (requested == 0) {
        return DC_STATUS_SUCCESS;
    }

    if (isCancelled(io)) {
        return DC_STATUS_CANCELLED;
    }

    // Serve bytes held back from an earlier notification first.
    if (io->pending) {
        size_t available = io->pending_length - io->pending_offset;
        size_t count = MIN(available, requested);
        memcpy(buffer, io->pending + io->pending_offset, count);
        io->pending_offset += count;
        if (io->pending_offset == io->pending_length) {
            discardPendingBytes(io);
        }
        *actual = count;
        return DC_STATUS_SUCCESS;
    }

    // The protocol takes an `int`; clamp so a large request cannot wrap negative.
    int managerRequest = (int)MIN(requested, (size_t)INT_MAX);
    NSData *partialData = [managerOf(io) readDataPartial:managerRequest];

    // Read the length once so every bound below agrees on it.
    size_t received = partialData ? partialData.length : 0;
    if (received == 0) {
        return statusForMissingData(io);
    }

    size_t count = MIN(received, requested);
    size_t excess = received - count;

    // Allocate the holding buffer before copying anything, so an allocation
    // failure leaves the caller's buffer and `io` untouched.
    if (excess > 0) {
        io->pending = malloc(excess);
        if (!io->pending) {
            return DC_STATUS_NOMEMORY;
        }
        memcpy(io->pending, (const unsigned char *)partialData.bytes + count, excess);
        io->pending_length = excess;
        io->pending_offset = 0;
    }

    memcpy(buffer, partialData.bytes, count);
    *actual = count;
    return DC_STATUS_SUCCESS;
}

/// Discards input that has been received but not yet read. Drivers call this
/// before sending a command so a stale reply cannot be read as the answer to
/// the new one. That covers bytes held by `ble_read` and, if the manager
/// supports it, notifications still queued there.
dc_status_t ble_purge(ble_object_t *io, dc_direction_t direction) {
    if (!io) {
        return DC_STATUS_INVALIDARGS;
    }
    if (direction & DC_DIRECTION_INPUT) {
        discardPendingBytes(io);
        BLEManager manager = managerOf(io);
        if ([manager respondsToSelector:@selector(purgeReceivedData)]) {
            [manager purgeReceivedData];
        }
    }
    return DC_STATUS_SUCCESS;
}

dc_status_t ble_write(ble_object_t *io, const void *data, size_t size, size_t *actual) {
    if (!io || !data || !actual) {
        if (actual) *actual = 0;
        return DC_STATUS_INVALIDARGS;
    }
    if (isCancelled(io)) {
        *actual = 0;
        return DC_STATUS_CANCELLED;
    }
    NSData *nsData = [NSData dataWithBytes:data length:size];

    if ([managerOf(io) writeData:nsData]) {
        *actual = size;
        return DC_STATUS_SUCCESS;
    } else {
        *actual = 0;
        return DC_STATUS_IO;
    }
}

dc_status_t ble_close(ble_object_t *io) {
    if (!io) return DC_STATUS_SUCCESS;
    // Held bytes belong to the connection being closed.
    discardPendingBytes(io);
    [managerOf(io) close];
    return DC_STATUS_SUCCESS;
}

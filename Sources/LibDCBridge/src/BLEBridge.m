#import "BLEBridge.h"
#import <Foundation/Foundation.h>
#include <limits.h>

static id<CoreBluetoothManagerProtocol> bleManager = nil;

/// Frees any bytes `ble_read` is holding back on `io` and resets the fields to
/// the empty state. Safe to call when nothing is held.
static void discardPendingBytes(ble_object_t *io) {
    free(io->pending);
    io->pending = NULL;
    io->pending_length = 0;
    io->pending_offset = 0;
}

void setBLEManager(id<CoreBluetoothManagerProtocol> manager) {
    bleManager = manager;
}

bool ble_manager_is_set(void) {
    return bleManager != nil;
}

void initializeBLEManager(void) {
    // No-op: manager is now injected via setBLEManager().
    // Kept for C bridge compatibility (called by configuredc.c).
}

ble_object_t* createBLEObject(void) {
    if (!bleManager) {
        NSLog(@"BLEBridge: No BLE manager has been injected. Call setBLEManager() first.");
        return NULL;
    }
    ble_object_t* obj = calloc(1, sizeof(ble_object_t));
    if (!obj) return NULL;
    obj->manager = (__bridge void *)bleManager;
    return obj;
}

void freeBLEObject(ble_object_t* obj) {
    if (obj) {
        discardPendingBytes(obj);
        free(obj);
    }
}

bool connectToBLEDevice(ble_object_t *io, const char *deviceAddress) {
    if (!io || !deviceAddress || !bleManager) {
        NSLog(@"BLEBridge: Invalid parameters or no manager injected");
        return false;
    }

    NSString *address = [NSString stringWithUTF8String:deviceAddress];

    bool success = [bleManager connectToDevice:address];
    if (!success) {
        NSLog(@"BLEBridge: Failed to connect to device");
        return false;
    }
    
    // Wait for connection to complete by checking peripheral ready state
    NSDate *timeout = [NSDate dateWithTimeIntervalSinceNow:10.0];
    while ([[NSDate date] compare:timeout] == NSOrderedAscending) {
        if ([bleManager getPeripheralReadyState]) {
            break;
        }
        [NSThread sleepForTimeInterval:0.1];
    }

    if (![bleManager getPeripheralReadyState]) {
        NSLog(@"BLEBridge: Timeout waiting for peripheral to be ready");
        [bleManager close];
        return false;
    }

    success = [bleManager discoverServices];
    if (!success) {
        NSLog(@"BLEBridge: Service discovery failed");
        [bleManager close];
        return false;
    }

    success = [bleManager enableNotifications];
    if (!success) {
        NSLog(@"BLEBridge: Failed to enable notifications");
        [bleManager close];
        return false;
    }
    
    return true;
}

bool discoverServices(ble_object_t *io) {
    if (!bleManager) return false;
    return [bleManager discoverServices];
}

bool enableNotifications(ble_object_t *io) {
    if (!bleManager) return false;
    return [bleManager enableNotifications];
}

dc_status_t ble_set_timeout(ble_object_t *io, int timeout) {
    return DC_STATUS_SUCCESS;
}

dc_status_t ble_ioctl(ble_object_t *io, unsigned int request, void *data, size_t size) {
    return DC_STATUS_UNSUPPORTED;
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
    if (!io || !buffer || !actual || !bleManager) {
        return DC_STATUS_INVALIDARGS;
    }

    *actual = 0;

    // A zero-byte read must not consume a notification.
    if (requested == 0) {
        return DC_STATUS_SUCCESS;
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
    NSData *partialData = [bleManager readDataPartial:managerRequest];

    // Read the length once so every bound below agrees on it.
    size_t received = partialData ? partialData.length : 0;
    if (received == 0) {
        return DC_STATUS_IO;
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
/// the new one. Only bytes held by `ble_read` can be discarded; packets still
/// queued inside the manager are out of reach of this protocol.
dc_status_t ble_purge(ble_object_t *io, dc_direction_t direction) {
    if (!io) {
        return DC_STATUS_INVALIDARGS;
    }
    if (direction & DC_DIRECTION_INPUT) {
        discardPendingBytes(io);
    }
    return DC_STATUS_SUCCESS;
}

dc_status_t ble_write(ble_object_t *io, const void *data, size_t size, size_t *actual) {
    if (!io || !data || !actual || !bleManager) {
        if (actual) *actual = 0;
        return DC_STATUS_INVALIDARGS;
    }
    NSData *nsData = [NSData dataWithBytes:data length:size];

    if ([bleManager writeData:nsData]) {
        *actual = size;
        return DC_STATUS_SUCCESS;
    } else {
        *actual = 0;
        return DC_STATUS_IO;
    }
}

dc_status_t ble_close(ble_object_t *io) {
    // Held bytes belong to the connection being closed.
    if (io) discardPendingBytes(io);
    if (!bleManager) return DC_STATUS_SUCCESS;
    [bleManager close];
    return DC_STATUS_SUCCESS;
}

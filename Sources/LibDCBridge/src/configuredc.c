#include "configuredc.h"
#include "BLEBridge.h"
#include "BridgeLog.h"
#include <libdivecomputer/device.h>
#include <libdivecomputer/descriptor.h>
#include <libdivecomputer/iostream.h>
#include <libdivecomputer/parser.h>
#include "iostream-private.h"
#include <limits.h>
#include <stdio.h>
#include <string.h>
#include <strings.h>
#include <stdlib.h>

/*--------------------------------------------------------------------
 * BLE stream structures
 *------------------------------------------------------------------*/
typedef struct ble_stream_t {
    dc_iostream_t base;
    ble_object_t *ble_object;
} ble_stream_t;

/*--------------------------------------------------------------------
 * Forward declarations for our custom vtable
 *------------------------------------------------------------------*/
static dc_status_t ble_stream_set_timeout   (dc_iostream_t *iostream, int timeout);
static dc_status_t ble_stream_read          (dc_iostream_t *iostream, void *data, size_t size, size_t *actual);
static dc_status_t ble_stream_write         (dc_iostream_t *iostream, const void *data, size_t size, size_t *actual);
static dc_status_t ble_stream_ioctl         (dc_iostream_t *iostream, unsigned int request, void *data_, size_t size_);
static dc_status_t ble_stream_purge         (dc_iostream_t *iostream, dc_direction_t direction);
static dc_status_t ble_stream_sleep         (dc_iostream_t *iostream, unsigned int milliseconds);
static dc_status_t ble_stream_close         (dc_iostream_t *iostream);

/*--------------------------------------------------------------------
 * Build custom vtable
 *------------------------------------------------------------------*/
static const dc_iostream_vtable_t ble_iostream_vtable = {
    .size          = sizeof(ble_stream_t),
    .set_timeout   = ble_stream_set_timeout,
    .set_break     = NULL,
    .set_dtr       = NULL,
    .set_rts       = NULL,
    .get_lines     = NULL,
    .get_available = NULL,
    .configure     = NULL,
    .poll          = NULL,
    .read          = ble_stream_read,
    .write         = ble_stream_write,
    .ioctl         = ble_stream_ioctl,
    .flush         = NULL,
    .purge         = ble_stream_purge,
    .sleep         = ble_stream_sleep,
    .close         = ble_stream_close,
};

/*--------------------------------------------------------------------
 * Creates a BLE iostream instance
 *------------------------------------------------------------------*/
static dc_status_t ble_iostream_create(dc_iostream_t **out, dc_context_t *context, ble_object_t *bleobj)
{
    // Allocated through libdivecomputer because dc_iostream_close frees it
    // with dc_iostream_deallocate after calling ble_stream_close.
    ble_stream_t *stream = (ble_stream_t *) dc_iostream_allocate(context, &ble_iostream_vtable, DC_TRANSPORT_BLE);
    if (!stream) {
        return DC_STATUS_NOMEMORY;
    }

    stream->ble_object = bleobj;

    *out = (dc_iostream_t *)stream;
    return DC_STATUS_SUCCESS;
}

/*--------------------------------------------------------------------
 * Sets the timeout for BLE operations
 *------------------------------------------------------------------*/
static dc_status_t ble_stream_set_timeout(dc_iostream_t *iostream, int timeout)
{
    ble_stream_t *s = (ble_stream_t *) iostream;
    return ble_set_timeout(s->ble_object, timeout);
}

/*--------------------------------------------------------------------
 * Reads data from the BLE device
 *------------------------------------------------------------------*/
static dc_status_t ble_stream_read(dc_iostream_t *iostream, void *data, size_t size, size_t *actual)
{
    ble_stream_t *s = (ble_stream_t *) iostream;
    return ble_read(s->ble_object, data, size, actual);
}

/*--------------------------------------------------------------------
 * Writes data to the BLE device
 *------------------------------------------------------------------*/
static dc_status_t ble_stream_write(dc_iostream_t *iostream, const void *data, size_t size, size_t *actual)
{
    ble_stream_t *s = (ble_stream_t *) iostream;
    return ble_write(s->ble_object, data, size, actual);
}

/*--------------------------------------------------------------------
 * Performs device-specific control operations
 *------------------------------------------------------------------*/
static dc_status_t ble_stream_ioctl(dc_iostream_t *iostream, unsigned int request, void *data_, size_t size_)
{
    ble_stream_t *s = (ble_stream_t *) iostream;
    return ble_ioctl(s->ble_object, request, data_, size_);
}

/*--------------------------------------------------------------------
 * Discards received data that has not yet been read
 *------------------------------------------------------------------*/
static dc_status_t ble_stream_purge(dc_iostream_t *iostream, dc_direction_t direction)
{
    ble_stream_t *s = (ble_stream_t *) iostream;
    return ble_purge(s->ble_object, direction);
}

/*--------------------------------------------------------------------
 * Suspends execution for specified duration
 *------------------------------------------------------------------*/
static dc_status_t ble_stream_sleep(dc_iostream_t *iostream, unsigned int milliseconds)
{
    ble_stream_t *s = (ble_stream_t *) iostream;
    return ble_sleep(s->ble_object, milliseconds);
}

/*--------------------------------------------------------------------
 * Closes the BLE stream and frees the BLE object. The stream itself is
 * freed by dc_iostream_close once this returns.
 *------------------------------------------------------------------*/
static dc_status_t ble_stream_close(dc_iostream_t *iostream)
{
    ble_stream_t *s = (ble_stream_t *) iostream;
    dc_status_t rc = ble_close(s->ble_object);
    freeBLEObject(s->ble_object);
    return rc;
}

/*--------------------------------------------------------------------
 * Connects to a dive computer and creates the stream its driver will use.
 * The stream takes the cancellation callback from `data`.
 *------------------------------------------------------------------*/
static dc_status_t ble_packet_open(device_data_t *data, const char *name, const char *devaddr) {
    // Without a manager createBLEObject fails too, but that is a missing
    // setBLEManager call, not an allocation failure.
    if (!ble_manager_is_set()) {
        return DC_STATUS_INVALIDARGS;
    }

    ble_object_t *io = createBLEObject();
    if (io == NULL) {
        return DC_STATUS_NOMEMORY;
    }
    setBLEObjectName(io, name);
    io->cancel = data->cancel;
    io->cancel_userdata = data->cancel_userdata;

    dc_status_t status = connectToBLEDevice(io, devaddr);
    if (status != DC_STATUS_SUCCESS) {
        freeBLEObject(io);
        return status;
    }

    status = ble_iostream_create(&data->iostream, data->context, io);
    if (status != DC_STATUS_SUCCESS) {
        ble_close(io);
        freeBLEObject(io);
    }
    return status;
}

/*--------------------------------------------------------------------
 * Asks the consumer for the fingerprint of the newest dive it already has
 * and gives it to the driver, which then stops at that dive. With none, or
 * one the driver refuses, every dive is downloaded. Takes ownership of the
 * buffer the consumer returns, replacing any earlier one.
 *------------------------------------------------------------------*/
static void apply_fingerprint(device_data_t *devdata, dc_device_t *device, unsigned int serial_number) {
    if (!devdata->lookup_fingerprint || !devdata->model) return;

    char serial[16];
    snprintf(serial, sizeof(serial), "%08x", serial_number);

    size_t fsize = 0;
    unsigned char *fingerprint = devdata->lookup_fingerprint(
        devdata->fingerprint_context, devdata->model, serial, &fsize);

    free(devdata->fingerprint);
    devdata->fingerprint = NULL;
    devdata->fsize = 0;
    // The driver keeps its own copy, which would outlast the one freed above
    dc_device_set_fingerprint(device, NULL, 0);

    if (!fingerprint || fsize == 0 || fsize > UINT_MAX) {
        free(fingerprint);
        return;
    }

    dc_status_t status = dc_device_set_fingerprint(device, fingerprint, (unsigned int)fsize);
    if (status != DC_STATUS_SUCCESS) {
        bridge_log(DC_LOGLEVEL_WARNING, "The driver refused the fingerprint, so every dive will be downloaded: %d", status);
    }
    devdata->fingerprint = fingerprint;
    devdata->fsize = (unsigned int)fsize;
}

/*--------------------------------------------------------------------
 * Event callback wrapper
 *------------------------------------------------------------------*/
static void ble_device_event_cb(dc_device_t *device, dc_event_type_t event, const void *data, void *userdata)
{
    device_data_t *devdata = (device_data_t *)userdata;
    if (!devdata) return;
    
    switch (event) {
    case DC_EVENT_DEVINFO:
        {
            const dc_event_devinfo_t *devinfo = (const dc_event_devinfo_t *)data;
            devdata->devinfo = *devinfo;
            devdata->have_devinfo = 1;
            
            apply_fingerprint(devdata, device, devinfo->serial);
        }
        break;
    case DC_EVENT_PROGRESS:
        {
            const dc_event_progress_t *progress = (const dc_event_progress_t *)data;
            devdata->progress = *progress;
            devdata->have_progress = 1;
        }
        break;
    default:
        break;
    }
}

/*--------------------------------------------------------------------
 * Closes and frees resources associated with a device_data structure,
 * leaving the structure itself allocated with its owning pointers NULL.
 * Other fields keep their values; open_ble_device clears them before
 * reusing the structure. Closes in dependency
 * order: the device (which may still send a shutdown command and holds
 * `data` as its event context), then the stream it talks through, then
 * the allocations `data` owns, then the context everything was created in.
 * Returns the first failure from closing the device or the stream;
 * everything is freed regardless.
 *------------------------------------------------------------------*/
static dc_status_t close_device_data(device_data_t *data) {
    dc_status_t rc = DC_STATUS_SUCCESS;

    if (!data) return DC_STATUS_SUCCESS;

    // A cancelled device must still receive its shutdown command
    if (data->iostream) {
        ((ble_stream_t *)data->iostream)->ble_object->cancel = NULL;
    }

    if (data->device) {
        rc = dc_device_close(data->device);
        data->device = NULL;
    }
    if (data->iostream) {
        dc_status_t stream_rc = dc_iostream_close(data->iostream);
        if (rc == DC_STATUS_SUCCESS) {
            rc = stream_rc;
        }
        data->iostream = NULL;
    }

    if (data->fingerprint) {
        free(data->fingerprint);
        data->fingerprint = NULL;
        data->fsize = 0;
    }
    
    if (data->descriptor) {
        dc_descriptor_free(data->descriptor);
        data->descriptor = NULL;
    }
    
    if (data->model) {
        free((void*)data->model);
        data->model = NULL;
    }

    if (data->context) {
        dc_context_free(data->context);
        data->context = NULL;
    }

    return rc;
}

/*--------------------------------------------------------------------
 * Closes a device opened by open_ble_device_with_identification and
 * frees it
 *------------------------------------------------------------------*/
dc_status_t close_ble_device(device_data_t *data) {
    if (!data) {
        return DC_STATUS_INVALIDARGS;
    }

    // Before closing, while the stream still retains the manager
    if (data->iostream) {
        clearBLEManagerIfCurrent(((ble_stream_t *)data->iostream)->ble_object->manager);
    }

    dc_status_t rc = close_device_data(data);
    free(data);
    return rc;
}

/*--------------------------------------------------------------------
 * Opens a BLE device of a known family and model. `data` is cleared first;
 * on failure everything it owns has been freed.
 *------------------------------------------------------------------*/
static dc_status_t open_ble_device(device_data_t *data, const char *name, const char *devaddr,
    dc_family_t family, unsigned int model, dc_cancel_callback_t cancel, void *cancel_userdata) {
    dc_status_t rc;
    dc_descriptor_t *descriptor = NULL;

    memset(data, 0, sizeof(device_data_t));
    data->cancel = cancel;
    data->cancel_userdata = cancel_userdata;

    // Create context
    rc = dc_context_new(&data->context);
    if (rc != DC_STATUS_SUCCESS) {
        bridge_log(DC_LOGLEVEL_ERROR, "Failed to create a context: %d", rc);
        return rc;
    }
    bridge_log_attach(data->context);

    // Get descriptor for the device
    rc = find_descriptor_by_model(&descriptor, family, model);
    if (rc != DC_STATUS_SUCCESS) {
        close_device_data(data);
        return rc;
    }

    // Store descriptor immediately so close_device_data can free it on failure
    data->descriptor = descriptor;

    // Create BLE iostream
    rc = ble_packet_open(data, name, devaddr);
    if (rc != DC_STATUS_SUCCESS) {
        bridge_log(DC_LOGLEVEL_ERROR, "Failed to open the BLE connection: %d", rc);
        close_device_data(data);
        return rc;
    }

    // Use dc_device_open to handle device-specific opening
    rc = dc_device_open(&data->device, data->context, descriptor, data->iostream);
    if (rc != DC_STATUS_SUCCESS) {
        bridge_log(DC_LOGLEVEL_ERROR, "Failed to open the device: %d", rc);
        close_device_data(data);
        return rc;
    }

    // Set up event handler
    rc = dc_device_set_events(data->device, DC_EVENT_DEVINFO | DC_EVENT_PROGRESS, ble_device_event_cb, data);
    if (rc == DC_STATUS_SUCCESS && cancel) {
        rc = dc_device_set_cancel(data->device, cancel, cancel_userdata);
    }
    if (rc != DC_STATUS_SUCCESS) {
        bridge_log(DC_LOGLEVEL_ERROR, "Failed to set the device's callbacks: %d", rc);
        close_device_data(data);
        return rc;
    }

    // Store model string from descriptor
    if (descriptor) {
        const char *vendor = dc_descriptor_get_vendor(descriptor);
        const char *product = dc_descriptor_get_product(descriptor);
        if (vendor && product) {
            // Allocate space for "Vendor Product"
            size_t len = strlen(vendor) + strlen(product) + 2;  // +2 for space and null terminator
            char *full_name = malloc(len);
            if (full_name) {
                snprintf(full_name, len, "%s %s", vendor, product);
                data->model = full_name;  // Store full name
            }
        }
    }

    return DC_STATUS_SUCCESS;
}

/*--------------------------------------------------------------------
 * Helper function to find a matching device descriptor
 *------------------------------------------------------------------*/
dc_status_t find_descriptor_by_model(dc_descriptor_t **out_descriptor,
    dc_family_t family, unsigned int model) {
    
    dc_iterator_t *iterator = NULL;
    dc_descriptor_t *descriptor = NULL;
    dc_status_t rc;

    if (!out_descriptor) {
        return DC_STATUS_INVALIDARGS;
    }

    rc = dc_descriptor_iterator(&iterator);
    if (rc != DC_STATUS_SUCCESS) {
        bridge_log(DC_LOGLEVEL_ERROR, "Failed to create a descriptor iterator: %d", rc);
        return rc;
    }

    while ((rc = dc_iterator_next(iterator, &descriptor)) == DC_STATUS_SUCCESS) {
        if (dc_descriptor_get_type(descriptor) == family &&
            dc_descriptor_get_model(descriptor) == model) {
            *out_descriptor = descriptor;
            dc_iterator_free(iterator);
            return DC_STATUS_SUCCESS;
        }
        dc_descriptor_free(descriptor);
    }

    bridge_log(DC_LOGLEVEL_WARNING, "No descriptor for family %d, model %u", (int)family, model);
    dc_iterator_free(iterator);
    return DC_STATUS_UNSUPPORTED;
}

// The bytes of an Oceanic dive that can hold its date, for any model
#define OCEANIC_DATE_SIZE 16

/*--------------------------------------------------------------------
 * Creates a dive data parser for a specific device model
 *------------------------------------------------------------------*/
dc_status_t create_parser_for_device(dc_parser_t **parser, dc_context_t *context,
    dc_family_t family, unsigned int model, const unsigned char *data, size_t size)
{
    dc_status_t rc;
    dc_descriptor_t *descriptor = NULL;

    if (!parser || !data) {
        return DC_STATUS_INVALIDARGS;
    }

    // The Oceanic driver reads the date without checking that it is there
    bool is_oceanic = family == DC_FAMILY_OCEANIC_ATOM2 || family == DC_FAMILY_PELAGIC_I330R;
    if (size < (is_oceanic ? OCEANIC_DATE_SIZE : 1)) {
        bridge_log(DC_LOGLEVEL_ERROR, "The dive is too short to read: %zu bytes", size);
        return DC_STATUS_DATAFORMAT;
    }

    rc = find_descriptor_by_model(&descriptor, family, model);
    if (rc != DC_STATUS_SUCCESS) {
        return rc;
    }

    // The parser copies what it needs, so it does not outlive the descriptor
    rc = dc_parser_new2(parser, context, descriptor, data, size);
    dc_descriptor_free(descriptor);

    return rc;
}

/*--------------------------------------------------------------------
 * Matching of advertised BLE names. Comparisons ignore case, as
 * libdivecomputer's own name filters do.
 *------------------------------------------------------------------*/
struct name_pattern {
    const char *pattern;
    const char *vendor;
    const char *product;
    enum {
        MATCH_EXACT,         // The whole name
        MATCH_PREFIX,        // The start of the name
        MATCH_PREFIX_NUMBER, // The start of the name, then digits only
        MATCH_CONTAINS       // Anywhere in the name
    } match_type;
};

// Known names. Order matters: the first match wins, so a longer name comes
// before any shorter name it starts with. Short codes are matched exactly
// because they are common fragments of other products' names. Every row must
// name a vendor and product that exist in libdivecomputer's descriptor table.
static const struct name_pattern name_patterns[] = {
    // Shearwater dive computers
    { "Predator", "Shearwater", "Predator", MATCH_PREFIX },
    { "Perdix 2", "Shearwater", "Perdix 2", MATCH_PREFIX },
    { "Petrel 3", "Shearwater", "Petrel 3", MATCH_PREFIX },
    { "Petrel", "Shearwater", "Petrel 2", MATCH_PREFIX },
    { "Perdix", "Shearwater", "Perdix", MATCH_PREFIX },
    { "Teric", "Shearwater", "Teric", MATCH_PREFIX },
    { "Peregrine TX", "Shearwater", "Peregrine TX", MATCH_PREFIX },
    { "Peregrine", "Shearwater", "Peregrine", MATCH_PREFIX },
    { "NERD 2", "Shearwater", "Nerd 2", MATCH_PREFIX },
    { "NERD", "Shearwater", "Nerd", MATCH_PREFIX },
    { "Tern", "Shearwater", "Tern", MATCH_PREFIX },
    
    // Suunto dive computers
    { "EON Steel Black", "Suunto", "EON Steel Black", MATCH_PREFIX },
    { "EON Steel", "Suunto", "EON Steel", MATCH_PREFIX },
    { "Suunto D5", "Suunto", "D5", MATCH_PREFIX },
    { "EON Core", "Suunto", "EON Core", MATCH_PREFIX },
    
    // Scubapro dive computers
    { "G2 TEK", "Scubapro", "G2 TEK", MATCH_EXACT },
    { "G2", "Scubapro", "G2", MATCH_EXACT },
    { "HUD", "Scubapro", "G2 HUD", MATCH_EXACT },
    { "Galileo 3", "Scubapro", "G3", MATCH_EXACT },
    { "G3", "Scubapro", "G3", MATCH_EXACT },
    { "Aladin", "Scubapro", "Aladin Sport Matrix", MATCH_EXACT },
    { "A1", "Scubapro", "Aladin A1", MATCH_EXACT },
    { "A2", "Scubapro", "Aladin A2", MATCH_EXACT },
    { "Luna 2.0 AI", "Scubapro", "Luna 2.0 AI", MATCH_EXACT },
    { "Luna 2.0", "Scubapro", "Luna 2.0", MATCH_EXACT },
    
    // Mares dive computers
    { "Mares Genius", "Mares", "Genius", MATCH_PREFIX },
    { "Sirius", "Mares", "Sirius", MATCH_PREFIX },
    { "Quad Ci", "Mares", "Quad Ci", MATCH_PREFIX },
    { "Quad2", "Mares", "Quad 2", MATCH_PREFIX },
    { "Puck4", "Mares", "Puck 4", MATCH_PREFIX },
    { "Puck Lite", "Mares", "Puck Lite", MATCH_PREFIX },
    { "Puck Pro U", "Mares", "Puck Pro Ultra", MATCH_PREFIX },
    { "Puck Pro EZ", "Mares", "Puck Pro EZ", MATCH_PREFIX },
    { "Puck Air", "Mares", "Puck Air 2", MATCH_PREFIX },
    // Older Pucks connect through a "Mares bluelink pro" adapter, so any other
    // name starting "Puck" is a recent one
    { "Puck", "Mares", "Puck 4", MATCH_PREFIX },
    
    // Cressi dive computers
    { "CARESIO_", "Cressi", "Cartesio", MATCH_PREFIX },
    { "GOA_", "Cressi", "Goa", MATCH_PREFIX },
    { "Leonardo", "Cressi", "Leonardo 2.0", MATCH_CONTAINS },
    { "Donatello", "Cressi", "Donatello", MATCH_CONTAINS },
    { "Michelangelo", "Cressi", "Michelangelo", MATCH_CONTAINS },
    { "Neon", "Cressi", "Neon", MATCH_PREFIX },
    { "Nepto", "Cressi", "Nepto", MATCH_PREFIX },
    
    // Heinrichs Weikamp dive computers. The OSTC 2N has no Bluetooth, so a
    // name starting "OSTC 2-" is an OSTC 2.
    { "OSTC 3", "Heinrichs Weikamp", "OSTC Plus", MATCH_PREFIX },
    { "OSTC s#", "Heinrichs Weikamp", "OSTC Sport", MATCH_PREFIX },
    { "OSTC s ", "Heinrichs Weikamp", "OSTC Sport", MATCH_PREFIX },
    { "OSTC 4-", "Heinrichs Weikamp", "OSTC 4", MATCH_PREFIX },
    { "OSTC 5", "Heinrichs Weikamp", "OSTC 5", MATCH_PREFIX },
    { "OSTC", "Heinrichs Weikamp", "OSTC 2", MATCH_PREFIX },
    
    // Deepblu dive computers
    { "COSMIQ", "Deepblu", "Cosmiq+", MATCH_PREFIX },
    
    // Oceans dive computers
    { "S1", "Oceans", "S1", MATCH_PREFIX },
    
    // McLean dive computers
    { "McLean Extreme", "McLean", "Extreme", MATCH_PREFIX },
    
    // Tecdiving dive computers
    { "DiveComputer", "Tecdiving", "DiveComputer.eu", MATCH_PREFIX },
    
    // Ratio dive computers
    { "DS", "Ratio", "iX3M 2021 GPS Easy", MATCH_PREFIX_NUMBER },
    { "IX5M", "Ratio", "iX3M 2021 GPS Easy", MATCH_PREFIX_NUMBER },
    { "RATIO-", "Ratio", "iX3M 2021 GPS Easy", MATCH_PREFIX_NUMBER },
    
    // Divesoft dive computers
    { "Freedom", "Divesoft", "Freedom", MATCH_PREFIX },
    { "Liberty", "Divesoft", "Liberty", MATCH_PREFIX },
    
    // Deep Six and the brands that share its hardware
    { "EXCURSION", "Deep Six", "Excursion", MATCH_EXACT },
    { "Crest-CR4", "Crest", "CR-4", MATCH_EXACT },
    { "CENTAURI", "Genesis", "Centauri", MATCH_EXACT },
    { "ALPHA", "Scorpena", "Alpha", MATCH_EXACT }
};

static bool name_matches(const char *name, const struct name_pattern *pattern) {
    size_t length = strlen(pattern->pattern);

    switch (pattern->match_type) {
    case MATCH_EXACT:
        return strcasecmp(name, pattern->pattern) == 0;
    case MATCH_PREFIX:
        return strncasecmp(name, pattern->pattern, length) == 0;
    case MATCH_PREFIX_NUMBER:
        return strncasecmp(name, pattern->pattern, length) == 0 &&
            strspn(name + length, "0123456789") == strlen(name + length);
    case MATCH_CONTAINS:
        return strcasestr(name, pattern->pattern) != NULL;
    }

    return false;
}

/*--------------------------------------------------------------------
 * Whether a descriptor is the model the advertised name encodes, for the
 * families that put their model number in the name. libdivecomputer's
 * filter only tells whether the name belongs to the family as a whole, so
 * without this every such name would resolve to the family's first model.
 * Returns true for families that do not encode a model.
 *------------------------------------------------------------------*/
static bool name_encodes_model(const char *name, dc_descriptor_t *descriptor) {
    unsigned int model = dc_descriptor_get_model(descriptor);
    char code[16];

    switch (dc_descriptor_get_type(descriptor)) {
    case DC_FAMILY_OCEANIC_ATOM2:
    case DC_FAMILY_PELAGIC_I330R:
        // Two letters giving the model number, then the serial number
        snprintf(code, sizeof(code), "%c%c", (int)((model >> 8) & 0xFF), (int)(model & 0xFF));
        return strncasecmp(name, code, 2) == 0;
    case DC_FAMILY_CRESSI_GOA:
        // The model number in hexadecimal, an underscore, then the serial
        snprintf(code, sizeof(code), "%x_", model);
        return strncasecmp(name, code, strlen(code)) == 0;
    case DC_FAMILY_HALCYON_SYMBIOS:
        // "H" and the model number, or a serial number with the model number
        // as its fifth and sixth digits
        snprintf(code, sizeof(code), "H%02u", model);
        return strncasecmp(name, code, 3) == 0 ||
            (strlen(name) >= 6 && strncmp(name + 4, code + 1, 2) == 0);
    default:
        return true;
    }
}

dc_status_t find_descriptor_by_name(dc_descriptor_t **out_descriptor, const char *name) {
    dc_iterator_t *iterator = NULL;
    dc_descriptor_t *descriptor = NULL;
    dc_status_t rc;

    if (!out_descriptor || !name) {
        return DC_STATUS_INVALIDARGS;
    }

    // First try to match against known patterns
    for (size_t i = 0; i < sizeof(name_patterns)/sizeof(name_patterns[0]); i++) {
        if (!name_matches(name, &name_patterns[i])) {
            continue;
        }

        // Create iterator to find matching descriptor
        rc = dc_descriptor_iterator(&iterator);
        if (rc != DC_STATUS_SUCCESS) {
            bridge_log(DC_LOGLEVEL_ERROR, "Failed to create a descriptor iterator: %d", rc);
            return rc;
        }

        while ((rc = dc_iterator_next(iterator, &descriptor)) == DC_STATUS_SUCCESS) {
            const char *vendor = dc_descriptor_get_vendor(descriptor);
            const char *product = dc_descriptor_get_product(descriptor);

            if (vendor && product &&
                strcmp(vendor, name_patterns[i].vendor) == 0 &&
                strcmp(product, name_patterns[i].product) == 0) {
                *out_descriptor = descriptor;
                dc_iterator_free(iterator);
                return DC_STATUS_SUCCESS;
            }
            dc_descriptor_free(descriptor);
        }
        dc_iterator_free(iterator);
    }

    // Fall back to libdivecomputer's own filters if no pattern matches
    rc = dc_descriptor_iterator(&iterator);
    if (rc != DC_STATUS_SUCCESS) {
        return rc;
    }

    while ((rc = dc_iterator_next(iterator, &descriptor)) == DC_STATUS_SUCCESS) {
        unsigned int transports = dc_descriptor_get_transports(descriptor);
        
        if ((transports & DC_TRANSPORT_BLE) &&
            dc_descriptor_filter(descriptor, DC_TRANSPORT_BLE, name) &&
            name_encodes_model(name, descriptor)) {
            *out_descriptor = descriptor;
            dc_iterator_free(iterator);
            return DC_STATUS_SUCCESS;
        }
        dc_descriptor_free(descriptor);
    }

    dc_iterator_free(iterator);
    return DC_STATUS_UNSUPPORTED;
}

/*--------------------------------------------------------------------
 * Gets device family and model for a BLE device by name
 *------------------------------------------------------------------*/
dc_status_t get_device_info_from_name(const char *name, dc_family_t *family, unsigned int *model) {
    dc_descriptor_t *descriptor = NULL;
    dc_status_t rc;

    if (!family || !model) {
        return DC_STATUS_INVALIDARGS;
    }

    rc = find_descriptor_by_name(&descriptor, name);
    if (rc != DC_STATUS_SUCCESS) {
        return rc;
    }

    *family = dc_descriptor_get_type(descriptor);
    *model = dc_descriptor_get_model(descriptor);
    dc_descriptor_free(descriptor);
    return DC_STATUS_SUCCESS;
}

/*--------------------------------------------------------------------
 * Gets formatted display name for a device (vendor + product)
 *------------------------------------------------------------------*/
char* get_formatted_device_name(const char *name) {
    dc_descriptor_t *descriptor = NULL;
    dc_status_t rc;
    char *result = NULL;

    rc = find_descriptor_by_name(&descriptor, name);
    if (rc != DC_STATUS_SUCCESS) {
        return NULL;
    }

    const char *vendor = dc_descriptor_get_vendor(descriptor);
    const char *product = dc_descriptor_get_product(descriptor);
    
    if (vendor && product) {
        size_t len = strlen(vendor) + strlen(product) + 2; // +2 for space and null terminator
        result = (char*)malloc(len);
        if (result) {
            snprintf(result, len, "%s %s", vendor, product);
        }
    }

    dc_descriptor_free(descriptor);
    return result;
}

/*--------------------------------------------------------------------
 * Helper function to open BLE device with stored or identified configuration
 *------------------------------------------------------------------*/
dc_status_t open_ble_device_with_identification(device_data_t **out_data,
    const char *name, const char *address,
    dc_family_t stored_family, unsigned int stored_model,
    dc_cancel_callback_t cancel, void *cancel_userdata)
{
    if (!out_data || !name || !address) {
        return DC_STATUS_INVALIDARGS;
    }
    *out_data = NULL;

    device_data_t *data = (device_data_t*)calloc(1, sizeof(device_data_t));
    if (!data) return DC_STATUS_NOMEMORY;
    
    dc_family_t family;
    unsigned int model;
    dc_status_t rc;
    dc_status_t stored_rc = DC_STATUS_SUCCESS;
    
    // Try stored configuration first if provided. Model 0 is a valid model
    // number for several families, so only the family marks it as absent.
    if (stored_family != DC_FAMILY_NULL) {
        stored_rc = open_ble_device(data, name, address, stored_family, stored_model, cancel, cancel_userdata);
        if (stored_rc == DC_STATUS_SUCCESS) {
            *out_data = data;
            return DC_STATUS_SUCCESS;
        }
        if (stored_rc == DC_STATUS_CANCELLED) {
            free(data);
            return stored_rc;
        }
    }
    
    // Fall back to identification if stored config failed or wasn't provided.
    // If the name is not recognised the fallback cannot start, so the stored
    // attempt's failure, if there was one, is the cause to report.
    rc = get_device_info_from_name(name, &family, &model);
    if (rc != DC_STATUS_SUCCESS) {
        free(data);
        return stored_rc != DC_STATUS_SUCCESS ? stored_rc : rc;
    }
    
    rc = open_ble_device(data, name, address, family, model, cancel, cancel_userdata);
    if (rc != DC_STATUS_SUCCESS) {
        free(data);
        return rc;
    }
    
    *out_data = data;
    return DC_STATUS_SUCCESS;
}
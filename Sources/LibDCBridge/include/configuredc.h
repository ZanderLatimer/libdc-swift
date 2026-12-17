#ifndef CONFIGUREDC_H
#define CONFIGUREDC_H

/*--------------------------------------------------------------------
 * Includes
 *------------------------------------------------------------------*/
#include <stdbool.h>
#include <stdint.h>
#include <libdivecomputer/common.h>
#include <libdivecomputer/iostream.h>
#include <libdivecomputer/context.h>
#include <libdivecomputer/descriptor.h>
#include <libdivecomputer/device.h>
#include <libdivecomputer/parser.h>
#include <libdivecomputer/iterator.h>

#ifdef __cplusplus
extern "C" {
#endif

/*--------------------------------------------------------------------
 * Type Definitions
 *------------------------------------------------------------------*/
typedef struct {
    dc_device_t *device;
    dc_context_t *context;
    dc_iostream_t *iostream;
    dc_descriptor_t *descriptor;
    
    // device info
    int have_devinfo;
    dc_event_devinfo_t devinfo;
    int have_progress;
    dc_event_progress_t progress;
    
    // fingerprints
    unsigned char *fingerprint;  // The one given to the driver; owned
    unsigned int fsize;
    void *fingerprint_context;  // Context to pass to lookup function
    // Returns the newest known dive's fingerprint, or NULL. The buffer must come
    // from malloc; ownership passes to this structure. Look it up by serial:
    // device_type can name another product with the same model number.
    unsigned char *(*lookup_fingerprint)(void *context, const char *device_type, const char *serial, size_t *size);
    
    // device identification
    const char *model;     // Model string (from descriptor)

    // cancellation
    dc_cancel_callback_t cancel;
    void *cancel_userdata;
} device_data_t;

/*--------------------------------------------------------------------
 * Logging
 *------------------------------------------------------------------*/
typedef void (*bridge_log_handler_t)(dc_loglevel_t level, const char *message);

/**
 * Sets where messages from this package and libdivecomputer go. There is no
 * logging until this is called. Messages can arrive on any thread.
 * @param handler: Receives each message, or NULL to stop logging
 * @param level: The most detailed level wanted. An open device keeps the level
 *               in force when it was opened for its driver's messages.
 */
void set_bridge_log_handler(bridge_log_handler_t handler, dc_loglevel_t level);

/*--------------------------------------------------------------------
 * Device Descriptor Functions
 *------------------------------------------------------------------*/
/**
 * Finds a device descriptor by family and model
 * @param out_descriptor: Output parameter for found descriptor
 * @param family: Device family to match
 * @param model: Device model to match
 * @return DC_STATUS_SUCCESS on success
 * @note Release the descriptor with dc_descriptor_free once done with it. It
 *       points into a read-only table shared by every caller, so it must
 *       never be modified, and today releasing it does nothing.
 */
dc_status_t find_descriptor_by_model(dc_descriptor_t **out_descriptor, 
    dc_family_t family, unsigned int model);

/**
 * Finds a device descriptor by advertised BLE device name
 * @param out_descriptor: Output parameter for found descriptor
 * @param name: Device name to match
 * @return DC_STATUS_SUCCESS on success
 * @note Release the descriptor with dc_descriptor_free once done with it. It
 *       points into a read-only table shared by every caller, so it must
 *       never be modified, and today releasing it does nothing.
 */
dc_status_t find_descriptor_by_name(dc_descriptor_t **out_descriptor, const char *name);

/*--------------------------------------------------------------------
 * BLE Device Functions
 *------------------------------------------------------------------*/
/**
 * Gets device family and model information from BLE name
 * @param name: Device name to identify
 * @param family: Output parameter for device family
 * @param model: Output parameter for device model
 * @return DC_STATUS_SUCCESS on success, DC_STATUS_UNSUPPORTED if the name is
 *         not a known dive computer, DC_STATUS_INVALIDARGS for a NULL argument
 */
dc_status_t get_device_info_from_name(const char *name, dc_family_t *family, unsigned int *model);

/**
 * Gets formatted display name for a device
 * @param name: Device name to match
 * @return Formatted string "Vendor Product" (caller must free) or NULL
 */
char* get_formatted_device_name(const char *name);

/**
 * Opens a BLE device with automatic identification. Tries the stored
 * family and model first, if given, then identifies the device by name.
 * Blocks; must be called off the main thread.
 * @param out_data: Output parameter for device data; NULL on failure.
 *                  Release with close_ble_device.
 * @param name: Device name
 * @param address: BLE device address
 * @param stored_family: Optional stored family (DC_FAMILY_NULL if none)
 * @param stored_model: Stored model; ignored when stored_family is
 *                      DC_FAMILY_NULL (0 is a valid model number)
 * @param cancel: Called often from the thread using the device, on which a
 *                non-zero result stops the current operation with
 *                DC_STATUS_CANCELLED, or NULL. Not consulted while closing, so
 *                a cancelled device still receives its shutdown command.
 * @param cancel_userdata: Passed to `cancel`; must stay valid until the device
 *                is closed
 * @return DC_STATUS_SUCCESS on success. On failure, the stored attempt's
 *         status if the name could not be identified, otherwise the status
 *         of the last attempt.
 */
dc_status_t open_ble_device_with_identification(device_data_t **out_data, 
    const char *name, const char *address,
    dc_family_t stored_family, unsigned int stored_model,
    dc_cancel_callback_t cancel, void *cancel_userdata);

/**
 * Closes a device opened by open_ble_device_with_identification and frees it,
 * including its BLE stream, context and every allocation it owns.
 * Blocks: some drivers exchange a shutdown command with the device, so this
 * must be called off the main thread, before the BLE connection is dropped.
 * Must not run while another thread is using the device (for example inside
 * dc_device_foreach).
 * @param data: Device to close; invalid after this call whatever the result
 * @return DC_STATUS_SUCCESS, the driver's status if the shutdown exchange
 *         failed, or DC_STATUS_INVALIDARGS for a NULL pointer
 */
dc_status_t close_ble_device(device_data_t *data);

/*--------------------------------------------------------------------
 * Parser Functions
 *------------------------------------------------------------------*/
/**
 * Creates a parser for dive data
 * @param parser: Output parameter for created parser
 * @param context: Dive computer context
 * @param family: Device family
 * @param model: Device model
 * @param data: Raw dive data
 * @param size: Size of raw data
 * @return DC_STATUS_SUCCESS on success
 */
dc_status_t create_parser_for_device(dc_parser_t **parser, dc_context_t *context,
    dc_family_t family, unsigned int model, const unsigned char *data, size_t size);

#ifdef __cplusplus
}
#endif

#endif /* CONFIGUREDC_H */ 
#include "BridgeLog.h"
#include "configuredc.h"
#include <stdarg.h>
#include <stdatomic.h>
#include <stdio.h>

// Atomic because the handler may be set while a device is in use on another
// thread.
static _Atomic(bridge_log_handler_t) log_handler = NULL;
static _Atomic(int) log_level = DC_LOGLEVEL_NONE;

void set_bridge_log_handler(bridge_log_handler_t handler, dc_loglevel_t level) {
    atomic_store(&log_handler, handler);
    atomic_store(&log_level, handler ? (int)level : DC_LOGLEVEL_NONE);
}

void bridge_log(dc_loglevel_t level, const char *format, ...) {
    bridge_log_handler_t handler = atomic_load(&log_handler);
    if (!handler || (int)level > atomic_load(&log_level)) {
        return;
    }

    char message[512];
    va_list arguments;
    va_start(arguments, format);
    vsnprintf(message, sizeof(message), format, arguments);
    va_end(arguments);
    handler(level, message);
}

static void forward_context_message(dc_context_t *context, dc_loglevel_t level, const char *file,
    unsigned int line, const char *function, const char *message, void *userdata) {
    // libdivecomputer's info messages trace the transport, including every byte
    // exchanged, so they count as debug here
    if (level == DC_LOGLEVEL_INFO) {
        level = DC_LOGLEVEL_DEBUG;
    }
    bridge_log(level, "%s", message);
}

void bridge_log_attach(dc_context_t *context) {
    dc_context_set_loglevel(context, (dc_loglevel_t)atomic_load(&log_level));
    dc_context_set_logfunc(context, forward_context_message, NULL);
}

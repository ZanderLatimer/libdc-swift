#ifndef BridgeLog_h
#define BridgeLog_h

#include <libdivecomputer/context.h>

/// Sends a message to the handler set with set_bridge_log_handler, if its level
/// is wanted.
void bridge_log(dc_loglevel_t level, const char *format, ...) __attribute__((format(printf, 2, 3)));

/// Routes a context's messages, which come from libdivecomputer and its
/// drivers, to the same handler. Uses the level set at the time of the call.
void bridge_log_attach(dc_context_t *context);

#endif /* BridgeLog_h */

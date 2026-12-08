// SPDX-License-Identifier: GPL-3.0-only
#ifndef FLASHLINK_WAN_BRIDGE_H
#define FLASHLINK_WAN_BRIDGE_H

#ifdef __cplusplus
extern "C" {
#endif

typedef void (*fl_wan_event_cb)(const char *json_line, void *ctx);

/// Start the in-process FlashLink WAN ICE + DataChannel bridge in client mode.
/// - signal_dir: existing writable directory where turn.json (optional) may live,
///   and where local.sdp, remote.sdp, route, ready, and stop are exchanged.
/// - base_port: streaming base port (e.g. 47989)
/// - stun: primary "stun:host:port"
/// - alternate_stun: optional alternate "stun:host:port" (pass NULL or "" if unused)
/// Returns 0 if the background bridge thread started, -1 if already running or invalid args.
int fl_wan_bridge_start(const char *signal_dir,
                        int base_port,
                        const char *stun,
                        const char *alternate_stun,
                        fl_wan_event_cb cb,
                        void *ctx);

/// Signal the running bridge to stop (writes signal_dir/stop) and wait for thread exit.
void fl_wan_bridge_stop(void);

/// Returns 1 if the bridge thread is currently active, 0 otherwise.
int fl_wan_bridge_is_running(void);

/// Returns the last error message from the bridge thread (empty string if none).
const char *fl_wan_bridge_last_error(void);

#ifdef __cplusplus
}
#endif

#endif // FLASHLINK_WAN_BRIDGE_H

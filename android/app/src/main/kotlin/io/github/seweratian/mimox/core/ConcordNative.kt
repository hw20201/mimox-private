package io.github.seweratian.mimox.core

import android.app.Service

/**
 * JNI bridge to `libconcord.so` (Rust, see `src/main/cpp/concord_host.c`).
 *
 * Only ever touched from the `:core` process: the Concord runtime and its tokio
 * threads live there, never in the UI process. The C shim owns the JVM attach
 * hook and the platform host, this object only names its entry points.
 */
object ConcordNative {
    init {
        System.loadLibrary("concord_host")
    }

    /** Starts the core once per process; false when libconcord.so is missing or failed. */
    external fun nativeStart(): Boolean

    /**
     * Installs [service] as the platform host (VpnService protect / uid lookup).
     * Returns 0 on success, -1 when the core is not running.
     */
    external fun nativeSetHost(service: Service?): Int

    /**
     * Hands a tun descriptor to the core, which closes it. Returns the handle
     * `tun.start` names as `{"kind":"inherited","handle":…}`; 0 on failure.
     */
    external fun nativeAdoptFd(fd: Int): Long

    /**
     * One blocking JSON-RPC exchange (`core.hello` is done by the shim).
     * Returns `[helloReply, methodReply]` as JSON text; throws on timeout.
     */
    external fun nativeExchange(request: String): String
}

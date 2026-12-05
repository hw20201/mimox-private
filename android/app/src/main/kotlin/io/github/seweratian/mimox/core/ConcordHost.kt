package io.github.seweratian.mimox.core

import android.os.Build
import android.util.Log
import org.json.JSONArray
import org.json.JSONObject
import java.io.File

/** A JSON-RPC error returned by the core. */
class ConcordRpcException(val code: Int, message: String, val data: JSONObject?) :
    Exception(message)

/**
 * Drives the Concord core from the `:core` process (see `cpp/concord_host.c`).
 *
 * Every call is one blocking round trip on the calling thread: use it from the
 * service worker, never from the main thread. The shim opens a fresh session per
 * exchange and closes it afterwards, so nothing here holds native state between
 * calls.
 */
object ConcordHost {
    private const val REQ_ID = 2

    /** Same number as [CoreProtocol.CONCORD_CONTROLLER_PORT], kept local to the RPC layer. */
    private const val CONTROLLER_PORT = 9095

    @Volatile private var started = false
    @Volatile private var hostInstalled = false
    @Volatile private var initialized = false
    @Volatile var version: String? = null
        private set

    /** Starts the runtime once per process and installs [service] as platform host. */
    fun start(service: CoreVpnService): String? {
        if (!started) {
            val ok = runCatching { ConcordNative.nativeStart() }.getOrElse { false }
            if (!ok) return "libconcord.so could not load or start"
            started = true
        }
        if (!hostInstalled) {
            val host = ConcordNative.nativeSetHost(service)
            if (host != 0) return "Concord rejected the platform host ($host)"
            hostInstalled = true
        }
        return null
    }

    fun isStarted(): Boolean = started

    /** Hands the tun descriptor over; returns the handle for `tun.start`. */
    fun adoptFd(fd: Int): Long = ConcordNative.nativeAdoptFd(fd)

    /**
     * `core.hello` + `core.init`, once per process: the core keeps its home and
     * its state machine across calls, so a second init is neither needed nor legal.
     */
    fun ensureInit(home: File) {
        if (initialized) return
        home.mkdirs()
        val hello = call(
            "core.hello",
            JSONObject()
                .put("protocol", JSONObject().put("min", 1).put("max", 1))
                .put("client", JSONObject().put("name", "mimox-core").put("version", "1")),
        )
        version = hello.optJSONObject("server")?.optString("version")
        call(
            "core.init",
            JSONObject()
                .put("home", home.absolutePath)
                .put("sdkInt", Build.VERSION.SDK_INT),
        )
        initialized = true
    }

    /** Checks a profile without running it; null when it loads, else the error text. */
    fun validate(home: File, config: File): String? = try {
        ensureInit(home)
        call(
            "config.validate",
            JSONObject().put("profile", JSONObject().put("path", config.absolutePath)),
        )
        null
    } catch (e: Exception) {
        e.message ?: e.toString()
    }

    /** Re-applies the profile on a running core (hot reload); null on success. */
    fun reload(home: File, config: File): String? = try {
        ensureInit(home)
        Log.i("MimoXConcord", "bringUp: init done")
        call(
            "config.apply",
            JSONObject()
                .put("profile", JSONObject().put("path", config.absolutePath))
                .put("overlay", JSONObject())
                .put("selection", JSONObject())
                .put("options", JSONObject()),
        )
        null
    } catch (e: Exception) {
        e.message ?: e.toString()
    }

    /**
     * Engine only, no tun: the delay test works before connecting. `engine.start`
     * opens the listeners, which a later connect reuses.
     */
    fun ensureEngine(home: File, config: File, secret: String): String? = try {
        ensureInit(home)
        call(
            "config.apply",
            JSONObject()
                .put("profile", JSONObject().put("path", config.absolutePath))
                .put("overlay", JSONObject())
                .put("selection", JSONObject())
                .put("options", JSONObject()),
        )
        call(
            "config.patch",
            JSONObject().put("externalController", "127.0.0.1:$CONTROLLER_PORT").put("secret", secret),
        )
        call("engine.start", JSONObject())
        Log.i("MimoXConcord", "ensureEngine: engine started")
        null
    } catch (e: Exception) {
        Log.w("MimoXConcord", "ensureEngine failed: ${e.message}")
        e.message ?: e.toString()
    }

    /** One JSON-RPC call: the shim's `core.hello` runs first and must be accepted. */
    fun call(method: String, params: JSONObject = JSONObject()): JSONObject {
        val request = JSONObject()
            .put("jsonrpc", "2.0")
            .put("id", REQ_ID)
            .put("method", method)
            .put("params", params)
        val text = ConcordNative.nativeExchange(request.toString())
        val replies = JSONArray(text)
        val hello = replies.optJSONObject(0)
        if (hello == null || hello.optInt("id", -1) != 1) {
            throw ConcordRpcException(-1, "Concord handshake failed", null)
        }
        hello.optJSONObject("result")?.optInt("protocol", -1)?.let {
            if (it != 1) throw ConcordRpcException(-1, "Unsupported Concord protocol $it", null)
        }
        val reply = if (replies.length() > 1) replies.optJSONObject(1) else null
            ?: throw ConcordRpcException(-1, "Concord did not answer $method", null)
        if (reply.optInt("id", -1) != REQ_ID) {
            throw ConcordRpcException(-1, "Concord answered a different request", null)
        }
        val error = reply.optJSONObject("error")
        if (error != null) {
            throw ConcordRpcException(
                error.optInt("code", -1),
                error.optString("message", "Concord error"),
                error.optJSONObject("data"),
            )
        }
        return reply.optJSONObject("result") ?: JSONObject()
    }

    /**
     * Brings the core up on the profile in [config] and the adopted tun [handle]:
     * init → apply profile → tun.start → engine.start. Returns the error text.
     */
    fun bringUp(
        home: File,
        config: File,
        handle: Long,
        mtu: Int,
        ipv6: Boolean,
        dns: List<String>,
        secret: String,
    ): String? = try {
        ensureInit(home)
        Log.i("MimoXConcord", "bringUp: init done")
        call(
            "config.apply",
            JSONObject()
                .put("profile", JSONObject().put("path", config.absolutePath))
                .put("overlay", JSONObject())
                .put("selection", JSONObject())
                .put("options", JSONObject()),
        )
        // The UI speaks mihomo's Clash REST API: serve it from the core on loopback.
        call(
            "config.patch",
            JSONObject()
                .put("externalController", "127.0.0.1:$CONTROLLER_PORT")
                .put("secret", secret),
        )
        Log.i("MimoXConcord", "bringUp: profile applied, controller on $CONTROLLER_PORT")
        val address = JSONArray().put("172.19.0.1/30").apply {
            if (ipv6) put("fdfe:dcba:9876::1/126")
        }
        call(
            "tun.start",
            JSONObject()
                .put("source", JSONObject().put("kind", "inherited").put("handle", handle))
                .put("mtu", mtu)
                .put("address", address)
                .put("dns", JSONArray(dns.ifEmpty { listOf("172.19.0.2") })),
        )
        Log.i("MimoXConcord", "bringUp: tun started")
        call("engine.start")
        Log.i("MimoXConcord", "bringUp: engine started")
        null
    } catch (e: Exception) {
        Log.w("MimoXConcord", "bring-up failed", e)
        e.message ?: e.toString()
    }

    /** Stops the tun and the engine; errors are for the log, not for the state machine. */
    fun shutdown(): String? = try {
        if (started) {
            runCatching { call("tun.stop") }
            runCatching { call("engine.stop") }
        }
        null
    } catch (e: Exception) {
        e.message ?: e.toString()
    }
}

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
    private var syncSystemDns: (() -> Unit)? = null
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
        syncSystemDns = service::syncConcordSystemDns
        return null
    }

    fun isStarted(): Boolean = started

    /** Hands the tun descriptor over; returns the handle for `tun.start`. */
    fun adoptFd(fd: Int): Long = ConcordNative.nativeAdoptFd(fd)

    /**
     * `core.hello` + `core.init`, once per process. The system resolver belongs to
     * the current network, so resync it before every prepare/validate/apply/test/start.
     */
    fun ensureInit(home: File) {
        if (!initialized) {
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
        // AndroidPlatform has no resolver discovery; tun.start.dns only names
        // hijack destinations and cannot replace this system-DNS handoff.
        checkNotNull(syncSystemDns) { "Concord platform host has no system DNS source" }.invoke()
    }

    internal fun updateSystemDns(servers: List<String>) {
        call("network.update", JSONObject().put("dnsServers", JSONArray(servers)))
    }

    /** Checks a profile without running it; null when it loads, else the error text. */
    fun validate(home: File, config: File): String? = try {
        ensureInit(home)
        ConcordValidation.validate(JSONObject().put("path", config.absolutePath), ::call)
    } catch (e: Exception) {
        e.message ?: e.toString()
    }

    /** 将完整生成配置的全局字段与节点、规则一同交给核心，避免空覆写丢弃 DNS 和节点源。 */
    private fun applyConfig(
        config: File,
        trace: String? = null,
        prepareOnly: Boolean = false,
        isCurrent: () -> Boolean = { true },
    ): Boolean {
        val profile = JSONObject().put("path", config.absolutePath)
        Timing.mark(trace, "concord.inspect.begin")
        val overlay = call("profile.inspect", JSONObject().put("profile", profile)).getJSONObject("config")
        Timing.mark(trace, "concord.inspect.done")
        overlay.remove("rule")
        // 核心在接收首个连接前恢复选择，不依赖启动后的 REST 补选。
        val selection = overlay.optJSONObject("x-mimox-select") ?: JSONObject()
        overlay.remove("x-mimox-select")
        val params = JSONObject()
            .put("profile", profile)
            .put("overlay", overlay)
            .put("selection", selection)
            .put("options", JSONObject())
        if (prepareOnly) {
            // config.apply publishes host controller settings even before engine.start.
            // Mask both the merged profile field and any previous host controller.
            overlay.put("external-controller", "")
            params.put("host", JSONObject().put("externalController", "").put("secret", ""))
        }
        // inspect/init can block while a newer connect or disconnect intent arrives.
        if (!isCurrent()) return false
        Timing.mark(trace, "concord.apply.begin")
        call("config.apply", params)
        Timing.mark(trace, "concord.apply.done")
        return true
    }

    /** Builds routing/geo state while idle, without opening any inbound or TUN. */
    fun prepare(home: File, config: File, isCurrent: () -> Boolean): Boolean {
        if (!isCurrent()) return false
        ensureInit(home)
        // Offline delay tests can run the engine without setting the VPN's coreRunning.
        // Fail closed for running, failed or unknown states rather than replacing them.
        val state = call("engine.state").getJSONObject("snapshot").getString("state")
        if (state != "initialized" && state != "configured") return false
        if (!isCurrent()) return false
        return applyConfig(config, prepareOnly = true, isCurrent = isCurrent)
    }

    /** Re-applies the profile on a running core (hot reload); null on success. */
    fun reload(home: File, config: File): String? = try {
        ensureInit(home)
        Log.i("MimoXConcord", "bringUp: init done")
        applyConfig(config)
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
        applyConfig(config)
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
        congestion: String,
        ipv6: Boolean,
        dns: List<String>,
        secret: String,
        trace: String? = null,
    ): String? = try {
        Timing.mark(trace, "concord.init.begin")
        ensureInit(home)
        Timing.mark(trace, "concord.init.done")
        Log.i("MimoXConcord", "bringUp: init done")
        applyConfig(config, trace)
        Timing.mark(trace, "concord.profile.applied")
        // The UI speaks mihomo's Clash REST API: serve it from the core on loopback.
        call(
            "config.patch",
            JSONObject()
                .put("externalController", "127.0.0.1:$CONTROLLER_PORT")
                .put("secret", secret),
        )
        Timing.mark(trace, "concord.controller.patched")
        Log.i("MimoXConcord", "bringUp: profile applied, controller on $CONTROLLER_PORT")
        val address = JSONArray().put("172.19.0.1/30").apply {
            if (ipv6) put("fdfe:dcba:9876::1/126")
        }
        call(
            "tun.start",
            JSONObject()
                .put("source", JSONObject().put("kind", "inherited").put("handle", handle))
                .put("mtu", mtu)
                .put("congestionController", congestion)
                .put("address", address)
                .put("dns", JSONArray(dns.ifEmpty { listOf("172.19.0.2") })),
        )
        Timing.mark(trace, "concord.tun.started")
        Log.i("MimoXConcord", "bringUp: tun started")
        call("engine.start")
        Timing.mark(trace, "concord.engine.started")
        Log.i("MimoXConcord", "bringUp: engine started")
        null
    } catch (e: Exception) {
        Timing.mark(trace, "concord.failed")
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

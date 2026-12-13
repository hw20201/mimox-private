package io.github.seweratian.mimox.core

import android.app.Notification
import android.app.NotificationChannel
import android.app.NotificationManager
import android.app.PendingIntent
import android.content.Intent
import android.content.pm.PackageManager
import android.content.pm.ServiceInfo
import android.media.MediaMetadata
import android.media.session.MediaSession
import android.media.session.PlaybackState
import android.net.ConnectivityManager
import android.net.LinkProperties
import android.net.Network
import android.net.NetworkCapabilities
import android.net.ProxyInfo
import android.net.VpnService
import android.service.quicksettings.TileService
import android.content.ComponentName
import android.os.Build
import android.os.Bundle
import android.os.Handler
import android.os.IBinder
import android.os.Looper
import android.os.Message
import android.os.Messenger
import android.os.ParcelFileDescriptor
import android.os.RemoteException
import android.util.Log
import androidx.annotation.Keep
import io.github.seweratian.mimox.MainActivity
import io.github.seweratian.mimox.R
import io.github.seweratian.mimox.core.CoreProtocol.AppMode
import io.github.seweratian.mimox.core.CoreProtocol.State
import java.security.SecureRandom
import java.util.concurrent.Executors
import java.util.concurrent.RejectedExecutionException

/**
 * Runs mihomo behind a VpnService, in the separate `:core` process so the
 * tunnel survives the UI process being killed (SPEC §6.1).
 */
class CoreVpnService : VpnService() {

    private val main = Handler(Looper.getMainLooper())
    // All native calls are serialised on one thread; they can block.
    private val worker = Executors.newSingleThreadExecutor()

    private val clients = mutableListOf<Messenger>()
    private val messenger = Messenger(Handler(Looper.getMainLooper()) { msg ->
        when (msg.what) {
            CoreProtocol.MSG_REGISTER -> msg.replyTo?.let { clients += it; pushState(it) }
            CoreProtocol.MSG_UNREGISTER -> msg.replyTo?.let { clients -= it }
            CoreProtocol.MSG_VALIDATE, CoreProtocol.MSG_RELOAD, CoreProtocol.MSG_CALL,
            CoreProtocol.MSG_RPC -> handleRequest(msg)
        }
        true
    })

    /** Validate / reload run on [worker] (they can block); the reply goes to msg.replyTo. */
    private fun handleRequest(msg: Message) {
        val what = msg.what
        val reqId = msg.data.getInt(CoreProtocol.KEY_REQ_ID)
        val replyTo = msg.replyTo ?: return
        val callIn = msg.data.getString(CoreProtocol.KEY_IN)
        val callOut = msg.data.getString(CoreProtocol.KEY_OUT)
        // Capture on main before queueing: worker may run after a newer user intent.
        val requestGeneration = prepareGeneration
        worker.execute {
            val candidate = if (callIn != null && what != CoreProtocol.MSG_CALL) java.io.File(callIn) else CoreProtocol.candidateFile(this)
            val error = try {
                runCatching {
                    when (what) {
                        CoreProtocol.MSG_CALL ->
                            if (callIn == null || callOut == null) {
                                "bad call"
                            } else if (concordRunning) {
                                // Concord has no goja script engine and no seal tool: backups are
                                // sealed in the app now, and offline delay tests need the Go core.
                                "this core does not provide the tool (script, seal, offline delay)"
                            } else {
                                NativeCore.nativeCall(callIn, callOut)
                            }
                        CoreProtocol.MSG_RPC ->
                            if (callIn == null || callOut == null) "bad rpc" else rpcCall(callIn, callOut, requestGeneration)
                        CoreProtocol.MSG_VALIDATE ->
                            if (concordAvailable()) {
                                ConcordHost.start(this)
                                    ?: ConcordHost.validate(CoreProtocol.homeDir(this), candidate)
                            } else {
                                NativeCore.nativeValidate(
                                    CoreProtocol.homeDir(this).absolutePath,
                                    candidate.absolutePath,
                                    xrayBinary(),
                                )
                            }
                        else -> if (!coreRunning) {
                            "core is not running"
                        } else if (concordRunning) {
                            ConcordHost.start(this)
                                ?: ConcordHost.reload(CoreProtocol.homeDir(this), candidate)
                                ?: run { candidate.copyTo(CoreProtocol.configFile(this), overwrite = true); null }
                        } else {
                            NativeCore.nativeReload(candidate.absolutePath)
                                ?: run { candidate.copyTo(CoreProtocol.configFile(this), overwrite = true); null }
                        }
                    }
                }.getOrElse { it.message ?: it.toString() }
            } finally {
                if (callIn != null && what != CoreProtocol.MSG_CALL) runCatching { candidate.delete() }
            }
            val reply = Message.obtain(null, what + CoreProtocol.REPLY_OFFSET).apply {
                data = Bundle().apply {
                    putInt(CoreProtocol.KEY_REQ_ID, reqId)
                    putString(CoreProtocol.KEY_ERROR, error)
                }
            }
            try {
                replyTo.send(reply)
            } catch (e: RemoteException) {
                // client went away
            }
        }
    }

    private var mtu = MTU
    private var congestion = "cubic"
    @Volatile private var state = State.IDLE
    private var runSeq = 0
    /** Main writes intent generations; worker reads them only to reject stale preparation. */
    @Volatile private var prepareGeneration = 0L
    private var lastError: String? = null
    private var secret: String = ""

    private var networkCallback: ConnectivityManager.NetworkCallback? = null
    private var activeNetwork: Network? = null
    private val systemDns = CoreSystemDns(
        concordUpdate = ConcordHost::updateSystemDns,
        legacyUpdate = NativeCore::nativeUpdateSystemDns,
    )
    /** The card's node (its group's choice), read every few seconds. */
    @Volatile private var cardNode: String? = null
    private var lastUp = 0L
    private var lastDown = 0L
    private var ticks = 0
    private var notifiedRunning = false
    private var showingNotification = false
    /** Main-thread only; retain the gate across runs until the old refresh returns. */
    private var trafficTickPending = false

    // Concord's counters belong to the process, not the activity or service instance.
    // This is ancillary telemetry: errors must not interrupt notifications or shutdown.
    private fun recordUsage(snapshot: org.json.JSONObject? = null) {
        if (!concordRunning) return
        runCatching {
            val sample = snapshot ?: ConcordHost.call("traffic.watch").getJSONObject("snapshot")
            val journal = usageJournal ?: TrafficJournal(CoreProtocol.runDir(this)).also { usageJournal = it }
            journal.sample(sample.getLong("totalUp"), sample.getLong("totalDown"))
        }.onFailure { Log.d(TAG, "traffic totals unavailable") }
    }

    private val trafficTick = object : Runnable {
        override fun run() {
            if (state != State.RUNNING) return
            if (trafficTickPending) {
                main.postDelayed(this, 1000)
                return
            }
            val seq = runSeq
            val readNode = ticks++ % 5 == 0
            val mode = cardMode
            if (mode == CoreProtocol.CARD_MODE_NATIVE) {
                // Native control card avoids 1s speed-update spam so HyperOS /
                // ColorOS / OriginOS do not rate-limit or fold the notification.
                if (readNode || !notifiedRunning) {
                    refreshAsync {
                        recordUsage()
                        val c = CardNodes.load(this@CoreVpnService)
                        val nextNode = if (c == null) null else (CardNodes.now(this@CoreVpnService, secret, c.group) ?: cardNode)
                        main.post {
                            if (seq != runSeq || state != State.RUNNING) return@post
                            val changed = nextNode != cardNode || !notifiedRunning
                            cardNode = nextNode
                            activeNode = nextNode
                            if (changed) {
                                notifiedRunning = true
                                updateNotification(lastUp, lastDown)
                                refreshTiles(this@CoreVpnService)
                            }
                        }
                    }
                }
            } else {
                refreshAsync {
                    val prevNode = cardNode
                    var nextNode = prevNode
                    if (readNode) {
                        val c = CardNodes.load(this@CoreVpnService)
                        nextNode = if (c == null) null else (CardNodes.now(this@CoreVpnService, secret, c.group) ?: cardNode)
                    }
                    val t = CoreTraffic.read(
                        concordRunning = concordRunning,
                        concordTraffic = {
                            // The initial snapshot contains current bytes/s. call() closes
                            // its session, so this leaves no traffic subscription behind.
                            val snapshot = ConcordHost.call("traffic.watch").getJSONObject("snapshot")
                            if (readNode) recordUsage(snapshot)
                            longArrayOf(snapshot.getLong("up"), snapshot.getLong("down"))
                        },
                        legacyTraffic = { NativeCore.nativeTraffic() },
                        onFailure = { Log.d(TAG, "notification traffic sample unavailable", it) },
                    )
                    main.post {
                        if (seq == runSeq && state == State.RUNNING) {
                            if (readNode) {
                                cardNode = nextNode
                                activeNode = nextNode
                            }
                            notifiedRunning = true
                            updateNotification(t[0], t[1])
                            if (nextNode != prevNode) refreshTiles(this@CoreVpnService)
                        }
                    }
                }
            }
            main.postDelayed(this, 1000)
        }

        private fun refreshAsync(refresh: () -> Unit) {
            trafficTickPending = true
            try {
                worker.execute {
                    try {
                        refresh()
                    } catch (error: Throwable) {
                        Log.d(TAG, "notification refresh unavailable", error)
                    } finally {
                        // Results are posted first; stale results still return the gate.
                        main.post { trafficTickPending = false }
                    }
                }
            } catch (error: RejectedExecutionException) {
                trafficTickPending = false
                Log.d(TAG, "notification refresh worker unavailable", error)
            }
        }
    }

    override fun onBind(intent: Intent?): IBinder? =
        if (intent?.action == CoreProtocol.ACTION_BIND_STATE) messenger.binder else super.onBind(intent)

    override fun onStartCommand(intent: Intent?, flags: Int, startId: Int): Int {
        when (intent?.action) {
            CoreProtocol.ACTION_START -> {
                // Must enter the foreground quickly after startForegroundService().
                enterForeground()
                val trace = intent.getStringExtra(CoreProtocol.EXTRA_TRACE)
                Timing.mark(trace, "svc.start.intent")
                val o = Options.from(intent)
                o.save(this)
                start(o, trace)
            }
            CoreProtocol.ACTION_START_LAST -> {
                enterForeground()
                if (!CoreProtocol.configFile(this).exists()) {
                    stop("connect once in MimoX first")
                } else {
                    start(Options.load(this))
                }
            }
            CoreProtocol.ACTION_STOP -> stop(null, intent.getStringExtra(CoreProtocol.EXTRA_TRACE))
            CoreProtocol.ACTION_NODE_PREV, CoreProtocol.ACTION_NODE_NEXT -> {
                val delta = if (intent.action == CoreProtocol.ACTION_NODE_NEXT) 1 else -1
                stepNode(delta)
            }
            CoreProtocol.ACTION_REFRESH_NOTIFICATION -> {
                if (cardMode != CoreProtocol.CARD_MODE_MEDIA) {
                    session?.isActive = false
                }
                if (state == State.RUNNING) {
                    cardNode = activeNode ?: cardNode
                    notifiedRunning = true
                    updateNotification(lastUp, lastDown)
                    refreshTiles(this)
                } else if (state == State.IDLE || state == State.ERROR) {
                    if (cardMode == CoreProtocol.CARD_MODE_PLAIN) {
                        showingNotification = false
                        session?.isActive = false
                        getSystemService(NotificationManager::class.java).cancel(NOTIFICATION_ID)
                        stopForeground(STOP_FOREGROUND_REMOVE)
                        stopSelf()
                    } else if (showingNotification) {
                        ensureChannels()
                        runCatching {
                            getSystemService(NotificationManager::class.java).notify(NOTIFICATION_ID, buildIdleNotification(lastError))
                        }
                    } else {
                        stopSelf()
                    }
                }
            }
            CoreProtocol.ACTION_HIDE_CARD -> {
                showingNotification = false
                getSystemService(NotificationManager::class.java).cancel(NOTIFICATION_ID)
                if (state == State.IDLE || state == State.ERROR) {
                    session?.isActive = false
                    stopForeground(STOP_FOREGROUND_REMOVE)
                    stopSelf()
                }
            }
            CoreProtocol.ACTION_CLEAR_SNAPSHOT -> {
                CoreProtocol.configFile(this).delete()
                CardNodes.file(this).delete()
                CardNodes.pickFile(this).delete()
                CoreProtocol.lastStart(this).edit().clear().commit()
                cardNode = null
                activeNode = null
                refreshTiles(this)
                if (state == State.IDLE || state == State.ERROR) {
                    showingNotification = false
                    getSystemService(NotificationManager::class.java).cancel(NOTIFICATION_ID)
                    session?.isActive = false
                    stopForeground(STOP_FOREGROUND_REMOVE)
                    stopSelf()
                }
            }
            // Always-on VPN: Android starts the service with a null intent instead of a UI start,
            // so bring the tunnel back from the last saved options, like the tile and boot do.
            null -> if (state == State.IDLE || state == State.ERROR) {
                if (!CoreProtocol.configFile(this).exists()) {
                    stopSelf()
                } else {
                    enterForeground()
                    start(Options.load(this))
                }
            }
            else -> if (state == State.IDLE) stopSelf()
        }
        return START_NOT_STICKY
    }

    /** What a start needs besides the config file; kept for the tile and boot. */
    data class Options(
        val mode: AppMode,
        val apps: List<String>,
        val mtu: Int,
        val congestion: String,
        val ipv6: Boolean,
        val allowBypass: Boolean,
        val bypassLan: Boolean,
        val httpPort: Int,
    ) {
        fun save(ctx: android.content.Context) {
            CoreProtocol.lastStart(ctx).edit()
                .putString("mode", mode.name)
                .putStringSet("apps", apps.toSet())
                .putInt("mtu", mtu)
                .putString("congestion", congestion)
                .putBoolean("ipv6", ipv6)
                .putBoolean("allowBypass", allowBypass)
                .putBoolean("bypassLan", bypassLan)
                .putInt("httpPort", httpPort)
                .apply()
        }

        companion object {
            fun from(i: Intent) = Options(
                mode = runCatching { AppMode.valueOf(i.getStringExtra(CoreProtocol.EXTRA_APP_MODE) ?: "ALL") }.getOrDefault(AppMode.ALL),
                apps = i.getStringArrayListExtra(CoreProtocol.EXTRA_APPS) ?: arrayListOf(),
                mtu = i.getIntExtra(CoreProtocol.EXTRA_MTU, MTU).coerceIn(1280, 9000),
                congestion = i.getStringExtra(CoreProtocol.EXTRA_CONGESTION) ?: "cubic",
                ipv6 = i.getBooleanExtra(CoreProtocol.EXTRA_IPV6, true),
                allowBypass = i.getBooleanExtra(CoreProtocol.EXTRA_ALLOW_BYPASS, false),
                bypassLan = i.getBooleanExtra(CoreProtocol.EXTRA_BYPASS_LAN, false),
                httpPort = i.getIntExtra(CoreProtocol.EXTRA_HTTP_PORT, 0),
            )

            fun load(ctx: android.content.Context): Options {
                val p = CoreProtocol.lastStart(ctx)
                return Options(
                    mode = runCatching { AppMode.valueOf(p.getString("mode", "ALL")!!) }.getOrDefault(AppMode.ALL),
                    apps = p.getStringSet("apps", emptySet())!!.toList(),
                    mtu = p.getInt("mtu", MTU).coerceIn(1280, 9000),
                    congestion = p.getString("congestion", "cubic")!!,
                    ipv6 = p.getBoolean("ipv6", true),
                    allowBypass = p.getBoolean("allowBypass", false),
                    bypassLan = p.getBoolean("bypassLan", false),
                    httpPort = p.getInt("httpPort", 0),
                )
            }
        }
    }

    /** Starting while running is a full restart: per-app changes need a new TUN. */
    private fun start(o: Options, trace: String? = null) {
        ++prepareGeneration
        val seq = ++runSeq
        mtu = o.mtu
        congestion = o.congestion
        cardNode = null
        activeNode = null
        ticks = 0
        notifiedRunning = false
        setState(State.STARTING)
        Timing.mark(trace, "svc.starting")
        worker.execute {
            Timing.mark(trace, "svc.worker.begin")
            if (coreRunning) {
                Timing.mark(trace, "svc.restart.old-core")
                stopNativeCore()
                coreRunning = false
            }
            val err = runCatching { startCore(o, trace) }.getOrElse { it.message ?: it.toString() }
            if (err != null) Log.w("MimoXCore", "start failed: $err")
            main.post {
                if (seq != runSeq) return@post
                if (err == null) {
                    Timing.mark(trace, "svc.running")
                    setState(State.RUNNING)
                    registerNetworkCallback()
                    main.removeCallbacks(trafficTick)
                    main.post(trafficTick)
                } else {
                    Log.e(TAG, "start failed: $err")
                    stop(err)
                }
            }
        }
    }

    @Volatile private var coreRunning = false

    /** True once the Concord core took over this run's descriptor. */
    @Volatile private var concordRunning = false

    /** Stops whichever core is running. Runs on [worker]. */
    private fun stopNativeCore() {
        if (concordRunning) {
            recordUsage()
            ConcordHost.shutdown()
            concordRunning = false
        } else {
            NativeCore.nativeStop()
        }
    }

    /** Closes every live connection after a network switch (SPEC F-RUN-9). */
    private fun closeConnections() {
        if (concordRunning) {
            runCatching { ConcordHost.call("connection.close", org.json.JSONObject().put("all", true)) }
        } else {
            NativeCore.nativeCloseConnections()
        }
    }

    /**
     * One JSON-RPC exchange with the embedded core: [inPath] holds
     * `{"method": …, "params": {…}}`, [outPath] receives the result or `{"error": …}`.
     */
    private fun rpcCall(inPath: String, outPath: String, requestGeneration: Long): String? = try {
        val request = org.json.JSONObject(java.io.File(inPath).readText())
        val method = request.optString("method")
        if (method.isEmpty()) return "rpc: method is missing"
        val params = request.optJSONObject("params") ?: org.json.JSONObject()
        Log.i("MimoXConcord", "rpcCall: $method")
        if (method == "engine.prepare") {
            val result = prepareEngine(params, requestGeneration)
            java.io.File(outPath).writeText(result.toString())
            null
        } else {
            val hostErr = ConcordHost.start(this)
            if (hostErr != null) hostErr else if (method == "engine.ensure") {
                // Engine only, no tun: the delay test works before connecting.
                // The UI hands over the active profile's config; the REST
                // controller answers with the secret in out.json.
                val configText = params.optString("config")
                if (configText.isNotEmpty()) CoreProtocol.configFile(this).writeText(configText)
                val residentSecret = randomSecret()
                val err = ConcordHost.ensureEngine(
                    CoreProtocol.homeDir(this),
                    CoreProtocol.configFile(this),
                    residentSecret,
                )
                if (err != null) err else {
                    java.io.File(outPath).writeText(
                        org.json.JSONObject()
                            .put("ok", true)
                            .put("host", "127.0.0.1")
                            .put("port", CoreProtocol.CONCORD_CONTROLLER_PORT)
                            .put("secret", residentSecret)
                            .toString(),
                    )
                    null
                }
            } else {
                val result = ConcordHost.call(method, params)
                java.io.File(outPath).writeText(result.toString())
                null
            }
        }
    } catch (e: Exception) {
        runCatching {
            java.io.File(outPath).writeText(
                org.json.JSONObject().put("error", e.message ?: e.toString()).toString(),
            )
        }
        null
    }

    /** Runs on worker; it never changes the saved connect/tile/boot snapshot or VPN state. */
    private fun prepareEngine(params: org.json.JSONObject, generation: Long): org.json.JSONObject {
        if (!concordAvailable() || !canPrepare(generation)) {
            return org.json.JSONObject().put("skipped", true)
        }
        val configText = params.opt("config") as? String
        require(!configText.isNullOrBlank()) { "engine.prepare: config must be a non-empty string" }
        val hostErr = ConcordHost.start(this)
        check(hostErr == null) { hostErr ?: "Concord could not start" }
        val home = CoreProtocol.homeDir(this)
        val config = java.io.File.createTempFile("mimox-prepare-", ".yaml", home)
        try {
            config.writeText(configText)
            val prepared = ConcordHost.prepare(home, config) { canPrepare(generation) }
            if (prepared) Log.i("MimoXConcord", "prepare: config applied without starting engine")
            return org.json.JSONObject().put(if (prepared) "ok" else "skipped", true)
        } finally {
            runCatching { config.delete() }
        }
    }

    private fun canPrepare(generation: Long): Boolean =
        generation == prepareGeneration && !coreRunning &&
            (state == State.IDLE || state == State.ERROR)

    /** libconcord.so is optional: builds without it keep running the Go core. */
    private fun concordAvailable(): Boolean =
        java.io.File(applicationInfo.nativeLibraryDir, "libconcord.so").exists()

    /** Runs on [worker]. Returns null on success or an error message. */
    private fun startCore(o: Options, trace: String? = null): String? {
        val mode = o.mode
        val apps = o.apps
        val config = CoreProtocol.configFile(this)
        if (!config.exists()) return "config file is missing"
        if (mode == AppMode.ALLOW && apps.none { it != packageName }) {
            // An empty allow-list must not silently turn into "route every app".
            return "allow-list is empty"
        }

        // Snapshot the real underlying non-VPN network (DNS + NAT64 prefix) BEFORE
        // establishing the VPN interface so `cm.activeNetwork` cannot return our own TUN.
        val cm = getSystemService(ConnectivityManager::class.java)
        val underlying = findUnderlyingNetwork(cm)
        val initialDns = collectSystemDns(cm, underlying)
        val nat64Prefix = collectNat64Prefix(cm, underlying)

        val builder = Builder()
            .setSession("MimoX")
            .setMtu(mtu)
            .addAddress(TUN_V4, 30)
            .addDnsServer(TUN_DNS)
        if (o.ipv6) {
            builder.addAddress(TUN_V6, 126)
        }
        if (o.bypassLan) {
            // Private, link-local and multicast ranges stay on the real
            // network (printers, NAS, casting); everything else, the fake-ip
            // range included, goes into the TUN. IPv6: global unicast + NAT64.
            PUBLIC_V4.forEach { r -> r.split('/').let { builder.addRoute(it[0], it[1].toInt()) } }
            builder.addRoute("172.19.0.0", 30) // the TUN's own subnet (DNS)
            if (o.ipv6) {
                builder.addRoute("2000::", 3)
                builder.addRoute("fdfe:dcba:9876::", 126)
                // RFC 6052 Well-Known NAT64 Prefix (IPv6-only cellular networks).
                builder.addRoute("64:ff9b::", 96)
                // Also include any carrier-specific NAT64 prefix reported by Android 11+.
                if (nat64Prefix != null) {
                    runCatching { builder.addRoute(nat64Prefix.first, nat64Prefix.second) }
                }
            }
        } else {
            builder.addRoute("0.0.0.0", 0)
            // Only advertise IPv6 routes when IPv6 is enabled; otherwise apps
            // see an IPv4-only VPN (matching official WireGuard) and never stall
            // waiting for IPv6 timeouts on IPv4-only nodes.
            if (o.ipv6) {
                builder.addRoute("::", 0)
            }
        }
        // Apps may bind their sockets to the real network themselves
        // (VpnService.Builder.allowBypass), as in v2rayNG / NekoBox.
        if (o.allowBypass) builder.allowBypass()
        // Apps that read the system HTTP proxy use the core's port directly.
        if (o.httpPort in 1..65535 && Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q) {
            builder.setHttpProxy(ProxyInfo.buildDirectProxy("127.0.0.1", o.httpPort))
        }
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q) builder.setMetered(false)
        // An allow list whose apps are all gone would leave the builder with
        // none, and a VPN without allowed apps takes every app (review
        // 0.7.5 #4): refuse instead.
        if (applyAppMode(builder, mode, apps) == 0 && mode == AppMode.ALLOW) {
            return "none of the apps in the allow list is installed any more: choose the apps again"
        }

        Timing.mark(trace, "svc.establish.begin")
        val pfd: ParcelFileDescriptor = builder.establish()
            ?: return "VPN permission was revoked or another VPN is always-on"
        Timing.mark(trace, "svc.establish.done")
        val fd = pfd.detachFd() // the core owns it from here on

        if (concordAvailable()) {
            // Concord (Rust): the profile drives routing, the adopted descriptor is its tun.
            Timing.mark(trace, "svc.concord.host.begin")
            val hostErr = ConcordHost.start(this)
            Timing.mark(trace, "svc.concord.host.done", "err=${hostErr != null}")
            if (hostErr != null) {
                runCatching { ParcelFileDescriptor.adoptFd(fd).close() }
                return hostErr
            }
            val handle = ConcordHost.adoptFd(fd) // consumes fd, even on refusal
            Timing.mark(trace, "svc.concord.adopt.done", "handle=${handle != 0L}")
            if (handle == 0L) return "Concord could not adopt the tun descriptor"
            secret = randomSecret()
            activeSecret = secret
            val err = ConcordHost.bringUp(
                CoreProtocol.homeDir(this),
                config,
                handle,
                mtu,
                congestion,
                o.ipv6,
                initialDns.split(',').map { it.trim() }.filter { it.isNotEmpty() },
                secret,
                trace,
            )
            if (err != null) {
                runCatching { ConcordHost.shutdown() }
                return err
            }
            concordRunning = true
            coreRunning = true
            return null
        }

        secret = randomSecret()
        activeSecret = secret
        val sock = CoreProtocol.controllerSocket(this)
        sock.delete()
        pushSystemDns(initialDns, force = true, concord = false)
        val err = NativeCore.nativeStart(
            CoreProtocol.homeDir(this).absolutePath,
            config.absolutePath,
            fd,
            sock.absolutePath,
            secret,
            xrayBinary(),
        )
        if (err != null) {
            // Start failed before mihomo took the fd: close it ourselves.
            runCatching { ParcelFileDescriptor.adoptFd(fd).close() }
            return err
        }
        coreRunning = true
        return null
    }

    /** SPEC §6.4: libxray.so is an executable, extracted with the other native libraries. */
    private fun xrayBinary(): String {
        val f = java.io.File(applicationInfo.nativeLibraryDir, "libxray.so")
        return if (f.canExecute()) f.absolutePath else ""
    }

    /**
     * SPEC §6.1: addAllowedApplication and addDisallowedApplication cannot be
     * mixed on one Builder. In every mode our own uid (core + Xray) ends up
     * outside the VPN, so outbound sockets never loop back into the TUN.
     */
    /** Returns how many listed apps were actually added (installed ones). */
    private fun applyAppMode(builder: Builder, mode: AppMode, apps: List<String>): Int {
        val self = packageName
        return when (mode) {
            AppMode.ALL -> {
                builder.addDisallowedApplication(self)
                0
            }
            AppMode.DENY -> {
                builder.addDisallowedApplication(self)
                apps.filter { it != self }.count { addSafely { builder.addDisallowedApplication(it) } }
            }
            // Never contains self, so our uid stays outside the VPN.
            AppMode.ALLOW -> apps.filter { it != self }.count { addSafely { builder.addAllowedApplication(it) } }
        }
    }

    /** True when the app was added; false when it is no longer installed. */
    private inline fun addSafely(block: () -> Unit): Boolean = try {
        block()
        true
    } catch (e: PackageManager.NameNotFoundException) {
        false // uninstalled since the list was saved; skipped
    }

    private fun stop(error: String?, trace: String? = null) {
        // Even an already-idle disconnect cancels preparation queued before the tap.
        ++prepareGeneration
        if (state == State.STOPPING) return
        if (state == State.IDLE && error == null) return
        val seq = ++runSeq
        cardNode = null
        activeNode = null
        activeSecret = ""
        notifiedRunning = false
        setState(State.STOPPING)
        Timing.mark(trace, "svc.stopping")
        main.removeCallbacks(trafficTick)
        unregisterNetworkCallback()
        worker.execute {
            if (coreRunning) {
                Timing.mark(trace, "svc.native.stop.begin")
                stopNativeCore()
                Timing.mark(trace, "svc.native.stop.done")
                coreRunning = false
            }
            main.post {
                if (seq != runSeq) return@post
                lastError = error
                Timing.mark(trace, "svc.idle")
                setState(if (error == null) State.IDLE else State.ERROR)
                if (cardMode != CoreProtocol.CARD_MODE_PLAIN) {
                    // Both native control card and media card stay on screen
                    // with a 1-tap Connect action until the user taps 隐藏.
                    if (cardMode != CoreProtocol.CARD_MODE_MEDIA) session?.isActive = false
                    showingNotification = true
                    ensureChannels()
                    runCatching {
                        getSystemService(NotificationManager::class.java).notify(NOTIFICATION_ID, buildIdleNotification(error))
                    }
                } else {
                    // The plain notification goes with the connection.
                    showingNotification = false
                    session?.isActive = false
                    stopForeground(STOP_FOREGROUND_REMOVE)
                    stopSelf()
                }
            }
        }
    }

    // --- Concord platform host callbacks (see cpp/concord_host.c) ---

    /** UID owning a connection, for per-app rules and the connection list (Android 10+). */
    @Keep // called from cpp/concord_host.c by name: R8 must not rename or drop it.
    fun ownerUid(protocol: Int, source: String, target: String): Int {
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.Q) return -1
        return runCatching {
            getSystemService(ConnectivityManager::class.java)
                .getConnectionOwnerUid(protocol, socketAddress(source), socketAddress(target))
        }.getOrDefault(-1)
    }

    /** The one package of [uid], or "" when it is shared or unknown. */
    @Keep // called from cpp/concord_host.c by name: R8 must not rename or drop it.
    fun packageForUid(uid: Int): String = runCatching {
        packageManager.getPackagesForUid(uid)?.singleOrNull().orEmpty()
    }.getOrDefault("")

    private fun socketAddress(value: String): java.net.InetSocketAddress {
        val i = value.lastIndexOf(':')
        require(i > 0) { "Invalid socket address" }
        return java.net.InetSocketAddress(value.substring(0, i).trim('[', ']'), value.substring(i + 1).toInt())
    }

    /** SPEC F-RUN-10: the user revoked the VPN or another VPN took over. */
    override fun onRevoke() {
        stop("VPN was revoked by the system or another VPN app")
    }

    override fun onDestroy() {
        ++prepareGeneration
        showingNotification = false
        activeSecret = ""
        activeNode = null
        session?.release()
        session = null
        main.removeCallbacks(trafficTick)
        unregisterNetworkCallback()
        if (coreRunning) {
            worker.execute { stopNativeCore(); coreRunning = false }
        }
        worker.shutdown()
        super.onDestroy()
    }

    // --- network changes (SPEC F-RUN-9) ---

    private fun isUnderlyingNetwork(cm: ConnectivityManager, network: Network?): Boolean {
        if (network == null) return false
        val caps = runCatching { cm.getNetworkCapabilities(network) }.getOrNull() ?: return false
        return !caps.hasTransport(NetworkCapabilities.TRANSPORT_VPN) &&
            caps.hasCapability(NetworkCapabilities.NET_CAPABILITY_INTERNET)
    }

    @Suppress("DEPRECATION")
    private fun findUnderlyingNetwork(cm: ConnectivityManager): Network? {
        val active = runCatching { cm.activeNetwork }.getOrNull()
        if (isUnderlyingNetwork(cm, active) && collectSystemDns(cm, active).isNotEmpty()) {
            return active
        }
        var fallback: Network? = if (isUnderlyingNetwork(cm, active)) active else null
        val all = runCatching { cm.allNetworks }.getOrNull() ?: emptyArray()
        for (n in all) {
            if (!isUnderlyingNetwork(cm, n)) continue
            if (collectSystemDns(cm, n).isNotEmpty()) return n
            if (fallback == null) fallback = n
        }
        return fallback
    }

    private fun collectSystemDns(cm: ConnectivityManager, network: Network?): String {
        val lp = network?.let { runCatching { cm.getLinkProperties(it) }.getOrNull() } ?: return ""
        return formatLinkDns(lp)
    }

    private fun collectNat64Prefix(cm: ConnectivityManager, network: Network?): Pair<java.net.InetAddress, Int>? {
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.R) return null
        val lp = network?.let { runCatching { cm.getLinkProperties(it) }.getOrNull() } ?: return null
        val p = lp.nat64Prefix ?: return null
        return p.address to p.prefixLength
    }

    private fun formatLinkDns(lp: LinkProperties): String =
        lp.dnsServers
            .mapNotNull { it.hostAddress?.trim() }
            .filter { it.isNotEmpty() && it != TUN_DNS }
            .distinct()
            .joinToString(",")

    /** Called by ConcordHost.ensureInit on worker, including before a VPN exists. */
    internal fun syncConcordSystemDns() {
        val cm = getSystemService(ConnectivityManager::class.java)
        val servers = collectSystemDns(cm, findUnderlyingNetwork(cm))
        pushSystemDns(servers, concord = true, failFast = true)
    }

    /** Must run on [worker]. Initialization propagates failure; network callbacks log and retry. */
    private fun pushSystemDns(
        servers: String,
        force: Boolean = false,
        concord: Boolean = if (coreRunning) concordRunning else ConcordHost.isStarted(),
        failFast: Boolean = false,
    ) {
        try {
            systemDns.update(servers, concord, force)
        } catch (error: Throwable) {
            Log.w(TAG, "${if (concord) "Concord" else "Go"} system DNS handoff failed", error)
            if (failFast) throw error
        }
    }

    private fun registerNetworkCallback() {
        if (networkCallback != null) return
        val cm = getSystemService(ConnectivityManager::class.java)
        activeNetwork = findUnderlyingNetwork(cm)
        val cb = object : ConnectivityManager.NetworkCallback() {
            override fun onAvailable(network: Network) {
                if (!isUnderlyingNetwork(cm, network)) return
                update(network)
            }

            override fun onCapabilitiesChanged(network: Network, caps: NetworkCapabilities) {
                if (caps.hasTransport(NetworkCapabilities.TRANSPORT_VPN)) return
                if (network != activeNetwork) update(network)
            }

            override fun onLinkPropertiesChanged(network: Network, linkProperties: LinkProperties) {
                if (!isUnderlyingNetwork(cm, network)) return
                if (activeNetwork == null || network == activeNetwork) {
                    activeNetwork = network
                    val dns = formatLinkDns(linkProperties)
                    worker.execute { pushSystemDns(dns) }
                }
            }

            override fun onLost(network: Network) {
                if (network == activeNetwork) {
                    val next = findUnderlyingNetwork(cm)?.takeIf { it != network }
                    activeNetwork = next
                    setUnderlyingNetworks(next?.let { arrayOf(it) })
                    val nextDns = collectSystemDns(cm, next)
                    worker.execute {
                        pushSystemDns(nextDns)
                        if (coreRunning) runCatching { closeConnections() }
                    }
                }
            }

            private fun update(network: Network) {
                val switched = activeNetwork != null && activeNetwork != network
                activeNetwork = network
                setUnderlyingNetworks(arrayOf(network))
                val dns = collectSystemDns(cm, network)
                // SPEC F-RUN-9 / §6.1: sync underlying DNS and close stale connections when switching networks.
                worker.execute {
                    pushSystemDns(dns)
                    if (switched && coreRunning) runCatching { closeConnections() }
                }
            }
        }
        // Our uid is excluded from our own VPN in every AppMode, so the default
        // network seen here is the real underlying network (Wi-Fi / cellular).
        runCatching { cm.registerDefaultNetworkCallback(cb) }.onSuccess { networkCallback = cb }
    }

    private fun unregisterNetworkCallback() {
        val cb = networkCallback ?: return
        runCatching { getSystemService(ConnectivityManager::class.java).unregisterNetworkCallback(cb) }
        networkCallback = null
        activeNetwork = null
    }

    // --- state fan-out ---

    private fun setState(s: State) {
        state = s
        current = s
        if (s == State.RUNNING) {
            // Publish the confirmed connection before optional node/traffic IO.
            notifiedRunning = true
            updateNotification(0L, 0L)
        } else if (s == State.STARTING && showingNotification) {
            // A full restart can enter the foreground while the old run is still RUNNING.
            getSystemService(NotificationManager::class.java).notify(NOTIFICATION_ID, buildNotification(getString(R.string.core_connecting)))
        }
        // Both quick settings tiles reflect the new state.
        refreshTiles(this)
        if (s == State.IDLE || s == State.STARTING || s == State.RUNNING) lastError = null
        clients.toList().forEach { pushState(it) }
    }

    private fun pushState(client: Messenger) {
        val data = Bundle().apply {
            putString(CoreProtocol.KEY_STATE, state.name)
            putString(CoreProtocol.KEY_ERROR, lastError)
            putString(CoreProtocol.KEY_SECRET, secret)
            putString(CoreProtocol.KEY_CONTROLLER, if (concordRunning) "tcp" else "unix")
        }
        try {
            client.send(Message.obtain(null, CoreProtocol.MSG_STATE).apply { this.data = data })
        } catch (e: RemoteException) {
            clients -= client
        }
    }

    // --- foreground notification ---

    private fun ensureChannels() = ensureNotificationChannels(this)

    private fun enterForeground() {
        ensureChannels()
        if (cardMode != CoreProtocol.CARD_MODE_MEDIA) {
            session?.isActive = false
        }
        showingNotification = true
        val text = if (state == State.RUNNING) notificationRates(lastUp, lastDown) else getString(R.string.core_connecting)
        val n = buildNotification(text)
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.UPSIDE_DOWN_CAKE) {
            startForeground(NOTIFICATION_ID, n, ServiceInfo.FOREGROUND_SERVICE_TYPE_SPECIAL_USE)
        } else {
            startForeground(NOTIFICATION_ID, n)
        }
    }

    private fun updateNotification(up: Long, down: Long) {
        if (state != State.RUNNING) return
        lastUp = up
        lastDown = down
        showingNotification = true
        getSystemService(NotificationManager::class.java).notify(NOTIFICATION_ID, buildNotification(notificationRates(up, down)))
    }

    private fun notificationRates(up: Long, down: Long) = "↑ ${formatRate(up)}   ↓ ${formatRate(down)}"

    private fun openApp(): PendingIntent = PendingIntent.getActivity(
        this, 0, Intent(this, MainActivity::class.java),
        PendingIntent.FLAG_IMMUTABLE or PendingIntent.FLAG_UPDATE_CURRENT,
    )

    // --- notification control cards (native / media / plain) ---

    private val cardMode get() = CoreProtocol.readCardMode(this)

    private var session: MediaSession? = null

    private fun session(): MediaSession = (session ?: MediaSession(this, "MimoX").also { s ->
        s.setCallback(object : MediaSession.Callback() {
            override fun onPlay() = connectLast()
            override fun onPause() = stop(null)
            override fun onStop() = stop(null)
            override fun onSkipToNext() = stepNode(1)
            override fun onSkipToPrevious() = stepNode(-1)
        })
        session = s
    }).also { it.isActive = true }

    /** The card's 连接: the last profile and options, as the tile does. */
    private fun connectLast() {
        if (state == State.RUNNING || state == State.STARTING) return
        if (VpnService.prepare(this) != null || !CoreProtocol.configFile(this).exists()) {
            runCatching {
                startActivity(
                    Intent(this, MainActivity::class.java).setAction(CoreProtocol.ACTION_TILE_CONNECT)
                        .addFlags(Intent.FLAG_ACTIVITY_NEW_TASK or Intent.FLAG_ACTIVITY_SINGLE_TOP),
                )
            }
            return
        }
        val fgOk = runCatching { enterForeground() }.isSuccess
        if (!fgOk) {
            runCatching {
                startActivity(
                    Intent(this, MainActivity::class.java).setAction(CoreProtocol.ACTION_TILE_CONNECT)
                        .addFlags(Intent.FLAG_ACTIVITY_NEW_TASK or Intent.FLAG_ACTIVITY_SINGLE_TOP),
                )
            }
            return
        }
        start(Options.load(this))
    }

    private fun stepNode(delta: Int) {
        if (state != State.RUNNING) return
        val seq = runSeq
        worker.execute {
            val n = CardNodes.step(this, secret, delta)
            if (n != null) {
                cardNode = n
                activeNode = n
            }
            main.post {
                if (seq == runSeq && state == State.RUNNING) {
                    notifiedRunning = true
                    updateNotification(lastUp, lastDown)
                    refreshTiles(this)
                }
            }
        }
    }

    private var art: android.graphics.Bitmap? = null

    private fun art(): android.graphics.Bitmap = art ?: run {
        val d = getDrawable(R.mipmap.ic_launcher)!!
        val size = 192
        val b = android.graphics.Bitmap.createBitmap(size, size, android.graphics.Bitmap.Config.ARGB_8888)
        d.setBounds(0, 0, size, size)
        d.draw(android.graphics.Canvas(b))
        art = b
        b
    }

    private fun svcIntent(req: Int, action: String) = PendingIntent.getService(
        this, req, Intent(this, CoreVpnService::class.java).setAction(action), PendingIntent.FLAG_IMMUTABLE,
    )

    /**
     * Cross-OEM native control card: standard Android notification with action
     * buttons, no MediaSession hijacking, and no 1s speed-update spam.
     */
    private fun buildNativeCard(
        on: Boolean,
        busy: Boolean,
        title: String,
        text: String,
        connect: PendingIntent?,
    ): Notification {
        session?.isActive = false
        val b = Notification.Builder(this, CoreProtocol.CHANNEL_CARD)
            .setSmallIcon(R.drawable.ic_tile)
            .setLargeIcon(art())
            .setContentTitle(title)
            .setContentText(text)
            .setContentIntent(openApp())
            .setOngoing(true)
            .setOnlyAlertOnce(true)
            .setWhen(System.currentTimeMillis())
            .setShowWhen(false)
            .setSortKey("0000_mimox")
            .setVisibility(Notification.VISIBILITY_PUBLIC)
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.S) {
            b.setForegroundServiceBehavior(Notification.FOREGROUND_SERVICE_IMMEDIATE)
        }
        val nodes = on && CardNodes.file(this).exists()
        fun add(icon: Int, label: Int, pi: PendingIntent) {
            b.addAction(
                Notification.Action.Builder(
                    android.graphics.drawable.Icon.createWithResource(this, icon),
                    getString(label),
                    pi,
                ).build(),
            )
        }
        if (nodes) add(R.drawable.ic_prev, R.string.core_prev_short, svcIntent(5, CoreProtocol.ACTION_NODE_PREV))
        if (on) {
            add(R.drawable.ic_pause, R.string.core_disconnect, svcIntent(1, CoreProtocol.ACTION_STOP))
        } else if (connect != null) {
            add(R.drawable.ic_play, R.string.core_connect, connect)
        }
        if (nodes) add(R.drawable.ic_next, R.string.core_next_short, svcIntent(6, CoreProtocol.ACTION_NODE_NEXT))
        if (!on && !busy) add(R.drawable.ic_close, R.string.core_hide, svcIntent(4, CoreProtocol.ACTION_HIDE_CARD))
        return b.build()
    }

    /**
     * on: connected (⏮ ⏸ ⏭: previous node, disconnect, next node);
     * off: ▶ connects, and 隐藏 takes the card away.
     */
    private fun buildMedia(on: Boolean, busy: Boolean, title: String, text: String, connect: PendingIntent?): Notification {
        val s = session()
        s.setMetadata(
            MediaMetadata.Builder()
                .putString(MediaMetadata.METADATA_KEY_TITLE, title)
                .putString(MediaMetadata.METADATA_KEY_ARTIST, text)
                .putBitmap(MediaMetadata.METADATA_KEY_ALBUM_ART, art())
                .build(),
        )
        val nodes = on && CardNodes.file(this).exists()
        var actions = PlaybackState.ACTION_PLAY or PlaybackState.ACTION_PAUSE or PlaybackState.ACTION_PLAY_PAUSE
        if (nodes) actions = actions or PlaybackState.ACTION_SKIP_TO_NEXT or PlaybackState.ACTION_SKIP_TO_PREVIOUS
        val st = when {
            busy -> PlaybackState.STATE_BUFFERING
            on -> PlaybackState.STATE_PLAYING
            else -> PlaybackState.STATE_PAUSED
        }
        s.setPlaybackState(
            PlaybackState.Builder().setActions(actions).setState(st, PlaybackState.PLAYBACK_POSITION_UNKNOWN, if (on) 1f else 0f).build(),
        )
        val b = Notification.Builder(this, CoreProtocol.CHANNEL_CARD)
            .setSmallIcon(R.drawable.ic_tile)
            .setLargeIcon(art())
            .setContentTitle(title)
            .setContentText(text)
            .setContentIntent(openApp())
            .setOngoing(true)
            .setOnlyAlertOnce(true)
            .setShowWhen(false)
            .setVisibility(Notification.VISIBILITY_PUBLIC)
        val compact = mutableListOf<Int>()
        var i = 0
        fun add(icon: Int, label: Int, pi: PendingIntent, inCompact: Boolean = true) {
            b.addAction(
                Notification.Action.Builder(android.graphics.drawable.Icon.createWithResource(this, icon), getString(label), pi).build(),
            )
            if (inCompact) compact += i
            i++
        }
        if (nodes) add(R.drawable.ic_prev, R.string.core_prev, svcIntent(5, CoreProtocol.ACTION_NODE_PREV))
        if (on) {
            add(R.drawable.ic_pause, R.string.core_disconnect, svcIntent(1, CoreProtocol.ACTION_STOP))
        } else if (connect != null) {
            add(R.drawable.ic_play, R.string.core_connect, connect)
        }
        if (nodes) add(R.drawable.ic_next, R.string.core_next, svcIntent(6, CoreProtocol.ACTION_NODE_NEXT))
        if (!on && !busy) add(R.drawable.ic_close, R.string.core_hide, svcIntent(4, CoreProtocol.ACTION_HIDE_CARD), inCompact = false)
        b.setStyle(Notification.MediaStyle().setMediaSession(s.sessionToken).setShowActionsInCompactView(*compact.take(3).toIntArray()))
        return b.build()
    }

    private fun buildNotification(text: String): Notification {
        val mode = cardMode
        val busy = state == State.STARTING || text == getString(R.string.core_connecting)
        if (mode == CoreProtocol.CARD_MODE_NATIVE) {
            val title = getString(if (busy) R.string.core_connecting else R.string.core_on_title)
            val line = when {
                busy -> getString(R.string.core_connecting)
                cardNode != null -> cardNode!!
                else -> getString(R.string.core_native_connected_text)
            }
            return buildNativeCard(!busy, busy, title, line, null)
        }
        if (mode == CoreProtocol.CARD_MODE_MEDIA) {
            val line = if (busy) text else (cardNode?.let { "$it · $text" } ?: text)
            return buildMedia(!busy, busy, getString(if (busy) R.string.core_connecting else R.string.core_on_title), line, null)
        }
        // The plain notification: MimoX and the speed, 断开 when expanded.
        session?.isActive = false
        return Notification.Builder(this, CoreProtocol.CHANNEL_PLAIN)
            .setSmallIcon(R.drawable.ic_tile)
            .setContentTitle("MimoX")
            .setContentText(text)
            .setContentIntent(openApp())
            .setOngoing(true)
            .setOnlyAlertOnce(true)
            .setShowWhen(false)
            .addAction(Notification.Action.Builder(null, getString(R.string.core_disconnect), svcIntent(1, CoreProtocol.ACTION_STOP)).build())
            .build()
    }

    /**
     * After a disconnect (native or media card): Connect uses the last profile
     * and options (ACTION_START_LAST); without the VPN consent it opens MimoX
     * to ask for it and connect (ACTION_TILE_CONNECT).
     */
    private fun buildIdleNotification(error: String?): Notification {
        val connect = if (VpnService.prepare(this) == null && CoreProtocol.configFile(this).exists()) {
            PendingIntent.getForegroundService(
                this, 2, Intent(this, CoreVpnService::class.java).setAction(CoreProtocol.ACTION_START_LAST),
                PendingIntent.FLAG_IMMUTABLE or PendingIntent.FLAG_UPDATE_CURRENT,
            )
        } else {
            PendingIntent.getActivity(
                this, 3,
                Intent(this, MainActivity::class.java).setAction(CoreProtocol.ACTION_TILE_CONNECT)
                    .addFlags(Intent.FLAG_ACTIVITY_NEW_TASK or Intent.FLAG_ACTIVITY_SINGLE_TOP),
                PendingIntent.FLAG_IMMUTABLE or PendingIntent.FLAG_UPDATE_CURRENT,
            )
        }
        val title = getString(R.string.core_off_title)
        val text = error ?: getString(R.string.core_off_text)
        return if (cardMode == CoreProtocol.CARD_MODE_MEDIA) {
            buildMedia(false, false, title, text, connect)
        } else {
            buildNativeCard(false, false, title, text, connect)
        }
    }

    companion object {
        /** Read by the tiles (same :core process). */
        private var usageJournal: TrafficJournal? = null
        @Volatile var current: State = State.IDLE
        @Volatile var activeSecret: String = ""
        @Volatile var activeNode: String? = null

        fun refreshTiles(ctx: android.content.Context) {
            runCatching { TileService.requestListeningState(ctx, ComponentName(ctx, CoreTileService::class.java)) }
            runCatching { TileService.requestListeningState(ctx, ComponentName(ctx, NodeTileService::class.java)) }
        }

        fun ensureNotificationChannels(ctx: android.content.Context) {
            val nm = ctx.getSystemService(NotificationManager::class.java)
            runCatching { nm.deleteNotificationChannel("core") }
            // Native / media card channel: default importance, completely silent.
            nm.createNotificationChannel(
                NotificationChannel(CoreProtocol.CHANNEL_CARD, ctx.getString(R.string.core_channel), NotificationManager.IMPORTANCE_DEFAULT).apply {
                    setSound(null, null)
                    enableVibration(false)
                    enableLights(false)
                    setShowBadge(false)
                }
            )
            // Plain speed-only channel: low importance (no sound, no pop-up).
            nm.createNotificationChannel(
                NotificationChannel(CoreProtocol.CHANNEL_PLAIN, ctx.getString(R.string.core_channel_plain), NotificationManager.IMPORTANCE_LOW).apply {
                    setShowBadge(false)
                }
            )
        }

        // 0.0.0.0/0 without the private, CGNAT, loopback, link-local and
        // multicast / reserved ranges (for "bypass LAN").
        private val PUBLIC_V4 = listOf(
            "0.0.0.0/5", "8.0.0.0/7", "11.0.0.0/8", "12.0.0.0/6", "16.0.0.0/4", "32.0.0.0/3", "64.0.0.0/3",
            "96.0.0.0/6", "100.0.0.0/10", "100.128.0.0/9", "101.0.0.0/8", "102.0.0.0/7", "104.0.0.0/5",
            "112.0.0.0/5", "120.0.0.0/6", "124.0.0.0/7", "126.0.0.0/8", "128.0.0.0/3", "160.0.0.0/5",
            "168.0.0.0/8", "169.0.0.0/9", "169.128.0.0/10", "169.192.0.0/11", "169.224.0.0/12",
            "169.240.0.0/13", "169.248.0.0/14", "169.252.0.0/15", "169.255.0.0/16", "170.0.0.0/7",
            "172.0.0.0/12", "172.32.0.0/11", "172.64.0.0/10", "172.128.0.0/9", "173.0.0.0/8", "174.0.0.0/7",
            "176.0.0.0/4", "192.0.0.0/9", "192.128.0.0/11", "192.160.0.0/13", "192.169.0.0/16",
            "192.170.0.0/15", "192.172.0.0/14", "192.176.0.0/12", "192.192.0.0/10", "193.0.0.0/8",
            "194.0.0.0/7", "196.0.0.0/6", "200.0.0.0/5", "208.0.0.0/4",
        )

        private const val TAG = "MimoXCore"
        private const val NOTIFICATION_ID = 1
        private const val MTU = 1500
        // Must match engine.androidTunPrefix in core/engine/engine.go.
        private const val TUN_V4 = "172.19.0.1"
        private const val TUN_DNS = "172.19.0.2"
        private const val TUN_V6 = "fdfe:dcba:9876::1"

        private fun randomSecret(): String {
            val b = ByteArray(24)
            SecureRandom().nextBytes(b)
            return b.joinToString("") { "%02x".format(it) }
        }

        fun formatRate(bytesPerSec: Long): String = when {
            bytesPerSec >= 1 shl 20 -> "%.1f MB/s".format(bytesPerSec / 1048576.0)
            bytesPerSec >= 1 shl 10 -> "%.1f KB/s".format(bytesPerSec / 1024.0)
            else -> "$bytesPerSec B/s"
        }
    }
}

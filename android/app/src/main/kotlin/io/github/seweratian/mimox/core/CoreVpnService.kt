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
import io.github.seweratian.mimox.MainActivity
import io.github.seweratian.mimox.R
import io.github.seweratian.mimox.core.CoreProtocol.AppMode
import io.github.seweratian.mimox.core.CoreProtocol.State
import java.security.SecureRandom
import java.util.concurrent.Executors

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
            CoreProtocol.MSG_VALIDATE, CoreProtocol.MSG_RELOAD, CoreProtocol.MSG_CALL -> handleRequest(msg)
            CoreProtocol.MSG_STOP -> handleStopRequest(msg)
            CoreProtocol.MSG_CLEAR_SNAPSHOT -> handleClearSnapshotRequest(msg)
            CoreProtocol.MSG_GET_STATE -> handleGetStateRequest(msg)
            CoreProtocol.MSG_UPDATE_IDENTITY -> handleUpdateIdentityRequest(msg)
        }
        true
    })

    /**
     * F4-07: updates the running core's advertised deploymentId & configHash on
     * hot reload / rollback and notifies bound clients.
     */
    private fun handleUpdateIdentityRequest(msg: Message) {
        val reqId = msg.data.getInt(CoreProtocol.KEY_REQ_ID)
        val replyTo = msg.replyTo
        if (state != State.RUNNING) {
            sendReply(replyTo, CoreProtocol.MSG_UPDATE_IDENTITY, reqId, "core is not running")
            return
        }
        val nextDep = msg.data.getString(CoreProtocol.KEY_DEPLOYMENT_ID)
        val nextHash = msg.data.getString(CoreProtocol.KEY_CONFIG_HASH)
        if (!nextDep.isNullOrEmpty()) deploymentId = nextDep
        if (!nextHash.isNullOrEmpty()) configHash = nextHash
        clients.toList().forEach { pushState(it) }
        sendReply(replyTo, CoreProtocol.MSG_UPDATE_IDENTITY, reqId, null)
    }

    /**
     * F4-01 / F4-07: replies with a full authoritative state & identity snapshot
     * directly over Messenger without relying on EventChannel delivery timing.
     */
    private fun handleGetStateRequest(msg: Message) {
        val replyTo = msg.replyTo ?: return
        val reqId = msg.data.getInt(CoreProtocol.KEY_REQ_ID)
        val bundle = buildStateBundle().apply {
            putInt(CoreProtocol.KEY_REQ_ID, reqId)
        }
        try {
            replyTo.send(Message.obtain(null, CoreProtocol.MSG_GET_STATE + CoreProtocol.REPLY_OFFSET).apply {
                data = bundle
            })
        } catch (_: RemoteException) {
            // client went away
        }
    }

    private fun sendReply(replyTo: Messenger?, what: Int, reqId: Int, error: String?) {
        if (replyTo == null) return
        val reply = Message.obtain(null, what + CoreProtocol.REPLY_OFFSET).apply {
            data = Bundle().apply {
                putInt(CoreProtocol.KEY_REQ_ID, reqId)
                putString(CoreProtocol.KEY_ERROR, error)
            }
        }
        try {
            replyTo.send(reply)
        } catch (_: RemoteException) {
            // client went away
        }
    }

    /**
     * AUD-03: synchronous stop acknowledgement. Waits until [NativeCore.nativeStop]
     * and VpnService cleanup have completed on [worker] + [main] before replying.
     */
    private fun handleStopRequest(msg: Message) {
        val reqId = msg.data.getInt(CoreProtocol.KEY_REQ_ID)
        val replyTo = msg.replyTo
        stop(error = null, revoked = false, ackWhat = CoreProtocol.MSG_STOP, ackReqId = reqId, ackReplyTo = replyTo)
    }

    /**
     * AUD-03: serialized snapshot cleanup & disk verification in `:core`.
     */
    private fun handleClearSnapshotRequest(msg: Message) {
        val reqId = msg.data.getInt(CoreProtocol.KEY_REQ_ID)
        val replyTo = msg.replyTo
        worker.execute {
            val err = runCatching { CoreProtocol.clearSnapshotVerified(this) }
                .exceptionOrNull()?.let { it.message ?: it.toString() }
            main.post {
                cardNode = null
                activeNode = null
                refreshTiles(this)
                if (state == State.IDLE || state == State.ERROR) {
                    showingNotification = false
                    runCatching { getSystemService(NotificationManager::class.java)?.cancel(NOTIFICATION_ID) }
                    session?.isActive = false
                    runCatching { stopForeground(STOP_FOREGROUND_REMOVE) }
                    stopSelf()
                }
                sendReply(replyTo, CoreProtocol.MSG_CLEAR_SNAPSHOT, reqId, err)
            }
        }
    }

    /** Validate / reload run on [worker] (they can block); the reply goes to msg.replyTo. */
    private fun handleRequest(msg: Message) {
        val what = msg.what
        val reqId = msg.data.getInt(CoreProtocol.KEY_REQ_ID)
        val replyTo = msg.replyTo ?: return
        val callIn = msg.data.getString(CoreProtocol.KEY_IN)
        val callOut = msg.data.getString(CoreProtocol.KEY_OUT)
        val expectedSeq = runSeq
        worker.execute {
            val candidate = if (callIn != null && what != CoreProtocol.MSG_CALL) java.io.File(callIn) else CoreProtocol.candidateFile(this)
            val error = try {
                runCatching {
                    when (what) {
                        CoreProtocol.MSG_CALL ->
                            if (callIn == null || callOut == null) "bad call" else NativeCore.nativeCall(callIn, callOut)
                        CoreProtocol.MSG_VALIDATE ->
                            NativeCore.nativeValidate(
                                CoreProtocol.homeDir(this).absolutePath,
                                candidate.absolutePath,
                                xrayBinary(),
                            )
                        else -> if (expectedSeq != runSeq || !coreRunning) {
                            "core is not running or session was revoked"
                        } else {
                            val reloadErr = NativeCore.nativeReload(candidate.absolutePath)
                            if (expectedSeq != runSeq) {
                                // Session revoked/superseded during reload: never commit candidate or keep core alive.
                                if (coreRunning) {
                                    runCatching { NativeCore.nativeStop() }
                                    coreRunning = false
                                }
                                "session was revoked during reload"
                            } else {
                                reloadErr ?: run {
                                    candidate.copyTo(CoreProtocol.configFile(this), overwrite = true)
                                    configHash = CoreProtocol.sha256File(CoreProtocol.configFile(this))
                                    main.post { clients.toList().forEach { pushState(it) } }
                                    null
                                }
                            }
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

    private val instanceId: String = randomSecret().take(16)
    private var mtu = MTU
    private var state = State.IDLE
    @Volatile private var runSeq = 0
    @Volatile private var lastRevoked = false
    @Volatile private var lastEvent = "normal"
    @Volatile private var deploymentId: String? = null
    @Volatile private var configHash: String? = null
    private var lastError: String? = null
    private var secret: String = ""

    private var networkCallback: ConnectivityManager.NetworkCallback? = null
    private var activeNetwork: Network? = null
    private var lastSystemDns: String? = null
    /** The card's node (its group's choice), read every few seconds. */
    @Volatile private var cardNode: String? = null
    private var lastUp = 0L
    private var lastDown = 0L
    private var ticks = 0
    private var notifiedRunning = false
    private var showingNotification = false

    private val trafficTick = object : Runnable {
        override fun run() {
            if (state != State.RUNNING) return
            val seq = runSeq
            val readNode = ticks++ % 5 == 0
            val mode = cardMode
            if (mode == CoreProtocol.CARD_MODE_NATIVE) {
                // Native control card avoids 1s speed-update spam so HyperOS /
                // ColorOS / OriginOS do not rate-limit or fold the notification.
                if (readNode || !notifiedRunning) {
                    worker.execute {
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
                worker.execute {
                    val prevNode = cardNode
                    var nextNode = prevNode
                    if (readNode) {
                        val c = CardNodes.load(this@CoreVpnService)
                        nextNode = if (c == null) null else (CardNodes.now(this@CoreVpnService, secret, c.group) ?: cardNode)
                        cardNode = nextNode
                        activeNode = nextNode
                    }
                    val t = runCatching { NativeCore.nativeTraffic() }.getOrNull() ?: return@execute
                    main.post {
                        if (seq == runSeq && state == State.RUNNING) {
                            notifiedRunning = true
                            updateNotification(t[0], t[1])
                            if (nextNode != prevNode) refreshTiles(this@CoreVpnService)
                        }
                    }
                }
            }
            main.postDelayed(this, 1000)
        }
    }

    override fun onBind(intent: Intent?): IBinder? =
        if (intent?.action == CoreProtocol.ACTION_BIND_STATE) messenger.binder else super.onBind(intent)

    override fun onStartCommand(intent: Intent?, flags: Int, startId: Int): Int {
        when (intent?.action) {
            CoreProtocol.ACTION_START -> {
                // Must enter the foreground quickly after startForegroundService().
                enterForeground()
                if (CoreProtocol.isRestoreInProgress(this)) {
                    stop("backup restore is in progress")
                } else {
                    val o = Options.from(intent)
                    o.save(this)
                    start(o)
                }
            }
            CoreProtocol.ACTION_START_LAST -> {
                enterForeground()
                if (CoreProtocol.isRestoreInProgress(this)) {
                    stop("backup restore is in progress")
                } else if (!CoreProtocol.configFile(this).exists()) {
                    stop("connect once in MimoX first")
                } else {
                    start(Options.load(this))
                }
            }
            CoreProtocol.ACTION_STOP -> stop(null)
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
            // Restarted by the system with a null intent: nothing to resume yet (M0).
            else -> if (state == State.IDLE) stopSelf()
        }
        return START_NOT_STICKY
    }

    /** What a start needs besides the config file; kept for the tile and boot. */
    data class Options(
        val mode: AppMode,
        val apps: List<String>,
        val mtu: Int,
        val ipv6: Boolean,
        val allowBypass: Boolean,
        val bypassLan: Boolean,
        val httpPort: Int,
        val deploymentId: String? = null,
        val configHash: String? = null,
    ) {
        fun save(ctx: android.content.Context) {
            val ed = CoreProtocol.lastStart(ctx).edit()
                .putString("mode", mode.name)
                .putStringSet("apps", apps.toSet())
                .putInt("mtu", mtu)
                .putBoolean("ipv6", ipv6)
                .putBoolean("allowBypass", allowBypass)
                .putBoolean("bypassLan", bypassLan)
                .putInt("httpPort", httpPort)
            if (deploymentId != null) ed.putString("deploymentId", deploymentId) else ed.remove("deploymentId")
            if (configHash != null) ed.putString("configHash", configHash) else ed.remove("configHash")
            ed.apply()
        }

        companion object {
            fun from(i: Intent) = Options(
                mode = runCatching { AppMode.valueOf(i.getStringExtra(CoreProtocol.EXTRA_APP_MODE) ?: "ALL") }.getOrDefault(AppMode.ALL),
                apps = i.getStringArrayListExtra(CoreProtocol.EXTRA_APPS) ?: arrayListOf(),
                mtu = i.getIntExtra(CoreProtocol.EXTRA_MTU, MTU).coerceIn(1280, 9000),
                ipv6 = i.getBooleanExtra(CoreProtocol.EXTRA_IPV6, true),
                allowBypass = i.getBooleanExtra(CoreProtocol.EXTRA_ALLOW_BYPASS, false),
                bypassLan = i.getBooleanExtra(CoreProtocol.EXTRA_BYPASS_LAN, false),
                httpPort = i.getIntExtra(CoreProtocol.EXTRA_HTTP_PORT, 0),
                deploymentId = i.getStringExtra(CoreProtocol.EXTRA_DEPLOYMENT_ID),
                configHash = i.getStringExtra(CoreProtocol.EXTRA_CONFIG_HASH),
            )

            fun load(ctx: android.content.Context): Options {
                val p = CoreProtocol.lastStart(ctx)
                return Options(
                    mode = runCatching { AppMode.valueOf(p.getString("mode", "ALL")!!) }.getOrDefault(AppMode.ALL),
                    apps = p.getStringSet("apps", emptySet())!!.toList(),
                    mtu = p.getInt("mtu", MTU).coerceIn(1280, 9000),
                    ipv6 = p.getBoolean("ipv6", true),
                    allowBypass = p.getBoolean("allowBypass", false),
                    bypassLan = p.getBoolean("bypassLan", false),
                    httpPort = p.getInt("httpPort", 0),
                    deploymentId = p.getString("deploymentId", null),
                    configHash = p.getString("configHash", null),
                )
            }
        }
    }

    /** Starting while running is a full restart: per-app changes need a new TUN. */
    private fun start(o: Options) {
        if (CoreProtocol.isRestoreInProgress(this)) {
            stop("backup restore is in progress")
            return
        }
        val seq = ++runSeq
        lastRevoked = false
        lastEvent = "normal"
        deploymentId = o.deploymentId
        configHash = o.configHash ?: CoreProtocol.sha256File(CoreProtocol.configFile(this))
        mtu = o.mtu
        cardNode = null
        activeNode = null
        ticks = 0
        notifiedRunning = false
        setState(State.STARTING)
        worker.execute {
            if (seq != runSeq) return@execute
            if (coreRunning) {
                NativeCore.nativeStop()
                coreRunning = false
            }
            val err = runCatching { startCore(o, seq) }.getOrElse { it.message ?: it.toString() }
            main.post {
                if (seq != runSeq) return@post
                if (err == null) {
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

    /**
     * Runs on [worker]. Returns null on success or an error message.
     *
     * Enforces single-close FD ownership & revoke priority (R6 / runtime-contract §4):
     * - Before `detachFd()`, Kotlin owns `pfd` and closes it if revoked/superseded.
     * - Once `detachFd()` is called, if `nativeStart` throws or returns an error
     *   (native did not take ownership), Kotlin closes `fd` exactly once via `adoptFd`.
     * - Once `nativeStart` returns null (native owns `fd`), a concurrent revoke
     *   immediately calls `nativeStop()` so Go closes `fd` exactly once without
     *   Kotlin double-closing or leaving a revoked VPN alive.
     */
    private fun startCore(o: Options, seq: Int): String? {
        if (seq != runSeq) return "VPN start superseded or revoked"
        if (CoreProtocol.isRestoreInProgress(this)) return "backup restore is in progress"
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

        if (seq != runSeq) return "VPN start superseded or revoked"
        val pfd: ParcelFileDescriptor = builder.establish()
            ?: return "VPN permission was revoked or another VPN is always-on"
        if (seq != runSeq) {
            // Revoked or stopped while establish() was running: close immediately before detach!
            runCatching { pfd.close() }
            return "VPN start superseded or revoked"
        }
        val fd = pfd.detachFd() // Single-close handoff begins here

        secret = randomSecret()
        activeSecret = secret
        val sock = CoreProtocol.controllerSocket(this)
        sock.delete()
        pushSystemDns(initialDns, force = true)
        val err = try {
            NativeCore.nativeStart(
                CoreProtocol.homeDir(this).absolutePath,
                config.absolutePath,
                fd,
                sock.absolutePath,
                secret,
                xrayBinary(),
            )
        } catch (t: Throwable) {
            // JNI failed before or during nativeStart: close detached fd exactly once.
            runCatching { ParcelFileDescriptor.adoptFd(fd).close() }
            return t.message ?: t.toString()
        }
        if (err != null) {
            // Start failed before mihomo took the fd: close it ourselves exactly once.
            runCatching { ParcelFileDescriptor.adoptFd(fd).close() }
            return err
        }
        // Native core now owns fd. If revoke/stop or restore barrier arrived concurrently
        // while nativeStart was executing, tear down immediately via nativeStop()
        // (which closes fd once) so a revoked or barrier-blocked VPN never stays active.
        if (seq != runSeq || CoreProtocol.isRestoreInProgress(this)) {
            runCatching { performNativeStop() }
            coreRunning = false
            return if (CoreProtocol.isRestoreInProgress(this)) "backup restore started during VPN start" else "VPN was revoked during start"
        }
        coreRunning = true
        return null
    }

    private fun performNativeStop() {
        val hook = testNativeStop
        if (hook != null) {
            hook()
        } else {
            NativeCore.nativeStop()
        }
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

    private fun stop(
        error: String?,
        revoked: Boolean = false,
        ackWhat: Int? = null,
        ackReqId: Int = 0,
        ackReplyTo: Messenger? = null,
    ) {
        if (!revoked && ackReplyTo == null && state == State.STOPPING) return
        if (!revoked && ackReplyTo == null && state == State.IDLE && error == null) return
        val seq = ++runSeq
        lastRevoked = revoked
        lastEvent = if (revoked) "revoked" else "stopped"
        cardNode = null
        activeNode = null
        activeSecret = ""
        deploymentId = null
        configHash = null
        notifiedRunning = false
        setState(State.STOPPING)
        main.removeCallbacks(trafficTick)
        unregisterNetworkCallback()
        worker.execute {
            val stopErr = if (coreRunning) {
                runCatching { performNativeStop() }
                    .onSuccess { coreRunning = false }
                    .exceptionOrNull()?.let { it.message ?: it.toString() }
            } else {
                null
            }
            main.post {
                if (seq == runSeq) {
                    val effectiveError = error ?: stopErr
                    lastError = effectiveError
                    setState(if (effectiveError == null) State.IDLE else State.ERROR)
                    if (cardMode != CoreProtocol.CARD_MODE_PLAIN) {
                        // Both native control card and media card stay on screen
                        // with a 1-tap Connect action until the user taps 隐藏.
                        if (cardMode != CoreProtocol.CARD_MODE_MEDIA) session?.isActive = false
                        showingNotification = true
                        ensureChannels()
                        runCatching {
                            getSystemService(NotificationManager::class.java).notify(NOTIFICATION_ID, buildIdleNotification(effectiveError))
                        }
                    } else {
                        // The plain notification goes with the connection.
                        showingNotification = false
                        session?.isActive = false
                        stopForeground(STOP_FOREGROUND_REMOVE)
                        stopSelf()
                    }
                }
                if (ackWhat != null && ackReplyTo != null) {
                    sendReply(ackReplyTo, ackWhat, ackReqId, stopErr)
                }
            }
        }
    }

    /**
     * SPEC F-RUN-10 / R6 / P1-03: system revocation immediately invalidates the
     * active session generation and broadcasts `revoked = true` to the UI
     * SessionCoordinator before asynchronous teardown finishes.
     */
    override fun onRevoke() {
        runSeq++
        lastRevoked = true
        lastEvent = "revoked"
        lastError = "VPN was revoked by the system or another VPN app"
        clients.toList().forEach { pushState(it) }
        stop("VPN was revoked by the system or another VPN app", revoked = true)
    }

    override fun onDestroy() {
        runSeq++
        lastRevoked = true
        lastEvent = "destroyed"
        clients.toList().forEach { pushState(it) }
        showingNotification = false
        activeSecret = ""
        activeNode = null
        session?.release()
        session = null
        main.removeCallbacks(trafficTick)
        unregisterNetworkCallback()
        if (coreRunning) {
            worker.execute { NativeCore.nativeStop(); coreRunning = false }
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

    /** Must run on [worker]. */
    private fun pushSystemDns(servers: String, force: Boolean = false) {
        if (!force && servers == lastSystemDns) return
        lastSystemDns = servers
        runCatching { NativeCore.nativeUpdateSystemDns(servers) }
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
                    if (dns.isNotEmpty()) {
                        worker.execute { pushSystemDns(dns) }
                    }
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
                        if (coreRunning) runCatching { NativeCore.nativeCloseConnections() }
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
                    if (dns.isNotEmpty()) pushSystemDns(dns)
                    if (switched && coreRunning) runCatching { NativeCore.nativeCloseConnections() }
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
        // Both quick settings tiles reflect the new state.
        refreshTiles(this)
        if (s == State.IDLE || s == State.STARTING || s == State.RUNNING) lastError = null
        clients.toList().forEach { pushState(it) }
    }

    private fun buildStateBundle(): Bundle = Bundle().apply {
        putString(CoreProtocol.KEY_STATE, state.name)
        putString(CoreProtocol.KEY_ERROR, lastError)
        putString(CoreProtocol.KEY_SECRET, secret)
        putString(CoreProtocol.KEY_INSTANCE_ID, instanceId)
        putInt(CoreProtocol.KEY_GENERATION, runSeq)
        putBoolean(CoreProtocol.KEY_REVOKED, lastRevoked)
        putString(CoreProtocol.KEY_EVENT, lastEvent)
        putString(CoreProtocol.KEY_DEPLOYMENT_ID, deploymentId)
        putString(CoreProtocol.KEY_CONFIG_HASH, configHash)
        putBoolean(CoreProtocol.KEY_INITIALIZED, true)
    }

    private fun pushState(client: Messenger) {
        val data = buildStateBundle()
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
        val n = buildNotification(getString(R.string.core_connecting))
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
        val rates = "↑ ${formatRate(up)}   ↓ ${formatRate(down)}"
        showingNotification = true
        getSystemService(NotificationManager::class.java).notify(NOTIFICATION_ID, buildNotification(rates))
    }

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
        if (CoreProtocol.isRestoreInProgress(this)) return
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
        val connect = if (CoreProtocol.isRestoreInProgress(this)) {
            null
        } else if (VpnService.prepare(this) == null && CoreProtocol.configFile(this).exists()) {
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
        @Volatile var current: State = State.IDLE
        @Volatile var activeSecret: String = ""
        @Volatile var activeNode: String? = null
        /** Test hook for JVM Robolectric unit tests (never set in production). */
        @Volatile internal var testNativeStop: (() -> Unit)? = null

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

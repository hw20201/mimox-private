package io.github.seweratian.mimox.core

import android.app.Notification
import android.app.NotificationChannel
import android.app.NotificationManager
import android.app.PendingIntent
import android.content.Intent
import android.content.pm.PackageManager
import android.content.pm.ServiceInfo
import android.net.ConnectivityManager
import android.net.Network
import android.net.NetworkCapabilities
import android.net.VpnService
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
        worker.execute {
            val candidate = CoreProtocol.candidateFile(this)
            val error = runCatching {
                when (what) {
                    CoreProtocol.MSG_CALL ->
                        if (callIn == null || callOut == null) "bad call" else NativeCore.nativeCall(callIn, callOut)
                    CoreProtocol.MSG_VALIDATE ->
                        NativeCore.nativeValidate(CoreProtocol.homeDir(this).absolutePath, candidate.absolutePath)
                    else -> if (!coreRunning) {
                        "core is not running"
                    } else {
                        NativeCore.nativeReload(candidate.absolutePath)
                            ?: run { candidate.copyTo(CoreProtocol.configFile(this), overwrite = true); null }
                    }
                }
            }.getOrElse { it.message ?: it.toString() }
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
    private var state = State.IDLE
    private var lastError: String? = null
    private var secret: String = ""

    private var networkCallback: ConnectivityManager.NetworkCallback? = null
    private val trafficTick = object : Runnable {
        override fun run() {
            if (state != State.RUNNING) return
            worker.execute {
                val t = runCatching { NativeCore.nativeTraffic() }.getOrNull() ?: return@execute
                main.post { updateNotification(t[0], t[1]) }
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
                val mode = runCatching {
                    AppMode.valueOf(intent.getStringExtra(CoreProtocol.EXTRA_APP_MODE) ?: "ALL")
                }.getOrDefault(AppMode.ALL)
                val apps = intent.getStringArrayListExtra(CoreProtocol.EXTRA_APPS) ?: arrayListOf()
                mtu = intent.getIntExtra(CoreProtocol.EXTRA_MTU, MTU).coerceIn(1280, 9000)
                start(mode, apps)
            }
            CoreProtocol.ACTION_STOP -> stop(null)
            // Restarted by the system with a null intent: nothing to resume yet (M0).
            else -> if (state == State.IDLE) stopSelf()
        }
        return START_NOT_STICKY
    }

    /** Starting while running is a full restart: per-app changes need a new TUN. */
    private fun start(mode: AppMode, apps: List<String>) {
        setState(State.STARTING)
        worker.execute {
            if (coreRunning) {
                NativeCore.nativeStop()
                coreRunning = false
            }
            val err = runCatching { startCore(mode, apps) }.getOrElse { it.message ?: it.toString() }
            main.post {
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

    /** Runs on [worker]. Returns null on success or an error message. */
    private fun startCore(mode: AppMode, apps: List<String>): String? {
        val config = CoreProtocol.configFile(this)
        if (!config.exists()) return "config file is missing"
        if (mode == AppMode.ALLOW && apps.none { it != packageName }) {
            // An empty allow-list must not silently turn into "route every app".
            return "allow-list is empty"
        }

        val builder = Builder()
            .setSession("MimoX")
            .setMtu(mtu)
            .addAddress(TUN_V4, 30)
            .addRoute("0.0.0.0", 0)
            // IPv6 goes into the TUN too; otherwise it would leak around the VPN.
            .addAddress(TUN_V6, 126)
            .addRoute("::", 0)
            .addDnsServer(TUN_DNS)
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q) builder.setMetered(false)
        applyAppMode(builder, mode, apps)

        val pfd: ParcelFileDescriptor = builder.establish()
            ?: return "VPN permission was revoked or another VPN is always-on"
        val fd = pfd.detachFd() // Go owns it from here on

        secret = randomSecret()
        val sock = CoreProtocol.controllerSocket(this)
        sock.delete()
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
    private fun applyAppMode(builder: Builder, mode: AppMode, apps: List<String>) {
        val self = packageName
        when (mode) {
            AppMode.ALL -> builder.addDisallowedApplication(self)
            AppMode.DENY -> {
                builder.addDisallowedApplication(self)
                apps.filter { it != self }.forEach { addSafely { builder.addDisallowedApplication(it) } }
            }
            // Never contains self, so our uid stays outside the VPN.
            AppMode.ALLOW -> apps.filter { it != self }.forEach { addSafely { builder.addAllowedApplication(it) } }
        }
    }

    private inline fun addSafely(block: () -> Unit) {
        try {
            block()
        } catch (e: PackageManager.NameNotFoundException) {
            // Uninstalled since the list was saved; skip it.
        }
    }

    private fun stop(error: String?) {
        if (state == State.STOPPING) return
        setState(State.STOPPING)
        main.removeCallbacks(trafficTick)
        unregisterNetworkCallback()
        worker.execute {
            if (coreRunning) {
                NativeCore.nativeStop()
                coreRunning = false
            }
            main.post {
                lastError = error
                setState(if (error == null) State.IDLE else State.ERROR)
                stopForeground(STOP_FOREGROUND_REMOVE)
                stopSelf()
            }
        }
    }

    /** SPEC F-RUN-10: the user revoked the VPN or another VPN took over. */
    override fun onRevoke() {
        stop("VPN was revoked by the system or another VPN app")
    }

    override fun onDestroy() {
        main.removeCallbacks(trafficTick)
        unregisterNetworkCallback()
        if (coreRunning) {
            worker.execute { NativeCore.nativeStop(); coreRunning = false }
        }
        worker.shutdown()
        super.onDestroy()
    }

    // --- network changes (SPEC F-RUN-9) ---

    private fun registerNetworkCallback() {
        if (networkCallback != null) return
        val cm = getSystemService(ConnectivityManager::class.java)
        val cb = object : ConnectivityManager.NetworkCallback() {
            override fun onAvailable(network: Network) {
                update(network)
            }

            override fun onCapabilitiesChanged(network: Network, caps: NetworkCapabilities) {
                update(network)
            }

            override fun onLost(network: Network) {
                setUnderlyingNetworks(null)
            }

            private fun update(network: Network) {
                setUnderlyingNetworks(arrayOf(network))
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
    }

    // --- state fan-out ---

    private fun setState(s: State) {
        state = s
        if (s != State.ERROR) lastError = if (s == State.IDLE) null else lastError
        clients.toList().forEach { pushState(it) }
    }

    private fun pushState(client: Messenger) {
        val data = Bundle().apply {
            putString(CoreProtocol.KEY_STATE, state.name)
            putString(CoreProtocol.KEY_ERROR, lastError)
            putString(CoreProtocol.KEY_SECRET, secret)
        }
        try {
            client.send(Message.obtain(null, CoreProtocol.MSG_STATE).apply { this.data = data })
        } catch (e: RemoteException) {
            clients -= client
        }
    }

    // --- foreground notification ---

    private fun enterForeground() {
        val nm = getSystemService(NotificationManager::class.java)
        nm.createNotificationChannel(
            NotificationChannel(CHANNEL, getString(R.string.core_channel), NotificationManager.IMPORTANCE_LOW)
        )
        val n = buildNotification(getString(R.string.core_connecting))
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.UPSIDE_DOWN_CAKE) {
            startForeground(NOTIFICATION_ID, n, ServiceInfo.FOREGROUND_SERVICE_TYPE_SPECIAL_USE)
        } else {
            startForeground(NOTIFICATION_ID, n)
        }
    }

    private fun updateNotification(up: Long, down: Long) {
        val text = "↑ ${formatRate(up)}   ↓ ${formatRate(down)}"
        getSystemService(NotificationManager::class.java).notify(NOTIFICATION_ID, buildNotification(text))
    }

    private fun buildNotification(text: String): Notification {
        val open = PendingIntent.getActivity(
            this, 0, Intent(this, MainActivity::class.java),
            PendingIntent.FLAG_IMMUTABLE or PendingIntent.FLAG_UPDATE_CURRENT,
        )
        val stop = PendingIntent.getService(
            this, 1, Intent(this, CoreVpnService::class.java).setAction(CoreProtocol.ACTION_STOP),
            PendingIntent.FLAG_IMMUTABLE,
        )
        return Notification.Builder(this, CHANNEL)
            .setSmallIcon(R.mipmap.ic_launcher)
            .setContentTitle("MimoX")
            .setContentText(text)
            .setContentIntent(open)
            .setOngoing(true)
            .setOnlyAlertOnce(true)
            .addAction(Notification.Action.Builder(null, getString(R.string.core_disconnect), stop).build())
            .build()
    }

    companion object {
        private const val TAG = "MimoXCore"
        private const val CHANNEL = "core"
        private const val NOTIFICATION_ID = 1
        private const val MTU = 9000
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

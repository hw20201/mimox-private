package io.github.seweratian.mimox

import android.Manifest
import android.content.ComponentName
import android.content.Context
import android.content.Intent
import android.content.ServiceConnection
import android.content.pm.ApplicationInfo
import android.content.pm.PackageManager
import android.net.VpnService
import android.os.Build
import android.os.Bundle
import android.os.Handler
import android.os.IBinder
import android.os.Looper
import android.os.Message
import android.os.Messenger
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.EventChannel
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel
import io.github.seweratian.mimox.core.CardNodes
import io.github.seweratian.mimox.core.CoreProtocol
import io.github.seweratian.mimox.core.CoreTileService
import io.github.seweratian.mimox.core.CoreVpnService
import io.github.seweratian.mimox.core.NodeTileService
import java.util.concurrent.Executors

/**
 * Flutter <-> core bridge for the UI process (SPEC §6.1).
 *
 * MethodChannel "mimox/core": start / stop / controller / listApps
 * EventChannel  "mimox/core/state": {state, error, secret}
 */
class MainActivity : FlutterActivity() {

    private var stateSink: EventChannel.EventSink? = null
    // F4-01 / F4-06: null until a real MSG_STATE / MSG_GET_STATE snapshot arrives
    // from the bound CoreVpnService — NEVER default to fake IDLE before bind!
    private var lastState: Map<String, Any?>? = null
    private var stateInitialized = false
    private val stateWaiters = mutableListOf<(Map<String, Any?>?) -> Unit>()
    private val boundWaiters = mutableListOf<(Messenger?) -> Unit>()

    private val main = Handler(Looper.getMainLooper())
    private val io = Executors.newSingleThreadExecutor()

    private var nextReqId = 1
    private val pending = mutableMapOf<Int, MethodChannel.Result>()

    private fun bundleToStateMap(d: Bundle): Map<String, Any?> = mapOf(
        "state" to d.getString(CoreProtocol.KEY_STATE),
        "error" to d.getString(CoreProtocol.KEY_ERROR),
        "secret" to d.getString(CoreProtocol.KEY_SECRET),
        "instanceId" to d.getString(CoreProtocol.KEY_INSTANCE_ID),
        "generation" to d.getInt(CoreProtocol.KEY_GENERATION, 0),
        "revoked" to d.getBoolean(CoreProtocol.KEY_REVOKED, false),
        "event" to (d.getString(CoreProtocol.KEY_EVENT) ?: "normal"),
        "deploymentId" to d.getString(CoreProtocol.KEY_DEPLOYMENT_ID),
        "configHash" to d.getString(CoreProtocol.KEY_CONFIG_HASH),
        "initialized" to d.getBoolean(CoreProtocol.KEY_INITIALIZED, true),
    )

    private fun updateLastState(next: Map<String, Any?>): Boolean {
        val cur = lastState
        if (cur != null && stateInitialized) {
            val curInst = cur["instanceId"] as? String
            val nextInst = next["instanceId"] as? String
            val curGen = (cur["generation"] as? Int) ?: 0
            val nextGen = (next["generation"] as? Int) ?: 0
            if (curGen > 0 && nextGen > 0 && nextGen < curGen && (curInst == null || nextInst == null || curInst == nextInst)) {
                return false
            }
        }
        lastState = next
        stateInitialized = true
        val waiters = stateWaiters.toList()
        stateWaiters.clear()
        for (w in waiters) runCatching { w(next) }
        return true
    }

    private val incoming = Messenger(Handler(Looper.getMainLooper()) { msg ->
        if (msg.what == CoreProtocol.MSG_GET_STATE + CoreProtocol.REPLY_OFFSET) {
            val id = msg.data.getInt(CoreProtocol.KEY_REQ_ID)
            val mapped = bundleToStateMap(msg.data)
            updateLastState(mapped)
            pending.remove(id)?.success(lastState ?: mapped)
            return@Handler true
        }
        if (msg.what >= CoreProtocol.REPLY_OFFSET) {
            val id = msg.data.getInt(CoreProtocol.KEY_REQ_ID)
            pending.remove(id)?.success(msg.data.getString(CoreProtocol.KEY_ERROR))
            return@Handler true
        }
        if (msg.what == CoreProtocol.MSG_STATE) {
            val mapped = bundleToStateMap(msg.data)
            if (updateLastState(mapped)) {
                stateSink?.success(mapped)
            }
        }
        true
    })
    private var service: Messenger? = null
    private var coreBound = false
    private var inForeground = false
    private val connection = object : ServiceConnection {
        override fun onServiceConnected(name: ComponentName?, binder: IBinder?) {
            val m = Messenger(binder)
            service = m
            val waiters = boundWaiters.toList()
            boundWaiters.clear()
            for (w in waiters) runCatching { w(m) }
            runCatching {
                m.send(Message.obtain(null, CoreProtocol.MSG_REGISTER).apply { replyTo = incoming })
            }
        }

        override fun onServiceDisconnected(name: ComponentName?) {
            // The :core process died; fail in-flight requests, signal revocation so
            // SessionCoordinator fences any in-flight UI deployment, and rebind later (P1-03).
            service = null
            failPending("core process exited")
            val died = mapOf(
                "state" to CoreProtocol.State.IDLE.name,
                "error" to "core process exited",
                "revoked" to true,
                "event" to "process_died",
                "initialized" to true,
            )
            lastState = died
            stateInitialized = true
            stateSink?.success(died)
        }
    }

    private fun failPending(reason: String) {
        val entries = pending.values.toList()
        pending.clear()
        for (r in entries) {
            runCatching { r.success(reason) }
        }
    }

    private var pendingStart: Intent? = null
    private var appChannel: MethodChannel? = null
    private var dartLinkReady = false
    private var pendingDeepLink: String? = null

    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        if (savedInstanceState == null) {
            handleTileConnect(intent)
            handleDeepLink(intent)
        }
    }

    override fun onStart() {
        super.onStart()
        inForeground = true
    }

    override fun onResume() {
        super.onResume()
        inForeground = true
    }

    override fun onStop() {
        inForeground = false
        super.onStop()
    }

    override fun onNewIntent(intent: Intent) {
        super.onNewIntent(intent)
        setIntent(intent)
        handleTileConnect(intent)
        handleDeepLink(intent)
    }

    private fun handleDeepLink(i: Intent?) {
        if (i?.action != Intent.ACTION_VIEW) return
        val uri = i.data ?: return
        val scheme = uri.scheme?.lowercase() ?: return
        if (scheme != "clash" && scheme != "mimox") return
        val raw = i.dataString ?: return
        if (dartLinkReady && appChannel != null) {
            appChannel?.invokeMethod("deepLink", raw)
        } else {
            pendingDeepLink = raw
        }
    }

    /**
     * The tile could not start the VPN from the background (vendor
     * restrictions, or the VPN consent is missing): connect from here, with
     * the last config and options, asking for consent first if needed.
     */
    private fun handleTileConnect(i: Intent?) {
        if (i?.action != CoreProtocol.ACTION_TILE_CONNECT) return
        i.action = Intent.ACTION_MAIN
        if (CoreProtocol.isRestoreInProgress(this)) return
        if (!CoreProtocol.configFile(this).exists()) return
        if (lastState?.get("state") == CoreProtocol.State.RUNNING.name) return
        val start = Intent(this, CoreVpnService::class.java).setAction(CoreProtocol.ACTION_START_LAST)
        val consent = VpnService.prepare(this)
        if (consent == null) {
            runCatching { startForegroundService(start) }
        } else {
            pendingResult?.let { runCatching { it.success(false) } }
            pendingResult = null
            pendingStart = start
            @Suppress("DEPRECATION")
            startActivityForResult(consent, REQ_VPN)
        }
    }
    private var pendingResult: MethodChannel.Result? = null

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        val messenger = flutterEngine.dartExecutor.binaryMessenger
        MethodChannel(messenger, "mimox/core").setMethodCallHandler(::onMethodCall)
        appChannel = MethodChannel(messenger, "mimox/app").apply {
            setMethodCallHandler { call, result ->
                when (call.method) {
                    "takeInitialLink" -> {
                        dartLinkReady = true
                        val link = pendingDeepLink
                        pendingDeepLink = null
                        result.success(link)
                    }
                    else -> result.notImplemented()
                }
            }
        }
        EventChannel(messenger, "mimox/core/state").setStreamHandler(object : EventChannel.StreamHandler {
            override fun onListen(arguments: Any?, events: EventChannel.EventSink?) {
                stateSink = events
                // F4-01: ONLY emit lastState after real initial state has been observed
                // from the bound CoreVpnService; never emit a fabricated IDLE!
                if (stateInitialized && lastState != null) {
                    events?.success(lastState)
                }
            }

            override fun onCancel(arguments: Any?) {
                stateSink = null
            }
        })
        bindCore()
    }

    private fun bindCore() {
        val intent = Intent(this, CoreVpnService::class.java).setAction(CoreProtocol.ACTION_BIND_STATE)
        coreBound = bindService(intent, connection, Context.BIND_AUTO_CREATE)
    }

    private fun unbindCore() {
        runCatching {
            service?.send(Message.obtain(null, CoreProtocol.MSG_UNREGISTER).apply { replyTo = incoming })
        }
        service = null
        if (coreBound) {
            coreBound = false
            runCatching { unbindService(connection) }
        }
    }

    /**
     * Lightweight background mode: cleanly closes the Flutter UI process while
     * leaving CoreVpnService running in `:core`. Aborts safely if the user
     * returned to the foreground, VPN consent is pending, or VPN is not active.
     */
    private fun exitUiKeepCore(): Boolean {
        if (inForeground || pendingStart != null) return false
        if (lastState?.get("state") != CoreProtocol.State.RUNNING.name) return false
        unbindCore()
        runCatching { finishAndRemoveTask() }.onFailure { finish() }
        main.postDelayed({
            if (!inForeground) {
                android.os.Process.killProcess(android.os.Process.myPid())
            }
        }, 250)
        return true
    }

    override fun onDestroy() {
        appChannel = null
        dartLinkReady = false
        failPending("activity destroyed")
        val sw = stateWaiters.toList()
        stateWaiters.clear()
        for (w in sw) runCatching { w(null) }
        val bw = boundWaiters.toList()
        boundWaiters.clear()
        for (w in bw) runCatching { w(null) }
        pendingResult?.let { runCatching { it.success(false) } }
        pendingResult = null
        pendingStart = null
        unbindCore()
        io.shutdown()
        super.onDestroy()
    }

    private fun onMethodCall(call: MethodCall, result: MethodChannel.Result) {
        when (call.method) {
            "getInitialState" -> getInitialState(call, result)
            "start" -> start(call, result)
            "stop" -> stopCoreAndWait(result)
            "controller" -> result.success(
                mapOf(
                    "unixSocket" to CoreProtocol.controllerSocket(this).absolutePath,
                    "secret" to lastState?.get("secret"),
                )
            )
            // Both write the YAML to run/candidate.yaml and return the core's error, or null.
            "validate" -> coreRequest(CoreProtocol.MSG_VALIDATE, call, result)
            "reload" -> coreRequest(CoreProtocol.MSG_RELOAD, call, result)
            "updateDeploymentIdentity" -> updateDeploymentIdentity(call, result)
            "call" -> toolsCall(call, result)
            "abi" -> result.success(android.os.Build.SUPPORTED_ABIS.firstOrNull())
            "setBootConnect" -> {
                val f = CoreProtocol.bootFlag(this)
                if (call.argument<Boolean>("on") == true) f.writeText("1") else f.delete()
                result.success(null)
            }
            "bootConnect" -> result.success(CoreProtocol.bootFlag(this).exists())
            "requestTile" -> requestTileService(
                CoreTileService::class.java,
                R.string.tile_label,
                R.drawable.ic_tile,
                CoreProtocol.tileFlag(this),
                result,
            )
            "requestNodeTile" -> requestTileService(
                NodeTileService::class.java,
                R.string.node_tile_label,
                R.drawable.ic_tile_node,
                CoreProtocol.nodeTileFlag(this),
                result,
            )
            "cardMode" -> result.success(CoreProtocol.readCardMode(this))
            "setCardMode" -> {
                val mode = call.argument<String>("mode") ?: CoreProtocol.CARD_MODE_NATIVE
                CoreProtocol.writeCardMode(this, mode)
                runCatching {
                    startService(Intent(this, CoreVpnService::class.java).setAction(CoreProtocol.ACTION_REFRESH_NOTIFICATION))
                }
                result.success(null)
            }
            "mediaCard" -> result.success(CoreProtocol.readCardMode(this) == CoreProtocol.CARD_MODE_MEDIA)
            "setMediaCard" -> {
                val on = call.argument<Boolean>("on") == true
                CoreProtocol.writeCardMode(this, if (on) CoreProtocol.CARD_MODE_MEDIA else CoreProtocol.CARD_MODE_PLAIN)
                runCatching {
                    startService(Intent(this, CoreVpnService::class.java).setAction(CoreProtocol.ACTION_REFRESH_NOTIFICATION))
                }
                result.success(null)
            }
            "openNotificationSettings" -> result.success(openNotificationSettings())
            "exitUiKeepCore" -> result.success(exitUiKeepCore())
            "setRestoreBarrier" -> {
                val active = call.argument<Boolean>("active") == true
                try {
                    CoreProtocol.setRestoreBarrier(this, active)
                    result.success(true)
                } catch (e: Throwable) {
                    result.error("barrier_failed", e.message ?: e.toString(), null)
                }
            }
            "clearSnapshot" -> clearSnapshotAndWait(result)
            "peekCardPick" -> {
                val pick = CardNodes.peekPick(this)
                result.success(
                    pick?.let {
                        mapOf(
                            "profileId" to it.profileId,
                            "version" to it.version,
                            "group" to it.group,
                            "node" to it.node,
                            "nodeId" to it.nodeId,
                            "seq" to it.seq,
                        )
                    }
                )
            }
            "ackCardPick" -> {
                val seq = call.argument<Number>("seq")?.toLong()
                CardNodes.ackPick(this, seq)
                result.success(null)
            }
            "takeCardPick" -> {
                val pick = CardNodes.peekPick(this)
                if (pick != null) CardNodes.ackPick(this, pick.seq)
                result.success(pick?.let { mapOf("group" to it.group, "node" to it.node) })
            }
            "setCard" -> {
                val profileId = call.argument<Int>("profileId") ?: -1
                val version = call.argument<Int>("version") ?: 0
                val group = call.argument<String>("group")
                val nodes = call.argument<List<String>>("nodes") ?: emptyList()
                val nodeIds = call.argument<List<Int>>("nodeIds") ?: emptyList()
                runCatching {
                    if (group == null) {
                        CardNodes.file(this).delete()
                    } else {
                        CardNodes.save(this, profileId, version, group, nodes, nodeIds)
                    }
                }
                CoreVpnService.refreshTiles(this)
                result.success(null)
            }
            "tileInfo" -> result.success(
                mapOf(
                    "added" to CoreProtocol.tileFlag(this).exists(),
                    "nodeAdded" to CoreProtocol.nodeTileFlag(this).exists(),
                    "brand" to vendor(),
                    "sdk" to Build.VERSION.SDK_INT,
                )
            )
            "openAutostart" -> result.success(openAutostart())
            "vpnSettings" -> {
                startActivity(Intent(android.provider.Settings.ACTION_VPN_SETTINGS))
                result.success(null)
            }
            "appIcon" -> {
                val pkg = call.argument<String>("package")
                io.execute {
                    val png = pkg?.let { appIcon(it) }
                    main.post { result.success(png) }
                }
            }
            "installApk" -> result.success(installApk(call.argument<String>("path")))
            "listApps" -> io.execute {
                val apps = listApps()
                main.post { result.success(apps) }
            }
            else -> result.notImplemented()
        }
    }

    /**
     * In-app update: opens the system installer for a downloaded APK (in
     * cache/updates, shared through our FileProvider). Returns null when the
     * installer opened, "permission" when the user first has to allow this
     * app to install updates (the settings page is opened for that).
     */
    private fun installApk(path: String?): String? {
        if (path == null) return "no path"
        val updatesRoot = runCatching { java.io.File(cacheDir, "updates").canonicalFile }.getOrNull() ?: return "not an update file"
        val file = runCatching { java.io.File(path).canonicalFile }.getOrNull() ?: return "not an update file"
        if (!file.exists() || !file.isFile || file.parentFile != updatesRoot) return "not an update file"
        if (android.os.Build.VERSION.SDK_INT >= 26 && !packageManager.canRequestPackageInstalls()) {
            val opened = runCatching {
                startActivity(
                    Intent(android.provider.Settings.ACTION_MANAGE_UNKNOWN_APP_SOURCES)
                        .setData(android.net.Uri.parse("package:$packageName"))
                )
            }.isSuccess
            return if (opened) "permission" else "cannot open install permission settings"
        }
        return runCatching {
            val uri = androidx.core.content.FileProvider.getUriForFile(this, "$packageName.updates", file)
            startActivity(
                Intent(Intent.ACTION_VIEW)
                    .setDataAndType(uri, "application/vnd.android.package-archive")
                    .addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION or Intent.FLAG_ACTIVITY_NEW_TASK)
            )
            null
        }.getOrElse { it.message ?: "cannot launch package installer" }
    }

    /**
     * Android 13+: asks the system to add a MimoX tile to quick settings
     * (the system shows its own prompt). Answers "added", "already",
     * "declined", or "manual": older Android, an error, or a vendor system
     * that never answers (HyperOS / ColorOS / OriginOS often ignore it).
     */
    private fun requestTileService(
        serviceClass: Class<*>,
        labelRes: Int,
        iconRes: Int,
        flagFile: java.io.File,
        result: MethodChannel.Result,
    ) {
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.TIRAMISU) return result.success("manual")
        val sbm = getSystemService(android.app.StatusBarManager::class.java) ?: return result.success("manual")
        var done = false
        fun answer(v: String) = main.post {
            if (done) return@post
            done = true
            if (v == "added" || v == "already") runCatching { flagFile.writeText("1") }
            result.success(v)
        }
        runCatching {
            sbm.requestAddTileService(
                ComponentName(this, serviceClass),
                getString(labelRes),
                android.graphics.drawable.Icon.createWithResource(this, iconRes),
                io,
            ) { code ->
                answer(
                    when (code) {
                        android.app.StatusBarManager.TILE_ADD_REQUEST_RESULT_TILE_ADDED -> "added"
                        android.app.StatusBarManager.TILE_ADD_REQUEST_RESULT_TILE_ALREADY_ADDED -> "already"
                        android.app.StatusBarManager.TILE_ADD_REQUEST_RESULT_TILE_NOT_ADDED -> "declined"
                        else -> "manual"
                    }
                )
            }
        }.onFailure { answer("manual") }
        // No prompt and no answer: the system ignored the request. The user
        // can still be looking at a real prompt, so wait a while first.
        main.postDelayed({ answer("manual") }, 20_000)
    }

    /**
     * Opens the system notification settings for MimoX so users on
     * HyperOS / ColorOS / OriginOS / HarmonyOS can disable unimportant
     * notification folding. On HyperOS / MIUI, the "通知过滤 / 重要通知"
     * controls live on the app-level notification page rather than inside
     * the sub-channel page.
     */
    private fun openNotificationSettings(): Boolean {
        runCatching { CoreVpnService.ensureNotificationChannels(this) }
        val openChannel = {
            runCatching {
                startActivity(
                    Intent(android.provider.Settings.ACTION_CHANNEL_NOTIFICATION_SETTINGS)
                        .putExtra(android.provider.Settings.EXTRA_APP_PACKAGE, packageName)
                        .putExtra(android.provider.Settings.EXTRA_CHANNEL_ID, CoreProtocol.CHANNEL_CARD)
                        .addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
                )
            }.isSuccess
        }
        val openAppNotify = {
            runCatching {
                startActivity(
                    Intent(android.provider.Settings.ACTION_APP_NOTIFICATION_SETTINGS)
                        .putExtra(android.provider.Settings.EXTRA_APP_PACKAGE, packageName)
                        .addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
                )
            }.isSuccess
        }
        val primaryOk = if (vendor() == "xiaomi") {
            openAppNotify() || openChannel()
        } else {
            openChannel() || openAppNotify()
        }
        if (primaryOk) return true
        return runCatching {
            startActivity(
                Intent(android.provider.Settings.ACTION_APPLICATION_DETAILS_SETTINGS)
                    .setData(android.net.Uri.fromParts("package", packageName, null))
                    .addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
            )
        }.isSuccess
    }

    /** Vendor family, for the steps the app shows: xiaomi | oppo | vivo | huawei | samsung | other. */
    private fun vendor(): String {
        val b = (Build.MANUFACTURER + " " + Build.BRAND).lowercase()
        return when {
            listOf("xiaomi", "redmi", "poco").any { it in b } -> "xiaomi"
            listOf("oppo", "oneplus", "realme").any { it in b } -> "oppo"
            listOf("vivo", "iqoo").any { it in b } -> "vivo"
            listOf("huawei", "honor").any { it in b } -> "huawei"
            "samsung" in b -> "samsung"
            else -> "other"
        }
    }

    /**
     * The vendor's auto-start / background page, where MimoX must be allowed
     * for the tile to wake it; falls back to the app's own settings page.
     */
    private fun openAutostart(): Boolean {
        val pages = when (vendor()) {
            "xiaomi" -> listOf(
                "com.miui.securitycenter" to "com.miui.permcenter.autostart.AutoStartManagementActivity",
            )
            "oppo" -> listOf(
                "com.coloros.safecenter" to "com.coloros.safecenter.startupapp.StartupAppListActivity",
                "com.coloros.safecenter" to "com.coloros.safecenter.permission.startup.StartupAppListActivity",
                "com.oplus.safecenter" to "com.oplus.safecenter.startupapp.StartupAppListActivity",
            )
            "vivo" -> listOf(
                "com.vivo.permissionmanager" to "com.vivo.permissionmanager.activity.BgStartUpManagerActivity",
                "com.iqoo.secure" to "com.iqoo.secure.ui.phoneoptimize.BgStartUpManager",
            )
            "huawei" -> listOf(
                "com.huawei.systemmanager" to "com.huawei.systemmanager.startupmgr.ui.StartupNormalAppListActivity",
                "com.hihonor.systemmanager" to "com.hihonor.systemmanager.startupmgr.ui.StartupNormalAppListActivity",
            )
            else -> emptyList()
        }
        for ((pkg, cls) in pages) {
            val ok = runCatching {
                startActivity(Intent().setComponent(ComponentName(pkg, cls)).addFlags(Intent.FLAG_ACTIVITY_NEW_TASK))
            }.isSuccess
            if (ok) return true
        }
        return runCatching {
            startActivity(
                Intent(android.provider.Settings.ACTION_APPLICATION_DETAILS_SETTINGS)
                    .setData(android.net.Uri.fromParts("package", packageName, null))
                    .addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
            )
        }.isSuccess
    }

    /** An app's launcher icon as a small PNG, for the per-app list. */
    private fun appIcon(pkg: String): ByteArray? = runCatching {
        val d = packageManager.getApplicationIcon(pkg)
        val size = 96
        val bmp = android.graphics.Bitmap.createBitmap(size, size, android.graphics.Bitmap.Config.ARGB_8888)
        val c = android.graphics.Canvas(bmp)
        d.setBounds(0, 0, size, size)
        d.draw(c)
        val out = java.io.ByteArrayOutputStream()
        bmp.compress(android.graphics.Bitmap.CompressFormat.PNG, 100, out)
        bmp.recycle()
        out.toByteArray()
    }.getOrNull()

    private fun coreRequest(what: Int, call: MethodCall, result: MethodChannel.Result) {
        val svc = service
        val config = call.argument<String>("config")
        if (svc == null || config == null) {
            result.success(if (svc == null) "core service not bound yet" else "config is empty")
            return
        }
        val id = nextReqId++
        val reqFile = java.io.File(CoreProtocol.runDir(this), "req-$id.yaml")
        reqFile.writeText(config)
        pending[id] = result
        val msg = Message.obtain(null, what).apply {
            data = android.os.Bundle().apply {
                putInt(CoreProtocol.KEY_REQ_ID, id)
                putString(CoreProtocol.KEY_IN, reqFile.absolutePath)
            }
            replyTo = incoming
        }
        try {
            svc.send(msg)
        } catch (e: android.os.RemoteException) {
            reqFile.delete()
            pending.remove(id)?.success("core process is not reachable")
        }
    }

    /**
     * Tools request (JSON string) -> response (JSON string). Payloads go
     * through files because they can exceed the binder transaction limit.
     */
    private fun toolsCall(call: MethodCall, result: MethodChannel.Result) {
        val svc = service
        val request = call.argument<String>("request")
        if (svc == null || request == null) {
            result.error("core", if (svc == null) "core service not bound yet" else "request is empty", null)
            return
        }
        val id = nextReqId++
        val inFile = java.io.File(CoreProtocol.runDir(this), "call-$id.in.json")
        val outFile = java.io.File(CoreProtocol.runDir(this), "call-$id.out.json")
        inFile.writeText(request)
        pending[id] = object : MethodChannel.Result {
            override fun success(error: Any?) {
                val text = if (error == null) runCatching { outFile.readText() }.getOrNull() else null
                inFile.delete()
                outFile.delete()
                if (text != null) result.success(text) else result.error("core", (error as? String) ?: "no response", null)
            }
            override fun error(code: String, message: String?, details: Any?) = result.error(code, message, details)
            override fun notImplemented() = result.notImplemented()
        }
        val msg = Message.obtain(null, CoreProtocol.MSG_CALL).apply {
            data = android.os.Bundle().apply {
                putInt(CoreProtocol.KEY_REQ_ID, id)
                putString(CoreProtocol.KEY_IN, inFile.absolutePath)
                putString(CoreProtocol.KEY_OUT, outFile.absolutePath)
            }
            replyTo = incoming
        }
        try {
            svc.send(msg)
        } catch (e: android.os.RemoteException) {
            pending.remove(id)?.success("core process is not reachable")
        }
    }

    /**
     * F4-01: actively queries the `:core` service for an authoritative initial
     * state snapshot (waiting for bindService if not yet bound). Timeouts or
     * unreachable service return `UNKNOWN` (`initialized=false`), NEVER `IDLE`.
     */
    private fun getInitialState(call: MethodCall, result: MethodChannel.Result) {
        val timeoutMs = (call.argument<Number>("timeoutMs")?.toLong() ?: 5_000L).coerceIn(200L, 30_000L)
        val svc = service
        if (svc != null) {
            queryServiceState(svc, timeoutMs, result)
            return
        }
        if (!coreBound) {
            bindCore()
        }
        var settled = false
        lateinit var waiter: (Map<String, Any?>?) -> Unit
        val timeout = Runnable {
            if (settled) return@Runnable
            settled = true
            stateWaiters.remove(waiter)
            result.success(
                mapOf(
                    "state" to "UNKNOWN",
                    "initialized" to false,
                    "error" to "core service bind/state query timed out",
                )
            )
        }
        waiter = { state ->
            if (!settled) {
                settled = true
                main.removeCallbacks(timeout)
                result.success(
                    state ?: mapOf(
                        "state" to "UNKNOWN",
                        "initialized" to false,
                        "error" to "core state unavailable",
                    )
                )
            }
        }
        stateWaiters.add(waiter)
        main.postDelayed(timeout, timeoutMs)
    }

    private fun queryServiceState(svc: Messenger, timeoutMs: Long, result: MethodChannel.Result) {
        val id = nextReqId++
        var settled = false
        val timeout = Runnable {
            if (settled) return@Runnable
            settled = true
            pending.remove(id)
            result.success(
                mapOf(
                    "state" to "UNKNOWN",
                    "initialized" to false,
                    "error" to "core state query timed out",
                )
            )
        }
        pending[id] = object : MethodChannel.Result {
            override fun success(value: Any?) {
                if (settled) return
                settled = true
                main.removeCallbacks(timeout)
                result.success(value)
            }
            override fun error(code: String, message: String?, details: Any?) {
                if (settled) return
                settled = true
                main.removeCallbacks(timeout)
                result.error(code, message, details)
            }
            override fun notImplemented() {
                if (settled) return
                settled = true
                main.removeCallbacks(timeout)
                result.notImplemented()
            }
        }
        val msg = Message.obtain(null, CoreProtocol.MSG_GET_STATE).apply {
            data = Bundle().apply { putInt(CoreProtocol.KEY_REQ_ID, id) }
            replyTo = incoming
        }
        try {
            svc.send(msg)
            main.postDelayed(timeout, timeoutMs)
        } catch (e: android.os.RemoteException) {
            settled = true
            pending.remove(id)
            result.success(
                mapOf(
                    "state" to "UNKNOWN",
                    "initialized" to false,
                    "error" to "core process is not reachable: ${e.message}",
                )
            )
        }
    }

    /**
     * F4-07: forwards updated deploymentId and configHash to the running `:core`
     * service after reload/rollback so MSG_GET_STATE always reflects full identity.
     */
    private fun updateDeploymentIdentity(call: MethodCall, result: MethodChannel.Result) {
        val svc = service ?: return result.success("core service not bound")
        val id = nextReqId++
        pending[id] = result
        val msg = Message.obtain(null, CoreProtocol.MSG_UPDATE_IDENTITY).apply {
            data = Bundle().apply {
                putInt(CoreProtocol.KEY_REQ_ID, id)
                putString(CoreProtocol.KEY_DEPLOYMENT_ID, call.argument<String>("deploymentId"))
                putString(CoreProtocol.KEY_CONFIG_HASH, call.argument<String>("configHash"))
            }
            replyTo = incoming
        }
        try {
            svc.send(msg)
        } catch (e: android.os.RemoteException) {
            pending.remove(id)
            result.success("core process is not reachable: ${e.message}")
        }
    }

    /**
     * AUD-03 / F4-06: waits for real `:core` stop acknowledgement (NativeCore.nativeStop
     * + VpnService cleanup) before returning success to Flutter.
     * NEVER treats an unbound service (`svc == null`) as confirmed IDLE!
     */
    private fun stopCoreAndWait(result: MethodChannel.Result) {
        val svc = service
        if (svc != null) {
            sendStopToBoundService(svc, result)
            return
        }
        if (!coreBound) {
            bindCore()
        }
        var settled = false
        lateinit var waiter: (Messenger?) -> Unit
        val bindTimeout = Runnable {
            if (settled) return@Runnable
            settled = true
            boundWaiters.remove(waiter)
            // Best-effort stop intent, but fail closed: stop is NOT confirmed!
            runCatching { startService(Intent(this, CoreVpnService::class.java).setAction(CoreProtocol.ACTION_STOP)) }
            result.error("stop_unconfirmed", "core service not bound; stop cannot be confirmed", null)
        }
        waiter = { boundSvc ->
            if (!settled) {
                settled = true
                main.removeCallbacks(bindTimeout)
                if (boundSvc != null) {
                    sendStopToBoundService(boundSvc, result)
                } else {
                    result.error("stop_unconfirmed", "core service unavailable; stop cannot be confirmed", null)
                }
            }
        }
        boundWaiters.add(waiter)
        main.postDelayed(bindTimeout, 5_000)
    }

    private fun sendStopToBoundService(svc: Messenger, result: MethodChannel.Result) {
        val id = nextReqId++
        var settled = false
        val timeout = Runnable {
            if (settled) return@Runnable
            settled = true
            pending.remove(id)
            result.error("stop_timeout", "core stop acknowledgement timed out", null)
        }
        pending[id] = object : MethodChannel.Result {
            override fun success(error: Any?) {
                if (settled) return
                settled = true
                main.removeCallbacks(timeout)
                val err = error as? String
                if (err == null) result.success(null) else result.error("stop_failed", err, null)
            }
            override fun error(code: String, message: String?, details: Any?) {
                if (settled) return
                settled = true
                main.removeCallbacks(timeout)
                result.error(code, message, details)
            }
            override fun notImplemented() {
                if (settled) return
                settled = true
                main.removeCallbacks(timeout)
                result.notImplemented()
            }
        }
        val msg = Message.obtain(null, CoreProtocol.MSG_STOP).apply {
            data = Bundle().apply { putInt(CoreProtocol.KEY_REQ_ID, id) }
            replyTo = incoming
        }
        try {
            svc.send(msg)
            main.postDelayed(timeout, 10_000)
        } catch (e: android.os.RemoteException) {
            settled = true
            pending.remove(id)
            result.error("stop_failed", "core process is not reachable: ${e.message}", null)
        }
    }

    /**
     * AUD-03: deletes and verifies all startup snapshot files locally AND in `:core`.
     */
    private fun clearSnapshotAndWait(result: MethodChannel.Result) {
        try {
            CoreProtocol.clearSnapshotVerified(this)
        } catch (e: Throwable) {
            result.error("snapshot_clear_failed", e.message ?: e.toString(), null)
            return
        }
        val svc = service
        if (svc == null) {
            result.success(true)
            return
        }
        val id = nextReqId++
        var settled = false
        val timeout = Runnable {
            if (settled) return@Runnable
            settled = true
            pending.remove(id)
            result.error("snapshot_clear_timeout", "core snapshot clear acknowledgement timed out", null)
        }
        pending[id] = object : MethodChannel.Result {
            override fun success(error: Any?) {
                if (settled) return
                settled = true
                main.removeCallbacks(timeout)
                val err = error as? String
                if (err == null) result.success(true) else result.error("snapshot_clear_failed", err, null)
            }
            override fun error(code: String, message: String?, details: Any?) {
                if (settled) return
                settled = true
                main.removeCallbacks(timeout)
                result.error(code, message, details)
            }
            override fun notImplemented() {
                if (settled) return
                settled = true
                main.removeCallbacks(timeout)
                result.notImplemented()
            }
        }
        val msg = Message.obtain(null, CoreProtocol.MSG_CLEAR_SNAPSHOT).apply {
            data = Bundle().apply { putInt(CoreProtocol.KEY_REQ_ID, id) }
            replyTo = incoming
        }
        try {
            svc.send(msg)
            main.postDelayed(timeout, 5_000)
        } catch (e: android.os.RemoteException) {
            settled = true
            pending.remove(id)
            result.error("snapshot_clear_failed", "core process is not reachable: ${e.message}", null)
        }
    }

    /** args: config (YAML string), appMode (ALL|DENY|ALLOW), apps (List<String>) */
    private fun start(call: MethodCall, result: MethodChannel.Result) {
        if (CoreProtocol.isRestoreInProgress(this)) {
            result.error("restore_barrier", "backup restore is in progress", null)
            return
        }
        val config = call.argument<String>("config")
        if (config.isNullOrBlank()) {
            result.error("bad_args", "config is empty", null)
            return
        }
        // The UI process writes the config; the :core process reads it.
        CoreProtocol.configFile(this).writeText(config)

        val intent = Intent(this, CoreVpnService::class.java)
            .setAction(CoreProtocol.ACTION_START)
            .putExtra(CoreProtocol.EXTRA_APP_MODE, call.argument<String>("appMode") ?: "ALL")
            .putStringArrayListExtra(CoreProtocol.EXTRA_APPS, ArrayList(call.argument<List<String>>("apps") ?: emptyList()))
            .putExtra(CoreProtocol.EXTRA_MTU, call.argument<Int>("mtu") ?: 1500)
            .putExtra(CoreProtocol.EXTRA_IPV6, call.argument<Boolean>("ipv6") ?: true)
            .putExtra(CoreProtocol.EXTRA_ALLOW_BYPASS, call.argument<Boolean>("allowBypass") ?: false)
            .putExtra(CoreProtocol.EXTRA_BYPASS_LAN, call.argument<Boolean>("bypassLan") ?: false)
            .putExtra(CoreProtocol.EXTRA_HTTP_PORT, call.argument<Int>("httpPort") ?: 0)
            .putExtra(CoreProtocol.EXTRA_DEPLOYMENT_ID, call.argument<String>("deploymentId"))
            .putExtra(CoreProtocol.EXTRA_CONFIG_HASH, call.argument<String>("configHash"))

        requestNotificationPermission()
        val consent = VpnService.prepare(this)
        if (consent == null) {
            val ok = runCatching { startForegroundService(intent) }.isSuccess
            result.success(ok)
        } else {
            pendingResult?.let { runCatching { it.success(false) } }
            pendingStart = intent
            pendingResult = result
            @Suppress("DEPRECATION")
            startActivityForResult(consent, REQ_VPN)
        }
    }

    @Deprecated("Deprecated in Java")
    override fun onActivityResult(requestCode: Int, resultCode: Int, data: Intent?) {
        @Suppress("DEPRECATION")
        super.onActivityResult(requestCode, resultCode, data)
        if (requestCode != REQ_VPN) return
        val intent = pendingStart
        val result = pendingResult
        pendingStart = null
        pendingResult = null
        if (resultCode == RESULT_OK && intent != null) {
            if (CoreProtocol.isRestoreInProgress(this)) {
                result?.error("restore_barrier", "backup restore is in progress", null)
                return
            }
            val ok = runCatching { startForegroundService(intent) }.isSuccess
            result?.success(ok)
        } else {
            result?.success(false) // user declined
        }
    }

    private fun requestNotificationPermission() {
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU &&
            checkSelfPermission(Manifest.permission.POST_NOTIFICATIONS) != PackageManager.PERMISSION_GRANTED
        ) {
            requestPermissions(arrayOf(Manifest.permission.POST_NOTIFICATIONS), REQ_NOTIFY)
        }
    }

    private fun listApps(): List<Map<String, Any>> {
        val pm = packageManager
        return pm.getInstalledApplications(0)
            .filter { it.packageName != packageName }
            .map {
                mapOf(
                    "package" to it.packageName,
                    "label" to pm.getApplicationLabel(it).toString(),
                    "system" to ((it.flags and ApplicationInfo.FLAG_SYSTEM) != 0),
                )
            }
            .sortedBy { (it["label"] as String).lowercase() }
    }

    companion object {
        private const val REQ_VPN = 1001
        private const val REQ_NOTIFY = 1002
    }
}

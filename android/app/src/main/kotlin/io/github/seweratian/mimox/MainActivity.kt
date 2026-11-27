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
import io.github.seweratian.mimox.core.CoreProtocol
import io.github.seweratian.mimox.core.CoreVpnService
import java.util.concurrent.Executors

/**
 * Flutter <-> core bridge for the UI process (SPEC §6.1).
 *
 * MethodChannel "mimox/core": start / stop / controller / listApps
 * EventChannel  "mimox/core/state": {state, error, secret}
 */
class MainActivity : FlutterActivity() {

    private var stateSink: EventChannel.EventSink? = null
    private var lastState: Map<String, Any?> = mapOf("state" to CoreProtocol.State.IDLE.name)

    private val main = Handler(Looper.getMainLooper())
    private val io = Executors.newSingleThreadExecutor()

    private var nextReqId = 1
    private val pending = mutableMapOf<Int, MethodChannel.Result>()

    private val incoming = Messenger(Handler(Looper.getMainLooper()) { msg ->
        if (msg.what >= CoreProtocol.REPLY_OFFSET) {
            val id = msg.data.getInt(CoreProtocol.KEY_REQ_ID)
            pending.remove(id)?.success(msg.data.getString(CoreProtocol.KEY_ERROR))
            return@Handler true
        }
        if (msg.what == CoreProtocol.MSG_STATE) {
            val d = msg.data
            lastState = mapOf(
                "state" to d.getString(CoreProtocol.KEY_STATE),
                "error" to d.getString(CoreProtocol.KEY_ERROR),
                "secret" to d.getString(CoreProtocol.KEY_SECRET),
            )
            stateSink?.success(lastState)
        }
        true
    })
    private var service: Messenger? = null
    private val connection = object : ServiceConnection {
        override fun onServiceConnected(name: ComponentName?, binder: IBinder?) {
            service = Messenger(binder)
            service?.send(Message.obtain(null, CoreProtocol.MSG_REGISTER).apply { replyTo = incoming })
        }

        override fun onServiceDisconnected(name: ComponentName?) {
            // The :core process died; report idle and rebind when it comes back.
            service = null
            lastState = mapOf("state" to CoreProtocol.State.IDLE.name, "error" to "core process exited")
            stateSink?.success(lastState)
        }
    }

    private var pendingStart: Intent? = null
    private var pendingResult: MethodChannel.Result? = null

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        val messenger = flutterEngine.dartExecutor.binaryMessenger
        MethodChannel(messenger, "mimox/core").setMethodCallHandler(::onMethodCall)
        EventChannel(messenger, "mimox/core/state").setStreamHandler(object : EventChannel.StreamHandler {
            override fun onListen(arguments: Any?, events: EventChannel.EventSink?) {
                stateSink = events
                events?.success(lastState)
            }

            override fun onCancel(arguments: Any?) {
                stateSink = null
            }
        })
        bindCore()
    }

    private fun bindCore() {
        val intent = Intent(this, CoreVpnService::class.java).setAction(CoreProtocol.ACTION_BIND_STATE)
        bindService(intent, connection, Context.BIND_AUTO_CREATE)
    }

    override fun onDestroy() {
        service?.send(Message.obtain(null, CoreProtocol.MSG_UNREGISTER).apply { replyTo = incoming })
        runCatching { unbindService(connection) }
        io.shutdown()
        super.onDestroy()
    }

    private fun onMethodCall(call: MethodCall, result: MethodChannel.Result) {
        when (call.method) {
            "start" -> start(call, result)
            "stop" -> {
                startService(Intent(this, CoreVpnService::class.java).setAction(CoreProtocol.ACTION_STOP))
                result.success(null)
            }
            "controller" -> result.success(
                mapOf(
                    "unixSocket" to CoreProtocol.controllerSocket(this).absolutePath,
                    "secret" to lastState["secret"],
                )
            )
            // Both write the YAML to run/candidate.yaml and return the core's error, or null.
            "validate" -> coreRequest(CoreProtocol.MSG_VALIDATE, call, result)
            "reload" -> coreRequest(CoreProtocol.MSG_RELOAD, call, result)
            "call" -> toolsCall(call, result)
            "abi" -> result.success(android.os.Build.SUPPORTED_ABIS.firstOrNull())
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
        val file = java.io.File(path)
        if (!file.exists() || file.parentFile?.name != "updates") return "not an update file"
        if (android.os.Build.VERSION.SDK_INT >= 26 && !packageManager.canRequestPackageInstalls()) {
            startActivity(
                Intent(android.provider.Settings.ACTION_MANAGE_UNKNOWN_APP_SOURCES)
                    .setData(android.net.Uri.parse("package:$packageName"))
            )
            return "permission"
        }
        val uri = androidx.core.content.FileProvider.getUriForFile(this, "$packageName.updates", file)
        startActivity(
            Intent(Intent.ACTION_VIEW)
                .setDataAndType(uri, "application/vnd.android.package-archive")
                .addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION or Intent.FLAG_ACTIVITY_NEW_TASK)
        )
        return null
    }

    private fun coreRequest(what: Int, call: MethodCall, result: MethodChannel.Result) {
        val svc = service
        val config = call.argument<String>("config")
        if (svc == null || config == null) {
            result.success(if (svc == null) "core service not bound yet" else "config is empty")
            return
        }
        CoreProtocol.candidateFile(this).writeText(config)
        val id = nextReqId++
        pending[id] = result
        val msg = Message.obtain(null, what).apply {
            data = android.os.Bundle().apply { putInt(CoreProtocol.KEY_REQ_ID, id) }
            replyTo = incoming
        }
        try {
            svc.send(msg)
        } catch (e: android.os.RemoteException) {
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

    /** args: config (YAML string), appMode (ALL|DENY|ALLOW), apps (List<String>) */
    private fun start(call: MethodCall, result: MethodChannel.Result) {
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
            .putExtra(CoreProtocol.EXTRA_MTU, call.argument<Int>("mtu") ?: 9000)

        requestNotificationPermission()
        val consent = VpnService.prepare(this)
        if (consent == null) {
            startForegroundService(intent)
            result.success(true)
        } else {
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
            startForegroundService(intent)
            result?.success(true)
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

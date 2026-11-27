package io.github.seweratian.mimox.core

import android.content.Context
import java.io.File

/** Shared constants between the UI process and the `:core` process. */
object CoreProtocol {
    // Intent actions (UI -> service)
    const val ACTION_START = "io.github.seweratian.mimox.core.START"
    const val ACTION_STOP = "io.github.seweratian.mimox.core.STOP"
    // Bind action for the state Messenger (distinct from VpnService.SERVICE_INTERFACE)
    const val ACTION_BIND_STATE = "io.github.seweratian.mimox.core.BIND_STATE"

    const val EXTRA_APP_MODE = "app_mode"   // AppMode.name
    const val EXTRA_APPS = "apps"           // ArrayList<String> package names
    const val EXTRA_MTU = "mtu"             // Int, TUN MTU (F-SET-3)

    // Messenger messages
    const val MSG_REGISTER = 1     // client -> service, replyTo = client messenger
    const val MSG_UNREGISTER = 2
    const val MSG_STATE = 10       // service -> client, data = state bundle
    // Request/reply (SPEC §3.9 ⑧ ⑨): data = {req_id}; reply what+100 with {req_id, error?}
    const val MSG_VALIDATE = 20    // validate run/candidate.yaml with mihomo (= mihomo -t)
    const val MSG_RELOAD = 21      // hot-reload run/candidate.yaml; on success it becomes config.yaml
    // Tools call (script override, backup seal/open): data = {req_id, in, out}; files in run/
    const val MSG_CALL = 22
    const val KEY_IN = "in"
    const val KEY_OUT = "out"
    const val REPLY_OFFSET = 100
    const val KEY_REQ_ID = "req_id"

    // State bundle keys
    const val KEY_STATE = "state"           // State.name
    const val KEY_ERROR = "error"
    const val KEY_SECRET = "secret"
    const val KEY_VERSION = "version"

    enum class State { IDLE, STARTING, RUNNING, STOPPING, ERROR }

    /** Per-app routing (SPEC §6.1). Allowed/disallowed must never be mixed. */
    enum class AppMode { ALL, DENY, ALLOW }

    // Files: the app-private files dir is only readable by our uid, which is what
    // protects the unix controller socket (mihomo ignores the secret there).
    fun runDir(ctx: Context) = File(ctx.filesDir, "run").apply { mkdirs() }
    fun homeDir(ctx: Context) = File(ctx.filesDir, "mihomo").apply { mkdirs() }
    fun configFile(ctx: Context) = File(runDir(ctx), "config.yaml")
    fun candidateFile(ctx: Context) = File(runDir(ctx), "candidate.yaml")
    fun controllerSocket(ctx: Context) = File(runDir(ctx), "ctl.sock")
}

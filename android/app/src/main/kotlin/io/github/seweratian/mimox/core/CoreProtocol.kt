package io.github.seweratian.mimox.core

import android.content.Context
import java.io.File

/** Shared constants between the UI process and the `:core` process. */
object CoreProtocol {
    // Intent actions (UI -> service)
    const val ACTION_START = "io.github.seweratian.mimox.core.START"
    const val ACTION_STOP = "io.github.seweratian.mimox.core.STOP"
    // Quick settings tile / boot: start again with the last config and options.
    const val ACTION_START_LAST = "io.github.seweratian.mimox.core.START_LAST"
    // Notification ◀ ▶: the card's group to the previous / next node.
    const val ACTION_NODE_PREV = "io.github.seweratian.mimox.core.NODE_PREV"
    const val ACTION_NODE_NEXT = "io.github.seweratian.mimox.core.NODE_NEXT"
    // Notification "隐藏": take the connect / disconnect card away.
    const val ACTION_HIDE_CARD = "io.github.seweratian.mimox.core.HIDE_CARD"
    // UI / NodeTile -> service: rebuild notification and refresh tiles immediately.
    const val ACTION_REFRESH_NOTIFICATION = "io.github.seweratian.mimox.core.REFRESH_NOTIFICATION"
    // Backup restore: invalidate cached config/options so tile/boot never start a pre-restore snapshot.
    const val ACTION_CLEAR_SNAPSHOT = "io.github.seweratian.mimox.core.CLEAR_SNAPSHOT"
    // Tile -> MainActivity: connect from the foreground (the background start was refused).
    const val ACTION_TILE_CONNECT = "io.github.seweratian.mimox.TILE_CONNECT"
    // Bind action for the state Messenger (distinct from VpnService.SERVICE_INTERFACE)
    const val ACTION_BIND_STATE = "io.github.seweratian.mimox.core.BIND_STATE"

    const val EXTRA_APP_MODE = "app_mode"   // AppMode.name
    const val EXTRA_APPS = "apps"           // ArrayList<String> package names
    const val EXTRA_MTU = "mtu"             // Int, TUN MTU (F-SET-3)
    const val EXTRA_IPV6 = "ipv6"           // Boolean: assign IPv6 address & routes on TUN
    const val EXTRA_ALLOW_BYPASS = "allow_bypass" // Boolean: apps may bind around the VPN
    const val EXTRA_BYPASS_LAN = "bypass_lan"     // Boolean: private ranges stay outside the TUN
    const val EXTRA_HTTP_PORT = "http_port"       // Int: append an HTTP proxy to the VPN (0 = off)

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
    const val KEY_INSTANCE_ID = "instance_id"
    const val KEY_GENERATION = "generation"
    const val KEY_REVOKED = "revoked"
    const val KEY_EVENT = "event"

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

    /** Present when the user wants the VPN started at boot (written by the UI). */
    fun bootFlag(ctx: Context) = File(runDir(ctx), "boot-connect")

    /**
     * Cross-process restore barrier (M4/M5, R6, DATA-07): while present,
     * BootReceiver, CoreTileService, and notification card Connect must NOT
     * launch any cached pre-restore snapshot.
     */
    fun restoreBarrierFile(ctx: Context) = File(runDir(ctx), "restore-barrier")

    fun isRestoreInProgress(ctx: Context): Boolean = restoreBarrierFile(ctx).exists()

    fun setRestoreBarrier(ctx: Context, active: Boolean) {
        val f = restoreBarrierFile(ctx)
        if (active) {
            runCatching { f.writeText(System.currentTimeMillis().toString()) }
        } else {
            runCatching { f.delete() }
        }
    }

    /** Notification channel IDs (shared with MainActivity for channel settings deep-link). */
    const val CHANNEL_CARD = "card"
    const val CHANNEL_PLAIN = "status"

    /** Notification card modes: native control card | media player card | plain speed-only. */
    const val CARD_MODE_NATIVE = "native"
    const val CARD_MODE_MEDIA = "media"
    const val CARD_MODE_PLAIN = "plain"

    /** Present once the quick settings tile was added (written by the tile). */
    fun tileFlag(ctx: Context) = File(runDir(ctx), "tile-added")

    /** Present once the node-switcher quick settings tile was added. */
    fun nodeTileFlag(ctx: Context) = File(runDir(ctx), "node-tile-added")

    /** Present when the user turned the media card off (legacy flag, pre-1.0.1). */
    fun plainCardFlag(ctx: Context) = File(runDir(ctx), "plain-card")

    /** Stores the selected notification style: native | media | plain. */
    fun cardModeFile(ctx: Context) = File(runDir(ctx), "card-mode")

    fun readCardMode(ctx: Context): String {
        val f = cardModeFile(ctx)
        if (f.exists()) {
            val v = runCatching { f.readText().trim() }.getOrNull()
            if (v == CARD_MODE_NATIVE || v == CARD_MODE_MEDIA || v == CARD_MODE_PLAIN) return v
        }
        return if (plainCardFlag(ctx).exists()) CARD_MODE_PLAIN else CARD_MODE_NATIVE
    }

    fun writeCardMode(ctx: Context, mode: String) {
        val normalized = when (mode) {
            CARD_MODE_MEDIA -> CARD_MODE_MEDIA
            CARD_MODE_PLAIN -> CARD_MODE_PLAIN
            else -> CARD_MODE_NATIVE
        }
        runCatching { cardModeFile(ctx).writeText(normalized) }
        runCatching { plainCardFlag(ctx).delete() }
    }

    /** The last start's options, for the tile and boot (read and written in :core). */
    fun lastStart(ctx: Context) = ctx.getSharedPreferences("core_last_start", Context.MODE_PRIVATE)
}

package io.github.seweratian.mimox.core

import android.app.PendingIntent
import android.content.Intent
import android.graphics.drawable.Icon
import android.net.VpnService
import android.os.Build
import android.service.quicksettings.Tile
import android.service.quicksettings.TileService
import android.util.Log
import io.github.seweratian.mimox.MainActivity
import io.github.seweratian.mimox.R
import io.github.seweratian.mimox.core.CoreProtocol.State

/**
 * Quick settings tile: connect / disconnect without opening MimoX. Runs in
 * `:core` with the VPN service, so it reads the live state directly. A
 * start uses the last config and options (CoreVpnService ACTION_START_LAST).
 *
 * Vendor systems (HyperOS / MIUI, ColorOS, OriginOS, …) may refuse a
 * foreground service started from the background, or need the VPN consent
 * again: then the tile opens MimoX with [ACTION_TILE_CONNECT], and the app,
 * now in the foreground, asks for consent if needed and connects.
 */
class CoreTileService : TileService() {

    override fun onTileAdded() {
        runCatching { CoreProtocol.tileFlag(this).writeText("1") }
        update()
    }

    override fun onTileRemoved() {
        runCatching { CoreProtocol.tileFlag(this).delete() }
    }

    override fun onStartListening() {
        // Seen at least once in the panel: it is added, whatever the ROM
        // reported through onTileAdded.
        runCatching { CoreProtocol.tileFlag(this).writeText("1") }
        update()
    }

    override fun onClick() {
        when (CoreVpnService.current) {
            State.RUNNING, State.STARTING -> runCatching {
                startService(Intent(this, CoreVpnService::class.java).setAction(CoreProtocol.ACTION_STOP))
            }.onFailure { Log.w(TAG, "stop from tile: $it") }
            State.STOPPING -> Unit
            else -> if (isLocked) unlockAndRun { connect() } else connect()
        }
        update()
    }

    private fun connect() {
        if (CoreProtocol.isRestoreInProgress(this)) {
            openApp(connect = false)
            return
        }
        if (VpnService.prepare(this) != null || !CoreProtocol.configFile(this).exists()) {
            openApp(connect = CoreProtocol.configFile(this).exists())
            return
        }
        runCatching {
            startForegroundService(Intent(this, CoreVpnService::class.java).setAction(CoreProtocol.ACTION_START_LAST))
        }.onFailure {
            // ForegroundServiceStartNotAllowedException and vendor variants.
            Log.w(TAG, "start from tile refused, opening MimoX: $it")
            openApp(connect = true)
        }
    }

    private fun openApp(connect: Boolean) {
        val i = Intent(this, MainActivity::class.java).addFlags(Intent.FLAG_ACTIVITY_NEW_TASK or Intent.FLAG_ACTIVITY_SINGLE_TOP)
        if (connect) i.action = CoreProtocol.ACTION_TILE_CONNECT
        runCatching {
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.UPSIDE_DOWN_CAKE) {
                startActivityAndCollapse(
                    PendingIntent.getActivity(this, 1, i, PendingIntent.FLAG_IMMUTABLE or PendingIntent.FLAG_UPDATE_CURRENT),
                )
            } else {
                @Suppress("DEPRECATION")
                startActivityAndCollapse(i)
            }
        }.onFailure { Log.w(TAG, "open app from tile: $it") }
    }

    private fun update() {
        val t = qsTile ?: return
        val s = CoreVpnService.current
        t.state = when (s) {
            State.RUNNING, State.STARTING -> Tile.STATE_ACTIVE
            else -> Tile.STATE_INACTIVE
        }
        t.label = getString(R.string.tile_label)
        // Set every time: some vendor panels show a blank tile otherwise.
        t.icon = Icon.createWithResource(this, R.drawable.ic_tile)
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q) {
            t.subtitle = when (s) {
                State.RUNNING -> CoreVpnService.activeNode ?: getString(R.string.tile_on)
                State.STARTING -> getString(R.string.core_connecting)
                else -> getString(R.string.tile_off)
            }
        }
        runCatching { t.updateTile() }
    }

    private companion object {
        const val TAG = "MimoXTile"
    }
}

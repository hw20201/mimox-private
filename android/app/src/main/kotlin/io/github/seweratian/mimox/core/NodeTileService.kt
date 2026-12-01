package io.github.seweratian.mimox.core

import android.app.AlertDialog
import android.app.PendingIntent
import android.content.Intent
import android.graphics.drawable.Icon
import android.net.VpnService
import android.os.Build
import android.os.Handler
import android.os.Looper
import android.service.quicksettings.Tile
import android.service.quicksettings.TileService
import android.util.Log
import android.widget.Toast
import io.github.seweratian.mimox.MainActivity
import io.github.seweratian.mimox.R
import io.github.seweratian.mimox.core.CoreProtocol.State
import java.util.concurrent.Executors

/**
 * Second Quick Settings tile ("切换节点"): shows the current node in its
 * subtitle and opens a lightweight native Android AlertDialog right over
 * the Control Center (via [TileService.showDialog]) so the user can switch
 * nodes in one tap without leaving the current app.
 */
class NodeTileService : TileService() {

    private val main = Handler(Looper.getMainLooper())
    private val worker = Executors.newSingleThreadExecutor()

    override fun onTileAdded() {
        runCatching { CoreProtocol.nodeTileFlag(this).writeText("1") }
        update()
    }

    override fun onTileRemoved() {
        runCatching { CoreProtocol.nodeTileFlag(this).delete() }
    }

    override fun onStartListening() {
        runCatching { CoreProtocol.nodeTileFlag(this).writeText("1") }
        update()
    }

    override fun onDestroy() {
        worker.shutdown()
        super.onDestroy()
    }

    override fun onClick() {
        if (isLocked) unlockAndRun { openPicker() } else openPicker()
    }

    private fun openPicker() {
        if (CoreProtocol.isRestoreInProgress(this)) {
            openApp(connect = false)
            return
        }
        if (CoreVpnService.current != State.RUNNING) {
            val dlg = AlertDialog.Builder(this, android.R.style.Theme_DeviceDefault_Dialog_Alert)
                .setTitle(R.string.node_tile_label)
                .setMessage(R.string.node_tile_not_connected)
                .setPositiveButton(R.string.core_connect) { _, _ -> connect() }
                .setNegativeButton(android.R.string.cancel, null)
                .create()
            runCatching { showDialog(dlg) }.onFailure {
                Log.w(TAG, "showDialog (idle) failed: $it")
                openApp(connect = CoreProtocol.configFile(this).exists())
            }
            return
        }

        val card = CardNodes.load(this)
        if (card == null || card.nodes.isEmpty()) {
            val dlg = AlertDialog.Builder(this, android.R.style.Theme_DeviceDefault_Dialog_Alert)
                .setTitle(R.string.node_tile_label)
                .setMessage(R.string.node_tile_empty)
                .setPositiveButton(R.string.node_tile_open_app) { _, _ -> openApp(connect = false) }
                .setNegativeButton(android.R.string.cancel, null)
                .create()
            runCatching { showDialog(dlg) }.onFailure {
                Log.w(TAG, "showDialog (empty) failed: $it")
                openApp(connect = false)
            }
            return
        }

        val known = CoreVpnService.activeNode
        if (known != null && known in card.nodes) {
            showNodeDialog(card, known)
            return
        }

        // First tap right after start before activeNode is populated: query mihomo quickly.
        worker.execute {
            val secret = CoreVpnService.activeSecret
            val live = if (secret.isNotEmpty()) CardNodes.now(this, secret, card.group) else null
            if (live != null) CoreVpnService.activeNode = live
            main.post {
                if (CoreVpnService.current == State.RUNNING) {
                    showNodeDialog(card, live ?: CoreVpnService.activeNode)
                }
            }
        }
    }

    private fun showNodeDialog(card: CardNodes.Card, current: String?) {
        val checked = card.nodes.indexOf(current)
        val dlg = AlertDialog.Builder(this, android.R.style.Theme_DeviceDefault_Dialog_Alert)
            .setTitle(card.group)
            .setSingleChoiceItems(card.nodes.toTypedArray(), checked) { dialog, which ->
                val target = card.nodes.getOrNull(which) ?: return@setSingleChoiceItems
                dialog.dismiss()
                if (target == current) return@setSingleChoiceItems
                selectNode(target)
            }
            .setNeutralButton(R.string.node_tile_open_app) { _, _ -> openApp(connect = false) }
            .setNegativeButton(android.R.string.cancel, null)
            .create()
        runCatching { showDialog(dlg) }.onFailure {
            Log.w(TAG, "showDialog (nodes) failed: $it")
            openApp(connect = false)
        }
    }

    private fun selectNode(target: String) {
        if (CoreProtocol.isRestoreInProgress(this)) return
        worker.execute {
            val secret = CoreVpnService.activeSecret
            val picked = if (secret.isNotEmpty()) CardNodes.select(this, secret, target) else null
            main.post {
                if (picked != null) {
                    CoreVpnService.activeNode = picked
                    runCatching {
                        startService(Intent(this, CoreVpnService::class.java).setAction(CoreProtocol.ACTION_REFRESH_NOTIFICATION))
                    }
                    CoreVpnService.refreshTiles(this)
                    update()
                    runCatching {
                        Toast.makeText(this, getString(R.string.node_tile_switched, picked), Toast.LENGTH_SHORT).show()
                    }
                } else {
                    runCatching {
                        Toast.makeText(this, getString(R.string.node_tile_switch_failed), Toast.LENGTH_SHORT).show()
                    }
                }
            }
        }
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
            Log.w(TAG, "start from node tile refused, opening MimoX: $it")
            openApp(connect = true)
        }
    }

    private fun openApp(connect: Boolean) {
        val i = Intent(this, MainActivity::class.java).addFlags(Intent.FLAG_ACTIVITY_NEW_TASK or Intent.FLAG_ACTIVITY_SINGLE_TOP)
        if (connect) i.action = CoreProtocol.ACTION_TILE_CONNECT
        runCatching {
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.UPSIDE_DOWN_CAKE) {
                startActivityAndCollapse(
                    PendingIntent.getActivity(this, 11, i, PendingIntent.FLAG_IMMUTABLE or PendingIntent.FLAG_UPDATE_CURRENT),
                )
            } else {
                @Suppress("DEPRECATION")
                startActivityAndCollapse(i)
            }
        }.onFailure { Log.w(TAG, "open app from node tile: $it") }
    }

    private fun update() {
        val t = qsTile ?: return
        val s = CoreVpnService.current
        val card = CardNodes.load(this)
        val hasNodes = card != null && card.nodes.isNotEmpty()
        t.state = if (s == State.RUNNING && hasNodes) Tile.STATE_ACTIVE else Tile.STATE_INACTIVE
        t.label = getString(R.string.node_tile_label)
        t.icon = Icon.createWithResource(this, R.drawable.ic_tile_node)
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q) {
            t.subtitle = when (s) {
                State.RUNNING -> CoreVpnService.activeNode ?: card?.group ?: getString(R.string.tile_on)
                State.STARTING -> getString(R.string.core_connecting)
                else -> getString(R.string.tile_off)
            }
        }
        runCatching { t.updateTile() }
    }

    private companion object {
        const val TAG = "MimoXNodeTile"
    }
}

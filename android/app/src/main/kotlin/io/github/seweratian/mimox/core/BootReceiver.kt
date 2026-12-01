package io.github.seweratian.mimox.core

import android.content.BroadcastReceiver
import android.content.Context
import android.content.Intent
import android.net.VpnService

/**
 * 开机自动连接: after boot, starts the VPN with the last config and options
 * when the user switched it on (a flag file the UI writes) and the VPN
 * permission is still granted.
 */
class BootReceiver : BroadcastReceiver() {
    override fun onReceive(ctx: Context, intent: Intent) {
        if (intent.action != Intent.ACTION_BOOT_COMPLETED) return
        if (CoreProtocol.isRestoreInProgress(ctx)) return
        if (!CoreProtocol.bootFlag(ctx).exists() || !CoreProtocol.configFile(ctx).exists()) return
        if (VpnService.prepare(ctx) != null) return
        runCatching {
            ctx.startForegroundService(Intent(ctx, CoreVpnService::class.java).setAction(CoreProtocol.ACTION_START_LAST))
        }
    }
}

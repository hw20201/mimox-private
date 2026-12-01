package io.github.seweratian.mimox.core

import android.content.Context
import android.content.Intent
import android.os.Bundle
import android.os.Handler
import android.os.Looper
import android.os.Message
import android.os.Messenger
import org.junit.After
import org.junit.Assert.*
import org.junit.Before
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.Robolectric
import org.robolectric.RobolectricTestRunner
import org.robolectric.RuntimeEnvironment
import org.robolectric.Shadows.shadowOf
import org.robolectric.annotation.Config
import java.io.File
import java.io.IOException
import java.util.concurrent.CountDownLatch
import java.util.concurrent.TimeUnit
import java.util.concurrent.atomic.AtomicBoolean
import java.util.concurrent.atomic.AtomicReference

@RunWith(RobolectricTestRunner::class)
@Config(sdk = [33])
class CoreVpnBarrierLifecycleTest {

    private lateinit var ctx: Context

    @Before
    fun setUp() {
        ctx = RuntimeEnvironment.getApplication()
        CoreVpnService.testNativeStop = null
        CoreVpnService.current = CoreProtocol.State.IDLE
        CoreProtocol.runDir(ctx).listFiles()?.forEach { it.deleteRecursively() }
    }

    @After
    fun tearDown() {
        CoreVpnService.testNativeStop = null
        CoreProtocol.runDir(ctx).listFiles()?.forEach { it.deleteRecursively() }
    }

    @Test
    fun restoreBarrier_writeAndClear_failClosedWhenBlocked() {
        assertFalse(CoreProtocol.isRestoreInProgress(ctx))
        CoreProtocol.setRestoreBarrier(ctx, true)
        assertTrue(CoreProtocol.isRestoreInProgress(ctx))
        CoreProtocol.setRestoreBarrier(ctx, false)
        assertFalse(CoreProtocol.isRestoreInProgress(ctx))

        // Block barrier path with a non-empty directory so write MUST fail closed
        val barrierFile = CoreProtocol.restoreBarrierFile(ctx)
        barrierFile.mkdirs()
        File(barrierFile, "blocker").writeText("x")
        var threw = false
        try {
            CoreProtocol.setRestoreBarrier(ctx, false)
        } catch (_: IOException) {
            threw = true
        }
        assertTrue("Clearing an undeletable barrier must throw IOException", threw)
    }

    @Test
    fun clearSnapshotVerified_removesAllFilesAndFailsClosedIfBlocked() {
        CoreProtocol.configFile(ctx).writeText("mixed-port: 7890")
        CardNodes.save(ctx, 1, 1, "Proxy", listOf("NodeA"), listOf(1))
        CoreProtocol.lastStart(ctx).edit().putInt("mtu", 1400).commit()

        CoreProtocol.clearSnapshotVerified(ctx)
        assertFalse(CoreProtocol.configFile(ctx).exists())
        assertFalse(CardNodes.file(ctx).exists())
        assertTrue(CoreProtocol.lastStart(ctx).all.isEmpty())

        // Non-empty directory at config.yaml path causes fail-closed IOException
        val cfg = CoreProtocol.configFile(ctx)
        cfg.mkdirs()
        File(cfg, "nested").writeText("keep")
        var threw = false
        try {
            CoreProtocol.clearSnapshotVerified(ctx)
        } catch (_: IOException) {
            threw = true
        }
        assertTrue("clearSnapshotVerified must throw when config.yaml cannot be deleted", threw)
    }

    @Test
    fun bootReceiver_blockedWhileRestoreBarrierActive() {
        CoreProtocol.bootFlag(ctx).writeText("1")
        CoreProtocol.configFile(ctx).writeText("mixed-port: 7890")
        CoreProtocol.setRestoreBarrier(ctx, true)

        val receiver = BootReceiver()
        receiver.onReceive(ctx, Intent(Intent.ACTION_BOOT_COMPLETED))

        val started = shadowOf(RuntimeEnvironment.getApplication()).nextStartedService
        assertNull("BootReceiver must NOT start CoreVpnService while restore barrier is active", started)
    }

    @Test
    fun actionStartAndActionStartLast_blockedWhileRestoreBarrierActive() {
        CoreProtocol.configFile(ctx).writeText("mixed-port: 7890")
        CoreProtocol.setRestoreBarrier(ctx, true)

        val controller = Robolectric.buildService(CoreVpnService::class.java).create()
        val svc = controller.get()

        svc.onStartCommand(Intent(ctx, CoreVpnService::class.java).setAction(CoreProtocol.ACTION_START), 0, 1)
        shadowOf(Looper.getMainLooper()).idle()
        Thread.sleep(50)
        shadowOf(Looper.getMainLooper()).idle()
        assertNotEquals(CoreProtocol.State.RUNNING, CoreVpnService.current)

        svc.onStartCommand(Intent(ctx, CoreVpnService::class.java).setAction(CoreProtocol.ACTION_START_LAST), 0, 2)
        shadowOf(Looper.getMainLooper()).idle()
        Thread.sleep(50)
        shadowOf(Looper.getMainLooper()).idle()
        assertNotEquals(CoreProtocol.State.RUNNING, CoreVpnService.current)
        controller.destroy()
    }

    @Test
    fun msgStop_waitsForNativeStopBeforeReplying() {
        val controller = Robolectric.buildService(CoreVpnService::class.java).create()
        val svc = controller.get()

        // Mark coreRunning = true via reflection to simulate live NativeCore without JNI .so
        val coreRunningField = CoreVpnService::class.java.getDeclaredField("coreRunning")
        coreRunningField.isAccessible = true
        coreRunningField.setBoolean(svc, true)
        val stateField = CoreVpnService::class.java.getDeclaredField("state")
        stateField.isAccessible = true
        stateField.set(svc, CoreProtocol.State.RUNNING)

        val allowStopFinish = CountDownLatch(1)
        val stopEntered = CountDownLatch(1)
        val nativeStopFinished = AtomicBoolean(false)
        CoreVpnService.testNativeStop = {
            stopEntered.countDown()
            allowStopFinish.await(2, TimeUnit.SECONDS)
            nativeStopFinished.set(true)
        }

        val replyReceived = CountDownLatch(1)
        val replyError = AtomicReference<String?>("UNSET")
        val clientMessenger = Messenger(Handler(Looper.getMainLooper()) { msg ->
            if (msg.what == CoreProtocol.MSG_STOP + CoreProtocol.REPLY_OFFSET) {
                // Reply MUST ONLY arrive AFTER nativeStopFinished is true!
                assertTrue("MSG_STOP replied before NativeCore.nativeStop completed!", nativeStopFinished.get())
                replyError.set(msg.data.getString(CoreProtocol.KEY_ERROR))
                replyReceived.countDown()
            }
            true
        })

        val binder = svc.onBind(Intent(CoreProtocol.ACTION_BIND_STATE))
        assertNotNull(binder)
        val svcMessenger = Messenger(binder)
        svcMessenger.send(Message.obtain(null, CoreProtocol.MSG_STOP).apply {
            data = Bundle().apply { putInt(CoreProtocol.KEY_REQ_ID, 42) }
            replyTo = clientMessenger
        })
        shadowOf(Looper.getMainLooper()).idle()

        assertTrue("worker should enter nativeStop", stopEntered.await(2, TimeUnit.SECONDS))
        // While nativeStop is still blocked, reply MUST NOT have arrived!
        shadowOf(Looper.getMainLooper()).idle()
        assertEquals(1L, replyReceived.count)

        // Release nativeStop and verify acknowledgement arrives with error == null
        allowStopFinish.countDown()
        val deadline = System.currentTimeMillis() + 3000
        while (replyReceived.count > 0 && System.currentTimeMillis() < deadline) {
            Thread.sleep(20)
            shadowOf(Looper.getMainLooper()).idle()
        }
        assertEquals(0L, replyReceived.count)
        assertNull(replyError.get())
        assertFalse(coreRunningField.getBoolean(svc))
        controller.destroy()
    }

    @Test
    fun onRevoke_bumpsGenerationAndBroadcastsRevokedImmediately() {
        val controller = Robolectric.buildService(CoreVpnService::class.java).create()
        val svc = controller.get()

        val receivedStates = mutableListOf<Bundle>()
        val clientMessenger = Messenger(Handler(Looper.getMainLooper()) { msg ->
            if (msg.what == CoreProtocol.MSG_STATE) {
                receivedStates.add(Bundle(msg.data))
            }
            true
        })

        val binder = svc.onBind(Intent(CoreProtocol.ACTION_BIND_STATE))!!
        val svcMessenger = Messenger(binder)
        svcMessenger.send(Message.obtain(null, CoreProtocol.MSG_REGISTER).apply {
            replyTo = clientMessenger
        })
        shadowOf(Looper.getMainLooper()).idle()
        val initialGen = receivedStates.last().getInt(CoreProtocol.KEY_GENERATION)

        svc.onRevoke()
        shadowOf(Looper.getMainLooper()).idle()

        val revokedMsg = receivedStates.firstOrNull { it.getBoolean(CoreProtocol.KEY_REVOKED, false) }
        assertNotNull("onRevoke must broadcast revoked=true immediately", revokedMsg)
        assertTrue(
            "onRevoke must increment generation",
            revokedMsg!!.getInt(CoreProtocol.KEY_GENERATION) > initialGen,
        )
        controller.destroy()
    }

    @Test
    fun tileAndNotificationCardConnect_blockedWhileRestoreBarrierActive() {
        CoreProtocol.configFile(ctx).writeText("mixed-port: 7890")
        CoreProtocol.setRestoreBarrier(ctx, true)

        // 1. CoreTileService connect() must NOT start CoreVpnService while restore barrier is active
        val tileController = Robolectric.buildService(CoreTileService::class.java).create()
        val tile = tileController.get()
        val tileConnect = CoreTileService::class.java.getDeclaredMethod("connect")
        tileConnect.isAccessible = true
        tileConnect.invoke(tile)
        assertNull(
            "CoreTileService must NOT start CoreVpnService while restore barrier is active",
            shadowOf(RuntimeEnvironment.getApplication()).nextStartedService,
        )
        // Note: Robolectric 4.14.1's ShadowTileService does not extend ShadowService,
        // so invoking Service.onDestroy() on a TileService throws ClassCastException
        // inside Robolectric's Service.onDestroy shadow hook; CoreTileService holds no
        // resources in onDestroy.

        // 2. Notification card connectLast() must NOT start CoreVpnService while restore barrier is active
        val vpnController = Robolectric.buildService(CoreVpnService::class.java).create()
        val vpn = vpnController.get()
        val connectLast = CoreVpnService::class.java.getDeclaredMethod("connectLast")
        connectLast.isAccessible = true
        connectLast.invoke(vpn)
        shadowOf(Looper.getMainLooper()).idle()
        assertNotEquals(CoreProtocol.State.STARTING, CoreVpnService.current)
        assertNotEquals(CoreProtocol.State.RUNNING, CoreVpnService.current)
        vpnController.destroy()
    }

    @Test
    fun msgGetState_returnsAuthoritativeIdentityAndInitializedFlag() {
        val controller = Robolectric.buildService(CoreVpnService::class.java).create()
        val svc = controller.get()

        // Seed running identity fields to simulate a live `:core` VPN process across Activity restart
        CoreVpnService::class.java.getDeclaredField("state").apply {
            isAccessible = true
            set(svc, CoreProtocol.State.RUNNING)
        }
        CoreVpnService::class.java.getDeclaredField("runSeq").apply {
            isAccessible = true
            setInt(svc, 10)
        }
        CoreVpnService::class.java.getDeclaredField("deploymentId").apply {
            isAccessible = true
            set(svc, "dep-android-f4")
        }
        CoreVpnService::class.java.getDeclaredField("configHash").apply {
            isAccessible = true
            set(svc, "sha256-cfg-f4")
        }

        val replyBundle = AtomicReference<Bundle?>()
        val clientMessenger = Messenger(Handler(Looper.getMainLooper()) { msg ->
            if (msg.what == CoreProtocol.MSG_GET_STATE + CoreProtocol.REPLY_OFFSET) {
                replyBundle.set(Bundle(msg.data))
            }
            true
        })

        val binder = svc.onBind(Intent(CoreProtocol.ACTION_BIND_STATE))!!
        val svcMessenger = Messenger(binder)
        svcMessenger.send(Message.obtain(null, CoreProtocol.MSG_GET_STATE).apply {
            data = Bundle().apply { putInt(CoreProtocol.KEY_REQ_ID, 77) }
            replyTo = clientMessenger
        })
        shadowOf(Looper.getMainLooper()).idle()

        val b = replyBundle.get()
        assertNotNull("MSG_GET_STATE must return authoritative state bundle", b)
        assertEquals(77, b!!.getInt(CoreProtocol.KEY_REQ_ID))
        assertEquals(CoreProtocol.State.RUNNING.name, b.getString(CoreProtocol.KEY_STATE))
        assertEquals(10, b.getInt(CoreProtocol.KEY_GENERATION))
        assertEquals("dep-android-f4", b.getString(CoreProtocol.KEY_DEPLOYMENT_ID))
        assertEquals("sha256-cfg-f4", b.getString(CoreProtocol.KEY_CONFIG_HASH))
        assertTrue(b.getBoolean(CoreProtocol.KEY_INITIALIZED, false))
        assertFalse(b.getString(CoreProtocol.KEY_INSTANCE_ID).isNullOrEmpty())
        controller.destroy()
    }
}

package io.github.seweratian.mimox.core

import android.app.Application
import android.app.Notification
import android.app.NotificationManager
import android.media.session.MediaSession
import android.media.session.PlaybackState
import android.os.Looper
import io.github.seweratian.mimox.R
import io.github.seweratian.mimox.core.CoreProtocol.State
import java.util.concurrent.AbstractExecutorService
import java.util.concurrent.RejectedExecutionException
import java.util.concurrent.TimeUnit
import org.junit.After
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertTrue
import org.junit.Before
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.Robolectric
import org.robolectric.RobolectricTestRunner
import org.robolectric.Shadows.shadowOf
import org.robolectric.android.controller.ServiceController
import org.robolectric.annotation.Config
import org.robolectric.annotation.LooperMode

@RunWith(RobolectricTestRunner::class)
@Config(sdk = [28], application = Application::class)
@LooperMode(LooperMode.Mode.PAUSED)
class CoreVpnServiceNotificationTest {
    private lateinit var controller: ServiceController<CoreVpnService>
    private lateinit var service: CoreVpnService
    private lateinit var worker: QueuedExecutor

    @Before
    fun setUp() {
        controller = Robolectric.buildService(CoreVpnService::class.java).create()
        service = controller.get()
        worker = QueuedExecutor()
        setField("worker", worker)
        CoreVpnService.ensureNotificationChannels(service)
    }

    @After
    fun tearDown() {
        worker.runAll()
        shadowOf(Looper.getMainLooper()).idle()
        controller.destroy()
        CoreVpnService.current = State.IDLE
        CoreVpnService.activeNode = null
        CoreVpnService.activeSecret = ""
    }

    @Test
    fun nativeCardConnectsBeforeAnyNodeOrTrafficRequestCompletes() {
        assertConnectedBeforeTelemetry(CoreProtocol.CARD_MODE_NATIVE)
    }

    @Test
    fun mediaCardConnectsAndStopsBufferingBeforeAnyTelemetryCompletes() {
        assertConnectedBeforeTelemetry(CoreProtocol.CARD_MODE_MEDIA)
    }

    @Test
    fun plainCardConnectsWithZeroTrafficBeforeAnyTelemetryCompletes() {
        assertConnectedBeforeTelemetry(CoreProtocol.CARD_MODE_PLAIN)
    }

    @Test
    fun foregroundReentryKeepsAllThreeRunningCardsConnected() {
        for (mode in cardModes) {
            CoreProtocol.writeCardMode(service, mode)
            transition(State.RUNNING)
            invoke("updateNotification", arrayOf(Long::class.javaPrimitiveType!!, Long::class.javaPrimitiveType!!), 1024L, 2048L)

            invoke("enterForeground")

            assertConnected(mode, zeroRates = false)
        }
    }

    @Test
    fun explicitRestartStillShowsConnectingAfterTheRunningForegroundReentry() {
        for (mode in cardModes) {
            CoreProtocol.writeCardMode(service, mode)
            transition(State.RUNNING)
            invoke("enterForeground")

            transition(State.STARTING)

            val connecting = service.getString(R.string.core_connecting)
            assertEquals(connecting, notification().extras.getCharSequence(Notification.EXTRA_TEXT).toString())
            if (mode == CoreProtocol.CARD_MODE_MEDIA) {
                assertEquals(PlaybackState.STATE_BUFFERING, mediaPlaybackState().state)
            }
        }
    }

    @Test
    fun failedConcordTelemetryRefreshesRatesWithoutRevertingMediaOrPlainCards() {
        // No JNI libraries are loaded by this JVM test: the real Concord call fails.
        // A connected card must remain usable even when that optional sample fails.
        setField("concordRunning", true)
        for (mode in listOf(CoreProtocol.CARD_MODE_MEDIA, CoreProtocol.CARD_MODE_PLAIN)) {
            CoreProtocol.writeCardMode(service, mode)
            setField("ticks", 0)
            transition(State.RUNNING)
            invoke("updateNotification", arrayOf(Long::class.javaPrimitiveType!!, Long::class.javaPrimitiveType!!), 1024L, 2048L)

            ticker().run()
            worker.runAll()
            shadowOf(Looper.getMainLooper()).idle()

            assertConnected(mode)
        }
    }

    @Test
    fun staleTickerCannotOverwriteTheNewRunsNodeOrConnectingCard() {
        CoreProtocol.writeCardMode(service, CoreProtocol.CARD_MODE_PLAIN)
        setField("concordRunning", true)
        setField("runSeq", 1)
        transition(State.RUNNING)
        ticker().run()

        setField("runSeq", 2)
        transition(State.STARTING)
        setField("cardNode", "new run node")
        CoreVpnService.activeNode = "new run node"
        worker.runAll()
        shadowOf(Looper.getMainLooper()).idle()

        assertEquals("new run node", field("cardNode"))
        assertEquals("new run node", CoreVpnService.activeNode)
        assertEquals(service.getString(R.string.core_connecting), notification().extras.getCharSequence(Notification.EXTRA_TEXT).toString())
    }

    @Test
    fun nativeCardDoesNotPollOrRefreshEverySecondAfterTheImmediateConnectedUpdate() {
        CoreProtocol.writeCardMode(service, CoreProtocol.CARD_MODE_NATIVE)
        transition(State.RUNNING)
        ticker().run()
        assertEquals(1, worker.pendingCount)
        worker.runAll()
        shadowOf(Looper.getMainLooper()).idle()

        ticker().run()

        assertEquals(0, worker.pendingCount)
        assertConnected(CoreProtocol.CARD_MODE_NATIVE)
    }

    @Test
    fun slowTickerKeepsOneRefreshInFlightAndReleasesItAcrossRuns() {
        setField("concordRunning", true)
        for (mode in cardModes) {
            CoreProtocol.writeCardMode(service, mode)
            setField("runSeq", 1)
            setField("ticks", 0)
            transition(State.RUNNING)

            repeat(10) { ticker().run() }

            assertEquals(1, worker.pendingCount)
            assertEquals(true, field("trafficTickPending"))
            setField("runSeq", 2)
            transition(State.STARTING)
            setField("cardNode", "new run node")
            CoreVpnService.activeNode = "new run node"
            worker.runAll()
            transition(State.RUNNING)
            repeat(10) { ticker().run() }
            assertEquals(0, worker.pendingCount)
            assertEquals(true, field("trafficTickPending"))

            shadowOf(Looper.getMainLooper()).idle()

            assertEquals(false, field("trafficTickPending"))
            assertEquals("new run node", field("cardNode"))
            assertEquals("new run node", CoreVpnService.activeNode)
            setField("ticks", 0)
            ticker().run()
            repeat(10) { ticker().run() }
            assertEquals(1, worker.pendingCount)
            assertEquals(true, field("trafficTickPending"))
            // Media/plain use the real failing Concord call; failure must also release.
            worker.runAll()
            shadowOf(Looper.getMainLooper()).idle()
            assertEquals(false, field("trafficTickPending"))
        }
        worker.shutdown()
        ticker().run()
        assertEquals(false, field("trafficTickPending"))
    }

    private fun assertConnectedBeforeTelemetry(mode: String) {
        CoreProtocol.writeCardMode(service, mode)
        CardNodes.save(service, 1, 1, "unavailable controller group", listOf("node A"), listOf(1))
        transition(State.STARTING)
        invoke("enterForeground")
        assertEquals(service.getString(R.string.core_connecting), notification().extras.getCharSequence(Notification.EXTRA_TEXT).toString())
        setField("lastUp", 9999L)
        setField("lastDown", 8888L)

        // This is the production transition called only after startCore succeeded.
        transition(State.RUNNING)

        assertEquals(0, worker.pendingCount)
        assertTrue(field("notifiedRunning") as Boolean)
        assertConnected(mode)
    }

    private fun assertConnected(mode: String, zeroRates: Boolean = true) {
        val notification = notification()
        val title = notification.extras.getCharSequence(Notification.EXTRA_TITLE).toString()
        val text = notification.extras.getCharSequence(Notification.EXTRA_TEXT).toString()
        val connecting = service.getString(R.string.core_connecting)
        assertFalse(title.contains(connecting))
        assertFalse(text.contains(connecting))
        assertTrue(notification.actions.any { it.title == service.getString(R.string.core_disconnect) })
        if (mode == CoreProtocol.CARD_MODE_NATIVE) {
            assertEquals(service.getString(R.string.core_on_title), title)
            assertEquals(service.getString(R.string.core_native_connected_text), text)
        } else {
            val rates = if (zeroRates) "↑ 0 B/s   ↓ 0 B/s" else "↑ 1.0 KB/s   ↓ 2.0 KB/s"
            assertEquals(rates, text)
        }
        if (mode == CoreProtocol.CARD_MODE_MEDIA) {
            assertEquals(PlaybackState.STATE_PLAYING, mediaPlaybackState().state)
        }
    }

    private fun notification(): Notification =
        shadowOf(service.getSystemService(NotificationManager::class.java)).getNotification(1)!!

    private fun mediaSession() = field("session") as MediaSession

    private fun mediaPlaybackState(): PlaybackState {
        // SDK 28's real setter stores its argument here. Robolectric 4.14.1's
        // MediaController shadow reads a separate field that the session never updates.
        val published = MediaSession::class.java.getDeclaredField("mPlaybackState")
            .apply { isAccessible = true }
            .get(mediaSession())
        assertNotNull("buildMedia must publish a state through MediaSession.setPlaybackState", published)
        return published as PlaybackState
    }

    private fun ticker() = field("trafficTick") as Runnable

    private fun transition(state: State) = invoke("setState", arrayOf(State::class.java), state)

    private fun invoke(name: String, types: Array<Class<*>> = emptyArray(), vararg args: Any) {
        CoreVpnService::class.java.getDeclaredMethod(name, *types).apply { isAccessible = true }.invoke(service, *args)
    }

    private fun setField(name: String, value: Any) {
        CoreVpnService::class.java.getDeclaredField(name).apply { isAccessible = true }.set(service, value)
    }

    private fun field(name: String): Any? =
        CoreVpnService::class.java.getDeclaredField(name).apply { isAccessible = true }.get(service)

    private class QueuedExecutor : AbstractExecutorService() {
        private val tasks = ArrayDeque<Runnable>()
        private var stopped = false
        val pendingCount get() = tasks.size

        override fun execute(command: Runnable) {
            if (stopped) throw RejectedExecutionException("test worker stopped")
            tasks.addLast(command)
        }
        fun runAll() { while (tasks.isNotEmpty()) tasks.removeFirst().run() }
        override fun shutdown() { stopped = true }
        override fun shutdownNow(): MutableList<Runnable> {
            stopped = true
            return tasks.toMutableList().also { tasks.clear() }
        }
        override fun isShutdown() = stopped
        override fun isTerminated() = stopped && tasks.isEmpty()
        override fun awaitTermination(timeout: Long, unit: TimeUnit) = isTerminated()
    }

    companion object {
        private val cardModes = listOf(CoreProtocol.CARD_MODE_NATIVE, CoreProtocol.CARD_MODE_MEDIA, CoreProtocol.CARD_MODE_PLAIN)
    }
}

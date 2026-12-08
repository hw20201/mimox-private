package io.github.seweratian.mimox.core

import android.app.Application
import java.io.File
import java.lang.reflect.InvocationTargetException
import org.junit.After
import org.junit.Assert.assertEquals
import org.junit.Assert.assertSame
import org.junit.Assert.fail
import org.junit.Before
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.Robolectric
import org.robolectric.RobolectricTestRunner
import org.robolectric.android.controller.ServiceController
import org.robolectric.annotation.Config

@RunWith(RobolectricTestRunner::class)
@Config(sdk = [28], application = Application::class)
class CoreVpnServiceSystemDnsTest {
    private lateinit var controller: ServiceController<CoreVpnService>
    private lateinit var service: CoreVpnService
    private var oldInitialized: Any? = null
    private var oldSync: Any? = null

    @Before
    fun setUp() {
        controller = Robolectric.buildService(CoreVpnService::class.java).create()
        service = controller.get()
        oldInitialized = hostField("initialized")
        oldSync = hostField("syncSystemDns")
    }

    @After
    fun tearDown() {
        setHostField("initialized", oldInitialized)
        setHostField("syncSystemDns", oldSync)
        controller.destroy()
    }

    @Test
    fun coldAndOfflineInitializationSelectConcordBeforeTheVpnIsRunning() {
        val concordCalls = mutableListOf<List<String>>()
        setDns(CoreSystemDns({ concordCalls += it }, { error("Go must not be loaded") }))

        syncConcordDns()

        // Robolectric has no underlying link DNS: clear explicitly rather than inventing a resolver.
        assertEquals(listOf(emptyList<String>()), concordCalls)
    }

    @Test
    fun asynchronousNetworkFailureDoesNotPoisonTheRetryCache() {
        var attempts = 0
        setDns(CoreSystemDns({ if (++attempts == 1) error("network.update failed") }, { error("wrong core") }))

        pushDns("192.0.2.53", failFast = false)
        pushDns("192.0.2.53", failFast = false)
        pushDns("192.0.2.53", failFast = false)

        assertEquals(2, attempts)
    }

    @Test
    fun initializationReceivesTheFailedHandoffInsteadOfContinuingWithNoDns() {
        val failure = IllegalStateException("network.update failed")
        setDns(CoreSystemDns({ throw failure }, { error("wrong core") }))

        try {
            syncConcordDns()
            fail("initialization must receive the DNS failure")
        } catch (caught: InvocationTargetException) {
            assertSame(failure, caught.cause)
        }
    }

    @Test
    fun anInitializedCoreRefreshesDnsBeforeEveryPreparationOrTestEntry() {
        var calls = 0
        setHostField("initialized", true)
        setHostField("syncSystemDns", { calls++; Unit })

        ConcordHost.ensureInit(File("unused-already-initialized-home"))
        ConcordHost.ensureInit(File("unused-already-initialized-home"))

        assertEquals(2, calls)
    }

    @Test
    fun aFailedRefreshCanRetryWithoutRepeatingCoreInit() {
        val failure = IllegalStateException("network.update failed")
        var calls = 0
        setHostField("initialized", true)
        setHostField("syncSystemDns", { if (++calls == 1) throw failure })

        try {
            ConcordHost.ensureInit(File("unused-already-initialized-home"))
            fail("initialization entry must fail when its DNS handoff fails")
        } catch (caught: IllegalStateException) {
            assertSame(failure, caught)
        }
        ConcordHost.ensureInit(File("unused-already-initialized-home"))

        assertEquals(2, calls)
        assertEquals(true, hostField("initialized"))
    }

    private fun setDns(value: CoreSystemDns) {
        CoreVpnService::class.java.getDeclaredField("systemDns").apply { isAccessible = true }.set(service, value)
    }

    private fun syncConcordDns() {
        CoreVpnService::class.java.declaredMethods.single { it.name.startsWith("syncConcordSystemDns") }
            .apply { isAccessible = true }.invoke(service)
    }

    private fun pushDns(servers: String, failFast: Boolean) {
        CoreVpnService::class.java.getDeclaredMethod(
            "pushSystemDns", String::class.java,
            Boolean::class.javaPrimitiveType, Boolean::class.javaPrimitiveType, Boolean::class.javaPrimitiveType,
        ).apply { isAccessible = true }.invoke(service, servers, false, true, failFast)
    }

    private fun hostField(name: String): Any? =
        ConcordHost::class.java.getDeclaredField(name).apply { isAccessible = true }.get(null)

    private fun setHostField(name: String, value: Any?) {
        ConcordHost::class.java.getDeclaredField(name).apply { isAccessible = true }.set(null, value)
    }
}

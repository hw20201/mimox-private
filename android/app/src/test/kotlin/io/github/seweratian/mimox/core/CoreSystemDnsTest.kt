package io.github.seweratian.mimox.core

import org.junit.Assert.assertEquals
import org.junit.Assert.assertSame
import org.junit.Assert.fail
import org.junit.Test

class CoreSystemDnsTest {
    @Test
    fun concordGetsSocketAddressesWithoutLoadingTheGoCore() {
        val calls = mutableListOf<List<String>>()
        val dns = CoreSystemDns(
            concordUpdate = { calls += it },
            legacyUpdate = { error("Go must not load in a Concord-only package") },
        )

        dns.update("192.0.2.53, 2001:db8::53", concord = true)

        assertEquals(listOf(listOf("192.0.2.53:53", "[2001:db8:0:0:0:0:0:53]:53")), calls)
    }

    @Test
    fun numericIpv6ScopeIsPreservedAsASocketAddress() {
        val calls = mutableListOf<List<String>>()
        val dns = CoreSystemDns({ calls += it }, { error("wrong core") })

        dns.update("fe80::1%3", concord = true)

        assertEquals(listOf(listOf("[fe80:0:0:0:0:0:0:1%3]:53")), calls)
    }

    @Test
    fun emptyDnsClearsThePreviousNetworkInsteadOfKeepingStaleServers() {
        val calls = mutableListOf<List<String>>()
        val dns = CoreSystemDns({ calls += it }, { error("wrong core") })

        dns.update("192.0.2.53", concord = true)
        dns.update(" , ", concord = true)

        assertEquals(listOf(listOf("192.0.2.53:53"), emptyList<String>()), calls)
    }

    @Test
    fun trimmingAndDuplicateAddressesDoNotCauseAnotherUpdate() {
        val calls = mutableListOf<List<String>>()
        val dns = CoreSystemDns({ calls += it }, { error("wrong core") })

        dns.update("192.0.2.53,2001:db8::53,192.0.2.53", concord = true)
        dns.update(" 192.0.2.53, 2001:0db8:0:0:0:0:0:53 ", concord = true)

        assertEquals(1, calls.size)
    }

    @Test
    fun aSuccessfulSnapshotIsDeduplicated() {
        var calls = 0
        val dns = CoreSystemDns({ calls++ }, { error("wrong core") })

        dns.update("192.0.2.53", concord = true)
        dns.update("192.0.2.53", concord = true)

        assertEquals(1, calls)
    }

    @Test
    fun aFailedUpdateIsReportedAndTheSameSnapshotCanRetry() {
        val failure = IllegalStateException("network.update failed")
        var attempts = 0
        val dns = CoreSystemDns(
            concordUpdate = { if (++attempts == 1) throw failure },
            legacyUpdate = { error("wrong core") },
        )

        try {
            dns.update("192.0.2.53", concord = true)
            fail("failure must reach the caller")
        } catch (caught: IllegalStateException) {
            assertSame(failure, caught)
        }
        dns.update("192.0.2.53", concord = true)
        dns.update("192.0.2.53", concord = true)

        assertEquals(2, attempts)
    }

    @Test
    fun aChangedNetworkIsOnlyCachedAfterItsAcknowledgment() {
        val calls = mutableListOf<List<String>>()
        var reject = true
        val dns = CoreSystemDns(
            concordUpdate = {
                calls += it
                if (it == listOf("192.0.2.54:53") && reject) error("new network refused")
            },
            legacyUpdate = { error("wrong core") },
        )
        dns.update("192.0.2.53", concord = true)
        try {
            dns.update("192.0.2.54", concord = true)
            fail("failure must reach the caller")
        } catch (_: IllegalStateException) {
            // The previous successful DNS still belongs to the core.
        }
        dns.update("192.0.2.53", concord = true)
        reject = false
        dns.update("192.0.2.54", concord = true)

        assertEquals(
            listOf(listOf("192.0.2.53:53"), listOf("192.0.2.54:53"), listOf("192.0.2.54:53")),
            calls,
        )
    }

    @Test
    fun legacyKeepsItsExistingBareAddressContract() {
        val calls = mutableListOf<String>()
        val dns = CoreSystemDns({ error("wrong core") }, { calls += it })

        dns.update("192.0.2.53,2001:db8::53", concord = false)
        dns.update("192.0.2.53,2001:db8::53", concord = false)

        assertEquals(listOf("192.0.2.53,2001:db8::53"), calls)
    }

    @Test
    fun legacyFailureAlsoRetriesWithoutAdvancingItsCache() {
        var attempts = 0
        val dns = CoreSystemDns(
            concordUpdate = { error("wrong core") },
            legacyUpdate = { if (++attempts == 1) throw UnsatisfiedLinkError("missing JNI") },
        )

        try {
            dns.update("192.0.2.53", concord = false)
            fail("linkage failure must reach the caller")
        } catch (_: UnsatisfiedLinkError) {
            // The service logs an asynchronous failure; another event may retry.
        }
        dns.update("192.0.2.53", concord = false)

        assertEquals(2, attempts)
    }

    @Test
    fun aLegacyAcknowledgmentCannotSuppressTheFirstConcordUpdate() {
        val concordCalls = mutableListOf<List<String>>()
        val legacyCalls = mutableListOf<String>()
        val dns = CoreSystemDns({ concordCalls += it }, { legacyCalls += it })

        dns.update("192.0.2.53", concord = false)
        dns.update("192.0.2.53", concord = true)
        dns.update("192.0.2.53", concord = false)

        assertEquals(listOf(listOf("192.0.2.53:53")), concordCalls)
        assertEquals(listOf("192.0.2.53"), legacyCalls)
    }

    @Test
    fun forceReplaysAValidatedSnapshotForAnExplicitResync() {
        var calls = 0
        val dns = CoreSystemDns({ calls++ }, { error("wrong core") })

        dns.update("192.0.2.53", concord = true)
        dns.update("192.0.2.53", concord = true, force = true)

        assertEquals(2, calls)
    }

    @Test
    fun nonLiteralAndMalformedInputsFailBeforeTheBackendIsCalled() {
        var calls = 0
        val dns = CoreSystemDns({ calls++ }, { calls++ })

        for (input in listOf("resolver.example", "192.0.2.999", "[2001:db8::53]:53", "2001:db8:::53")) {
            try {
                dns.update(input, concord = true)
                fail("invalid link DNS must not be acknowledged: $input")
            } catch (_: IllegalArgumentException) {
                // Never perform hostname resolution to discover the DNS server itself.
            }
        }

        assertEquals(0, calls)
    }
}

package io.github.seweratian.mimox.core

import org.junit.Assert.assertArrayEquals
import org.junit.Assert.assertEquals
import org.junit.Assert.assertSame
import org.junit.Test

class CoreTrafficTest {
    @Test
    fun concordOnlyReadsConcordRatesWithoutLoadingTheGoCore() {
        val rates = CoreTraffic.read(
            concordRunning = true,
            concordTraffic = { longArrayOf(17L, 29L, 1000L, 2000L) },
            legacyTraffic = { error("Go core must not be loaded in a Concord-only package") },
        )

        assertArrayEquals(longArrayOf(17L, 29L), rates)
    }

    @Test
    fun legacyCoreUsesItsOwnTrafficSource() {
        val rates = CoreTraffic.read(
            concordRunning = false,
            concordTraffic = { error("Concord is not running") },
            legacyTraffic = { longArrayOf(31L, 47L, 3000L, 4000L) },
        )

        assertArrayEquals(longArrayOf(31L, 47L), rates)
    }

    @Test
    fun zeroTrafficIsAValidConnectedSample() {
        assertArrayEquals(
            longArrayOf(0L, 0L),
            CoreTraffic.read(true, { longArrayOf(0L, 0L) }, { error("wrong core") }),
        )
    }

    @Test
    fun concordFailureUsesZeroRatesWithoutFallingBackToGo() {
        val failure = IllegalStateException("traffic RPC unavailable")
        var legacyCalls = 0
        val failures = mutableListOf<Throwable>()

        val rates = CoreTraffic.read(
            concordRunning = true,
            concordTraffic = { throw failure },
            legacyTraffic = { legacyCalls++; longArrayOf(100L, 200L) },
            onFailure = { failures += it },
        )

        assertArrayEquals(longArrayOf(0L, 0L), rates)
        assertEquals(0, legacyCalls)
        assertEquals(1, failures.size)
        assertSame(failure, failures.single())
    }

    @Test
    fun missingLegacyLibraryAlsoLeavesAUsableZeroSample() {
        assertArrayEquals(
            longArrayOf(0L, 0L),
            CoreTraffic.read(false, { error("wrong core") }, { throw UnsatisfiedLinkError("missing Go JNI") }),
        )
    }

    @Test
    fun incompleteSamplesDoNotReachTheNotification() {
        for (sample in listOf(longArrayOf(), longArrayOf(5L))) {
            assertArrayEquals(
                longArrayOf(0L, 0L),
                CoreTraffic.read(true, { sample }, { error("wrong core") }),
            )
        }
    }

    @Test
    fun negativeRatesAreClampedWithoutChangingTheSourceSample() {
        val sample = longArrayOf(-1L, 5L)
        assertArrayEquals(longArrayOf(0L, 5L), CoreTraffic.read(true, { sample }, { error("wrong core") }))
        assertArrayEquals(longArrayOf(-1L, 5L), sample)
    }

    @Test
    fun theNextSuccessfulSampleRecoversAfterTelemetryFailure() {
        var attempts = 0
        val read = {
            if (++attempts == 1) error("temporary RPC failure")
            longArrayOf(1024L, 2048L)
        }

        assertArrayEquals(longArrayOf(0L, 0L), CoreTraffic.read(true, read, { error("wrong core") }))
        assertArrayEquals(longArrayOf(1024L, 2048L), CoreTraffic.read(true, read, { error("wrong core") }))
    }
}

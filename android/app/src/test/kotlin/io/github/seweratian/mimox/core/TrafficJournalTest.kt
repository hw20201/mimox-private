package io.github.seweratian.mimox.core

import java.io.File
import java.time.LocalDateTime
import org.junit.Assert.assertEquals
import org.junit.Assert.assertThrows
import org.junit.Rule
import org.junit.Test
import org.junit.rules.TemporaryFolder

class TrafficJournalTest {
    @get:Rule val directory = TemporaryFolder()
    private val before = LocalDateTime.of(2026, 12, 31, 23, 59, 58)
    private val after = before.plusSeconds(5)
    private fun lines() = File(directory.root, "usage-v1").readLines()

    @Test
    fun cumulativeSamplesSurviveMidnightAndProcessRestart() {
        val service = TrafficJournal(directory.root)
        service.sample(80, 120, before.minusMinutes(1))
        service.sample(100, 300, before)
        service.sample(100, 300, before)
        service.sample(120, 510, after)
        val restarted = TrafficJournal(directory.root)
        restarted.sample(150, 600, after.plusMinutes(1))
        assertEquals(listOf("v1 0 0", "2026-12-31 23 100 300", "2027-01-01 0 270 1110"), lines())
    }

    @Test
    fun anAcknowledgedPrefixCanBePrunedWithoutLosingLateBytes() {
        val service = TrafficJournal(directory.root)
        service.sample(10, 30, before)
        File(directory.root, "usage-v1.ack").writeText("10 30\n")
        service.sample(20, 60, after)
        service.sample(25, 75, after.plusHours(1))
        assertEquals(listOf("v1 10 30", "2027-01-01 0 20 60", "2027-01-01 1 25 75"), lines())
    }

    @Test
    fun sameProcessReconnectAndResetDoNotReplayOldBytes() {
        val service = TrafficJournal(directory.root)
        service.sample(30, 100, before)
        service.sample(30, 100, after)
        service.sample(40, 140, after)
        service.sample(0, 0, after)
        service.sample(10, 5, after)
        assertEquals("2027-01-01 0 50 145", lines().last())
    }

    @Test
    fun failedWriteLeavesBothTheFileAndTheBaselineIntact() {
        val service = TrafficJournal(directory.root)
        service.sample(1, 2, before)
        val blocked = File(directory.root, "usage-v1.tmp")
        check(blocked.mkdir())
        assertThrows(java.io.IOException::class.java) { service.sample(2, 4, after) }
        assertEquals("2026-12-31 23 1 2", lines().last())
        check(blocked.delete())
        service.sample(3, 6, after)
        assertEquals("2027-01-01 0 3 6", lines().last())
    }
}

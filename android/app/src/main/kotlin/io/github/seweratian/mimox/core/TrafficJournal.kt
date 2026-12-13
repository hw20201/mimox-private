package io.github.seweratian.mimox.core

import java.io.File
import java.nio.file.Files
import java.nio.file.StandardCopyOption
import java.time.LocalDateTime

/** One writer on the service worker. The Flutter process can disappear at any
 * point. Each row carries lifetime watermarks, so replay after a crash is safe. */
internal class TrafficJournal(private val directory: File) {
    private data class Reading(val up: Long, val down: Long)
    private data class Slot(val day: String, val hour: Int, val total: Reading)

    private val file = File(directory, "usage-v1")
    private val receipt = File(directory, "usage-v1.ack")
    private val zero = Reading(0, 0)
    private var floor = zero
    private var previous = zero
    private var rows = listOf<Slot>()
    private var loaded = false

    private fun load() {
        if (!file.exists()) return
        require(file.length() in 1..MAX_BYTES)
        val lines = file.readLines()
        val header = lines.first().split(' ')
        require(header.size == 3 && header[0] == "v1")
        val base = Reading(header[1].toLong(), header[2].toLong())
        var last = base
        val slots = lines.drop(1).map { line ->
            val (day, hour, up, down) = line.split(' ')
            val total = Reading(up.toLong(), down.toLong())
            require(total.up >= last.up && total.down >= last.down && hour.toInt() in 0..23)
            last = total
            Slot(day, hour.toInt(), total)
        }
        require(slots.size <= MAX_ROWS)
        rows = slots
        floor = base
    }

    fun sample(up: Long, down: Long, at: LocalDateTime = LocalDateTime.now()) {
        require(up >= 0 && down >= 0)
        if (!loaded) {
            load()
            loaded = true
        }
        if (previous.up == up && previous.down == down && file.exists()) return
        val day = at.toLocalDate().toString()
        val last = rows.lastOrNull()
        val base = last?.total ?: floor
        fun delta(now: Long, old: Long) = if (now >= old) now - old else now
        val total = Reading(
            Math.addExact(base.up, delta(up, previous.up)),
            Math.addExact(base.down, delta(down, previous.down)),
        )
        val next = Slot(day, at.hour, total)
        var kept = rows
        var newFloor = floor
        if (last?.day == day && last.hour == at.hour) {
            kept = rows.dropLast(1)
        } else if (last != null) {
            // A receipt is only a compaction hint. Keep the last watermark
            // even after all of the corresponding bytes reached SQLite.
            val ack = runCatching {
                require(receipt.length() in 1..64)
                val (u, d) = receipt.readText().trim().split(' ')
                Reading(u.toLong(), d.toLong())
            }.getOrNull()
            val cutoff = at.toLocalDate().minusDays(399).toString()
            var drop = maxOf(0, rows.size + 1 - MAX_ROWS)
            while (drop < rows.size) {
                val row = rows[drop]
                if (row.day >= cutoff && (ack == null || row.total.up > ack.up || row.total.down > ack.down)) break
                drop++
            }
            if (drop > 0) {
                newFloor = rows[drop - 1].total
                kept = rows.drop(drop)
            }
        }
        val updated = kept + next
        val tmp = File(directory, "usage-v1.tmp")
        tmp.bufferedWriter().use { out ->
            out.write("v1 ${newFloor.up} ${newFloor.down}\n")
            for (slot in updated) {
                out.write("${slot.day} ${slot.hour} ${slot.total.up} ${slot.total.down}\n")
            }
        }
        Files.move(tmp.toPath(), file.toPath(), StandardCopyOption.ATOMIC_MOVE, StandardCopyOption.REPLACE_EXISTING)
        rows = updated
        floor = newFloor
        previous = Reading(up, down)
    }

    companion object {
        private const val MAX_ROWS = 400 * 24
        private const val MAX_BYTES = 600_000L
    }
}

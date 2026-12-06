package io.github.seweratian.mimox.core

import android.os.Process
import android.os.SystemClock
import android.util.Log

/**
 * Diagnostics-only phase marks for a connect/stop timing trace.
 *
 * The trace id comes from the Dart side (`lib/app/timing.dart`); marks carry
 * both the wall clock and the monotonic clock so the Flutter, UI and `:core`
 * processes can be lined up afterwards, plus the process CPU time so a phase
 * that is compute bound can be told apart from one that waits. [mark] never changes behavior and
 * records no config text, node names or credentials.
 */
object Timing {
    const val TAG = "MimoXTiming"

    fun mark(trace: String?, name: String, extra: String = "") {
        if (trace.isNullOrEmpty()) return
        val tail = if (extra.isEmpty()) "" else " $extra"
        Log.i(
            TAG,
            "$trace $name wall=${System.currentTimeMillis()} mono=${SystemClock.elapsedRealtime()}" +
                " cpu=${Process.getElapsedCpuTime()}$tail",
        )
    }
}

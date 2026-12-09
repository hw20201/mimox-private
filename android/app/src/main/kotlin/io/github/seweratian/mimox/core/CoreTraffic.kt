package io.github.seweratian.mimox.core

/** Optional rate telemetry must never gate the connected notification or load an inactive core. */
internal object CoreTraffic {
    fun read(
        concordRunning: Boolean,
        concordTraffic: () -> LongArray,
        legacyTraffic: () -> LongArray,
        onFailure: (Throwable) -> Unit = {},
    ): LongArray = runCatching {
        val sample = if (concordRunning) concordTraffic() else legacyTraffic()
        require(sample.size >= 2) { "traffic sample is missing rates" }
        longArrayOf(sample[0].coerceAtLeast(0L), sample[1].coerceAtLeast(0L))
    }.getOrElse {
        onFailure(it)
        longArrayOf(0L, 0L)
    }
}

package io.github.hw20201.acra.core

/** Pure classification rule shared with unit tests. */
internal object UpdateCachePolicy {
    fun predatesProcessStart(fileModifiedMillis: Long, processStartedMillis: Long): Boolean =
        fileModifiedMillis < processStartedMillis

    fun shouldRemove(
        archivePackage: String?,
        archiveVersion: Long?,
        installedPackage: String,
        installedVersion: Long,
    ): Boolean =
        archivePackage == installedPackage &&
            archiveVersion != null &&
            archiveVersion <= installedVersion
}

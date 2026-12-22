package io.github.hw20201.acra.core

import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test

class UpdateCachePolicyTest {
    private val pkg = "io.github.hw20201.acra"

    @Test fun installedAndOlderApksCanBeRemoved() {
        assertTrue(UpdateCachePolicy.shouldRemove(pkg, 132, pkg, 132))
        assertTrue(UpdateCachePolicy.shouldRemove(pkg, 131, pkg, 132))
    }

    @Test fun startupCleanupKeepsFilesCreatedAfterThisProcessStarted() {
        assertTrue(UpdateCachePolicy.predatesProcessStart(99, 100))
        assertFalse(UpdateCachePolicy.predatesProcessStart(100, 100))
        assertFalse(UpdateCachePolicy.predatesProcessStart(101, 100))
    }

    @Test fun newerForeignAndUnknownApksArePreserved() {
        assertFalse(UpdateCachePolicy.shouldRemove(pkg, 133, pkg, 132))
        assertFalse(UpdateCachePolicy.shouldRemove("io.github.seweratian.mimox", 132, pkg, 132))
        assertFalse(UpdateCachePolicy.shouldRemove(null, null, pkg, 132))
    }
}

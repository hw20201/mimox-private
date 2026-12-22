package io.github.hw20201.acra.core

import android.content.Context
import android.content.pm.PackageInfo
import android.os.Build
import java.io.File
import java.nio.file.Files
import java.nio.file.LinkOption.NOFOLLOW_LINKS
import java.nio.file.attribute.BasicFileAttributes

/** Safe, on-demand accounting and cleanup for downloaded Android update APKs. */
internal object UpdateApkCache {
    private data class Candidate(
        val file: File,
        val bytes: Long,
        val modifiedMillis: Long,
        val fileKey: Any?,
    )

    private data class Snapshot(
        val totalBytes: Long,
        val totalFiles: Int,
        val removable: List<Candidate>,
        val newerFiles: Int,
        val unknownFiles: Int,
    ) {
        val removableBytes: Long get() = removable.sumOf { it.bytes }

        fun toMap(): Map<String, Any> = mapOf(
            "totalBytes" to totalBytes,
            "totalFiles" to totalFiles,
            "removableBytes" to removableBytes,
            "removableFiles" to removable.size,
            "newerFiles" to newerFiles,
            "unknownFiles" to unknownFiles,
        )
    }

    fun stats(context: Context): Map<String, Any> = snapshot(context).toMap()

    fun clean(context: Context, onlyBeforeMillis: Long? = null): Map<String, Any> {
        val before = snapshot(context, onlyBeforeMillis)
        val installed = installedVersionCode(context)
        var deletedFiles = 0
        var deletedBytes = 0L
        var failedFiles = 0

        for (candidate in before.removable) {
            val file = safeDirectFile(context, candidate.file) ?: continue
            val attributes = fileAttributes(file)
            if (!sameFile(attributes, candidate)) continue
            val info = archiveInfo(context, file) ?: continue
            if (!UpdateCachePolicy.shouldRemove(
                    archivePackage = info.packageName,
                    archiveVersion = info.versionCodeCompat(),
                    installedPackage = context.packageName,
                    installedVersion = installed,
                )
            ) continue
            if (!sameFile(fileAttributes(file), candidate)) continue
            if (file.delete()) {
                deletedFiles++
                deletedBytes += candidate.bytes
            } else {
                failedFiles++
            }
        }

        return mapOf(
            "deletedFiles" to deletedFiles,
            "deletedBytes" to deletedBytes,
            "failedFiles" to failedFiles,
            "remainingBytes" to snapshot(context).totalBytes,
        )
    }

    private fun snapshot(context: Context, onlyBeforeMillis: Long? = null): Snapshot {
        val root = safeRoot(context) ?: return Snapshot(0, 0, emptyList(), 0, 0)
        if (!root.exists()) return Snapshot(0, 0, emptyList(), 0, 0)
        val files = root.listFiles() ?: throw IllegalStateException("Cannot list update cache")
        val installed = installedVersionCode(context)
        val removable = mutableListOf<Candidate>()
        var totalBytes = 0L
        var totalFiles = 0
        var newerFiles = 0
        var unknownFiles = 0

        for (entry in files) {
            val file = safeDirectFile(context, entry) ?: continue
            val attributes = fileAttributes(file)
            val bytes = attributes.size()
            val modifiedMillis = attributes.lastModifiedTime().toMillis()
            totalFiles++
            totalBytes += bytes
            if (!file.name.endsWith(".apk", ignoreCase = true)) {
                unknownFiles++
                continue
            }
            val info = archiveInfo(context, file)
            if (info == null) {
                // A partial/in-progress download or an unrecognised archive is never removed.
                unknownFiles++
                continue
            }
            val version = info.versionCodeCompat()
            if (info.packageName != context.packageName) {
                unknownFiles++
            } else if (version > installed) {
                newerFiles++
            } else if (
                UpdateCachePolicy.shouldRemove(
                    archivePackage = info.packageName,
                    archiveVersion = version,
                    installedPackage = context.packageName,
                    installedVersion = installed,
                ) &&
                (onlyBeforeMillis == null ||
                    UpdateCachePolicy.predatesProcessStart(modifiedMillis, onlyBeforeMillis))
            ) {
                removable += Candidate(file, bytes, modifiedMillis, attributes.fileKey())
            } else {
                unknownFiles++
            }
        }
        return Snapshot(totalBytes, totalFiles, removable, newerFiles, unknownFiles)
    }

    private fun sameFile(attributes: BasicFileAttributes, candidate: Candidate): Boolean =
        attributes.fileKey() == candidate.fileKey &&
            attributes.size() == candidate.bytes &&
            attributes.lastModifiedTime().toMillis() == candidate.modifiedMillis

    private fun safeRoot(context: Context): File? = runCatching {
        val cachePath = context.cacheDir.toPath()
        if (Files.isSymbolicLink(cachePath)) return@runCatching null
        val cache = context.cacheDir.canonicalFile
        val updates = File(cache, "updates")
        if (Files.isSymbolicLink(updates.toPath())) return@runCatching null
        updates.canonicalFile.takeIf {
            it.parentFile == cache && (!it.exists() || it.isDirectory)
        }
    }.getOrNull()

    private fun safeDirectFile(context: Context, candidate: File): File? =
        safeRoot(context)?.let { root ->
            val path = candidate.toPath()
            candidate.takeIf {
                it.parentFile?.canonicalFile == root &&
                    Files.isRegularFile(path, NOFOLLOW_LINKS)
            }
        }

    private fun archiveInfo(context: Context, file: File): PackageInfo? =
        runCatching { context.packageManager.getPackageArchiveInfo(file.absolutePath, 0) }
            .getOrNull()

    private fun fileAttributes(file: File): BasicFileAttributes =
        Files.readAttributes(file.toPath(), BasicFileAttributes::class.java, NOFOLLOW_LINKS)

    @Suppress("DEPRECATION")
    private fun installedVersionCode(context: Context): Long =
        context.packageManager.getPackageInfo(context.packageName, 0).versionCodeCompat()

    private fun PackageInfo.versionCodeCompat(): Long =
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.P) longVersionCode else versionCode.toLong()
}

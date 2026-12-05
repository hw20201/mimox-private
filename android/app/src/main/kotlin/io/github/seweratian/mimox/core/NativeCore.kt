package io.github.seweratian.mimox.core

/**
 * JNI bridge to libmimox_core.so (Go, see core/android).
 *
 * Only ever touched from the `:core` process, so the Go runtime and mihomo are
 * never loaded into the UI process.
 * Every function that can fail returns the error text, or null on success.
 *
 * The Go library is optional now that Concord can run the core, so it is loaded
 * on first use: a build without libmimox_core.so still starts and runs.
 */
object NativeCore {
    private val go: GoCore by lazy { GoCore }

    /** Takes ownership of [tunFd]; it is closed when the core stops. */
    fun nativeStart(
        homeDir: String,
        configPath: String,
        tunFd: Int,
        controllerUnix: String,
        secret: String,
        /** Xray plugin executable (SPEC §6.4), or "" when not installed. */
        xrayBin: String,
    ): String? = go.nativeStart(homeDir, configPath, tunFd, controllerUnix, secret, xrayBin)

    fun nativeReload(configPath: String): String? = go.nativeReload(configPath)

    fun nativeStop() = go.nativeStop()

    /** Closes active connections after a network switch (SPEC F-RUN-9 / §6.1). */
    fun nativeCloseConnections() = go.nativeCloseConnections()

    /** Pushes underlying network DNS servers (comma-separated IPs) into mihomo's system DNS resolver. */
    fun nativeUpdateSystemDns(servers: String) = go.nativeUpdateSystemDns(servers)

    fun nativeValidate(homeDir: String, configPath: String, xrayBin: String): String? =
        go.nativeValidate(homeDir, configPath, xrayBin)

    /** Tools request file -> response file (core/tools/call.go). */
    fun nativeCall(inPath: String, outPath: String): String? = go.nativeCall(inPath, outPath)

    /** [up/s, down/s, upTotal, downTotal] in bytes. */
    fun nativeTraffic(): LongArray = go.nativeTraffic()

    fun nativeVersion(): String = go.nativeVersion()
}

/** The Go library itself; only touched when a caller needs it. */
private object GoCore {
    init {
        System.loadLibrary("mimox_core")
    }

    external fun nativeStart(
        homeDir: String,
        configPath: String,
        tunFd: Int,
        controllerUnix: String,
        secret: String,
        xrayBin: String,
    ): String?

    external fun nativeReload(configPath: String): String?

    external fun nativeStop()

    external fun nativeCloseConnections()

    external fun nativeUpdateSystemDns(servers: String)

    external fun nativeValidate(homeDir: String, configPath: String, xrayBin: String): String?

    external fun nativeCall(inPath: String, outPath: String): String?

    external fun nativeTraffic(): LongArray

    external fun nativeVersion(): String
}

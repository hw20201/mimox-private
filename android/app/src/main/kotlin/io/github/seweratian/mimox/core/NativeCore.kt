package io.github.seweratian.mimox.core

/**
 * JNI bridge to libmimox_core.so (Go, see core/android).
 *
 * Only ever touched from the `:core` process, so the Go runtime and mihomo are
 * never loaded into the UI process.
 * Every function that can fail returns the error text, or null on success.
 */
object NativeCore {
    init {
        System.loadLibrary("mimox_core")
    }

    /** Takes ownership of [tunFd]; it is closed when the core stops. */
    external fun nativeStart(
        homeDir: String,
        configPath: String,
        tunFd: Int,
        controllerUnix: String,
        secret: String,
        /** Xray plugin executable (SPEC §6.4), or "" when not installed. */
        xrayBin: String,
    ): String?

    external fun nativeReload(configPath: String): String?

    external fun nativeStop()

    /** Closes active connections after a network switch (SPEC F-RUN-9 / §6.1). */
    external fun nativeCloseConnections()

    /** Pushes underlying network DNS servers (comma-separated IPs) into mihomo's system DNS resolver. */
    external fun nativeUpdateSystemDns(servers: String)

    external fun nativeValidate(homeDir: String, configPath: String, xrayBin: String): String?

    /** Tools request file -> response file (core/tools/call.go). */
    external fun nativeCall(inPath: String, outPath: String): String?

    /** [up/s, down/s, upTotal, downTotal] in bytes. */
    external fun nativeTraffic(): LongArray

    external fun nativeVersion(): String
}

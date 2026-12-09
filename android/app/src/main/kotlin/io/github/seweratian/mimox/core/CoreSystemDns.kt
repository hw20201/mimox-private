package io.github.seweratian.mimox.core

import java.net.Inet6Address
import java.net.InetAddress

/** Worker-thread DNS handoff. A failed backend call never advances its acknowledgment cache. */
internal class CoreSystemDns(
    private val concordUpdate: (List<String>) -> Unit,
    private val legacyUpdate: (String) -> Unit,
) {
    private var lastConcord: List<String>? = null
    private var lastLegacy: String? = null

    fun update(servers: String, concord: Boolean, force: Boolean = false) {
        if (concord) {
            val addresses = servers.split(',').map { it.trim() }.filter { it.isNotEmpty() }
                .map(::socketAddress).distinct()
            if (!force && addresses == lastConcord) return
            concordUpdate(addresses)
            lastConcord = addresses
        } else {
            // The Go JNI takes bare IPs; only Concord's network.update takes SocketAddr strings.
            if (!force && servers == lastLegacy) return
            legacyUpdate(servers)
            lastLegacy = servers
        }
    }

    private fun socketAddress(server: String): String {
        if (':' !in server) {
            val parts = server.split('.')
            val octets = parts.map { it.toIntOrNull() }
            require(parts.size == 4 && octets.all { it != null && it in 0..255 }) {
                "Underlying DNS must be an IP literal"
            }
            return "${octets.joinToString(".")}:53"
        }
        // LinkProperties supplies IP literals, never hostnames. Validate before using the JDK
        // literal parser so discovering a resolver cannot itself issue a DNS query.
        val bare = server.substringBefore('%')
        require(bare.matches(Regex("[0-9a-fA-F:.]+"))) { "Underlying DNS must be an IP literal" }
        val address = try {
            InetAddress.getByName(server)
        } catch (error: Exception) {
            throw IllegalArgumentException("Invalid underlying DNS address", error)
        }
        val host = requireNotNull(address.hostAddress).substringBefore('%')
        if (address !is Inet6Address) return "$host:53"
        // SocketAddr accepts numeric scope ids; Android may print an interface name instead.
        val scope = if (address.scopeId == 0) "" else "%${address.scopeId}"
        return "[$host$scope]:53"
    }
}

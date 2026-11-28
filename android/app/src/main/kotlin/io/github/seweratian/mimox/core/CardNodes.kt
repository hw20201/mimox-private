package io.github.seweratian.mimox.core

import android.content.Context
import android.net.LocalSocket
import android.net.LocalSocketAddress
import org.json.JSONObject
import java.io.ByteArrayOutputStream
import java.io.File
import java.net.URLEncoder

/**
 * The notification card's node switching (◀ ▶), done in `:core` so it also
 * works while the app is closed. The app says which group the card cycles
 * through and its nodes (run/card.json, written on each group refresh); the
 * switch goes to mihomo's controller over its unix socket, like the app's
 * own selection.
 */
object CardNodes {
    data class Card(val group: String, val nodes: List<String>)

    fun file(ctx: Context) = File(CoreProtocol.runDir(ctx), "card.json")

    /**
     * The last node chosen on the card ({group, node}), for the app to save
     * as the user's choice: otherwise its stored choice would come back at
     * the next reload (review 0.7.5 #11).
     */
    fun pickFile(ctx: Context) = File(CoreProtocol.runDir(ctx), "card-pick.json")

    fun save(ctx: Context, group: String, nodes: List<String>) {
        val j = JSONObject().put("group", group).put("nodes", org.json.JSONArray(nodes))
        file(ctx).writeText(j.toString())
    }

    fun load(ctx: Context): Card? = runCatching {
        val j = JSONObject(file(ctx).readText())
        val a = j.getJSONArray("nodes")
        Card(j.getString("group"), List(a.length()) { a.getString(it) })
    }.getOrNull()

    /** The group's current choice, or null when the core does not answer. */
    fun now(ctx: Context, secret: String, group: String): String? =
        request(ctx, secret, "GET", "/proxies/" + enc(group), null)
            ?.let { runCatching { JSONObject(it).optString("now") }.getOrNull() }
            ?.takeIf { it.isNotEmpty() }

    /** Moves the card's group one node forward or back; returns the new node. */
    fun step(ctx: Context, secret: String, delta: Int): String? {
        val c = load(ctx) ?: return null
        if (c.nodes.isEmpty()) return null
        val cur = c.nodes.indexOf(now(ctx, secret, c.group))
        val i = if (cur < 0) (if (delta > 0) 0 else c.nodes.size - 1) else Math.floorMod(cur + delta, c.nodes.size)
        val name = c.nodes[i]
        val body = JSONObject().put("name", name).toString()
        if (request(ctx, secret, "PUT", "/proxies/" + enc(c.group), body) == null) return null
        runCatching { pickFile(ctx).writeText(JSONObject().put("group", c.group).put("node", name).toString()) }
        return name
    }

    private fun enc(s: String) = URLEncoder.encode(s, "UTF-8").replace("+", "%20")

    /** One HTTP/1.1 request on the controller socket; the body, or null on failure. */
    private fun request(ctx: Context, secret: String, method: String, path: String, json: String?): String? = runCatching {
        LocalSocket().use { s ->
            s.connect(LocalSocketAddress(CoreProtocol.controllerSocket(ctx).absolutePath, LocalSocketAddress.Namespace.FILESYSTEM))
            s.soTimeout = 3000
            val body = json?.toByteArray(Charsets.UTF_8)
            val head = StringBuilder()
                .append("$method $path HTTP/1.1\r\n")
                .append("Host: localhost\r\n")
                .append("Authorization: Bearer $secret\r\n")
                .append("Connection: close\r\n")
            if (body != null) head.append("Content-Type: application/json\r\nContent-Length: ${body.size}\r\n")
            head.append("\r\n")
            val out = s.outputStream
            out.write(head.toString().toByteArray(Charsets.UTF_8))
            if (body != null) out.write(body)
            out.flush()
            val raw = s.inputStream.readBytes()
            val split = indexOf(raw, "\r\n\r\n".toByteArray())
            if (split < 0) return@use null
            val headers = String(raw, 0, split, Charsets.UTF_8)
            val status = headers.lineSequence().first().split(' ').getOrNull(1)?.toIntOrNull() ?: 0
            if (status !in 200..299) return@use null
            var bytes = raw.copyOfRange(split + 4, raw.size)
            if (headers.lowercase().contains("transfer-encoding: chunked")) bytes = unchunk(bytes)
            String(bytes, Charsets.UTF_8)
        }
    }.getOrNull()

    private fun indexOf(a: ByteArray, pat: ByteArray): Int {
        outer@ for (i in 0..a.size - pat.size) {
            for (j in pat.indices) if (a[i + j] != pat[j]) continue@outer
            return i
        }
        return -1
    }

    private fun unchunk(b: ByteArray): ByteArray {
        val out = ByteArrayOutputStream()
        var p = 0
        while (p < b.size) {
            val eol = indexOf(b.copyOfRange(p, b.size), "\r\n".toByteArray())
            if (eol < 0) break
            val n = String(b, p, eol).trim().substringBefore(';').toIntOrNull(16) ?: break
            if (n == 0) break
            p += eol + 2
            if (p + n > b.size) break
            out.write(b, p, n)
            p += n + 2
        }
        return out.toByteArray()
    }
}

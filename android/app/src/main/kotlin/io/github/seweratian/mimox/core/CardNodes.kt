package io.github.seweratian.mimox.core

import android.content.Context
import android.net.LocalSocket
import android.net.LocalSocketAddress
import org.json.JSONArray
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
    data class Card(
        val profileId: Int,
        val version: Int,
        val group: String,
        val nodes: List<String>,
        val nodeIds: List<Int>,
    )

    data class Pick(
        val profileId: Int,
        val version: Int,
        val group: String,
        val node: String,
        val nodeId: Int?,
        val seq: Long,
    )

    fun file(ctx: Context) = File(CoreProtocol.runDir(ctx), "card.json")

    /**
     * The last node chosen on the card ({profileId, version, group, node,
     * nodeId, seq}), for the app to save as the user's choice: otherwise its
     * stored choice would come back at the next reload (review 0.7.5 #11).
     */
    fun pickFile(ctx: Context) = File(CoreProtocol.runDir(ctx), "card-pick.json")

    fun save(
        ctx: Context,
        profileId: Int,
        version: Int,
        group: String,
        nodes: List<String>,
        nodeIds: List<Int>,
    ) {
        val j = JSONObject()
            .put("profileId", profileId)
            .put("version", version)
            .put("group", group)
            .put("nodes", JSONArray(nodes))
            .put("nodeIds", JSONArray(nodeIds))
        file(ctx).writeText(j.toString())
    }

    fun load(ctx: Context): Card? = runCatching {
        val j = JSONObject(file(ctx).readText())
        val a = j.getJSONArray("nodes")
        val ids = j.optJSONArray("nodeIds")
        Card(
            profileId = j.optInt("profileId", -1),
            version = j.optInt("version", 0),
            group = j.getString("group"),
            nodes = List(a.length()) { a.getString(it) },
            nodeIds = if (ids != null && ids.length() == a.length()) {
                List(ids.length()) { ids.optInt(it, -1) }
            } else {
                List(a.length()) { -1 }
            },
        )
    }.getOrNull()

    fun peekPick(ctx: Context): Pick? = runCatching {
        val f = pickFile(ctx)
        if (!f.exists()) return@runCatching null
        val j = JSONObject(f.readText())
        val group = j.optString("group")
        val node = j.optString("node")
        if (group.isEmpty() || node.isEmpty()) return@runCatching null
        val nid = j.optInt("nodeId", -1)
        Pick(
            profileId = j.optInt("profileId", -1),
            version = j.optInt("version", 0),
            group = group,
            node = node,
            nodeId = if (nid > 0) nid else null,
            seq = j.optLong("seq", 0L),
        )
    }.getOrNull()

    /**
     * Clears the pending card pick. When [expectedSeq] is non-null, only clears
     * if the file still holds that exact pick (so a newer tap on the card while
     * the app was syncing is preserved).
     */
    fun ackPick(ctx: Context, expectedSeq: Long?) {
        runCatching {
            val f = pickFile(ctx)
            if (!f.exists()) return
            if (expectedSeq == null) {
                f.delete()
                return
            }
            val cur = peekPick(ctx)
            if (cur == null || cur.seq == expectedSeq) {
                f.delete()
            }
        }
    }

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
        return selectInCard(ctx, secret, c, i)
    }

    /** Switches the card's group directly to [targetName]; returns the new node or null. */
    fun select(ctx: Context, secret: String, targetName: String): String? {
        val c = load(ctx) ?: return null
        val i = c.nodes.indexOf(targetName)
        if (i < 0) return null
        return selectInCard(ctx, secret, c, i)
    }

    private fun selectInCard(ctx: Context, secret: String, c: Card, index: Int): String? {
        val name = c.nodes[index]
        val nodeId = c.nodeIds.getOrNull(index)?.takeIf { it > 0 }
        val body = JSONObject().put("name", name).toString()
        if (request(ctx, secret, "PUT", "/proxies/" + enc(c.group), body) == null) return null
        runCatching {
            val prevSeq = peekPick(ctx)?.seq ?: 0L
            val nextSeq = maxOf(System.currentTimeMillis(), prevSeq + 1L)
            val pick = JSONObject()
                .put("profileId", c.profileId)
                .put("version", c.version)
                .put("group", c.group)
                .put("node", name)
                .put("seq", nextSeq)
            if (nodeId != null) pick.put("nodeId", nodeId)
            val tmp = File(CoreProtocol.runDir(ctx), "card-pick.json.tmp")
            tmp.writeText(pick.toString())
            if (!tmp.renameTo(pickFile(ctx))) {
                pickFile(ctx).writeText(pick.toString())
                tmp.delete()
            }
        }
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

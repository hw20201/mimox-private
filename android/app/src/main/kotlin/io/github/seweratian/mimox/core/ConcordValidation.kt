package io.github.seweratian.mimox.core

import org.json.JSONArray
import org.json.JSONObject

/** Parse and validate the actual node definitions before the core can quarantine them. */
internal object ConcordValidation {
    fun validate(profile: JSONObject, rpc: (String, JSONObject) -> JSONObject): String? {
        val params = JSONObject().put("profile", profile)
        val parsed = rpc("config.validate", params)
        issueText(parsed)?.let { return it }
        val config = rpc("config.read", params).getJSONObject("config")
        val proxies = config.optJSONArray("proxies") ?: if (!config.has("proxies") || config.isNull("proxies")) {
            JSONArray()
        } else {
            return "Invalid Concord proxies response"
        }
        if (proxies.length() == 0) return null
        return issueText(rpc("validate.proxies", JSONObject().put("proxies", proxies)), indexed = true)
    }

    private fun issueText(result: JSONObject, indexed: Boolean = false): String? {
        val issues = result.optJSONArray("issues") ?: return "Invalid Concord validation response"
        if (issues.length() == 0) return null
        return (0 until issues.length()).joinToString("\n") { i ->
            val issue = issues.optJSONObject(i)
            val message = issue?.optString("message")?.takeIf { it.isNotBlank() }
                ?: "Concord rejected this configuration"
            if (indexed && issue != null && issue.has("index")) {
                "proxies[${issue.optInt("index")}]: $message"
            } else {
                message
            }
        }
    }
}

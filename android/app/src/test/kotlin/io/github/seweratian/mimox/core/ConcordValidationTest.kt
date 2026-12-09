package io.github.seweratian.mimox.core

import org.json.JSONArray
import org.json.JSONObject
import org.junit.Assert.assertEquals
import org.junit.Assert.assertNull
import org.junit.Assert.assertSame
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.RobolectricTestRunner
import org.robolectric.annotation.Config

@RunWith(RobolectricTestRunner::class)
@Config(manifest = Config.NONE, sdk = [28])
class ConcordValidationTest {
    private val profile = JSONObject().put("path", "/private/candidate.yaml")

    @Test
    fun parseIssuesAreReturnedBeforeReadingOrApplyingAnything() {
        val calls = mutableListOf<String>()
        val error = ConcordValidation.validate(profile) { method, _ ->
            calls += method
            JSONObject().put("issues", JSONArray().put(JSONObject().put("message", "bad syntax")))
        }
        assertEquals("bad syntax", error)
        assertEquals(listOf("config.validate"), calls)
    }

    @Test
    fun rawDefinitionsAreValidatedAndIndexedIssuesAreRejected() {
        val nodes = JSONArray().put(JSONObject().put("type", "unknown").put("name", "fixture"))
        val calls = mutableListOf<String>()
        val error = ConcordValidation.validate(profile) { method, params ->
            calls += method
            when (method) {
                "config.validate" -> JSONObject().put("issues", JSONArray())
                "config.read" -> {
                    assertSame(profile, params.getJSONObject("profile"))
                    JSONObject().put("config", JSONObject().put("proxies", nodes))
                }
                "validate.proxies" -> {
                    assertSame(nodes, params.getJSONArray("proxies"))
                    JSONObject().put("issues", JSONArray().put(JSONObject().put("index", 0).put("message", "unsupported type")))
                }
                else -> error("Unexpected mutation: $method")
            }
        }
        assertEquals("proxies[0]: unsupported type", error)
        assertEquals(listOf("config.validate", "config.read", "validate.proxies"), calls)
    }

    @Test
    fun supportedDefinitionsPassWithoutStartingOrApplyingTheEngine() {
        assertNull(ConcordValidation.validate(profile) { method, _ ->
            when (method) {
                "config.validate", "validate.proxies" -> JSONObject().put("issues", JSONArray())
                "config.read" -> JSONObject().put("config", JSONObject().put("proxies", JSONArray().put(JSONObject().put("type", "nowhere"))))
                else -> error("Unexpected mutation: $method")
            }
        })
    }

    @Test
    fun malformedValidationReceiptFailsClosed() {
        for (receipt in listOf(JSONObject(), JSONObject().put("issues", "bad schema"))) {
            assertEquals("Invalid Concord validation response", ConcordValidation.validate(profile) { _, _ -> receipt })
        }
    }

    @Test
    fun malformedProxyListFailsClosed() {
        assertEquals("Invalid Concord proxies response", ConcordValidation.validate(profile) { method, _ ->
            if (method == "config.validate") JSONObject().put("issues", JSONArray())
            else JSONObject().put("config", JSONObject().put("proxies", "bad schema"))
        })
    }

    @Test
    fun emptyProxyProfilesDoNotCallNodeValidation() {
        val calls = mutableListOf<String>()
        assertNull(ConcordValidation.validate(profile) { method, _ ->
            calls += method
            if (method == "config.validate") JSONObject().put("issues", JSONArray())
            else JSONObject().put("config", JSONObject())
        })
        assertEquals(listOf("config.validate", "config.read"), calls)
    }
}

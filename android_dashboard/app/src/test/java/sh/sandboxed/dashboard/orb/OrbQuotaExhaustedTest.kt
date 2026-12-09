package sh.sandboxed.dashboard.orb

import androidx.compose.ui.graphics.vector.PathParser
import org.junit.Assert.assertEquals
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertTrue
import org.junit.Test

class OrbQuotaExhaustedTest {
    @Test
    fun statusMatchesSharedFixture() {
        val cases = OrbJSON.dictList(OrbSpec.dict("fixtures/quota-exhausted.json")["cases"])
        check(cases.isNotEmpty())
        for (c in cases) {
            val windows = OrbJSON.dictList(c["windows"]).map { OrbQuotaWindow(it["label"] as String, (it["used"] as Number).toDouble()) }
            @Suppress("UNCHECKED_CAST")
            val expected = (c["expected"] as? Map<String, Any?>)?.let { e ->
                OrbQuotaStatus(OrbQuotaLevel.values().first { it.wire == e["level"] }, e["label"] as String, e["accountWide"] as Boolean)
            }
            assertEquals(c["name"] as String, expected, quotaStatus(windows))
        }
    }

    @Test
    fun levelMatchesSharedFixture() {
        val cases = OrbJSON.dictList(OrbSpec.dict("fixtures/quota-level.json")["cases"])
        check(cases.isNotEmpty())
        for (c in cases) {
            val level = OrbQuotaLevel.of((c["used"] as? Number)?.toDouble(), c["hasReset"] as? Boolean ?: false)
            assertEquals(c["name"] as String, c["expected"] as String, level.wire)
        }
    }

    @Test
    fun antigravityResetWithoutFigureIsSpent() {
        val detail: OrbDict = mapOf("antigravity_windows" to listOf(mapOf("label" to "Gemini · 5h", "reset_at" to 2_000_000_000.0)))
        assertEquals(listOf(OrbQuotaWindow("Gemini · 5h", 1.0, QuotaReset.At(2_000_000_000_000L))), providerQuotaWindows(detail))
    }

    @Test
    fun eachQuotaWindowHasItsOwnReset() {
        val detail: OrbDict = mapOf(
            "unified_5h_utilization" to 0.6,
            "unified_5h_reset" to "2033-05-18T03:33:20Z",
            "unified_7d_utilization" to 0.85,
            "unified_7d_reset" to "2h 5m",
            "xai_credit_used_percent" to 3,
            "xai_credit_reset" to "invalid",
            "anthropic_model_windows" to listOf(mapOf("label" to "Fable · Weekly", "used_percent" to 22, "reset_at" to 2_000_003_600))
        )
        assertEquals(listOf(
            OrbQuotaWindow("5h", 0.6, QuotaReset.At(2_000_000_000_000L)),
            OrbQuotaWindow("Weekly", 0.85, QuotaReset.In("2h 5m")),
            OrbQuotaWindow("Credits", 0.03),
            OrbQuotaWindow("Fable · Weekly", 0.22, QuotaReset.At(2_000_003_600_000L))
        ), providerQuotaWindows(detail))
    }

    @Test
    fun codexWindowLabelsUseDurationAndDisambiguateEqualWindows() {
        val standard: OrbDict = mapOf(
            "codex_primary_used_percent" to 25.0,
            "codex_primary_window_minutes" to 300.0,
            "codex_secondary_used_percent" to 50.0,
            "codex_secondary_window_minutes" to 10080.0
        )
        assertEquals(listOf(OrbQuotaWindow("5h", 0.25), OrbQuotaWindow("Weekly", 0.50)), providerQuotaWindows(standard))

        val promax: OrbDict = mapOf(
            "codex_plan_type" to "promax",
            "codex_primary_used_percent" to 12.0,
            "codex_primary_window_minutes" to 10080.0,
            "codex_secondary_used_percent" to 68.0,
            "codex_secondary_window_minutes" to 10080.0
        )
        assertEquals(listOf(OrbQuotaWindow("Weekly", 0.12), OrbQuotaWindow("Weekly (secondary)", 0.68)), providerQuotaWindows(promax))

        val named: OrbDict = mapOf(
            "codex_plan_type" to "promax",
            "codex_primary_used_percent" to 12.0,
            "codex_primary_window_minutes" to 10080.0,
            "codex_primary_window_label" to "General",
            "codex_secondary_used_percent" to 68.0,
            "codex_secondary_window_minutes" to 10080.0,
            "codex_secondary_window_label" to "Codex"
        )
        assertEquals(listOf(OrbQuotaWindow("General", 0.12), OrbQuotaWindow("Codex", 0.68)), providerQuotaWindows(named))
    }

    @Test
    fun subscriptionResetsMatchSharedFixture() {
        val spec = OrbSpec.dict("fixtures/subscription-resets.json")
        val supportsCases = OrbJSON.dictList(spec["supports_cases"])
        check(supportsCases.isNotEmpty())
        for (c in supportsCases) {
            val name = c["name"] as String
            val provider = OrbJSON.dict(c["provider"])
            assertEquals(name, c["expected"] as Boolean, supportsSubscriptionReset(provider))
        }
        val summaryCases = OrbJSON.dictList(spec["summary_cases"])
        check(summaryCases.isNotEmpty())
        for (c in summaryCases) {
            val name = c["name"] as String
            val nowSec = (c["nowSec"] as Number).toDouble()
            val usage = OrbJSON.dict(c["usage"])
            val got = subscriptionResetSummary(usage, nowSec)
            val expected = OrbJSON.dict(c["expected"])
            if (expected == null) {
                assertEquals(name, null, got)
            } else {
                check(got != null) { "Expected non-null summary for $name" }
                assertEquals(name, (expected["availableCount"] as Number).toInt(), got.availableCount)
                assertEquals(name, expected["usableNow"] as Boolean, got.usableNow)
                assertEquals(name, expected["badge"] as String, got.badge)
                assertEquals(name, expected["detail"] as String, got.detail)
            }
        }
    }

    @Test
    fun providerLogosMatchSharedFixture() {
        val cases = OrbJSON.dictList(OrbSpec.dict("fixtures/provider-logos.json")["cases"])
        check(cases.isNotEmpty())
        for (c in cases) {
            val name = c["name"] as String
            val type = c["type"] as String
            val providerName = (c["providerName"] as? String) ?: ""
            val expected = c["expected"] as? String
            val got = resolveProviderBrandKey(type, providerName)
            assertEquals(name, expected, got)
            if (expected != null) {
                val paths = providerVectorPaths[expected]
                assertNotNull("Missing vector path for $expected ($name)", paths)
                assertTrue("Empty vector path list for $expected", paths!!.isNotEmpty())
                for (pathStr in paths) {
                    val nodes = PathParser().parsePathString(pathStr).toNodes()
                    assertTrue("Parsed zero path nodes for $expected", nodes.isNotEmpty())
                }
            }
        }
    }
}

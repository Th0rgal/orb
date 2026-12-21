package sh.sandboxed.dashboard.orb

import org.junit.After
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

class OrbDemoModeTest {

    @After
    fun tearDown() {
        OrbDemoMode.activePreset = null
    }

    @Test
    fun parsesPresets() {
        assertEquals(OrbDemoPreset.SHOWCASE, OrbDemoPreset.parse("showcase"))
        assertEquals(OrbDemoPreset.SHOWCASE, OrbDemoPreset.parse("  SHOWCASE  "))
        assertEquals(OrbDemoPreset.STRESS, OrbDemoPreset.parse("stress"))
        assertEquals(OrbDemoPreset.STRESS, OrbDemoPreset.parse("Stress"))
        assertNull(OrbDemoPreset.parse(null))
        assertNull(OrbDemoPreset.parse(""))
        assertNull(OrbDemoPreset.parse("   "))
        assertNull(OrbDemoPreset.parse("unknown"))
    }

    @Test
    fun parsesDeepLinksAndLaunchExtraPrecedence() {
        assertEquals(OrbDemoPreset.SHOWCASE, OrbDemoMode.parseDeepLink("orb://home?demo=1&preset=showcase"))
        assertEquals(OrbDemoPreset.STRESS, OrbDemoMode.parseDeepLink("orb://inbox?demo=1&preset=stress"))
        assertEquals(OrbDemoPreset.STRESS, OrbDemoMode.parseDeepLink("sandboxed://open?demo=stress"))
        assertEquals(OrbDemoPreset.SHOWCASE, OrbDemoMode.parseDeepLink("orb://home?demo=true"))
        assertNull(OrbDemoMode.parseDeepLink("orb://inbox"))
        assertNull(OrbDemoMode.parseDeepLink("orb://home?preset=showcase"))
        assertNull(OrbDemoMode.parseDeepLink("orb://bad uri"))
        assertNull(OrbDemoMode.parseDeepLink(null))

        assertEquals(
            OrbDemoPreset.STRESS,
            OrbDemoMode.resolvePreset("stress", "orb://home?demo=1&preset=showcase")
        )
        assertEquals(
            OrbDemoPreset.SHOWCASE,
            OrbDemoMode.resolvePreset(null, "orb://home?demo=1&preset=showcase")
        )
        assertEquals(
            OrbDemoPreset.SHOWCASE,
            OrbDemoMode.resolvePreset("invalid", "orb://home?demo=1&preset=showcase")
        )
        assertNull(OrbDemoMode.resolvePreset(null, "orb://inbox"))
    }

    @Test
    fun showcaseFixturesAreDeterministicAndComplete() {
        val first = OrbDemoFixtures.create(OrbDemoPreset.SHOWCASE)
        val second = OrbDemoFixtures.create(OrbDemoPreset.SHOWCASE)
        assertEquals(first, second)

        val projectColors = first.projects.associate {
            OrbJSON.str(it, "title")!! to OrbJSON.str(it, "color")!!
        }
        assertEquals(
            mapOf(
                "Verity" to "purple",
                "LeanUI" to "blue",
                "Core" to "green",
                "Paloma" to "amber",
            ),
            projectColors
        )
        for (color in projectColors.values) {
            assertTrue("Expected OrbProjectAppearance to resolve color '$color'", OrbProjectAppearance.wireNameToHex(color).isNotEmpty())
        }

        val verityEvents = first.eventsByMission[OrbDemoFixtures.SHOWCASE_MISSION_ID].orEmpty()
        assertEquals(4, verityEvents.count { OrbJSON.str(it, "event_type") == "tool_call" })
        assertEquals(4, verityEvents.count { OrbJSON.str(it, "event_type") == "tool_result" })
        val reply = verityEvents.lastOrNull { OrbJSON.str(it, "event_type") == "assistant_message" }
        assertNotNull(reply)
        val replyContent = OrbJSON.str(reply, "content").orEmpty()
        assertTrue(replyContent.contains("```lean"))
        assertTrue(replyContent.contains("theorem transfer_preserves_total_supply"))
        assertTrue(replyContent.contains("```diff"))
        assertTrue(replyContent.contains("assertTotalSupplyConserved"))

        val queued = first.queuedByMission[OrbDemoFixtures.SHOWCASE_MISSION_ID].orEmpty()
        assertEquals(1, queued.size)
        assertTrue(OrbJSON.str(queued.first(), "content").orEmpty().contains("mint/burn"))

        assertEquals(5, first.providers.size)
        assertEquals(5, first.providerUsage.size)
        assertEquals(34, OrbJSON.int(first.providerUsage["prov-anthropic-opus"], "unified_5h_utilization"))
        assertEquals(42, OrbJSON.int(first.providerUsage["prov-openai-astra"], "codex_primary_used_percent"))
        assertEquals(104, OrbJSON.int(first.providerUsage["prov-spark-gpu"], "requests_remaining"))

        assertEquals(1, first.approvalQueue.size)
        assertEquals(7, OrbJSON.int(first.inboxDigests["demo-core-approval"], "schemaVersion"))
        assertEquals(7, OrbJSON.int(first.inboxDigests[OrbDemoFixtures.SHOWCASE_MISSION_ID], "schemaVersion"))
    }

    @Test
    fun stressFixturesIncludeLongTranscriptDuplicateErrorsAndQueuedImage() {
        val first = OrbDemoFixtures.create(OrbDemoPreset.STRESS)
        val second = OrbDemoFixtures.create(OrbDemoPreset.STRESS)
        assertEquals(first, second)
        assertEquals(OrbDemoFixtures.STRESS_MISSION_ID, first.defaultMissionId)

        val events = first.eventsByMission[OrbDemoFixtures.STRESS_MISSION_ID].orEmpty()
        assertEquals(40, events.count { OrbJSON.str(it, "event_type") == "user_message" })
        assertEquals(40, events.count { OrbJSON.str(it, "event_type") == "assistant_message" })
        val errors = events.filter { OrbJSON.str(it, "event_type") == "error" }
        assertEquals(2, errors.size)
        assertEquals(OrbJSON.str(errors[0], "content"), OrbJSON.str(errors[1], "content"))

        val queued = first.queuedByMission[OrbDemoFixtures.STRESS_MISSION_ID].orEmpty()
        assertEquals(1, queued.size)
        assertTrue(OrbJSON.str(queued.first(), "content").orEmpty().contains("data:image/png;base64,"))
    }

    @Test
    fun offlineRouterServesCoreEndpoints() {
        val bundle = OrbDemoFixtures.create(OrbDemoPreset.SHOWCASE)

        val health = OrbJSON.dict(bundle.route("GET", "/api/health"))
        assertEquals("ok", OrbJSON.str(health, "status"))
        assertEquals(true, OrbJSON.bool(health, "demo"))

        val projects = OrbJSON.dictList(OrbJSON.dict(bundle.route("GET", "/api/projects"))?.get("projects"))
        assertEquals(4, projects.size)

        val open = OrbJSON.dict(bundle.route("GET", "/api/control/missions/${OrbDemoFixtures.SHOWCASE_MISSION_ID}/open?limit=150"))
        assertEquals(1, OrbJSON.int(open, "protocol"))
        assertEquals(10, OrbJSON.dictList(open?.get("events")).size)

        val usage = OrbJSON.dict(OrbJSON.dict(bundle.route("GET", "/api/ai/providers/usage"))?.get("entries"))
        assertEquals(5, usage?.size)

        val queue = OrbJSON.dict(bundle.route("GET", "/api/control/queue?mission_id=${OrbDemoFixtures.SHOWCASE_MISSION_ID}"))
        assertEquals(1, OrbJSON.dictList(queue?.get("items")).size)

        val telemetry = OrbJSON.dict(bundle.route("GET", "/api/telemetry/status"))
        assertEquals(false, OrbJSON.bool(telemetry, "active"))

        val send = OrbJSON.dict(bundle.route("POST", "/api/control/message", mapOf("idempotency_key" to "k-1")))
        assertEquals("k-1", OrbJSON.str(send, "id"))
        assertEquals(true, OrbJSON.bool(send, "demo"))
    }

    @Test
    fun demoModeBlocksDiskAndKeychainMutations() {
        OrbDemoMode.activePreset = OrbDemoPreset.SHOWCASE
        assertTrue(OrbDemoMode.isActive)

        assertNull(OrbDisk.read("missions"))
        val wrote = OrbDisk.writeScoped(
            key = "demo_guard_test",
            value = listOf(mapOf("id" to "should-not-write")),
            account = "real-account"
        ) { true }
        assertFalse(wrote)

        // Safe no-op even when OrbKeychain is initialized or uninitialized.
        OrbKeychain.write("md.thomas.orb.core", "https://real.example", "should-not-persist")
        assertNull(OrbDisk.read("demo_guard_test"))
    }
}

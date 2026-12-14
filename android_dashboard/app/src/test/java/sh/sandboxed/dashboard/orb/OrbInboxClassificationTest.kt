package sh.sandboxed.dashboard.orb

import org.junit.Assert.assertEquals
import org.junit.Assert.assertTrue
import org.junit.Test

/** Mirrors orb/tests/inboxClassification.test.ts against the same shared fixture. */
class OrbInboxClassificationTest {
    @Test fun focusResolvesToWorkingHeadInsteadOfOldCard() {
        val cases = OrbJSON.dictList(OrbSpec.dict("fixtures/confirmed-lineage.json")["cases"])
        val rows = OrbJSON.dictList(cases.first()["missions"]).map { OrbRow(it) }
        val index = checkNotNull(OrbMissionTree.linkedSnapshotIndex(rows))
        val working = rows.filter { it.str("status") == "active" }
        assertEquals("c", inboxFocusId("a", emptyList(), working, index))
        assertEquals("c", inboxFocusId("a", listOf("a"), working, index))
    }

    @Test fun focusUsesVisibleSectionsAndOptionalWorkingBlock() {
        val needs = listOf("n1", "n2")
        val finished = listOf("f1", "f2")
        assertEquals(2, inboxFocusIndex("n1", needs, finished, false))
        assertEquals(4, inboxFocusIndex("n2", needs, finished, true))
        assertEquals(3, inboxFocusIndex("f2", emptyList(), finished, false))
        assertEquals(5, inboxFocusIndex("f1", needs, finished, false))
        assertEquals(7, inboxFocusIndex("f2", needs, finished, true))
        assertEquals(null, inboxFocusIndex("filtered", needs, finished, true))
    }

    @Test fun classificationMatchesSharedFixture() {
        val spec = OrbSpec.dict("fixtures/inbox-classification.json")
        val cases = OrbJSON.dictList(spec["classification"])
        assertTrue(cases.isNotEmpty())
        for (c in cases) {
            val got = OrbInboxModel.sectionFor(c["status"] as String, c["interaction"] as Boolean, c["summary"] as String)
            assertEquals(c["name"] as String, c["expected"], got)
        }
    }

    @Test fun sparkFlashPresetIsSelectableAndDefaultStaysSmart() {
        assertTrue(OrbInboxSettings.modelPresets.any { it.id == "spark/qwen3.8-flash-next" })
        assertEquals("builtin/smart", OrbInboxSettings.DEFAULT_MODEL)
    }
}

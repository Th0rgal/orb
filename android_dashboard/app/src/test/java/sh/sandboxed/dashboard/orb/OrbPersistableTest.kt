package sh.sandboxed.dashboard.orb

import org.junit.Assert.assertEquals
import org.junit.Assert.assertSame
import org.junit.Test

/** shared/orb-spec/fixtures/persistable-missions.json: client-made rows never reach disk
 * (docs/specs/client-persistence.md), same cases as desktop and iOS. */
class OrbPersistableTest {
    private val fixture = OrbSpec.dict("fixtures/persistable-missions.json")

    @Test
    fun optimisticPrefixMatchesSharedSpec() {
        assertEquals(fixture["optimistic_prefix"], OrbPersistable.OPTIMISTIC_MISSION_PREFIX)
    }

    @Test
    fun persistableMissionRowsMatchesSharedSpec() {
        val cases = OrbJSON.dictList(fixture["cases"])
        check(cases.isNotEmpty())
        for (c in cases) {
            val rows = OrbJSON.dictList(c["rows"])
            val kept = OrbPersistable.persistableMissionRows(rows).map { it["id"] }
            assertEquals(c["name"].toString(), c["persisted"], kept)
        }
    }

    @Test
    fun unchangedListIsReturnedAsIs() {
        val rows = listOf(mapOf("id" to "m-1"))
        assertSame(rows, OrbPersistable.persistableMissionRows(rows))
    }

    /** The disk choke point filters both shapes a mission list is saved in. */
    @Test
    fun diskPayloadDropsClientRows() {
        val list = listOf(mapOf("id" to "pending:launch-1", "status" to "pending"), mapOf("id" to "m-1", "status" to "active"))
        assertEquals(listOf("m-1"), OrbJSON.dictList(OrbPersistable.persistablePayload(list)).map { it["id"] })
        val answer = mapOf("missions" to list, "next_cursor" to "c")
        val filtered = OrbJSON.dict(OrbPersistable.persistablePayload(answer))!!
        assertEquals(listOf("m-1"), OrbJSON.dictList(filtered["missions"]).map { it["id"] })
        assertEquals("c", filtered["next_cursor"])
        assertEquals("draft text", OrbPersistable.persistablePayload("draft text"))
    }

    /** End to end through OrbDisk: a caller that saves a placeholder gets it back without it. */
    @Test
    fun orbDiskNeverStoresAPlaceholder() {
        OrbDisk.setAccountScope("https://persistable.test", "t")
        val list = listOf(mapOf("id" to "pending:launch-2"), mapOf("id" to "m-2", "orb_placeholder" to false))
        OrbDisk.write("missions", list)
        assertEquals(listOf("m-2"), OrbJSON.dictList(OrbDisk.read("missions")).map { it["id"] })
        OrbDisk.clearCurrentScope()
    }
}

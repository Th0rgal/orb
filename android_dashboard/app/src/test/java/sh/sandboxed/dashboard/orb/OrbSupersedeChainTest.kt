package sh.sandboxed.dashboard.orb

import org.junit.Assert.assertEquals
import org.junit.Before
import org.junit.Test

/** shared/orb-spec/fixtures/supersede-chain.json (F3, orb/docs/specs/sidebar-hierarchy.md): a harness
 * transfer chain is one project row, the same cases as desktop and orb-locald. */
class OrbSupersedeChainTest {
    private val fixture = OrbSpec.dict("fixtures/supersede-chain.json")

    @Before
    fun clearHierarchy() = OrbMissionTree.resetHierarchy()

    /** The project tree as `OrbProjects` builds it: link chains, hide archived/superseded rows, nest with every known row. */
    private fun projectTree(rows: List<OrbRow>): List<Triple<String, Int, Boolean>> {
        val chained = OrbMissionTree.linkSupersedeChains(rows)
        val byId = chained.associateBy { it.id }
        val visible = OrbMissionTree.treeRows(chained) { !OrbMissionTree.isArchived(it) && !OrbMissionTree.isSupersededInTree(it, byId) }
        val out = mutableListOf<Triple<String, Int, Boolean>>()
        fun walk(node: OrbNestedMission, depth: Int) {
            out.add(Triple(node.id, depth, node.version))
            node.children.forEach { walk(it, depth + 1) }
        }
        OrbMissionTree.nest(visible, known = chained).forEach { walk(it, 0) }
        return out
    }

    @Test
    fun confirmedLineageRequiresACompleteNonConflictingDecision() {
        val cases = OrbJSON.dictList(OrbSpec.dict("fixtures/confirmed-lineage.json")["cases"])
        check(cases.isNotEmpty())
        for (c in cases) {
            val rows = OrbJSON.dictList(c["missions"]).map { OrbRow(it) }
            val byId = rows.associateBy { it.id }
            assertEquals(c["name"].toString(), c["expected"], OrbMissionTree.latestVersionId("a") { byId[it] })
            assertEquals(c["name"].toString(), c["expected"], OrbMissionTree.latestVersion(rows.first(), rows).id)
            val worker = OrbRow("worker", mapOf("parent_mission_id" to "a"))
            val linked = OrbMissionTree.linkSupersedeChains(listOf(worker), rows).single()
            assertEquals(c["name"].toString(), c["expected"], linked.str("parent_mission_id"))
        }
    }

    @Test
    fun overlappingPagesUseFreshestLineageFacts() {
        val cases = OrbJSON.dictList(OrbSpec.dict("fixtures/confirmed-lineage.json")["cases"])
        val rows = OrbJSON.dictList(cases.first()["missions"]).map { OrbRow(it) }
        val worker = OrbRow("worker", mapOf("parent_mission_id" to "a"))
        for (fields in listOf(mapOf("state_revision" to 2), mapOf("state_revision" to 99, "run_generation" to 1))) {
            val stale = OrbRow("b", rows[1].raw + fields)
            for (known in listOf(rows + stale, listOf(stale) + rows)) {
                assertEquals("c", OrbMissionTree.latestVersion(rows.first(), known).id)
                val linked = OrbMissionTree.linkSupersedeChains(listOf(worker), known).single()
                assertEquals("c", linked.str("parent_mission_id"))
            }
        }
    }

    @Test
    fun supersedeChainIsOneRow() {
        val cases = OrbJSON.dictList(fixture["cases"])
        check(cases.isNotEmpty())
        for (c in cases) {
            OrbMissionTree.resetHierarchy()
            val name = c["name"].toString()
            val rows = OrbJSON.dictList(c["missions"]).map { OrbRow(it) }
            val expected = (c["expected"] as List<*>).map { e ->
                val t = e as List<*>
                Triple(t[0] as String, (t[1] as Number).toInt(), t[2] as Boolean)
            }
            assertEquals(name, expected, projectTree(rows))
            val byId = rows.associateBy { it.id }
            for (pair in c["open"] as List<*>) {
                val (id, head) = (pair as List<*>).map { it as String }
                assertEquals("$name open $id", head, OrbMissionTree.latestVersionId(id) { byId[it] })
                byId[id]?.let { row ->
                    assertEquals("$name latestVersion $id", head, OrbMissionTree.latestVersion(row, rows).id)
                }
            }
        }
    }
}

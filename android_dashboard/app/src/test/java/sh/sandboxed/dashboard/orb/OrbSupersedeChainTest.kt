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
    fun linkedInboxRowsAndFocusUseTheSameHeadEvenWithoutDuplicates() {
        val cases = OrbJSON.dictList(OrbSpec.dict("fixtures/confirmed-lineage.json")["cases"])
        val rows = OrbJSON.dictList(cases.first()["missions"]).map { OrbRow(it) }
        val worker = OrbRow("worker", mapOf("parent_mission_id" to "a"))
        val index = checkNotNull(OrbMissionTree.linkedSnapshotIndex(rows + worker))
        assertEquals(rows.size + 1, index.size)
        assertEquals("c", index.getValue("worker").str("parent_mission_id"))
        assertEquals("c", OrbMissionTree.focusId("a", listOf("a", "c"), index))
        assertEquals("a", OrbMissionTree.focusId("a", listOf("a"), index))
        assertEquals("a", OrbMissionTree.focusId("a", listOf("ab", "a", "c"), null))
        assertEquals("ab", OrbMissionTree.focusId("a", listOf("ab", "ab"), null))
        org.junit.Assert.assertNull(OrbMissionTree.focusId("a", listOf("ab", "ac"), null))
    }

    @Test
    fun newerGlobalMoveLeavesBothProjectPageAndFolderActions() {
        val old = OrbRow("m", mapOf("project" to "a", "folder" to "same", "run_generation" to 1, "placement_revision" to 1))
        val moved = OrbRow("m", mapOf("project" to "b", "folder" to "same", "run_generation" to 2, "placement_revision" to 2))
        OrbMissionTree.observe(old)
        val page = checkNotNull(OrbMissionTree.projectSnapshotIndex(listOf(old, moved), "a"))
        assertEquals(emptySet<String>(), page.keys)
        assertEquals(0, OrbMissionTree.planVirtualFolderMigration(page.values.toList(), "same", "renamed").size)
        assertEquals("b", OrbMissionTree.effectiveProject(old))
    }

    @Test
    fun placementFencesMatchSnapshotIntegerRange() {
        val cases = listOf(-1 to 0L, 1.5 to 0L, 9_007_199_254_740_992L to 0L,
            9_007_199_254_740_991L to 9_007_199_254_740_991L, 4.0 to 4L)
        for ((value, expected) in cases) {
            val observed = "observed-$value"
            val ack = "ack-$value"
            OrbMissionTree.observe(OrbRow(observed, mapOf("project" to "a", "placement_revision" to value)))
            OrbMissionTree.commitIncomingPlacementEvent(mapOf("moves" to listOf(
                mapOf("mission_id" to ack, "project" to "b", "placement_revision" to value)
            )))
            assertEquals(expected, OrbMissionTree.placementOf(observed)?.revision)
            assertEquals(expected, OrbMissionTree.placementOf(ack)?.revision ?: 0L)
        }
    }

    @Test
    fun projectPagesAdmitBeforeFiltering() {
        val old = OrbRow("a", mapOf("status" to "completed", "run_generation" to 1, "state_revision" to 90))
        val current = OrbRow("a", mapOf("status" to "active", "run_generation" to 2, "state_revision" to 1))
        for ((history, live) in listOf(old to current, current to old)) {
            val (page, beyond) = OrbMissionTree.projectPageRows(listOf(history), listOf(live))
            org.junit.Assert.assertSame(current, page.single())
            assertEquals(0, beyond.size)
        }
        val ended = OrbRow("a", mapOf("status" to "completed", "run_generation" to 3))
        assertEquals(0, OrbMissionTree.openBeyondPage(emptyList(), listOf(current, ended)).size)
        for (invalid in listOf(-1, 1.5, 9_007_199_254_740_992L)) {
            val row = OrbRow("a", mapOf("run_generation" to invalid, "state_revision" to 2))
            org.junit.Assert.assertSame(row, OrbMissionTree.projectPageRows(listOf(current), listOf(row)).first.single())
        }
    }

    @Test
    fun sharedSnapshotAdmission() {
        val cases = OrbJSON.dictList(OrbSpec.dict("fixtures/snapshot-admission.json")["cases"])
        check(cases.isNotEmpty())
        for ((i, c) in cases.withIndex()) {
            val prev = OrbRow("a", checkNotNull(OrbJSON.dict(c["prev"])))
            val incoming = OrbRow("a", checkNotNull(OrbJSON.dict(c["incoming"])))
            val byId = OrbMissionTree.snapshotIndex(listOf(incoming), listOf(prev))
            val expected = if (c["admitted"] == true) incoming else prev
            org.junit.Assert.assertSame("snapshot case $i", expected, byId?.get("a"))
        }
    }

    @Test
    fun unavailableSnapshotKernelDisablesAmbiguousNavigation() {
        val original = OrbRow("a", mapOf("state_revision" to 1))
        val next = OrbRow("a", mapOf("state_revision" to 2))
        val rows = listOf(original, next)
        for (admission in listOf(
            OrbMissionTree.SnapshotAdmission({ false }) { _, _, _ -> error("unloaded JNI was called") },
            OrbMissionTree.SnapshotAdmission({ true }) { _, _, _ -> throw UnsatisfiedLinkError("missing symbol") }
        )) {
            val index = OrbMissionTree.linkedSnapshotIndex(rows, admission)
            org.junit.Assert.assertNull(index)
            for (row in rows) org.junit.Assert.assertSame(row, OrbMissionTree.latestFromIndex(row, index))
            assertEquals(mapOf("a" to original), OrbMissionTree.linkedSnapshotIndex(listOf(original), admission))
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

package sh.sandboxed.dashboard.orb

import org.junit.After
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Before
import org.junit.Test
import kotlinx.coroutines.runBlocking

/** OrbReadCache has no TTL: entries live until replaced, cleared, or the account scope changes. */
class OrbReadCacheTest {
    private val key = "test_rows_${System.nanoTime()}"

    @Before
    fun setUp() {
        OrbDisk.setAccountScope("https://test.invalid", "token-${System.nanoTime()}")
        OrbReadCache.clearMemory()
    }

    @After
    fun tearDown() {
        OrbDisk.clearCurrentScope()
        OrbReadCache.clearMemory()
    }

    @Test
    fun memoryOnlyRowsAreGoneAfterClear() {
        OrbReadCache.saveRowsMemoryOnly(key, listOf(OrbRow(mapOf("id" to "a"))))
        assertTrue(OrbReadCache.hasRowsInMemory(key))
        assertEquals(listOf("a"), OrbReadCache.loadRows(key).map { it.id })
        OrbReadCache.clearMemory()
        assertFalse(OrbReadCache.hasRowsInMemory(key))
        assertTrue(OrbReadCache.loadRows(key).isEmpty())
    }

    @Test
    fun diskBackedRowsSurviveMemoryClear() {
        OrbDisk.write(key, listOf(mapOf("id" to "d1"), mapOf("id" to "d2")))
        assertEquals(listOf("d1", "d2"), OrbReadCache.loadRows(key).map { it.id })
        assertTrue(OrbReadCache.hasRowsInMemory(key))
    }

    @Test
    fun memoryWinsOverDiskUntilInvalidated() {
        OrbDisk.write(key, listOf(mapOf("id" to "disk")))
        OrbReadCache.saveRowsMemoryOnly(key, listOf(OrbRow(mapOf("id" to "mem"))))
        assertEquals("mem", OrbReadCache.loadRows(key).single().id)
        OrbReadCache.clearMemory()
        assertEquals("disk", OrbReadCache.loadRows(key).single().id)
    }

    @Test
    fun accountScopeIsolatesDiskEntries() {
        OrbDisk.write(key, mapOf("v" to 1))
        OrbDisk.setAccountScope("https://other.invalid", "other")
        assertNull(OrbReadCache.loadDict(key))
    }

    @Test
    fun clearCurrentScopeInvalidatesDisk() {
        OrbDisk.write(key, mapOf("v" to 1))
        OrbDisk.clearCurrentScope()
        assertNull(OrbDisk.read(key))
    }

    @Test
    fun navigationReadsDiskOnlyAsynchronously() = runBlocking {
        val rows = listOf(mapOf("id" to "old-answer", "content" to "Saved answer"))
        OrbDisk.write(key, rows)
        assertTrue(OrbReadCache.readMemoryRows(key).isEmpty())
        assertEquals("old-answer", OrbReadCache.loadRowsAsync(key).single().id)
        assertEquals("old-answer", OrbReadCache.readMemoryRows(key).single().id)
    }

    @Test
    fun globalSubsetCannotReplaceCompleteProjectCacheAfterMemoryClear() {
        val projectKey = "project_missions_$key"
        val complete = (1..100).map { mapOf("id" to "mission-$it") }
        OrbDisk.write(projectKey, complete)
        OrbReadCache.clearMemory()
        OrbReadCache.seedProjectRows(key, listOf(OrbRow(mapOf("id" to "mission-100", "status" to "completed"))), fresh = true)
        assertEquals(100, OrbReadCache.loadRows(projectKey).size)
        assertEquals("mission-1", OrbReadCache.loadRows(projectKey).first().id)
        assertEquals("completed", OrbReadCache.loadRows(projectKey).last().str("status"))
    }

    @Test
    fun globalSubsetSeedsProjectWhenNoFullCacheExists() {
        OrbReadCache.seedProjectRows(key, listOf(OrbRow(mapOf("id" to "recent"))))
        assertEquals("recent", OrbReadCache.readMemoryRows("project_missions_$key").single().id)
    }

    @Test
    fun diskPrunePreservesNonReadCacheStateAndEvictsOldestReadCacheOnly() {
        assertFalse(OrbDisk.isPrunableReadCacheKey("draft_m1"))
        assertFalse(OrbDisk.isPrunableReadCacheKey("pending_m1"))
        assertFalse(OrbDisk.isPrunableReadCacheKey("projects"))
        assertFalse(OrbDisk.isPrunableReadCacheKey("missions"))
        assertTrue(OrbDisk.isPrunableReadCacheKey("mission_events_m1"))
        assertTrue(OrbDisk.isPrunableReadCacheKey("mission_msgs_m1"))

        OrbDisk.write("draft_m1", mapOf("text" to "unsent draft"))
        OrbDisk.write("projects", listOf(mapOf("slug" to "orb")))
        OrbDisk.write("mission_events_old", listOf(mapOf("id" to "e-old")))
        Thread.sleep(15)
        OrbDisk.write("mission_events_mid", listOf(mapOf("id" to "e-mid")))
        Thread.sleep(15)
        OrbDisk.write("mission_events_new", listOf(mapOf("id" to "e-new")))

        OrbDisk.pruneReadCacheFiles(maxFiles = 2, scopeFilter = OrbDisk.currentScope())
        assertEquals("unsent draft", (OrbDisk.read("draft_m1") as? Map<*, *>)?.get("text"))
        assertEquals(1, OrbJSON.dictList(OrbDisk.read("projects")).size)
        assertNull(OrbDisk.read("mission_events_old"))
        assertEquals(1, OrbJSON.dictList(OrbDisk.read("mission_events_mid")).size)
        assertEquals(1, OrbJSON.dictList(OrbDisk.read("mission_events_new")).size)
    }

    @Test
    fun prefetchedEventsAndHistoryReconcileWithoutOverwritingNewerWrites() {
        val mid = "m-prefetch-fence"
        val evKey = "mission_events_$mid"
        val msgKey = "mission_msgs_$mid"
        val startAccount = OrbDisk.currentScope()
        val startEpoch = OrbReadCache.clearEpoch()
        val startGen = OrbReadCache.missionMutationGeneration(mid)

        // Simulate live mutation + warm-stream event arriving while background `/open` is in flight.
        OrbReadCache.noteMissionMutation(mid)
        assertTrue(OrbReadCache.missionMutationGeneration(mid) > startGen)

        val liveAnswer = OrbRow(
            mapOf(
                "id" to "e-11",
                "mission_id" to mid,
                "sequence" to 11,
                "event_type" to "assistant_message",
                "content" to "Live stream answer"
            )
        )
        OrbReadCache.saveRows(evKey, listOf(liveAnswer))
        OrbReadCache.saveRows(msgKey, OrbConversationHistory.merge(emptyList(), listOf(liveAnswer)))

        val prefetchedBundleRows = listOf(
            OrbRow(mapOf("id" to "e-1", "mission_id" to mid, "sequence" to 1, "event_type" to "user_message", "content" to "Prompt")),
            OrbRow(mapOf("id" to "e-10", "mission_id" to mid, "sequence" to 10, "event_type" to "assistant_message", "content" to "Older reply"))
        )
        val reconciledEvents = OrbReadCache.reconcilePrefetchedEvents(evKey, prefetchedBundleRows, startAccount, startEpoch)
        val reconciledHistory = OrbReadCache.reconcilePrefetchedHistory(msgKey, prefetchedBundleRows, startAccount, startEpoch)

        assertEquals(listOf(1, 10, 11), reconciledEvents.map { it.int("sequence") })
        assertEquals("Live stream answer", OrbReadCache.loadRows(evKey).last().str("content"))
        assertEquals(listOf(1, 10, 11), reconciledHistory.map { it.int("sequence") })
        assertEquals("Live stream answer", OrbReadCache.loadRows(msgKey).last().str("content"))

        // If caches are cleared while `/open` was in flight, stale epoch writes are rejected.
        OrbReadCache.clearMemory()
        val staleWrite = OrbReadCache.reconcilePrefetchedEvents(evKey, prefetchedBundleRows, startAccount, startEpoch)
        assertTrue(staleWrite.isEmpty())
        assertFalse(OrbReadCache.hasRowsInMemory(evKey))
    }

    @Test
    fun shouldBlacklistOpenBundleExcludesMissionNotFound404() {
        assertFalse(OrbCore.shouldBlacklistOpenBundle(404, "mission_not_found", "{\"error\":\"mission_not_found\"}"))
        assertFalse(OrbCore.shouldBlacklistOpenBundle(404, "HTTP 404", "{\"error\":\"MISSION_NOT_FOUND\"}"))
        assertTrue(OrbCore.shouldBlacklistOpenBundle(404, "not_found", "{\"error\":\"not_found\",\"path\":\"/api/control/missions/m1/open\"}"))
        assertTrue(OrbCore.shouldBlacklistOpenBundle(404, "Not Found", ""))
        assertTrue(OrbCore.shouldBlacklistOpenBundle(405, "Method Not Allowed", ""))
        assertTrue(OrbCore.shouldBlacklistOpenBundle(501, "Not Implemented", ""))
        assertFalse(OrbCore.shouldBlacklistOpenBundle(500, "internal", "{\"error\":\"internal\"}"))
    }

    @Test
    fun failedAtomicReplacementRecordsAnOrdinaryWriteWarning() {
        val scope = OrbDisk.currentScope()
        val destination = java.io.File(System.getProperty("java.io.tmpdir"), "Orb/${scope}_$key.json")
        val enabled = OrbLog.logcatEnabled
        assertTrue(destination.mkdirs())
        try {
            OrbLog.logcatEnabled = false
            OrbDisk.write(key, listOf(mapOf("id" to "fixture")))
            assertTrue(destination.isDirectory)
            assertEquals(OrbLog.Category.Cache, OrbLog.latest()?.category)
            assertEquals("disk write $key failed", OrbLog.latest()?.message)
            assertTrue(OrbLog.latest()?.detail?.contains("atomic rename failed") == true)
        } finally {
            OrbLog.logcatEnabled = enabled
            destination.delete()
        }
    }
}

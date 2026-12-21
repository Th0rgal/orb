package sh.sandboxed.dashboard.orb

import org.junit.After
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Before
import org.junit.Test
import kotlinx.coroutines.runBlocking

// Wait for the real IO job, including a flush racing a later mutation.
internal fun rowWriterJob(key: String): kotlinx.coroutines.Job? {
    val field = OrbReadCache::class.java.getDeclaredField("writeJobs").apply { isAccessible = true }
    return (field.get(OrbReadCache) as Map<*, *>)[key] as? kotlinx.coroutines.Job
}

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

    private fun evict(key: String) {
        repeat(OrbReadCache.MAX_ROW_KEYS) { OrbReadCache.saveRowsMemoryOnly("other_$it", emptyList()) }
        assertFalse(OrbReadCache.hasRowsInMemory(key))
    }

    @Test
    fun coldLoadCannotPublishAnOldFileAcrossAWriterAndEviction() {
        val events = "mission_events_$key"
        OrbDisk.write(events, listOf(mapOf("id" to "older")))
        // Pause a writer holding the per-key lock just before its rename.
        // The cold reader must wait for that writer even after LRU eviction.
        val field = OrbReadCache::class.java.getDeclaredField("writeLocks").apply { isAccessible = true }
        @Suppress("UNCHECKED_CAST")
        val locks = field.get(OrbReadCache) as java.util.concurrent.ConcurrentMap<String, Any>
        val lock = locks.getOrPut(events) { Any() }
        val read = java.util.concurrent.FutureTask { OrbReadCache.loadRows(events) }
        val reader = Thread(read)
        // JVM unit tests run on the JDK, but compile against the Android SDK
        // which omits java.lang.management. Read one atomic ThreadInfo snapshot.
        val threads = Class.forName("java.lang.management.ManagementFactory")
            .getMethod("getThreadMXBean").invoke(null)
        val info = Class.forName("java.lang.management.ThreadMXBean")
            .getMethod("getThreadInfo", Long::class.javaPrimitiveType)
        val writer = Thread.currentThread().id
        val lockName = lock.javaClass.name + "@" + Integer.toHexString(System.identityHashCode(lock))
        fun waitingForWriter(): Boolean {
            val snapshot = info.invoke(threads, reader.id) ?: return false
            fun field(name: String) = snapshot.javaClass.getMethod(name).invoke(snapshot)
            return field("getThreadState") == Thread.State.BLOCKED &&
                field("getLockOwnerId") == writer && field("getLockName") == lockName
        }
        synchronized(lock) {
            reader.start()
            val deadline = System.nanoTime() + 5_000_000_000L
            // A transient block on another monitor (e.g. class loading) is
            // not evidence that the reader waited for this key's writer.
            var blocked = false
            while (!read.isDone && System.nanoTime() < deadline) {
                if (waitingForWriter()) {
                    blocked = true
                    break
                }
                Thread.sleep(1)
            }
            assertTrue("cold reader must wait for the per-key writer", blocked)
            val newest = listOf(OrbRow(mapOf("id" to "newest")))
            OrbReadCache.saveRowsMemoryOnly(events, newest)
            OrbDisk.write(events, newest.map { it.raw })
            evict(events)
        }
        assertEquals("newest", read.get(5, java.util.concurrent.TimeUnit.SECONDS).single().id)
        assertEquals("newest", OrbReadCache.loadRows(events).single().id)
    }

    @Test
    fun eventWriterSurvivesEvictionWithoutNeedingReload() = runBlocking {
        val events = "mission_events_$key"
        val rows = listOf(OrbRow(mapOf("id" to "pending")))
        OrbReadCache.saveRows(events, rows, debounceMs = 1500)
        val pending = rowWriterJob(events)!!
        evict(events)
        pending.join()
        assertEquals(rows.map { it.raw }, OrbJSON.dictList(OrbDisk.read(events)))
        assertNull(rowWriterJob(events))
    }

    @Test
    fun reloadingEvictedRowsKeepsPendingSnapshotUntilNewWriterWins() = runBlocking {
        val events = "mission_events_$key"
        OrbDisk.write(events, listOf(mapOf("id" to "older")))
        OrbReadCache.saveRows(events, listOf(OrbRow(mapOf("id" to "pending"))), debounceMs = 60_000)
        val old = rowWriterJob(events)!!
        evict(events)
        assertEquals("pending", OrbReadCache.loadRows(events).single().id)
        OrbReadCache.saveRows(events, listOf(OrbRow(mapOf("id" to "newest"))), debounceMs = 60_000)
        evict(events)
        OrbReadCache.flushPendingWrites()
        old.join()
        rowWriterJob(events)?.join()
        assertEquals("newest", OrbJSON.dictList(OrbDisk.read(events)).single()["id"])
        assertNull(rowWriterJob(events))
    }

    @Test
    fun clearAndAccountSwitchInvalidateEvictedPendingWrite() = runBlocking {
        val events = "mission_events_$key"
        for (switch in listOf(false, true)) {
            OrbReadCache.saveRows(events, listOf(OrbRow(mapOf("id" to "pending"))), debounceMs = 60_000)
            val job = rowWriterJob(events)!!
            evict(events)
            if (switch) {
                OrbDisk.setAccountScope("https://other.invalid", key)
                assertTrue(OrbReadCache.loadRows(events).isEmpty())
            }
            OrbReadCache.clearMemory()
            OrbReadCache.flushPendingWrites()
            job.join()
            assertTrue(OrbReadCache.loadRows(events).isEmpty())
            assertNull(OrbDisk.read(events))
        }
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
    fun prefetchUpgradesSpineAndCanonicalRevisionThenResetClearsBothCaches() {
        val events = "mission_events_$key"
        val messages = "mission_msgs_$key"
        val base = mapOf("mission_id" to key, "sequence" to 42, "event_type" to "assistant_message_canonical")
        fun page(text: String, revision: Int, spine: Boolean) = listOf(OrbRow(base + mapOf(
            "content" to text, "metadata" to mapOf("revision" to revision), "_spine" to spine)))
        for (page in listOf(page("preview", 1, true), page("full original", 1, false), page("new", 2, false), page("stale preview", 3, true))) {
            OrbReadCache.reconcilePrefetchedEvents(events, page)
            OrbReadCache.reconcilePrefetchedHistory(messages, page)
        }
        val expected = OrbReadCache.readMemoryRows(events)
        assertEquals("new", expected.single().str("content"))
        assertEquals("new", OrbReadCache.readMemoryRows(messages).single().str("content"))
        fun reset() = OrbReadCache.replaceResetTranscript(key, expected, emptyList(), OrbDisk.currentScope(),
            OrbReadCache.clearEpoch(), OrbReadCache.missionMutationGeneration(key))
        assertTrue(reset())
        assertFalse(reset())
        assertTrue(OrbReadCache.loadRows(events).isEmpty())
        assertTrue(OrbReadCache.loadRows(messages).isEmpty())
    }

    @Test
    fun eventPrefetchRetainsEvictedConcurrentSave() = reconcileAcrossEviction(history = false)

    @Test
    fun historyPrefetchRetainsEvictedConcurrentSave() = reconcileAcrossEviction(history = true)

    private fun reconcileAcrossEviction(history: Boolean) = runBlocking {
        val target = (if (history) "mission_msgs_" else "mission_events_") + key
        fun event(seq: Int, text: String) = OrbRow(mapOf(
            "id" to seq, "sequence" to seq, "mission_id" to key,
            "event_type" to "assistant_message", "content" to text
        ))
        val live = listOf(event(2, "live"), event(3, "newer"))
        val newer = if (history) OrbConversationHistory.merge(emptyList(), live) else live
        OrbDisk.write(target, listOf(event(2, "old").raw))
        // Materializing the incoming page is the boundary between the base
        // read and publication. Evict a concurrent writer exactly there.
        var raced = false
        val incoming = object : AbstractList<OrbRow>() {
            override val size = 2
            override fun get(index: Int): OrbRow {
                if (!raced && OrbReadCache.hasRowsInMemory(target)) {
                    raced = true
                    OrbReadCache.saveRows(target, newer, debounceMs = 60_000)
                    evict(target)
                }
                return event(index + 1, if (index == 0) "first" else "stale")
            }
        }
        val result = if (history) OrbReadCache.reconcilePrefetchedHistory(target, incoming)
            else OrbReadCache.reconcilePrefetchedEvents(target, incoming)
        assertTrue("writer did not race the loaded base", raced)
        val expected = listOf("first", "live", "newer")
        assertEquals(expected, result.map { it.str("content") })
        rowWriterJob(target)?.join()
        assertEquals(expected, OrbJSON.dictList(OrbDisk.read(target)).map { it["content"] })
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

package sh.sandboxed.dashboard.orb

import kotlinx.coroutines.runBlocking
import org.junit.Assert.*
import org.junit.Rule
import org.junit.Test
import org.junit.rules.TemporaryFolder

class OrbSourceRevisionTest {
    @get:Rule val temp = TemporaryFolder()
    private val source = "earlier:session-a"
    private val revision = "opaque::one"
    private val doc = OrbDocument(source, "docs/report.md", revision)
    private val ref = OrbFileRef("file", doc.path, "report.md")
    private val root = mapOf("id" to source, "path" to "/repo", "source_revision" to revision)
    private val match = mapOf("reference" to doc.path, "matches" to listOf(mapOf("path" to doc.path, "size" to 2)))

    @Test
    fun revisionSurvivesRootsCachedOriginAndDocumentLinks() {
        val pinned = OrbDocument.candidates("/repo/docs/report.md", source, listOf(root)).single()
        assertEquals(doc, pinned)
        val serialized = OrbJSON.stringify(pinned.fields() + ("path" to pinned.path))
        val decoded = OrbDocument.fromOrigin(OrbJSON.dict(OrbJSON.parse(serialized))!!)
        val scope = OrbFileScope("mission", "ws").inDocument(decoded) { listOf(root) }
        assertTrue(decoded.matchesOrigin(scope) { error("already pinned") })
        assertFalse(decoded.matchesOrigin(scope.copy(sourceRevision = "two")) { error("already pinned") })
        val conversation = OrbFileScope("mission", "ws")
        assertTrue(decoded.matchesOrigin(conversation) { listOf(root) })
        assertFalse(decoded.matchesOrigin(conversation) { listOf(root + ("source_revision" to "two")) })
        assertFalse(decoded.matchesOrigin(conversation) { emptyList() })
        assertEquals(source, scope.source)
        assertEquals(revision, scope.sourceRevision)
        assertThrows(OrbFileError.SourceChanged::class.java) {
            OrbDocument.candidates("/repo/docs/diagram.svg", source,
                listOf(root + ("source_revision" to "two")), scope.sourceRevision)
        }
    }

    @Test
    fun missingIsLegacyButNullBlankAndWrongTypesAreInvalid() {
        val legacy = doc.copy(sourceRevision = null)
        assertFalse("source_revision" in legacy.fields())
        assertEquals(legacy, legacy.confirmed(emptyMap()))
        assertThrows(OrbFileError.SourceChanged::class.java) { doc.confirmed(emptyMap()) }
        for (invalid in listOf(null, "", " ", 12, true, listOf("two"))) {
            assertThrows(OrbFileError.SourceChanged::class.java) {
                legacy.confirmed(mapOf("source_revision" to invalid))
            }
        }
    }

    @Test
    fun missingSharedPreviewPinsResolvedPathAndRevisionForSiblingImages() {
        val scope = OrbFileScope("mission", "current")
        val url = "https://fixture.test/api/fs/download?path=/node/docs/preview.md&workspace_id=old"
        val chip = OrbFileRefs.enrich(OrbFileRef("file", "preview.md", "preview.md"),
            listOf(OrbSharedFile("preview.md", 2, url, "text/markdown")))
        assertEquals(chip, OrbDocument.resolveChip(chip, scope, chip.url!!) { it })
        val file = temp.newFile()
        val document = runBlocking {
            workspaceDownload(chip, "mission", listOf(OrbDocument("workspace", chip.path)), file, {},
                allowSuffix = OrbDocument.allowSuffix(chip, scope)) { body, _ ->
                assertEquals("mission", body["mission_id"])
                assertEquals("workspace", body["source"])
                assertFalse("workspace_id" in body)
                when (body["action"]) {
                    "resolve" -> {
                        assertEquals(listOf("preview.md"), body["paths"])
                        val row = mapOf("reference" to chip.path, "matches" to listOf(mapOf("path" to "docs/preview.md")))
                        mapOf("source_revision" to revision, "results" to listOf(row))
                    }
                    "download" -> {
                        assertEquals("docs/preview.md", body["path"])
                        assertEquals(revision, body["source_revision"])
                        mapOf("source_revision" to revision, "bytes" to listOf(65, 66))
                    }
                    else -> error("unexpected action")
                }
            }
        }
        assertEquals("AB", file.readText())
        assertEquals(OrbDocument("workspace", "docs/preview.md", revision), document)
        assertEquals("docs/hero.svg", document.target("hero.svg"))
        val pinned = scope.inDocument(document) { error("must stay pinned") }
        assertEquals(revision, pinned.sourceRevision)
        assertFalse(OrbDocument.allowSuffix(chip, pinned))
    }

    @Test
    fun localAbsoluteMappingPinsRevisionAndResolvesSibling() {
        val scope = OrbFileScope("mission", "new")
        val absolute = "/private/work/docs/report.md"
        val local = mapOf("id" to "workspace", "location" to "orb-core",
            "available" to true, "source_revision" to revision)
        val candidate = OrbDocument.localAbsolute(absolute, null, listOf(local))!!
        assertThrows(OrbFileError.SourceChanged::class.java) {
            OrbDocument.localAbsolute(absolute, null, listOf(local), "old")
        }
        val url = "https://fixture.test/api/fs/download?path=$absolute&workspace_id=old"
        val file = temp.newFile()
        val document = runBlocking {
            OrbDocument.resolveChip(ref.copy(path = absolute), scope, url) { chip ->
                workspaceDownload(chip, "mission", listOf(candidate), file, {}) { body, _ ->
                    assertEquals(revision, body["source_revision"])
                    assertFalse("workspace_id" in body)
                    when (body["action"]) {
                        "resolve" -> {
                            assertEquals(listOf(absolute), body["paths"])
                            val hit = mapOf("exact_reference" to absolute, "path" to doc.path)
                            val row = mapOf("reference" to absolute, "matches" to listOf(hit))
                            mapOf("source_revision" to revision, "results" to listOf(row))
                        }
                        "download" -> {
                            assertEquals(doc.path, body["path"])
                            mapOf("source_revision" to revision, "bytes" to listOf(65, 66))
                        }
                        else -> error("unexpected action")
                    }
                }
            }
        }
        assertEquals("AB", file.readText())
        assertEquals("docs/hero.svg", document.target("hero.svg"))
        assertEquals(revision, document.sourceRevision)
    }

    @Test
    fun resolveBindsAllChunksAndLegacyStillDownloads() {
        for (rev in listOf(null, revision)) {
            val file = temp.newFile()
            val calls = mutableListOf<OrbDict>()
            val fields = if (rev == null) emptyMap() else mapOf("source_revision" to rev)
            val actual = runBlocking {
                workspaceDownload(ref, "mission", listOf(doc.copy(sourceRevision = null)), file, {}) { body, _ ->
                    calls.add(body)
                    when (body["action"]) {
                        "resolve" -> fields + ("results" to listOf(match))
                        else -> fields + ("bytes" to listOf(if (body["offset"] == 0L) 65 else 66))
                    }
                }
            }
            assertEquals(doc.copy(sourceRevision = rev), actual)
            assertEquals("AB", file.readText())
            assertEquals(listOf("resolve", "download", "download"), calls.map { it["action"] })
            assertFalse("source_revision" in calls.first())
            calls.forEach { assertEquals(source, it["source"]) }
            calls.drop(1).forEach {
                assertEquals(rev, it["source_revision"])
                assertEquals(rev != null, "source_revision" in it)
            }
        }
    }

    @Test
    fun sameMachineIdChangedBetweenChunksNeverYieldsMixedBytes() {
        for (last in listOf(mapOf("source_revision" to "two"), emptyMap(), null)) {
            val file = temp.newFile()
            var calls = 0
            assertThrows(OrbFileError.SourceChanged::class.java) {
                runBlocking {
                    workspaceDownload(ref, "mission", listOf(doc), file, {}) { body, _ ->
                        calls++
                        assertEquals(source, body["source"])
                        assertEquals(revision, body["source_revision"])
                        when (calls) {
                            1 -> mapOf("source_revision" to revision, "results" to listOf(match))
                            2 -> mapOf("source_revision" to revision, "bytes" to listOf(65))
                            else -> (last ?: throw OrbFileError.SourceChanged) + ("bytes" to listOf(66))
                        }
                    }
                }
            }
            assertEquals(3, calls)
            assertFalse(file.exists())
        }
    }
}

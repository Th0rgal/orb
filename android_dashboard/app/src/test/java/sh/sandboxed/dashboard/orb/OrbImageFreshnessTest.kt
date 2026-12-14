package sh.sandboxed.dashboard.orb

import kotlinx.coroutines.runBlocking
import org.junit.Assert.*
import org.junit.Rule
import org.junit.Test
import org.junit.rules.TemporaryFolder

class OrbImageFreshnessTest {
    @get:Rule val temp = TemporaryFolder()

    @Test
    fun reopenSamePathAfterQrRegenerationAndWorkspaceTransfer() = runBlocking {
        val ref = OrbFileRef("file", "qr.png", "QR", size = 1)
        val file = temp.newFile()
        file.writeText("A")
        val requests = mutableListOf<String>()
        suspend fun open(revision: String, value: Char) = ref.fetchPreview({ file }) {
            workspaceDownload(ref, "mission", listOf(OrbDocument("workspace", ref.path)), file, {}) { body, _ ->
                assertEquals("mission", body["mission_id"])
                assertEquals("workspace", body["source"])
                requests += body["action"] as String
                when (body["action"]) {
                    "resolve" -> {
                        val hit = mapOf("path" to ref.path, "size" to 1)
                        val row = mapOf("reference" to ref.path, "matches" to listOf(hit))
                        mapOf("results" to listOf(row), "source_revision" to revision)
                    }
                    "download" -> {
                        assertEquals(revision, body["source_revision"])
                        mapOf("bytes" to listOf(value.code), "source_revision" to revision)
                    }
                    else -> error("unexpected action")
                }
            }
            file
        }.readText()
        assertEquals("A", open("one", 'A'))
        assertEquals("B", open("one", 'B'))
        assertEquals("C", open("two", 'C'))
        assertEquals(List(3) { listOf("resolve", "download") }.flatten(), requests)
    }

    @Test
    fun staleImagesNeverMaskOfflineOrServerErrors() {
        val old = temp.newFile()
        for (ref in listOf(
            OrbFileRef("image", "qr.png", "QR"),
            OrbFileRef("file", "hero.svg", "Diagram"),
            OrbFileRef("image", "preview", "Preview", mime = "image/webp"),
        )) {
            for (cause in listOf(OrbFileError.Offline, OrbFileError.Unauthorized, OrbFileError.SourceChanged)) {
                assertSame(cause, runCatching { ref.fetchPreview({ old }) { throw cause } }.exceptionOrNull())
            }
        }
        val pdf = OrbFileRef("file", "notes.pdf", "Notes")
        assertSame(old, pdf.fetchPreview({ old }) { error("cached PDF should stay available") })
    }
}

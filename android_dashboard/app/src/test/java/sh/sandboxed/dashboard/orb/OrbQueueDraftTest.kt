package sh.sandboxed.dashboard.orb

import java.util.UUID
import kotlinx.coroutines.runBlocking
import org.junit.Assert.*
import org.junit.Rule
import org.junit.Test
import org.junit.rules.TemporaryFolder

class OrbQueueDraftTest {
    @get:Rule val temp = TemporaryFolder()

    @Test fun textOnlyQueueEditSurvivesRestartWithoutConsumingComposer() = runBlocking {
        val scope = OrbSendScope("https://core", "account", "mission")
        fun open() = OrbSendEditor(OrbSendJournal(temp.root, scope), this) { error(it) }
        val editor = open()
        val file = OrbPendingAttachment(UUID.randomUUID().toString(), "note", "text/plain", byteArrayOf(42), null)
        editor.update(OrbSendDraft("ordinary", listOf(file), mode = "Plan"))
        editor.editQueue("row", "queued")
        var input by editor
        assertEquals("queued", input)
        val priorToken = editor.draft.token
        input = "/goal text only"
        editor.finishQueueEdit("row", priorToken, OrbEditOutcome.Edited)
        editor.finishQueueEdit("row", editor.draft.token, OrbEditOutcome.AlreadySent)
        assertEquals("row", editor.draft.edit)
        assertEquals("/goal text only", input)
        val restored = open()
        restored.restore()
        val restoredInput by restored
        assertEquals("/goal text only", restoredInput)
        assertTrue(restored.visibleFiles.isEmpty())
        restored.detachQueue("another")
        assertEquals("row", restored.draft.edit)
        restored.detachQueue("row")
        assertEquals("ordinary", restoredInput)
        assertEquals("Plan", restored.draft.mode)
        assertEquals(file.id, restored.visibleFiles.single().id)
        val finished = open()
        finished.restore()
        assertNull(finished.draft.edit)
        assertNull(finished.draft.queuedText)
        assertEquals("ordinary", finished.draft.text)
        assertEquals(file.id, finished.visibleFiles.single().id)
    }
}

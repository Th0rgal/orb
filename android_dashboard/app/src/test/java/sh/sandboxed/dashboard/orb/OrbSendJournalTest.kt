package sh.sandboxed.dashboard.orb

import java.util.UUID
import java.util.concurrent.CountDownLatch
import java.util.concurrent.TimeUnit
import kotlinx.coroutines.runBlocking
import org.junit.Assert.*
import org.junit.Rule
import org.junit.Test
import org.junit.rules.TemporaryFolder

class OrbSendJournalTest {
    @get:Rule val temp = TemporaryFolder()
    private val scope = OrbSendScope("https://core", "account", "mission")
    private fun open(key: OrbSendScope = scope) = OrbSendJournal(temp.root, key)
    @Test fun pendingSendKeepsDraftUntilEchoAndNeverRevertsNewTyping() = runBlocking {
        val store = open()
        val original = OrbSendDraft("same", mode = "Plan")
        store.edit(original).await()
        val editor = OrbSendEditor(store, this, original) { error(it) }
        editor.beginSend(original.token)
        assertTrue(editor.pending)
        assertEquals(original, open().restore().await())
        store.prepare(original.token, body("A")).await()
        editor.echoes(listOf(echo("A")))
        assertFalse(editor.pending)
        assertEquals("", editor.draft.text)
        assertFalse(editor.isSending)
        editor.update(OrbSendDraft("next"))
        editor.beginSend(editor.draft.token)
        editor.finishSend(original.token)
        assertTrue(editor.pending)
        assertEquals("next", editor.draft.text)
    }

    @Test fun menuCannotReplaceTheOwnerOfAnUnconfirmedSend() = runBlocking {
        val original = OrbSendDraft("pending")
        val store = open()
        store.edit(original).await()
        val editor = OrbSendEditor(store, this, original) { error(it) }
        editor.beginSend(original.token)
        assertFalse(editor.tryBeginCommand())
        assertTrue(editor.ownsSend(original.token))
        editor.finishSend(original.token)
        assertEquals(original, editor.draft)
        assertEquals(original, open().restore().await())
        assertTrue(editor.tryBeginCommand())
        assertFalse(editor.tryBeginCommand())
        editor.finishSend()
        assertFalse(editor.isSending)
    }

    @Test fun commandsConsumeOnlyAcceptedTypedText() = runBlocking {
        val original = OrbSendDraft("/pause")
        val editor = OrbSendEditor(open(), this, original) { error(it) }
        assertTrue(editor.tryBeginCommand())
        editor.acceptCommand(null)
        editor.clearIfCurrent(null)
        assertTrue(editor.isSending)
        editor.finishSend()
        assertSame(original, editor.draft)
        assertTrue(editor.tryBeginCommand(original.token))
        assertTrue(editor.pending)
        editor.finishSend(original.token)
        assertSame(original, editor.draft)
        assertTrue(editor.tryBeginCommand(original.token))
        editor.acceptCommand(original.token)
        editor.finishSend(original.token)
        assertEquals("", editor.draft.text)
        val sent = editor.draft.token
        editor.beginSend(sent)
        editor.update(OrbSendDraft("next"))
        editor.clearIfCurrent(sent)
        assertFalse(editor.isSending)
        assertEquals("next", editor.draft.text)
    }

    @Test fun timeoutRevealsSameDraftAndRetryKey() = runBlocking {
        val store = open()
        val file = OrbPendingAttachment(UUID.randomUUID().toString(), "note", "text/plain", byteArrayOf(42), null)
        val original = OrbSendDraft("same", listOf(file), "Plan")
        store.edit(original).await()
        val editor = OrbSendEditor(store, this, original) { error(it) }
        editor.beginSend(original.token)
        val intent = store.prepare(original.token, body("A")).await()
        try {
            store.dispatch(intent) { _, _ -> throw java.io.IOException() }
            fail("Expected timeout")
        } catch (_: java.io.IOException) {
            editor.finishSend(original.token)
        }
        assertFalse(editor.pending)
        assertSame(original, editor.draft)
        assertEquals(intent.id, store.current(editor.draft.token).await()?.id)
        editor.beginSend()
        assertFalse(editor.pending)
    }

    private fun body(id: String) = mapOf("mission_id" to scope.mission, "client_message_id" to id,
        "queue_followup" to true, "content" to "same")
    private fun accepted(id: String) = mapOf("id" to id, "message_accepted" to true)
    private fun echo(id: String, mission: String = scope.mission) = OrbRow(
        mapOf("mission_id" to mission, "event_type" to "user_message", "event_id" to id, "sequence" to 21))

    @Test fun lostResponseConflictRestartEchoAndLateFailure() = runBlocking {
        val first = OrbSendDraft("same")
        val store = open()
        store.edit(first).await()
        val intent = store.prepare(first.token, body("A")).await()
        // Process death before committing any receipt leaves the exact original payload.
        assertEquals(intent, open().current(first.token).await())
        assertEquals(1, store.settle(scope, "A", mapOf("id" to "A")).await()?.phase)
        assertEquals(intent.json, open().current(first.token).await()?.json)
        val file = OrbPendingAttachment(UUID.randomUUID().toString(), "note", "text/plain", byteArrayOf(42), null)
        val second = OrbSendDraft("same", listOf(file))
        store.edit(second).await()
        assertEquals("A", open().previous(second.token).await()?.id)
        assertTrue(runCatching { store.prepare(second.token, body("B")).await() }.isFailure)
        assertTrue(runCatching { store.prepare(second.token, body("B"), "foreign").await() }.isFailure)
        val other = store.prepare(second.token, body("B"), continueAfter = "A").await()
        assertNotEquals(intent.id, other.id)
        val restarted = open()
        assertEquals(listOf("A"), restarted.echoedIds(listOf(echo("A"), echo("A"), echo("B", "other"))).await())
        assertEquals(OrbSendResult(3), restarted.settle(scope, "A", accepted("A")).await())
        assertNull(restarted.settle(scope, "A", accepted("A")).await())
        assertNull(restarted.settle(scope, "A", mapOf("id" to "A", "message_accepted" to false)).await())
        assertEquals(other, open().current(second.token).await())
        val restored = open().restore().await()!!
        assertEquals(second.token, restored.token)
        assertArrayEquals(file.data, restored.files.single().data)
        assertEquals(OrbSendResult(3, second.token), restarted.settle(scope, "B", accepted("B")).await())
        assertNull(open().restore().await())
        assertFalse(temp.root.walk().any { it.extension == "attachment" })
    }

    @Test fun wrongOrMalformedEvidenceDoesNotRetireIntent() = runBlocking {
        val draft = OrbSendDraft("same")
        val store = open()
        store.edit(draft).await()
        store.prepare(draft.token, body("A")).await()
        for (foreign in listOf(scope.copy(mission = "m"), scope.copy(account = "b"), scope.copy(server = "other"))) {
            assertNull(open(foreign).restore().await())
            assertEquals(0, store.settle(foreign, "A", accepted("A")).await()?.phase)
        }
        for (bad in listOf(null, accepted(" A"), accepted("B"), accepted(""), accepted("A") + ("mission_id" to "m"),
            mapOf("message_accepted" to true), mapOf("id" to "A", "message_accepted" to "true"))) {
            assertNotEquals(3, store.settle(scope, "A", bad).await()?.phase)
        }
        assertEquals(draft, open().restore().await())
        assertTrue(runCatching { store.prepare(draft.token, body("B")).await() }.isFailure)
        assertEquals(2, store.settle(scope, "A", mapOf("id" to "A", "message_accepted" to false)).await()?.phase)
        assertNull(store.current(draft.token).await())
        assertEquals(draft, open().restore().await())
        val fresh = store.prepare(draft.token, body("B")).await()
        assertEquals(OrbSendResult(3), store.settle(scope, "A", accepted("A")).await())
        assertEquals(fresh, open().current(draft.token).await())
    }

    @Test fun rawActionAndQueuedEditsHaveIndependentDraftOwnership() = runBlocking {
        val draft = OrbSendDraft("new", edit = "queue-item")
        val store = open()
        val write = store.edit(draft)
        val send = store.prepare(null, body("action"))
        write.await()
        send.await()
        assertEquals(OrbSendResult(3), store.settle(scope, "action", accepted("action")).await())
        assertEquals(draft, open().restore().await())
        assertTrue(runCatching { store.prepare("stale", body("B")).await() }.isFailure)
    }

    @Test fun acknowledgedDraftSurvivesOnlyUntilItsOwnEcho() = runBlocking {
        val account = scope.copy(account = "subject:user")
        val store = open(account)
        val draft = OrbSendDraft("same")
        store.edit(draft).await()
        store.prepare(draft.token, body("A")).await()
        val wrongSender = accepted("A") + ("sender_user_id" to "other")
        assertEquals(0, store.settle(account, "A", wrongSender).await()?.phase)
        val failed = echo("A").raw + ("metadata" to mapOf("success" to false))
        val optimistic = echo("A").raw + ("optimistic_local" to true)
        val unkeyed = echo("A").raw - "event_id"
        val foreign = echo("A").raw + ("metadata" to mapOf("sender_user_id" to "other"))
        assertTrue(store.echoedIds(listOf(OrbRow(failed), OrbRow(optimistic), OrbRow(unkeyed), OrbRow(foreign))).await().isEmpty())
        assertEquals(draft, store.restore().await())
        assertEquals(OrbSendResult(3, draft.token), store.settle(account, "A", accepted("A")).await())
        assertNull(open(account).restore().await())
    }

    @Test fun retryPostsOriginalRequestAndCannotDispatchAfterConfirmation() = runBlocking {
        val store = open()
        val draft = OrbSendDraft("same")
        store.edit(draft).await()
        val intent = store.prepare(draft.token, body("A")).await()
        val wire = mutableListOf<Pair<String, String>>()
        val conflict = runCatching {
            store.dispatch(intent) { id, raw ->
                wire.add(id to raw)
                throw OrbError("message_outcome_uncertain", 409)
            }
        }
        assertTrue(conflict.exceptionOrNull() is OrbError)
        val restarted = open()
        val retry = restarted.current(draft.token).await()!!
        assertEquals(1, retry.phase)
        val result = restarted.dispatch(retry) { id, raw ->
            wire.add(id to raw)
            accepted(id)
        }
        assertEquals(draft.token, result.second)
        assertTrue(runCatching {
            restarted.dispatch(retry) { id, raw -> wire.add(id to raw); accepted(id) }
        }.isFailure)
        assertEquals(listOf("A" to intent.json, "A" to intent.json), wire)
        assertNull(open().restore().await())
    }

    @Test fun failedLaunchPreservesAttachmentAndSuccessMovesOnlyLaterTyping() = runBlocking {
        val launch = scope.copy(mission = "project/folder", composer = "launch")
        val attachment = OrbPendingAttachment(UUID.randomUUID().toString(), "note", "text/plain", byteArrayOf(21), null)
        val first = OrbSendDraft("launch", listOf(attachment))
        open(launch).edit(first).await()
        val restored = open(launch).restore().await()!!
        assertEquals(first.text, restored.text)
        assertArrayEquals(attachment.data, restored.files.single().data)
        assertNull(open(launch.copy(account = "other")).restore().await())
        assertNull(open(launch.copy(mission = "other")).restore().await())
        val later = OrbSendDraft("typed after submit", listOf(attachment))
        open(launch).edit(later).await()
        open(launch).adopt(open(), first, first.token)
        assertEquals(later.token, open(launch).restore().await()?.token)
        assertTrue(runCatching { open(launch).adopt(open(scope.copy(account = "other")), later, first.token) }.isFailure)
        open(launch).adopt(open(), later, first.token)
        assertNull(open(launch).restore().await())
        val moved = open().restore().await()!!
        assertEquals(later.token, moved.token)
        assertArrayEquals(attachment.data, moved.files.single().data)
    }

    @Test fun interruptedLaunchReplaysOnceFromEitherEndpoint() = runBlocking {
        val launch = scope.copy(mission = "project/folder", composer = "launch")
        val attachment = OrbPendingAttachment(UUID.randomUUID().toString(), "note", "text/plain", byteArrayOf(21), null)
        val later = OrbSendDraft("later typing", listOf(attachment))
        open(launch).edit(later).await()
        // Fail the source manifest replacement after the destination is committed.
        val source = temp.root.walk().single { it.name == "send-v1.json" }
        val blocked = source.resolveSibling("send-v1.json.tmp")
        assertTrue(blocked.mkdir())
        assertTrue(runCatching { open(launch).adopt(open(), later, "submitted") }.isFailure)
        assertNull(open(scope.copy(account = "other")).restore().await())
        assertTrue(blocked.delete())
        val marker = temp.root.listFiles()!!.single { it.name.startsWith("handoff-") }
        val record = marker.readBytes()
        assertEquals(later.token, open().restore().await()?.token)
        assertNull(open(launch).restore().await())
        assertEquals(1uL, open().prepare(later.token, body("A")).await().revision)
        // Recreate the pre-copy state with the same durable record.
        open(launch).edit(later).await()
        open().settle(scope, "A", accepted("A")).await()
        marker.writeBytes(record)
        assertNull(open(launch).restore().await())
        assertArrayEquals(attachment.data, open().restore().await()!!.files.single().data)
        // Replay after release cannot retire a different edit.
        val newer = OrbSendDraft("new launch")
        open(launch).edit(newer).await()
        marker.writeBytes(record)
        assertEquals(newer.token, open(launch).restore().await()?.token)
        assertFalse(marker.exists())
    }

    @Test fun adoptedDraftAcceptsImmediateTypingAndDetachedQueuePreservesNewText() = runBlocking {
        val carried = OrbSendDraft("later typing", mode = "Plan", edit = "old")
        open().edit(carried).await()
        val editor = OrbSendEditor(open(), this, carried) { error(it) }
        var input by editor
        input += "!"
        editor.detachQueue("unrelated")
        assertEquals("old", editor.draft.edit)
        editor.detachQueue("old")
        editor.restore()
        assertEquals("later typing!", input)
        assertEquals("Plan", editor.draft.mode)
        assertNull(editor.draft.edit)
    }

    @Test fun nestedClientIdentityWinsOverServerIdsWithoutGuessing() = runBlocking {
        val draft = OrbSendDraft("same")
        val store = open()
        store.edit(draft).await()
        val intent = store.prepare(draft.token, body("A")).await()
        val ref = mapOf("client_message_id" to "A")
        for (fields in listOf(ref, mapOf("metadata" to ref), mapOf("data" to ref),
            mapOf("data" to mapOf("metadata" to ref)))) {
            val row = echo("turn-id").raw + fields
            assertEquals(listOf("A"), store.echoedIds(listOf(OrbRow(row))).await())
        }
        val invalid = listOf(
            echo("turn-id").raw,
            echo("A").raw + ("client_message_id" to " "),
            echo("A").raw + ("metadata" to mapOf("success" to "false")),
            echo("A").raw + ("data" to mapOf("queued" to 1)),
            echo("A").raw + ("optimistic_local" to "true"),
            echo("A").raw + ref + ("metadata" to mapOf("client_message_id" to "B")),
            echo("A").raw + ("data" to mapOf("mission_id" to "other"))
        )
        assertTrue(store.echoedIds(invalid.map { OrbRow(it) }).await().isEmpty())
        val answer = accepted("queue-id") + ref
        val (receipt, cleared) = store.dispatch(intent) { _, _ -> answer }
        assertEquals("queue-id", receipt["id"])
        assertEquals(draft.token, cleared)
        assertNull(open().restore().await())
    }

    @Test fun unkeyedErrorStaysUncertainAndLateForeignReceiptCannotUpdateQueue() = runBlocking {
        val store = open()
        val draft = OrbSendDraft("same")
        store.edit(draft).await()
        val intent = store.prepare(draft.token, body("A")).await()
        val error = OrbError("unconfirmed", 409, """{"message_accepted":false}""")
        assertSame(error, runCatching { store.dispatch(intent) { _, _ -> throw error } }.exceptionOrNull())
        val retry = store.current(draft.token).await()!!
        assertEquals(1, retry.phase)
        val late = runCatching {
            store.dispatch(retry) { _, _ ->
                store.settle(scope, "A", accepted("A")).await()
                accepted("A") + ("mission_id" to "other")
            }
        }
        assertTrue(late.exceptionOrNull() is OrbError)
        assertNull(store.restore().await())
    }

    @Test fun explicitKeyWithoutReceiptIdSettlesButUnkeyedSuccessDoesNot() = runBlocking {
        val draft = OrbSendDraft("same")
        val store = open()
        store.edit(draft).await()
        val intent = store.prepare(draft.token, body("A")).await()
        val success = mapOf("message_accepted" to true)
        assertTrue(runCatching { store.dispatch(intent) { _, _ -> success } }.isFailure)
        assertEquals(draft, open().restore().await())
        val retry = store.current(draft.token).await()!!
        val result = store.dispatch(retry) { _, _ -> success + ("client_message_id" to "A") }
        assertEquals(draft.token, result.second)
    }

    @Test fun serverTurnIdsAreDisplayHintsOnly() {
        for (fields in listOf(mapOf("event_id" to "turn"), mapOf("message_id" to "turn"), mapOf("event_id" to ""))) {
            val evidence = OrbSendEvidence(fields)
            assertFalse(evidence.hasSendIdentity)
            val row = OrbDeliveredMessage(evidence.displayId, "same", 11, evidence.hasSendIdentity)
            val queue = OrbFollowUpQueue().enqueue("mine", "same", lastSequence = 10)
            assertEquals(0, queue.reconciled(listOf(row)).count)
        }
        val explicit = OrbSendEvidence(mapOf("event_id" to "turn", "client_message_id" to "foreign"))
        assertTrue(explicit.hasSendIdentity)
        assertEquals("foreign", explicit.displayId)
    }

    @Test fun explicitNullFieldsDoNotDisableScopedReceiptOrEcho() = runBlocking {
        val key = scope.copy(account = "subject:user")
        val store = open(key)
        val draft = OrbSendDraft("same")
        store.edit(draft).await()
        val intent = store.prepare(draft.token, body("A")).await()
        val optional = checkNotNull(OrbJSON.dict(OrbJSON.parse(
            """{"client_message_id":null,"mission_id":null,"sender_user_id":null}""")))
        val row = echo("A").raw + optional
        assertEquals(listOf("A"), store.echoedIds(listOf(OrbRow(row))).await())
        assertEquals("A", OrbSendEvidence(optional + ("metadata" to mapOf("client_message_id" to "A"))).receiptId)
        for (foreign in listOf(mapOf("mission_id" to "other"), mapOf("sender_user_id" to "other"),
            mapOf("client_message_id" to false))) {
            val bad = mapOf("metadata" to foreign)
            assertTrue(store.echoedIds(listOf(OrbRow(row + bad))).await().isEmpty())
            assertEquals(0, store.settle(key, "A", accepted("A") + optional + bad).await()?.phase)
        }
        assertEquals(draft.token, store.dispatch(intent) { _, _ -> accepted("A") + optional }.second)
    }

    @Test fun keyedRefusalIsDistinctFromMissingConfirmation() = runBlocking {
        val store = open()
        val draft = OrbSendDraft("same")
        store.edit(draft).await()
        val intent = store.prepare(draft.token, body("A")).await()
        val error = runCatching { store.dispatch(intent) { id, _ ->
            mapOf("id" to id, "message_accepted" to false)
        } }.exceptionOrNull()
        assertTrue(error is OrbError)
        assertTrue(error!!.message.orEmpty().contains("refused"))
        assertNull(store.current(draft.token).await())
        assertEquals(draft, store.restore().await())
    }

    @Test fun handoffConflictSurvivesReopeningBothDrafts() = runBlocking {
        val launch = scope.copy(mission = "source", composer = "launch")
        fun draft(text: String) = OrbSendDraft(text, listOf(OrbPendingAttachment(UUID.randomUUID().toString(),
            "note", "text/plain", text.toByteArray(), null)))
        val mine = draft("later")
        val theirs = draft("independent")
        open(launch).edit(mine).await()
        open().edit(theirs).await()
        assertTrue(runCatching { open(launch).adopt(open(), mine, "submitted") }.isFailure)
        for ((key, expected) in listOf(scope to theirs, launch to mine)) {
            val restored = open(key).restore().await()!!
            assertEquals(expected.token, restored.token)
            assertArrayEquals(expected.files.single().data, restored.files.single().data)
        }
    }

    @Test fun queueTextRoundTripsSeparatelyFromOrdinaryTextAndFiles() = runBlocking {
        val file = OrbPendingAttachment(UUID.randomUUID().toString(), "note", "text/plain", byteArrayOf(5), null)
        val draft = OrbSendDraft("ordinary", listOf(file), "Plan", "queue", queuedText = "patch")
        open().edit(draft).await()
        val saved = open().restore().await()!!
        assertEquals(draft.copy(files = emptyList()), saved.copy(files = emptyList()))
        assertArrayEquals(file.data, saved.files.single().data)
    }

    @Test fun skippedAndConsumedHandoffsDoNotClaimTheDestination() = runBlocking {
        val launch = open(scope.copy(mission = "source", composer = "launch"))
        val sent = OrbSendDraft("submitted")
        val typed = OrbSendDraft("replacement")
        launch.edit(sent).await()
        assertFalse(launch.adopt(open(), sent, sent.token))
        launch.edit(typed).await()
        assertFalse(launch.adopt(open(), sent, sent.token))
        assertTrue(launch.adopt(open(), typed, sent.token))
        assertEquals(typed, open().restore().await())
    }

    @Test fun repeatedHandoffOnlyReplacesOurPreviousCopy() = runBlocking {
        val launch = open(scope.copy(mission = "source", composer = "launch"))
        val first = OrbSendDraft("one")
        val second = OrbSendDraft("two")
        val third = OrbSendDraft("three")
        launch.edit(first).await()
        launch.adopt(open(), first, "submitted")
        launch.edit(second).await()
        launch.adopt(open(), second, "submitted", first.token)
        assertEquals(second, open().restore().await())
        launch.edit(third).await()
        val newer = OrbSendDraft("independent")
        open().edit(newer).await()
        assertTrue(runCatching { launch.adopt(open(), third, "submitted", second.token) }.isFailure)
        assertEquals(newer, open().restore().await())
        open().prepare(newer.token, body("A")).await()
        open().settle(scope, "A", accepted("A")).await()
        assertTrue(runCatching { launch.adopt(open(), third, "submitted", second.token) }.isFailure)
        assertNull(open().restore().await())
        assertEquals(third, launch.restore().await())
    }

    @Test fun queuedEditsShareOneWriteButCannotCrossPrepare() = runBlocking {
        val started = CountDownLatch(1)
        val release = CountDownLatch(1)
        // Pause the real writer while it enumerates attachments on an earlier draft.
        val files = object : AbstractList<OrbPendingAttachment>() {
            override val size: Int get() {
                started.countDown()
                check(release.await(10, TimeUnit.SECONDS))
                return 0
            }
            override fun get(index: Int): OrbPendingAttachment = error("no files")
        }
        val store = open()
        val blocker = store.edit(OrbSendDraft("first", files))
        try {
            assertTrue(started.await(5, TimeUnit.SECONDS))
            val edits = List(50) { OrbSendDraft("draft $it") }
            val writes = edits.map { store.edit(it) }
            val intent = store.prepare(edits.last().token, body("A"))
            val replacement = OrbSendDraft("after")
            val later = store.edit(replacement)
            release.countDown()
            blocker.await()
            writes.forEach { it.await() }
            assertEquals(2uL, intent.await().revision)
            later.await()
            assertEquals(replacement, open().restore().await())
            assertEquals("A", open().previous(replacement.token).await()?.id)
        } finally {
            release.countDown()
        }
    }

    @Test fun adjacentLargeRevisionsStayExact() = runBlocking {
        val store = open()
        val draft = OrbSendDraft("same")
        store.edit(draft).await()
        val file = temp.root.walk().single { it.name == "send-v1.json" }
        file.writeText(file.readText().replace("\"counter\":\"1\"", "\"counter\":\"9007199254740992\""))
        assertEquals(9007199254740992uL, store.prepare(draft.token, body("A")).await().revision)
        val replacement = OrbSendDraft("same")
        store.edit(replacement).await()
        assertEquals(OrbSendResult(3), open().settle(scope, "A", accepted("A")).await())
        assertEquals(replacement, open().restore().await())
    }
}

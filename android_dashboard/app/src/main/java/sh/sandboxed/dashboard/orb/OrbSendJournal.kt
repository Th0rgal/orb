package sh.sandboxed.dashboard.orb

import java.io.File
import java.nio.file.Files
import java.nio.file.StandardCopyOption
import java.security.MessageDigest
import java.util.UUID
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Deferred
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.async

/** The digest names a private directory only. Check the complete scope in every transaction. */
internal data class OrbSendScope(val server: String, val account: String, val mission: String, val composer: String = "main") {
    val key = listOf(server, account, mission, composer)
    val subject = account.takeIf { it.startsWith("subject:") }?.removePrefix("subject:")
    init { require(key.none { it.isBlank() }) }
}

/** Core returns the original client key as receipt.id and event.event_id.
 * Older clients can publish a separate client_message_id. A server turn ID
 * by itself is only a display hint unless it exactly equals a pending key. */
internal class OrbSendEvidence(raw: OrbDict) {
    private val data = OrbJSON.dict(raw["data"])
    private val fields = listOfNotNull(raw, data, OrbJSON.dict(raw["metadata"]), OrbJSON.dict(data?.get("metadata")))
    private val explicit = fields.mapNotNull { it["client_message_id"] }
    val hasSendIdentity = explicit.isNotEmpty()
    private fun key(value: Any?) = (value as? String)?.takeIf { it.isNotBlank() }
    private val clientId = key(explicit.distinct().singleOrNull())
    val receiptId = if (hasSendIdentity) clientId else key(raw["id"])
    val echoId = if (hasSendIdentity) clientId else key(raw["event_id"])
    val displayId = if (hasSendIdentity) clientId else
        fields.firstNotNullOfOrNull { key(it["message_id"]) } ?: fields.firstNotNullOfOrNull { key(it["event_id"]) }

    fun matchesMission(mission: String?) = fields.all { it["mission_id"] == null || it["mission_id"] == mission }

    fun matches(scope: OrbSendScope): Boolean = matchesMission(scope.mission) &&
        matchesSender(scope.subject)

    private fun matchesSender(subject: String?) = subject == null || fields.all {
        it["sender_user_id"] == null || it["sender_user_id"] == subject
    }

    fun delivered() = fields.all {
        (it["queued"] == null || it["queued"] == false) &&
            (it["success"] == null || it["success"] == true) &&
            (it["optimistic_local"] == null || it["optimistic_local"] == false)
    }

    /** Explicit send identity rules out legacy text matching, even if its copies conflict. */
    fun queueDelivery(mission: String, content: String, sequence: Long, subject: String?): OrbDeliveredMessage? {
        if (!matchesMission(mission) || !matchesSender(subject) || !delivered()) return null
        return OrbDeliveredMessage(displayId, content, sequence, hasSendIdentity)
    }
}

internal data class OrbSendDraft(
    val text: String = "",
    val files: List<OrbPendingAttachment> = emptyList(),
    val mode: String = "Message",
    val edit: String? = null,
    val token: String = UUID.randomUUID().toString(),
    val queuedText: String? = null,
)

internal data class OrbSendIntent(
    val id: String, val revision: ULong, val json: String, val phase: Int = 0,
    val continued: Boolean = false
)
internal data class OrbSendResult(val phase: Int, val cleared: String? = null)

/**
 * Serialize draft writes, preparation and acknowledgement in invocation order,
 * even across activity recreation. Never block Compose on file IO. The send
 * cannot leave the device until its immutable payload is on disk. A process
 * restart reads either the previous snapshot or the fully committed next one.
 */
internal class OrbSendJournal(private val root: File, val scope: OrbSendScope) {
    companion object {
        private val writer = CoroutineScope(SupervisorJob() + Dispatchers.IO.limitedParallelism(1))
        // Only consecutive edits on one editor may share a pending write.
        // Reads and every other transaction close the batch before enqueueing.
        private class Pending(val owner: OrbSendJournal, var draft: OrbSendDraft) {
            lateinit var result: Deferred<Unit>
        }
        private var pending: Pending? = null

        private fun <T> transaction(action: () -> T) = synchronized(writer) {
            pending = null
            writer.async { action() }
        }

        const val UNCONFIRMED = "Delivery is unconfirmed. Retry the original message to check its status."
    }

    private fun digest(key: List<String>) = MessageDigest.getInstance("SHA-256")
        .digest(OrbJSON.stringify(key).toByteArray()).joinToString("") { "%02x".format(it) }
    private val dir = File(root, digest(scope.key))
    private val account = listOf(scope.server, scope.account)
    private val handoff by lazy { File(root, "handoff-${digest(account)}.json") }
    private val manifest = File(dir, "send-v1.json")

    private data class State(
        val counter: ULong = 0u,
        val draft: OrbDict? = null,
        val intents: List<OrbSendIntent> = emptyList()
    )

    private fun read(): State {
        recoverHandoff()
        return snapshot()
    }

    private fun snapshot(): State {
        if (!manifest.exists()) return State()
        val data = checkNotNull(OrbJSON.dict(OrbJSON.parse(manifest.readBytes())))
        check(data["scope"] == scope.key)
        val intents = (data["intents"] as List<*>).map {
            val item = checkNotNull(OrbJSON.dict(it))
            OrbSendIntent(item["id"] as String, (item["revision"] as String).toULong(),
                item["json"] as String, item["phase"] as Int, item["continued"] == true)
        }
        return State((data["counter"] as String).toULong(), data["draft"]?.let { checkNotNull(OrbJSON.dict(it)) }, intents)
    }

    private fun replace(file: File, bytes: ByteArray) {
        file.parentFile!!.mkdirs()
        val tmp = File(file.parentFile, file.name + ".tmp")
        java.io.FileOutputStream(tmp).use { it.write(bytes); it.fd.sync() }
        Files.move(tmp.toPath(), file.toPath(), StandardCopyOption.ATOMIC_MOVE, StandardCopyOption.REPLACE_EXISTING)
    }

    private fun save(state: State) {
        val json = OrbJSON.stringify(mapOf(
            "scope" to scope.key, "counter" to state.counter.toString(), "draft" to state.draft,
            "intents" to state.intents.map { mapOf("id" to it.id, "revision" to it.revision.toString(),
                "json" to it.json, "phase" to it.phase, "continued" to it.continued) }
        ))
        check(json != "{}")
        replace(manifest, json.toByteArray())
        val keep = OrbJSON.dictList(state.draft?.get("files")).map { it["id"] }.toSet()
        dir.listFiles()?.filter { it.extension == "attachment" && it.nameWithoutExtension !in keep }?.forEach { it.delete() }
    }

    private fun attachment(id: String): File {
        require(UUID.fromString(id).toString() == id)
        return File(dir, "$id.attachment")
    }

    fun restore() = transaction {
        val draft = read().draft ?: return@transaction null
        OrbSendDraft(draft["text"] as String, OrbJSON.dictList(draft["files"]).map {
            val id = it["id"] as String
            OrbPendingAttachment(id, it["name"] as String, it["mime"] as String, attachment(id).readBytes(), null)
        }, draft["mode"] as String, draft["edit"] as? String, draft["token"] as String, draft["queuedText"] as? String)
    }

    fun edit(draft: OrbSendDraft): Deferred<Unit> = synchronized(writer) {
        val last = pending
        if (last != null && last.owner === this) {
            last.draft = draft
            return@synchronized last.result
        }
        val batch = Pending(this, draft)
        pending = batch
        batch.result = writer.async {
            val latest = synchronized(writer) {
                if (pending === batch) pending = null
                batch.draft
            }
            persist(latest)
        }
        batch.result
    }

    private fun persist(draft: OrbSendDraft) {
        val state = read()
        check(state.counter != ULong.MAX_VALUE)
        val files = draft.files.map {
            val file = attachment(it.id)
            if (!file.exists()) replace(file, it.data)
            mapOf("id" to it.id, "name" to it.filename, "mime" to it.mimeType)
        }
        save(state.copy(counter = state.counter + 1u, draft = mapOf("token" to draft.token, "text" to draft.text,
            "files" to files, "edit" to draft.edit, "queuedText" to draft.queuedText, "mode" to draft.mode)))
    }

    /** First-turn creation is a separate endpoint. Only its validated result
     * consumes the submitted draft. Handoff of a replacement writes it to the
     * new mission before retiring the launcher copy. */
    suspend fun adopt(destination: OrbSendJournal, current: OrbSendDraft, submitted: String?,
                      previousToken: String? = null): Boolean {
        require(scope.composer == "launch" && destination.scope.composer == "main")
        require(scope.server == destination.scope.server && scope.account == destination.scope.account)
        require(root == destination.root)
        return transaction {
            val state = read()
            if (state.draft?.get("token") != current.token) return@transaction false
            if (current.token == submitted) {
                save(state.copy(draft = null))
                return@transaction false
            }
            val record = OrbJSON.stringify(mapOf("account" to account, "from" to scope.mission,
                "to" to destination.scope.mission, "token" to current.token, "previous" to previousToken))
            check(record != "{}")
            replace(handoff, record.toByteArray())
            if (!recoverHandoff()) throw OrbError("Mission created. Your new text is still in the launch draft because the destination draft changed.")
            true
        }.await()
    }

    // One writer means at most one unfinished transfer per account. Both
    // endpoints replay it before exposing a draft, whichever reopens first.
    private fun recoverHandoff(): Boolean {
        if (!handoff.exists()) return true
        val record = checkNotNull(OrbJSON.dict(OrbJSON.parse(handoff.readBytes())))
        check(record["account"] == account)
        val token = record["token"] as String
        val source = OrbSendJournal(root, scope.copy(mission = record["from"] as String, composer = "launch"))
        val target = OrbSendJournal(root, scope.copy(mission = record["to"] as String, composer = "main"))
        val from = source.snapshot()
        val draft = from.draft
        if (draft != null && draft["token"] == token) {
            val to = target.snapshot()
            if (to.draft?.get("token") != token) {
                // Initial copy requires an empty destination. Repeated typing
                // can replace only the exact draft our preceding pass moved.
                val previous = record["previous"] as String?
                val unchanged = if (previous == null) to.draft == null else to.draft?.get("token") == previous
                if (!unchanged) {
                    check(handoff.delete())
                    return false
                }
                check(to.counter != ULong.MAX_VALUE)
                for (file in OrbJSON.dictList(draft["files"])) {
                    val id = file["id"] as String
                    target.replace(target.attachment(id), source.attachment(id).readBytes())
                }
                target.save(to.copy(counter = to.counter + 1u, draft = draft))
            }
            source.save(from.copy(draft = null))
        }
        check(handoff.delete())
        return true
    }

    private fun State.unresolved() = intents.lastOrNull {
        it.revision != 0uL && it.phase in 0..1 && !it.continued
    }

    fun previous(token: String) = transaction {
        val state = read()
        if (state.draft?.get("token") != token) null
        else state.unresolved()?.takeIf { it.revision != state.counter }
    }

    fun current(token: String) = transaction {
        val state = read()
        if (state.draft?.get("token") != token) null
        else state.intents.singleOrNull { it.revision == state.counter && it.phase != 2 }
    }

    fun prepare(token: String?, body: OrbDict, continueAfter: String? = null) = transaction {
        val state = read()
        val id = body["client_message_id"] as String
        require(scope.composer == "main" && id.isNotBlank() && body["mission_id"] == scope.mission)
        if (token != null) {
            check(state.draft?.get("token") == token) { "Draft changed. Review it before sending." }
            check(state.intents.none { it.revision == state.counter && it.phase != 2 }) { UNCONFIRMED }
            state.unresolved()?.let { check(it.id == continueAfter) { UNCONFIRMED } }
        }
        check(state.intents.none { it.id == id })
        // An explicit new attempt after a refusal owns a new revision. A late
        // echo of the old ID can no longer clear the new send's draft.
        val replacing = token != null && state.intents.any { it.revision == state.counter }
        check(!replacing || state.counter != ULong.MAX_VALUE)
        val counter = if (replacing) state.counter + 1u else state.counter
        val intent = OrbSendIntent(id, if (token == null) 0u else counter, OrbJSON.stringify(body))
        check(intent.json != "{}")
        val retained = state.intents.map {
            if (token != null && it.id == continueAfter) it.copy(continued = true) else it
        }
        save(state.copy(counter = counter, intents = retained + intent))
        intent
    }

    suspend fun dispatch(
        intent: OrbSendIntent,
        send: suspend (id: String, rawBody: String) -> OrbDict?
    ): Pair<OrbDict, String?> {
        // Recheck after a retry's preflight. A canonical echo may already have retired it.
        check(transaction { intent in read().intents && intent.phase in 0..1 }.await()) {
            "Message status changed. Refresh the conversation."
        }
        val receipt = try {
            send(intent.id, intent.json)
        } catch (e: Exception) {
            // HTTP errors cannot positively acknowledge a send.
            val refusal = (e as? OrbError)?.body?.let { OrbJSON.dict(OrbJSON.parse(it)) }
                ?.takeIf { raw ->
                    val evidence = OrbSendEvidence(raw)
                    raw["message_accepted"] == false && evidence.receiptId == intent.id && evidence.matches(scope)
                }
            settle(scope, intent.id, refusal ?: mapOf("id" to intent.id)).await()
            throw e
        }
        val result = settle(scope, intent.id, receipt).await()
        if (result?.phase == 2) throw OrbError("Message refused. Review your draft before sending again.")
        val evidence = receipt?.let { OrbSendEvidence(it) }
        if (receipt == null || receipt["message_accepted"] != true ||
            evidence == null || evidence.receiptId != intent.id || !evidence.matches(scope) ||
            result != null && result.phase != 3) throw OrbError(UNCONFIRMED)
        return receipt to result?.cleared
    }

    /** Evidence must come from the captured request or canonical user event,
     * never from a queue disappearance, local optimistic row or equal text. */
    fun settle(account: OrbSendScope, id: String, receipt: OrbDict?) = transaction {
        val state = read()
        val intent = state.intents.singleOrNull { it.id == id } ?: return@transaction null
        val key = receipt?.let { OrbSendEvidence(it) }
        val same = account == scope && key?.receiptId == id && key.matches(scope)
        val evidence = when (receipt?.get("message_accepted")) {
            true -> 1
            false -> 2
            else -> 3
        }
        check(OrbKernel.nativeLoaded) { "Send confirmation unavailable." }
        val code = OrbKernel.orbSendReconcileStep(1, intent.phase, evidence, if (id.isNotBlank()) 1 else 0,
            if (same) 1 else 0, if (state.draft != null && intent.revision != 0uL) 1 else 0,
            intent.revision.toLong(), state.counter.toLong())
        check(code in 0..3 || code == 7) { "Unsupported send confirmation." }
        val phase = code and 3
        val clear = code and 4 != 0
        if (phase != intent.phase || clear) {
            val next = state.intents.mapNotNull {
                if (it.id != id) it else if (phase == 3) null else it.copy(phase = phase)
            }
            save(state.copy(draft = if (clear) null else state.draft, intents = next))
        }
        OrbSendResult(phase, if (clear) state.draft?.get("token") as? String else null)
    }

    fun echoedIds(events: List<OrbRow>) = transaction {
        val ids = read().intents.map { it.id }.toSet()
        if (ids.isEmpty()) return@transaction emptyList()
        events.mapNotNull { event ->
            val raw = event.raw
            val key = OrbSendEvidence(raw)
            val seq = raw["sequence"]
            if (raw["event_type"] != "user_message" ||
                !key.delivered() || !key.matches(scope) || !(seq is Int && seq > 0 || seq is Long && seq > 0L)
            ) null else key.echoId?.takeIf { it in ids }
        }.distinct()
    }
}

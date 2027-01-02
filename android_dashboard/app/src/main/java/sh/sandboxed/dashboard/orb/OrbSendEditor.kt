package sh.sandboxed.dashboard.orb

import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.setValue
import kotlin.reflect.KProperty
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.launch

/** Each mission gets its own editor. A late callback can only change its
 * original editor, and only while the original edit token is still displayed. */
internal class OrbSendEditor(
    val journal: OrbSendJournal,
    private val ui: CoroutineScope,
    initial: OrbSendDraft? = null,
    private val fail: (String) -> Unit
) {
    var draft by mutableStateOf(initial ?: OrbSendDraft())
        private set

    // Hide the submitted revision without writing a blank draft to the journal.
    private var submittedToken by mutableStateOf<String?>(null)
    var isSending by mutableStateOf(false)
        private set
    val pending get() = submittedToken == draft.token

    fun beginSend(token: String? = null) {
        submittedToken = token
        isSending = true
    }

    // Menu actions can run before the next recomposition updates disabled state.
    fun tryBeginCommand(token: String? = null): Boolean {
        if (isSending || (token != null && draft.token != token)) return false
        beginSend(token)
        return true
    }

    // A menu command never consumes the field. A typed command consumes only its own text.
    fun acceptCommand(token: String?) {
        if (token != null && ownsSend(token) && draft.token == token) update(draft.copy(text = ""))
    }

    fun ownsSend(token: String?) = isSending && submittedToken == token

    fun finishSend(token: String? = null) {
        if (!ownsSend(token)) return
        submittedToken = null
        isSending = false
    }

    operator fun getValue(owner: Any?, property: KProperty<*>) = draft.queuedText ?: draft.text
    operator fun setValue(owner: Any?, property: KProperty<*>, value: String) =
        update(if (draft.queuedText == null) draft.copy(text = value) else draft.copy(queuedText = value))

    val visibleFiles get() = if (draft.edit == null) draft.files else emptyList()

    fun editQueue(id: String, text: String) {
        update(draft.copy(edit = id, queuedText = text))
    }

    fun update(next: OrbSendDraft) {
        draft = next.copy(token = java.util.UUID.randomUUID().toString())
        val write = journal.edit(draft)
        ui.launch {
            try { write.await() }
            catch (e: CancellationException) { throw e }
            catch (_: Exception) { fail("Could not save your draft. Check available storage.") }
        }
    }

    fun finishQueueEdit(id: String, token: String, outcome: OrbEditOutcome) {
        if (outcome == OrbEditOutcome.Edited && draft.token == token) detachQueue(id)
    }

    fun detachQueue(id: String) {
        if (draft.edit == id) update(draft.copy(edit = null, queuedText = null))
    }

    suspend fun restore() {
        val token = draft.token
        val restored = journal.restore().await() ?: return
        if (draft.token == token) draft = restored
    }

    suspend fun adopt(destination: OrbSendJournal, submitted: String?) {
        val store = journal
        // The user can keep typing while the new mission is created. Never
        // discard an edit that appeared while its predecessor was saved.
        var previousToken: String? = null
        while (true) {
            val current = draft
            if (store.adopt(destination, current, submitted, previousToken)) {
                previousToken = current.token
            }
            if (draft.token == current.token) return
        }
    }

    fun clearIfCurrent(token: String?) {
        if (token == null) return
        if (draft.token == token) draft = OrbSendDraft(mode = draft.mode)
        // Release only the acknowledged send, even if a newer edit is already visible.
        finishSend(token)
    }

    suspend fun echoes(rows: List<OrbRow>) {
        val store = journal
        for (id in store.echoedIds(rows).await()) {
            val receipt = mapOf("id" to id, "message_accepted" to true)
            clearIfCurrent(store.settle(store.scope, id, receipt).await()?.cleared)
        }
    }

    suspend fun post(core: OrbCore, intent: OrbSendIntent): OrbDict {
        val store = journal
        val token = core.token
        check(store.scope.server == core.baseURL.trim().trimEnd('/') && store.scope.account == sessionIdentity(token))
        val (receipt, cleared) = store.dispatch(intent) { id, json ->
            OrbJSON.dict(core.request("/api/control/message", method = "POST", rawBody = json,
                headers = mapOf("Idempotency-Key" to id), explicitBaseURL = store.scope.server, explicitToken = token))
        }
        clearIfCurrent(cleared)
        return receipt
    }
}

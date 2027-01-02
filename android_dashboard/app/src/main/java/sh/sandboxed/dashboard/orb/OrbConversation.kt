package sh.sandboxed.dashboard.orb

import kotlinx.coroutines.sync.withLock

import android.app.Activity
import android.content.Intent
import android.net.Uri
import android.speech.RecognizerIntent
import androidx.activity.compose.rememberLauncherForActivityResult
import androidx.activity.result.contract.ActivityResultContracts
import androidx.compose.foundation.background
import androidx.compose.foundation.border
import androidx.compose.foundation.interaction.DragInteraction
import androidx.compose.foundation.combinedClickable
import androidx.compose.foundation.horizontalScroll
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.PaddingValues
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.heightIn
import androidx.compose.foundation.layout.imePadding
import androidx.compose.foundation.layout.navigationBarsPadding
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.layout.widthIn
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.items
import androidx.compose.foundation.lazy.rememberLazyListState
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.text.BasicTextField
import androidx.compose.foundation.text.KeyboardOptions
import androidx.compose.ui.text.input.KeyboardCapitalization
import androidx.compose.animation.animateContentSize
import androidx.compose.ui.platform.testTag
import androidx.compose.material.icons.filled.DeleteOutline
import androidx.compose.material.icons.filled.Folder
import androidx.compose.material.icons.filled.KeyboardArrowDown
import androidx.compose.foundation.verticalScroll
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.automirrored.filled.ArrowBack
import androidx.compose.material.icons.filled.Add
import androidx.compose.material.icons.filled.AlternateEmail
import androidx.compose.material.icons.filled.ArrowUpward
import androidx.compose.material.icons.filled.AttachFile
import androidx.compose.material.icons.filled.Build
import androidx.compose.material.icons.filled.Pause
import androidx.compose.material.icons.filled.CallSplit
import androidx.compose.material.icons.filled.Check
import androidx.compose.material.icons.filled.Autorenew
import androidx.compose.material.icons.filled.CheckCircle
import androidx.compose.material.icons.filled.ChevronRight
import androidx.compose.material.icons.filled.Close
import androidx.compose.material.icons.filled.Cloud
import androidx.compose.material.icons.filled.Dns
import androidx.compose.material.icons.filled.Laptop
import androidx.compose.material.icons.filled.PhoneAndroid
import androidx.compose.material.icons.filled.Code
import androidx.compose.material.icons.filled.ContentCopy
import androidx.compose.material.icons.filled.Description
import androidx.compose.material.icons.filled.Edit
import androidx.compose.material.icons.filled.ExpandLess
import androidx.compose.material.icons.filled.ExpandMore
import androidx.compose.material.icons.filled.Flag
import androidx.compose.material.icons.filled.Image
import androidx.compose.material.icons.filled.Archive
import androidx.compose.material.icons.filled.DriveFileMove
import androidx.compose.material.icons.filled.ListAlt
import androidx.compose.material.icons.filled.Mic
import androidx.compose.material.icons.filled.MoreHoriz
import androidx.compose.material.icons.filled.OpenInNew
import androidx.compose.material.icons.filled.PhotoLibrary
import androidx.compose.material.icons.filled.Psychology
import androidx.compose.material.icons.filled.RadioButtonUnchecked
import androidx.compose.material.icons.filled.Schedule
import androidx.compose.material.icons.filled.Search
import androidx.compose.material.icons.filled.Share
import androidx.compose.material.icons.filled.Stop
import androidx.compose.material.icons.filled.Terminal
import androidx.compose.material.icons.filled.Tune
import androidx.compose.material.icons.filled.Unarchive
import androidx.compose.material3.AlertDialog
import androidx.compose.material3.LocalTextStyle
import androidx.compose.material3.CircularProgressIndicator
import androidx.compose.material3.DropdownMenu
import androidx.compose.material3.DropdownMenuItem
import androidx.compose.material3.ExperimentalMaterial3Api
import androidx.compose.material3.HorizontalDivider
import androidx.compose.material3.Icon
import androidx.compose.material3.ModalBottomSheet
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.material3.rememberModalBottomSheetState
import androidx.compose.runtime.Composable
import androidx.compose.runtime.DisposableEffect
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.collectAsState
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableIntStateOf
import androidx.compose.runtime.mutableLongStateOf
import androidx.compose.runtime.mutableStateListOf
import androidx.compose.runtime.mutableStateMapOf
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberCoroutineScope
import androidx.compose.runtime.setValue
import androidx.compose.runtime.snapshotFlow
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.draw.clipToBounds
import androidx.compose.ui.draw.drawWithContent
import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.geometry.Size
import androidx.compose.ui.graphics.Brush
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.SolidColor
import androidx.compose.ui.graphics.vector.ImageVector
import androidx.compose.ui.platform.LocalContext
import androidx.lifecycle.Lifecycle
import androidx.lifecycle.compose.LocalLifecycleOwner
import androidx.lifecycle.repeatOnLifecycle
import androidx.compose.ui.text.TextStyle
import androidx.compose.ui.text.font.FontFamily
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.async
import kotlinx.coroutines.coroutineScope
import kotlinx.coroutines.delay
import kotlinx.coroutines.ensureActive
import kotlinx.coroutines.isActive
import kotlinx.coroutines.launch
import kotlinx.coroutines.withContext
import okhttp3.sse.EventSource
import java.util.UUID
import java.util.concurrent.atomic.AtomicBoolean

enum class OrbComposeMode(
    val id: String,
    val label: String,
    val subtitle: String,
    val badge: String?,
    val slashTrigger: String
) {
    Message("message", "Message", "Standard interactive turn", null, "/message"),
    Plan("plan", "Plan", "Draft a plan and ask before editing", "Plan", "/plan"),
    Goal("goal", "Goal", "Autonomous multi-step loop until verified", "Goal", "/goal");

    fun wrapPrompt(raw: String): String {
        val text = raw.trim()
        return when (this) {
            Message -> text
            Plan -> if (text.startsWith("/plan", ignoreCase = true)) text else "/plan $text"
            Goal -> if (text.startsWith("/goal", ignoreCase = true)) text else "/goal $text"
        }
    }
}

data class OrbTodoEntry(
    val id: String,
    val content: String,
    val status: String
)

/** What a running turn shows while it has no activity to list. */
enum class OrbActivityLoad {
    Loading, Retry;

    companion object {
        const val STALL_MS = 8_000L

        fun of(live: Boolean, empty: Boolean, read: Boolean, failed: Boolean, stalled: Boolean): OrbActivityLoad? = when {
            !live || !empty -> null
            failed || (!read && stalled) -> Retry
            !read -> Loading
            else -> null
        }
    }
}

data class OrbWorkStep(
    val id: String,
    val kind: Kind,
    val title: String,
    val detail: String?,
    val filePath: String?,
    val callId: String? = null
) {
    enum class Kind {
        Thinking,
        Read,
        Edit,
        Command,
        Search,
        Tool
    }
}

sealed class OrbTurn(open val id: String) {
    data class User(
        override val id: String,
        val text: String,
        val timestamp: String?,
        val isPending: Boolean = false,
        val senderUsername: String? = null,
    ) : OrbTurn(id)

    data class Assistant(
        override val id: String,
        val text: String,
        val timestamp: String?,
        val isStreaming: Boolean = false
    ) : OrbTurn(id)

    data class WorkFold(
        override val id: String,
        val steps: List<OrbWorkStep>,
        val isLive: Boolean,
        val startedAt: String?,
        /** Assistant text written between this work's tool calls (see OrbNarration). */
        val narration: List<String> = emptyList()
    ) : OrbTurn(id)

    data class Wake(
        override val id: String,
        val text: String,
        val timestamp: String?
    ) : OrbTurn(id)
}

object OrbTimelineBuilder {
    /** The transcript without the streaming reply, and the stored answers it dedupes against. */
    data class Base(val turns: List<OrbTurn>, val storedAnswers: List<String>)

    fun build(
        messages: List<OrbRow>,
        events: List<OrbRow>,
        streamingText: String,
        isLive: Boolean,
        startedAt: String?
    ): List<OrbTurn> = withStreaming(buildBase(messages, events, streamingText.isNotEmpty(), isLive, startedAt), streamingText)

    /**
     * The screen's timeline: [base] plus an empty streaming placeholder while text streams.
     * The placeholder's item reads the live text itself ([OrbLiveReply]), so a frame of deltas
     * recomposes that item only.
     */
    fun withLiveBubble(base: Base, hasStreamingText: Boolean): List<OrbTurn> =
        if (!hasStreamingText) base.turns
        else OrbTranscriptGates.ensureUniqueTurns(
            base.turns + OrbTurn.Assistant(id = "streaming-assistant", text = "", timestamp = null, isStreaming = true)
        )

    /** The streaming reply on top of [base] (tests, one-off snapshots). */
    fun withStreaming(base: Base, streamingText: String): List<OrbTurn> {
        // Live text the stored history already holds is not shown twice (reloads, SSE replays).
        val liveText = OrbSendFlow.dedupeLiveText(streamingText, base.storedAnswers)
        if (liveText.trim().isEmpty()) return base.turns
        return OrbTranscriptGates.ensureUniqueTurns(
            base.turns + OrbTurn.Assistant(id = "streaming-assistant", text = liveText, timestamp = null, isStreaming = true)
        )
    }

    fun buildBase(
        messages: List<OrbRow>,
        events: List<OrbRow>,
        hasStreamingText: Boolean,
        isLive: Boolean,
        startedAt: String?,
        /** Unmarked thoughts are pieces: rows cached from Claude or Pi before Core marked them. */
        thoughtPieces: Boolean = false,
        onAssistant: ((OrbRow, OrbTurn.Assistant) -> Unit)? = null,
    ): Base {
        val turns = mutableListOf<OrbTurn>()
        val pendingWork = mutableListOf<OrbWorkStep>()
        // The pieces of the thought at the end of `pendingWork`, by log sequence.
        val pieces = mutableListOf<Pair<Long, String>>()

        fun addThought(ev: OrbRow, data: OrbDict, text: String) {
            fun step(id: String, body: String) = OrbWorkStep(
                id = id,
                kind = OrbWorkStep.Kind.Thinking,
                title = OrbJSON.cleanTitle(body).take(80),
                detail = body,
                filePath = null
            )
            val thought = OrbTranscriptLattice.thoughtField(ev, "thought_id") as? String
            if (!thought.isNullOrEmpty()) {
                val id = "thought-$thought"
                val index = pendingWork.indexOfLast { it.id == id }
                if (index < 0) pendingWork.add(step(id, text))
                // A shortened copy never replaces the full thought.
                else if (text.length > pendingWork[index].detail.orEmpty().length) pendingWork[index] = step(id, text)
                return
            }
            if (OrbTranscriptLattice.thoughtField(ev, "fragment") != true && !thoughtPieces) {
                pendingWork.add(step(ev.id, text))
                return
            }
            val at = ev.sequenceLong() ?: Long.MAX_VALUE
            // A page merges pieces into one row that says where it starts.
            val from = (OrbTranscriptLattice.thoughtField(ev, "from_sequence") as? Number)?.toLong() ?: at
            // Not trimmed: the space between two words can be a piece's last character.
            val piece = (data["content"] as? String) ?: (ev.raw["content"] as? String).orEmpty()
            val open = pendingWork.lastOrNull()?.takeIf { it.id.startsWith("pieces-") }
            if (open == null) pieces.clear()
            // A shortened copy never replaces pieces that say more.
            else if (pieces.filter { it.first >= from }.sumOf { it.second.length } > piece.length) return
            pieces.removeAll { it.first >= from }
            pieces.add(from to piece)
            val joined = step(open?.id ?: "pieces-$from", pieces.joinToString("") { it.second })
            if (open == null) pendingWork.add(joined) else pendingWork[pendingWork.lastIndex] = joined
        }

        fun flushWork(live: Boolean, indexSeed: Int) {
            if (pendingWork.isEmpty()) return
            turns.add(
                OrbTurn.WorkFold(
                    id = "work-$indexSeed-${pendingWork.first().id}",
                    steps = pendingWork.toList(),
                    isLive = live,
                    startedAt = startedAt
                )
            )
            pendingWork.clear()
        }

        val streamItems = mutableListOf<OrbStreamItem>()
        val assistantTexts = mutableMapOf<String, String>()
        if (events.isNotEmpty()) {
            events.forEachIndexed { evIdx, ev ->
                val type = (ev.str("type", "event_type", "kind") ?: "").lowercase()
                val data = ev.dict("data") ?: ev.raw
                val meta = ev.dict("metadata") ?: OrbJSON.dict(data["metadata"]) ?: emptyMap()
                val queued = OrbJSON.bool(meta, "queued") == true || OrbJSON.bool(data, "queued") == true
                val itemKey = OrbTranscriptLattice.identity(ev)
                when {
                    (type == "user_message" || type == "user") && !queued -> streamItems.add(OrbStreamItem.User(itemKey))
                    type.contains("think") || type == "reasoning" -> streamItems.add(OrbStreamItem.Think(itemKey))
                    type.contains("tool_call") || type == "tool_use" || type == "tool" || type == "action" -> {
                        val name = OrbJSON.str(data, "name", "tool", "tool_name", "action") ?: ev.str("name", "tool", "tool_name")
                        if (name != null) streamItems.add(OrbStreamItem.Tool(itemKey, name))
                    }
                    type == "assistant_message" || type == "assistant_message_canonical" -> {
                        val text = OrbJSON.str(data, "content", "text", "message") ?: ev.str("content", "text", "message") ?: ""
                        if (ev.messageSuccess() == true) {
                            streamItems.add(OrbStreamItem.Text(itemKey, text))
                            assistantTexts[itemKey] = text
                        }
                    }
                    type == "tool_result" || type.contains("delta") || type == "text_op" -> Unit
                    else -> streamItems.add(OrbStreamItem.Other(itemKey))
                }
                when {
                    (type == "user_message" || type == "user") && !queued -> pendingWork.clear()
                    type.contains("think") || type == "reasoning" -> {
                        val text = OrbJSON.str(data, "thinking", "content", "text", "summary")
                            ?: ev.str("thinking", "content", "text") ?: "Thinking…"
                        addThought(ev, data, text)
                    }
                    type.contains("tool_call") || type == "tool_use" || type == "tool" || type == "action" -> {
                        val step = parseToolStep(ev, data)
                        if (step != null) pendingWork.add(step.copy(callId = OrbJSON.str(data, "tool_call_id", "call_id")
                            ?: ev.str("tool_call_id", "call_id") ?: OrbJSON.str(meta, "tool_call_id", "call_id")))
                    }
                }
            }
        }

        // Deduplicate consecutive identical/retry assistant messages (matching iOS history logic)
        val deduplicatedMessages = mutableListOf<OrbRow>()
        // Preserve source identity through projection only for an explicit probe.
        // Equal rows may have different provenance after a live replacement.
        val sources = onAssistant?.let { java.util.IdentityHashMap<OrbRow, OrbRow>() }
        val merged = OrbConversationHistory.merge(messages, events, onProjected = sources?.let { map ->
            { event, projected -> map[projected] = event }
        })
        for (msg in OrbConversationHistory.visible(merged).flatMap { OrbForkContext.expand(it) }) {
            val role = (msg.str("role", "sender", "author") ?: "assistant").lowercase()
            val text = (msg.str("content", "text", "message") ?: "").trim()
            if ((role == "assistant" || role == "agent") && deduplicatedMessages.isNotEmpty()) {
                val prev = deduplicatedMessages.last()
                val prevRole = (prev.str("role", "sender", "author") ?: "assistant").lowercase()
                val prevText = (prev.str("content", "text", "message") ?: "").trim()
                if (prevRole == "assistant" || prevRole == "agent") {
                    val sharedLen = minOf(160, minOf(prevText.length, text.length))
                    val prefixMatch = msg.int("sequence") == null && sharedLen >= 80 && prevText.take(sharedLen) == text.take(sharedLen)
                    if ((text.isNotEmpty() && prevText == text) || prefixMatch) {
                        deduplicatedMessages[deduplicatedMessages.lastIndex] = msg
                        continue
                    }
                }
            }
            deduplicatedMessages.add(msg)
        }

        // Narration (text between the active/last turn's tool calls) folds into the work, not the transcript.
        val lastStreamUserIdx = streamItems.indexOfLast { it is OrbStreamItem.User }
        val currentTurnStreamKeys = streamItems.subList(lastStreamUserIdx + 1, streamItems.size).mapTo(mutableSetOf()) { it.key }
        val narrationTexts = OrbNarration.narrationKeys(streamItems)
            .filter { it in currentTurnStreamKeys }
            .mapNotNull { assistantTexts[it]?.trim() }
            .filter { it.isNotEmpty() }
        val narrationSet = narrationTexts.toSet()
        val lastUserMsgIdx = deduplicatedMessages.indexOfLast {
            (it.str("role", "sender", "author") ?: "assistant").lowercase() in setOf("user", "operator", "human")
        }
        var lastAssistantTurnIndex = -1
        if (deduplicatedMessages.isNotEmpty()) {
            deduplicatedMessages.forEachIndexed { idx, msg ->
                val role = (msg.str("role", "sender", "author") ?: "assistant").lowercase()
                val text = msg.str("content", "text", "message") ?: ""
                val ts = msg.str("created_at", "timestamp", "updated_at")
                if (role == "user" || role == "operator" || role == "human") {
                    if (text.isNotEmpty()) {
                        val presentation = OrbJSON.str(msg.dict("metadata"), "presentation")
                        if (presentation?.let { it != "user" } ?: isControllerWake(text)) {
                            turns.add(OrbTurn.Wake("wake-${OrbTranscriptLattice.identity(msg)}", text, ts))
                        } else {
                            val sender = (msg.str("sender_username") ?: OrbJSON.str(msg.dict("metadata"), "sender_username"))
                                ?.trim()?.takeIf { it.isNotEmpty() }
                            turns.add(OrbTurn.User("u-${OrbTranscriptLattice.identity(msg)}", text, ts, senderUsername = sender))
                        }
                    }
                } else if (role == "assistant" || role == "agent") {
                    if (idx > lastUserMsgIdx && pendingWork.isEmpty()) {
                        val toolCalls = msg.rows("tool_calls")
                        toolCalls.forEach { tc ->
                            parseToolStep(tc, tc.raw)?.let { pendingWork.add(it) }
                        }
                    }
                    val foldedInCurrentTurn = idx > lastUserMsgIdx && narrationSet.isNotEmpty() && text.trim() in narrationSet
                    val goalStripped = OrbRemoteGoal.confirmedGoalAnswer(text)
                    val displayText = goalStripped ?: text
                    if (displayText.trim().isNotEmpty() && !OrbActivityCompaction.isPlaceholderTurn(displayText) && !foldedInCurrentTurn) {
                        lastAssistantTurnIndex = turns.size
                        val turn = OrbTurn.Assistant("a-${OrbTranscriptLattice.identity(msg)}", displayText, ts)
                        turns.add(turn)
                        sources?.get(msg)?.let { onAssistant?.invoke(it, turn) }
                    }
                }
            }
        }

        val turnStartedAt = deduplicatedMessages
            .lastOrNull { (it.str("role", "sender", "author") ?: "").lowercase() in setOf("user", "operator", "human") }
            ?.str("created_at", "timestamp", "time")
            ?: startedAt

        val cappedWork = if (pendingWork.size > 40) pendingWork.takeLast(40) else pendingWork.toList()
        if (cappedWork.isNotEmpty()) {
            val fold = OrbTurn.WorkFold(
                id = "work-fold-main",
                steps = cappedWork,
                isLive = isLive,
                startedAt = turnStartedAt,
                narration = narrationTexts
            )
            // Place completed work fold right before the final assistant response (or at bottom when live)
            if (!isLive && lastAssistantTurnIndex >= 0 && lastAssistantTurnIndex <= turns.size) {
                turns.add(lastAssistantTurnIndex, fold)
            } else {
                turns.add(fold)
            }
            pendingWork.clear()
        } else if (isLive && turns.none { it is OrbTurn.WorkFold && it.isLive }) {
            turns.add(
                OrbTurn.WorkFold(
                    id = "work-live-placeholder",
                    steps = emptyList(),
                    isLive = true,
                    startedAt = turnStartedAt
                )
            )
        }

        val messagePairs = deduplicatedMessages.map { msg ->
            val rawRole = (msg.str("role", "sender", "author") ?: "assistant").lowercase()
            val normalizedRole = if (rawRole in setOf("user", "operator", "human")) "user" else "assistant"
            normalizedRole to (msg.str("content", "text", "message") ?: "")
        }
        val storedAnswers = OrbSendFlow.currentTurnStoredAnswers(messagePairs, narrationSet)
        return Base(OrbTranscriptGates.ensureUniqueTurns(turns), storedAnswers)
    }

    private fun isControllerWake(text: String): Boolean {
        val trimmed = text.trim()
        return trimmed.startsWith("[CONTROLLER_WAKE]") ||
            trimmed.startsWith("[MISSION_COMPLETED]") ||
            trimmed.startsWith("[WEBHOOK:")
    }

    private fun parseToolStep(ev: OrbRow, data: OrbDict): OrbWorkStep? {
        val rawName = OrbJSON.str(data, "name", "tool", "tool_name", "action")
            ?: ev.str("name", "tool", "tool_name") ?: return null
        val lower = rawName.lowercase()
        val input = OrbJSON.dict(data["input"]) ?: OrbJSON.dict(data["arguments"]) ?: data
        val path = OrbJSON.str(input, "file_path", "path", "TargetFile", "AbsolutePath", "file")
        val cmd = OrbJSON.str(input, "command", "cmd", "CommandLine")
        val query = OrbJSON.str(input, "query", "pattern", "Query")

        return when {
            lower.contains("read") || lower.contains("view") || lower == "cat" -> {
                val shortPath = path?.substringAfterLast('/') ?: path ?: rawName
                OrbWorkStep(
                    id = ev.id,
                    kind = OrbWorkStep.Kind.Read,
                    title = "Read $shortPath",
                    detail = path,
                    filePath = path
                )
            }
            lower.contains("edit") || lower.contains("write") || lower.contains("replace") || lower.contains("patch") -> {
                val shortPath = path?.substringAfterLast('/') ?: path ?: rawName
                OrbWorkStep(
                    id = ev.id,
                    kind = OrbWorkStep.Kind.Edit,
                    title = "Edited $shortPath",
                    detail = path,
                    filePath = path
                )
            }
            lower.contains("bash") || lower.contains("exec") || lower.contains("run") || cmd != null -> {
                OrbWorkStep(
                    id = ev.id,
                    kind = OrbWorkStep.Kind.Command,
                    title = cmd?.lineSequence()?.firstOrNull()?.take(70) ?: "Ran command",
                    detail = cmd,
                    filePath = null
                )
            }
            lower.contains("grep") || lower.contains("search") || lower.contains("glob") || lower.contains("find") -> {
                OrbWorkStep(
                    id = ev.id,
                    kind = OrbWorkStep.Kind.Search,
                    title = if (query != null) "Searched \"$query\"" else "Searched codebase",
                    detail = query ?: path,
                    filePath = null
                )
            }
            else -> {
                OrbWorkStep(
                    id = ev.id,
                    kind = OrbWorkStep.Kind.Tool,
                    title = rawName,
                    detail = path ?: cmd ?: query,
                    filePath = path
                )
            }
        }
    }

    fun extractTodos(events: List<OrbRow>, mission: OrbRow?): List<OrbTodoEntry> {
        mission?.rows("todos")?.takeIf { it.isNotEmpty() }?.let { rows ->
            return rows.mapIndexed { idx, r ->
                OrbTodoEntry(
                    id = r.str("id") ?: "todo-$idx",
                    content = r.str("content", "title", "text") ?: "Task",
                    status = (r.str("status", "state") ?: "pending").lowercase()
                )
            }
        }
        for (ev in events.asReversed()) {
            val data = ev.dict("data") ?: ev.raw
            val name = (OrbJSON.str(data, "name", "tool", "tool_name") ?: "").lowercase()
            if (name.contains("todowrite") || name.contains("todo_write") || name == "todos") {
                val input = OrbJSON.dict(data["input"]) ?: OrbJSON.dict(data["arguments"]) ?: data
                val list = OrbJSON.dictList(input["todos"])
                if (list.isNotEmpty()) {
                    return list.mapIndexed { idx, item ->
                        OrbTodoEntry(
                            id = OrbJSON.str(item, "id") ?: "todo-$idx",
                            content = OrbJSON.str(item, "content", "title", "text") ?: "Task",
                            status = (OrbJSON.str(item, "status", "state") ?: "pending").lowercase()
                        )
                    }
                }
            }
        }
        return emptyList()
    }
}

data class OrbSlotWaitInfo(
    val label: String,
    val canForce: Boolean
)

fun orbSlotWaitInfo(row: OrbRow?): OrbSlotWaitInfo? {
    if (row == null) return null
    val job = row.dict("remote_job")
    val jobEnded = job != null && (
        OrbJSON.str(job, "phase") == "finished" ||
            OrbJSON.str(job, "finished_at") != null ||
            OrbJSON.str(job, "terminal_reason") != null
        )
    if (job != null && !jobEnded && OrbJSON.str(job, "node_state") == "queued") {
        val node = OrbJSON.str(job, "node_id") ?: row.str("remote_node_id")
        val label = if (node.isNullOrEmpty()) "Waiting for a free slot…" else "Waiting for a free slot on $node…"
        return OrbSlotWaitInfo(label = label, canForce = OrbJSON.bool(job, "forced") != true)
    }
    val status = (row.str("status", "state") ?: "").lowercase()
    val wait = row.dict("queue_wait")
    if ((status == "pending" || status == "queued") && OrbJSON.str(wait, "reason") == "waiting_for_slot") {
        val maxSlots = OrbJSON.int(wait, "slots_max") ?: 0
        val usedSlots = OrbJSON.int(wait, "slots_used") ?: maxSlots
        val label = if (maxSlots > 0) "Waiting for a free slot ($usedSlots/$maxSlots in use)…" else "Waiting for a free slot…"
        return OrbSlotWaitInfo(label = label, canForce = true)
    }
    return null
}

/**
 * One session's file views (Files sheet, Changes sheet, open file, workspace preview).
 * Owned per mission id: a fork, clone or new mission in the same page starts closed and
 * never asks the new workspace for the previous session's path.
 */
private class OrbConvFileState {
    var fileRef by mutableStateOf<OrbFileRef?>(null)
    var previewFilePath by mutableStateOf<String?>(null)
    var showFiles by mutableStateOf<Boolean>(false)
    var showChanges by mutableStateOf<Boolean>(false)
}

private class OrbConvUiFlags {
    var isStopping by mutableStateOf<Boolean>(false)
    var showAgentPicker by mutableStateOf<Boolean>(false)
    var showRenameDialog by mutableStateOf<Boolean>(false)
    var showShareDialog by mutableStateOf<Boolean>(false)
    var showMissionSettingsDialog by mutableStateOf<Boolean>(false)
    var renameDraft by mutableStateOf<String>("")
    var commandBanner by mutableStateOf<String?>(null)
}

private class OrbMissionScopedState {
    var missionBoard by mutableStateOf<OrbMissionBoardSummary?>(null)
    var dismissedQuestionId by mutableStateOf<String?>(null)
    var followUps by mutableStateOf<OrbFollowUpQueue>(OrbFollowUpQueue())
    var handoff by mutableStateOf<OrbHandoff?>(null)
    var isForcingSlot by mutableStateOf<Boolean>(false)
    var sharedFiles by mutableStateOf<List<OrbSharedFile>>(emptyList())
    var initialHandoffBackend by mutableStateOf<String?>(null)
    var settingsSaveJob by mutableStateOf<kotlinx.coroutines.Job?>(null)
    var settingsSaveGeneration by mutableStateOf<Int>(0)
    var settingsSyncedGeneration by mutableStateOf<Int>(0)
    var settingsRemoteRevision by mutableStateOf<Int>(0)
    var confirmedSettingsModel by mutableStateOf<String?>(null)
    var coalescedEventRefreshJob by mutableStateOf<kotlinx.coroutines.Job?>(null)
    var streamConnected by mutableStateOf<Boolean>(false)
    var followPinned by mutableStateOf<Boolean>(true)
    var visibleTurnLimit by mutableStateOf<Int>(24)
    var dismissedPlanReviewKeys by mutableStateOf<Set<String>>(emptySet())
    var isEditingPlanFeedback by mutableStateOf<Boolean>(false)
    var planFeedbackDraft by mutableStateOf<String>("")
    var dictationPhase by mutableStateOf<OrbAndroidDictationPhase>(OrbAndroidDictationPhase.Idle)
}

@OptIn(ExperimentalMaterial3Api::class, androidx.compose.foundation.ExperimentalFoundationApi::class)
@Composable
fun OrbConversationPage(
    core: OrbCore,
    project: OrbRow,
    initialMission: OrbRow?,
    initialFolder: String? = null,
    onOpenDocuments: ((String) -> Unit)? = null,
    onBack: () -> Unit,
    modifier: Modifier = Modifier
) {
    val context = LocalContext.current
    val lifecycleOwner = LocalLifecycleOwner.current
    val scope = rememberCoroutineScope()
    val allMissions by core.missions.collectAsState()
    val coreRestarting by core.coreRestarting.collectAsState()
    val placementVersion by core.placementVersion.collectAsState()
    val backends by core.backends.collectAsState()
    val backendModels by core.backendModels.collectAsState()
    val workspaces by core.workspaces.collectAsState()
    val nodes by core.nodes.collectAsState()
    val providers by core.providers.collectAsState()
    val repositories by core.repositories.collectAsState()
    val currentUser by core.currentUserFlow.collectAsState()
    val authMode by core.authModeFlow.collectAsState()
    val isAdmin = OrbCore.computeIsAdmin(authMode, currentUser)

    var currentMission by remember(initialMission?.id) { mutableStateOf(initialMission) }
    val missionId = currentMission?.id
    val mState = remember(missionId) { OrbMissionScopedState() }

    LaunchedEffect(missionId, project.id) {
        mState.missionBoard = null
        val id = missionId ?: return@LaunchedEffect
        try {
            val raw = core.fetchDict("/api/control/missions/${core.encodeComponent(id)}/board")
            if (!((raw["text"] as? String).orEmpty().isBlank())) mState.missionBoard = OrbMissionBoardSummary(id, currentMission?.str("title").orEmpty(), currentMission?.str("status", "state").orEmpty(), null, raw["updated_at"] as? String ?: "", (raw["text"] as? String).orEmpty().toByteArray().size, raw["text_sha256"] as? String ?: "")
        } catch (_: Exception) { }
    }

    LaunchedEffect(placementVersion, missionId) {
        if (placementVersion <= 0L || missionId == null) return@LaunchedEffect
        val state = OrbMissionTree.placementOf(missionId) ?: return@LaunchedEffect
        val cur = currentMission ?: return@LaunchedEffect
        val effProj = (state.optimisticProject ?: state.project).takeIf { it.isNotEmpty() }
        val effFolder = state.optimisticFolder ?: state.folder
        currentMission = OrbReadCache.patchRowPlacement(
            cur,
            OrbPlacementCommitItem(
                missionId = missionId,
                project = effProj,
                folder = effFolder,
                placementRevision = state.revision,
                explicitProject = true
            )
        )
    }

    val sideSystemContext = LocalContext.current
    var launchedLocallyId by remember { mutableStateOf<String?>(null) }
    var localSessionId by remember(missionId) { mutableStateOf<String?>(null) }

    val messagesCacheKey = remember(missionId) { "mission_msgs_${missionId ?: "new"}" }
    val eventsCacheKey = remember(missionId) { "mission_events_${missionId ?: "new"}" }

    val telemetry = remember(missionId) { OrbTranscriptLattice() }
    var contextUsage by remember(missionId) { mutableStateOf<OrbDict?>(null) }
    var rawGap by remember(missionId) { mutableStateOf<LongRange?>(null) }
    var appliedThrough by remember(missionId) { mutableStateOf<Long?>(null) }
    var messages by remember(missionId) {
        val cached = if (missionId != null) OrbReadCache.readMemoryRows(messagesCacheKey) else emptyList()
        val tail = if (cached.isEmpty() && missionId != null) {
            OrbJSON.dictList(OrbDisk.read("mission_tail_$missionId")).map { OrbRow(it) }
        } else emptyList()
        val seeded = if (cached.isNotEmpty()) cached else if (tail.isNotEmpty()) tail
            else (currentMission?.rows("history")?.takeIf { it.isNotEmpty() } ?: initialMission?.rows("history") ?: emptyList())
        if (cached.isEmpty() && tail.isEmpty() && seeded.isNotEmpty() && missionId != null) {
            OrbReadCache.saveRowsMemoryOnly(messagesCacheKey, seeded)
        }
        mutableStateOf(seeded)
    }
    var events by remember(missionId) {
        mutableStateOf(if (missionId != null) OrbReadCache.readMemoryRows(eventsCacheKey) else emptyList())
    }
    var livePlanFailure by remember(missionId) { mutableStateOf<String?>(null) }
    // "Verify with Google" on a turn Google refused pending verification (OrbAccountAction):
    // shown only when Core lists the account in full to this viewer (its owner or an admin).
    val accountAction = remember(events) { OrbAccountAction.latestTurn(events) }
    var verifiableAccount by remember(missionId) { mutableStateOf<OrbDict?>(null) }
    LaunchedEffect(accountAction, isAdmin) {
        verifiableAccount = null
        val action = accountAction ?: return@LaunchedEffect
        val providers = runCatching { core.fetchRows("/api/ai/providers", "providers").map { it.raw } }.getOrNull()
            ?: return@LaunchedEffect
        verifiableAccount = OrbAccountAction.verifiableAccount(action, providers, isAdmin)
    }
    // Streamed reply: deltas coalesce to one state change per frame (OrbStreamText.kt).
    val live = remember(missionId) { OrbLiveText(scope, frameDispatcher = Dispatchers.Default) }
    // False until the first history fetch for this mission settles, so an existing
    // conversation shows a loading row instead of the "Start a conversation" empty state.
    val fastReopen = remember(missionId) {
        missionId != null && OrbWarmSyncCoordinator.canSkipFullRefreshOnReopen(core, missionId)
    }
    var historySettled by remember(missionId) {
        mutableStateOf(missionId == null || fastReopen || launchedLocallyId == missionId)
    }

    val sendServer by core.baseURLFlow.collectAsState()
    val sendBearer by core.accountTokenFlow.collectAsState()
    val sendAccount = remember(sendBearer) { sessionIdentity(sendBearer) }
    val endpoint = sendServer.trim().trimEnd('/').ifEmpty { "local-only" }
    val sendScope = if (missionId != null) OrbSendScope(endpoint, sendAccount, missionId)
        else OrbSendScope(endpoint, sendAccount,
            OrbJSON.stringify(listOf(project.id, OrbMissionTree.normalizeFolder(initialFolder))), "launch")
    var errorMessage by remember(sendScope) { mutableStateOf<String?>(null) }
    var errorRemoteLog by remember(sendScope) { mutableStateOf<String?>(null) }
    var lastErrorWasSend by remember(sendScope) { mutableStateOf(false) }
    val journalRoot = remember(context) { java.io.File(context.noBackupFilesDir, "orb-sends") }
    var adopted by remember { mutableStateOf<Pair<OrbSendScope, OrbSendDraft>?>(null) }
    val editor = remember(sendScope, sendServer, sendAccount) {
        val store = OrbSendJournal(journalRoot, sendScope)
        OrbSendEditor(store, scope, adopted?.takeIf { it.first == sendScope }?.second) {
            errorRemoteLog = null
            lastErrorWasSend = false
            errorMessage = it
        }
    }
    val activeEditor by androidx.compose.runtime.rememberUpdatedState(editor)
    fun currentEditor() = editor === activeEditor && sendServer == core.baseURL && sendAccount == sessionIdentity(core.token)
    var inputText by editor
    val pendingAttachments = editor.visibleFiles
    val composeMode = OrbComposeMode.entries.firstOrNull { it.name == editor.draft.mode } ?: OrbComposeMode.Message
    LaunchedEffect(editor) {
        adopted = null
        try { editor.restore() }
        catch (e: kotlinx.coroutines.CancellationException) { throw e }
        catch (_: Exception) { errorMessage = "Could not restore the saved draft." }
    }
    var separateSend by remember(editor) { mutableStateOf<Pair<String, String>?>(null) }
    var showModePicker by remember { mutableStateOf(false) }
    val handoffTracker = remember(missionId) { OrbHandoffTracker() }
    val reducedMotion = orbReducedMotion()
    val isSending = editor.isSending
    val uiFlags = remember { OrbConvUiFlags() }
    // Shared files: chip previews, the Files tab, and shared_files metadata (size, url).
    val fileState = remember(missionId) { OrbConvFileState() }
    var sideAgentSession by remember(initialMission?.id) { mutableStateOf<OrbSideAgentSession?>(null) }

    var userExplicitlyPickedAgent by remember(currentMission?.id) { mutableStateOf(false) }
    // Agent configuration state
    var selectedBackend by remember(currentMission?.id, backends) {
        val rawBackend = currentMission?.str("backend", "harness", "backend_id")
        mutableStateOf(
            OrbAdminFormatting.normalizeCloudProvider(rawBackend, currentMission?.dict("cloud"))
                ?: rawBackend
                ?: backends.firstOrNull()?.str("id", "name")
                ?: "claudecode"
        )
    }
    var selectedModel by remember(currentMission?.id) {
        mutableStateOf(currentMission?.str("model_override", "model", "model_id") ?: "")
    }
    var selectedPermissionMode by remember(currentMission?.id) {
        mutableStateOf(OrbClaudePermissionMode.parse(currentMission?.str("permission_mode")))
    }
    var selectedWorktreeMode by remember(currentMission?.id) {
        mutableStateOf(OrbWorktreeLaunchMode.Auto)
    }
    var selectedCyber by remember(currentMission?.id) { mutableStateOf(OrbCyberMode.Automatic) }
    var cyberSelection by remember(currentMission?.id) { mutableStateOf<OrbCyberSelection?>(null) }
    var cyberLoading by remember(currentMission?.id) { mutableStateOf(currentMission != null) }
    LaunchedEffect(currentMission?.id, uiFlags.showAgentPicker, currentMission?.str("status")) {
        val id = currentMission?.id ?: return@LaunchedEffect
        if (!OrbCyberAccess.nativeCodex(currentMission?.str("backend"), currentMission?.dict("cloud"))) {
            cyberLoading = false
            return@LaunchedEffect
        }
        cyberLoading = true
        try {
            val value = OrbJSON.dict(core.request("/api/control/missions/${core.encodeComponent(id)}/cyber"))
                ?: throw OrbError("Cyber settings unavailable")
            cyberSelection = OrbCyberSelection.parse(value)
            selectedCyber = cyberSelection!!.mode
        } catch (e: Exception) {
            errorMessage = OrbCyberAccess.error(e)
        } finally { cyberLoading = false }
    }
    var selectedWorkspaceId by remember(currentMission?.id, project.id) {
        mutableStateOf(
            currentMission?.str("workspace_id", "workspaceId")
                ?: project.str("workspace_id", "default_workspace_id")
                ?: ""
        )
    }
    var selectedNodeId by remember(currentMission?.id, project.id) {
        mutableStateOf(
            currentMission?.str("remote_node_id")
                ?: project.str("remote_node_id")
                ?: ""
        )
    }
    var nodePinnedByUser by remember(currentMission?.id, project.id) {
        mutableStateOf(
            !currentMission?.str("remote_node_id").isNullOrEmpty() ||
                !project.str("remote_node_id").isNullOrEmpty()
        )
    }
    val isLocalSideSystem = selectedWorkspaceId.isEmpty() && selectedNodeId == OrbSideSystem.LOCAL_NODE_ID
    val isDirectPhoneCompose = OrbSideSystem.shouldUseDirectPhoneMode(
        selectedModel = selectedModel,
        selectedNodeId = selectedNodeId,
        selectedWorkspaceId = selectedWorkspaceId,
        isCloudService = selectedBackend in setOf("cursor_cloud", "grok_bot", "hermes")
    )
    val remoteGoalTarget = selectedWorkspaceId.isEmpty() && selectedNodeId.isNotEmpty() && selectedNodeId != "core" && !isLocalSideSystem && !isDirectPhoneCompose &&
        selectedBackend !in setOf("cursor_cloud", "grok_bot", "hermes")
    val defaultOpenCodeOnCore = selectedBackend == "opencode" && selectedModel.isBlank() && !nodePinnedByUser
    val draftRemoteNode = selectedNodeId.takeIf { remoteGoalTarget && missionId == null && !defaultOpenCodeOnCore }
    var launchFleet by remember(draftRemoteNode) { mutableStateOf<OrbDict>(emptyMap()) }
    LaunchedEffect(draftRemoteNode) {
        if (draftRemoteNode != null) launchFleet = runCatching { core.fetchDict("/api/remote-nodes") }.getOrDefault(emptyMap())
    }
    val nativeLaunchWarning = draftRemoteNode?.let { OrbNativeLaunch.warning(launchFleet, it) }
    val offersGoal = !remoteGoalTarget || (missionId == null && defaultOpenCodeOnCore) || (missionId == null && OrbRemoteGoal.supports(launchFleet, selectedBackend))
    var allow24hCommitment by remember(currentMission?.id) { mutableStateOf(false) }
    var managedCatalog by remember { mutableStateOf<ManagedMachinesResponse?>(null) }
    LaunchedEffect(uiFlags.showAgentPicker, currentMission?.id) {
        if (currentMission == null && (uiFlags.showAgentPicker || managedCatalog == null)) {
            val raw = orbTry(OrbLog.Category.Network, OrbManagedMachines.PATH) {
                core.fetchDict(OrbManagedMachines.PATH)
            }.getOrNull()
            if (raw != null) {
                managedCatalog = OrbManagedMachines.parse(raw)
            }
        }
    }
    LaunchedEffect(currentMission?.id, nodes, selectedBackend, selectedModel, selectedWorkspaceId, nodePinnedByUser, isAdmin) {
        val isCloudService = selectedBackend in setOf("cursor_cloud", "grok_bot", "hermes")
        if (currentMission == null && !isCloudService && selectedWorkspaceId.isEmpty() && !nodePinnedByUser) {
            selectedNodeId = if (!isAdmin) {
                OrbComputePlacement.firstAvailableNodeId(nodes, backend = selectedBackend, includeAdminNodes = false) ?: ""
            } else if (selectedBackend == "opencode" && selectedModel.isBlank()) {
                "core"
            } else {
                OrbComputePlacement.firstAvailableNodeId(nodes, backend = selectedBackend) ?: "core"
            }
        }
    }
    val fileScope = remember(missionId, selectedWorkspaceId) { OrbFileScope(missionId, selectedWorkspaceId.takeIf { it.isNotEmpty() }) }
    var selectedAccount by remember(currentMission?.id) {
        mutableStateOf(currentMission?.str("account_id", "account", "provider_account") ?: "")
    }
    val cloudState = rememberOrbCloudComposerState(
        core = core,
        currentMissionId = currentMission?.id,
        selectedBackend = selectedBackend,
        hasPinnedContext = !initialFolder.isNullOrEmpty() || nodePinnedByUser || selectedWorkspaceId.isNotEmpty(),
        hasNativeHarness = backends.isNotEmpty(),
        userExplicitlyPickedAgent = userExplicitlyPickedAgent,
        onConnectionReset = {
            if (currentMission == null) {
                userExplicitlyPickedAgent = false
                if (selectedBackend == "hermes") {
                    selectedBackend = backends.firstOrNull()?.str("id", "name") ?: "claudecode"
                }
                selectedModel = ""
                selectedAccount = ""
            }
        },
        onSelectHermesDefault = { accountId ->
            selectedBackend = "hermes"
            selectedAccount = accountId
        },
        onFallbackFromHermes = {
            selectedBackend = backends.firstOrNull()?.str("id", "name") ?: "claudecode"
            selectedAccount = ""
            selectedModel = ""
        }
    )
    var selectedRepo by remember(currentMission?.id, project.id) {
        mutableStateOf(currentMission?.str("repo", "repository") ?: project.str("repo", "repository") ?: "")
    }
    var selectedGitRef by remember(currentMission?.id) {
        mutableStateOf(currentMission?.str("git_ref", "branch") ?: "")
    }
    var selectedConfigProfile by remember(currentMission?.id) {
        mutableStateOf(currentMission?.str("config_profile", "profile") ?: "")
    }

    fun mergeConfirmedSettingsInto(current: OrbRow?, resp: Map<String, Any?>, targetId: String, keepOptimisticModel: Boolean = false): OrbRow {
        if (current == null || current.id != targetId) return OrbRow(targetId, resp)
        val merged = current.raw.toMutableMap()
        if ((merged["history"] as? List<*>)?.isEmpty() != false) {
            (resp["history"] as? List<*>)?.takeIf { it.isNotEmpty() }?.let { merged["history"] = it }
        }
        val settingsKeys = listOf("backend", "agent", "model_override", "model_effort", "fast_mode", "service_tier", "config_profile", "session_id")
        if (!keepOptimisticModel) {
            for (k in settingsKeys) {
                if (resp.containsKey(k)) merged[k] = resp[k]
            }
        }
        val curEpoch = OrbJSON.dateEpochMs(OrbJSON.str(merged, "updated_at"))
        val nextEpoch = OrbJSON.dateEpochMs(OrbJSON.str(resp, "updated_at"))
        if (nextEpoch != null && (curEpoch == null || nextEpoch >= curEpoch)) {
            merged["updated_at"] = resp["updated_at"]
        }
        return OrbRow(targetId, merged)
    }

    fun persistMissionModelIfNeeded(targetId: String) {
        val row = currentMission ?: return
        if (row.isParticipant) return
        val storedBackend = row.str("backend", "harness", "backend_id").orEmpty()
        if (row.id != targetId || storedBackend.startsWith("cloud_")) return
        if (storedBackend.isNotEmpty() && selectedBackend != storedBackend) return
        val currentModel = row.str("model_override") ?: ""
        if ((mState.settingsSaveJob == null && mState.settingsSyncedGeneration == mState.settingsSaveGeneration) || mState.confirmedSettingsModel == null) {
            mState.confirmedSettingsModel = currentModel
        }
        val nextModel = selectedModel.trim()
        if (nextModel == currentModel) return
        val updatedRaw = row.raw + ("model_override" to nextModel.ifEmpty { null })
        currentMission = OrbRow(targetId, updatedRaw)
        val gen = mState.settingsSaveGeneration + 1
        mState.settingsSaveGeneration = gen
        val prior = mState.settingsSaveJob
        val job = scope.launch {
            prior?.join()
            try {
                val resp = OrbJSON.dict(
                    core.request(
                        path = "/api/control/missions/${core.encodeComponent(targetId)}/settings",
                        method = "PATCH",
                        body = mapOf("model_override" to nextModel, "resume" to false)
                    )
                )
                if (resp != null && currentMission?.id == targetId) {
                    mState.confirmedSettingsModel = OrbJSON.str(resp, "model_override") ?: ""
                    val confirmedRow = mergeConfirmedSettingsInto(currentMission, resp, targetId, keepOptimisticModel = false)
                    core.upsertMissionInMemory(confirmedRow)
                    currentMission = mergeConfirmedSettingsInto(currentMission, resp, targetId, keepOptimisticModel = mState.settingsSaveGeneration != gen)
                }
                core.refreshMissionsQuietly()
            } catch (e: Exception) {
                if (e is kotlinx.coroutines.CancellationException) throw e
                if (currentMission?.id == targetId) {
                    if (mState.settingsSaveGeneration == gen) {
                        val fallbackModel = mState.confirmedSettingsModel ?: currentModel
                        selectedModel = fallbackModel
                        val latestRaw = currentMission?.raw ?: row.raw
                        val revertedRow = OrbRow(targetId, latestRaw + ("model_override" to fallbackModel.ifEmpty { null }))
                        currentMission = revertedRow
                        core.upsertMissionInMemory(revertedRow)
                    }
                    errorMessage = e.message ?: "Could not update model."
                }
            } finally {
                if (gen > mState.settingsSyncedGeneration) mState.settingsSyncedGeneration = gen
                if (mState.settingsSaveGeneration == gen) {
                    mState.settingsSaveJob = null
                    mState.confirmedSettingsModel = null
                }
            }
        }
        mState.settingsSaveJob = job
    }

    val liveRow = remember(allMissions, missionId, currentMission) {
        if (missionId == null) null
        else OrbMissionTree.newestMission(allMissions.firstOrNull { it.id == missionId }, currentMission?.takeIf { it.id == missionId })
    }
    val isLocalOriginMission = remember(missionId, liveRow, currentMission, launchedLocallyId) {
        missionId != null && (
            OrbSideSystem.isDirectLocalMissionId(missionId) ||
                OrbSideSystem.isDirectLocalMission(liveRow) ||
                OrbSideSystem.isDirectLocalMission(currentMission) ||
                (OrbSideSystem.isInstalled(sideSystemContext) && (
                    launchedLocallyId == missionId ||
                        OrbSideSystem.isLocalMission(liveRow) ||
                        OrbSideSystem.isLocalMission(currentMission)
                    ))
            )
    }
    val isParticipant = (liveRow ?: currentMission)?.isParticipant == true
    val slotWait = remember(liveRow) { orbSlotWaitInfo(liveRow) }
    val isCloudMission = remember(liveRow) {
        liveRow?.str("backend", "harness", "backend_id")?.startsWith("cloud_") == true ||
            !OrbJSON.str(liveRow?.dict("cloud"), "provider").isNullOrEmpty()
    }
    val isCloudComposer = isCloudMission || selectedBackend in setOf("cursor_cloud", "grok_bot", "hermes") || selectedBackend.startsWith("cloud_")
    val remoteGoalPhase = liveRow?.takeIf { it.bool("goal_mode") == true && !it.isClientPlacement() && !OrbSideSystem.isLocalMission(it) }
        ?.let { OrbRemoteGoal.phase(it.str("status", "state"), it.str("terminal_reason") ?: OrbJSON.str(it.dict("execution"), "terminal_reason"), OrbRemoteGoal.hasPendingWork(it.raw)) }
    val effectiveProjectSlug = remember(currentMission, project) {
        currentMission?.str("project")?.takeIf { it.isNotEmpty() } ?: project.str("slug", "id") ?: project.id
    }
    var skillItems by remember(effectiveProjectSlug, selectedWorkspaceId) { mutableStateOf<List<OrbSkillChoice>>(emptyList()) }
    var skillCatalogError by remember(effectiveProjectSlug, selectedWorkspaceId) { mutableStateOf<String?>(null) }
    var skillCatalogLoaded by remember(effectiveProjectSlug, selectedWorkspaceId) { mutableStateOf(false) }
    suspend fun ensureSkillCatalog() {
        if (isCloudComposer) {
            skillItems = emptyList()
            skillCatalogError = null
            skillCatalogLoaded = true
            return
        }
        val (loaded, err) = OrbSkillSlash.loadDelivery(core, effectiveProjectSlug, selectedWorkspaceId.takeIf { it.isNotEmpty() })
        skillItems = loaded
        skillCatalogError = err
        skillCatalogLoaded = true
    }
    LaunchedEffect(effectiveProjectSlug, selectedWorkspaceId, isCloudComposer) {
        ensureSkillCatalog()
    }
    val selectedSkillNames = remember(inputText, skillItems, isCloudComposer) {
        if (isCloudComposer) emptyList() else OrbSkillSlash.selectedSkillNames(inputText, skillItems.mapTo(LinkedHashSet()) { it.name })
    }
    suspend fun validateComposerSkills(content: String): String? {
        if (isCloudComposer || OrbSkillSlash.skillTokens(content).isEmpty()) return null
        if (!skillCatalogLoaded || (skillItems.isEmpty() && skillCatalogError != null)) ensureSkillCatalog()
        skillCatalogError?.let { return "$it. Your draft is kept." }
        val harness = currentMission?.str("backend", "harness", "backend_id") ?: selectedBackend
        return OrbSkillSlash.validateSkillSelection(content, harness, skillItems.mapTo(LinkedHashSet()) { it.name })
            ?.let { "$it. Your draft is kept." }
    }
    val canForceSlot = missionId != null && !isCloudMission && slotWait?.canForce == true

    val handoffActive = OrbHandoff.pending(liveRow?.str("status", "state"), mState.handoff, System.currentTimeMillis())
    val isLive = remember(liveRow, isSending, handoffActive) {
        isSending || handoffActive || (liveRow != null && OrbMissionTree.isLive(liveRow))
    }

    // End the mState.handoff once the new turn runs (or a failure shows), and after the 30 s fallback.
    LaunchedEffect(liveRow, mState.handoff) {
        val h = mState.handoff ?: run { handoffTracker.reset(); return@LaunchedEffect }
        val job = liveRow?.dict("remote_job")
        val jobEnded = job != null && (OrbJSON.str(job, "finished_at") != null || OrbJSON.str(job, "terminal_reason") != null)
        if (handoffTracker.observe(h, liveRow?.str("status", "state"), job?.let { OrbJSON.str(it, "job_id") }, jobEnded)) {
            mState.handoff = null
        }
    }
    LaunchedEffect(mState.handoff) {
        val h = mState.handoff ?: return@LaunchedEffect
        delay(OrbHandoff.TIMEOUT_MS + 50)
        if (mState.handoff == h) mState.handoff = null
    }

    val chainIds = remember(missionId, allMissions) {
        if (missionId == null) emptyList()
        else OrbContinuation.chainIds(missionId, allMissions)
    }

    val filePickerLauncher = rememberLauncherForActivityResult(
        contract = ActivityResultContracts.GetMultipleContents()
    ) { uris: List<Uri> ->
        scope.launch {
            for (uri in uris) {
                OrbAttachmentUploader.readUri(context, uri)?.let { editor.update(editor.draft.copy(files = editor.draft.files + it)) }
            }
        }
    }

    val photoPickerLauncher = rememberLauncherForActivityResult(
        contract = ActivityResultContracts.GetMultipleContents()
    ) { uris: List<Uri> ->
        scope.launch {
            for (uri in uris) {
                OrbAttachmentUploader.readUri(context, uri)?.let { editor.update(editor.draft.copy(files = editor.draft.files + it)) }
            }
        }
    }

    // Shadow by default. Only a debug app with a private opt-in file may issue recovery reads.
    var answerIncomplete by remember(missionId, core) { mutableStateOf(false) }
    val recoveryObservation = remember(missionId, core) {
        java.util.concurrent.atomic.AtomicReference<OrbAnswerRecovery.Observation?>()
    }
    val historyReads = remember(missionId) { mutableSetOf<kotlinx.coroutines.Job>() }
    // Retry replaces the lock: a cancelled read holds it until its request ends.
    var historyLoadMutex by remember(missionId) { mutableStateOf(kotlinx.coroutines.sync.Mutex()) }
    var activityRead by remember(missionId) { mutableStateOf(false) }
    var activityFailed by remember(missionId) { mutableStateOf(false) }
    var activityStalled by remember(missionId) { mutableStateOf(false) }

    fun mergeMissionEvents(existing: List<OrbRow>, incoming: List<OrbRow>): List<OrbRow> {
        if (incoming.isEmpty()) return existing
        var sorted = OrbTranscriptLattice.merge(existing, incoming)
        val latestDeltaSeq = sorted.lastOrNull { ev ->
            val t = (ev.str("event_type", "type") ?: "").lowercase()
            val eid = ev.str("event_id")
            t == "text_delta" && (eid == null || eid == "text_delta_latest")
        }?.int("sequence", "seq")
        if (latestDeltaSeq != null) {
            sorted = sorted.filterNot { ev ->
                val t = (ev.str("event_type", "type") ?: "").lowercase()
                val eid = ev.str("event_id")
                val seq = ev.int("sequence", "seq") ?: Int.MAX_VALUE
                t == "text_delta" && (eid == null || eid == "text_delta_latest") && seq < latestDeltaSeq
            }
        }
        return sorted
    }

    fun targetMissionEvents(evs: List<OrbRow>, targetId: String): List<OrbRow> =
        if (evs.any { !it.str("mission_id").isNullOrEmpty() }) {
            OrbConversationHistory.forMission(evs, targetId)
        } else {
            evs
        }

    fun lastMissionSequence(evs: List<OrbRow>, targetId: String): Long? {
        val target = targetMissionEvents(evs, targetId)
        return target.mapNotNull { row ->
            (row.raw["sequence"] as? Number)?.toLong()
                ?: (row.raw["seq"] as? Number)?.toLong()
                ?: row.int("sequence", "seq")?.toLong()
        }.maxOrNull()
    }

    fun deliveredMessagesFrom(messages: List<OrbRow>, events: List<OrbRow>, targetId: String): List<OrbDeliveredMessage> {
        val combined = mergeMissionEvents(
            targetMissionEvents(messages, targetId),
            targetMissionEvents(events, targetId)
        )
        return combined.mapNotNull { ev ->
            if ((ev.str("event_type", "type") ?: "").lowercase() != "user_message") return@mapNotNull null
            val data = ev.dict("data") ?: ev.raw
            val meta = ev.dict("metadata") ?: OrbJSON.dict(data["metadata"]) ?: emptyMap()
            if (OrbJSON.bool(meta, "queued") == true || OrbJSON.bool(data, "queued") == true) return@mapNotNull null
            val seq = (ev.raw["sequence"] as? Number)?.toLong()
                ?: (ev.raw["seq"] as? Number)?.toLong()
                ?: ev.int("sequence", "seq")?.toLong()
                ?: return@mapNotNull null
            val identity = OrbSendEvidence(ev.raw)
            val content = (ev.raw["content"] as? String)
                ?: OrbJSON.str(data, "content", "text", "message")
                ?: ev.str("content", "text", "message")
                ?: ""
            identity.queueDelivery(targetId, content, seq, sendScope.subject)
        }
    }

    suspend fun refreshFollowUps(id: String) {
        val fetchedAtMs = System.currentTimeMillis()
        val lastSequence = maxOf(
            lastMissionSequence(events, id) ?: Long.MIN_VALUE,
            lastMissionSequence(messages, id) ?: Long.MIN_VALUE
        ).takeIf { it != Long.MIN_VALUE }
        val rawQueue = orbTry(OrbLog.Category.Network, "/api/control/queue") {
            core.request("/api/control/queue?mission_id=${core.encodeComponent(id)}")
        }.getOrNull()
        if (id != missionId) return
        if (rawQueue != null) {
            val parsedQueue = OrbFollowUpQueue.parseResponse(rawQueue, id)
            mState.followUps = mState.followUps.withServer(
                parsedQueue.rows,
                fetchedAtMs = fetchedAtMs,
                lastSequence = lastSequence,
                incomingServerRev = parsedQueue.revision
            )
        }
        mState.followUps = mState.followUps.reconciled(deliveredMessagesFrom(messages, events, id))
    }

    suspend fun readHistory(targetId: String, retryAnswer: Boolean) = historyLoadMutex.withLock {
        val account = OrbDisk.currentScope()
        val clearEpoch = OrbReadCache.clearEpoch()
        val mutation = OrbReadCache.missionMutationGeneration(targetId)
        val streamEpochBefore = live.streamEpoch
        fun current() = account == OrbDisk.currentScope() && clearEpoch == OrbReadCache.clearEpoch() &&
            mutation == OrbReadCache.missionMutationGeneration(targetId) && live.streamEpoch == streamEpochBefore &&
            currentMission?.id == targetId
        var delivery: OrbAnswerRecovery.Delivery? = null
        var recoveryStarted = false
        var committed = false
        var expectedEvents: List<OrbRow> = emptyList()
        val settingsGenBefore = mState.settingsSaveGeneration
        val settingsRemoteRevBefore = mState.settingsRemoteRevision
        var anyFetchOk = false
        var latestDetailForTarget: OrbRow? = null
        var unchanged = false
        var reset = false
        var pageCoverage: Long? = null
        var bundledQueuePresent = false
        var bundledQueueForTarget: Any? = null
        var bundledQueueFetchedAtMs = Long.MIN_VALUE
        try {
            val idsToLoad = if (chainIds.size > 1) chainIds.takeLast(3) else listOf(targetId)
            val allMsgs = mutableListOf<OrbRow>()
            val allEvs = mutableListOf<OrbRow>()
            var receiptEvents: List<OrbRow> = emptyList()

            kotlinx.coroutines.coroutineScope {
                val jobs = idsToLoad.map { cid ->
                    async(Dispatchers.IO) {
                        val maxPayload = 256
                        val savedHistory = OrbConversationHistory.forMission(OrbReadCache.loadRowsAsync("mission_msgs_$cid"), cid)
                            .filter { it.raw["inbox_preview"] != true }
                        if (OrbSideSystem.isDirectLocalMissionId(cid)) {
                            val origin = OrbSideSystem.fetchLocalOrigin(core, cid)
                            anyFetchOk = true
                            val existingForCid = OrbConversationHistory.forMission(
                                if (cid == targetId) events else OrbReadCache.loadRowsAsync("mission_events_$cid"),
                                cid
                            )
                            val directHist = origin?.rows("history")?.mapIndexed { idx, row ->
                                val ts = row.str("created_at") ?: origin.str("created_at") ?: java.time.Instant.now().toString()
                                OrbRow("local-origin-$cid-$idx", row.raw + ("created_at" to ts) + ("mission_id" to cid))
                            }.orEmpty().ifEmpty { savedHistory }
                            if (cid == targetId && origin != null) {
                                latestDetailForTarget = origin
                                currentMission = origin
                            }
                            return@async Triple(cid, directHist, existingForCid)
                        }
                        val conversationCursor = savedHistory.takeIf { it.isNotEmpty() && it.all { row -> row.int("sequence") != null } }?.maxOf { it.int("sequence")!! }
                        val conversationSuffix = conversationCursor?.let { "&since_seq=$it" } ?: ""
                        val knownCloudHint = allMissions.firstOrNull { it.id == cid }?.str("backend")?.startsWith("cloud_") == true ||
                            (cid == targetId && isCloudMission)
                        val queueFetchStartMs = System.currentTimeMillis()
                        val canary = cid == targetId && !knownCloudHint && OrbAnswerRecovery.enabled(context.filesDir, cid)
                        // Capture the exact cache object before the network read.
                        // A memory miss may still have a durable or pending base.
                        if (canary) expectedEvents = OrbReadCache.answerBase(cid)
                        val baseEvents = when {
                            cid != targetId -> OrbReadCache.loadRowsAsync("mission_events_$cid")
                            canary -> mergeMissionEvents(expectedEvents, OrbAnswerRecovery.liveOverlay(expectedEvents, events))
                            else -> events
                        }
                        val existingForCid = OrbConversationHistory.forMission(baseEvents, cid)
                        val lastSeq = existingForCid.lastOrNull()?.int("sequence", "seq")
                        val previous = recoveryObservation.get()
                        val requested = if (canary) {
                            OrbAnswerRecovery.requestCursor(account, cid, previous, lastSeq, retryAnswer)
                        } else lastSeq?.toLong()?.takeIf { it > 0 }
                        val firstPage = if (!knownCloudHint) {
                            core.fetchMissionOpenBundle(cid, requested, limit = 150, maxPayload = maxPayload)
                        } else null
                        val initial = if (firstPage?.get("reset") == true && requested != null) {
                            if (cid == targetId) reset = true
                            core.fetchMissionOpenBundle(cid) ?: firstPage
                        } else firstPage
                        fun stillEnabled() = current() && OrbAnswerRecovery.enabled(context.filesDir, cid)
                        if (initial?.get("unchanged") == true) {
                            anyFetchOk = true
                            if (cid == targetId) unchanged = true
                            return@async Triple(cid, savedHistory, existingForCid)
                        }
                        val recovering = canary && initial?.get("recovery") != null
                        if (recovering) recoveryStarted = true
                        val anchor = if (canary && initial != null) {
                            OrbAnswerRecovery.anchor(
                                account, cid, initial, requested, previous, existingForCid, savedHistory, ::stillEnabled
                            ) { core.fetchMissionOpenBundle(cid, limit = 150, maxPayload = maxPayload) } ?: run {
                                if (stillEnabled()) delivery = OrbAnswerRecovery.rejected()
                                return@async Triple(cid, savedHistory, existingForCid)
                            }
                        } else null
                        val openBundle = anchor?.page ?: initial
                        val since = if (firstPage?.get("reset") == true) null else if (anchor != null) anchor.since else requested

                        val detail: Map<String, Any?>?
                        val conversation: List<OrbRow>?
                        val collectedEvs: MutableList<OrbRow>
                        val tailCount: Int

                        if (openBundle != null) {
                            anyFetchOk = true
                            detail = OrbJSON.dict(openBundle["mission"])
                            val spineRows = OrbTranscriptLattice.spine(openBundle)
                            if (cid == targetId && account == OrbDisk.currentScope() && clearEpoch == OrbReadCache.clearEpoch()) {
                                val page = OrbTranscriptLattice().open(openBundle, since)
                                pageCoverage = page.appliedThrough(since)
                                telemetry.observeContext(page.context)
                                contextUsage = telemetry.context
                                val gap = OrbJSON.dict(openBundle["gap"])
                                val from = (gap?.get("from_seq") as? Number)?.toLong()
                                val to = (gap?.get("to_seq") as? Number)?.toLong()
                                if (from != null && to != null && from <= to) rawGap = from..to
                            }
                            val tailRows = OrbJSON.dictList(openBundle["events"]).map { OrbRow(it) }
                            // A pre-terminal page must clear the previous run's witness.
                            if (cid == targetId && (!canary || openBundle["recovery"] == null) && account == OrbDisk.currentScope()) {
                                val base = if (since == null) spineRows else existingForCid
                                recoveryObservation.set(
                                    OrbAnswerRecovery.observe(
                                        account, cid, openBundle, base.asSequence() + tailRows.asSequence(),
                                        since, recoveryObservation.get()
                                    )
                                )
                            }
                            val hasMore = OrbJSON.bool(openBundle, "has_more") == true
                            val spineHasMore = openBundle["spine_has_more"] as? Boolean
                            val coldSpineTruncated =
                                hasMore && (spineHasMore == true || (spineHasMore == null && spineRows.size >= 80))
                            if (cid == targetId && openBundle.containsKey("queue")) {
                                bundledQueuePresent = true
                                bundledQueueForTarget = openBundle["queue"]
                                bundledQueueFetchedAtMs = queueFetchStartMs
                            }
                            val bundledMsgs = (spineRows + tailRows).filter {
                                (it.str("event_type", "type") ?: "") in OrbConversationHistory.eventTypes
                            }
                            val needConversationBackfill = openBundle["gap_spine"] == null && (
                                (!recovering && since != null && (hasMore || conversationCursor == null)) ||
                                    (since == null && coldSpineTruncated))
                            conversation = if (needConversationBackfill) {
                                orbTry(OrbLog.Category.Network, "conversation messages") {
                                    core.fetchRows("/api/control/missions/${core.encodeComponent(cid)}/events?types=user_message,assistant_message,assistant_message_canonical&limit=400&max_payload=$maxPayload$conversationSuffix", "events")
                                }.getOrNull() ?: bundledMsgs
                            } else {
                                bundledMsgs
                            }
                            collectedEvs = (spineRows + tailRows).toMutableList()
                            tailCount = tailRows.size
                        } else {
                            val detailDef = async {
                                orbTry(OrbLog.Category.Network, "/api/control/missions") { core.fetchDict("/api/control/missions/${core.encodeComponent(cid)}?include_history=false") }.getOrNull()
                            }
                            val evPath = if (lastSeq != null && lastSeq > 0) {
                                "/api/control/missions/${core.encodeComponent(cid)}/events?limit=150&since_seq=$lastSeq&max_payload=$maxPayload"
                            } else {
                                "/api/control/missions/${core.encodeComponent(cid)}/events?limit=150&max_payload=$maxPayload"
                            }
                            val eventsDef = async {
                                orbTry(OrbLog.Category.Network, "core.fetchRows") { core.fetchRows(evPath, "events") }.getOrDefault(emptyList())
                            }
                            val conversationDef = async {
                                orbTry(OrbLog.Category.Network, "conversation messages") {
                                    core.fetchRows("/api/control/missions/${core.encodeComponent(cid)}/events?types=user_message,assistant_message,assistant_message_canonical&limit=400&max_payload=$maxPayload$conversationSuffix", "events")
                                }.getOrNull()
                            }
                            detail = detailDef.await()
                            if (detail != null) anyFetchOk = true
                            conversation = conversationDef.await()
                            if (conversation != null) anyFetchOk = true
                            val rawEvs = eventsDef.await()
                            collectedEvs = rawEvs.toMutableList()
                            tailCount = rawEvs.size
                        }

                        if (account != OrbDisk.currentScope()) throw kotlinx.coroutines.CancellationException()
                        val isCloudCid = (detail?.get("backend") as? String)?.startsWith("cloud_") == true ||
                            allMissions.firstOrNull { it.id == cid }?.str("backend")?.startsWith("cloud_") == true
                        val cloudExec = if (isCloudCid) {
                            orbTry(OrbLog.Category.Network, "/api/control/missions/cloud") {
                                core.fetchDict("/api/control/missions/${core.encodeComponent(cid)}/cloud")
                            }.getOrNull()?.also { anyFetchOk = true }
                        } else null
                        val cloudHistRows = if (cloudExec != null) {
                            OrbJSON.dictList(cloudExec["turns"]).flatMapIndexed { idx, turn ->
                                val key = OrbJSON.str(turn, "key") ?: "turn-$idx"
                                val prompt = OrbJSON.str(turn, "prompt")?.trim().orEmpty()
                                val result = OrbJSON.str(turn, "result")?.trim().orEmpty()
                                val detailErr = OrbJSON.str(turn, "detail")?.trim().orEmpty()
                                val phase = OrbJSON.str(turn, "phase").orEmpty()
                                buildList {
                                    if (prompt.isNotEmpty()) {
                                        add(OrbRow("$cid:$key:user", mapOf("role" to "user", "content" to prompt, "mission_id" to cid)))
                                    }
                                    val assistantBody = result.ifEmpty { if (phase == "failed" && detailErr.isNotEmpty()) detailErr else "" }
                                    if (assistantBody.isNotEmpty()) {
                                        add(OrbRow("$cid:$key:assistant", mapOf("role" to "assistant", "content" to assistantBody, "mission_id" to cid)))
                                    }
                                }
                            }
                        } else emptyList()
                        val histRows = if (cloudHistRows.isNotEmpty()) {
                            cloudHistRows
                        } else if (!conversation.isNullOrEmpty()) {
                            OrbConversationHistory.merge(
                                if (conversationCursor == null || firstPage?.get("reset") == true) emptyList() else savedHistory,
                                conversation, covered = recovering && since != null
                            )
                        } else if (conversationCursor != null) {
                            savedHistory
                        } else if (detail != null) {
                            OrbRow(cid, detail).rows("history")
                        } else {
                            allMissions.firstOrNull { it.id == cid }?.rows("history") ?: emptyList()
                        }
                        if (!recovering && openBundle?.get("gap") == null && since != null && lastSeq != null && tailCount >= 150) {
                            var cursor = collectedEvs.lastOrNull()?.int("sequence", "seq") ?: lastSeq
                            var fullPage = true
                            for (page in 0 until 2) {
                                val more = orbTry(OrbLog.Category.Network, "core.fetchRows") {
                                    core.fetchRows("/api/control/missions/${core.encodeComponent(cid)}/events?limit=150&since_seq=$cursor&max_payload=$maxPayload", "events")
                                }.getOrDefault(emptyList())
                                if (more.isEmpty()) {
                                    fullPage = false
                                    break
                                }
                                collectedEvs.addAll(more)
                                cursor = more.lastOrNull()?.int("sequence", "seq") ?: cursor
                                if (more.size < 150) {
                                    fullPage = false
                                    break
                                }
                            }
                            if (fullPage) {
                                val tail = orbTry(OrbLog.Category.Network, "core.fetchRows") {
                                    core.fetchRows("/api/control/missions/${core.encodeComponent(cid)}/events?limit=200&max_payload=$maxPayload", "events")
                                }.getOrDefault(emptyList())
                                if (tail.isNotEmpty()) collectedEvs.addAll(tail)
                            }
                        }
                        var mergedEvs = if (firstPage?.get("reset") == true) {
                            collectedEvs.toList()
                        } else if (lastSeq != null && lastSeq > 0 && existingForCid.isNotEmpty()) {
                            mergeMissionEvents(existingForCid, collectedEvs)
                        } else if (collectedEvs.isNotEmpty()) {
                            mergeMissionEvents(emptyList(), collectedEvs)
                        } else {
                            existingForCid
                        }
                        val firstSeq = mergedEvs.firstOrNull()?.int("sequence", "seq") ?: 0
                        val hasDeliveredUser = mergedEvs.any { ev ->
                            (ev.str("event_type", "type") ?: "").lowercase() == "user_message" &&
                                OrbJSON.bool(ev.dict("metadata"), "queued") != true
                        }
                        if (!isCloudCid && firstSeq > 1 && !hasDeliveredUser) {
                            val usersDef = async {
                                orbTry(OrbLog.Category.Network, "turn start user") {
                                    core.fetchRows("/api/control/missions/${core.encodeComponent(cid)}/events?types=user_message&limit=5&before_seq=$firstSeq&max_payload=$maxPayload", "events")
                                }.getOrDefault(emptyList())
                            }
                            val toolsDef = async {
                                orbTry(OrbLog.Category.Network, "turn start tools") {
                                    core.fetchRows("/api/control/missions/${core.encodeComponent(cid)}/events?types=tool_call&limit=400&before_seq=$firstSeq&max_payload=$maxPayload", "events")
                                }.getOrDefault(emptyList())
                            }
                            val startUser = usersDef.await().lastOrNull { ev ->
                                (ev.str("event_type", "type") ?: "").lowercase() == "user_message" &&
                                    OrbJSON.bool(ev.dict("metadata"), "queued") != true
                            }
                            val startSeq = startUser?.int("sequence", "seq") ?: 0
                            val keep = buildList {
                                if (startUser != null) add(startUser)
                                for (tc in toolsDef.await()) {
                                    val seq = tc.int("sequence", "seq") ?: 0
                                    val toolName = (tc.str("tool_name", "name", "tool") ?: "").lowercase()
                                    if (seq >= startSeq && (toolName.contains("todowrite") || toolName.contains("todo_write") || toolName == "update_plan" || toolName == "todos")) {
                                        add(tc)
                                    }
                                }
                            }
                            if (keep.isNotEmpty()) {
                                mergedEvs = mergeMissionEvents(keep, mergedEvs)
                            }
                        }
                        if (recovering && openBundle != null) {
                            delivery = OrbAnswerRecovery.recover(
                                account, cid, openBundle, since, previous, mergedEvs, histRows,
                                current = ::stillEnabled, reanchored = requested != null && since == null
                            ) { after, limit ->
                                core.fetchMissionOpenBundle(cid, after, limit = limit, spineLimit = 0)
                            }
                            // Do not apply mission details from a refused range.
                            if (delivery == null || delivery?.observation?.action == OrbAnswerRecovery.Action.REFUSED ||
                                !stillEnabled()
                            ) return@async Triple(cid, savedHistory, existingForCid)
                        }
                        if (cid == targetId && detail != null) {
                            withContext(Dispatchers.Main) {
                                if (currentMission?.id != cid) return@withContext
                                val known = OrbMissionTree.newestMission(core.missions.value.firstOrNull { it.id == cid }, currentMission?.takeIf { it.id == cid })
                                if (known != null && OrbMissionTree.newestMission(OrbRow(cid, detail), known) === known) return@withContext
                                val fetchedEpoch = OrbJSON.dateEpochMs(OrbJSON.str(detail, "updated_at"))
                                val currentEpoch = OrbJSON.dateEpochMs(currentMission?.str("updated_at"))
                                val pendingLocal = mState.settingsSaveGeneration != settingsGenBefore || mState.settingsSaveJob != null
                                val confirmedRemoteStale = mState.settingsRemoteRevision != settingsRemoteRevBefore ||
                                    (!pendingLocal && fetchedEpoch != null && currentEpoch != null && fetchedEpoch < currentEpoch)
                                val settingsChangedDuringLoad = pendingLocal || confirmedRemoteStale
                                val mergedDetail = if (settingsChangedDuringLoad && currentMission?.id == cid) {
                                    val cur = currentMission!!.raw
                                    detail + mapOf(
                                        "backend" to cur["backend"],
                                        "model_override" to cur["model_override"],
                                        "updated_at" to (cur["updated_at"] ?: detail["updated_at"])
                                    )
                                } else {
                                    detail
                                }
                                val updatedRow = OrbRow(cid, mergedDetail)
                                latestDetailForTarget = updatedRow
                                currentMission = updatedRow
                                if ((confirmedRemoteStale || pendingLocal) && mState.settingsSaveJob == null) {
                                    core.upsertMissionInMemory(updatedRow)
                                }
                                if (!uiFlags.showAgentPicker && !settingsChangedDuringLoad && updatedRow.str("backend")?.startsWith("cloud_") != true) {
                                    val rowBackend = updatedRow.str("backend", "harness", "backend_id").orEmpty()
                                    if (rowBackend.isEmpty() || selectedBackend == rowBackend) {
                                        selectedModel = updatedRow.str("model_override", "model", "model_id") ?: ""
                                    }
                                }
                                if (cloudExec != null && !uiFlags.showAgentPicker) {
                                    cloudState.hydrateFromCloudExec(cid, cloudExec) { hydratedModel ->
                                        selectedModel = hydratedModel
                                    }
                                }
                            }
                        }
                        Triple(cid, histRows, mergedEvs)
                    }
                }
                val fetched = jobs.map { it.await() }
                // Validate after the last suspension, before publishing any recovered rows.
                if (recoveryStarted) {
                    val enabled = withContext(Dispatchers.IO) { OrbAnswerRecovery.enabled(context.filesDir, targetId) }
                    delivery = if (enabled && current()) {
                        OrbAnswerRecovery.forPublication(delivery) { answerIncomplete = true }
                    } else null
                    // A null delivery also exits the outer history load below.
                    if (delivery == null) return@coroutineScope
                }
                for ((cid, history, received) in fetched) {
                    if (account != OrbDisk.currentScope() || clearEpoch != OrbReadCache.clearEpoch())
                        throw kotlinx.coroutines.CancellationException()
                    var hRows = history
                    var eRows = received
                    if (cid == targetId) {
                        val result = delivery
                        if (result != null) {
                            if (result.rows.isNotEmpty()) {
                                hRows = OrbConversationHistory.merge(history, result.rows, covered = true)
                                eRows = mergeMissionEvents(received, result.rows)
                            }
                        } else if (anyFetchOk) {
                            answerIncomplete = false
                        }
                    }
                    val accepted = delivery?.takeIf { it.observation.resumable }
                    if (accepted != null && cid == targetId && cid == missionId && fetched.size == 1 &&
                        eRows.isNotEmpty()
                    ) {
                        committed = withContext(Dispatchers.IO) {
                            OrbReadCache.commitAnswer(account, cid, expectedEvents, eRows, accepted, allowRowsOnly = true) {
                                current() && OrbAnswerRecovery.enabled(context.filesDir, cid)
                            }
                        }
                        if (!committed || !current()) {
                            if (current()) answerIncomplete = true
                            delivery = null
                            return@coroutineScope
                        }
                    }
                    if (hRows.isNotEmpty()) {
                        OrbReadCache.saveRows("mission_msgs_$cid", hRows)
                        allMsgs.addAll(hRows)
                    }
                    if (eRows.isNotEmpty()) {
                        if (!committed) OrbReadCache.saveRows("mission_events_$cid", eRows)
                        allEvs.addAll(eRows)
                        if (cid == targetId) receiptEvents = eRows
                    }
                }
            }

            if (currentMission?.id != targetId) return@withLock
            if (recoveryStarted && (delivery == null || !current())) return@withLock
            if (reset) {
                messages = messages.filter(OrbConversationHistory::isOptimisticLocal)
                events = emptyList()
                appliedThrough = null
                rawGap = null
                live.resetTurn()
                OrbWarmSyncCoordinator.resetCursor(core, targetId)
            }
            if (allMsgs.isNotEmpty()) {
                messages = OrbConversationHistory.joinHistory(messages, allMsgs, targetId)
                OrbReadCache.saveRows(messagesCacheKey, messages.filterNot(OrbConversationHistory::isOptimisticLocal))
            }
            if (allEvs.isNotEmpty()) {
                if (targetId == missionId && currentEditor()) {
                    try { editor.echoes(receiptEvents) }
                    catch (e: kotlinx.coroutines.CancellationException) { throw e }
                    catch (_: Exception) { errorMessage = "Could not reconcile saved sends." }
                }
                events = if (chainIds.size == 1) mergeMissionEvents(events, allEvs) else OrbReadCache.compactEvents(allEvs)
                if (!committed) OrbReadCache.saveRows(eventsCacheKey, events)
            }
            delivery?.let {
                recoveryObservation.set(it.observation)
                answerIncomplete = it.incomplete
            }
            val effectiveMission = latestDetailForTarget ?: liveRow
            val effectiveWorking = editor.isSending || handoffActive || (effectiveMission != null && OrbMissionTree.isLive(effectiveMission))
            val targetEvents = OrbConversationHistory.forMission(events, targetId).ifEmpty { events }
            if (targetId == currentMission?.id) {
                if (bundledQueuePresent) {
                    val lastSequence = maxOf(
                        lastMissionSequence(events, targetId) ?: Long.MIN_VALUE,
                        lastMissionSequence(messages, targetId) ?: Long.MIN_VALUE
                    ).takeIf { it != Long.MIN_VALUE }
                    val parsedQueue = OrbFollowUpQueue.parseResponse(bundledQueueForTarget, targetId)
                    mState.followUps = mState.followUps.withServer(
                        parsedQueue.rows,
                        fetchedAtMs = bundledQueueFetchedAtMs,
                        lastSequence = lastSequence,
                        incomingServerRev = parsedQueue.revision
                    )
                }
                mState.followUps = mState.followUps.reconciled(deliveredMessagesFrom(messages, events, targetId))
            }
            live.reconcileStored(targetEvents, working = effectiveWorking, streamAdvanced = live.streamEpoch != streamEpochBefore)
            val covered = pageCoverage ?: OrbTranscriptLattice().join(targetEvents).appliedThrough(appliedThrough)
            appliedThrough = listOfNotNull(appliedThrough, covered).maxOrNull()
            OrbWarmSyncCoordinator.markMissionSynced(core, targetId, appliedThrough)
            liveRow?.let { OrbMissionUnreadStore.markSeen(it) }
            if (targetId == missionId && !bundledQueuePresent && !unchanged) {
                refreshFollowUps(targetId)
            }
        } catch (t: Throwable) {
            if (t is kotlinx.coroutines.CancellationException) throw t
            OrbLog.w(OrbLog.Category.Network, "conversation history load failed", t)
        }
        // Offline / airplane-mode fallback for local Direct (:8090) & SideSystem missions: hydrate from
        // local state when remote Core is unreachable so we never clobber the conversation.
        if (!anyFetchOk && (
                OrbSideSystem.isDirectLocalMissionId(targetId) ||
                    OrbSideSystem.isDirectLocalMission(currentMission) ||
                    (OrbSideSystem.isInstalled(sideSystemContext) &&
                        (launchedLocallyId == targetId || OrbSideSystem.isLocalMission(currentMission)))
                )
        ) {
            val origin = OrbSideSystem.fetchLocalOrigin(core, targetId)
            val poll = OrbSideSystem.pollLocalRun(targetId)
            if (origin != null) {
                anyFetchOk = true
                if (targetId == currentMission?.id) {
                    currentMission = origin
                    core.upsertMissionInMemory(origin)
                    val originHist = origin.rows("history")
                    if (originHist.isNotEmpty() && originHist.size >= messages.size) {
                        val merged = originHist.mapIndexed { idx, row ->
                            val existingTs = messages.getOrNull(idx)?.str("created_at")
                            val ts = row.str("created_at") ?: existingTs ?: origin.str("created_at") ?: java.time.Instant.now().toString()
                            OrbRow("local-origin-$targetId-$idx", row.raw + ("created_at" to ts))
                        }
                        messages = OrbConversationHistory.preserveOptimistic(messages, merged, targetId)
                        OrbReadCache.saveRows(messagesCacheKey, merged)
                    }
                }
            } else if (poll != null) {
                anyFetchOk = true
            }
        }
        // Some helpers turn a cancellation into a plain failure. A replaced read must not report one.
        kotlinx.coroutines.currentCoroutineContext().ensureActive()
        if (targetId == currentMission?.id) {
            activityRead = activityRead || anyFetchOk
            activityFailed = !anyFetchOk
        }
        // Surface a failed first load instead of a silent empty screen; later polls
        // keep failing quietly while cached turns are on screen.
        if (!historySettled) {
            historySettled = true
            if (!anyFetchOk && messages.isEmpty() && events.isEmpty()) {
                errorMessage = "Couldn't load this conversation."
            }
        }
    }

    suspend fun loadHistory(targetId: String, retryAnswer: Boolean = false) {
        try {
            coroutineScope {
                val job = coroutineContext[kotlinx.coroutines.Job]
                job?.let { historyReads.add(it) }
                try { readHistory(targetId, retryAnswer) } finally { job?.let { historyReads.remove(it) } }
            }
        } catch (_: CancellationException) {
            // Retry replaced this read. Stop only if the caller itself was cancelled.
            kotlinx.coroutines.currentCoroutineContext().ensureActive()
        }
    }

    /** Drop a stalled read and start over. A cancelled read writes nothing when it finally answers. */
    fun retryActivity() {
        val id = missionId ?: return
        activityRead = false
        activityFailed = false
        activityStalled = false
        historyReads.toList().forEach { it.cancel() }
        historyLoadMutex = kotlinx.coroutines.sync.Mutex()
        scope.launch { loadHistory(id) }
    }

    fun scheduleCoalescedHistoryRefresh(targetId: String) {
        if (mState.coalescedEventRefreshJob?.isActive == true) return
        mState.coalescedEventRefreshJob = scope.launch(Dispatchers.Main) {
            delay(450L)
            mState.coalescedEventRefreshJob = null
            if (targetId == missionId) loadHistory(targetId)
        }
    }

    DisposableEffect(missionId) {
        val id = missionId
        if (!id.isNullOrEmpty() && !OrbSideSystem.isDirectLocalMissionId(id)) {
            OrbWarmSyncCoordinator.noteOpened(core, id)
        }
        onDispose {
            if (!id.isNullOrEmpty() && !OrbSideSystem.isDirectLocalMissionId(id)) {
                OrbWarmSyncCoordinator.noteClosed(core, id)
            }
        }
    }

    // Live multiplexed WS / SSE stream via OrbWarmSyncCoordinator (applies live events directly in memory)
    LaunchedEffect(missionId, lifecycleOwner) {
        val id = missionId ?: return@LaunchedEffect
        if (OrbSideSystem.isDirectLocalMissionId(id)) return@LaunchedEffect
        lifecycleOwner.lifecycle.repeatOnLifecycle(Lifecycle.State.STARTED) {
            val sinceSeq = appliedThrough ?: OrbTranscriptLattice().join(targetMissionEvents(events, id)).appliedThrough(null)
            val token = OrbWarmSyncCoordinator.attachMissionListener(
                core = core,
                missionId = id,
                sinceSeq = sinceSeq
            ) { evType, parsed, storedRow ->
                if (id != currentMission?.id) return@attachMissionListener
                mState.streamConnected = evType != "disconnected"
                if (evType == "mission_status_changed") {
                    livePlanFailure = OrbGooglePlan.failure(parsed)?.takeIf {
                        OrbGooglePlan.recoveryHarness(it, selectedBackend) != null
                    }
                } else if (evType == "user_message" && OrbJSON.bool(parsed, "queued") != true) {
                    livePlanFailure = null
                }
                when {
                    evType == "sync_caught_up" -> {
                        mState.streamConnected = true
                    }
                    evType == "text_delta" || evType == "delta" -> live.enqueueTextDelta(parsed)
                    evType == "text_op" -> {
                        live.applyTextOp(parsed)
                    }
                    storedRow != null -> {
                        val epochBefore = live.streamEpoch
                        if (evType == "user_message" && OrbJSON.bool(parsed, "queued") != true) {
                            live.resetTurn()
                        }
                        events = mergeMissionEvents(events, listOf(storedRow))
                        val sType = storedRow.str("event_type", "type") ?: ""
                        if (sType in OrbConversationHistory.eventTypes) {
                            messages = OrbConversationHistory.merge(messages, listOf(storedRow))
                        }
                        val targetEvents = OrbConversationHistory.forMission(events, id).ifEmpty { events }
                        mState.followUps = mState.followUps.reconciled(deliveredMessagesFrom(messages, events, id))
                        live.reconcileStored(targetEvents, working = isLive, streamAdvanced = live.streamEpoch != epochBefore)
                    }
                    evType == "mission_settings_updated" -> {
                        val pendingLocalSettings = mState.settingsSaveJob != null || mState.settingsSyncedGeneration < mState.settingsSaveGeneration
                        val cur = currentMission ?: liveRow
                        if (!pendingLocalSettings && cur != null) {
                            val updatedMap = cur.raw.toMutableMap()
                            OrbJSON.str(parsed, "backend")?.takeIf { it.isNotEmpty() }?.let { updatedMap["backend"] = it }
                            if (parsed?.containsKey("model_override") == true) {
                                updatedMap["model_override"] = OrbJSON.str(parsed, "model_override")
                            }
                            OrbJSON.str(parsed, "updated_at")?.let { updatedMap["updated_at"] = it }
                            val updatedRow = OrbRow(id, updatedMap)
                            mState.settingsRemoteRevision += 1
                            currentMission = updatedRow
                            core.upsertMissionInMemory(updatedRow)
                            if (!uiFlags.showAgentPicker && updatedRow.str("backend")?.startsWith("cloud_") != true) {
                                val rowBackend = updatedRow.str("backend", "harness", "backend_id").orEmpty()
                                if (rowBackend.isEmpty() || selectedBackend == rowBackend) {
                                    selectedModel = updatedRow.str("model_override") ?: ""
                                }
                            }
                        }
                    }
                    evType in setOf("mission_status_changed", "mission_completed", "turn_complete") -> {
                        // Unordered frames invalidate history but cannot overwrite a confirmed snapshot.
                        val cur = OrbMissionTree.newestMission(core.missions.value.firstOrNull { it.id == id }, currentMission?.takeIf { it.id == id })
                        if (cur != null) OrbMissionTree.statusUpdate(cur, parsed)?.let { currentMission = it }
                        scheduleCoalescedHistoryRefresh(id)
                        // The warm coordinator already refreshes the mission list for these frames.
                        if (evType != "mission_status_changed") scope.launch { core.refreshMissionsQuietly() }
                    }
                    evType == "goal_status" || evType == "goal_iteration" -> {
                        scheduleCoalescedHistoryRefresh(id)
                    }
                    evType == "stream_lagged" || evType == "disconnected" -> {
                        scope.launch(Dispatchers.Main) { loadHistory(id) }
                    }
                    evType in setOf("user_message", "assistant_message", "assistant_message_canonical", "tool_call", "tool_result") -> {
                        if (evType == "user_message" && OrbJSON.bool(parsed, "queued") == true) {
                            scope.launch(Dispatchers.Main) { refreshFollowUps(id) }
                        } else {
                            if (evType == "user_message") {
                                live.resetTurn()
                                OrbJSON.str(parsed, "id")?.takeIf { it.isNotEmpty() }?.let { cid ->
                                    mState.followUps = mState.followUps.withDelivered(setOf(cid))
                                }
                            }
                            if (parsed?.get("sequence") == null && parsed?.get("seq") == null) {
                                scheduleCoalescedHistoryRefresh(id)
                            }
                        }
                    }
                }
            }
            mState.streamConnected = true
            try {
                kotlinx.coroutines.awaitCancellation()
            } finally {
                mState.streamConnected = false
                OrbWarmSyncCoordinator.detachMissionListener(core, id, token)
            }
        }
    }

    LaunchedEffect(isLive, historySettled) {
        if (!isLive && historySettled) live.clear()
    }

    LaunchedEffect(missionId, lifecycleOwner) {
        val id = missionId ?: return@LaunchedEffect
        val account = OrbDisk.currentScope()
        val clearEpoch = OrbReadCache.clearEpoch()
        val (cachedMessages, cachedEvents) = coroutineScope {
            val msgsTask = async { OrbReadCache.loadRowsAsync(messagesCacheKey) }
            val evsTask = async { OrbReadCache.loadRowsAsync(eventsCacheKey) }
            msgsTask.await() to evsTask.await()
        }
        val restored = if (cachedEvents.isNotEmpty() && chainIds.size <= 1 && !isCloudMission) {
            withContext(Dispatchers.IO) {
                if (OrbAnswerRecovery.enabled(context.filesDir, id)) {
                    OrbAnswerRecovery.restore(account, id, cachedEvents, OrbDisk.read(eventsCacheKey))
                } else null
            }
        } else null
        if (id != missionId || account != OrbDisk.currentScope() || clearEpoch != OrbReadCache.clearEpoch()) return@LaunchedEffect
        // An SSE response or optimistic send may have populated these during the read.
        if (cachedMessages.isNotEmpty()) messages = OrbConversationHistory.joinHistory(messages, cachedMessages, id)
        if (cachedEvents.isNotEmpty()) {
            events = if (events.isEmpty()) cachedEvents else mergeMissionEvents(cachedEvents, events)
            val targetEvents = OrbConversationHistory.forMission(cachedEvents, id).ifEmpty { cachedEvents }
            live.reconcileStored(targetEvents, working = isLive, streamAdvanced = false)
        }
        if (restored != null && events === cachedEvents &&
            OrbReadCache.readMemoryRows(eventsCacheKey) === cachedEvents &&
            recoveryObservation.compareAndSet(null, restored)
        ) {
            // The message projection may have lagged the atomic event commit.
            messages = OrbConversationHistory.merge(messages, cachedEvents, covered = true)
            answerIncomplete = true
        }
        OrbPresentation.remember(id)
        if (messages.isEmpty() && events.isEmpty()) {
            val preview = OrbReadCache.loadRowsAsync("presentation_$id").ifEmpty {
                try { OrbPresentation.load(id, core) } catch (e: Exception) {
                    if (e is kotlinx.coroutines.CancellationException) throw e
                    emptyList()
                }
            }
            if (messages.isEmpty()) messages = preview
        }
        lifecycleOwner.lifecycle.repeatOnLifecycle(Lifecycle.State.STARTED) {
            val canSkipInitial = !answerIncomplete && !isCloudMission && chainIds.size <= 1 &&
                OrbWarmSyncCoordinator.canSkipFullRefreshOnReopen(core, id)
            if (canSkipInitial && (messages.isNotEmpty() || events.isNotEmpty())) {
                historySettled = true
                activityRead = true
                liveRow?.let { OrbMissionUnreadStore.markSeen(it) }
            } else {
                loadHistory(id)
            }
            while (isActive) {
                val intervalMs = when {
                    isLive && mState.streamConnected && core.isMultiplexSyncHealthy -> 30_000L
                    isLive && mState.streamConnected -> 12_000L
                    isLive -> 3_500L
                    mState.streamConnected && core.isMultiplexSyncHealthy -> 60_000L
                    mState.streamConnected -> 25_000L
                    else -> 12_000L
                }
                delay(intervalMs)
                if (isLive || !mState.streamConnected || !core.isMultiplexSyncHealthy) {
                    loadHistory(id)
                }
            }
        }
    }

    // Local Direct (:8090) & SideSystem (orb-locald) live stream & completion poller: works fully offline
    // (airplane mode) without needing remote Orb Core to relay events or final results.
    LaunchedEffect(missionId, isLocalOriginMission, isLive, lifecycleOwner) {
        val id = missionId ?: return@LaunchedEffect
        if (!isLocalOriginMission) return@LaunchedEffect
        val isDirectLocal = OrbSideSystem.isDirectLocalMissionId(id)
        lifecycleOwner.lifecycle.repeatOnLifecycle(Lifecycle.State.STARTED) {
            var lastStreamedText = ""
            var lastStreamedThinking = ""
            val turnThinkEventId = "direct-think-$id-${messages.size}"
            val turnThinkSeq = (events.maxOfOrNull { it.int("sequence", "seq") ?: 0 } ?: 0) + 1
            while (isActive) {
                val poll = OrbSideSystem.pollLocalRun(id)
                if (id != missionId) break
                if (poll != null) {
                    poll.sessionId?.let { localSessionId = it }
                    if (poll.thinking.isNotEmpty() && poll.thinking != lastStreamedThinking) {
                        lastStreamedThinking = poll.thinking
                        val thinkRow = OrbRow(
                            turnThinkEventId,
                            mapOf(
                                "event_id" to turnThinkEventId,
                                "mission_id" to id,
                                "type" to "thinking",
                                "thinking" to poll.thinking,
                                "sequence" to turnThinkSeq,
                                "created_at" to java.time.Instant.now().toString()
                            )
                        )
                        events = events.filterNot { it.id == turnThinkEventId } + thinkRow
                    }
                    if (!poll.done) {
                        if (poll.text.isNotEmpty() && poll.text != lastStreamedText) {
                            lastStreamedText = poll.text
                            live.replace(poll.text)
                        }
                        delay(if (isDirectLocal) 120L else 400L)
                        continue
                    }
                    if (lastStreamedThinking.isNotEmpty()) {
                        OrbReadCache.saveRows(eventsCacheKey, events)
                    }
                    // Local run finished: commit final reply & status locally.
                    val origin = OrbSideSystem.fetchLocalOrigin(core, id)
                    if (id != missionId) break
                    val finalText = poll.text.trim().ifEmpty { origin?.str("sync_text")?.trim().orEmpty() }
                    val nowIso = java.time.Instant.now().toString()
                    val originHist = origin?.rows("history").orEmpty()
                    val baseMsgs = if (originHist.isNotEmpty() && originHist.size >= messages.size) {
                        originHist.mapIndexed { idx, row ->
                            val existingTs = messages.getOrNull(idx)?.str("created_at")
                            val ts = row.str("created_at") ?: existingTs ?: origin?.str("created_at") ?: nowIso
                            OrbRow("local-origin-$id-$idx", row.raw + ("created_at" to ts))
                        }
                    } else {
                        messages
                    }
                    val lastMsg = baseMsgs.lastOrNull()
                    val lastIsSameAssistant = lastMsg != null &&
                        (lastMsg.str("role", "sender", "author") ?: "").lowercase() == "assistant" &&
                        (lastMsg.str("content", "text", "message") ?: "").trim() == finalText
                    val finalMessages = if (finalText.isNotEmpty() && !lastIsSameAssistant) {
                        baseMsgs + OrbRow(
                            "local-origin-$id-reply-${baseMsgs.size}",
                            mapOf(
                                "role" to "assistant",
                                "content" to finalText,
                                "created_at" to nowIso
                            )
                        )
                    } else {
                        baseMsgs
                    }
                    if (finalMessages.isNotEmpty()) {
                        messages = finalMessages
                        OrbReadCache.saveRows(messagesCacheKey, finalMessages)
                    }
                    val failed = !poll.error.isNullOrBlank() ||
                        (poll.exitCode != null && poll.exitCode != 0) ||
                        origin?.str("status", "state") == "failed"
                    val finalStatus = origin?.str("status", "state")?.takeIf { it != "active" }
                        ?: if (failed) "failed" else "awaiting_user"
                    val finalStatusMsg = origin?.str("status_message")?.takeIf { it.isNotBlank() }
                        ?: poll.error?.takeIf { it.isNotBlank() }
                        ?: if (failed && poll.exitCode != null) "Local agent exited with code ${poll.exitCode}" else null
                    val baseMissionMap = (origin?.raw ?: currentMission?.raw ?: emptyMap()).toMutableMap()
                    baseMissionMap["id"] = id
                    baseMissionMap["status"] = finalStatus
                    baseMissionMap["local_run_active"] = false
                    baseMissionMap["updated_at"] = nowIso
                    if (finalStatusMsg != null) baseMissionMap["status_message"] = finalStatusMsg
                    val finalMission = OrbRow(id, baseMissionMap)
                    currentMission = finalMission
                    core.upsertMissionInMemory(finalMission)
                    errorMessage = null
                    historySettled = true
                    live.clear()
                    break
                } else {
                    val origin = OrbSideSystem.fetchLocalOrigin(core, id)
                    if (id != missionId) break
                    if (origin != null) {
                        val originHist = origin.rows("history")
                        if (originHist.isNotEmpty() && originHist.size >= messages.size) {
                            val nowIso = java.time.Instant.now().toString()
                            val merged = originHist.mapIndexed { idx, row ->
                                val existingTs = messages.getOrNull(idx)?.str("created_at")
                                val ts = row.str("created_at") ?: existingTs ?: origin.str("created_at") ?: nowIso
                                OrbRow("local-origin-$id-$idx", row.raw + ("created_at" to ts))
                            }
                            messages = merged
                            OrbReadCache.saveRows(messagesCacheKey, merged)
                        }
                        val st = origin.str("status", "state")
                        if (st != "active" && origin.bool("local_run_active") != true) {
                            currentMission = origin
                            core.upsertMissionInMemory(origin)
                            errorMessage = null
                            historySettled = true
                            live.clear()
                            break
                        }
                    }
                    if (!isLive) break
                    delay(700L)
                }
            }
        }
    }

    LaunchedEffect(missionId, lifecycleOwner) {
        val id = missionId ?: return@LaunchedEffect
        lifecycleOwner.lifecycle.repeatOnLifecycle(Lifecycle.State.STARTED) {
            if (mState.followUps.count > 0) {
                refreshFollowUps(id)
            }
            while (isActive) {
                delay(if (mState.followUps.count > 0 || (isLive && !core.isMultiplexSyncHealthy)) 4_000L else 30_000L)
                refreshFollowUps(id)
            }
        }
    }

    var latestTurns by remember { mutableStateOf<List<OrbTurn>>(emptyList()) }

    // Client-side slash commands (/btw, /fork, /clone, /pause), mirroring Orb.
    fun runMissionCommand(command: OrbMissionCommand, argument: String, typedToken: String? = null) {
        if (isParticipant) {
            errorMessage = "Only the mission owner can run ${command.trigger}."
            return
        }
        val id = missionId
        if (id == null) {
            errorMessage = "${command.trigger} needs an existing conversation."
            return
        }
        if (!editor.tryBeginCommand(typedToken)) return
        errorMessage = null
        scope.launch {
            try {
                val base = "/api/control/missions/${core.encodeComponent(id)}"
                when (command) {
                    OrbMissionCommand.Btw -> {
                        val question = argument.ifEmpty {
                            if (pendingAttachments.isNotEmpty()) "Please look at the attachments." else ""
                        }
                        sideAgentSession = OrbSideAgentSession(
                            parentId = id,
                            initialQuestion = question,
                            contextTurns = latestTurns
                        )
                        UsageTelemetry.trackAction(UsageTelemetry.Action.Btw, "composer")
                    }
                    OrbMissionCommand.Fork -> {
                        val nativeFallback = backends.firstOrNull()?.str("id", "slug") ?: "claudecode"
                        val targetBackend = if (isCloudMission || selectedBackend in setOf("cursor_cloud", "grok_bot", "hermes") || selectedBackend.startsWith("cloud_")) {
                            nativeFallback
                        } else {
                            selectedBackend
                        }
                        val body = mutableMapOf<String, Any?>(
                            "backend" to targetBackend,
                            "model_override" to if (isCloudMission) "" else selectedModel,
                            "model_effort" to null,
                            "idempotency_key" to UUID.randomUUID().toString()
                        )
                        if (isCloudMission && selectedNodeId.isNotEmpty() && selectedNodeId != "core") {
                            body["remote_node_id"] = selectedNodeId
                        }
                        val created = OrbJSON.dict(core.request("$base/fork", method = "POST", body = body))
                            ?: throw OrbError("Fork failed.")
                        core.refreshMissionsQuietly()
                        currentMission = OrbRow(created)
                        uiFlags.commandBanner = if (isCloudMission) "Continued in workspace" else "Forked into a new conversation"
                        UsageTelemetry.trackAction(UsageTelemetry.Action.Fork, "composer")
                    }
                    OrbMissionCommand.Clone -> {
                        val body = mutableMapOf<String, Any?>(
                            "backend" to selectedBackend,
                            "clone_messages" to false
                        )
                        if (selectedModel.isNotEmpty()) body["model_override"] = selectedModel
                        if (argument.isNotEmpty()) body["title"] = argument
                        val created = OrbJSON.dict(core.request("$base/clone", method = "POST", body = body))
                            ?: throw OrbError("Clone failed.")
                        core.refreshMissionsQuietly()
                        currentMission = OrbRow(created)
                        uiFlags.commandBanner = "Cloned into a new conversation"
                    }
                    OrbMissionCommand.Pause -> {
                        core.request("$base/pause", method = "POST", body = mapOf("actor" to "orb-android"))
                        core.refreshMissionsQuietly()
                        loadHistory(id)
                        uiFlags.commandBanner = "Agent paused"
                    }
                }
                editor.acceptCommand(typedToken)
            } catch (e: Throwable) {
                errorMessage = e.message ?: "${command.trigger} failed"
            } finally {
                editor.finishSend(typedToken)
            }
        }
    }

    fun applyQueueReceipt(receipt: OrbDict, clientId: String, content: String, lastSequence: Long?) {
        val queueId = (receipt["id"] as? String)?.takeIf { it.isNotBlank() } ?: clientId
        val queued = receipt["queued"] == true
        mState.followUps = if (queued && queueId != clientId) {
            mState.followUps.postFailed(clientId).enqueue(queueId, content, lastSequence).posted(queueId, true)
        } else mState.followUps.posted(clientId, queued)
    }

    /** Optimistic follow-up while a turn runs: the row shows now, Core queues it durably. */
    fun queueFollowUp(id: String, content: String, token: String? = null, continueAfter: String? = null) {
        editor.beginSend(token)
        val clientId = UUID.randomUUID().toString()
        val lastSequence = maxOf(
            lastMissionSequence(events, id) ?: Long.MIN_VALUE,
            lastMissionSequence(messages, id) ?: Long.MIN_VALUE
        ).takeIf { it != Long.MIN_VALUE }
        mState.followUps = mState.followUps.enqueue(clientId, content, lastSequence = lastSequence)
        UsageTelemetry.trackAction(UsageTelemetry.Action.Queue, "composer")
        scope.launch {
            try {
                mState.settingsSaveJob?.join()
                val msgBody = mutableMapOf<String, Any?>(
                    "content" to content,
                    "mission_id" to id,
                    "queue_followup" to true,
                    "client_message_id" to clientId
                )
                val cyber = OrbCyberAccess.requireFollowUp(core, id, content) { msgBody.requestLocalTurn(it) }
                if (cyber != null) {
                    msgBody["cyber_access"] = cyber.mode.wire
                    if (!cyber.revision.isNullOrEmpty()) msgBody["cyber_revision"] = cyber.revision
                }
                val intent = editor.journal.prepare(token, msgBody, continueAfter).await()
                val receipt = editor.post(core, intent)
                applyQueueReceipt(receipt, clientId, content, lastSequence)
                if (!currentEditor()) return@launch
                if (receipt["queued"] != true) loadHistory(id)
                refreshFollowUps(id)
            } catch (e: Throwable) {
                if (!editor.ownsSend(token)) return@launch
                mState.followUps = mState.followUps.postFailed(clientId)
                errorMessage = OrbCyberAccess.error(e)
            } finally {
                editor.finishSend(token)
            }
        }
    }

    fun editQueued(queueId: String, content: String) {
        val id = missionId ?: return
        val editToken = editor.draft.token
        val before = mState.followUps.row(queueId)
        if (before == null) {
            errorMessage = "This message was already sent. Copy your edit before cancelling."
            return
        }
        val wireContent = OrbMessagePresentation.replaceUserText(before.content, content)
        val expectedRev = mState.followUps.expectedRevision(queueId)
        val staged = mState.followUps.edit(queueId, wireContent, expectedServerRev = expectedRev)
        if (staged.edits[queueId] != wireContent) {
            errorMessage = "This message was already sent. Copy your edit before cancelling."
            return
        }
        mState.followUps = staged
        scope.launch {
            try {
                OrbCyberAccess.requireFollowUp(core, id, content)
            } catch (e: Exception) {
                mState.followUps = mState.followUps.editReverted(queueId)
                errorMessage = OrbCyberAccess.error(e)
                return@launch
            }
            val patchBody = mutableMapOf<String, Any>("content" to wireContent)
            if (expectedRev != null) patchBody["expected_revision"] = expectedRev
            var errorDetail = ""
            val status = try {
                core.request("/api/control/queue/${core.encodeComponent(queueId)}", method = "PATCH", body = patchBody)
                200
            } catch (e: OrbError) {
                errorDetail = e.message.orEmpty()
                e.status ?: -1
            } catch (e: Throwable) {
                -1
            }
            val outcome = OrbSendFlow.editOutcome(status.takeIf { it >= 0 })
            editor.finishQueueEdit(queueId, editToken, outcome)
            when (outcome) {
                OrbEditOutcome.Edited -> {
                    mState.followUps = mState.followUps.editConfirmed(
                        queueId,
                        wireContent,
                        expectedServerRev = expectedRev,
                        confirmedAtMs = System.currentTimeMillis()
                    )
                    UsageTelemetry.trackAction(UsageTelemetry.Action.MessageEdit, "followup_queue")
                }
                OrbEditOutcome.Unsupported -> {
                    mState.followUps = mState.followUps.editReverted(queueId)
                    errorMessage = "This edit cannot be saved atomically. The queued messages have not been changed."
                }
                OrbEditOutcome.AlreadySent -> {
                    mState.followUps = mState.followUps.editReverted(queueId)
                    val isRevConflict = status == 409 && (errorDetail.contains("revision", ignoreCase = true) || errorDetail.contains("stale", ignoreCase = true))
                    errorMessage = if (isRevConflict) {
                        "Queue changed on another client; refreshed queue before editing."
                    } else {
                        "This message was already sent. Copy your edit before cancelling."
                    }
                    loadHistory(id)
                }
                OrbEditOutcome.Failed -> {
                    mState.followUps = mState.followUps.editReverted(queueId)
                    errorMessage = "Couldn't save the edit."
                }
            }
            refreshFollowUps(id)
        }
    }

    fun removeQueued(queueId: String) {
        val id = missionId ?: return
        if (editor.draft.edit == queueId) {
            errorMessage = "Cancel your edit before removing this message."
            return
        }
        mState.followUps = mState.followUps.hide(queueId)
        scope.launch {
            try {
                core.request("/api/control/queue/${core.encodeComponent(queueId)}", method = "DELETE")
                refreshFollowUps(id)
            } catch (e: OrbError) {
                // 404: already removed; 409 already_delivered/claimed: Core already sent it.
                // Either way the row is gone from the queue: refresh, never show the raw body.
                val consumed = e.status == 409 && Regex("already_delivered|already_claimed|queue_admit:[123]:5").containsMatchIn(e.body ?: e.message)
                if (e.status == 404 || consumed) {
                    refreshFollowUps(id)
                } else {
                    mState.followUps = mState.followUps.unhide(queueId)
                    errorMessage = "Couldn't remove the queued message. Try again."
                }
            } catch (e: Throwable) {
                mState.followUps = mState.followUps.unhide(queueId)
                errorMessage = "Couldn't remove the queued message. Try again."
            }
        }
    }

    // Follow the latest message only while the reader has not scrolled away.
    val transcriptFollow = remember(missionId) { OrbTranscriptFollow() }
    fun syncFollow() { mState.followPinned = transcriptFollow.pinned }

    fun performSendTurn(rawInput: String? = null, cyberAssertion: OrbCyberSelection? = null, continueAfter: String? = null) {
        val composeMode = OrbComposeMode.entries.firstOrNull { it.name == editor.draft.mode } ?: OrbComposeMode.Message
        val baseText = (rawInput ?: inputText).trim()
        if (baseText.isEmpty() && editor.visibleFiles.isEmpty()) return
        transcriptFollow.pin(); syncFollow()
        if (rawInput == null) {
            OrbMissionCommand.parse(baseText)?.let { (command, arg) ->
                runMissionCommand(command, arg, editor.draft.token)
                return
            }
        }
        if ((handoffActive || liveRow?.let { OrbMissionTree.isLive(it) } == true) && rawInput == null && missionId != null && editor.visibleFiles.isEmpty()) {
            queueFollowUp(missionId, composeMode.wrapPrompt(baseText), editor.draft.token, continueAfter)
            return
        }

        val isCloudServiceForLaunch = selectedBackend in setOf("cursor_cloud", "grok_bot", "hermes")
        if (currentMission == null && !isCloudServiceForLaunch && !isAdmin && (selectedNodeId == "core" || (selectedWorkspaceId.isEmpty() && selectedNodeId.isEmpty()))) {
            errorMessage = "Select an available compute machine or cloud VM."
            return
        }
        if (currentMission == null && !isCloudServiceForLaunch && selectedWorkspaceId.isEmpty() && selectedNodeId.isNotEmpty() && selectedNodeId != "core" && selectedBackend == "opencode" && selectedModel.isBlank() && nodePinnedByUser) {
            errorMessage = "Choose an explicit model to run OpenCode on a remote machine, or select Core."
            return
        }

        val sendToken = editor.draft.token.takeIf { rawInput == null }
        val attachmentsSnapshot = if (rawInput == null) editor.draft.files else emptyList()
        val clientId = UUID.randomUUID().toString()
        editor.beginSend(sendToken)
        errorMessage = null
        errorRemoteLog = null
        lastErrorWasSend = false

        scope.launch {
            try {
                val uploadTargetNode = if (missionId != null) {
                    currentMission?.str("remote_node_id", "node_id")
                        ?: OrbJSON.str(currentMission?.dict("remote_job"), "node_id")
                        ?: selectedNodeId
                } else {
                    if (isCloudServiceForLaunch || selectedWorkspaceId.isNotEmpty()) null else selectedNodeId
                }
                val uploaded = mutableListOf<OrbUploadedAttachment>()
                for (att in attachmentsSnapshot) {
                    uploaded.add(OrbAttachmentUploader.upload(att, core, nodeId = uploadTargetNode))
                }
                val formattedText = OrbAttachmentUploader.formatPrompt(baseText, uploaded)
                val finalPrompt = composeMode.wrapPrompt(formattedText)

                // Optimistic user message: the exact text Core will store, so the
                // copy that comes back in events replaces it instead of doubling it.
                live.resetTurn()
                if (!currentEditor()) return@launch
                val existingId = missionId
                val optimistic = OrbConversationHistory.optimisticUser("local-$clientId", existingId, finalPrompt, clientId)
                messages = messages + optimistic

                if (existingId != null) {
                    mState.settingsSaveJob?.join()
                    if (!currentEditor()) return@launch
                    val row = currentMission
                    val isDirectRow = OrbSideSystem.isDirectLocalMissionId(existingId) || OrbSideSystem.isDirectLocalMission(row)
                    val rowBackend = row?.str("backend", "harness", "backend_id").orEmpty()
                    val persistedModel = row?.str("model_override") ?: ""
                    val desiredModel = selectedModel.trim()
                    if (!isDirectRow && row?.isParticipant != true && !rowBackend.startsWith("cloud_") && !(isLocalOriginMission && (row?.bool("local_sync_pending") == true || !core.isMultiplexSyncHealthy)) && (rowBackend.isEmpty() || selectedBackend == rowBackend) && desiredModel != persistedModel) {
                        val updated = OrbJSON.dict(
                            core.request(
                                path = "/api/control/missions/${core.encodeComponent(existingId)}/settings",
                                method = "PATCH",
                                body = mapOf("model_override" to desiredModel, "resume" to false)
                            )
                        )
                        if (updated != null) {
                            val savedRow = mergeConfirmedSettingsInto(currentMission, updated, existingId)
                            currentMission = savedRow
                            core.upsertMissionInMemory(savedRow)
                        }
                    }
                    if (isDirectRow) {
                        val baseMission = row ?: OrbRow(existingId, mapOf("id" to existingId, "backend" to OrbSideSystem.DIRECT_LINFER_BACKEND))
                        val updatedRow = OrbSideSystem.sendDirectLocalFollowUp(
                            mission = baseMission,
                            prompt = finalPrompt,
                            model = desiredModel,
                            effort = cloudState.selectedCloudEffort,
                            existingMessages = messages
                        )
                        currentMission = updatedRow
                        core.upsertMissionInMemory(updatedRow)
                        OrbReadCache.saveRowsMemoryOnly(messagesCacheKey, messages)
                        errorMessage = null
                        if (editor.draft.token == sendToken) editor.update(OrbSendDraft(mode = editor.draft.mode))
                    } else if (isLocalOriginMission && row != null && (row.bool("local_sync_pending") == true || !core.isMultiplexSyncHealthy)) {
                        val updatedRow = OrbSideSystem.sendLocalFollowUp(
                            core = core,
                            mission = row,
                            prompt = finalPrompt,
                            model = desiredModel,
                            sessionId = localSessionId
                        )
                        currentMission = updatedRow
                        core.upsertMissionInMemory(updatedRow)
                        OrbReadCache.saveRowsMemoryOnly(messagesCacheKey, messages)
                        errorMessage = null
                        if (editor.draft.token == sendToken) editor.update(OrbSendDraft(mode = editor.draft.mode))
                    } else if (rowBackend.startsWith("cloud_")) {
                        val cloudMsgBody = mutableMapOf<String, Any?>(
                            "mission_id" to existingId,
                            "content" to finalPrompt,
                            "client_message_id" to clientId
                        )
                        if (rowBackend == "cloud_hermes" && cloudState.shouldSendHermesSelection(existingId)) {
                            cloudMsgBody.putAll(OrbAdminFormatting.buildHermesFollowUpFields(desiredModel, cloudState.selectedCloudEffort))
                        }
                        editor.post(core, editor.journal.prepare(sendToken, cloudMsgBody, continueAfter).await())
                        if (!currentEditor()) return@launch
                        loadHistory(existingId)
                        core.refreshMissionsQuietly()
                    } else {
                        val msgBody = mutableMapOf<String, Any?>(
                            "mission_id" to existingId,
                            "content" to finalPrompt,
                            "client_message_id" to clientId
                        )
                        msgBody.requestLocalTurn(row)
                        val cyber = cyberAssertion ?: cyberSelection
                        if (rowBackend == "codex" && cyber != null) {
                            msgBody["cyber_access"] = cyber.mode.wire
                            if (!cyber.revision.isNullOrEmpty()) msgBody["cyber_revision"] = cyber.revision
                        }
                        // An ambiguous Core reply never authorizes a second local dispatch.
                        editor.post(core, editor.journal.prepare(sendToken, msgBody, continueAfter).await())
                        if (!currentEditor()) return@launch
                        loadHistory(existingId)
                        core.refreshMissionsQuietly()
                    }
                } else {
                    val slug = project.str("slug", "id") ?: project.id
                    val tags = mutableListOf<String>()
                    if (composeMode == OrbComposeMode.Goal) tags.add("orb-mode:goal")
                    val cleanFolder = OrbMissionTree.normalizeFolder(initialFolder)

                    val isCloudService = selectedBackend in setOf("cursor_cloud", "grok_bot", "hermes")
                    val body = if (isCloudService) {
                        val accounts = if (cloudState.cloudAccounts.isNotEmpty()) {
                            cloudState.cloudAccounts
                        } else {
                            try {
                                core.fetchRows("/api/cloud/accounts", "items").also {
                                    if (it.isNotEmpty()) cloudState.cloudAccounts = it
                                }
                            } catch (e: CancellationException) {
                                throw e
                            } catch (_: Throwable) {
                                emptyList()
                            }
                        }
                        val resolvedAccount = selectedAccount.ifEmpty {
                            accounts.firstOrNull { it.str("provider") == selectedBackend && it.bool("available") == true }?.str("id")
                                ?: accounts.firstOrNull { it.str("provider") == selectedBackend }?.str("id")
                                ?: OrbAdminFormatting.defaultCloudAccountId(selectedBackend)
                        }
                        if (selectedBackend == "cursor_cloud" && (selectedRepo.isBlank() || selectedGitRef.isBlank())) {
                            throw OrbError("Choose a repository and Git reference for Cursor Cloud.")
                        }
                        val cloudSpec = OrbAdminFormatting.buildCloudCreateSpec(
                            provider = selectedBackend,
                            account = resolvedAccount,
                            model = selectedModel,
                            effort = cloudState.selectedCloudEffort,
                            repository = selectedRepo,
                            gitRef = selectedGitRef
                        )
                        val cloudBody = mutableMapOf<String, Any?>(
                            "prompt" to finalPrompt,
                            "title" to OrbJSON.cleanTitle(baseText).take(72),
                            "project" to slug,
                            "folder" to cleanFolder,
                            "idempotency_key" to UUID.randomUUID().toString(),
                            "cloud" to cloudSpec
                        )
                        if (tags.isNotEmpty()) cloudBody["tags"] = tags
                        cloudBody
                    } else {
                        val nativeBody = mutableMapOf<String, Any?>(
                            "prompt" to finalPrompt,
                            "title" to OrbJSON.cleanTitle(baseText).take(72),
                            "project" to slug,
                            "folder" to cleanFolder,
                            "backend" to selectedBackend
                        )
                        if (tags.isNotEmpty()) nativeBody["tags"] = tags
                        if (OrbCyberAccess.nativeCodex(selectedBackend)) nativeBody["cyber_access"] = selectedCyber.wire
                        if (selectedBackend == "claudecode") nativeBody["permission_mode"] = selectedPermissionMode.wire
                        if (selectedWorktreeMode != OrbWorktreeLaunchMode.Auto) nativeBody["worktree_mode"] = selectedWorktreeMode.wire
                        if (selectedModel.isNotEmpty()) nativeBody["model_override"] = selectedModel
                        if (selectedWorkspaceId.isNotEmpty()) nativeBody["workspace_id"] = selectedWorkspaceId
                        if (selectedWorkspaceId.isEmpty() && selectedNodeId.isNotEmpty() && selectedNodeId != "core" && selectedNodeId != OrbSideSystem.LOCAL_NODE_ID) {
                            if (OrbManagedMachines.isAutoManagedTarget(selectedNodeId) && selectedBackend in setOf("grok", "vibe")) {
                                throw OrbError("${OrbAgentCatalog.backendLabel(selectedBackend, backends)} is not supported on managed cloud VMs. Choose Claude Code, Codex, OpenCode, or Antigravity, or select Core.")
                            }
                            if (selectedBackend == "opencode" && selectedModel.isBlank()) {
                                if (nodePinnedByUser) {
                                    throw OrbError("Choose an explicit model to run OpenCode on a remote machine, or select Core.")
                                }
                            } else {
                                nativeBody["remote_node_id"] = selectedNodeId
                                if (allow24hCommitment && OrbManagedMachines.isAutoManagedTarget(selectedNodeId)) {
                                    nativeBody["managed_allow_24h_commitment"] = true
                                }
                            }
                        }
                        if (selectedAccount.isNotEmpty()) nativeBody["account_id"] = selectedAccount
                        if (selectedRepo.isNotEmpty()) nativeBody["repo"] = selectedRepo
                        if (selectedGitRef.isNotEmpty()) nativeBody["git_ref"] = selectedGitRef
                        if (selectedConfigProfile.isNotEmpty()) nativeBody["config_profile"] = selectedConfigProfile
                        nativeBody
                    }

                    val launchDirectPhone = OrbSideSystem.shouldUseDirectPhoneMode(
                        selectedModel = selectedModel,
                        selectedNodeId = selectedNodeId,
                        selectedWorkspaceId = selectedWorkspaceId,
                        isCloudService = isCloudService
                    )
                    val launchSideSystemLocal = OrbSideSystem.shouldUseSideSystemLocalMode(
                        selectedNodeId = selectedNodeId,
                        selectedWorkspaceId = selectedWorkspaceId,
                        isCloudService = isCloudService
                    )
                    val launchedLocally = launchDirectPhone || launchSideSystemLocal
                    val row = if (launchDirectPhone) {
                        OrbSideSystem.launchDirectLocalMission(
                            projectSlug = slug,
                            folder = cleanFolder,
                            prompt = finalPrompt,
                            model = selectedModel,
                            effort = cloudState.selectedCloudEffort,
                            title = OrbJSON.cleanTitle(baseText).take(72)
                        )
                    } else if (launchSideSystemLocal) {
                        OrbSideSystem.launchLocalMission(
                            core = core,
                            projectSlug = slug,
                            prompt = finalPrompt,
                            backend = selectedBackend,
                            model = selectedModel,
                            title = OrbJSON.cleanTitle(baseText).take(72),
                            permissionMode = if (selectedBackend == "claudecode") selectedPermissionMode.wire else null
                        )
                    } else {
                        val created = core.request("/api/control/missions", method = "POST", body = body)
                        val envelope = OrbJSON.dict(created)
                        val dict = OrbJSON.dict(envelope?.get("mission")) ?: envelope
                        dict?.takeIf { (it["id"] as? String)?.isNotBlank() == true }?.let {
                            val rawRow = OrbRow(it)
                            if (isCloudService && selectedModel.isNotBlank() && rawRow.str("model_override", "model", "model_id").isNullOrEmpty()) {
                                OrbRow(rawRow.id, rawRow.raw + ("model_override" to selectedModel.trim()))
                            } else rawRow
                        }
                    }
                    if (row == null || row.id.isBlank()) throw OrbError("Mission creation unconfirmed. Your draft is kept.")
                    if (currentEditor()) {
                        if (isCloudService) cloudState.adoptCreatedMission(row.id)
                        // Carry the optimistic user message across the null -> row.id
                        // remember(missionId) boundary in memory so it never disappears
                        // (especially in airplane mode when remote history fetch fails).
                        val fallbackTs = optimistic.str("created_at") ?: java.time.Instant.now().toString()
                        val initialHistory = row.rows("history")
                        val seededInitial = if (initialHistory.isNotEmpty()) {
                            initialHistory.mapIndexed { idx, h ->
                                val ts = h.str("created_at") ?: fallbackTs
                                OrbRow("local-origin-${row.id}-$idx", h.raw + ("created_at" to ts))
                            }
                        } else {
                            listOf(optimistic.copy(raw = optimistic.raw + ("mission_id" to row.id)))
                        }
                        OrbReadCache.saveRowsMemoryOnly("mission_msgs_${row.id}", seededInitial)
                        if (launchedLocally) {
                            launchedLocallyId = row.id
                            core.upsertMissionInMemory(row)
                            errorMessage = null
                        }
                        val destination = OrbSendJournal(journalRoot, OrbSendScope(endpoint, sendAccount, row.id))
                        // Creation has committed. A draft conflict must not invite a second launch.
                        val moved = try {
                            editor.adopt(destination, sendToken)
                            true
                        } catch (e: kotlinx.coroutines.CancellationException) {
                            throw e
                        } catch (e: Exception) {
                            if (currentEditor()) errorMessage = if (e is OrbError) e.message
                                else "Mission created. Could not move the launch draft."
                            false
                        }
                        if (!currentEditor()) return@launch
                        if (moved && editor.draft.token != sendToken) adopted = destination.scope to editor.draft
                        currentMission = row
                        if (launchedLocally) {
                            historySettled = true
                        }
                        core.refreshMissionsQuietly()
                        if ((!launchedLocally || core.isMultiplexSyncHealthy) && !OrbSideSystem.isDirectLocalMissionId(row.id)) {
                            loadHistory(row.id)
                        }
                    }
                }
            } catch (e: Throwable) {
                if (!editor.ownsSend(sendToken)) return@launch
                messages = messages.filterNot { it.id == "local-$clientId" }
                errorRemoteLog = (e as? OrbError)?.remoteLog
                lastErrorWasSend = true
                errorMessage = OrbCyberAccess.error(e)
            } finally {
                editor.finishSend(sendToken)
            }
        }
    }

    fun sendTurn(rawInput: String? = null, continueAfter: String? = null) {
        if (editor.isSending) return
        val sendingDraft = editor.draft
        val text = (rawInput ?: inputText).trim()
        if (text.isEmpty() && editor.visibleFiles.isEmpty()) return
        // A queue PATCH edits text only. Never dispatch it as a slash command
        // or reconcile it against an earlier ordinary send.
        if (rawInput == null && missionId != null) {
            sendingDraft.edit?.let { editQueued(it, text); return }
        }
        val submitted = sendingDraft.token.takeIf { rawInput == null }
        fun canSubmit(): Boolean {
            if (!currentEditor()) return false
            if (rawInput != null || editor.draft.token == sendingDraft.token) return true
            errorMessage = "Draft changed while checking the send. Review it and send again."
            return false
        }
        fun dispatch(cyber: OrbCyberSelection? = null) {
            editor.finishSend(submitted)
            if (canSubmit()) performSendTurn(rawInput, cyber, continueAfter)
        }
        editor.beginSend(submitted)
        scope.launch {
            try {
                if (rawInput == null && missionId != null) {
                    val store = editor.journal
                    val previous = store.previous(sendingDraft.token).await()
                    if (previous != null && previous.id != continueAfter && sendingDraft.edit == null) {
                        if (currentEditor()) separateSend = sendingDraft.token to previous.id
                        editor.finishSend(submitted)
                        return@launch
                    }
                    val retry = store.current(sendingDraft.token).await()
                    if (retry != null) {
                        val original = checkNotNull(OrbJSON.dict(OrbJSON.parse(retry.json)))
                        OrbCyberAccess.requireFollowUp(core, missionId, original["content"] as String)
                        if (canSubmit()) {
                            val receipt = editor.post(core, retry)
                            if (!currentEditor()) {
                                editor.finishSend(submitted)
                                return@launch
                            }
                            val content = original["content"] as String
                            if (original["queue_followup"] == true) {
                                val seq = lastMissionSequence(events, missionId)
                                mState.followUps = mState.followUps.enqueue(retry.id, content, seq)
                                applyQueueReceipt(receipt, retry.id, content, seq)
                            } else if (messages.none { OrbSendEvidence(it.raw).echoId == retry.id }) {
                                messages = messages + OrbConversationHistory.optimisticUser("local-${retry.id}", missionId, content, retry.id)
                            }
                            core.refreshMissionsQuietly()
                            loadHistory(missionId)
                            refreshFollowUps(missionId)
                        }
                        editor.finishSend(submitted)
                        return@launch
                    }
                }
                if (remoteGoalTarget && (missionId != null || !defaultOpenCodeOnCore)) {
                    val goal = composeMode == OrbComposeMode.Goal || Regex("^/goal(?:\\s|$)", RegexOption.IGNORE_CASE).containsMatchIn(text)
                    if (missionId == null) {
                        OrbNativeLaunch.require(selectedNodeId, selectedBackend.takeIf { goal }) { core.fetchDict("/api/remote-nodes") }
                    } else if (goal) throw OrbError(OrbRemoteGoal.UNSUPPORTED)
                }
                validateComposerSkills(composeMode.wrapPrompt(text))?.let { err ->
                    errorMessage = err
                    editor.finishSend(submitted)
                    return@launch
                }
                val mission = currentMission
                if (mission != null) {
                    val missionBackend = mission.str("backend", "harness", "backend_id").orEmpty()
                    val cyber = if (isLocalOriginMission && !OrbCyberAccess.nativeCodex(missionBackend)) {
                        null
                    } else {
                        OrbCyberAccess.requireFollowUp(core, mission.id, composeMode.wrapPrompt(text))
                    }
                    dispatch(cyber)
                    return@launch
                }
                if (!OrbCyberAccess.nativeCodex(selectedBackend)) {
                    dispatch()
                    return@launch
                }
                val selection = selectedCyber
                val backend = selectedBackend
                val model = selectedModel
                if (OrbCyberAccess.nativeGoal(backend, composeMode.wrapPrompt(text)) &&
                    composeMode.wrapPrompt(text).trim().equals("/goal", ignoreCase = true))
                    throw OrbError(OrbCyberAccess.EMPTY_GOAL)
                val remote = (selectedWorkspaceId.isEmpty() &&
                    selectedNodeId.isNotEmpty() && selectedNodeId != "core" &&
                    selectedBackend !in setOf("cursor_cloud", "grok_bot", "hermes") &&
                    !defaultOpenCodeOnCore)
                OrbCyberAccess.requireSupport(model, selection, remote,
                    OrbCyberAccess.nativeGoal(backend, composeMode.wrapPrompt(text))) { path ->
                    OrbJSON.dict(core.request(path)) ?: emptyMap()
                }
                dispatch()
            } catch (e: Exception) {
                if (!editor.ownsSend(submitted)) return@launch
                errorRemoteLog = (e as? OrbError)?.remoteLog
                lastErrorWasSend = true
                errorMessage = OrbCyberAccess.error(e)
                editor.finishSend(submitted)
            }
        }
    }

    separateSend?.let { (token, priorId) ->
        AlertDialog(
            onDismissRequest = { separateSend = null },
            title = { Text("Send a separate message?") },
            text = { Text("The previous message may already have arrived. Sending this draft could start another turn.") },
            confirmButton = {
                TextButton(onClick = {
                    separateSend = null
                    if (editor.draft.token == token) sendTurn(continueAfter = priorId)
                    else errorMessage = "Draft changed. Review it and send again."
                }) { Text("Send separately") }
            },
            dismissButton = { TextButton(onClick = { separateSend = null }) { Text("Keep draft") } }
        )
    }

    // Follow-ups now live in Core's durable queue: Core delivers them in order
    // when the turn ends, so nothing is drained from the phone.

    fun stopMission() {
        val id = missionId ?: return
        uiFlags.isStopping = true
        mState.handoff = null
        scope.launch {
            try {
                if (isLocalOriginMission) {
                    OrbSideSystem.stopLocalRun(id)
                }
                if (OrbSideSystem.isDirectLocalMissionId(id)) {
                    OrbSideSystem.fetchLocalOrigin(core, id)?.let { updated ->
                        currentMission = updated
                        core.upsertMissionInMemory(updated)
                    }
                } else if (isCloudMission) {
                    core.request("/api/control/missions/${core.encodeComponent(id)}/cloud/cancel", method = "POST")
                } else if (!isLocalOriginMission || core.isMultiplexSyncHealthy) {
                    orbTry(OrbLog.Category.Network, "/api/control/missions") {
                        core.request("/api/control/missions/$id/cancel", method = "POST")
                    }.onFailure {
                        core.request("/api/control/missions/$id/stop", method = "POST")
                    }
                }
                core.refreshMissionsQuietly()
            } catch (e: Throwable) {
                errorMessage = e.message
            } finally {
                uiFlags.isStopping = false
            }
        }
    }

    fun forceSlotNow() {
        val id = missionId ?: return
        if (mState.isForcingSlot || !canForceSlot) return
        mState.isForcingSlot = true
        scope.launch {
            try {
                val res = core.request("/api/control/missions/${core.encodeComponent(id)}/force-slot", method = "POST")
                val updated = OrbJSON.dict(res)
                if (updated != null) {
                    currentMission = OrbRow(id, updated)
                }
                core.refreshMissionsQuietly()
                loadHistory(id)
            } catch (e: Throwable) {
                errorMessage = "Couldn't run immediately. ${e.message ?: ""}".trim()
            } finally {
                mState.isForcingSlot = false
            }
        }
    }

    /**
     * Send now: the row leaves the queue and the message enters the thread in the
     * same frame; Core promotes it (stop, then this message next under the same
     * id) or injects it live. A refusal puts everything back.
     */
    fun sendQueuedNow(queueId: String) {
        val id = missionId ?: return
        if (editor.draft.edit != null) return
        val row = mState.followUps.row(queueId) ?: return
        if (row.sending) return
        val localId = "local-sendnow-$queueId"
        live.resetTurn()
        mState.followUps = mState.followUps.hide(queueId)
        messages = messages + OrbConversationHistory.optimisticUser(localId, id, row.content)
        mState.handoff = OrbHandoff(queueId, System.currentTimeMillis())
        scope.launch {
            try {
                OrbCyberAccess.requireFollowUp(core, id, row.content)
                val resp = OrbJSON.dict(
                    core.request("/api/control/queue/${core.encodeComponent(queueId)}/send-now?interrupt=true", method = "POST")
                )
                when (OrbSendFlow.sendNowOutcome(resp)) {
                    OrbSendFlow.SendNow.Live -> mState.handoff = null
                    OrbSendFlow.SendNow.Promoted -> Unit // mState.handoff ends when the new turn runs
                    OrbSendFlow.SendNow.Fallback -> {
                        OrbCyberAccess.requireFollowUp(core, id, row.content)
                        // Older Core without promote: stop the turn, then send this message.
                        messages = messages.filterNot { it.id == localId }
                        orbTry(OrbLog.Category.Network, "/api/control/queue") {
                            core.request("/api/control/queue/${core.encodeComponent(queueId)}", method = "DELETE")
                        }
                        orbTry(OrbLog.Category.Network, "/api/control/missions") {
                            core.request("/api/control/missions/$id/cancel", method = "POST")
                        }
                        sendTurn(OrbMessagePresentation.parse(row.content).text)
                    }
                }
                core.refreshMissionsQuietly()
                refreshFollowUps(id)
            } catch (e: Throwable) {
                messages = messages.filterNot { it.id == localId }
                mState.followUps = mState.followUps.unhide(queueId)
                mState.handoff = null
                errorMessage = OrbCyberAccess.error(e)
            }
        }
    }

    // The transcript is rebuilt when history changes; a streaming frame only adds its bubble.
    // Changes on the first delta and on clear only; the text itself is read by the bubble.
    val hasStreamingText = live.hasText
    val thoughtPieces = (currentMission ?: liveRow)?.str("backend")?.lowercase() in setOf("claudecode", "claude", "pi")
    val baseTurns = remember(messages, events, hasStreamingText, isLive, liveRow, thoughtPieces) {
        OrbTimelineBuilder.buildBase(
            messages = messages,
            events = events,
            hasStreamingText = hasStreamingText,
            isLive = isLive,
            startedAt = liveRow?.str("root_started_at", "started_at", "created_at"),
            thoughtPieces = thoughtPieces
        )
    }
    val activityLoad = OrbActivityLoad.of(
        live = isLive && !isLocalOriginMission,
        empty = !hasStreamingText && baseTurns.turns.none { it is OrbTurn.WorkFold && it.isLive && (it.steps.isNotEmpty() || it.narration.isNotEmpty()) },
        read = activityRead,
        failed = activityFailed,
        stalled = activityStalled
    )
    LaunchedEffect(missionId, activityLoad == OrbActivityLoad.Loading) {
        if (activityLoad == OrbActivityLoad.Loading) {
            delay(OrbActivityLoad.STALL_MS)
            activityStalled = true
        }
    }
    val allTurns = remember(baseTurns, hasStreamingText) { OrbTimelineBuilder.withLiveBubble(baseTurns, hasStreamingText) }

    LaunchedEffect(allTurns) {
        latestTurns = allTurns
        transcriptFollow.advanceLayoutEpoch()
        transcriptFollow.verifyClientParity(
            transcriptSeq = events.lastOrNull()?.int("sequence") ?: allTurns.size,
            markdownBlocksCount = allTurns.size,
            sendQueueDepth = if (inputText.isNotBlank()) 1 else 0
        )
    }
    val turns = remember(allTurns, mState.visibleTurnLimit) {
        if (allTurns.size > mState.visibleTurnLimit) allTurns.takeLast(mState.visibleTurnLimit) else allTurns
    }
    DisposableEffect(missionId) {
        missionId?.let { OrbCrashBreadcrumbs.enterConversation(it, turns.size) }
        onDispose { OrbCrashBreadcrumbs.leaveConversation() }
    }
    LaunchedEffect(turns.size) { OrbCrashBreadcrumbs.updateTurnCount(turns.size) }

    val changedFiles = remember(baseTurns) { OrbTurnRecap.changedFiles(baseTurns.turns) }

    // shared_files metadata for chips: refreshed when a message with a file tag lands.
    val fileTagTurns = remember(baseTurns) {
        baseTurns.turns.count { it is OrbTurn.Assistant && !it.isStreaming && (it.text.contains("<file", true) || it.text.contains("<image", true)) }
    }
    val fileContext = LocalContext.current
    LaunchedEffect(missionId, fileTagTurns) {
        if (missionId == null || fileTagTurns == 0) return@LaunchedEffect
        runCatching { OrbFileService.get(core, fileContext).messages(fileScope) }
            .onSuccess { messages -> mState.sharedFiles = messages.flatMap { it.shared } }
    }

    val todos = remember(events, liveRow) {
        OrbTimelineBuilder.extractTodos(events, liveRow)
    }

    val activeQuestion = remember(events, messages, liveRow, mState.dismissedQuestionId) {
        val status = liveRow?.str("status", "state") ?: ""
        OrbQuestionExtractor.extract(events, messages, status)
            ?.takeIf { it.id != mState.dismissedQuestionId }
    }

    val completedPlanTurnKey = remember(allTurns, isLive, activeQuestion, mState.dismissedPlanReviewKeys) {
        if (isLive || activeQuestion != null) return@remember null
        val lastUser = allTurns.filterIsInstance<OrbTurn.User>().lastOrNull() ?: return@remember null
        val trimmed = lastUser.text.trim()
        val isPlanTurn = trimmed.equals("/plan", ignoreCase = true) ||
            trimmed.lowercase().startsWith("/plan ") ||
            trimmed.lowercase().startsWith("/plan\n") ||
            trimmed.startsWith("[MODE: PLAN]")
        if (!isPlanTurn) return@remember null
        val lastUserIdx = allTurns.indexOfLast { it.id == lastUser.id }
        val hasAssistantReply = lastUserIdx >= 0 && allTurns.drop(lastUserIdx + 1).any {
            it is OrbTurn.Assistant && it.text.trim().isNotEmpty()
        }
        if (!hasAssistantReply) return@remember null
        val key = "plan-review-${missionId ?: "new"}-${lastUser.id}"
        if (mState.dismissedPlanReviewKeys.contains(key)) null else key
    }

    var speechTargetScope by remember { mutableStateOf(sendScope) }
    val speechLauncher = rememberLauncherForActivityResult(
        contract = ActivityResultContracts.StartActivityForResult()
    ) { result ->
        if (speechTargetScope != activeEditor.journal.scope) return@rememberLauncherForActivityResult
        if (result.resultCode == Activity.RESULT_OK) {
            val matches = result.data?.getStringArrayListExtra(RecognizerIntent.EXTRA_RESULTS)
            val spoken = matches?.firstOrNull()?.trim().orEmpty()
            if (spoken.isNotEmpty()) {
                inputText = if (inputText.trim().isEmpty()) spoken else "${inputText.trimEnd()} $spoken"
                mState.dictationPhase = OrbAndroidDictationPhase.Idle
            } else {
                mState.dictationPhase = OrbAndroidDictationPhase.Failed
            }
        } else {
            mState.dictationPhase = OrbAndroidDictationPhase.Idle
        }
    }

    // Spark + ElevenLabs Scribe v2 Realtime dictation: stream live words into the capsule
    // and composer as you speak, archive WAV to Spark in the background, and fall back to
    // batch / system recognizer if realtime is unavailable.
    remember(context) { OrbDictationSettings.init(context); OrbBtwSettings.init(context); true }
    val sparkRecorder = remember { OrbSparkRecorder() }
    var dictationElapsed by remember { mutableIntStateOf(0) }
    var dictationBaseDraft by remember(missionId) { mutableStateOf("") }
    var dictationLiveTranscript by remember(missionId) { mutableStateOf("") }

    fun appendTranscript(spoken: String) {
        inputText = if (inputText.trim().isEmpty()) spoken else "${inputText.trimEnd()} $spoken"
    }

    fun launchSystemSpeech() {
        speechTargetScope = activeEditor.journal.scope
        mState.dictationPhase = OrbAndroidDictationPhase.Listening
        val intent = Intent(RecognizerIntent.ACTION_RECOGNIZE_SPEECH).apply {
            putExtra(RecognizerIntent.EXTRA_LANGUAGE_MODEL, RecognizerIntent.LANGUAGE_MODEL_FREE_FORM)
            putExtra(RecognizerIntent.EXTRA_LANGUAGE, OrbDictationSettings.resolve())
            putExtra(RecognizerIntent.EXTRA_PARTIAL_RESULTS, true)
            putExtra(RecognizerIntent.EXTRA_PROMPT, "Microphone")
        }
        runCatching {
            speechLauncher.launch(intent)
        }.onFailure {
            mState.dictationPhase = OrbAndroidDictationPhase.Failed
        }
    }

    val sparkDictation = remember(sparkRecorder, core, missionId, editor) {
        OrbSparkDictationSessionCoordinator(
            recorder = sparkRecorder,
            isSparkAvailable = { core.isConfigured },
            transcribeWav = { wav -> OrbSparkTranscriber.transcribe(core, wav, OrbDictationSettings.resolve()) },
            onPhaseChange = { phase ->
                if (currentEditor()) mState.dictationPhase = phase
            },
            onAppendTranscript = { spoken ->
                if (currentEditor()) appendTranscript(spoken)
            },
            onFallbackSystemSpeech = {
                if (currentEditor()) launchSystemSpeech()
            },
            onError = { message ->
                if (currentEditor()) {
                    errorMessage = message?.takeIf { it.isNotEmpty() }
                }
            },
            openRealtime = { lang, onReady, onPartial, onCommitted, onFailed ->
                val tok = OrbElevenLabsRealtimeClient.fetchRealtimeToken(core) ?: return@OrbSparkDictationSessionCoordinator null
                OrbElevenLabsRealtimeClient.openSocket(
                    token = tok,
                    language = lang,
                    onReady = onReady,
                    onPartial = onPartial,
                    onCommitted = onCommitted,
                    onFailed = onFailed
                )
            },
            archiveRealtime = { wav, lang, transcript ->
                OrbElevenLabsRealtimeClient.archiveToSpark(core, wav, lang, transcript)
            },
            onLiveTranscriptChange = { live ->
                if (currentEditor()) {
                    dictationLiveTranscript = live
                    if (live.isNotEmpty()) {
                        inputText = OrbRealtimeTranscriptAccumulator.composeDraft(dictationBaseDraft, live)
                    }
                }
            },
            onCancelRestoreDraft = {
                if (currentEditor()) {
                    inputText = dictationBaseDraft
                }
            },
        )
    }

    var permissionTargetScope by remember { mutableStateOf(sendScope) }

    fun startSparkRecording() {
        dictationBaseDraft = inputText
        dictationLiveTranscript = ""
        if (sparkDictation.startRecording(scope, OrbDictationSettings.resolve())) {
            dictationElapsed = 0
        }
    }

    val micPermissionLauncher = rememberLauncherForActivityResult(
        contract = ActivityResultContracts.RequestPermission()
    ) { granted ->
        if (permissionTargetScope != activeEditor.journal.scope) return@rememberLauncherForActivityResult
        if (granted) {
            startSparkRecording()
        } else {
            sparkDictation.cancel(resetPhase = false)
            launchSystemSpeech()
        }
    }

    fun launchSpeech() {
        val granted = androidx.core.content.ContextCompat.checkSelfPermission(
            context, android.Manifest.permission.RECORD_AUDIO
        ) == android.content.pm.PackageManager.PERMISSION_GRANTED
        if (granted) {
            startSparkRecording()
        } else {
            permissionTargetScope = sendScope
            micPermissionLauncher.launch(android.Manifest.permission.RECORD_AUDIO)
        }
    }

    fun finishSparkRecording() {
        sparkDictation.finishRecording(scope)
    }

    LaunchedEffect(mState.dictationPhase) {
        while (mState.dictationPhase == OrbAndroidDictationPhase.Recording) {
            delay(250)
            dictationElapsed = sparkRecorder.elapsedSeconds
            if (dictationElapsed >= OrbSparkRecorder.MAX_SECONDS) finishSparkRecording()
        }
    }

    DisposableEffect(sparkDictation, missionId) {
        onDispose {
            sparkDictation.cancel(resetPhase = false)
        }
    }

    // Project context files for `@` mentions. Mirrors iOS OrbAttachments: the context
    // manifest (entries keyed by path) first, then a shallow walk of /files.
    val projectFiles = rememberProjectContextFiles(core, project)

    val activeAtMentionQuery = remember(inputText) {
        val atIdx = inputText.lastIndexOf('@')
        if (atIdx < 0) return@remember null
        if (atIdx > 0 && !inputText[atIdx - 1].isWhitespace()) return@remember null
        val tail = inputText.substring(atIdx + 1)
        if (tail.contains(' ') || tail.contains('\n')) null else tail.lowercase()
    }

    val matchingContextFiles = remember(activeAtMentionQuery, projectFiles) {
        val q = activeAtMentionQuery ?: return@remember emptyList()
        val base = if (projectFiles.isNotEmpty()) projectFiles else listOf("AGENTS.md", "README.md", ".paloma/project.md")
        base.filter { q.isEmpty() || it.lowercase().contains(q) }.take(6)
    }

    val prUrl = remember(liveRow, events) {
        liveRow?.str("pr_url", "pull_request_url")
    }

    val listState = remember(missionId) { androidx.compose.foundation.lazy.LazyListState() }
    val toolDetails = remember(missionId) { androidx.compose.runtime.mutableStateMapOf<String, String>() }
    LaunchedEffect(missionId, listState) {
        val id = missionId ?: return@LaunchedEffect
        snapshotFlow { listState.isScrollInProgress && listState.firstVisibleItemIndex > 0 }.collect { upward ->
            val gap = rawGap ?: return@collect
            if (upward && gap.last < Long.MAX_VALUE) {
                val before = gap.last + 1
                val page = orbTry(OrbLog.Category.Network, "transcript gap") {
                    core.fetchRows("/api/control/missions/${core.encodeComponent(id)}/events?before_seq=$before&limit=150&max_payload=256", "events")
                }.getOrNull() ?: return@collect
                if (rawGap != gap) return@collect
                val filled = page.filter { (it.sequenceLong() ?: -1L) in gap }
                events = mergeMissionEvents(events, filled)
                val oldest = filled.mapNotNull { it.sequenceLong() }.minOrNull()
                rawGap = if (oldest != null && oldest > gap.first && page.size == 150) gap.first until oldest else null
            }
        }
    }
    val streamBlocks = remember(missionId) { OrbStreamBlocks() }
    val staticItems = remember(turns) {
        turns.asReversed().filterNot { it is OrbTurn.Assistant && it.isStreaming }.flatMap { transcriptItems(it) }
    }
    LaunchedEffect(listState, live) {
        snapshotFlow { live.text.length to listState.layoutInfo.totalItemsCount }.collect {
            if (transcriptFollow.shouldFollow(true) && listState.canScrollBackward) listState.scrollToItem(0)
        }
    }
    LaunchedEffect(missionId, inputText.startsWith("/btw"), isLive, historySettled) {
        if (inputText.startsWith("/btw") || (!isLive && historySettled)) {
            missionId?.let { core.activeBtw(it) }?.let { pointer ->
                OrbJSON.str(pointer, "mission_id")?.let { core.prefetchMissionSingle(it, speculative = !inputText.startsWith("/btw")) }
            }
        }
    }

    val headline = remember(liveRow, project) {
        if (liveRow != null) {
            OrbInboxModel.missionHeadline(liveRow)
        } else {
            "New agent"
        }
    }
    val projectName = remember(project) {
        project.str("name", "title", "slug") ?: "Project"
    }

    Box(
        modifier = modifier
            .fillMaxSize()
            .background(OrbStyle.background)
    ) {
    val activeSideSession = sideAgentSession
    if (activeSideSession != null) {
        OrbSideAgentSheet(
            core = core,
            session = activeSideSession,
            onOpen = { child ->
                sideAgentSession = null
                currentMission = child
            },
            onDismiss = { sideAgentSession = null },
            modifier = Modifier.fillMaxSize()
        )
    } else {
    Column(
        modifier = Modifier
            .fillMaxSize()
            .background(OrbStyle.background)
    ) {
        // Top Header Bar
        OrbConversationTopBar(
            core = core,
            project = project,
            projectName = contextUsage?.let { usage ->
                val used = (usage["used_tokens"] as? Number)?.toLong() ?: return@let null
                val limit = (usage["limit_tokens"] as? Number)?.toLong()?.takeIf { it > 0 } ?: return@let null
                "$projectName · ${used * 100 / limit}% context"
            } ?: projectName,
            headline = headline,
            missionId = missionId,
            liveRow = liveRow,
            remoteGoalPhase = remoteGoalPhase,
            prUrl = prUrl,
            missionBoard = mState.missionBoard,
            backends = backends,
            selectedBackend = selectedBackend,
            selectedModel = selectedModel,
            isLive = isLive,
            liveHasText = live.hasText,
            baseTurns = baseTurns.turns,
            turns = turns,
            latestTurns = latestTurns,
            isParticipant = isParticipant,
            isCloudMission = isCloudMission,
            onBack = onBack,
            onOpenFiles = { fileState.showFiles = true },
            onOpenChanges = { fileState.showChanges = true },
            onOpenMissionSettings = { uiFlags.showMissionSettingsDialog = true },
            onOpenShare = { uiFlags.showShareDialog = true },
            onOpenRename = { draft ->
                uiFlags.renameDraft = draft
                uiFlags.showRenameDialog = true
            },
            onOpenDocuments = onOpenDocuments,
            onStartSideAgent = { session -> sideAgentSession = session },
            onOpenCloudHandoff = { fallbackBackend ->
                mState.initialHandoffBackend = fallbackBackend
                uiFlags.showAgentPicker = true
            },
            onRunCommand = { cmd -> runMissionCommand(cmd, "") },
            onSetCommandBanner = { uiFlags.commandBanner = it },
            onStopMission = { stopMission() },
            onRefreshAfterStatus = { id ->
                core.refreshMissionsQuietly()
                loadHistory(id)
            },
            onError = {
                errorRemoteLog = null
                lastErrorWasSend = false
                errorMessage = it
            }
        )

        // Pinned state comes from the reader's own drags and flings, never from content growth.
        LaunchedEffect(listState, missionId) {
            listState.interactionSource.interactions.collect { interaction ->
                if (interaction is DragInteraction.Start) { transcriptFollow.onDragStart(); syncFollow() }
            }
        }
        LaunchedEffect(listState, missionId) {
            snapshotFlow { listState.isScrollInProgress }.collect { moving ->
                if (!moving) { transcriptFollow.onSettled(atEnd = !listState.canScrollBackward); syncFollow() }
            }
        }

        // Conversation Body
        Box(modifier = Modifier.weight(1f).fillMaxWidth().clipToBounds()) {
        LazyColumn(
            state = listState,
            reverseLayout = true,
            modifier = Modifier.fillMaxSize(),
            contentPadding = PaddingValues(horizontal = 18.dp, vertical = 12.dp),
            verticalArrangement = Arrangement.spacedBy(16.dp)
        ) {
            val loadRow = OrbConversationLoadState.row(
                turnsEmpty = turns.isEmpty(), historySettled = historySettled, hasError = errorMessage != null,
                live = isLive, retry = answerIncomplete && missionId != null,
            )
            if (loadRow == OrbConversationLoadState.RETRY && missionId != null) {
                item(key = "answer_incomplete") {
                    OrbRemoteLog(
                        title = "The final answer is still missing. Retry to reload the saved conversation.",
                        log = null,
                        onRetry = { scope.launch { loadHistory(missionId, retryAnswer = true) } }
                    )
                }
            }
            val failedStatusMessage = if (!isLive && currentMission?.str("status", "state") == "failed") {
                livePlanFailure ?: OrbGooglePlan.failure(currentMission?.raw)?.takeIf {
                    OrbGooglePlan.recoveryHarness(it, selectedBackend) != null
                } ?: currentMission?.str("status_message")
            } else null
            val planHarness = OrbGooglePlan.recoveryHarness(failedStatusMessage, selectedBackend)
            val recovery = currentMission?.let {
                if (!isLive) OrbMissionRecovery.interruption(it) ?: OrbMissionRecovery.quota(it) else null
            }
            if (recovery != null && planHarness == null) {
                item(key = "mission_recovery") {
                    Text(recovery, color = OrbStyle.textMuted, fontSize = 14.sp)
                }
            } else if (planHarness != null && missionId != null) {
                item(key = "plan_recovery_${missionId}") {
                    OrbPlanRecovery(
                        core = core,
                        harness = planHarness,
                        canSend = !isSending && !isParticipant,
                        onRetry = { queueFollowUp(missionId, OrbAccountAction.RETRY_PROMPT) },
                        onPicker = {
                            mState.initialHandoffBackend = it
                            uiFlags.showAgentPicker = true
                        }
                    )
                }
            } else if (failedStatusMessage != null) {
                item(key = "mission_failed_status") {
                    OrbRemoteLog(
                        title = failedStatusMessage,
                        log = null,
                        onRetry = {
                            missionId?.let { scope.launch { loadHistory(it) } }
                        }
                    )
                }
            }
            val verifyAction = accountAction
            val verifyAccount = verifiableAccount
            if (!isLive && verifyAction != null && verifyAccount != null) {
                item(key = "account_verification") {
                    OrbAccountVerifyCard(
                        accountLabel = OrbAccountAction.accountDisplayLabel(verifyAccount, isAdmin),
                        onVerify = {
                            scope.launch {
                                val usage = runCatching {
                                    core.fetchDict("/api/ai/providers/${core.encodeComponent(verifyAction.providerId)}/usage")
                                }.getOrNull()
                                val url = OrbAccountAction.verificationUrl(verifyAction, listOf(verifyAccount), usage, isAdmin)
                                    ?: return@launch
                                runCatching { context.startActivity(Intent(Intent.ACTION_VIEW, Uri.parse(url))) }
                                    .onFailure { errorMessage = "Couldn’t open the browser." }
                            }
                        },
                        onRetry = missionId?.let { id -> { queueFollowUp(id, OrbAccountAction.RETRY_PROMPT) } }
                    )
                }
            }

            if (!isLive && changedFiles.isNotEmpty()) {
                item(key = "turn_changes") {
                    OrbTurnChangesCard(
                        files = changedFiles,
                        prUrl = prUrl,
                        onPreviewFile = { fileState.previewFilePath = it },
                        onOpenPr = { url ->
                            runCatching { context.startActivity(Intent(Intent.ACTION_VIEW, Uri.parse(url))) }
                        }
                    )
                }
            }

            if (activeQuestion != null) {
                item(key = "question_${activeQuestion.id}") {
                    OrbQuestionCard(
                        question = activeQuestion,
                        isSending = isSending,
                        onSelect = { answer ->
                            val callId = activeQuestion.toolCallId
                            if (callId != null) {
                                // Native plan/permission request: reply through tool_result like iOS/Orb.
                                val action = when (answer) {
                                    "Approve", "Allow once" -> "accept"
                                    "Allow for session", "Approve for session" -> "accept_session"
                                    else -> "revise"
                                }
                                val result = mutableMapOf<String, Any?>("action" to action)
                                if (action == "revise" && answer != "Decline") result["feedback"] = answer
                                scope.launch {
                                    try {
                                        val res = OrbJSON.dict(
                                            core.request(
                                                "/api/control/tool_result",
                                                method = "POST",
                                                body = mapOf(
                                                    "tool_call_id" to callId,
                                                    "name" to (activeQuestion.toolName ?: "ui_native_request"),
                                                    "result" to result
                                                )
                                            )
                                        )
                                        if (OrbJSON.bool(res, "delivered") != true) {
                                            throw OrbError("This request has expired. Refresh the conversation.")
                                        }
                                        mState.dismissedQuestionId = activeQuestion.id
                                        missionId?.let { loadHistory(it) }
                                    } catch (e: Throwable) {
                                        errorMessage = e.message
                                    }
                                }
                            } else {
                                sendTurn(answer)
                            }
                        },
                        onDismiss = { mState.dismissedQuestionId = activeQuestion.id }
                    )
                }
            } else if (completedPlanTurnKey != null) {
                item(key = completedPlanTurnKey) {
                    Column(
                        modifier = Modifier
                            .fillMaxWidth()
                            .clip(RoundedCornerShape(OrbStyle.panelRadius))
                            .background(OrbStyle.surface)
                            .border(1.dp, OrbStyle.borderStrong, RoundedCornerShape(OrbStyle.panelRadius))
                            .padding(14.dp),
                        verticalArrangement = Arrangement.spacedBy(10.dp)
                    ) {
                        Row(
                            verticalAlignment = Alignment.CenterVertically,
                            horizontalArrangement = Arrangement.spacedBy(6.dp)
                        ) {
                            Icon(
                                imageVector = Icons.Default.ListAlt,
                                contentDescription = null,
                                tint = OrbStyle.inboxBlue,
                                modifier = Modifier.size(14.dp)
                            )
                            Text(
                                text = "Review the plan",
                                color = OrbStyle.textMuted,
                                fontSize = 11.sp,
                                fontWeight = FontWeight.SemiBold,
                                modifier = Modifier.weight(1f)
                            )
                            Box(
                                modifier = Modifier
                                    .size(22.dp)
                                    .orbPressClickable {
                                        mState.dismissedPlanReviewKeys = mState.dismissedPlanReviewKeys + completedPlanTurnKey
                                        mState.isEditingPlanFeedback = false
                                    },
                                contentAlignment = Alignment.Center
                            ) {
                                Icon(
                                    imageVector = Icons.Default.Close,
                                    contentDescription = "Dismiss",
                                    tint = OrbStyle.textMuted,
                                    modifier = Modifier.size(13.dp)
                                )
                            }
                        }

                        Text(
                            text = "Ready to implement this plan, or would you like to request adjustments first?",
                            color = Color.White,
                            fontSize = 14.sp,
                            fontWeight = FontWeight.Medium
                        )

                        Row(horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                            Row(
                                modifier = Modifier
                                    .clip(CircleShape)
                                    .background(Color.White)
                                    .orbPressClickable(enabled = !isSending) {
                                        mState.dismissedPlanReviewKeys = mState.dismissedPlanReviewKeys + completedPlanTurnKey
                                        mState.isEditingPlanFeedback = false
                                        editor.update(editor.draft.copy(mode = OrbComposeMode.Message.name))
                                        sendTurn("Proceed with implementing the plan.")
                                    }
                                    .padding(horizontal = 14.dp, vertical = 8.dp),
                                verticalAlignment = Alignment.CenterVertically,
                                horizontalArrangement = Arrangement.spacedBy(5.dp)
                            ) {
                                Icon(
                                    imageVector = Icons.Default.Check,
                                    contentDescription = null,
                                    tint = Color.Black,
                                    modifier = Modifier.size(13.dp)
                                )
                                Text(
                                    text = "Implement plan",
                                    color = Color.Black,
                                    fontSize = 13.sp,
                                    fontWeight = FontWeight.SemiBold
                                )
                            }

                            Box(
                                modifier = Modifier
                                    .clip(CircleShape)
                                    .background(OrbStyle.card)
                                    .border(1.dp, OrbStyle.border, CircleShape)
                                    .orbPressClickable(enabled = !isSending) {
                                        mState.isEditingPlanFeedback = !mState.isEditingPlanFeedback
                                    }
                                    .padding(horizontal = 14.dp, vertical = 8.dp)
                            ) {
                                Text(
                                    text = "Request changes",
                                    color = Color.White,
                                    fontSize = 13.sp,
                                    fontWeight = FontWeight.Medium
                                )
                            }
                        }

                        if (mState.isEditingPlanFeedback) {
                            Row(
                                modifier = Modifier.fillMaxWidth(),
                                verticalAlignment = Alignment.CenterVertically,
                                horizontalArrangement = Arrangement.spacedBy(8.dp)
                            ) {
                                Box(
                                    modifier = Modifier
                                        .weight(1f)
                                        .clip(RoundedCornerShape(10.dp))
                                        .background(OrbStyle.card)
                                        .border(1.dp, OrbStyle.borderStrong, RoundedCornerShape(10.dp))
                                        .padding(horizontal = 11.dp, vertical = 8.dp)
                                ) {
                                    if (mState.planFeedbackDraft.isEmpty()) {
                                        Text(
                                            text = "Describe changes to the plan…",
                                            color = OrbStyle.textMuted,
                                            fontSize = 13.sp
                                        )
                                    }
                                    BasicTextField(
                                        value = mState.planFeedbackDraft,
                                        onValueChange = { mState.planFeedbackDraft = it },
                                        textStyle = TextStyle(color = Color.White, fontSize = 13.sp),
                                        cursorBrush = SolidColor(Color.White),
                                        singleLine = true,
                                        modifier = Modifier.fillMaxWidth()
                                    )
                                }
                                val canSendFeedback = mState.planFeedbackDraft.trim().isNotEmpty() && !isSending
                                Box(
                                    modifier = Modifier
                                        .clip(CircleShape)
                                        .background(if (canSendFeedback) Color.White else OrbStyle.card)
                                        .orbPressClickable(enabled = canSendFeedback) {
                                            val feedback = mState.planFeedbackDraft.trim()
                                            mState.planFeedbackDraft = ""
                                            mState.isEditingPlanFeedback = false
                                            mState.dismissedPlanReviewKeys = mState.dismissedPlanReviewKeys + completedPlanTurnKey
                                            sendTurn("/plan $feedback")
                                        }
                                        .padding(horizontal = 12.dp, vertical = 8.dp)
                                ) {
                                    Text(
                                        text = "Send",
                                        color = if (canSendFeedback) Color.Black else OrbStyle.textMuted,
                                        fontSize = 12.sp,
                                        fontWeight = FontWeight.SemiBold
                                    )
                                }
                            }
                        }
                    }
                }
            }
            val streaming = (turns.lastOrNull() as? OrbTurn.Assistant)?.takeIf { it.isStreaming }
            val liveItems = if (streaming == null) emptyList() else {
                val text = OrbSendFlow.dedupeLiveText(live.text, baseTurns.storedAnswers)
                if (text.isBlank()) emptyList() else transcriptItems(streaming.copy(text = text), streamBlocks)
            }
            items(liveItems + staticItems, key = { it.key }, contentType = { it.contentType }) { entry ->
                val turn = entry.turn
                when (turn) {
                    is OrbTurn.User -> {
                        OrbUserBubble(
                            turn = turn,
                            workspaceId = selectedWorkspaceId.takeIf { it.isNotEmpty() },
                            core = core,
                            onPreviewFile = { fileState.previewFilePath = it }
                        )
                    }
                    is OrbTurn.Assistant -> {
                        androidx.compose.runtime.CompositionLocalProvider(
                            LocalOrbFiles provides OrbFileContext(fileScope, mState.sharedFiles, core) { fileState.fileRef = it }
                        ) {
                            if (entry.block != null) {
                                OrbNativeMarkdown("", OrbRichTextTone.Primary, Modifier.fillMaxWidth(), turn.isStreaming, entry.block)
                            } else {
                                OrbAssistantTurnView(
                                    turn = turn,
                                    footerOnly = entry.footer,
                                    core = core,
                                    missionId = missionId,
                                    workspaceId = selectedWorkspaceId.takeIf { it.isNotEmpty() },
                                    onSendAnswer = { ans -> sendTurn(ans) }
                                )
                            }
                        }
                    }
                    is OrbTurn.WorkFold -> {
                        val workingLabel = when {
                            handoffActive -> "Sending…"
                            slotWait != null -> slotWait.label
                            turn.isLive && activityLoad == OrbActivityLoad.Loading -> "Loading activity…"
                            turn.isLive && activityLoad == OrbActivityLoad.Retry -> "Activity hasn’t loaded"
                            turn.isLive -> missionId?.let { OrbPresentation.activity(it) }?.takeIf { it.isNotEmpty() }
                            else -> null
                        }
                        androidx.compose.runtime.CompositionLocalProvider(
                            LocalOrbWorkingLabel provides workingLabel
                        ) {
                            OrbWorkFoldView(
                                fold = turn,
                                loadDetails = { callId ->
                                    val id = missionId
                                    if (id == null) null else toolDetails[callId] ?: orbTry(OrbLog.Category.Network, "tool details") {
                                        val path = "/api/control/missions/${core.encodeComponent(id)}/tool-calls/${core.encodeComponent(callId)}"
                                        val full = core.fetchRows(path, null)
                                        full.joinToString("\n") { it.str("content") ?: OrbJSON.stringify(it.raw) }
                                            .takeIf { it.isNotBlank() }?.also { toolDetails[callId] = it }
                                    }.getOrNull()
                                },
                                onPreviewFile = { fileState.previewFilePath = it },
                                onRetry = if (turn.isLive && activityLoad == OrbActivityLoad.Retry) ({ retryActivity() }) else null,
                                onForceSlot = if (turn.isLive && canForceSlot) ({ forceSlotNow() }) else null,
                                forceSlotPending = mState.isForcingSlot
                            )
                        }
                    }
                    is OrbTurn.Wake -> {
                        OrbBackgroundWakeRow(turn = turn)
                    }
                }
            }

            errorMessage?.let { err ->
                item(key = "conv_error") {
                    OrbRemoteLog(
                        title = err,
                        log = errorRemoteLog,
                        onRetry = if (lastErrorWasSend && !isSending && (inputText.trim().isNotEmpty() || pendingAttachments.isNotEmpty())) {
                            {
                                errorMessage = null
                                errorRemoteLog = null
                                lastErrorWasSend = false
                                sendTurn()
                            }
                        } else if (missionId != null) {
                            {
                                errorMessage = null
                                errorRemoteLog = null
                                lastErrorWasSend = false
                                scope.launch { loadHistory(missionId) }
                            }
                        } else null,
                        onDismiss = {
                            errorMessage = null
                            errorRemoteLog = null
                            lastErrorWasSend = false
                        }
                    )
                }
            }

            if (todos.isNotEmpty()) {
                item(key = "todos_card") {
                    OrbMissionTasksCard(todos = todos)
                }
            }

            if (loadRow == OrbConversationLoadState.LOADING) {
                item(key = "loading_conv") {
                    OrbConversationSkeleton()
                }
            } else if (loadRow == OrbConversationLoadState.EMPTY) {
                item(key = "empty_conv") {
                    Column(
                        modifier = Modifier
                            .fillMaxWidth()
                            .padding(vertical = 72.dp),
                        horizontalAlignment = Alignment.CenterHorizontally,
                        verticalArrangement = Arrangement.spacedBy(10.dp)
                    ) {
                        Text(
                            text = "Start a conversation in $projectName",
                            color = Color.White,
                            fontSize = 16.sp,
                            fontWeight = FontWeight.SemiBold
                        )
                        Text(
                            text = "Type / for Plan or Goal mode, or tap the harness pill below to switch backend, machine, or model.",
                            color = OrbStyle.textSecondary,
                            fontSize = 13.sp,
                            textAlign = androidx.compose.ui.text.style.TextAlign.Center,
                            modifier = Modifier.padding(horizontal = 24.dp)
                        )
                    }
                }
            }

            if (allTurns.size > mState.visibleTurnLimit) {
                item(key = "load_earlier_turns") {
                    Box(
                        modifier = Modifier
                            .fillMaxWidth()
                            .clip(CircleShape)
                            .background(Color.White.copy(alpha = 0.03f))
                            .border(1.dp, OrbStyle.border, CircleShape)
                            .orbPressClickable { mState.visibleTurnLimit += 24 }
                            .padding(vertical = 8.dp),
                        contentAlignment = Alignment.Center
                    ) {
                        Text(
                            text = "Load earlier messages",
                            color = OrbStyle.textSecondary,
                            fontSize = 13.sp,
                            fontWeight = FontWeight.Medium
                        )
                    }
                }
            }
        }
        if (!mState.followPinned &&  listState.canScrollBackward) {
            Box(
                modifier = Modifier
                    .align(Alignment.BottomCenter)
                    .padding(bottom = 10.dp)
                    .size(40.dp)
                    .clip(CircleShape)
                    .background(OrbStyle.surface)
                    .border(1.dp, OrbStyle.border, CircleShape)
                    .orbPressClickable {
                        transcriptFollow.pin(); syncFollow()
                        scope.launch { listState.scrollToItem(0) }
                    },
                contentAlignment = Alignment.Center
            ) {
                Icon(imageVector = Icons.Default.KeyboardArrowDown, contentDescription = "Jump to latest", tint = Color.White, modifier = Modifier.size(20.dp))
            }
        }
        }

        val pendingSend = editor.pending
        OrbConversationComposerArea(
            nativeLaunchWarning = nativeLaunchWarning,
            restartNotice = if (coreRestarting) OrbSendRetry.RESTARTING_NOTICE else null,
            matchingContextFiles = if (pendingSend) emptyList() else matchingContextFiles,
            pendingSend = pendingSend,
            inputText = if (pendingSend) "" else inputText,
            onInputTextChange = { if (!editor.pending) inputText = it },
            isCloudComposer = isCloudComposer,
            showModePicker = showModePicker,
            onShowModePickerChange = { showModePicker = it },
            composeMode = composeMode,
            onComposeModeChange = { if (editor.draft.edit == null) editor.update(editor.draft.copy(mode = it.name)) },
            offersGoal = offersGoal,
            missionId = missionId,
            isParticipant = isParticipant,
            skillItems = skillItems,
            selectedSkillNames = if (pendingSend) emptyList() else selectedSkillNames,
            skillCatalogError = skillCatalogError,
            onRunMissionCommand = { cmd -> runMissionCommand(cmd, "") },
            commandBanner = uiFlags.commandBanner,
            followUps = mState.followUps,
            editingQueuedId = editor.draft.edit,
            onEditQueued = { rowId, text ->
                if (editor.draft.edit == null) editor.editQueue(rowId, text)
                else errorMessage = "Save or cancel the current edit first."
            },
            onCancelQueueEdit = editor::detachQueue,
            reducedMotion = reducedMotion,
            onSendQueuedNow = { id -> sendQueuedNow(id) },
            onRemoveQueued = { id -> removeQueued(id) },
            dictationPhase = mState.dictationPhase,
            dictationElapsed = dictationElapsed,
            dictationLiveTranscript = dictationLiveTranscript,
            onCancelDictation = { sparkDictation.cancel() },
            onFinishDictation = {
                if (mState.dictationPhase == OrbAndroidDictationPhase.Recording) finishSparkRecording()
                else if (mState.dictationPhase != OrbAndroidDictationPhase.Transcribing) sparkDictation.cancel()
            },
            onSendDictationNow = {
                if (mState.dictationPhase == OrbAndroidDictationPhase.Recording) {
                    finishSparkRecording()
                    if (inputText.trim().isNotEmpty()) sendTurn()
                }
            },
            onLaunchSpeech = { launchSpeech() },
            pendingAttachments = if (pendingSend) emptyList() else pendingAttachments,
            onRemoveAttachment = { id -> editor.update(editor.draft.copy(files = editor.draft.files.filterNot { it.id == id })) },
            onLaunchPhotoPicker = { photoPickerLauncher.launch("image/*") },
            onLaunchFilePicker = { filePickerLauncher.launch("*/*") },
            selectedWorkspaceId = selectedWorkspaceId,
            workspaces = workspaces,
            selectedNodeId = selectedNodeId,
            nodes = nodes,
            missionDeviceLabel = currentMission?.takeIf { it.clientPlacementDevice()?.id != null }
                ?.clientMachineLabel(thisDeviceId = null, hasLocalBinding = false),
            backends = backends,
            selectedBackend = selectedBackend,
            selectedModel = selectedModel,
            onOpenAgentPicker = {
                mState.initialHandoffBackend = null
                uiFlags.showAgentPicker = true
            },
            isLive = isLive,
            remoteGoalPhase = remoteGoalPhase,
            isStopping = uiFlags.isStopping,
            onStopMission = { stopMission() },
            onSendTurn = { sendTurn() }
        )
    }
    }
    }

    OrbConversationAgentSheetHost(
        showAgentPicker = uiFlags.showAgentPicker,
        initialHandoffBackend = mState.initialHandoffBackend,
        core = core,
        scope = scope,
        missionId = missionId,
        currentMission = currentMission,
        onMissionChanged = { currentMission = it },
        backends = backends,
        backendModels = backendModels,
        workspaces = workspaces,
        nodes = nodes,
        managedCatalog = managedCatalog,
        providers = providers,
        repositories = repositories,
        cloudState = cloudState,
        selectedBackend = selectedBackend,
        onSelectBackend = { selectedBackend = it },
        selectedModel = selectedModel,
        onSelectModel = { selectedModel = it },
        selectedPermissionMode = selectedPermissionMode,
        onSelectPermissionMode = { selectedPermissionMode = it },
        selectedWorktreeMode = selectedWorktreeMode,
        onSelectWorktreeMode = { selectedWorktreeMode = it },
        selectedCyber = selectedCyber,
        onSelectCyberMode = { selectedCyber = it },
        cyberSelection = cyberSelection,
        onCyberSelectionChanged = { cyberSelection = it },
        cyberLoading = cyberLoading,
        selectedWorkspaceId = selectedWorkspaceId,
        onSelectWorkspaceId = {
            selectedWorkspaceId = it
            if (it.isNotEmpty()) {
                selectedNodeId = ""
                nodePinnedByUser = false
                allow24hCommitment = false
            }
        },
        selectedNodeId = selectedNodeId,
        onSelectNodeId = { nodeId, allow24h ->
            selectedNodeId = nodeId
            nodePinnedByUser = true
            allow24hCommitment = allow24h
            selectedWorkspaceId = ""
        },
        selectedAccount = selectedAccount,
        onSelectAccount = { selectedAccount = it },
        selectedRepo = selectedRepo,
        onSelectRepo = { selectedRepo = it },
        selectedGitRef = selectedGitRef,
        onSelectGitRef = { selectedGitRef = it },
        selectedConfigProfile = selectedConfigProfile,
        onSelectConfigProfile = { selectedConfigProfile = it },
        isAdmin = isAdmin,
        isCloudMission = isCloudMission,
        isCloudComposer = isCloudComposer,
        hasHistoryTurns = latestTurns.isNotEmpty() || messages.isNotEmpty(),
        inputText = inputText,
        composeMode = composeMode,
        isSending = isSending,
        onIsSendingChanged = { if (it) editor.tryBeginCommand() else { editor.finishSend(); true } },
        errorMessage = errorMessage,
        onErrorMessageChanged = {
            errorRemoteLog = null
            lastErrorWasSend = false
            errorMessage = it
        },
        onUserExplicitlyPickedAgent = { userExplicitlyPickedAgent = true },
        onPersistMissionModel = { persistMissionModelIfNeeded(it) },
        onDismiss = {
            uiFlags.showAgentPicker = false
            mState.initialHandoffBackend = null
        }
    )

    OrbConversationAuxiliaryOverlays(
        core = core,
        scope = scope,
        missionId = missionId,
        title = OrbJSON.cleanTitle((liveRow ?: currentMission)?.str("title", "name") ?: ""),
        isParticipant = isParticipant,
        fileScope = fileScope,
        selectedWorkspaceId = selectedWorkspaceId,
        sideAgentSession = sideAgentSession,
        onOpenSideAgent = { child ->
            sideAgentSession = null
            currentMission = child
        },
        onDismissSideAgent = { sideAgentSession = null },
        commandBanner = uiFlags.commandBanner,
        onClearCommandBanner = { uiFlags.commandBanner = null },
        fileRef = fileState.fileRef,
        onDismissFileRef = { fileState.fileRef = null },
        showFiles = fileState.showFiles,
        onDismissFiles = { fileState.showFiles = false },
        showChanges = fileState.showChanges,
        onRestoredChanges = { if (missionId != null) scope.launch { loadHistory(missionId) } },
        onDismissChanges = { fileState.showChanges = false },
        showShareDialog = uiFlags.showShareDialog,
        onDismissShareDialog = { uiFlags.showShareDialog = false },
        showMissionSettingsDialog = uiFlags.showMissionSettingsDialog,
        onDismissMissionSettingsDialog = { uiFlags.showMissionSettingsDialog = false },
        showRenameDialog = uiFlags.showRenameDialog,
        renameDraft = uiFlags.renameDraft,
        onRenameDraftChange = { uiFlags.renameDraft = it },
        onDismissRenameDialog = { uiFlags.showRenameDialog = false },
        onRenamedTitle = { next ->
            currentMission?.let { cur ->
                currentMission = OrbRow(cur.id, cur.raw.toMutableMap().apply { put("title", next) })
            }
        },
        onErrorMessageChanged = {
            errorRemoteLog = null
            lastErrorWasSend = false
            errorMessage = it
        },
        previewFilePath = fileState.previewFilePath,
        onDismissPreviewFile = { fileState.previewFilePath = null }
    )
}

@Composable
private fun OrbContextFilesPopup(
    files: List<String>,
    onPick: (String) -> Unit
) {
    Column(
        modifier = Modifier
            .fillMaxWidth()
            .clip(RoundedCornerShape(OrbStyle.panelRadius))
            .background(OrbStyle.surface)
            .border(1.dp, OrbStyle.borderStrong, RoundedCornerShape(OrbStyle.panelRadius))
            .padding(10.dp),
        verticalArrangement = Arrangement.spacedBy(4.dp)
    ) {
        Text(
            text = "CONTEXT FILES",
            color = OrbStyle.textMuted,
            fontSize = 10.sp,
            fontWeight = FontWeight.Bold,
            letterSpacing = 0.7.sp,
            modifier = Modifier.padding(horizontal = 8.dp, vertical = 2.dp)
        )
        files.forEach { filePath ->
            Row(
                modifier = Modifier
                    .fillMaxWidth()
                    .clip(RoundedCornerShape(10.dp))
                    .orbPressClickable { onPick(filePath) }
                    .padding(horizontal = 10.dp, vertical = 7.dp),
                verticalAlignment = Alignment.CenterVertically,
                horizontalArrangement = Arrangement.spacedBy(8.dp)
            ) {
                Icon(
                    imageVector = Icons.Default.Description,
                    contentDescription = null,
                    tint = OrbStyle.icon,
                    modifier = Modifier.size(14.dp)
                )
                Text(
                    text = filePath,
                    color = Color.White,
                    fontSize = 13.sp,
                    fontFamily = FontFamily.Monospace,
                    maxLines = 1,
                    overflow = TextOverflow.Ellipsis,
                    modifier = Modifier.weight(1f)
                )
            }
        }
    }
}

@Composable
private fun OrbSlashMenuPopup(
    slashModes: List<OrbComposeMode>,
    composeMode: OrbComposeMode,
    slashCommands: List<OrbMissionCommand>,
    slashSkills: List<OrbSkillChoice>,
    skillCatalogError: String?,
    onPickMode: (OrbComposeMode) -> Unit,
    onPickCommand: (OrbMissionCommand) -> Unit,
    onPickSkill: (String) -> Unit
) {
    Column(
        modifier = Modifier
            .fillMaxWidth()
            .clip(RoundedCornerShape(OrbStyle.panelRadius))
            .background(OrbStyle.surface)
            .border(1.dp, OrbStyle.borderStrong, RoundedCornerShape(OrbStyle.panelRadius))
            .padding(10.dp),
        verticalArrangement = Arrangement.spacedBy(4.dp)
    ) {
        if (slashModes.isNotEmpty()) {
            Text(
                text = "MODES",
                color = OrbStyle.textMuted,
                fontSize = 10.sp,
                fontWeight = FontWeight.Bold,
                letterSpacing = 0.7.sp,
                modifier = Modifier.padding(horizontal = 8.dp, vertical = 2.dp)
            )
            slashModes.forEach { mode ->
                val active = composeMode == mode
                Row(
                    modifier = Modifier
                        .fillMaxWidth()
                        .clip(RoundedCornerShape(10.dp))
                        .background(if (active) OrbStyle.card else Color.Transparent)
                        .orbPressClickable { onPickMode(mode) }
                        .padding(horizontal = 10.dp, vertical = 8.dp),
                    verticalAlignment = Alignment.CenterVertically,
                    horizontalArrangement = Arrangement.spacedBy(10.dp)
                ) {
                    Icon(
                        imageVector = when (mode) {
                            OrbComposeMode.Message -> Icons.Default.Code
                            OrbComposeMode.Plan -> Icons.Default.ListAlt
                            OrbComposeMode.Goal -> Icons.Default.Flag
                        },
                        contentDescription = null,
                        tint = if (active) Color.White else OrbStyle.icon,
                        modifier = Modifier.size(15.dp)
                    )
                    Column(modifier = Modifier.weight(1f)) {
                        Text(
                            text = mode.label,
                            color = Color.White,
                            fontSize = 13.sp,
                            fontWeight = FontWeight.SemiBold
                        )
                        Text(
                            text = mode.subtitle,
                            color = OrbStyle.textMuted,
                            fontSize = 11.sp
                        )
                    }
                    Text(
                        text = mode.slashTrigger,
                        color = OrbStyle.textMuted,
                        fontSize = 11.sp,
                        fontFamily = FontFamily.Monospace,
                        maxLines = 1,
                        softWrap = false
                    )
                }
            }
        }
        if (slashCommands.isNotEmpty()) {
            Text(
                text = "COMMANDS",
                color = OrbStyle.textMuted,
                fontSize = 10.sp,
                fontWeight = FontWeight.Bold,
                letterSpacing = 0.7.sp,
                modifier = Modifier.padding(horizontal = 8.dp, vertical = 2.dp)
            )
            slashCommands.forEach { command ->
                Row(
                    modifier = Modifier
                        .fillMaxWidth()
                        .clip(RoundedCornerShape(10.dp))
                        .orbPressClickable { onPickCommand(command) }
                        .padding(horizontal = 10.dp, vertical = 8.dp),
                    verticalAlignment = Alignment.CenterVertically,
                    horizontalArrangement = Arrangement.spacedBy(10.dp)
                ) {
                    Icon(
                        imageVector = when (command) {
                            OrbMissionCommand.Btw -> Icons.Default.Psychology
                            OrbMissionCommand.Fork -> Icons.Default.CallSplit
                            OrbMissionCommand.Clone -> Icons.Default.ContentCopy
                            OrbMissionCommand.Pause -> Icons.Default.Pause
                        },
                        contentDescription = null,
                        tint = OrbStyle.icon,
                        modifier = Modifier.size(15.dp)
                    )
                    Column(modifier = Modifier.weight(1f)) {
                        Text(command.label, color = Color.White, fontSize = 13.sp, fontWeight = FontWeight.SemiBold)
                        Text(command.subtitle, color = OrbStyle.textMuted, fontSize = 11.sp)
                    }
                    Text(
                        text = command.trigger,
                        color = OrbStyle.textMuted,
                        fontSize = 11.sp,
                        fontFamily = FontFamily.Monospace,
                        maxLines = 1,
                        softWrap = false
                    )
                }
            }
        }
        if (slashSkills.isNotEmpty() || skillCatalogError != null) {
            Text(
                text = "SKILLS",
                color = OrbStyle.textMuted,
                fontSize = 10.sp,
                fontWeight = FontWeight.Bold,
                letterSpacing = 0.7.sp,
                modifier = Modifier.padding(horizontal = 8.dp, vertical = 2.dp)
            )
            skillCatalogError?.let { err ->
                Text(err, color = OrbStyle.warning, fontSize = 12.sp, modifier = Modifier.padding(horizontal = 8.dp, vertical = 4.dp))
            }
            Column(modifier = Modifier.heightIn(max = 190.dp).verticalScroll(rememberScrollState())) {
                slashSkills.forEach { skill ->
                    Row(
                        modifier = Modifier
                            .fillMaxWidth()
                            .clip(RoundedCornerShape(10.dp))
                            .orbPressClickable { onPickSkill(skill.name) }
                            .padding(horizontal = 10.dp, vertical = 7.dp),
                        verticalAlignment = Alignment.CenterVertically,
                        horizontalArrangement = Arrangement.spacedBy(10.dp)
                    ) {
                        Icon(Icons.Default.Terminal, contentDescription = null, tint = OrbStyle.icon, modifier = Modifier.size(14.dp))
                        Column(modifier = Modifier.weight(1f)) {
                            Text(skill.name, color = Color.White, fontSize = 13.sp, fontFamily = FontFamily.Monospace, fontWeight = FontWeight.Medium, maxLines = 1, overflow = TextOverflow.Ellipsis)
                            skill.description?.takeIf { it.isNotEmpty() }?.let {
                                Text(it, color = OrbStyle.textMuted, fontSize = 11.sp, maxLines = 1, overflow = TextOverflow.Ellipsis)
                            }
                        }
                    }
                }
            }
        }
    }
}

@Composable
private fun OrbRenameConversationDialog(
    draft: String,
    onDraftChange: (String) -> Unit,
    onDismiss: () -> Unit,
    onSave: (String) -> Unit
) {
    AlertDialog(
        onDismissRequest = onDismiss,
        containerColor = OrbStyle.elevated,
        titleContentColor = Color.White,
        title = { Text("Rename conversation", fontWeight = FontWeight.SemiBold) },
        text = {
            Box(
                modifier = Modifier
                    .fillMaxWidth()
                    .clip(RoundedCornerShape(10.dp))
                    .background(OrbStyle.surface)
                    .border(1.dp, OrbStyle.border, RoundedCornerShape(10.dp))
                    .padding(horizontal = 12.dp, vertical = 10.dp)
            ) {
                if (draft.isEmpty()) {
                    Text("Title", color = OrbStyle.textMuted, fontSize = 14.sp)
                }
                BasicTextField(
                    value = draft,
                    onValueChange = onDraftChange,
                    textStyle = TextStyle(color = Color.White, fontSize = 14.sp),
                    cursorBrush = SolidColor(Color.White),
                    singleLine = true,
                    keyboardOptions = KeyboardOptions(capitalization = KeyboardCapitalization.None, autoCorrectEnabled = false),
                    modifier = Modifier.fillMaxWidth()
                )
            }
        },
        confirmButton = {
            TextButton(onClick = { onSave(draft.trim()) }) {
                Text("Save", color = Color.White, fontWeight = FontWeight.SemiBold)
            }
        },
        dismissButton = {
            TextButton(onClick = onDismiss) {
                Text("Cancel", color = OrbStyle.textSecondary)
            }
        }
    )
}

/** "smart · openai/gpt-6.3-astra · Working": the chosen route, the model that answered, the state. */
internal fun missionAgentSummary(agent: String, servedModel: String?, status: String): String =
    listOf(agent, servedModel.orEmpty(), status).filter { it.isNotBlank() }.joinToString(" · ")

@Composable
private fun OrbConversationHeaderMenu(
    expanded: Boolean,
    onDismiss: () -> Unit,
    missionId: String?,
    liveRow: OrbRow?,
    project: OrbRow,
    core: OrbCore,
    backends: List<OrbRow>,
    selectedBackend: String,
    selectedModel: String,
    isLive: Boolean,
    liveHasText: Boolean,
    baseTurns: List<OrbTurn>,
    turns: List<OrbTurn>,
    latestTurns: List<OrbTurn>,
    isParticipant: Boolean,
    isCloudMission: Boolean,
    onOpenFiles: () -> Unit,
    onOpenChanges: () -> Unit,
    onOpenMissionSettings: () -> Unit,
    onOpenShare: () -> Unit,
    onOpenRename: (String) -> Unit,
    onOpenDocuments: ((String) -> Unit)?,
    onStartSideAgent: (OrbSideAgentSession) -> Unit,
    onOpenCloudHandoff: (String?) -> Unit,
    onRunCommand: (OrbMissionCommand) -> Unit,
    onSetCommandBanner: (String) -> Unit,
    onStopMission: () -> Unit,
    onRefreshAfterStatus: suspend (String) -> Unit,
    onLeaveShared: () -> Unit,
    onError: (String?) -> Unit
) {
    val context = LocalContext.current
    val scope = rememberCoroutineScope()
    DropdownMenu(
        expanded = expanded,
        onDismissRequest = onDismiss,
        containerColor = OrbStyle.elevated
    ) {
        if (missionId != null && liveRow != null) {
            val rawStatus = liveRow.str("status", "state") ?: ""
            val liveStreaming = isLive || liveHasText || baseTurns.any { (it is OrbTurn.WorkFold && it.isLive) || (it is OrbTurn.Assistant && it.isStreaming) }
            val statusText = when {
                liveStreaming && (rawStatus.isEmpty() || MissionState.of(rawStatus)?.live != true) -> "Working"
                rawStatus.isNotEmpty() && rawStatus != "unknown" -> MissionState.label(rawStatus)
                else -> ""
            }
            val shortModel = selectedModel.substringAfterLast('/')
            val agentText = shortModel.ifEmpty { OrbAgentCatalog.backendLabel(selectedBackend.ifEmpty { "Agent" }, backends) }
            // A route such as builtin/smart can move between models, so ask each time the menu opens.
            var servedModel by remember(missionId, selectedModel) { mutableStateOf<String?>(null) }
            LaunchedEffect(expanded, missionId, selectedModel) {
                if (!expanded || isCloudMission) return@LaunchedEffect
                try {
                    val detail = core.fetchDict("/api/control/missions/${core.encodeComponent(missionId)}?include_history=false")
                    servedModel = OrbJSON.str(detail, "served_model")
                } catch (e: kotlinx.coroutines.CancellationException) {
                    throw e
                } catch (_: Exception) {
                    // The menu still works without this detail.
                }
            }
            val summary = missionAgentSummary(agentText, servedModel, statusText)
            if (summary.isNotEmpty()) {
                Text(
                    text = summary,
                    color = OrbStyle.textMuted,
                    fontSize = 12.sp,
                    fontWeight = FontWeight.Medium,
                    maxLines = 2,
                    overflow = TextOverflow.Ellipsis,
                    modifier = Modifier.padding(horizontal = 12.dp, vertical = 6.dp)
                )
                HorizontalDivider(color = OrbStyle.border)
            }
            if (isParticipant) {
                if (!isCloudMission) {
                    DropdownMenuItem(
                        text = { Text("Files", color = Color.White) },
                        leadingIcon = { Icon(Icons.Default.Folder, contentDescription = null, tint = Color.White) },
                        modifier = Modifier.testTag("conversation.files"),
                        onClick = {
                            onDismiss()
                            onOpenFiles()
                        }
                    )
                    DropdownMenuItem(
                        text = { Text("Changes", color = Color.White) },
                        leadingIcon = { Icon(Icons.Default.Code, contentDescription = null, tint = Color.White) },
                        modifier = Modifier.testTag("conversation.changes"),
                        onClick = {
                            onDismiss()
                            onOpenChanges()
                        }
                    )
                }
                DropdownMenuItem(
                    text = { Text("Mission settings…", color = Color.White) },
                    leadingIcon = { Icon(Icons.Default.Tune, contentDescription = null, tint = Color.White) },
                    onClick = {
                        onDismiss()
                        onOpenMissionSettings()
                    }
                )
                HorizontalDivider(color = OrbStyle.border)
                if (liveStreaming) {
                    DropdownMenuItem(
                        text = { Text("Stop", color = OrbStyle.error) },
                        leadingIcon = { Icon(Icons.Default.Stop, contentDescription = null, tint = Color.White) },
                        onClick = {
                            onDismiss()
                            onStopMission()
                        }
                    )
                }
                DropdownMenuItem(
                    text = { Text("Leave shared conversation", color = OrbStyle.error) },
                    leadingIcon = { Icon(Icons.Default.Close, contentDescription = null, tint = OrbStyle.error) },
                    onClick = {
                        onDismiss()
                        scope.launch {
                            orbTry(OrbLog.Category.Network, "leaveSharedMission") {
                                OrbMissionSharing.leaveSharedMission(core, missionId)
                                onLeaveShared()
                            }.onFailure { onError(it.message) }
                        }
                    }
                )
            } else {
                if (!isCloudMission) {
                    DropdownMenuItem(
                        text = { Text("Side question", color = Color.White) },
                        leadingIcon = { Icon(Icons.Default.Psychology, contentDescription = null, tint = Color.White) },
                        onClick = {
                            onDismiss()
                            onStartSideAgent(OrbSideAgentSession(parentId = missionId, initialQuestion = "", contextTurns = latestTurns))
                            UsageTelemetry.trackAction(UsageTelemetry.Action.Btw, "header_menu")
                        }
                    )
                    DropdownMenuItem(
                        text = { Text("Files", color = Color.White) },
                        leadingIcon = { Icon(Icons.Default.Folder, contentDescription = null, tint = Color.White) },
                        modifier = Modifier.testTag("conversation.files"),
                        onClick = {
                            onDismiss()
                            onOpenFiles()
                        }
                    )
                    DropdownMenuItem(
                        text = { Text("Changes", color = Color.White) },
                        leadingIcon = { Icon(Icons.Default.Code, contentDescription = null, tint = Color.White) },
                        modifier = Modifier.testTag("conversation.changes"),
                        onClick = {
                            onDismiss()
                            onOpenChanges()
                        }
                    )
                }
                if (onOpenDocuments != null) {
                    DropdownMenuItem(
                        text = { Text("Project context", color = Color.White) },
                        leadingIcon = { Icon(Icons.Default.Description, contentDescription = null, tint = Color.White) },
                        onClick = {
                            onDismiss()
                            onOpenDocuments("")
                        }
                    )
                }
                val externalUrl = OrbJSON.str(liveRow.dict("execution"), "external_url")
                if (!externalUrl.isNullOrEmpty()) {
                    DropdownMenuItem(
                        text = { Text("Open in service", color = Color.White) },
                        leadingIcon = { Icon(Icons.Default.OpenInNew, contentDescription = null, tint = Color.White) },
                        onClick = {
                            onDismiss()
                            runCatching { context.startActivity(Intent(Intent.ACTION_VIEW, Uri.parse(externalUrl))) }
                        }
                    )
                }
                HorizontalDivider(color = OrbStyle.border)
                DropdownMenuItem(
                    text = { Text("Share…", color = Color.White) },
                    leadingIcon = { Icon(Icons.Default.Share, contentDescription = null, tint = Color.White) },
                    onClick = {
                        onDismiss()
                        onOpenShare()
                    }
                )
                DropdownMenuItem(
                    text = { Text("Mission settings…", color = Color.White) },
                    leadingIcon = { Icon(Icons.Default.Tune, contentDescription = null, tint = Color.White) },
                    onClick = {
                        onDismiss()
                        onOpenMissionSettings()
                    }
                )
                DropdownMenuItem(
                    text = { Text("Rename", color = Color.White) },
                    leadingIcon = { Icon(Icons.Default.Edit, contentDescription = null, tint = Color.White) },
                    onClick = {
                        onDismiss()
                        onOpenRename(OrbJSON.cleanTitle(liveRow.str("title", "name") ?: ""))
                    }
                )
                DropdownMenuItem(
                    text = { Text("Move", color = Color.White) },
                    leadingIcon = { Icon(Icons.Default.DriveFileMove, contentDescription = null, tint = Color.White) },
                    onClick = {
                        onDismiss()
                        val projectSlug = OrbMissionTree.effectiveProject(liveRow).ifEmpty {
                            if (OrbMissionTree.hasAuthoritativePlacement(liveRow)) "" else (project.str("slug", "id") ?: project.id)
                        }
                        val cachedProjectRows = OrbReadCache.readMemoryRows("project_missions_$projectSlug")
                        OrbMoveClipboard.pick(liveRow, projectSlug, cachedProjectRows.ifEmpty { core.missions.value })
                        onSetCommandBanner("Ready to move — open destination project or folder")
                    }
                )
                val canCloudHandoff = isCloudMission && OrbKernel.cloudHandoffStep(
                    sourceIsCloud = true,
                    isSideQuestion = false,
                    targetIsNative = true,
                    hasHistoryTurns = turns.isNotEmpty(),
                    targetPlacementValid = true
                ) == OrbKernel.CloudHandoffStepResult.ALLOW_HANDOFF
                if (!isCloudMission || canCloudHandoff) {
                    DropdownMenuItem(
                        text = { Text(if (isCloudMission) "Continue in workspace" else "Fork", color = Color.White) },
                        leadingIcon = { Icon(Icons.Default.CallSplit, contentDescription = null, tint = Color.White) },
                        onClick = {
                            onDismiss()
                            if (isCloudMission) {
                                val fallback = if (selectedBackend in setOf("cursor_cloud", "grok_bot", "hermes") || selectedBackend.startsWith("cloud_")) {
                                    backends.firstOrNull()?.str("id", "slug") ?: "claudecode"
                                } else null
                                onOpenCloudHandoff(fallback)
                            } else {
                                onRunCommand(OrbMissionCommand.Fork)
                            }
                        }
                    )
                }
                if (!isCloudMission) {
                    DropdownMenuItem(
                        text = { Text("Clone", color = Color.White) },
                        leadingIcon = { Icon(Icons.Default.ContentCopy, contentDescription = null, tint = Color.White) },
                        onClick = {
                            onDismiss()
                            onRunCommand(OrbMissionCommand.Clone)
                        }
                    )
                }
                val isArchived = OrbMissionTree.isArchived(liveRow)
                HorizontalDivider(color = OrbStyle.border)
                if (liveStreaming) {
                    DropdownMenuItem(
                        text = { Text("Stop", color = OrbStyle.error) },
                        leadingIcon = { Icon(Icons.Default.Stop, contentDescription = null, tint = OrbStyle.error) },
                        onClick = {
                            onDismiss()
                            onStopMission()
                        }
                    )
                } else {
                    val nextStatus = if (isArchived) "paused" else "acknowledged"
                    DropdownMenuItem(
                        text = { Text(if (isArchived) "Restore" else "Archive", color = Color.White) },
                        leadingIcon = {
                            Icon(
                                imageVector = if (isArchived) Icons.Default.Unarchive else Icons.Default.Archive,
                                contentDescription = null,
                                tint = Color.White
                            )
                        },
                        onClick = {
                            onDismiss()
                            scope.launch {
                                orbTry(OrbLog.Category.Network, "/api/control/missions") {
                                    core.request(
                                        "/api/control/missions/${core.encodeComponent(missionId)}/status",
                                        method = "POST",
                                        body = mapOf("status" to nextStatus)
                                    )
                                    onRefreshAfterStatus(missionId)
                                }.onFailure { onError(it.message) }
                            }
                        }
                    )
                }
            }
        } else if (onOpenDocuments != null) {
            DropdownMenuItem(
                text = { Text("Project context", color = Color.White) },
                leadingIcon = { Icon(Icons.Default.Description, contentDescription = null, tint = Color.White) },
                onClick = {
                    onDismiss()
                    onOpenDocuments("")
                }
            )
        }
    }
}

@Composable
private fun OrbUserBubble(
    turn: OrbTurn.User,
    workspaceId: String?,
    core: OrbCore,
    onPreviewFile: (String) -> Unit
) {
    val currentUser by core.currentUserFlow.collectAsState()
    val senderBadge = turn.senderUsername?.takeIf { it.isNotEmpty() && it != currentUser?.username }
    val presentation = remember(turn.text) { OrbMessagePresentation.parse(turn.text) }
    val parsed = remember(presentation.text) {
        val trimmed = presentation.text.trim()
        val strippedMode = when {
            trimmed.startsWith("[MODE: GOAL]") -> trimmed.removePrefix("[MODE: GOAL]").trim()
            trimmed.startsWith("[MODE: PLAN]") -> trimmed.removePrefix("[MODE: PLAN]").trim()
            trimmed.lowercase().startsWith("/goal ") -> trimmed.drop(6).trim()
            trimmed.lowercase().startsWith("/plan ") -> trimmed.drop(6).trim()
            else -> presentation.text
        }
        OrbUserPromptParser.parse(strippedMode)
    }
    val modeBadge = remember(presentation.text) {
        val trimmed = presentation.text.trim()
        when {
            trimmed.startsWith("[MODE: GOAL]") || trimmed.lowercase().startsWith("/goal ") || trimmed.equals("/goal", ignoreCase = true) -> "Goal"
            trimmed.startsWith("[MODE: PLAN]") || trimmed.lowercase().startsWith("/plan ") || trimmed.equals("/plan", ignoreCase = true) -> "Plan"
            else -> null
        }
    }
    val skillNames = remember(parsed.body) { OrbSkillSlash.skillTokens(parsed.body).map { it.name }.distinct() }
    val visibleBody = remember(parsed.body) { OrbSkillSlash.skillPreview(parsed.body) }

    Row(
        modifier = Modifier.fillMaxWidth(),
        horizontalArrangement = Arrangement.End
    ) {
        Column(
            modifier = Modifier
                .widthIn(max = 310.dp)
                .clip(RoundedCornerShape(18.dp))
                .background(OrbStyle.card)
                .border(1.dp, OrbStyle.border, RoundedCornerShape(18.dp))
                .padding(horizontal = 14.dp, vertical = 10.dp)
                .orbShimmer(active = turn.isPending),
            verticalArrangement = Arrangement.spacedBy(8.dp)
        ) {
            if (senderBadge != null) {
                Text(
                    text = "@$senderBadge",
                    color = OrbStyle.textSecondary,
                    fontSize = 11.sp,
                    fontWeight = FontWeight.SemiBold,
                    maxLines = 1
                )
            }
            if (modeBadge != null || skillNames.isNotEmpty() || presentation.attached) {
                Row(
                    verticalAlignment = Alignment.CenterVertically,
                    horizontalArrangement = Arrangement.spacedBy(8.dp)
                ) {
                    if (modeBadge != null) {
                        Text(
                            text = modeBadge,
                            color = OrbStyle.textSecondary,
                            fontSize = 10.sp,
                            fontWeight = FontWeight.SemiBold,
                            maxLines = 1,
                            softWrap = false,
                            modifier = Modifier
                                .clip(CircleShape)
                                .background(OrbStyle.elevated)
                                .padding(horizontal = 7.dp, vertical = 2.dp)
                        )
                    }
                    skillNames.forEach { name ->
                        Text(
                            text = "/$name",
                            color = OrbStyle.textSecondary,
                            fontSize = 10.sp,
                            fontFamily = FontFamily.Monospace,
                            fontWeight = FontWeight.SemiBold,
                            maxLines = 1,
                            softWrap = false,
                            modifier = Modifier
                                .clip(CircleShape)
                                .background(OrbStyle.elevated)
                                .padding(horizontal = 7.dp, vertical = 2.dp)
                        )
                    }
                    if (presentation.attached) {
                        Row(
                            verticalAlignment = Alignment.CenterVertically,
                            horizontalArrangement = Arrangement.spacedBy(4.dp)
                        ) {
                            Icon(
                                imageVector = Icons.Default.AttachFile,
                                contentDescription = null,
                                tint = OrbStyle.textSecondary,
                                modifier = Modifier.size(11.dp)
                            )
                            Text(
                                text = "Attached context",
                                color = OrbStyle.textSecondary,
                                fontSize = 11.sp,
                                maxLines = 1,
                                softWrap = false
                            )
                        }
                    }
                }
            }
            if (parsed.images.isNotEmpty()) {
                OrbImageStrip(
                    images = parsed.images,
                    workspaceId = workspaceId,
                    core = core
                )
            }
            if (parsed.files.isNotEmpty()) {
                Column(verticalArrangement = Arrangement.spacedBy(4.dp)) {
                    parsed.files.forEach { file ->
                        Row(
                            modifier = Modifier
                                .clip(RoundedCornerShape(8.dp))
                                .background(OrbStyle.surface)
                                .orbPressClickable { onPreviewFile(file.path) }
                                .padding(horizontal = 8.dp, vertical = 5.dp),
                            verticalAlignment = Alignment.CenterVertically,
                            horizontalArrangement = Arrangement.spacedBy(6.dp)
                        ) {
                            Icon(
                                imageVector = Icons.Default.Description,
                                contentDescription = null,
                                tint = OrbStyle.textSecondary,
                                modifier = Modifier.size(12.dp)
                            )
                            Text(
                                text = file.filename,
                                color = Color.White,
                                fontSize = 12.sp,
                                maxLines = 1,
                                overflow = TextOverflow.Ellipsis
                            )
                        }
                    }
                }
            }
            if (visibleBody.isNotEmpty()) {
                Text(
                    text = visibleBody,
                    color = Color.White,
                    fontSize = 15.sp,
                    lineHeight = 21.sp
                )
            }
        }
    }
}

@Composable
internal fun OrbAssistantTurnView(
    turn: OrbTurn.Assistant,
    core: OrbCore,
    missionId: String?,
    workspaceId: String?,
    onSendAnswer: (String) -> Unit,
    modifier: Modifier = Modifier,
    footerOnly: Boolean = false,
) {
    val context = LocalContext.current
    var copied by remember { mutableStateOf(false) }
    val messageImages = remember(turn.text) { OrbMessageImages.parse(turn.text) }
    val imageRefs = remember(messageImages, missionId) { messageImages.refs(core, missionId) }
    val segments = remember(messageImages.text) { OrbQuizParser.split(messageImages.text) }

    LaunchedEffect(copied) {
        if (copied) {
            delay(1400L)
            copied = false
        }
    }

    Column(
        modifier = modifier.fillMaxWidth(),
        verticalArrangement = Arrangement.spacedBy(10.dp)
    ) {
        if (!footerOnly) segments.forEach { seg ->
            when (seg) {
                is OrbSegment.Markdown -> {
                    OrbMarkdownWithFiles(seg.text, streaming = turn.isStreaming)
                }
                is OrbSegment.Quiz -> {
                    OrbQuizCard(
                        payload = seg.payload,
                        onSubmitAnswer = onSendAnswer
                    )
                }
            }
        }

        if (!footerOnly && imageRefs.isNotEmpty()) {
            OrbImageStrip(images = imageRefs, workspaceId = workspaceId, core = core)
        }

        if (!turn.isStreaming && turn.text.isNotEmpty()) {
            Row(
                verticalAlignment = Alignment.CenterVertically,
                horizontalArrangement = Arrangement.spacedBy(12.dp)
            ) {
                Row(
                    modifier = Modifier
                        .clip(CircleShape)
                        .orbPressClickable {
                            OrbStyle.copyToClipboard(context, turn.text)
                            copied = true
                        }
                        .padding(vertical = 2.dp),
                    verticalAlignment = Alignment.CenterVertically,
                    horizontalArrangement = Arrangement.spacedBy(4.dp)
                ) {
                    Icon(
                        imageVector = if (copied) Icons.Default.Check else Icons.Default.ContentCopy,
                        contentDescription = "Copy",
                        tint = if (copied) OrbStyle.success else OrbStyle.textMuted,
                        modifier = Modifier.size(12.dp)
                    )
                    if (copied) {
                        Text(
                            text = "Copied",
                            color = OrbStyle.success,
                            fontSize = 11.sp,
                            maxLines = 1,
                            softWrap = false
                        )
                    }
                }
                val rel = OrbJSON.relative(turn.timestamp)
                if (rel.isNotEmpty()) {
                    Text(
                        text = rel,
                        color = OrbStyle.textMuted,
                        fontSize = 11.sp,
                        maxLines = 1,
                        softWrap = false
                    )
                }
            }
        }
    }
}

@Composable
fun OrbWorkFoldView(
    fold: OrbTurn.WorkFold,
    onPreviewFile: (String) -> Unit,
    onRetry: (() -> Unit)? = null,
    onForceSlot: (() -> Unit)? = null,
    forceSlotPending: Boolean = false,
    loadDetails: (suspend (String) -> String?)? = null
) {
    var expanded by remember { mutableStateOf(false) }
    var nowMs by remember { mutableLongStateOf(System.currentTimeMillis()) }
    var localLlm by remember { mutableStateOf<OrbSideSystem.LocalLlmStatus?>(null) }
    val workingOverride = LocalOrbWorkingLabel.current

    LaunchedEffect(fold.isLive) {
        while (fold.isLive && isActive) {
            nowMs = System.currentTimeMillis()
            val health = OrbSideSystem.pollBonsaiHealth()
            localLlm = health?.takeIf { it.isActive }
            delay(500L)
        }
        if (!fold.isLive) localLlm = null
    }

    val summary = remember(fold.steps, fold.isLive, workingOverride, localLlm) {
        if (fold.isLive) {
            workingOverride ?: localLlm?.formatWorkingLabel() ?: fold.steps.lastOrNull()?.title ?: "Working…"
        } else {
            val reads = fold.steps.count { it.kind == OrbWorkStep.Kind.Read }
            val edits = fold.steps.count { it.kind == OrbWorkStep.Kind.Edit }
            val cmds = fold.steps.count { it.kind == OrbWorkStep.Kind.Command }
            val parts = mutableListOf<String>()
            if (reads > 0) parts.add("$reads ${if (reads == 1) "read" else "reads"}")
            if (edits > 0) parts.add("$edits ${if (edits == 1) "edit" else "edits"}")
            if (cmds > 0) parts.add("$cmds ${if (cmds == 1) "command" else "commands"}")
            if (parts.isEmpty()) {
                "Worked (${fold.steps.size} ${if (fold.steps.size == 1) "step" else "steps"})"
            } else {
                "Worked — ${parts.joinToString(", ")}"
            }
        }
    }

    val elapsedText = remember(fold.startedAt, nowMs, fold.isLive) {
        if (!fold.isLive) return@remember null
        val startMs = OrbJSON.dateEpochMs(fold.startedAt) ?: return@remember null
        val sec = maxOf(0L, (nowMs - startMs) / 1000L)
        val m = sec / 60L
        val s = sec % 60L
        "%d:%02d".format(m, s)
    }

    Column(
        modifier = Modifier.fillMaxWidth(),
        verticalArrangement = Arrangement.spacedBy(6.dp)
    ) {
        if (expanded && (fold.steps.isNotEmpty() || fold.narration.isNotEmpty())) {
            Column(
                modifier = Modifier
                    .fillMaxWidth()
                    .clip(RoundedCornerShape(14.dp))
                    .background(OrbStyle.surface)
                    .border(1.dp, OrbStyle.border, RoundedCornerShape(14.dp))
                    .padding(10.dp),
                verticalArrangement = Arrangement.spacedBy(7.dp)
            ) {
                fold.narration.forEach { note ->
                    OrbRichText(markdown = note, tone = OrbRichTextTone.Secondary)
                }
                fold.steps.forEach { step ->
                    var showDetails by remember(step.id) { mutableStateOf(false) }
                    var details by remember(step.id) { mutableStateOf<String?>(null) }
                    LaunchedEffect(showDetails, step.callId) {
                        if (showDetails && step.callId != null && details == null) details = loadDetails?.invoke(step.callId)
                    }
                    val icon: ImageVector = when (step.kind) {
                        OrbWorkStep.Kind.Thinking -> Icons.Default.Psychology
                        OrbWorkStep.Kind.Read -> Icons.Default.Description
                        OrbWorkStep.Kind.Edit -> Icons.Default.Edit
                        OrbWorkStep.Kind.Command -> Icons.Default.Terminal
                        OrbWorkStep.Kind.Search -> Icons.Default.Search
                        OrbWorkStep.Kind.Tool -> Icons.Default.Build
                    }
                    Row(
                        modifier = Modifier
                            .fillMaxWidth()
                            .orbPressClickable(enabled = step.filePath != null || step.callId != null) {
                                if (step.callId != null) showDetails = !showDetails else step.filePath?.let(onPreviewFile)
                            },
                        verticalAlignment = Alignment.CenterVertically,
                        horizontalArrangement = Arrangement.spacedBy(8.dp)
                    ) {
                        Icon(
                            imageVector = icon,
                            contentDescription = null,
                            tint = OrbStyle.icon,
                            modifier = Modifier.size(13.dp)
                        )
                        Text(
                            text = step.title,
                            color = OrbStyle.textSecondary,
                            fontSize = 12.sp,
                            fontFamily = if (step.kind == OrbWorkStep.Kind.Command) FontFamily.Monospace else FontFamily.Default,
                            maxLines = 1,
                            overflow = TextOverflow.Ellipsis,
                            modifier = Modifier.weight(1f)
                        )
                        if (step.filePath != null) {
                            Icon(
                                imageVector = Icons.Default.ChevronRight,
                                contentDescription = "Preview file",
                                tint = OrbStyle.textMuted,
                                modifier = Modifier.size(24.dp).orbPressClickable { onPreviewFile(step.filePath) }
                            )
                        }
                    }
                    if (showDetails) Text(details ?: step.detail.orEmpty(), color = OrbStyle.textSecondary, fontSize = 12.sp)
                }
            }
        }

        Row(
            modifier = Modifier
                .fillMaxWidth()
                .orbPressClickable(enabled = fold.steps.isNotEmpty() || fold.narration.isNotEmpty()) { expanded = !expanded }
                .padding(vertical = 2.dp),
            verticalAlignment = Alignment.CenterVertically,
            horizontalArrangement = Arrangement.spacedBy(8.dp)
        ) {
            if (fold.isLive) {
                OrbRunningDots(color = OrbStyle.icon, dotSize = 2.5.dp, spacing = 2.1.dp)
            }
            Text(
                text = summary,
                color = if (fold.isLive) Color.White else OrbStyle.textSecondary,
                fontSize = 13.sp,
                fontWeight = FontWeight.Medium,
                maxLines = 1,
                overflow = TextOverflow.Ellipsis,
                modifier = Modifier
                    .weight(1f, fill = false)
                    .orbShimmer(active = fold.isLive)
            )
            if (onRetry != null) {
                Text(
                    text = "Retry",
                    color = Color.White,
                    fontSize = 11.sp,
                    fontWeight = FontWeight.Medium,
                    modifier = Modifier
                        .clip(CircleShape)
                        .border(1.dp, OrbStyle.borderStrong, CircleShape)
                        .orbPressClickable(onClick = onRetry)
                        .padding(horizontal = 8.dp, vertical = 3.dp)
                        .testTag("activity-retry")
                )
            }
            if (fold.isLive && onForceSlot != null) {
                Box(
                    modifier = Modifier
                        .clip(CircleShape)
                        .background(Color.White.copy(alpha = 0.08f))
                        .border(1.dp, OrbStyle.borderStrong, CircleShape)
                        .orbPressClickable(enabled = !forceSlotPending, onClick = onForceSlot)
                        .padding(horizontal = 8.dp, vertical = 3.dp)
                        .testTag("force-slot-run-now"),
                    contentAlignment = Alignment.Center
                ) {
                    Text(
                        text = if (forceSlotPending) "Starting…" else "Run now",
                        color = if (forceSlotPending) OrbStyle.textSecondary else Color.White,
                        fontSize = 11.sp,
                        fontWeight = FontWeight.Medium,
                        maxLines = 1,
                        softWrap = false
                    )
                }
            }
            if (fold.isLive && localLlm != null) {
                Text(
                    text = localLlm!!.formatTelemetryBadge(),
                    color = OrbStyle.textMuted,
                    fontSize = 11.sp,
                    fontFamily = FontFamily.Monospace,
                    style = LocalTextStyle.current.copy(fontFeatureSettings = "tnum"),
                    maxLines = 1,
                    softWrap = false
                )
            }
            if (elapsedText != null) {
                Text(
                    text = elapsedText,
                    color = OrbStyle.textMuted,
                    fontSize = 11.sp,
                    fontFamily = FontFamily.Monospace,
                    maxLines = 1,
                    softWrap = false
                )
            }
            if (fold.steps.isNotEmpty()) {
                Icon(
                    imageVector = if (expanded) Icons.Default.ExpandLess else Icons.Default.ChevronRight,
                    contentDescription = null,
                    tint = OrbStyle.textMuted,
                    modifier = Modifier.size(14.dp)
                )
            }
        }
        val liveNote = remember(fold.narration) { fold.narration.lastOrNull()?.let(OrbNarration::narrationLine) }
        if (fold.isLive && !expanded) {
            Text(
                text = liveNote?.takeIf { it.isNotEmpty() } ?: "\u00a0",
                color = OrbStyle.textSecondary,
                fontSize = 12.sp,
                maxLines = 1,
                overflow = TextOverflow.Ellipsis,
                modifier = Modifier.fillMaxWidth()
            )
        }
    }
}

@Composable
private fun OrbMissionTasksCard(todos: List<OrbTodoEntry>) {
    var expanded by remember { mutableStateOf(false) }
    val completedCount = remember(todos) { OrbTurnRecap.completedCount(todos) }
    val currentTask = remember(todos) { OrbTurnRecap.currentTask(todos) }

    Column(
        modifier = Modifier
            .fillMaxWidth()
            .clip(RoundedCornerShape(14.dp))
            .background(OrbStyle.surface)
            .border(1.dp, OrbStyle.border, RoundedCornerShape(14.dp))
            .orbPressClickable { expanded = !expanded }
            .padding(12.dp),
        verticalArrangement = Arrangement.spacedBy(8.dp)
    ) {
        Row(
            verticalAlignment = Alignment.CenterVertically,
            horizontalArrangement = Arrangement.spacedBy(8.dp)
        ) {
            Icon(
                imageVector = Icons.Default.CheckCircle,
                contentDescription = null,
                tint = if (completedCount == todos.size) OrbStyle.success else OrbStyle.icon,
                modifier = Modifier.size(14.dp)
            )
            Text(
                text = "$completedCount/${todos.size} tasks",
                color = Color.White,
                fontSize = 13.sp,
                fontWeight = FontWeight.SemiBold,
                maxLines = 1,
                softWrap = false
            )
            Text(
                text = if (!expanded && currentTask != null) currentTask.content else "",
                color = OrbStyle.textSecondary,
                fontSize = 12.sp,
                maxLines = 1,
                overflow = TextOverflow.Ellipsis,
                modifier = Modifier.weight(1f)
            )
            Icon(
                imageVector = if (expanded) Icons.Default.ExpandLess else Icons.Default.ExpandMore,
                contentDescription = null,
                tint = OrbStyle.textMuted,
                modifier = Modifier.size(15.dp)
            )
        }

        if (expanded) {
            Column(verticalArrangement = Arrangement.spacedBy(6.dp)) {
                todos.forEach { todo ->
                    val done = OrbTurnRecap.isDone(todo.status)
                    val active = OrbTurnRecap.isActive(todo.status)
                    Row(
                        verticalAlignment = Alignment.CenterVertically,
                        horizontalArrangement = Arrangement.spacedBy(8.dp)
                    ) {
                        Icon(
                            imageVector = when {
                                done -> Icons.Default.CheckCircle
                                active -> Icons.Default.Autorenew
                                else -> Icons.Default.RadioButtonUnchecked
                            },
                            contentDescription = null,
                            tint = if (done) OrbStyle.success else if (active) Color.White else OrbStyle.textMuted,
                            modifier = Modifier.size(13.dp)
                        )
                        Text(
                            text = todo.content,
                            color = if (done) OrbStyle.textMuted else if (active) Color.White else OrbStyle.textSecondary,
                            fontSize = 12.sp
                        )
                    }
                }
            }
        }
    }
}

@Composable
private fun OrbBackgroundWakeRow(turn: OrbTurn.Wake) {
    var expanded by remember { mutableStateOf(false) }
    Column(
        modifier = Modifier
            .fillMaxWidth()
            .clip(RoundedCornerShape(12.dp))
            .background(OrbStyle.surface)
            .border(1.dp, OrbStyle.border, RoundedCornerShape(12.dp))
            .orbPressClickable { expanded = !expanded }
            .padding(horizontal = 12.dp, vertical = 8.dp),
        verticalArrangement = Arrangement.spacedBy(6.dp)
    ) {
        Row(
            verticalAlignment = Alignment.CenterVertically,
            horizontalArrangement = Arrangement.spacedBy(6.dp)
        ) {
            Text(
                text = "Controller wake",
                color = OrbStyle.textMuted,
                fontSize = 11.sp,
                fontWeight = FontWeight.SemiBold,
                modifier = Modifier.weight(1f)
            )
            Icon(
                imageVector = if (expanded) Icons.Default.ExpandLess else Icons.Default.ChevronRight,
                contentDescription = null,
                tint = OrbStyle.textMuted,
                modifier = Modifier.size(12.dp)
            )
        }
        if (expanded) {
            Text(
                text = turn.text,
                color = OrbStyle.textSecondary,
                fontSize = 11.sp,
                fontFamily = FontFamily.Monospace
            )
        }
    }
}

@Composable
private fun rememberProjectContextFiles(core: OrbCore, project: OrbRow): List<String> {
    var projectFiles by remember(project.id) { mutableStateOf<List<String>>(emptyList()) }
    LaunchedEffect(project.id) {
        val slug = core.encodeComponent(project.str("slug", "id") ?: project.id)
        val loaded = mutableListOf<String>()
        orbTry(OrbLog.Category.Network, "/api/projects") {
            val manifest = core.fetchDict("/api/projects/$slug/context/manifest")
            val entries = OrbJSON.dict(manifest["entries"]) ?: emptyMap()
            for ((path, meta) in entries) {
                if (OrbJSON.bool(OrbJSON.dict(meta), "directory") != true) loaded.add(path)
            }
        }
        if (loaded.isEmpty()) {
            runCatching {
                val queue = ArrayDeque(listOf("" to 0))
                while (queue.isNotEmpty() && loaded.size < 160) {
                    val (dir, depth) = queue.removeFirst()
                    val rows = core.fetchRows(
                        "/api/projects/$slug/files?path=${core.encodeComponent(dir)}",
                        "entries"
                    )
                    for (r in rows) {
                        val name = r.str("name") ?: continue
                        val rel = if (dir.isEmpty()) name else "$dir/$name"
                        if (r.str("kind") == "dir") {
                            if (depth < 1) queue.addLast(rel to depth + 1)
                        } else {
                            loaded.add(rel)
                        }
                    }
                }
            }
        }
        projectFiles = loaded.distinct().sorted()
    }
    return projectFiles
}

private class OrbCloudComposerState {
    var cloudAccounts by mutableStateOf<List<OrbRow>>(emptyList())
    var hermesModelItems by mutableStateOf<List<OrbDict>>(emptyList())
    var hermesEffortChoices by mutableStateOf<List<OrbAgentCatalog.ModelChoice>>(emptyList())
    var selectedCloudEffort by mutableStateOf("")
    var selectionHydratedFor by mutableStateOf<String?>(null)
    var userEditedSelection by mutableStateOf(false)

    fun effectiveBackendModels(backendModels: OrbDict): OrbDict {
        if (hermesModelItems.isEmpty()) return backendModels
        val inner = (backendModels["backends"]?.let { OrbJSON.dict(it) } ?: backendModels).toMutableMap()
        inner["hermes"] = hermesModelItems
        return if (backendModels.containsKey("backends")) backendModels + ("backends" to inner) else inner
    }

    fun adoptCreatedMission(missionId: String) {
        selectionHydratedFor = missionId
    }

    fun hydrateFromCloudExec(cid: String, cloudExec: OrbDict?, onHydratedModel: (String) -> Unit) {
        if (selectionHydratedFor == cid || userEditedSelection) return
        val extracted = OrbAdminFormatting.extractCloudSelection(cloudExec) ?: return
        selectedCloudEffort = extracted.second
        selectionHydratedFor = cid
        onHydratedModel(extracted.first)
    }

    fun shouldSendHermesSelection(missionId: String): Boolean =
        selectionHydratedFor == missionId || userEditedSelection
}

@Composable
private fun rememberOrbCloudComposerState(
    core: OrbCore,
    currentMissionId: String?,
    selectedBackend: String,
    hasPinnedContext: Boolean,
    hasNativeHarness: Boolean,
    userExplicitlyPickedAgent: Boolean,
    onConnectionReset: () -> Unit,
    onSelectHermesDefault: (String) -> Unit,
    onFallbackFromHermes: () -> Unit
): OrbCloudComposerState {
    val baseURL by core.baseURLFlow.collectAsState()
    val token by core.accountTokenFlow.collectAsState()
    val state = remember { OrbCloudComposerState() }

    LaunchedEffect(baseURL, token) {
        state.cloudAccounts = emptyList()
        state.hermesModelItems = emptyList()
        state.hermesEffortChoices = emptyList()
        state.selectedCloudEffort = ""
        state.selectionHydratedFor = null
        state.userEditedSelection = false
        onConnectionReset()
        val fetched = try {
            val raw = core.request("/api/cloud/accounts", explicitBaseURL = baseURL, explicitToken = token.orEmpty())
            val dict = OrbJSON.dict(raw)
            OrbJSON.dictList(dict?.get("items") ?: raw).map { OrbRow(it) }
        } catch (e: CancellationException) {
            throw e
        } catch (_: Throwable) {
            emptyList()
        }
        coroutineContext.ensureActive()
        state.cloudAccounts = fetched
    }

    LaunchedEffect(currentMissionId) {
        if (currentMissionId == null) {
            state.selectedCloudEffort = ""
            state.selectionHydratedFor = null
            state.userEditedSelection = false
        } else if (state.selectionHydratedFor != currentMissionId) {
            state.selectedCloudEffort = ""
            state.userEditedSelection = false
        }
    }

    LaunchedEffect(baseURL, token, currentMissionId, state.cloudAccounts, hasPinnedContext, hasNativeHarness, userExplicitlyPickedAgent) {
        if (currentMissionId != null) return@LaunchedEffect
        val hermesAccount = state.cloudAccounts.firstOrNull {
            it.str("provider") == "hermes" && it.bool("available") == true && !it.str("id").isNullOrEmpty()
        }
        val step = OrbKernel.composerDefaultStep(
            hasExplicitChoice = userExplicitlyPickedAgent,
            hasPinnedContext = hasPinnedContext,
            hermesAvailable = hermesAccount != null,
            hasNativeHarness = hasNativeHarness
        )
        if (step == OrbKernel.ComposerDefaultStepResult.DEFAULT_PALOMA_HERMES && hermesAccount != null) {
            onSelectHermesDefault(hermesAccount.str("id").orEmpty())
        } else if (!userExplicitlyPickedAgent && hermesAccount == null && selectedBackend == "hermes") {
            state.selectedCloudEffort = ""
            onFallbackFromHermes()
        }
    }

    LaunchedEffect(baseURL, token, selectedBackend, state.cloudAccounts) {
        if (selectedBackend != "hermes") return@LaunchedEffect
        val hasAvailableHermes = state.cloudAccounts.any { it.str("provider") == "hermes" && it.bool("available") == true }
        if (!hasAvailableHermes) {
            state.hermesModelItems = emptyList()
            state.hermesEffortChoices = emptyList()
            return@LaunchedEffect
        }
        val opts = try {
            OrbJSON.dict(core.request("/api/cloud/hermes/options", explicitBaseURL = baseURL, explicitToken = token.orEmpty()))
        } catch (e: CancellationException) {
            throw e
        } catch (_: Throwable) {
            null
        }
        coroutineContext.ensureActive()
        val items = OrbJSON.dictList(OrbJSON.dict(opts?.get("models"))?.get("items"))
            .filter { !OrbJSON.str(it, "id", "value").isNullOrEmpty() }
        val rawEfforts = OrbJSON.dictList(opts?.get("efforts")).ifEmpty {
            OrbJSON.dictList(OrbJSON.dict(opts?.get("efforts"))?.get("items"))
        }
        state.hermesModelItems = items
        state.hermesEffortChoices = rawEfforts.map { item ->
            val id = OrbJSON.str(item, "id", "value").orEmpty()
            val label = OrbJSON.str(item, "displayName", "name", "label")?.takeIf { it.isNotEmpty() }
                ?: if (id.isEmpty()) "Default" else id
            OrbAgentCatalog.ModelChoice(value = id, label = label)
        }
    }

    return state
}

@Composable
private fun OrbConversationTopBar(
    core: OrbCore,
    project: OrbRow,
    projectName: String,
    headline: String,
    missionId: String?,
    liveRow: OrbRow?,
    remoteGoalPhase: String?,
    prUrl: String?,
    missionBoard: OrbMissionBoardSummary?,
    backends: List<OrbRow>,
    selectedBackend: String,
    selectedModel: String,
    isLive: Boolean,
    liveHasText: Boolean,
    baseTurns: List<OrbTurn>,
    turns: List<OrbTurn>,
    latestTurns: List<OrbTurn>,
    isParticipant: Boolean,
    isCloudMission: Boolean,
    onBack: () -> Unit,
    onOpenFiles: () -> Unit,
    onOpenChanges: () -> Unit,
    onOpenMissionSettings: () -> Unit,
    onOpenShare: () -> Unit,
    onOpenRename: (String) -> Unit,
    onOpenDocuments: ((String) -> Unit)?,
    onStartSideAgent: (OrbSideAgentSession) -> Unit,
    onOpenCloudHandoff: (String?) -> Unit,
    onRunCommand: (OrbMissionCommand) -> Unit,
    onSetCommandBanner: (String) -> Unit,
    onStopMission: () -> Unit,
    onRefreshAfterStatus: suspend (String) -> Unit,
    onError: (String?) -> Unit
) {
    val context = LocalContext.current
    var showHeaderMenu by remember { mutableStateOf(false) }
    var showMissionBoard by remember(missionId) { mutableStateOf(false) }

    Row(
        modifier = Modifier
            .fillMaxWidth()
            .padding(horizontal = 16.dp, vertical = 10.dp),
        verticalAlignment = Alignment.CenterVertically,
        horizontalArrangement = Arrangement.spacedBy(10.dp)
    ) {
        Box(
            modifier = Modifier
                .size(40.dp)
                .clip(CircleShape)
                .background(OrbStyle.surface)
                .border(1.dp, OrbStyle.border, CircleShape)
                .orbPressClickable { onBack() },
            contentAlignment = Alignment.Center
        ) {
            Icon(
                imageVector = Icons.AutoMirrored.Filled.ArrowBack,
                contentDescription = "Back",
                tint = Color.White,
                modifier = Modifier.size(18.dp)
            )
        }

        Column(
            modifier = Modifier.weight(1f),
            verticalArrangement = Arrangement.spacedBy(1.dp)
        ) {
            Row(
                verticalAlignment = Alignment.CenterVertically,
                horizontalArrangement = Arrangement.spacedBy(6.dp)
            ) {
                Text(
                    text = headline,
                    color = Color.White,
                    fontSize = 15.sp,
                    fontWeight = FontWeight.SemiBold,
                    maxLines = 1,
                    overflow = TextOverflow.Ellipsis,
                    modifier = Modifier.weight(1f, fill = false)
                )
                if (liveRow != null && OrbMissionTree.isGoal(liveRow)) {
                    Text(
                        text = remoteGoalPhase?.let { OrbRemoteGoal.displayLabel(it, liveRow) } ?: "Goal",
                        color = OrbStyle.textSecondary,
                        fontSize = 10.sp,
                        fontWeight = FontWeight.SemiBold,
                        maxLines = 1,
                        softWrap = false,
                        modifier = Modifier
                            .clip(CircleShape)
                            .background(OrbStyle.surface)
                            .border(1.dp, OrbStyle.border, CircleShape)
                            .padding(horizontal = 7.dp, vertical = 2.dp)
                    )
                }
            }
            Row(
                verticalAlignment = Alignment.CenterVertically,
                horizontalArrangement = Arrangement.spacedBy(6.dp)
            ) {
                Box(
                    modifier = Modifier
                        .size(6.dp)
                        .clip(CircleShape)
                        .background(OrbProjectAppearance.color(project))
                )
                Text(
                    text = projectName,
                    color = OrbStyle.textMuted,
                    fontSize = 11.sp,
                    maxLines = 1,
                    overflow = TextOverflow.Ellipsis,
                    modifier = Modifier.weight(1f, fill = false)
                )
                val contCount = liveRow?.int("_continuation_count") ?: 1
                if (contCount > 1) {
                    Text(
                        text = "· $contCount continuations",
                        color = OrbStyle.textMuted,
                        fontSize = 11.sp,
                        maxLines = 1,
                        softWrap = false
                    )
                }
            }
        }

        if (!prUrl.isNullOrEmpty()) {
            Row(
                modifier = Modifier
                    .clip(CircleShape)
                    .background(OrbStyle.surface)
                    .border(1.dp, OrbStyle.border, CircleShape)
                    .orbPressClickable {
                        runCatching {
                            context.startActivity(Intent(Intent.ACTION_VIEW, Uri.parse(prUrl)))
                        }
                    }
                    .padding(horizontal = 10.dp, vertical = 6.dp),
                verticalAlignment = Alignment.CenterVertically,
                horizontalArrangement = Arrangement.spacedBy(4.dp)
            ) {
                Icon(
                    imageVector = Icons.Default.OpenInNew,
                    contentDescription = "PR",
                    tint = OrbStyle.success,
                    modifier = Modifier.size(12.dp)
                )
                Text(
                    text = "PR",
                    color = Color.White,
                    fontSize = 12.sp,
                    fontWeight = FontWeight.SemiBold,
                    maxLines = 1,
                    softWrap = false
                )
            }
        }

        if (missionId != null && !isParticipant && !isCloudMission) {
            Row(
                modifier = Modifier
                    .clip(CircleShape)
                    .background(OrbStyle.surface)
                    .border(1.dp, OrbStyle.border, CircleShape)
                    .orbPressClickable {
                        onStartSideAgent(OrbSideAgentSession(parentId = missionId, initialQuestion = "", contextTurns = latestTurns))
                        UsageTelemetry.trackAction(UsageTelemetry.Action.Btw, "top_bar")
                    }
                    .padding(horizontal = 10.dp, vertical = 7.dp)
                    .testTag("conversation.btw"),
                verticalAlignment = Alignment.CenterVertically,
                horizontalArrangement = Arrangement.spacedBy(4.dp)
            ) {
                Text(
                    text = "/btw",
                    color = OrbStyle.textPrimary,
                    fontSize = 12.sp,
                    fontWeight = FontWeight.SemiBold,
                    maxLines = 1,
                    softWrap = false
                )
            }
        }

        if (missionId != null || onOpenDocuments != null) {
            if (missionBoard != null) {
                Box(
                    modifier = Modifier.size(40.dp).clip(CircleShape).background(OrbStyle.surface).border(1.dp, OrbStyle.border, CircleShape).orbPressClickable { showMissionBoard = true }.testTag("conversation.board"),
                    contentAlignment = Alignment.Center
                ) { Icon(Icons.Default.ListAlt, contentDescription = "Mission board", tint = Color.White, modifier = Modifier.size(19.dp)) }
            }
            Box {
                Box(
                    modifier = Modifier
                        .size(40.dp)
                        .clip(CircleShape)
                        .background(OrbStyle.surface)
                        .border(1.dp, OrbStyle.border, CircleShape)
                        .orbPressClickable { showHeaderMenu = true }
                        .testTag("conversation.menu"),
                    contentAlignment = Alignment.Center
                ) {
                    Icon(
                        imageVector = Icons.Default.MoreHoriz,
                        contentDescription = "Conversation actions",
                        tint = Color.White,
                        modifier = Modifier.size(19.dp)
                    )
                }
                OrbConversationHeaderMenu(
                    expanded = showHeaderMenu,
                    onDismiss = { showHeaderMenu = false },
                    missionId = missionId,
                    liveRow = liveRow,
                    project = project,
                    core = core,
                    backends = backends,
                    selectedBackend = selectedBackend,
                    selectedModel = selectedModel,
                    isLive = isLive,
                    liveHasText = liveHasText,
                    baseTurns = baseTurns,
                    turns = turns,
                    latestTurns = latestTurns,
                    isParticipant = isParticipant,
                    isCloudMission = isCloudMission,
                    onOpenFiles = onOpenFiles,
                    onOpenChanges = onOpenChanges,
                    onOpenMissionSettings = onOpenMissionSettings,
                    onOpenShare = onOpenShare,
                    onOpenRename = onOpenRename,
                    onOpenDocuments = onOpenDocuments,
                    onStartSideAgent = onStartSideAgent,
                    onOpenCloudHandoff = onOpenCloudHandoff,
                    onRunCommand = onRunCommand,
                    onSetCommandBanner = onSetCommandBanner,
                    onStopMission = onStopMission,
                    onRefreshAfterStatus = onRefreshAfterStatus,
                    onLeaveShared = onBack,
                    onError = onError
                )
            }
        }
        if (showMissionBoard && missionBoard != null) {
            OrbMissionBoardView(core, missionBoard, project.id, OrbMissionTree.placementOf(missionId ?: "")?.revision ?: 0) { showMissionBoard = false }
        }
    }
}

@OptIn(ExperimentalMaterial3Api::class, androidx.compose.foundation.ExperimentalFoundationApi::class)
@Composable
private fun OrbConversationComposerArea(
    nativeLaunchWarning: String?,
    restartNotice: String?,
    matchingContextFiles: List<String>,
    pendingSend: Boolean,
    inputText: String,
    onInputTextChange: (String) -> Unit,
    isCloudComposer: Boolean,
    showModePicker: Boolean,
    onShowModePickerChange: (Boolean) -> Unit,
    composeMode: OrbComposeMode,
    onComposeModeChange: (OrbComposeMode) -> Unit,
    offersGoal: Boolean,
    missionId: String?,
    isParticipant: Boolean,
    skillItems: List<OrbSkillChoice>,
    selectedSkillNames: List<String>,
    skillCatalogError: String?,
    onRunMissionCommand: (OrbMissionCommand) -> Unit,
    commandBanner: String?,
    followUps: OrbFollowUpQueue,
    editingQueuedId: String?,
    onEditQueued: (String, String) -> Unit,
    onCancelQueueEdit: (String) -> Unit,
    reducedMotion: Boolean,
    onSendQueuedNow: (String) -> Unit,
    onRemoveQueued: (String) -> Unit,
    dictationPhase: OrbAndroidDictationPhase,
    dictationElapsed: Int,
    dictationLiveTranscript: String = "",
    onCancelDictation: () -> Unit,
    onFinishDictation: () -> Unit,
    onSendDictationNow: (() -> Unit)? = null,
    onLaunchSpeech: () -> Unit,
    pendingAttachments: List<OrbPendingAttachment>,
    onRemoveAttachment: (String) -> Unit,
    onLaunchPhotoPicker: () -> Unit,
    onLaunchFilePicker: () -> Unit,
    selectedWorkspaceId: String,
    workspaces: List<OrbRow>,
    selectedNodeId: String,
    nodes: List<OrbRow>,
    /** The device an open client-placed mission runs on, when Core recorded it. */
    missionDeviceLabel: String?,
    backends: List<OrbRow>,
    selectedBackend: String,
    selectedModel: String,
    onOpenAgentPicker: () -> Unit,
    isLive: Boolean,
    remoteGoalPhase: String?,
    isStopping: Boolean,
    onStopMission: () -> Unit,
    onSendTurn: () -> Unit
) {
    var showQueuedDrawer by remember { mutableStateOf(true) }
    var showAttachMenu by remember { mutableStateOf(false) }
    var showDictationLanguages by remember { mutableStateOf(false) }
    var expandedComposer by remember { mutableStateOf(false) }
    val isLongDraft = inputText.length > 180 || inputText.count { it == '\n' } >= 4
    LaunchedEffect(inputText.isEmpty()) {
        if (inputText.isEmpty()) expandedComposer = false
    }

    val coverScreen = LocalOrbCoverScreen.current
    Column(
        modifier = Modifier
            .fillMaxWidth()
            .padding(end = coverScreen.bottomBarEndPadding(0.dp))
            .padding(horizontal = 14.dp, vertical = 8.dp),
        verticalArrangement = Arrangement.spacedBy(8.dp)
    ) {
        if (nativeLaunchWarning != null) {
            Text(nativeLaunchWarning, color = OrbStyle.textSecondary, fontSize = 12.sp)
        }
        if (restartNotice != null) {
            Text(restartNotice, color = OrbStyle.textSecondary, fontSize = 12.sp,
                modifier = Modifier.padding(horizontal = 6.dp))
        }
        // @ context file mention popup
        if (matchingContextFiles.isNotEmpty()) {
            OrbContextFilesPopup(
                files = matchingContextFiles,
                onPick = { filePath ->
                    val atIdx = inputText.lastIndexOf('@')
                    onInputTextChange(
                        if (atIdx >= 0) {
                            inputText.substring(0, atIdx) + "@$filePath "
                        } else {
                            "${inputText.trimEnd()} @$filePath "
                        }
                    )
                }
            )
        }

        // Slash mode & skill menu popup
        val slashQuery = remember(inputText, isCloudComposer) {
            if (isCloudComposer) OrbSkillQuery(open = false, query = "", start = -1)
            else OrbSkillSlash.skillQuery(inputText, inputText.length)
        }
        val slashModes = remember(showModePicker, slashQuery, composeMode, offersGoal) {
            when {
                showModePicker -> OrbComposeMode.entries.filter { it != OrbComposeMode.Goal || offersGoal }
                slashQuery.open && slashQuery.start == 0 && composeMode == OrbComposeMode.Message ->
                    OrbComposeMode.entries.filter { (it != OrbComposeMode.Goal || offersGoal) && (slashQuery.query.isEmpty() || it.id.startsWith(slashQuery.query)) }
                else -> emptyList()
            }
        }
        val slashCommands = remember(showModePicker, slashQuery, missionId, isParticipant) {
            if (isParticipant || missionId == null || (!showModePicker && !(slashQuery.open && slashQuery.start == 0))) emptyList()
            else OrbMissionCommand.entries.filter {
                showModePicker || slashQuery.query.isEmpty() || it.trigger.removePrefix("/").startsWith(slashQuery.query)
            }
        }
        val slashSkills = remember(slashQuery, skillItems, selectedSkillNames, isCloudComposer) {
            if (isCloudComposer || !slashQuery.open) emptyList()
            else OrbSkillSlash.filterSkills(skillItems, slashQuery.query, selectedSkillNames)
        }
        val showSlashMenu = showModePicker || (slashQuery.open && (slashModes.isNotEmpty() || slashCommands.isNotEmpty() || slashSkills.isNotEmpty() || skillCatalogError != null))
        if (showSlashMenu) {
            OrbSlashMenuPopup(
                slashModes = slashModes,
                composeMode = composeMode,
                slashCommands = slashCommands,
                slashSkills = slashSkills,
                skillCatalogError = skillCatalogError,
                onPickMode = { mode ->
                    onComposeModeChange(mode)
                    onShowModePickerChange(false)
                    if (inputText.startsWith("/")) {
                        onInputTextChange("")
                    }
                },
                onPickCommand = { command ->
                    onShowModePickerChange(false)
                    when (command) {
                        OrbMissionCommand.Btw -> onInputTextChange("/btw ")
                        OrbMissionCommand.Clone -> onInputTextChange("/clone ")
                        else -> onRunMissionCommand(command)
                    }
                },
                onPickSkill = { skillName ->
                    val inserted = OrbSkillSlash.insertSkill(inputText, inputText.length, skillName)
                    onInputTextChange(inserted.first)
                    onShowModePickerChange(false)
                }
            )
        }

        commandBanner?.let { msg ->
            Text(
                text = msg,
                color = OrbStyle.success,
                fontSize = 12.sp,
                fontWeight = FontWeight.Medium,
                modifier = Modifier.padding(horizontal = 6.dp)
            )
        }

        // Queued follow-ups: compact rows (edit / send now / remove), Codex-style.
        OrbFollowUpQueueView(
            rows = followUps.rows,
            expanded = showQueuedDrawer,
            onToggle = { showQueuedDrawer = !showQueuedDrawer },
            editingId = editingQueuedId,
            reducedMotion = reducedMotion,
            onEdit = { row ->
                onEditQueued(row.id, OrbMessagePresentation.parse(row.content).text)
            },
            onSendNow = { row -> onSendQueuedNow(row.id) },
            onRemove = { row -> onRemoveQueued(row.id) }
        )
        if (editingQueuedId != null) {
            Row(
                modifier = Modifier.padding(horizontal = 6.dp),
                verticalAlignment = Alignment.CenterVertically,
                horizontalArrangement = Arrangement.spacedBy(8.dp)
            ) {
                val missing = followUps.row(editingQueuedId) == null
                Text(if (missing) "Message no longer queued" else "Editing queued message",
                    color = OrbStyle.textSecondary, fontSize = 12.sp, modifier = Modifier.weight(1f))
                if (missing) {
                    val copyContext = LocalContext.current
                    Text("Copy edit", color = Color.White, fontSize = 12.sp,
                        modifier = Modifier.orbPressClickable { OrbStyle.copyToClipboard(copyContext, inputText) })
                }
                Text(
                    "Cancel",
                    color = Color.White,
                    fontSize = 12.sp,
                    fontWeight = FontWeight.SemiBold,
                    modifier = Modifier.orbPressClickable {
                        onCancelQueueEdit(editingQueuedId)
                    }
                )
            }
        }

        if (dictationPhase != OrbAndroidDictationPhase.Idle) {
            OrbAndroidDictationCapsule(
                phase = dictationPhase,
                elapsedSeconds = dictationElapsed,
                liveTranscript = dictationLiveTranscript,
                onCancel = onCancelDictation,
                onFinish = onFinishDictation,
                onSendNow = onSendDictationNow,
                onRetry = onLaunchSpeech
            )
        } else {
            // Shared composer surface; touch targets are sized separately from its border.
            Column(
                modifier = Modifier
                    .fillMaxWidth()
                    .clip(RoundedCornerShape(OrbStyle.panelRadius))
                    .background(OrbStyle.surface)
                    .border(1.dp, OrbStyle.borderStrong, RoundedCornerShape(OrbStyle.panelRadius))
                    .padding(horizontal = 12.dp, vertical = 10.dp),
                verticalArrangement = Arrangement.spacedBy(8.dp)
            ) {
                if (pendingAttachments.isNotEmpty()) {
                    OrbAttachmentStrip(
                        items = pendingAttachments,
                        onRemove = onRemoveAttachment
                    )
                }

                if (isLongDraft) {
                    Row(
                        modifier = Modifier
                            .fillMaxWidth()
                            .padding(horizontal = 4.dp),
                        horizontalArrangement = Arrangement.End,
                        verticalAlignment = Alignment.CenterVertically
                    ) {
                        Row(
                            modifier = Modifier
                                .clip(CircleShape)
                                .background(OrbStyle.card)
                                .border(0.5.dp, OrbStyle.border, CircleShape)
                                .orbPressClickable { expandedComposer = !expandedComposer }
                                .padding(horizontal = 8.dp, vertical = 3.dp),
                            verticalAlignment = Alignment.CenterVertically,
                            horizontalArrangement = Arrangement.spacedBy(3.dp)
                        ) {
                            Icon(
                                imageVector = if (expandedComposer) Icons.Default.ExpandMore else Icons.Default.ExpandLess,
                                contentDescription = if (expandedComposer) "Collapse draft" else "Expand draft",
                                tint = OrbStyle.textSecondary,
                                modifier = Modifier.size(12.dp)
                            )
                            Text(
                                text = if (expandedComposer) "Compact" else "Expand",
                                color = OrbStyle.textSecondary,
                                fontSize = 10.sp,
                                fontWeight = FontWeight.Medium
                            )
                        }
                    }
                }

                Box(
                    modifier = Modifier
                        .fillMaxWidth()
                        .heightIn(min = 24.dp, max = if (expandedComposer) 280.dp else 148.dp)
                        .padding(horizontal = 4.dp)
                ) {
                    if (inputText.isEmpty()) {
                        Text(
                            text = if (pendingSend) "Sending…" else when (composeMode) {
                                OrbComposeMode.Message -> "Message agent…"
                                OrbComposeMode.Plan -> "Ask agent to draft a plan…"
                                OrbComposeMode.Goal -> "Describe autonomous goal…"
                            },
                            color = OrbStyle.textMuted,
                            fontSize = 15.sp
                        )
                    }
                    BasicTextField(
                        value = inputText,
                        readOnly = pendingSend,
                        onValueChange = onInputTextChange,
                        textStyle = TextStyle(
                            color = Color.White,
                            fontSize = 15.sp,
                            lineHeight = 20.sp
                        ),
                        cursorBrush = SolidColor(Color.White),
                        modifier = Modifier.fillMaxWidth().containComposerScroll()
                    )
                }

                Row(
                    modifier = Modifier.fillMaxWidth(),
                    verticalAlignment = Alignment.CenterVertically,
                    horizontalArrangement = Arrangement.spacedBy(6.dp)
                ) {
                    // + Attachment button
                    Box {
                        Box(
                            modifier = Modifier
                                .size(44.dp)
                                .orbPressClickable(enabled = !pendingSend && editingQueuedId == null) { showAttachMenu = true }
                                .padding(7.dp)
                                .clip(CircleShape)
                                .background(OrbStyle.card)
                                .border(1.dp, OrbStyle.border, CircleShape),
                            contentAlignment = Alignment.Center
                        ) {
                            Icon(
                                imageVector = Icons.Default.Add,
                                contentDescription = "Attach",
                                tint = OrbStyle.textSecondary,
                                modifier = Modifier.size(16.dp)
                            )
                        }
                        DropdownMenu(
                            expanded = showAttachMenu && editingQueuedId == null,
                            onDismissRequest = { showAttachMenu = false },
                            containerColor = OrbStyle.elevated
                        ) {
                            DropdownMenuItem(
                                text = { Text("Photo Library", color = Color.White, fontSize = 14.sp) },
                                leadingIcon = {
                                    Icon(Icons.Default.PhotoLibrary, contentDescription = null, tint = Color.White)
                                },
                                onClick = {
                                    showAttachMenu = false
                                    onLaunchPhotoPicker()
                                }
                            )
                            DropdownMenuItem(
                                text = { Text("Attach File", color = Color.White, fontSize = 14.sp) },
                                leadingIcon = {
                                    Icon(Icons.Default.AttachFile, contentDescription = null, tint = Color.White)
                                },
                                onClick = {
                                    showAttachMenu = false
                                    onLaunchFilePicker()
                                }
                            )
                            DropdownMenuItem(
                                text = { Text("Tag Context (@)", color = Color.White, fontSize = 14.sp) },
                                leadingIcon = {
                                    Icon(Icons.Default.AlternateEmail, contentDescription = null, tint = Color.White)
                                },
                                onClick = {
                                    showAttachMenu = false
                                    onInputTextChange(
                                        if (inputText.isEmpty() || inputText.endsWith(" ")) {
                                            "$inputText@"
                                        } else {
                                            "$inputText @"
                                        }
                                    )
                                }
                            )
                        }
                    }

                    // Mode pill if Plan or Goal
                    composeMode.badge?.let { badge ->
                        Row(
                            modifier = Modifier
                                .clip(CircleShape)
                                .background(OrbStyle.card)
                                .border(1.dp, OrbStyle.borderStrong, CircleShape)
                                .orbPressClickable(enabled = !pendingSend) { onShowModePickerChange(!showModePicker) }
                                .padding(horizontal = 9.dp, vertical = 5.dp),
                            verticalAlignment = Alignment.CenterVertically,
                            horizontalArrangement = Arrangement.spacedBy(4.dp)
                        ) {
                            Text(
                                text = badge,
                                color = Color.White,
                                fontSize = 11.sp,
                                fontWeight = FontWeight.SemiBold,
                                maxLines = 1,
                                softWrap = false
                            )
                            Icon(
                                imageVector = Icons.Default.Close,
                                contentDescription = "Reset mode",
                                tint = OrbStyle.textMuted,
                                modifier = Modifier
                                    .size(11.dp)
                                    .orbPressClickable(enabled = !pendingSend) { onComposeModeChange(OrbComposeMode.Message) }
                            )
                        }
                    }
                    selectedSkillNames.forEach { name ->
                        Row(
                            modifier = Modifier
                                .clip(CircleShape)
                                .background(OrbStyle.card)
                                .border(1.dp, OrbStyle.borderStrong, CircleShape)
                                .orbPressClickable { onInputTextChange(OrbSkillSlash.removeSkill(inputText, name)) }
                                .padding(horizontal = 9.dp, vertical = 5.dp),
                            verticalAlignment = Alignment.CenterVertically,
                            horizontalArrangement = Arrangement.spacedBy(4.dp)
                        ) {
                            Text("/$name", color = Color.White, fontSize = 11.sp, fontFamily = FontFamily.Monospace, fontWeight = FontWeight.SemiBold, maxLines = 1, softWrap = false)
                            Icon(Icons.Default.Close, contentDescription = "Remove skill $name", tint = OrbStyle.textMuted, modifier = Modifier.size(11.dp))
                        }
                    }

                    // Compact Agent / Harness + Machine selector pill (matching iOS)
                    Box(modifier = Modifier.weight(1f), contentAlignment = Alignment.CenterStart) {
                        val selectedWorkspaceName = remember(selectedWorkspaceId, workspaces) {
                            workspaces.firstOrNull { (it.str("id") ?: it.id) == selectedWorkspaceId }
                                ?.str("name", "title", "slug")
                                ?.replace(Regex("-[0-9a-f]{8}$"), "")
                        }
                        val selectedMachineLabel = remember(selectedWorkspaceName, selectedNodeId, selectedWorkspaceId, selectedModel, nodes, selectedBackend, missionDeviceLabel) {
                            val isCloudService = selectedBackend in setOf("cursor_cloud", "grok_bot", "hermes")
                            when {
                                isCloudService -> null
                                missionDeviceLabel != null -> missionDeviceLabel
                                !selectedWorkspaceName.isNullOrEmpty() -> selectedWorkspaceName
                                OrbSideSystem.shouldUseDirectPhoneMode(selectedModel, selectedNodeId, selectedWorkspaceId, isCloudService) -> "Phone (:8090)"
                                OrbManagedMachines.isAutoManagedTarget(selectedNodeId) ->
                                    OrbManagedMachines.autoManagedLabel(selectedNodeId)
                                selectedNodeId == OrbSideSystem.LOCAL_NODE_ID -> OrbSideSystem.LOCAL_LABEL
                                selectedNodeId.isNotEmpty() && selectedNodeId != "core" -> {
                                    val found = nodes.firstOrNull { (it.str("id") ?: it.id) == selectedNodeId }
                                    found?.str("display_name", "name", "id") ?: selectedNodeId
                                }
                                selectedNodeId == "core" -> "Core"
                                else -> null
                            }
                        }
                        Row(
                            modifier = Modifier
                                .clip(RoundedCornerShape(OrbStyle.controlRadius))
                                .orbPressClickable(enabled = !pendingSend && !isParticipant) { onOpenAgentPicker() }
                                .heightIn(min = 44.dp)
                                .padding(horizontal = 8.dp),
                            verticalAlignment = Alignment.CenterVertically,
                            horizontalArrangement = Arrangement.spacedBy(5.dp)
                        ) {
                            OrbSfIcons.CpuIcon(
                                color = OrbStyle.textSecondary,
                                size = 13.dp
                            )
                            Text(
                                text = buildString {
                                    append(OrbAgentCatalog.backendLabel(selectedBackend.ifEmpty { "Agent" }, backends))
                                    if (selectedModel.isNotEmpty()) {
                                        append(" · ")
                                        append(selectedModel.substringAfterLast('/'))
                                    }
                                    if (!selectedMachineLabel.isNullOrEmpty()) {
                                        append(" · ")
                                        append(selectedMachineLabel)
                                    }
                                },
                                color = OrbStyle.textSecondary,
                                fontSize = 12.sp,
                                fontWeight = FontWeight.Medium,
                                maxLines = 1,
                                overflow = TextOverflow.Ellipsis,
                                modifier = Modifier.weight(1f, fill = false)
                            )
                            if (!isParticipant) {
                                Icon(
                                    imageVector = Icons.Default.ExpandMore,
                                    contentDescription = null,
                                    tint = OrbStyle.textMuted,
                                    modifier = Modifier.size(13.dp)
                                )
                            }
                        }
                    }

                    // Microphone dictation button
                    Box {
                        Box(
                            modifier = Modifier
                                .size(44.dp)
                                .combinedClickable(
                                    enabled = !pendingSend,
                                    onClick = onLaunchSpeech,
                                    onLongClick = { showDictationLanguages = true }
                                )
                                .padding(7.dp)
                                .clip(CircleShape)
                                .background(OrbStyle.card)
                                .border(1.dp, OrbStyle.border, CircleShape),
                            contentAlignment = Alignment.Center
                        ) {
                            Icon(
                                imageVector = Icons.Default.Mic,
                                contentDescription = "Dictate message (hold to choose language: ${OrbDictationSettings.name(OrbDictationSettings.resolve())})",
                                tint = OrbStyle.textSecondary,
                                modifier = Modifier.size(16.dp)
                            )
                        }
                        DropdownMenu(
                            expanded = showDictationLanguages,
                            onDismissRequest = { showDictationLanguages = false },
                            containerColor = OrbStyle.elevated
                        ) {
                            val current = OrbDictationSettings.stored
                            DropdownMenuItem(
                                text = {
                                    Text(
                                        "Device language (${OrbDictationSettings.name(OrbDictationSettings.deviceLanguage)})",
                                        color = Color.White
                                    )
                                },
                                trailingIcon = { if (current.isEmpty()) Icon(Icons.Default.Check, null, tint = Color.White) },
                                onClick = {
                                    OrbDictationSettings.update("")
                                    showDictationLanguages = false
                                }
                            )
                            OrbDictationSettings.languages.forEach { (code, label) ->
                                DropdownMenuItem(
                                    text = { Text(label, color = Color.White) },
                                    trailingIcon = { if (current == code) Icon(Icons.Default.Check, null, tint = Color.White) },
                                    onClick = {
                                        OrbDictationSettings.update(code)
                                        showDictationLanguages = false
                                    }
                                )
                            }
                        }
                    }

                    if ((isLive || remoteGoalPhase == "active") && missionId != null) {
                        Box(
                            modifier = Modifier
                                .size(44.dp)
                                .orbPressClickable(enabled = !isStopping) { onStopMission() }
                                .padding(7.dp)
                                .clip(CircleShape)
                                .background(OrbStyle.card)
                                .border(1.dp, OrbStyle.borderStrong, CircleShape),
                            contentAlignment = Alignment.Center
                        ) {
                            Icon(
                                imageVector = Icons.Default.Stop,
                                contentDescription = "Stop",
                                tint = Color.White,
                                modifier = Modifier.size(14.dp)
                            )
                        }
                    }

                    val canSend = nativeLaunchWarning == null && (inputText.trim().isNotEmpty() || pendingAttachments.isNotEmpty())
                    Box(
                        modifier = Modifier
                            .size(44.dp)
                            .orbPressClickable(enabled = canSend) { onSendTurn() }
                            .padding(7.dp)
                            .clip(CircleShape)
                            .background(if (canSend) Color.White else OrbStyle.card),
                        contentAlignment = Alignment.Center
                    ) {
                        Icon(
                            imageVector = Icons.Default.ArrowUpward,
                            contentDescription = "Send",
                            tint = if (canSend) Color.Black else OrbStyle.textMuted,
                            modifier = Modifier.size(16.dp)
                        )
                    }
                }
            }
        }
    }
}

/** A closed picker cannot authorize new requests, even if the same source reopens. */
@Composable
internal fun rememberTransferOwner(
    visible: Boolean, journal: OrbTransferJournal?, account: String, core: OrbCore
): () -> Boolean {
    if (!visible || journal == null) return { false }
    val attached = remember(journal) { AtomicBoolean(true) }
    DisposableEffect(attached) { onDispose { attached.set(false) } }
    return { attached.get() && account == core.accountKey }
}

@Composable
private fun OrbConversationAgentSheetHost(
    showAgentPicker: Boolean,
    initialHandoffBackend: String?,
    core: OrbCore,
    scope: kotlinx.coroutines.CoroutineScope,
    missionId: String?,
    currentMission: OrbRow?,
    onMissionChanged: (OrbRow) -> Unit,
    backends: List<OrbRow>,
    backendModels: OrbDict,
    workspaces: List<OrbRow>,
    nodes: List<OrbRow>,
    managedCatalog: ManagedMachinesResponse?,
    providers: List<OrbRow>,
    repositories: List<OrbRow>,
    cloudState: OrbCloudComposerState,
    selectedBackend: String,
    onSelectBackend: (String) -> Unit,
    selectedModel: String,
    onSelectModel: (String) -> Unit,
    selectedPermissionMode: OrbClaudePermissionMode,
    onSelectPermissionMode: (OrbClaudePermissionMode) -> Unit,
    selectedWorktreeMode: OrbWorktreeLaunchMode,
    onSelectWorktreeMode: (OrbWorktreeLaunchMode) -> Unit,
    selectedCyber: OrbCyberMode,
    onSelectCyberMode: (OrbCyberMode) -> Unit,
    cyberSelection: OrbCyberSelection?,
    onCyberSelectionChanged: (OrbCyberSelection?) -> Unit,
    cyberLoading: Boolean,
    selectedWorkspaceId: String,
    onSelectWorkspaceId: (String) -> Unit,
    selectedNodeId: String,
    onSelectNodeId: (String, Boolean) -> Unit,
    selectedAccount: String,
    onSelectAccount: (String) -> Unit,
    selectedRepo: String,
    onSelectRepo: (String) -> Unit,
    selectedGitRef: String,
    onSelectGitRef: (String) -> Unit,
    selectedConfigProfile: String,
    onSelectConfigProfile: (String) -> Unit,
    isAdmin: Boolean,
    isCloudMission: Boolean,
    isCloudComposer: Boolean,
    hasHistoryTurns: Boolean,
    inputText: String,
    composeMode: OrbComposeMode,
    isSending: Boolean,
    onIsSendingChanged: (Boolean) -> Boolean,
    errorMessage: String?,
    onErrorMessageChanged: (String?) -> Unit,
    onUserExplicitlyPickedAgent: () -> Unit,
    onPersistMissionModel: (String) -> Unit,
    onDismiss: () -> Unit
) {
    val endpoint by core.baseURLFlow.collectAsState()
    val bearer by core.accountTokenFlow.collectAsState()
    val account = remember(endpoint, bearer) { inboxAccountScope(endpoint.trim(), bearer) }
    val root = LocalContext.current.noBackupFilesDir
    val journal = remember(missionId, account) { missionId?.let { OrbTransferJournal(root, account, it) } }
    val transferKey = remember(journal) { UUID.randomUUID().toString() }
    // Cloud continuations do not archive the original or claim supersession.
    var transferRequest by remember(journal) { mutableStateOf<OrbDict?>(null) }
    var receipt by remember(journal) { mutableStateOf<OrbTransferReceipt?>(null) }
    val active = rememberTransferOwner(showAgentPicker, journal, account, core)
    if (!showAgentPicker) return

    val activeCloudProvider = OrbAdminFormatting.normalizeCloudProvider(
        currentMission?.str("backend", "harness", "backend_id"),
        currentMission?.dict("cloud")
    )
    val isCloudHandoffSheet = activeCloudProvider != null
    var loading by remember(journal) { mutableStateOf(journal != null && !isCloudHandoffSheet) }
    var loadFailed by remember(journal, isCloudHandoffSheet) { mutableStateOf(false) }
    var corrupt by remember(journal, isCloudHandoffSheet) { mutableStateOf<OrbTransferJournal.Corrupt?>(null) }
    var earlierFork by remember(journal, isCloudHandoffSheet) { mutableStateOf(false) }
    LaunchedEffect(journal, isCloudHandoffSheet) {
        if (journal != null && !isCloudHandoffSheet) {
            try {
                receipt = journal.load()
                loadFailed = false
            } catch (e: CancellationException) { throw e }
            catch (e: OrbTransferJournal.Corrupt) {
                receipt = null
                corrupt = e
            } catch (_: Exception) {
                receipt = null
                loadFailed = true
                onErrorMessageChanged("Could not read the pending transfer. Reopen the agent picker to retry.")
            } finally { loading = false }
        }
    }
    // Offline: keep the saved request and its retry.
    LaunchedEffect(journal, isCloudHandoffSheet, loading) {
        val stored = receipt
        if (journal == null || isCloudHandoffSheet || loading || isSending || stored == null) return@LaunchedEffect
        try {
            val created = journal.releaseAbandoned(stored) { id, _, _ ->
                OrbJSON.dict(core.request("/api/control/missions/${core.encodeComponent(id)}",
                    explicitBaseURL = endpoint, explicitToken = bearer, stillCurrent = active))
                    ?: throw OrbError("Transfer response unavailable.")
            }
            if (created != null && active()) {
                earlierFork = created
                receipt = null
            }
        } catch (e: CancellationException) { throw e }
        catch (_: Exception) {}
    }
    // Inspecting a target must not change the original conversation's harness.
    val original = activeCloudProvider ?: selectedBackend
    var handoffBackend by remember(journal, original, initialHandoffBackend) {
        mutableStateOf(initialHandoffBackend ?: original)
    }
    var handoffModel by remember(journal, original, initialHandoffBackend) { mutableStateOf("") }
    val saved = receipt?.takeUnless { isCloudHandoffSheet }
    val unreadable = corrupt
    val effectiveBackend = saved?.backend ?: if (currentMission != null) handoffBackend else selectedBackend
    val effectiveModel = saved?.model ?: if (currentMission != null && handoffBackend != original) handoffModel else selectedModel
    val obsolete = saved?.takeUnless { it.retry }
    val reviewAction = when {
        unreadable != null -> "Set aside unreadable transfer"
        obsolete != null -> "Dismiss this transfer"
        else -> null
    }
    val preview = if (unreadable != null) {
        "The saved transfer is unreadable. Check for an existing fork before starting another. " +
            "Setting this record aside keeps a local copy and does not change either conversation."
    } else saved?.let {
        when (it.stage) {
            OrbTransferReceipt.Stage.Stopping -> "Stopping the original agent before transfer…"
            OrbTransferReceipt.Stage.WaitingForExit -> "Waiting for the original job to finish stopping…"
            OrbTransferReceipt.Stage.Prepared -> "Checking the fork for ${it.backend}…"
            OrbTransferReceipt.Stage.Starting -> "Starting ${it.backend} · ${it.id}. The original is still open."
            OrbTransferReceipt.Stage.Archiving -> "${it.backend} is ready · ${it.id}. Waiting for transfer confirmation."
            OrbTransferReceipt.Stage.Failed -> "Startup failed · ${it.id}. Review the existing fork before choosing another target."
            OrbTransferReceipt.Stage.Refused -> "Core refused this transfer. Check the original and fork ID ${it.id} before dismissing."
            OrbTransferReceipt.Stage.Changed -> "The source or destination changed. Check fork ${it.id} before continuing."
        }
    }
    val canCloudHandoff = isCloudHandoffSheet && OrbKernel.cloudHandoffStep(
        sourceIsCloud = true,
        isSideQuestion = false,
        targetIsNative = effectiveBackend !in setOf("cursor_cloud", "grok_bot", "hermes") && !effectiveBackend.startsWith("cloud_"),
        hasHistoryTurns = hasHistoryTurns,
        targetPlacementValid = true
    ) == OrbKernel.CloudHandoffStepResult.ALLOW_HANDOFF

    OrbAgentPickerSheet(
        backends = backends,
        backendModels = cloudState.effectiveBackendModels(backendModels),
        workspaces = workspaces,
        nodes = nodes,
        managedCatalog = managedCatalog,
        providers = providers,
        repositories = repositories,
        selectedBackend = effectiveBackend,
        onSelectBackend = { picked ->
            if (currentMission != null) {
                if (picked != handoffBackend) {
                    handoffBackend = picked
                    handoffModel = ""
                }
            } else {
                onUserExplicitlyPickedAgent()
                if (picked != selectedBackend) {
                    onSelectModel("")
                    cloudState.selectedCloudEffort = ""
                }
                onSelectBackend(picked)
            }
        },
        selectedModel = effectiveModel,
        onSelectModel = { picked ->
            if (currentMission != null && handoffBackend != original) {
                handoffModel = picked
            } else {
                onSelectModel(picked)
                if (effectiveBackend == "hermes" || isCloudMission) cloudState.userEditedSelection = true
            }
        },
        effortChoices = when {
            effectiveBackend == "hermes" -> cloudState.hermesEffortChoices
            OrbSideSystem.isLocalNpuModel(effectiveModel) -> listOf(
                OrbAgentCatalog.ModelChoice("none", "Fast (no <think>)"),
                OrbAgentCatalog.ModelChoice("low", "Low"),
                OrbAgentCatalog.ModelChoice("medium", "Medium"),
                OrbAgentCatalog.ModelChoice("high", "High")
            )
            else -> emptyList()
        },
        selectedEffort = cloudState.selectedCloudEffort,
        onSelectEffort = { picked ->
            cloudState.selectedCloudEffort = picked
            cloudState.userEditedSelection = true
        },
        permissionMode = selectedPermissionMode,
        showClaudePermissions = !isCloudHandoffSheet && effectiveBackend == "claudecode",
        onSelectPermissionMode = { mode ->
            onSelectPermissionMode(mode)
            val mid = currentMission?.id
            if (mid != null && !isCloudMission) {
                scope.launch {
                    runCatching {
                        core.request(
                            "/api/control/missions/${core.encodeComponent(mid)}/permission-mode",
                            method = "POST",
                            body = mapOf("permission_mode" to mode.wire)
                        )
                    }
                }
            }
        },
        worktreeMode = selectedWorktreeMode,
        showWorktreeMode = currentMission == null && !isCloudComposer,
        onSelectWorktreeMode = onSelectWorktreeMode,
        cyberMode = selectedCyber,
        showCyber = !isCloudHandoffSheet && OrbCyberAccess.nativeCodex(effectiveBackend, currentMission?.dict("cloud")),
        cyberSummary = if (currentMission == null) "Uses the account’s default access unless explicitly selected." else
            cyberSelection?.summary ?: "Cyber: unavailable",
        cyberEnabled = !cyberLoading && (currentMission == null || cyberSelection != null),
        cyberRemote = currentMission?.let { OrbCyberAccess.remote(it) } ?: (selectedWorkspaceId.isEmpty() &&
            selectedNodeId.isNotEmpty() && selectedNodeId != "core"),
        onSelectCyber = { mode ->
            if (!isSending && onIsSendingChanged(true)) {
                val mission = currentMission
                val model = effectiveModel
                val prompt = composeMode.wrapPrompt(inputText)
                val remote = mission?.let { OrbCyberAccess.remote(it) } ?: (selectedWorkspaceId.isEmpty() &&
                    selectedNodeId.isNotEmpty() && selectedNodeId != "core")
                scope.launch {
                    try {
                        if (prompt.trim().equals("/goal", ignoreCase = true))
                            throw OrbError(OrbCyberAccess.EMPTY_GOAL)
                        OrbCyberAccess.requireSupport(model, mode, remote,
                            OrbCyberAccess.nativeGoal(effectiveBackend, prompt)) { path ->
                            OrbJSON.dict(core.request(path)) ?: emptyMap()
                        }
                        if (mission == null) onSelectCyberMode(mode)
                        else {
                            val patchBody = mutableMapOf<String, Any?>("mode" to mode.wire)
                            cyberSelection?.revision?.takeIf { it.isNotEmpty() }?.let { patchBody["expected_revision"] = it }
                            val value = OrbJSON.dict(core.request("/api/control/missions/${core.encodeComponent(mission.id)}/cyber",
                                method = "PATCH", body = patchBody)) ?: throw OrbError("Cyber settings unavailable")
                            val parsed = OrbCyberSelection.parse(value)
                            onCyberSelectionChanged(parsed)
                            onSelectCyberMode(parsed.mode)
                        }
                    } catch (e: Exception) { onErrorMessageChanged(OrbCyberAccess.error(e)) }
                    finally { onIsSendingChanged(false) }
                }
            }
        },
        selectedWorkspaceId = selectedWorkspaceId,
        onSelectWorkspaceId = onSelectWorkspaceId,
        selectedNodeId = selectedNodeId,
        onSelectNodeId = onSelectNodeId,
        selectedAccount = selectedAccount,
        onSelectAccount = onSelectAccount,
        selectedRepo = selectedRepo,
        onSelectRepo = onSelectRepo,
        selectedGitRef = selectedGitRef,
        onSelectGitRef = onSelectGitRef,
        selectedConfigProfile = selectedConfigProfile,
        onSelectConfigProfile = onSelectConfigProfile,
        existing = currentMission != null,
        activeCloudBackend = activeCloudProvider,
        isAdmin = isAdmin,
        cloudHandoff = isCloudHandoffSheet,
        locked = isSending || transferRequest != null || saved != null || unreadable != null || loading || loadFailed,
        reviewAction = reviewAction,
        transferUnavailable = loadFailed,
        busy = isSending || loading,
        transferError = listOfNotNull(preview, errorMessage,
            "An earlier transfer already opened another conversation. You can find it in your list.".takeIf { earlierFork && saved == null }
        ).joinToString("\n"),
        onTransfer = if (currentMission != null && (!isCloudHandoffSheet || canCloudHandoff)) ({
            val targetBackend = if (effectiveBackend in setOf("cursor_cloud", "grok_bot", "hermes") || effectiveBackend.startsWith("cloud_")) {
                backends.firstOrNull()?.str("id", "slug") ?: "claudecode"
            } else {
                effectiveBackend
            }
            val targetModel = effectiveModel
            if (!isSending && !loading && !loadFailed && (reviewAction != null || targetBackend.isNotEmpty()) && onIsSendingChanged(true)) {
                onErrorMessageChanged(null)
                val source = currentMission.id
                val server = endpoint
                val token = bearer
                scope.launch {
                    try {
                        if (!active() || journal == null || missionId != source) throw OrbError("Conversation changed.")
                        val request: TransferRequest = { id, suffix, body ->
                            if (!active()) throw OrbError("Conversation changed.")
                            val headers = (body?.get("idempotency_key") as? String)
                                ?.let { mapOf("Idempotency-Key" to it) }.orEmpty()
                            val result = core.request("/api/control/missions/${core.encodeComponent(id)}$suffix",
                                method = if (body == null) "GET" else "POST", body = body, headers = headers,
                                explicitBaseURL = server, explicitToken = token, stillCurrent = active)
                            if (body == null && !active()) throw OrbRequestSuperseded()
                            OrbJSON.dict(result) ?: throw OrbError("Transfer response unavailable. Retry to recover it.")
                        }
                        if (unreadable != null || obsolete != null) {
                            if (unreadable != null) journal.setAside(unreadable)
                            else journal.dismiss(checkNotNull(obsolete), request)
                            if (active()) {
                                receipt = null
                                onDismiss()
                                core.refreshMissionsQuietly()
                            }
                            return@launch
                        }
                        OrbCyberAccess.requireInherited(core, source, targetBackend, targetModel, "")
                        val next = if (isCloudHandoffSheet) {
                            if (transferRequest == null) {
                                transferRequest = buildMap {
                                    put("backend", targetBackend)
                                    put("model_override", targetModel)
                                    put("idempotency_key", transferKey)
                                    if (selectedNodeId.isNotEmpty() && selectedNodeId != "core") put("remote_node_id", selectedNodeId)
                                    if (selectedWorkspaceId.isNotEmpty()) put("workspace_id", selectedWorkspaceId)
                                }
                            }
                            val fork = request(source, "/fork", transferRequest)
                            val id = fork["id"] as? String
                            if (id.isNullOrBlank() || id == source || fork["forked_from"] != source)
                                throw OrbError("Cloud continuation not confirmed.")
                            OrbRow(id, fork)
                        } else journal.transfer(targetBackend, targetModel, request) { if (active()) receipt = it }
                        if (!active()) return@launch
                        onDismiss()
                        onMissionChanged(next)
                        core.refreshMissionsQuietly()
                    } catch (e: CancellationException) { throw e }
                    catch (e: Exception) {
                        if (!active()) return@launch
                        val refusal = (e as? OrbError)?.let { OrbHarnessTransfer.transferArchiveRefusal(it.status, it.body) }
                        onErrorMessageChanged(refusal ?: e.message ?: "Transfer failed. Retry.")
                        core.refreshMissionsQuietly()
                    } finally { onIsSendingChanged(false) }
                }
            }
        }) else null,
        onDismiss = {
            if (!isSending) {
                onDismiss()
                if (receipt == null && !loading && !loadFailed && unreadable == null && handoffBackend == original) currentMission?.id?.let { onPersistMissionModel(it) }
            }
        }
    )
}

@Composable
private fun OrbConversationAuxiliaryOverlays(
    core: OrbCore,
    scope: kotlinx.coroutines.CoroutineScope,
    missionId: String?,
    title: String,
    isParticipant: Boolean,
    fileScope: OrbFileScope,
    selectedWorkspaceId: String,
    sideAgentSession: OrbSideAgentSession?,
    onOpenSideAgent: (OrbRow) -> Unit,
    onDismissSideAgent: () -> Unit,
    commandBanner: String?,
    onClearCommandBanner: () -> Unit,
    fileRef: OrbFileRef?,
    onDismissFileRef: () -> Unit,
    showFiles: Boolean,
    onDismissFiles: () -> Unit,
    showChanges: Boolean,
    onRestoredChanges: () -> Unit,
    onDismissChanges: () -> Unit,
    showShareDialog: Boolean,
    onDismissShareDialog: () -> Unit,
    showMissionSettingsDialog: Boolean,
    onDismissMissionSettingsDialog: () -> Unit,
    showRenameDialog: Boolean,
    renameDraft: String,
    onRenameDraftChange: (String) -> Unit,
    onDismissRenameDialog: () -> Unit,
    onRenamedTitle: (String) -> Unit,
    onErrorMessageChanged: (String?) -> Unit,
    previewFilePath: String?,
    onDismissPreviewFile: () -> Unit
) {
    // Full-screen /btw tab renders directly inside OrbConversationPage's root Box above.

    commandBanner?.let { msg ->
        LaunchedEffect(msg) {
            delay(2500)
            onClearCommandBanner()
        }
    }

    fileRef?.let { ref ->
        OrbFileViewerSheet(core = core, ref = ref, scope = fileScope, onDismiss = onDismissFileRef)
    }
    if (showFiles) {
        OrbFilesSheet(core = core, scope = fileScope, onDismiss = onDismissFiles)
    }
    if (showChanges && missionId != null) {
        OrbChangesSheet(
            core = core,
            missionId = missionId,
            onRestored = onRestoredChanges,
            onDismiss = onDismissChanges
        )
    }

    if (showShareDialog && missionId != null) {
        OrbShareMissionDialog(
            core = core,
            missionId = missionId,
            title = title,
            onDismiss = onDismissShareDialog
        )
    }

    if (showMissionSettingsDialog && missionId != null) {
        OrbMissionSettingsDialog(
            core = core,
            missionId = missionId,
            title = title,
            readOnly = isParticipant,
            onDismiss = onDismissMissionSettingsDialog
        )
    }

    if (showRenameDialog && missionId != null) {
        OrbRenameConversationDialog(
            draft = renameDraft,
            onDraftChange = onRenameDraftChange,
            onDismiss = onDismissRenameDialog,
            onSave = { next ->
                onDismissRenameDialog()
                if (next.isNotEmpty()) {
                    scope.launch {
                        orbTry(OrbLog.Category.Network, "/api/control/missions") {
                            core.request(
                                path = "/api/control/missions/${core.encodeComponent(missionId)}/title",
                                method = "POST",
                                body = mapOf("title" to next)
                            )
                            onRenamedTitle(next)
                            core.refreshMissionsQuietly()
                        }.onFailure { onErrorMessageChanged(it.message ?: "Couldn’t rename the conversation.") }
                    }
                }
            }
        )
    }

    previewFilePath?.let { path ->
        OrbPreviewSheet(
            core = core,
            path = path,
            workspaceId = selectedWorkspaceId.takeIf { it.isNotEmpty() },
            onDismiss = onDismissPreviewFile
        )
    }
}

/** Pure harness and model catalog projection for Android's agent picker; unit-tested. */
object OrbAgentCatalog {
    private val fallbackNames = mapOf(
        "claudecode" to "Claude Code",
        "codex" to "Codex",
        "grok" to "Grok",
        "pi" to "Pi",
        "opencode" to "OpenCode",
        "antigravity" to "Antigravity CLI",
        "vibe" to "Mistral Vibe",
        "hermes" to "Hermes",
        "cursor_cloud" to "Cursor Cloud",
        "grok_bot" to "Grok Bot",
    )

    data class ModelChoice(val value: String, val label: String)

    fun backendOptions(
        backends: List<OrbRow>,
        existing: Boolean,
        activeCloudBackend: String? = null
    ): List<String> {
        val fromServer = backends
            .mapNotNull { it.str("id", "slug", "name") }
            .filter { it != "gemini" }
        if (!existing) return (fromServer + listOf("hermes", "cursor_cloud", "grok_bot")).distinct()
        return if (!activeCloudBackend.isNullOrEmpty()) {
            (listOf(activeCloudBackend) + fromServer).distinct()
        } else {
            fromServer.distinct()
        }
    }

    fun backendLabel(id: String, backends: List<OrbRow>): String =
        fallbackNames[id]
            ?: backends.firstOrNull { (it.str("id", "slug") ?: it.id) == id }?.str("name")
            ?: id

    fun modelsForBackend(backend: String, backendModels: OrbDict): List<ModelChoice> {
        val raw = backendModels["backends"]?.let { OrbJSON.dict(it) } ?: backendModels
        return OrbJSON.dictList(raw[backend]).mapNotNull { item ->
            val value = OrbJSON.str(item, "value", "id") ?: return@mapNotNull null
            val label = OrbJSON.str(item, "label", "displayName", "name") ?: value
            ModelChoice(value = value, label = label)
        }
    }
}

@OptIn(ExperimentalMaterial3Api::class)
@Composable
fun OrbAgentPickerSheet(
    backends: List<OrbRow>,
    backendModels: OrbDict = emptyMap(),
    workspaces: List<OrbRow>,
    nodes: List<OrbRow> = emptyList(),
    managedCatalog: ManagedMachinesResponse? = null,
    providers: List<OrbRow>,
    repositories: List<OrbRow>,
    selectedBackend: String,
    onSelectBackend: (String) -> Unit,
    selectedModel: String,
    onSelectModel: (String) -> Unit,
    effortChoices: List<OrbAgentCatalog.ModelChoice> = emptyList(),
    selectedEffort: String = "",
    onSelectEffort: (String) -> Unit = {},
    permissionMode: OrbClaudePermissionMode = OrbClaudePermissionMode.BypassPermissions,
    showClaudePermissions: Boolean = false,
    onSelectPermissionMode: (OrbClaudePermissionMode) -> Unit = {},
    worktreeMode: OrbWorktreeLaunchMode = OrbWorktreeLaunchMode.Auto,
    showWorktreeMode: Boolean = false,
    onSelectWorktreeMode: (OrbWorktreeLaunchMode) -> Unit = {},
    cyberMode: OrbCyberMode = OrbCyberMode.Automatic,
    showCyber: Boolean = false,
    cyberRemote: Boolean = false,
    cyberSummary: String = "",
    cyberEnabled: Boolean = true,
    onSelectCyber: (OrbCyberMode) -> Unit = {},
    selectedWorkspaceId: String,
    onSelectWorkspaceId: (String) -> Unit,
    selectedNodeId: String = "",
    onSelectNodeId: (String, Boolean) -> Unit = { _, _ -> },
    selectedAccount: String,
    onSelectAccount: (String) -> Unit,
    selectedRepo: String,
    onSelectRepo: (String) -> Unit,
    selectedGitRef: String,
    onSelectGitRef: (String) -> Unit,
    selectedConfigProfile: String,
    onSelectConfigProfile: (String) -> Unit,
    existing: Boolean = false,
    activeCloudBackend: String? = null,
    isAdmin: Boolean = true,
    cloudHandoff: Boolean = false,
    locked: Boolean = false,
    busy: Boolean = false,
    transferError: String? = null,
    reviewAction: String? = null,
    transferUnavailable: Boolean = false,
    onTransfer: (() -> Unit)? = null,
    onDismiss: () -> Unit
) {
    val sheetState = rememberModalBottomSheetState(skipPartiallyExpanded = true, confirmValueChange = { !busy || it != androidx.compose.material3.SheetValue.Hidden })
    val isCloudService = selectedBackend in setOf("cursor_cloud", "grok_bot", "hermes")

    val backendOptions = remember(backends, existing, cloudHandoff, activeCloudBackend) {
        OrbAgentCatalog.backendOptions(backends, existing || cloudHandoff, activeCloudBackend)
    }
    val modelChoices = remember(selectedBackend, backendModels) {
        OrbAgentCatalog.modelsForBackend(selectedBackend, backendModels)
    }
    var workspaceQuery by remember { mutableStateOf("") }
    val managedOwners = remember(managedCatalog) {
        OrbManagedMachines.ownerByNodeId(managedCatalog?.machines.orEmpty())
    }
    val usableCloudProviders = remember(managedCatalog) {
        OrbManagedMachines.usableProviders(managedCatalog)
    }
    var expandedCloudProvider by remember {
        mutableStateOf(OrbManagedMachines.parseAutoManagedTarget(selectedNodeId)?.provider)
    }
    var pending24hPick by remember { mutableStateOf<Pair<ManagedProviderInfo, ManagedSize>?>(null) }

    val sortedNodes = remember(nodes, isAdmin) {
        OrbComputePlacement.sortedComputeNodes(nodes, includeAdminNodes = isAdmin)
    }
    val filteredNodes = remember(sortedNodes, workspaceQuery) {
        val q = workspaceQuery.trim().lowercase()
        if (q.isEmpty()) {
            sortedNodes
        } else {
            sortedNodes.filter { node ->
                val nid = (node.str("id") ?: node.id).lowercase()
                val nName = (node.str("display_name", "name") ?: nid).lowercase()
                val nStatus = (node.str("status") ?: "online").lowercase()
                nid.contains(q) || nName.contains(q) || nStatus.contains(q) || "remote".contains(q)
            }
        }
    }
    val staticFilteredNodes = remember(filteredNodes) {
        filteredNodes.filter { !OrbManagedMachines.isManagedNode(it) }
    }
    val userManagedNodes = remember(filteredNodes, managedOwners) {
        filteredNodes.filter { OrbManagedMachines.isUserManagedNode(it, managedOwners) }
    }
    val agentManagedNodes = remember(filteredNodes, managedOwners) {
        filteredNodes.filter { OrbManagedMachines.isAgentSpawnedManagedNode(it, managedOwners) }
    }
    var agentVmsExpanded by remember {
        mutableStateOf(
            nodes.any {
                (it.str("id") ?: it.id) == selectedNodeId &&
                    OrbManagedMachines.isAgentSpawnedManagedNode(it, managedOwners)
            }
        )
    }
    val showCoreRow = remember(sortedNodes, usableCloudProviders, workspaceQuery, isAdmin) {
        if (!isAdmin) return@remember false
        val q = workspaceQuery.trim().lowercase()
        (sortedNodes.isNotEmpty() || usableCloudProviders.isNotEmpty()) &&
            (q.isEmpty() || "core".contains(q) || "host".contains(q))
    }
    val filteredWorkspaces = remember(workspaces, workspaceQuery, selectedWorkspaceId) {
        val q = workspaceQuery.trim().lowercase()
        val matching = if (q.isEmpty()) {
            workspaces
        } else {
            workspaces.filter { ws ->
                val wName = (ws.str("name", "title", "slug") ?: ws.id).lowercase()
                val wType = (ws.str("workspace_type", "type") ?: "host").lowercase()
                wName.contains(q) || wType.contains(q)
            }
        }
        if (selectedWorkspaceId.isEmpty() || q.isNotEmpty()) {
            matching
        } else {
            val selectedFirst = matching.filter { (it.str("id") ?: it.id) == selectedWorkspaceId }
            val others = matching.filterNot { (it.str("id") ?: it.id) == selectedWorkspaceId }
            selectedFirst + others
        }
    }

    var activeSubPage by remember { mutableStateOf<String?>(null) }
    val pickerContext = LocalContext.current
    val sideSystemAvailable = remember(pickerContext) { OrbSideSystem.isInstalled(pickerContext) }
    var directLinferReachable by remember { mutableStateOf(false) }
    LaunchedEffect(Unit) {
        directLinferReachable = OrbSideSystem.isDirectLinferReachable()
    }
    val showLocalSideSystemRow = sideSystemAvailable && (workspaceQuery.isBlank() ||
        "local computer nixos sidesystem phone".contains(workspaceQuery.trim(), ignoreCase = true))
    val isDirectPhoneActive = OrbSideSystem.shouldUseDirectPhoneMode(
        selectedModel = selectedModel,
        selectedNodeId = selectedNodeId,
        selectedWorkspaceId = selectedWorkspaceId,
        isCloudService = isCloudService
    )
    val selectedMachineLabel = when {
        selectedNodeId == OrbSideSystem.LOCAL_NODE_ID -> OrbSideSystem.LOCAL_LABEL
        isDirectPhoneActive -> OrbSideSystem.DIRECT_PHONE_LABEL
        selectedWorkspaceId.isNotEmpty() -> workspaces.firstOrNull { (it.str("id") ?: it.id) == selectedWorkspaceId }?.str("name") ?: selectedWorkspaceId
        selectedNodeId.isEmpty() || selectedNodeId == "core" -> "Orb Core"
        else -> selectedNodeId
    }
    fun deviceIconFor(label: String): ImageVector {
        val h = label.lowercase()
        return when {
            listOf("razr", "phone", "sidesystem", "android").any { it in h } -> Icons.Default.PhoneAndroid
            listOf("m2air", "mac", "laptop").any { it in h } -> Icons.Default.Laptop
            else -> Icons.Default.Dns
        }
    }
    val selectedModelLabel = when {
        selectedModel == OrbSideSystem.LEGACY_BONSAI_MODEL -> OrbSideSystem.LEGACY_BONSAI_LABEL
        OrbSideSystem.isLocalNpuModel(selectedModel) -> OrbSideSystem.DEFAULT_LOCAL_NPU_LABEL
        selectedModel.isBlank() -> "Service default"
        else -> modelChoices.firstOrNull { it.value == selectedModel }?.label ?: selectedModel
    }

    androidx.compose.ui.window.Dialog(
        onDismissRequest = { if (activeSubPage != null) activeSubPage = null else onDismiss() },
        properties = androidx.compose.ui.window.DialogProperties(
            usePlatformDefaultWidth = false,
            decorFitsSystemWindows = true
        )
    ) {
        Column(
            modifier = Modifier
                .fillMaxSize()
                .background(OrbStyle.background)
                .navigationBarsPadding()
                .imePadding()
        ) {
            // Sticky full-page top bar
            Row(
                modifier = Modifier
                    .fillMaxWidth()
                    .padding(horizontal = 16.dp, vertical = 12.dp),
                verticalAlignment = Alignment.CenterVertically
            ) {
                if (activeSubPage != null) {
                    Row(
                        modifier = Modifier
                            .clip(CircleShape)
                            .orbPressClickable { activeSubPage = null }
                            .padding(horizontal = 6.dp, vertical = 6.dp),
                        verticalAlignment = Alignment.CenterVertically,
                        horizontalArrangement = Arrangement.spacedBy(4.dp)
                    ) {
                        Icon(
                            imageVector = Icons.AutoMirrored.Filled.ArrowBack,
                            contentDescription = "Back",
                            tint = Color.White,
                            modifier = Modifier.size(18.dp)
                        )
                        Text("Back", color = Color.White, fontSize = 15.sp, fontWeight = FontWeight.Medium)
                    }
                } else {
                    Text(
                        text = "Cancel",
                        color = OrbStyle.textSecondary,
                        fontSize = 15.sp,
                        modifier = Modifier
                            .clip(CircleShape)
                            .orbPressClickable { onDismiss() }
                            .padding(horizontal = 8.dp, vertical = 6.dp)
                    )
                }
                Text(
                    text = when (activeSubPage) {
                        "harness" -> "Harness"
                        "model" -> "Model"
                        "effort" -> "Reasoning Effort"
                        "machine" -> "Machine"
                        else -> "Agent Configuration"
                    },
                    color = Color.White,
                    fontSize = 17.sp,
                    fontWeight = FontWeight.SemiBold,
                    textAlign = androidx.compose.ui.text.style.TextAlign.Center,
                    modifier = Modifier.weight(1f)
                )
                Text(
                    text = "Done",
                    color = Color.Black,
                    fontSize = 14.sp,
                    fontWeight = FontWeight.SemiBold,
                    maxLines = 1,
                    softWrap = false,
                    modifier = Modifier
                        .clip(CircleShape)
                        .background(Color.White)
                        .orbPressClickable { onDismiss() }
                        .padding(horizontal = 14.dp, vertical = 6.dp)
                )
            }
            HorizontalDivider(color = OrbStyle.border, thickness = 1.dp)

            Column(
                modifier = Modifier
                    .weight(1f)
                    .fillMaxWidth()
                    .verticalScroll(rememberScrollState())
                    .padding(horizontal = 20.dp, vertical = 16.dp),
                verticalArrangement = Arrangement.spacedBy(18.dp)
            ) {
                if (activeSubPage == "harness") {
                    Column(
                        modifier = Modifier
                            .fillMaxWidth()
                            .clip(RoundedCornerShape(14.dp))
                            .background(OrbStyle.surface)
                            .border(1.dp, OrbStyle.border, RoundedCornerShape(14.dp))
                    ) {
                        backendOptions.forEachIndexed { idx, b ->
                            if (idx > 0) HorizontalDivider(color = OrbStyle.border, thickness = 1.dp)
                            val active = selectedBackend == b
                            Row(
                                modifier = Modifier
                                    .fillMaxWidth()
                                    .orbPressClickable {
                                        if (!locked) {
                                            onSelectBackend(b)
                                            activeSubPage = null
                                        }
                                    }
                                    .padding(horizontal = 16.dp, vertical = 14.dp),
                                verticalAlignment = Alignment.CenterVertically
                            ) {
                                Text(
                                    text = OrbAgentCatalog.backendLabel(b, backends),
                                    color = Color.White,
                                    fontSize = 15.sp,
                                    fontWeight = if (active) FontWeight.SemiBold else FontWeight.Normal,
                                    modifier = Modifier.weight(1f)
                                )
                                if (active) {
                                    Icon(Icons.Default.Check, contentDescription = null, tint = Color.White, modifier = Modifier.size(18.dp))
                                }
                            }
                        }
                    }
                } else if (activeSubPage == "model") {
                    val showBonsai = !isCloudService && (directLinferReachable || sideSystemAvailable || selectedBackend in setOf("opencode", "pi") || OrbSideSystem.isLocalNpuModel(selectedModel))
                    var modelQuery by remember(selectedBackend) { mutableStateOf("") }
                    val hasRoutingChains = showBonsai && modelChoices.any { it.label.startsWith("Routing — ") }
                    val trimmedModelQuery = modelQuery.trim()
                    val filteredModelChoices = remember(modelChoices, trimmedModelQuery, hasRoutingChains, selectedModel) {
                        if (trimmedModelQuery.isNotEmpty()) {
                            modelChoices.filter {
                                it.label.contains(trimmedModelQuery, ignoreCase = true) ||
                                    it.value.contains(trimmedModelQuery, ignoreCase = true)
                            }
                        } else if (hasRoutingChains) {
                            modelChoices.filter { it.label.startsWith("Routing — ") || it.value == selectedModel }
                        } else {
                            modelChoices
                        }
                    }
                    if (hasRoutingChains || modelChoices.size > 6) {
                        Row(
                            modifier = Modifier
                                .fillMaxWidth()
                                .clip(RoundedCornerShape(12.dp))
                                .background(OrbStyle.surface)
                                .border(1.dp, OrbStyle.border, RoundedCornerShape(12.dp))
                                .padding(horizontal = 12.dp, vertical = 10.dp),
                            verticalAlignment = Alignment.CenterVertically,
                            horizontalArrangement = Arrangement.spacedBy(8.dp)
                        ) {
                            Icon(Icons.Default.Search, contentDescription = null, tint = OrbStyle.textMuted, modifier = Modifier.size(16.dp))
                            Box(modifier = Modifier.weight(1f)) {
                                if (modelQuery.isEmpty()) Text("Search models…", color = OrbStyle.textMuted, fontSize = 14.sp)
                                BasicTextField(
                                    value = modelQuery,
                                    onValueChange = { modelQuery = it },
                                    textStyle = TextStyle(color = Color.White, fontSize = 14.sp),
                                    cursorBrush = SolidColor(Color.White),
                                    singleLine = true,
                                    modifier = Modifier.fillMaxWidth()
                                )
                            }
                        }
                    }
                    Column(
                        modifier = Modifier
                            .fillMaxWidth()
                            .clip(RoundedCornerShape(14.dp))
                            .background(OrbStyle.surface)
                            .border(1.dp, OrbStyle.border, RoundedCornerShape(14.dp))
                    ) {
                        val showLocalNpuRow = showBonsai && OrbSideSystem.matchesLocalNpuQuery(trimmedModelQuery)
                        val visibleChoices = filteredModelChoices.filterNot { OrbSideSystem.isLocalNpuModel(it.value) }
                        if (showLocalNpuRow) {
                            val active = OrbSideSystem.isLocalNpuModel(selectedModel)
                            Row(
                                modifier = Modifier
                                    .fillMaxWidth()
                                    .orbPressClickable {
                                        onSelectModel(OrbSideSystem.DEFAULT_LOCAL_NPU_MODEL)
                                        activeSubPage = null
                                    }
                                    .padding(horizontal = 16.dp, vertical = 14.dp),
                                verticalAlignment = Alignment.CenterVertically,
                                horizontalArrangement = Arrangement.spacedBy(10.dp)
                            ) {
                                Box(modifier = Modifier.size(9.dp).clip(CircleShape).background(Color(0xFF4ADE80)))
                                Column(modifier = Modifier.weight(1f)) {
                                    Text(OrbSideSystem.DEFAULT_LOCAL_NPU_LABEL, color = Color(0xFF4ADE80), fontSize = 15.sp, fontWeight = FontWeight.SemiBold)
                                    Text(OrbSideSystem.DEFAULT_LOCAL_NPU_SUBTITLE, color = OrbStyle.textMuted, fontSize = 12.sp)
                                }
                                if (active) {
                                    Icon(Icons.Default.Check, contentDescription = null, tint = Color(0xFF4ADE80), modifier = Modifier.size(18.dp))
                                }
                            }
                            if (trimmedModelQuery.isEmpty() || visibleChoices.isNotEmpty()) {
                                HorizontalDivider(color = OrbStyle.border, thickness = 1.dp)
                            }
                        }
                        if (trimmedModelQuery.isEmpty()) {
                            val defaultActive = selectedModel.isBlank()
                            Row(
                                modifier = Modifier
                                    .fillMaxWidth()
                                    .orbPressClickable {
                                        onSelectModel("")
                                        activeSubPage = null
                                    }
                                    .padding(horizontal = 16.dp, vertical = 14.dp),
                                verticalAlignment = Alignment.CenterVertically
                            ) {
                                Text("Service default", color = Color.White, fontSize = 15.sp, fontWeight = if (defaultActive) FontWeight.SemiBold else FontWeight.Normal, modifier = Modifier.weight(1f))
                                if (defaultActive) {
                                    Icon(Icons.Default.Check, contentDescription = null, tint = Color.White, modifier = Modifier.size(18.dp))
                                }
                            }
                        }
                        visibleChoices.forEachIndexed { idx, choice ->
                            if (trimmedModelQuery.isEmpty() || idx > 0) HorizontalDivider(color = OrbStyle.border, thickness = 1.dp)
                            val active = selectedModel == choice.value
                            Row(
                                modifier = Modifier
                                    .fillMaxWidth()
                                    .orbPressClickable {
                                        onSelectModel(choice.value)
                                        activeSubPage = null
                                    }
                                    .padding(horizontal = 16.dp, vertical = 14.dp),
                                verticalAlignment = Alignment.CenterVertically
                            ) {
                                Text(choice.label, color = Color.White, fontSize = 15.sp, fontWeight = if (active) FontWeight.SemiBold else FontWeight.Normal, modifier = Modifier.weight(1f))
                                if (active) {
                                    Icon(Icons.Default.Check, contentDescription = null, tint = Color.White, modifier = Modifier.size(18.dp))
                                }
                            }
                        }
                        if (!showLocalNpuRow && visibleChoices.isEmpty() && trimmedModelQuery.isNotEmpty()) {
                            Text("No results", color = OrbStyle.textMuted, fontSize = 14.sp, modifier = Modifier.padding(horizontal = 16.dp, vertical = 14.dp))
                        }
                    }
                } else if (activeSubPage == "effort") {
                    Column(
                        modifier = Modifier
                            .fillMaxWidth()
                            .clip(RoundedCornerShape(14.dp))
                            .background(OrbStyle.surface)
                            .border(1.dp, OrbStyle.border, RoundedCornerShape(14.dp))
                    ) {
                        val defaultActive = selectedEffort.isBlank()
                        Row(
                            modifier = Modifier
                                .fillMaxWidth()
                                .orbPressClickable {
                                    onSelectEffort("")
                                    activeSubPage = null
                                }
                                .padding(horizontal = 16.dp, vertical = 14.dp),
                            verticalAlignment = Alignment.CenterVertically
                        ) {
                            Text("Default", color = Color.White, fontSize = 15.sp, fontWeight = if (defaultActive) FontWeight.SemiBold else FontWeight.Normal, modifier = Modifier.weight(1f))
                            if (defaultActive) Icon(Icons.Default.Check, contentDescription = null, tint = Color.White, modifier = Modifier.size(18.dp))
                        }
                        effortChoices.forEach { choice ->
                            HorizontalDivider(color = OrbStyle.border, thickness = 1.dp)
                            val active = selectedEffort == choice.value
                            Row(
                                modifier = Modifier
                                    .fillMaxWidth()
                                    .orbPressClickable {
                                        onSelectEffort(choice.value)
                                        activeSubPage = null
                                    }
                                    .padding(horizontal = 16.dp, vertical = 14.dp),
                                verticalAlignment = Alignment.CenterVertically
                            ) {
                                Text(choice.label, color = Color.White, fontSize = 15.sp, fontWeight = if (active) FontWeight.SemiBold else FontWeight.Normal, modifier = Modifier.weight(1f))
                                if (active) Icon(Icons.Default.Check, contentDescription = null, tint = Color.White, modifier = Modifier.size(18.dp))
                            }
                        }
                    }
                } else if (activeSubPage == "machine") {
                    if ((sortedNodes.size + workspaces.size) > 6) {
                        Row(
                            modifier = Modifier
                                .fillMaxWidth()
                                .clip(RoundedCornerShape(12.dp))
                                .background(OrbStyle.surface)
                                .border(1.dp, OrbStyle.border, RoundedCornerShape(12.dp))
                                .padding(horizontal = 12.dp, vertical = 10.dp),
                            verticalAlignment = Alignment.CenterVertically,
                            horizontalArrangement = Arrangement.spacedBy(8.dp)
                        ) {
                            Icon(Icons.Default.Search, contentDescription = null, tint = OrbStyle.textMuted, modifier = Modifier.size(16.dp))
                            Box(modifier = Modifier.weight(1f)) {
                                if (workspaceQuery.isEmpty()) Text("Filter machines…", color = OrbStyle.textMuted, fontSize = 14.sp)
                                BasicTextField(
                                    value = workspaceQuery,
                                    onValueChange = { workspaceQuery = it },
                                    textStyle = TextStyle(color = Color.White, fontSize = 14.sp),
                                    cursorBrush = SolidColor(Color.White),
                                    singleLine = true,
                                    modifier = Modifier.fillMaxWidth()
                                )
                            }
                        }
                    }
                    if (showLocalSideSystemRow) {
                        Text("THIS DEVICE", color = OrbStyle.textMuted, fontSize = 11.sp, fontWeight = FontWeight.Bold, letterSpacing = 0.7.sp)
                        Column(
                            modifier = Modifier
                                .fillMaxWidth()
                                .clip(RoundedCornerShape(14.dp))
                                .background(OrbStyle.surface)
                                .border(1.dp, OrbStyle.border, RoundedCornerShape(14.dp))
                        ) {
                            val localSelected = selectedWorkspaceId.isEmpty() && selectedNodeId == OrbSideSystem.LOCAL_NODE_ID
                            Row(
                                modifier = Modifier
                                    .fillMaxWidth()
                                    .orbPressClickable {
                                        if (!locked) {
                                            onSelectNodeId(OrbSideSystem.LOCAL_NODE_ID, true)
                                            activeSubPage = null
                                        }
                                    }
                                    .padding(horizontal = 16.dp, vertical = 14.dp),
                                verticalAlignment = Alignment.CenterVertically,
                                horizontalArrangement = Arrangement.spacedBy(12.dp)
                            ) {
                                Icon(Icons.Default.PhoneAndroid, contentDescription = null, tint = Color(0xFF4ADE80), modifier = Modifier.size(20.dp))
                                Column(modifier = Modifier.weight(1f)) {
                                    Text(OrbSideSystem.LOCAL_LABEL, color = Color.White, fontSize = 15.sp, fontWeight = if (localSelected) FontWeight.SemiBold else FontWeight.Medium)
                                    Text("NixOS SideSystem · On-device NPU", color = OrbStyle.textMuted, fontSize = 12.sp)
                                }
                                if (localSelected) Icon(Icons.Default.Check, contentDescription = null, tint = Color.White, modifier = Modifier.size(18.dp))
                            }
                        }
                    }
                    val personalNodes = staticFilteredNodes.filter { n ->
                        val id = (n.str("id") ?: n.id).lowercase()
                        listOf("m2air", "razr", "mac", "phone", "laptop").any { it in id }
                    }
                    val serverNodes = staticFilteredNodes.filterNot { it in personalNodes }
                    if (personalNodes.isNotEmpty()) {
                        Text("MY DEVICES", color = OrbStyle.textMuted, fontSize = 11.sp, fontWeight = FontWeight.Bold, letterSpacing = 0.7.sp)
                        Column(
                            modifier = Modifier
                                .fillMaxWidth()
                                .clip(RoundedCornerShape(14.dp))
                                .background(OrbStyle.surface)
                                .border(1.dp, OrbStyle.border, RoundedCornerShape(14.dp))
                        ) {
                            personalNodes.forEachIndexed { idx, node ->
                                if (idx > 0) HorizontalDivider(color = OrbStyle.border, thickness = 1.dp)
                                val nid = node.str("id") ?: node.id
                                val nName = node.str("display_name", "name") ?: nid
                                val nStatus = (node.str("status") ?: "online").lowercase()
                                val active = selectedWorkspaceId.isEmpty() && selectedNodeId == nid
                                Row(
                                    modifier = Modifier
                                        .fillMaxWidth()
                                        .orbPressClickable {
                                            if (!locked) {
                                                onSelectNodeId(nid, true)
                                                activeSubPage = null
                                            }
                                        }
                                        .padding(horizontal = 16.dp, vertical = 14.dp),
                                    verticalAlignment = Alignment.CenterVertically,
                                    horizontalArrangement = Arrangement.spacedBy(12.dp)
                                ) {
                                    Icon(deviceIconFor(nName), contentDescription = null, tint = Color.White, modifier = Modifier.size(20.dp))
                                    Column(modifier = Modifier.weight(1f)) {
                                        Text(nName, color = Color.White, fontSize = 15.sp, fontWeight = if (active) FontWeight.SemiBold else FontWeight.Medium)
                                        Row(verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(6.dp)) {
                                            Box(modifier = Modifier.size(7.dp).clip(CircleShape).background(if (nStatus == "online") Color(0xFF4ADE80) else OrbStyle.textMuted))
                                            Text(nStatus, color = OrbStyle.textMuted, fontSize = 12.sp)
                                        }
                                    }
                                    if (active) Icon(Icons.Default.Check, contentDescription = null, tint = Color.White, modifier = Modifier.size(18.dp))
                                }
                            }
                        }
                    }
                    if (showCoreRow || serverNodes.isNotEmpty()) {
                        Text("FLEET SERVERS", color = OrbStyle.textMuted, fontSize = 11.sp, fontWeight = FontWeight.Bold, letterSpacing = 0.7.sp)
                        Column(
                            modifier = Modifier
                                .fillMaxWidth()
                                .clip(RoundedCornerShape(14.dp))
                                .background(OrbStyle.surface)
                                .border(1.dp, OrbStyle.border, RoundedCornerShape(14.dp))
                        ) {
                            var first = true
                            if (showCoreRow) {
                                first = false
                                val coreSelected = selectedWorkspaceId.isEmpty() && (selectedNodeId.isEmpty() || selectedNodeId == "core")
                                Row(
                                    modifier = Modifier
                                        .fillMaxWidth()
                                        .orbPressClickable {
                                            if (!locked) {
                                                onSelectNodeId("core", true)
                                                activeSubPage = null
                                            }
                                        }
                                        .padding(horizontal = 16.dp, vertical = 14.dp),
                                    verticalAlignment = Alignment.CenterVertically,
                                    horizontalArrangement = Arrangement.spacedBy(12.dp)
                                ) {
                                    Icon(Icons.Default.Dns, contentDescription = null, tint = Color.White, modifier = Modifier.size(20.dp))
                                    Column(modifier = Modifier.weight(1f)) {
                                        Text("Orb Core", color = Color.White, fontSize = 15.sp, fontWeight = if (coreSelected) FontWeight.SemiBold else FontWeight.Medium)
                                        Text("Cloud host", color = OrbStyle.textMuted, fontSize = 12.sp)
                                    }
                                    if (coreSelected) Icon(Icons.Default.Check, contentDescription = null, tint = Color.White, modifier = Modifier.size(18.dp))
                                }
                            }
                            serverNodes.forEach { node ->
                                if (!first) HorizontalDivider(color = OrbStyle.border, thickness = 1.dp)
                                first = false
                                val nid = node.str("id") ?: node.id
                                val nName = node.str("display_name", "name") ?: nid
                                val nStatus = (node.str("status") ?: "online").lowercase()
                                val active = selectedWorkspaceId.isEmpty() && selectedNodeId == nid
                                Row(
                                    modifier = Modifier
                                        .fillMaxWidth()
                                        .orbPressClickable {
                                            if (!locked) {
                                                onSelectNodeId(nid, true)
                                                activeSubPage = null
                                            }
                                        }
                                        .padding(horizontal = 16.dp, vertical = 14.dp),
                                    verticalAlignment = Alignment.CenterVertically,
                                    horizontalArrangement = Arrangement.spacedBy(12.dp)
                                ) {
                                    Icon(Icons.Default.Dns, contentDescription = null, tint = OrbStyle.textSecondary, modifier = Modifier.size(20.dp))
                                    Column(modifier = Modifier.weight(1f)) {
                                        Text(nName, color = Color.White, fontSize = 15.sp, fontWeight = if (active) FontWeight.SemiBold else FontWeight.Medium)
                                        Row(verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(6.dp)) {
                                            Box(modifier = Modifier.size(7.dp).clip(CircleShape).background(if (nStatus == "online") Color(0xFF4ADE80) else OrbStyle.textMuted))
                                            Text("remote · $nStatus", color = OrbStyle.textMuted, fontSize = 12.sp)
                                        }
                                    }
                                    if (active) Icon(Icons.Default.Check, contentDescription = null, tint = Color.White, modifier = Modifier.size(18.dp))
                                }
                            }
                        }
                    }
                } else {
                    // Root iOS-style grouped configuration page
                    if (!existing && !isCloudService) {
                        Row(
                            modifier = Modifier.fillMaxWidth(),
                            horizontalArrangement = Arrangement.spacedBy(8.dp)
                        ) {
                            if (directLinferReachable || sideSystemAvailable) {
                                val localNpuSelected = OrbSideSystem.isLocalNpuModel(selectedModel)
                                Row(
                                    modifier = Modifier
                                        .weight(1f)
                                        .clip(RoundedCornerShape(12.dp))
                                        .background(if (localNpuSelected) Color(0xFF1A3A2A) else OrbStyle.surface)
                                        .border(1.dp, if (localNpuSelected) Color(0xFF4ADE80) else OrbStyle.border, RoundedCornerShape(12.dp))
                                        .orbPressClickable {
                                            onSelectModel(OrbSideSystem.DEFAULT_LOCAL_NPU_MODEL)
                                            if (selectedNodeId == OrbSideSystem.LOCAL_NODE_ID) {
                                                onSelectNodeId("core", false)
                                            }
                                        }
                                        .padding(horizontal = 10.dp, vertical = 10.dp),
                                    verticalAlignment = Alignment.CenterVertically,
                                    horizontalArrangement = Arrangement.spacedBy(6.dp)
                                ) {
                                    Icon(Icons.Default.PhoneAndroid, contentDescription = null, tint = Color(0xFF4ADE80), modifier = Modifier.size(15.dp))
                                    Text("Local (:8090)", color = Color.White, fontSize = 12.sp, fontWeight = FontWeight.SemiBold, maxLines = 1)
                                }
                            }
                            if (sortedNodes.any { (it.str("id") ?: it.id) == "m2air" }) {
                                Row(
                                    modifier = Modifier
                                        .weight(1f)
                                        .clip(RoundedCornerShape(12.dp))
                                        .background(if (selectedNodeId == "m2air") Color.White.copy(alpha = 0.14f) else OrbStyle.surface)
                                        .border(1.dp, if (selectedNodeId == "m2air") Color.White else OrbStyle.border, RoundedCornerShape(12.dp))
                                        .orbPressClickable {
                                            onSelectNodeId("m2air", true)
                                        }
                                        .padding(horizontal = 10.dp, vertical = 10.dp),
                                    verticalAlignment = Alignment.CenterVertically,
                                    horizontalArrangement = Arrangement.spacedBy(6.dp)
                                ) {
                                    Icon(Icons.Default.Laptop, contentDescription = null, tint = Color.White, modifier = Modifier.size(15.dp))
                                    Text("m2air", color = Color.White, fontSize = 12.sp, fontWeight = FontWeight.SemiBold, maxLines = 1)
                                }
                            }
                            Row(
                                modifier = Modifier
                                    .weight(1f)
                                    .clip(RoundedCornerShape(12.dp))
                                    .background(if (selectedNodeId.isEmpty() || selectedNodeId == "core") Color.White.copy(alpha = 0.14f) else OrbStyle.surface)
                                    .border(1.dp, if (selectedNodeId.isEmpty() || selectedNodeId == "core") Color.White else OrbStyle.border, RoundedCornerShape(12.dp))
                                    .orbPressClickable {
                                        onSelectNodeId("core", true)
                                    }
                                    .padding(horizontal = 10.dp, vertical = 10.dp),
                                verticalAlignment = Alignment.CenterVertically,
                                horizontalArrangement = Arrangement.spacedBy(6.dp)
                            ) {
                                Icon(Icons.Default.Dns, contentDescription = null, tint = Color.White, modifier = Modifier.size(15.dp))
                                Text("Orb Core", color = Color.White, fontSize = 12.sp, fontWeight = FontWeight.SemiBold, maxLines = 1)
                            }
                        }
                    }

                    Text("CORE", color = OrbStyle.textMuted, fontSize = 11.sp, fontWeight = FontWeight.Bold, letterSpacing = 0.7.sp)
                    Column(
                        modifier = Modifier
                            .fillMaxWidth()
                            .clip(RoundedCornerShape(14.dp))
                            .background(OrbStyle.surface)
                            .border(1.dp, OrbStyle.border, RoundedCornerShape(14.dp))
                    ) {
                        // Harness row
                        Row(
                            modifier = Modifier
                                .fillMaxWidth()
                                .orbPressClickable { activeSubPage = "harness" }
                                .padding(horizontal = 16.dp, vertical = 14.dp),
                            verticalAlignment = Alignment.CenterVertically,
                            horizontalArrangement = Arrangement.spacedBy(10.dp)
                        ) {
                            Text("Harness", color = Color.White, fontSize = 15.sp, modifier = Modifier.weight(1f))
                            Text(OrbAgentCatalog.backendLabel(selectedBackend, backends), color = OrbStyle.textSecondary, fontSize = 14.sp, maxLines = 1)
                            Icon(Icons.Default.ChevronRight, contentDescription = null, tint = OrbStyle.textMuted, modifier = Modifier.size(18.dp))
                        }
                        HorizontalDivider(color = OrbStyle.border, thickness = 1.dp)
                        // Model row
                        Row(
                            modifier = Modifier
                                .fillMaxWidth()
                                .orbPressClickable { activeSubPage = "model" }
                                .padding(horizontal = 16.dp, vertical = 14.dp),
                            verticalAlignment = Alignment.CenterVertically,
                            horizontalArrangement = Arrangement.spacedBy(8.dp)
                        ) {
                            val isLocalNpuModel = OrbSideSystem.isLocalNpuModel(selectedModel)
                            Text("Model", color = Color.White, fontSize = 15.sp, modifier = Modifier.weight(1f))
                            if (isLocalNpuModel) {
                                Box(modifier = Modifier.size(8.dp).clip(CircleShape).background(Color(0xFF4ADE80)))
                            }
                            Text(
                                text = selectedModelLabel,
                                color = if (isLocalNpuModel) Color(0xFF4ADE80) else OrbStyle.textSecondary,
                                fontSize = 14.sp,
                                maxLines = 1,
                                overflow = TextOverflow.Ellipsis
                            )
                            Icon(Icons.Default.ChevronRight, contentDescription = null, tint = OrbStyle.textMuted, modifier = Modifier.size(18.dp))
                        }
                        if (effortChoices.isNotEmpty()) {
                            HorizontalDivider(color = OrbStyle.border, thickness = 1.dp)
                            val effortLabel = effortChoices.firstOrNull { it.value == selectedEffort }?.label ?: "Default"
                            Row(
                                modifier = Modifier
                                    .fillMaxWidth()
                                    .orbPressClickable { activeSubPage = "effort" }
                                    .padding(horizontal = 16.dp, vertical = 14.dp),
                                verticalAlignment = Alignment.CenterVertically,
                                horizontalArrangement = Arrangement.spacedBy(8.dp)
                            ) {
                                Text("Reasoning Effort", color = Color.White, fontSize = 15.sp, modifier = Modifier.weight(1f))
                                Text(effortLabel, color = OrbStyle.textSecondary, fontSize = 14.sp, maxLines = 1)
                                Icon(Icons.Default.ChevronRight, contentDescription = null, tint = OrbStyle.textMuted, modifier = Modifier.size(18.dp))
                            }
                        }
                        if ((!existing || cloudHandoff) && !isCloudService) {
                            HorizontalDivider(color = OrbStyle.border, thickness = 1.dp)
                            // Machine row
                            Row(
                                modifier = Modifier
                                    .fillMaxWidth()
                                    .orbPressClickable { activeSubPage = "machine" }
                                    .padding(horizontal = 16.dp, vertical = 14.dp),
                                verticalAlignment = Alignment.CenterVertically,
                                horizontalArrangement = Arrangement.spacedBy(8.dp)
                            ) {
                                Text("Machine", color = Color.White, fontSize = 15.sp, modifier = Modifier.weight(1f))
                                Icon(
                                    imageVector = deviceIconFor(selectedMachineLabel),
                                    contentDescription = null,
                                    tint = if (selectedNodeId == OrbSideSystem.LOCAL_NODE_ID || isDirectPhoneActive) Color(0xFF4ADE80) else OrbStyle.textSecondary,
                                    modifier = Modifier.size(16.dp)
                                )
                                Text(selectedMachineLabel, color = OrbStyle.textSecondary, fontSize = 14.sp, maxLines = 1, overflow = TextOverflow.Ellipsis)
                                Icon(Icons.Default.ChevronRight, contentDescription = null, tint = OrbStyle.textMuted, modifier = Modifier.size(18.dp))
                            }
                        }
                    }

            if (onTransfer != null) {
                if (reviewAction == null) Text(
                    if (cloudHandoff) "Starts a workspace agent with this cloud conversation's history on the selected machine."
                    else "Continues with the selected agent and history in the same workspace, then archives the original.",
                    color = OrbStyle.textMuted
                )
                androidx.compose.material3.Button(onClick = onTransfer, enabled = !busy && !transferUnavailable &&
                    (reviewAction != null || (selectedBackend.isNotEmpty() && (!cloudHandoff || !isCloudService)))) {
                    Text(
                        if (busy) (if (cloudHandoff) "Handing off…" else "Transferring…")
                        else if (reviewAction != null) reviewAction
                        else if (locked) (if (cloudHandoff) "Retry handoff" else "Retry transfer")
                        else if (cloudHandoff) "Continue in workspace"
                        else "Transfer conversation"
                    )
                }
                if (!transferError.isNullOrEmpty()) Text(transferError, color = OrbStyle.textMuted)
            }

            var showAdvanced by remember { mutableStateOf(false) }
            if (showClaudePermissions || showWorktreeMode || showCyber) {
                Row(
                    modifier = Modifier
                        .fillMaxWidth()
                        .clip(RoundedCornerShape(10.dp))
                        .background(OrbStyle.surface)
                        .border(1.dp, OrbStyle.border, RoundedCornerShape(10.dp))
                        .orbPressClickable { showAdvanced = !showAdvanced }
                        .padding(horizontal = 12.dp, vertical = 9.dp),
                    verticalAlignment = Alignment.CenterVertically,
                    horizontalArrangement = Arrangement.SpaceBetween
                ) {
                    Text(
                        text = if (showAdvanced) "Hide advanced options" else "Advanced options",
                        color = OrbStyle.textSecondary,
                        fontSize = 12.sp,
                        fontWeight = FontWeight.Medium
                    )
                    Icon(
                        imageVector = if (showAdvanced) Icons.Default.ExpandLess else Icons.Default.ExpandMore,
                        contentDescription = null,
                        tint = OrbStyle.textMuted,
                        modifier = Modifier.size(16.dp)
                    )
                }
            }

            if (showAdvanced && showWorktreeMode) {
                Column(verticalArrangement = Arrangement.spacedBy(8.dp)) {
                    Text(
                        text = "GIT WORKSPACE",
                        color = OrbStyle.textMuted,
                        fontSize = 11.sp,
                        fontWeight = FontWeight.Bold,
                        letterSpacing = 0.7.sp
                    )
                    Row(
                        modifier = Modifier.horizontalScroll(rememberScrollState()),
                        horizontalArrangement = Arrangement.spacedBy(8.dp)
                    ) {
                        OrbWorktreeLaunchMode.entries.forEach { mode ->
                            val active = worktreeMode == mode
                            Box(
                                modifier = Modifier
                                    .clip(CircleShape)
                                    .background(if (active) Color.White else OrbStyle.surface)
                                    .border(1.dp, if (active) Color.Transparent else OrbStyle.border, CircleShape)
                                    .orbPressClickable { if (!locked) onSelectWorktreeMode(mode) }
                                    .padding(horizontal = 12.dp, vertical = 7.dp)
                            ) {
                                Text(
                                    text = mode.label,
                                    color = if (active) Color.Black else Color.White,
                                    fontSize = 12.sp,
                                    fontWeight = FontWeight.Medium
                                )
                            }
                        }
                    }
                }
            }

            if (showAdvanced && showCyber) {
                Text("Cyber program", color = OrbStyle.textMuted, fontSize = 12.sp)
                Column(modifier = Modifier.fillMaxWidth()) {
                    OrbCyberMode.entries.forEach { mode ->
                        TextButton(enabled = !locked && cyberEnabled, onClick = { onSelectCyber(mode) }) {
                            Text("${if (mode == cyberMode) "✓ " else ""}${mode.label}", color = Color.White)
                        }
                    }
                    Text(cyberSummary, color = OrbStyle.textMuted, fontSize = 12.sp)
                    if (!cyberRemote || selectedModel.isNotBlank()) {
                        OrbCyberAccess.compatibility(cyberMode, selectedModel)?.let {
                            Text(it, color = OrbStyle.textMuted, fontSize = 12.sp)
                        }
                    }
                }
            }

            // Repository & Git Ref
            if (selectedBackend != "hermes") {
                Column(verticalArrangement = Arrangement.spacedBy(6.dp)) {
                Text(
                    text = "REPOSITORY & GIT REF",
                    color = OrbStyle.textMuted,
                    fontSize = 11.sp,
                    fontWeight = FontWeight.Bold,
                    letterSpacing = 0.7.sp
                )
                Row(horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                    Box(
                        modifier = Modifier
                            .weight(1f)
                            .clip(RoundedCornerShape(12.dp))
                            .background(OrbStyle.surface)
                            .border(1.dp, OrbStyle.border, RoundedCornerShape(12.dp))
                            .padding(horizontal = 12.dp, vertical = 11.dp)
                    ) {
                        if (selectedRepo.isEmpty()) {
                            Text("owner/repo", color = OrbStyle.textMuted, fontSize = 13.sp)
                        }
                        BasicTextField(
                            value = selectedRepo,
                            onValueChange = onSelectRepo,
                            textStyle = TextStyle(color = Color.White, fontSize = 13.sp),
                            cursorBrush = SolidColor(Color.White),
                            singleLine = true,
                            keyboardOptions = KeyboardOptions(capitalization = KeyboardCapitalization.None, autoCorrectEnabled = false),
                            modifier = Modifier.fillMaxWidth()
                        )
                    }
                    Box(
                        modifier = Modifier
                            .width(110.dp)
                            .clip(RoundedCornerShape(12.dp))
                            .background(OrbStyle.surface)
                            .border(1.dp, OrbStyle.border, RoundedCornerShape(12.dp))
                            .padding(horizontal = 12.dp, vertical = 11.dp)
                    ) {
                        if (selectedGitRef.isEmpty()) {
                            Text("main", color = OrbStyle.textMuted, fontSize = 13.sp)
                        }
                        BasicTextField(
                            value = selectedGitRef,
                            onValueChange = onSelectGitRef,
                            textStyle = TextStyle(color = Color.White, fontSize = 13.sp),
                            cursorBrush = SolidColor(Color.White),
                            singleLine = true,
                            keyboardOptions = KeyboardOptions(capitalization = KeyboardCapitalization.None, autoCorrectEnabled = false),
                            modifier = Modifier.fillMaxWidth()
                        )
                    }
                }
                }
            }

            Spacer(modifier = Modifier.height(24.dp))
                }
            }
        }
    }

    pending24hPick?.let { (prov, size) ->
        val hours = size.minBillingHours ?: 24
        val minCost = OrbManagedMachines.usd(size.usdPerHour * hours)
        AlertDialog(
            onDismissRequest = { pending24hPick = null },
            containerColor = OrbStyle.elevated,
            titleContentColor = Color.White,
            title = { Text("24-hour minimum commitment", fontWeight = FontWeight.SemiBold) },
            text = {
                Text(
                    text = "${OrbManagedMachines.providerDisplayLabel(prov.provider)} ${OrbManagedMachines.sizeLabel(size.size)} carries a $hours-hour minimum lease ($minCost total) once started on prompt send.",
                    color = OrbStyle.textSecondary,
                    fontSize = 14.sp
                )
            },
            dismissButton = {
                TextButton(onClick = { pending24hPick = null }) {
                    Text("Cancel", color = OrbStyle.textSecondary)
                }
            },
            confirmButton = {
                TextButton(onClick = {
                    val target = OrbManagedMachines.formatAutoManagedTarget(prov.provider, size.size)
                    pending24hPick = null
                    onSelectNodeId(target, true)
                }) {
                    Text("Select ($minCost min)", color = Color.White, fontWeight = FontWeight.SemiBold)
                }
            }
        )
    }
}

/** Loading, an empty-state prompt and answer Retry are mutually exclusive. */
enum class OrbConversationLoadState {
    LOADING, EMPTY, RETRY;

    companion object {
        fun row(
            turnsEmpty: Boolean, historySettled: Boolean, hasError: Boolean, live: Boolean, retry: Boolean,
        ): OrbConversationLoadState? = when {
            retry -> RETRY
            turnsEmpty && !historySettled && !hasError -> LOADING
            turnsEmpty && !live && historySettled -> EMPTY
            else -> null
        }
    }
}

/** End-of-turn recap rules (tasks progress, Changes), matching desktop Orb; unit-tested. */
object OrbTurnRecap {
    private val doneStatuses = setOf("completed", "done", "succeeded")
    private val activeStatuses = setOf("in_progress", "running", "active")

    fun isDone(status: String) = status.lowercase() in doneStatuses
    fun isActive(status: String) = status.lowercase() in activeStatuses
    fun completedCount(todos: List<OrbTodoEntry>) = todos.count { isDone(it.status) }

    /** The task in progress, else the first one not done yet. */
    fun currentTask(todos: List<OrbTodoEntry>): OrbTodoEntry? =
        todos.firstOrNull { isActive(it.status) } ?: todos.firstOrNull { !isDone(it.status) }

    /** Files edited since the last user message, in first-edit order. */
    fun changedFiles(turns: List<OrbTurn>): List<String> {
        val lastUser = turns.indexOfLast { it is OrbTurn.User }
        return turns.drop(lastUser + 1)
            .filterIsInstance<OrbTurn.WorkFold>()
            .flatMap { it.steps }
            .filter { it.kind == OrbWorkStep.Kind.Edit }
            .mapNotNull { it.filePath?.takeIf { p -> p.isNotBlank() } }
            .distinct()
    }
}

@Composable
private fun OrbTurnChangesCard(
    files: List<String>,
    prUrl: String?,
    onPreviewFile: (String) -> Unit,
    onOpenPr: (String) -> Unit
) {
    var expanded by remember(files) { mutableStateOf(files.size <= 3) }
    Column(
        modifier = Modifier
            .fillMaxWidth()
            .clip(RoundedCornerShape(14.dp))
            .background(OrbStyle.surface)
            .border(1.dp, OrbStyle.border, RoundedCornerShape(14.dp))
            .padding(12.dp),
        verticalArrangement = Arrangement.spacedBy(8.dp)
    ) {
        Row(
            modifier = Modifier.fillMaxWidth().orbPressClickable { expanded = !expanded },
            verticalAlignment = Alignment.CenterVertically,
            horizontalArrangement = Arrangement.spacedBy(8.dp)
        ) {
            Icon(Icons.Default.Edit, contentDescription = null, tint = OrbStyle.icon, modifier = Modifier.size(14.dp))
            Text(
                text = "Changes · ${files.size} ${if (files.size == 1) "file" else "files"}",
                color = Color.White,
                fontSize = 13.sp,
                fontWeight = FontWeight.SemiBold,
                modifier = Modifier.weight(1f)
            )
            if (!prUrl.isNullOrEmpty()) {
                Text(
                    text = "Open PR",
                    color = OrbStyle.success,
                    fontSize = 12.sp,
                    fontWeight = FontWeight.SemiBold,
                    modifier = Modifier.orbPressClickable { onOpenPr(prUrl) }
                )
            }
            Icon(
                imageVector = if (expanded) Icons.Default.ExpandLess else Icons.Default.ExpandMore,
                contentDescription = null,
                tint = OrbStyle.textMuted,
                modifier = Modifier.size(15.dp)
            )
        }
        if (expanded) {
            files.forEach { path ->
                Row(
                    modifier = Modifier.fillMaxWidth().orbPressClickable { onPreviewFile(path) },
                    verticalAlignment = Alignment.CenterVertically,
                    horizontalArrangement = Arrangement.spacedBy(8.dp)
                ) {
                    Text(
                        text = path.substringAfterLast('/'),
                        color = OrbStyle.textSecondary,
                        fontSize = 12.sp,
                        fontFamily = FontFamily.Monospace,
                        maxLines = 1,
                        overflow = TextOverflow.Ellipsis,
                        modifier = Modifier.weight(1f)
                    )
                    Icon(Icons.Default.ChevronRight, contentDescription = null, tint = OrbStyle.textMuted, modifier = Modifier.size(12.dp))
                }
            }
        }
    }
}

/** Overrides the live work row's label (e.g. "Sending…" during a Send now handoff). */
val LocalOrbWorkingLabel = androidx.compose.runtime.compositionLocalOf<String?> { null }

/** True when the user turned animations off (Settings > Accessibility > Remove animations). */
@Composable
fun orbReducedMotion(): Boolean {
    val context = LocalContext.current
    return remember(context) {
        android.provider.Settings.Global.getFloat(
            context.contentResolver, android.provider.Settings.Global.ANIMATOR_DURATION_SCALE, 1f
        ) == 0f
    }
}

/** Compact follow-up queue above the composer: one line per message, actions on the right. */
@Composable
fun OrbFollowUpQueueView(
    rows: List<OrbQueuedRow>,
    expanded: Boolean,
    onToggle: () -> Unit,
    editingId: String?,
    reducedMotion: Boolean,
    onEdit: (OrbQueuedRow) -> Unit,
    onSendNow: (OrbQueuedRow) -> Unit,
    onRemove: (OrbQueuedRow) -> Unit
) {
    // Rows that just left keep their slot for one short collapse (desktop LEAVE_MS).
    val shown = remember { mutableStateListOf<OrbQueuedRow>() }
    val visible = remember { androidx.compose.runtime.mutableStateMapOf<String, Boolean>() }
    LaunchedEffect(rows) {
        val ids = rows.map { it.id }.toSet()
        for (row in rows) {
            val i = shown.indexOfFirst { it.id == row.id }
            if (i >= 0) shown[i] = row else shown.add(row)
            visible[row.id] = true
        }
        for (row in shown.toList()) if (row.id !in ids) visible[row.id] = false
        // Keep Core's order for the rows still queued.
        val order = rows.withIndex().associate { it.value.id to it.index }
        val sorted = shown.sortedBy { order[it.id] ?: Int.MAX_VALUE }
        shown.clear(); shown.addAll(sorted)
        delay(if (reducedMotion) 0L else OrbSendFlow.LEAVE_MS.toLong() + 40)
        shown.removeAll { visible[it.id] == false }
        visible.keys.retainAll(shown.map { it.id }.toSet())
    }
    if (shown.isEmpty()) return
    Column(
        modifier = Modifier
            .fillMaxWidth()
            .clip(RoundedCornerShape(14.dp))
            .background(OrbStyle.surface)
            .border(1.dp, OrbStyle.border, RoundedCornerShape(14.dp))
            .padding(horizontal = 10.dp, vertical = 6.dp)
            .then(if (reducedMotion) Modifier else Modifier.animateContentSize(animationSpec = androidx.compose.animation.core.tween<androidx.compose.ui.unit.IntSize>(OrbSendFlow.LEAVE_MS)))
            .then(Modifier.testTag("orb-followup-queue"))
    ) {
        Row(
            modifier = Modifier.fillMaxWidth().orbPressClickable(onClick = onToggle).padding(vertical = 2.dp),
            verticalAlignment = Alignment.CenterVertically
        ) {
            Text(
                "${rows.size} Queued",
                color = OrbStyle.textSecondary,
                fontSize = 12.sp,
                fontWeight = FontWeight.SemiBold,
                modifier = Modifier.weight(1f)
            )
            Icon(
                imageVector = if (expanded) Icons.Default.ExpandLess else Icons.Default.ExpandMore,
                contentDescription = if (expanded) "Hide queued messages" else "Show queued messages",
                tint = OrbStyle.textMuted,
                modifier = Modifier.size(14.dp)
            )
        }
        if (expanded) {
            for (row in shown) {
                androidx.compose.runtime.key(row.id) {
                    androidx.compose.animation.AnimatedVisibility(
                        visible = visible[row.id] != false,
                        enter = if (reducedMotion) androidx.compose.animation.EnterTransition.None
                        else androidx.compose.animation.fadeIn(androidx.compose.animation.core.tween(180)) +
                            androidx.compose.animation.expandVertically(androidx.compose.animation.core.tween(180)),
                        exit = if (reducedMotion) androidx.compose.animation.ExitTransition.None
                        else androidx.compose.animation.fadeOut(androidx.compose.animation.core.tween(OrbSendFlow.LEAVE_MS)) +
                            androidx.compose.animation.shrinkVertically(androidx.compose.animation.core.tween(OrbSendFlow.LEAVE_MS))
                    ) {
                        OrbFollowUpRow(
                            row = row,
                            editing = editingId == row.id,
                            actionsEnabled = !row.sending && editingId == null,
                            onEdit = { onEdit(row) },
                            onSendNow = { onSendNow(row) },
                            onRemove = { onRemove(row) }
                        )
                    }
                }
            }
        }
    }
}

@Composable
private fun OrbFollowUpRow(
    row: OrbQueuedRow,
    editing: Boolean,
    actionsEnabled: Boolean,
    onEdit: () -> Unit,
    onSendNow: () -> Unit,
    onRemove: () -> Unit
) {
    Column(modifier = Modifier.fillMaxWidth().padding(vertical = 2.dp)) {
        Row(
            modifier = Modifier.fillMaxWidth().heightIn(min = 32.dp),
            verticalAlignment = Alignment.CenterVertically,
            horizontalArrangement = Arrangement.spacedBy(2.dp)
        ) {
            Text(
                text = OrbSkillSlash.skillPreview(OrbMessagePresentation.parse(row.content).text.trim()),
                color = if (editing) OrbStyle.textMuted else Color.White,
                fontSize = 13.sp,
                maxLines = 1,
                overflow = TextOverflow.Ellipsis,
                modifier = Modifier.weight(1f)
            )
            // One geometry from "sending" to "confirmed": the action area is always reserved.
            if (editing) {
                Text("Editing", color = OrbStyle.textMuted, fontSize = 12.sp, modifier = Modifier.padding(horizontal = 8.dp))
            } else {
                OrbQueueAction(Icons.Default.Edit, "Edit queued message", actionsEnabled, onEdit)
                OrbQueueAction(Icons.Default.ArrowUpward, "Send now", actionsEnabled, onSendNow)
                OrbQueueAction(Icons.Default.DeleteOutline, "Remove queued message", !row.sending && !editing, onRemove)
            }
        }
        row.queueError?.let {
            Text("Delivery paused · $it", color = OrbStyle.warning, fontSize = 11.sp, maxLines = 1, overflow = TextOverflow.Ellipsis)
        }
    }
}

@Composable
private fun OrbQueueAction(icon: androidx.compose.ui.graphics.vector.ImageVector, label: String, enabled: Boolean, onClick: () -> Unit) {
    Box(
        modifier = Modifier
            .size(32.dp)
            .clip(CircleShape)
            .orbPressClickable(enabled = enabled, onClick = onClick),
        contentAlignment = Alignment.Center
    ) {
        Icon(
            imageVector = icon,
            contentDescription = label,
            tint = if (enabled) OrbStyle.textSecondary else OrbStyle.textMuted.copy(alpha = 0.4f),
            modifier = Modifier.size(15.dp)
        )
    }
}

package sh.sandboxed.dashboard.orb

import android.content.Context
import android.content.pm.PackageManager
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.Job
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.launch
import kotlinx.coroutines.withContext
import okhttp3.Call
import okhttp3.MediaType.Companion.toMediaType
import okhttp3.OkHttpClient
import okhttp3.Request
import okhttp3.RequestBody.Companion.toRequestBody
import org.json.JSONArray
import org.json.JSONObject
import java.io.File
import java.time.Instant
import java.util.Locale
import java.util.UUID
import java.util.concurrent.ConcurrentHashMap
import java.util.concurrent.TimeUnit

/**
 * Dual-mode local Razr 60 Ultra inference & SideSystem bridge:
 *
 * 1. **Direct Phone Mode (default when `Qwen4 35B Heretic · Local` is selected without `Machine = SideSystem`):**
 *    Streams OpenAI `/v1/chat/completions` SSE directly against Android-host `http://127.0.0.1:8090/v1`
 *    (`linfer-razrd`, `--lazy-load --idle-unload-sec 180`, `0 MiB` idle model RAM) with **0 `su` calls**
 *    and **0 SideSystem container boot** — works even with SideSystem stopped or uninstalled.
 *
 * 2. **Headless SideSystem Workspace Mode (`Machine = SideSystem (Local)` with `opencode` or `pi`):**
 *    Boots headless `orb-locald` (`:19579`) inside the NixOS container for Linux git/shell coding tasks,
 *    consuming the same Android-host `127.0.0.1:8090` `lean-infer` daemon.
 */
object OrbSideSystem {
    const val LOCAL_NODE_ID = "local"
    const val LOCAL_LABEL = "SideSystem (Local)"
    const val DIRECT_PHONE_LABEL = "This Phone (Direct :8090)"
    const val DIRECT_LINFER_BACKEND = "direct_linfer"
    const val DIRECT_LINFER_MISSION_PREFIX = "direct-local-"
    const val DIRECT_LINFER_DEFAULT_BASE_URL = "http://127.0.0.1:8090/v1"
    private const val DIRECT_MISSIONS_DISK_KEY = "direct_local_missions"

    const val DEFAULT_LOCAL_NPU_MODEL = "qwen4-35b-a3b-heretic-v3"
    const val DEFAULT_LOCAL_NPU_LABEL = "Qwen4 35B Heretic · Local"
    const val DEFAULT_LOCAL_NPU_SUBTITLE = "On-device · lean-infer (:8090) · 0 MiB idle · Free"
    const val LEGACY_BONSAI_MODEL = "ternary-bonsai-2.5-27b"
    const val LEGACY_BONSAI_LABEL = "Bonsai 27B · Local NPU"
    val LOCAL_NPU_MODEL_ALIASES: Set<String> = setOf(
        DEFAULT_LOCAL_NPU_MODEL,
        "qwen4-35b-a3b-uncensored-heretic-v3",
        "heretic-v3",
        "qwen4-35b-a3b-linfer",
        "qwen4-35b-a3b-tri",
        "qwen4-35b-a3b",
        "qwen4-35b-a3b-engram",
        LEGACY_BONSAI_MODEL
    )
    private val SIDESYSTEM_PKGS = listOf("md.thomas.sidesystem", "com.th0rgal.sidesystem")
    private const val CTL_BIN = "/data/local/nixos/bin/sidesystem-ctl"
    private val JSON_MEDIA = "application/json; charset=utf-8".toMediaType()

    @Volatile
    internal var directLinferBaseUrl: String = DIRECT_LINFER_DEFAULT_BASE_URL

    internal fun directLinferHealthUrl(): String {
        val base = directLinferBaseUrl.trim().trimEnd('/')
        val root = if (base.endsWith("/v1")) base.removeSuffix("/v1") else base
        return "$root/health"
    }

    private val directScope = CoroutineScope(SupervisorJob() + Dispatchers.IO)

    private val httpClient: OkHttpClient by lazy {
        OkHttpClient.Builder()
            .connectTimeout(10, TimeUnit.SECONDS)
            .readTimeout(60, TimeUnit.SECONDS)
            .writeTimeout(30, TimeUnit.SECONDS)
            .build()
    }

    private val directStreamClient: OkHttpClient by lazy {
        OkHttpClient.Builder()
            .connectTimeout(10, TimeUnit.SECONDS)
            .readTimeout(240, TimeUnit.SECONDS)
            .writeTimeout(30, TimeUnit.SECONDS)
            .build()
    }

    data class LocaldSession(
        val port: Int,
        val token: String,
        val hostname: String
    )

    data class LocalAgent(
        val id: String,
        val bin: String,
        val path: String?,
        val version: String?,
        val installed: Boolean,
        val authError: String?
    )

    data class LocalLlmStatus(
        val phase: String,
        val tokPerSec: Double,
        val backend: String,
        val battC: Int?,
        val thermalTier: String?,
        val state: String = "idle",
        val tokensGenerated: Int = 0,
        val model: String? = null,
        val status: String? = null,
        val mtpMaxWidth: Int? = null,
        val prefixCacheEntries: Int? = null
    ) {
        val isActive: Boolean
            get() = !phase.equals("idle", ignoreCase = true)

        fun formatWorkingLabel(): String = when (phase.lowercase(Locale.ROOT)) {
            "prefill", "prefilling" -> "Prefilling…"
            "decode", "decoding", "generating", "stream" -> "Decoding…"
            "loading", "starting", "waking" -> "Loading model…"
            else -> "Working…"
        }

        fun formatTelemetryBadge(): String {
            val parts = mutableListOf<String>()
            val label = when {
                backend.equals("lean-infer", ignoreCase = true) -> "LINFER"
                backend.contains("npu", ignoreCase = true) -> "NPU"
                else -> backend.uppercase(Locale.ROOT).ifBlank { "LOCAL" }
            }
            parts.add(label)
            if (tokPerSec > 0.1) parts.add("%.1f t/s".format(Locale.US, tokPerSec))
            if (battC != null && battC > 0) parts.add("${battC}°C")
            return parts.joinToString(" · ")
        }
    }

    data class LocalPollState(
        val text: String,
        val done: Boolean,
        val activities: List<OrbDict>,
        val exitCode: Int?,
        val sessionId: String?,
        val error: String?,
        val thinking: String = ""
    )

    data class DirectSseDelta(
        val contentDelta: String = "",
        val reasoningDelta: String = "",
        val finishReason: String? = null,
        val error: String? = null,
        val done: Boolean = false
    )

    private class ActiveDirectRun(
        @Volatile var state: LocalPollState,
        @Volatile var call: Call? = null,
        @Volatile var job: Job? = null
    )

    private val directMissions = ConcurrentHashMap<String, OrbRow>()
    private val directRuns = ConcurrentHashMap<String, ActiveDirectRun>()
    private val directBtwTurns = ConcurrentHashMap<String, List<OrbSideAgent.Turn>>()
    @Volatile
    private var directDiskLoaded = false
    @Volatile
    internal var directDiskPersistenceEnabled = true

    internal fun clearDirectStateForTests(disableDiskPersistence: Boolean = false) {
        directRuns.values.forEach { run ->
            runCatching { run.call?.cancel() }
            runCatching { run.job?.cancel() }
        }
        directRuns.clear()
        directMissions.clear()
        directBtwTurns.clear()
        directDiskLoaded = true
        directDiskPersistenceEnabled = !disableDiskPersistence
    }

    private fun ensureDirectDiskLoaded() {
        if (directDiskLoaded || !directDiskPersistenceEnabled) return
        synchronized(directMissions) {
            if (directDiskLoaded) return
            directDiskLoaded = true
            runCatching {
                val raw = OrbDisk.read(DIRECT_MISSIONS_DISK_KEY)
                val arr = OrbJSON.dictList(raw)
                for (item in arr) {
                    val id = OrbJSON.str(item, "id")?.takeIf { it.isNotBlank() } ?: continue
                    val normalized = if (OrbJSON.bool(item, "local_run_active") == true) {
                        item.toMutableMap().apply {
                            this["local_run_active"] = false
                            if (OrbJSON.str(this, "status") == "active") {
                                this["status"] = "awaiting_user"
                            }
                        }
                    } else item
                    directMissions[id] = OrbRow(id, normalized)
                }
            }
        }
    }

    private fun persistDirectMissionsToDisk() {
        if (!directDiskPersistenceEnabled) return
        val snapshot = directMissions.values
            .sortedByDescending { OrbJSON.dateEpochMs(it.str("updated_at", "created_at")) ?: 0L }
            .take(100)
            .map { it.raw }
        directScope.launch {
            runCatching { OrbDisk.write(DIRECT_MISSIONS_DISK_KEY, snapshot) }
        }
    }

    fun mergePersistedDirectLocalMissions(remote: List<OrbRow>): List<OrbRow> {
        ensureDirectDiskLoaded()
        if (directMissions.isEmpty()) return remote
        val seen = remote.mapTo(HashSet()) { it.id }
        val extras = directMissions.values.filter { it.id !in seen }
        if (extras.isEmpty()) return remote
        return (extras + remote).sortedByDescending {
            OrbJSON.dateEpochMs(it.str("updated_at", "created_at")) ?: 0L
        }
    }

    internal fun parseBonsaiHealthJson(raw: String): LocalLlmStatus? = parseLocalLlmHealthJson(raw)

    internal fun parseLocalLlmHealthJson(raw: String): LocalLlmStatus? = runCatching {
        if (raw.isBlank()) return@runCatching null
        val obj = OrbJSON.dict(OrbJSON.parse(raw)) ?: return@runCatching null
        val rawPhase = OrbJSON.str(obj, "phase")?.ifBlank { "idle" } ?: "idle"
        val rawState = OrbJSON.str(obj, "state")?.ifBlank { "idle" } ?: "idle"
        val healthStatus = OrbJSON.str(obj, "status")?.lowercase(Locale.ROOT)
        val effectivePhase = when {
            !rawPhase.equals("idle", ignoreCase = true) -> rawPhase
            rawState.lowercase(Locale.ROOT) in setOf("starting", "loading", "waking") -> "loading"
            else -> "idle"
        }
        val tokS = (obj["tok_s"] as? Number)?.toDouble()?.takeIf { it.isFinite() && it >= 0.0 } ?: 0.0
        val backend = OrbJSON.str(obj, "backend") ?: "tri-v2-npu"
        val batt = (obj["batt_c"] as? Number)?.toInt()
        val tier = OrbJSON.str(obj, "thermal_tier")?.takeIf { it.isNotBlank() }
        val tokens = (obj["tokens_generated"] as? Number)?.toInt() ?: 0
        val model = OrbJSON.str(obj, "model")?.takeIf { it.isNotBlank() }
        val mtp = (obj["mtp_max_width"] as? Number)?.toInt()
        val prefix = (obj["prefix_cache_entries"] as? Number)?.toInt()
        LocalLlmStatus(
            phase = effectivePhase,
            tokPerSec = tokS,
            backend = backend,
            battC = batt,
            thermalTier = tier,
            state = rawState,
            tokensGenerated = tokens,
            model = model,
            status = healthStatus,
            mtpMaxWidth = mtp,
            prefixCacheEntries = prefix
        )
    }.getOrNull()

    private val healthClient: OkHttpClient by lazy {
        OkHttpClient.Builder()
            .connectTimeout(800, TimeUnit.MILLISECONDS)
            .readTimeout(800, TimeUnit.MILLISECONDS)
            .build()
    }

    suspend fun pollBonsaiHealth(): LocalLlmStatus? = withContext(Dispatchers.IO) {
        runCatching {
            val req = Request.Builder().url(directLinferHealthUrl()).get().build()
            healthClient.newCall(req).execute().use { resp ->
                if (!resp.isSuccessful) return@runCatching null
                parseBonsaiHealthJson(resp.body?.string().orEmpty())
            }
        }.getOrNull()
    }

    /** Fast non-root HTTP probe checking if Android-host `linfer-razrd` (:8090) is listening. */
    suspend fun isDirectLinferReachable(): Boolean = pollBonsaiHealth() != null

    @Volatile
    private var cachedInstalled: Boolean? = null

    @Volatile
    private var cachedSession: LocaldSession? = null

    fun isDirectLocalMissionId(missionId: String?): Boolean =
        !missionId.isNullOrEmpty() && missionId.startsWith(DIRECT_LINFER_MISSION_PREFIX)

    fun isDirectLocalMission(row: OrbRow?): Boolean {
        if (row == null) return false
        if (isDirectLocalMissionId(row.id)) return true
        if (row.bool("direct_local_linfer") == true) return true
        if (row.str("backend", "harness", "backend_id") == DIRECT_LINFER_BACKEND) return true
        return false
    }

    fun isLocalMission(row: OrbRow?): Boolean {
        if (row == null) return false
        if (isDirectLocalMission(row)) return true
        if (row.bool("local_run_active") == true) return true
        if (row.bool("local_sync_pending") == true) return true
        if (row.str("placement_kind") == "client") return true
        return false
    }

    /**
     * Dual Local Mode selector:
     * - Returns `true` (Direct Phone HTTP `:8090`, 0 `su`, 0 SideSystem boot) when a local model
     *   is selected and the user did NOT explicitly pick `Machine = SideSystem (Local)`.
     * - Returns `false` when `Machine = SideSystem (Local)` is chosen (which runs headless `orb-locald`)
     *   or when a remote/cloud model or remote workspace is chosen.
     */
    fun shouldUseDirectPhoneMode(
        selectedModel: String,
        selectedNodeId: String,
        selectedWorkspaceId: String = "",
        isCloudService: Boolean = false
    ): Boolean = !isCloudService &&
        selectedWorkspaceId.isEmpty() &&
        isLocalNpuModel(selectedModel) &&
        selectedNodeId != LOCAL_NODE_ID

    fun shouldUseSideSystemLocalMode(
        selectedNodeId: String,
        selectedWorkspaceId: String = "",
        isCloudService: Boolean = false
    ): Boolean = !isCloudService &&
        selectedWorkspaceId.isEmpty() &&
        selectedNodeId == LOCAL_NODE_ID

    internal fun canonicalLocalModel(rawModel: String): String {
        val bare = rawModel.trim().substringAfterLast('/').ifBlank { DEFAULT_LOCAL_NPU_MODEL }
        return if (isLocalNpuModel(bare)) bare else DEFAULT_LOCAL_NPU_MODEL
    }

    internal fun parseDirectSseDataLine(rawData: String): DirectSseDelta {
        val payload = rawData.trim()
        if (payload.isEmpty()) return DirectSseDelta()
        if (payload == "[DONE]") return DirectSseDelta(done = true)
        return runCatching {
            val obj = OrbJSON.dict(OrbJSON.parse(payload)) ?: return@runCatching DirectSseDelta()
            val errVal = obj["error"]
            if (errVal != null) {
                val errDict = OrbJSON.dict(errVal)
                val msg = OrbJSON.str(errDict, "message") ?: errVal.toString()
                return@runCatching DirectSseDelta(error = msg, done = true)
            }
            val choices = OrbJSON.dictList(obj["choices"])
            val choice0 = choices.firstOrNull() ?: return@runCatching DirectSseDelta()
            val finish = (choice0["finish_reason"] as? String)?.takeIf { it.isNotBlank() && it != "null" }
            val delta = OrbJSON.dict(choice0["delta"]) ?: OrbJSON.dict(choice0["message"])
            // Preserve leading/trailing whitespace tokens verbatim (do not use OrbJSON.str which trims)
            val content = (delta?.get("content") as? String).orEmpty()
            val reasoning = (
                (delta?.get("reasoning_content") as? String)
                    ?: (delta?.get("reasoning") as? String)
                ).orEmpty()
            DirectSseDelta(
                contentDelta = content,
                reasoningDelta = reasoning,
                finishReason = finish,
                done = false
            )
        }.getOrElse { DirectSseDelta() }
    }

    /**
     * Separates `<think>...</think>` blocks (including an unclosed in-flight `<think>...` prefix
     * during SSE streaming) and explicit `reasoning_content` deltas from visible assistant text.
     */
    internal fun splitThinkingAndContent(rawContent: String, reasoningField: String = ""): Pair<String, String> {
        val thoughts = mutableListOf<String>()
        if (reasoningField.isNotBlank()) thoughts.add(reasoningField.trim())
        if (!rawContent.contains("<think>", ignoreCase = true)) {
            return thoughts.joinToString("\n\n") to rawContent
        }
        val visible = StringBuilder()
        var cursor = 0
        val lower = rawContent.lowercase(Locale.ROOT)
        while (cursor < rawContent.length) {
            val openIdx = lower.indexOf("<think>", cursor)
            if (openIdx < 0) {
                visible.append(rawContent.substring(cursor))
                break
            }
            if (openIdx > cursor) {
                visible.append(rawContent.substring(cursor, openIdx))
            }
            val bodyStart = openIdx + "<think>".length
            val closeIdx = lower.indexOf("</think>", bodyStart)
            if (closeIdx < 0) {
                val partialThought = rawContent.substring(bodyStart).trim()
                if (partialThought.isNotEmpty()) thoughts.add(partialThought)
                cursor = rawContent.length
                break
            }
            val block = rawContent.substring(bodyStart, closeIdx).trim()
            if (block.isNotEmpty()) thoughts.add(block)
            cursor = closeIdx + "</think>".length
        }
        val cleanedVisible = visible.toString().trimStart('\n', '\r')
        return thoughts.joinToString("\n\n") to cleanedVisible
    }

    private fun buildOpenAiChatPayload(
        history: List<Map<String, Any?>>,
        model: String,
        effort: String?
    ): String {
        val messagesList = mutableListOf<Map<String, String>>()
        for (item in history) {
            val role = (item["role"] as? String)?.trim()?.lowercase(Locale.ROOT).orEmpty()
            if (role !in setOf("system", "user", "assistant")) continue
            val content = (item["content"] as? String).orEmpty()
            if (content.isBlank()) continue
            messagesList.add(mapOf("role" to role, "content" to content))
        }
        val payload = linkedMapOf<String, Any?>(
            "model" to canonicalLocalModel(model),
            "messages" to messagesList,
            "stream" to true
        )
        val cleanEffort = effort?.trim()?.lowercase(Locale.ROOT).orEmpty()
        if (cleanEffort in setOf("none", "minimal", "low", "medium", "high", "max")) {
            payload["reasoning_effort"] = cleanEffort
        }
        return OrbJSON.stringify(payload)
    }

    internal suspend fun streamDirectChatCompletion(
        history: List<Map<String, Any?>>,
        model: String,
        effort: String? = null,
        onCallCreated: (Call) -> Unit = {},
        onProgress: (visibleText: String, thinkingText: String) -> Unit
    ): Pair<String, String> = withContext(Dispatchers.IO) {
        val bodyJson = buildOpenAiChatPayload(history, model, effort)
        val url = directLinferBaseUrl.trim().trimEnd('/') + "/chat/completions"
        val req = Request.Builder()
            .url(url)
            .header("Accept", "text/event-stream")
            .post(bodyJson.toRequestBody(JSON_MEDIA))
            .build()
        val call = directStreamClient.newCall(req)
        onCallCreated(call)
        call.execute().use { resp ->
            if (!resp.isSuccessful) {
                val errBody = runCatching { resp.body?.string().orEmpty() }.getOrDefault("")
                val parsedErr = OrbJSON.str(OrbJSON.dict(OrbJSON.dict(OrbJSON.parse(errBody))?.get("error")), "message")
                    ?.takeIf { it.isNotBlank() }
                val detail = parsedErr ?: errBody.take(240).ifBlank { "HTTP ${resp.code}" }
                throw OrbError("Local lean-infer (:8090) error: $detail", status = resp.code)
            }
            val body = resp.body ?: throw OrbError("Local lean-infer (:8090) returned an empty response.")
            val contentType = resp.header("Content-Type").orEmpty().lowercase(Locale.ROOT)
            val rawContentAcc = StringBuilder()
            val reasoningAcc = StringBuilder()

            if (!contentType.contains("event-stream")) {
                val full = body.string()
                val single = parseDirectSseDataLine(full)
                if (!single.error.isNullOrBlank()) {
                    throw OrbError("Local lean-infer (:8090) error: ${single.error}")
                }
                rawContentAcc.append(single.contentDelta)
                reasoningAcc.append(single.reasoningDelta)
                val (thinking, visible) = splitThinkingAndContent(rawContentAcc.toString(), reasoningAcc.toString())
                onProgress(visible, thinking)
                return@withContext visible to thinking
            }

            body.charStream().buffered().use { reader ->
                while (true) {
                    val line = reader.readLine() ?: break
                    val trimmed = line.trim()
                    if (trimmed.isEmpty() || trimmed.startsWith(":")) continue
                    if (!trimmed.startsWith("data:")) continue
                    val dataStr = trimmed.removePrefix("data:").trim()
                    val delta = parseDirectSseDataLine(dataStr)
                    if (!delta.error.isNullOrBlank()) {
                        throw OrbError("Local lean-infer (:8090) error: ${delta.error}")
                    }
                    if (delta.done) break
                    var changed = false
                    if (delta.contentDelta.isNotEmpty()) {
                        rawContentAcc.append(delta.contentDelta)
                        changed = true
                    }
                    if (delta.reasoningDelta.isNotEmpty()) {
                        reasoningAcc.append(delta.reasoningDelta)
                        changed = true
                    }
                    if (changed) {
                        val (thinking, visible) = splitThinkingAndContent(rawContentAcc.toString(), reasoningAcc.toString())
                        onProgress(visible, thinking)
                    }
                }
            }
            val (finalThinking, finalVisible) = splitThinkingAndContent(rawContentAcc.toString(), reasoningAcc.toString())
            val effectiveVisible = finalVisible.ifBlank { finalThinking }
            effectiveVisible to finalThinking
        }
    }

    private fun startDirectMissionStream(
        missionId: String,
        history: List<Map<String, Any?>>,
        model: String,
        effort: String?
    ) {
        val activeRun = ActiveDirectRun(
            state = LocalPollState(
                text = "",
                done = false,
                activities = emptyList(),
                exitCode = null,
                sessionId = missionId,
                error = null,
                thinking = ""
            )
        )
        directRuns[missionId] = activeRun
        val job = directScope.launch {
            try {
                val (finalText, finalThinking) = streamDirectChatCompletion(
                    history = history,
                    model = model,
                    effort = effort,
                    onCallCreated = { activeRun.call = it }
                ) { visible, thinking ->
                    activeRun.state = LocalPollState(
                        text = visible,
                        done = false,
                        activities = emptyList(),
                        exitCode = null,
                        sessionId = missionId,
                        error = null,
                        thinking = thinking
                    )
                }
                val nowIso = Instant.now().toString()
                val existing = directMissions[missionId]
                val nextHistory = history.toMutableList()
                if (finalText.isNotBlank()) {
                    val msgMap = mutableMapOf<String, Any?>(
                        "role" to "assistant",
                        "content" to finalText,
                        "created_at" to nowIso
                    )
                    if (finalThinking.isNotBlank()) msgMap["thinking"] = finalThinking
                    nextHistory.add(msgMap)
                }
                val nextMap = (existing?.raw ?: emptyMap()).toMutableMap().apply {
                    this["id"] = missionId
                    this["status"] = "awaiting_user"
                    this["local_run_active"] = false
                    this["direct_local_linfer"] = true
                    this["local_sync_pending"] = true
                    this["updated_at"] = nowIso
                    this["sync_text"] = finalText
                    this["history"] = nextHistory
                    remove("status_message")
                }
                directMissions[missionId] = OrbRow(missionId, nextMap)
                persistDirectMissionsToDisk()
                activeRun.state = LocalPollState(
                    text = finalText,
                    done = true,
                    activities = emptyList(),
                    exitCode = 0,
                    sessionId = missionId,
                    error = null,
                    thinking = finalThinking
                )
            } catch (ce: CancellationException) {
                commitInterruptedDirectMission(missionId, activeRun)
                throw ce
            } catch (t: Throwable) {
                val Partial = activeRun.state.text
                if (activeRun.call?.isCanceled() == true) {
                    commitInterruptedDirectMission(missionId, activeRun)
                    return@launch
                }
                val errMsg = when {
                    t is java.net.ConnectException ->
                        "Local lean-infer is not listening on 127.0.0.1:8090. Check linfer-razrd on device."
                    !t.message.isNullOrBlank() -> t.message!!
                    else -> "Local lean-infer (:8090) request failed."
                }
                val nowIso = Instant.now().toString()
                val existing = directMissions[missionId]
                val nextMap = (existing?.raw ?: emptyMap()).toMutableMap().apply {
                    this["id"] = missionId
                    this["status"] = "failed"
                    this["status_message"] = errMsg
                    this["local_run_active"] = false
                    this["direct_local_linfer"] = true
                    this["updated_at"] = nowIso
                    if (Partial.isNotBlank()) this["sync_text"] = Partial
                }
                directMissions[missionId] = OrbRow(missionId, nextMap)
                persistDirectMissionsToDisk()
                activeRun.state = LocalPollState(
                    text = Partial,
                    done = true,
                    activities = emptyList(),
                    exitCode = 1,
                    sessionId = missionId,
                    error = errMsg,
                    thinking = activeRun.state.thinking
                )
            }
        }
        activeRun.job = job
    }

    private fun commitInterruptedDirectMission(missionId: String, activeRun: ActiveDirectRun) {
        val nowIso = Instant.now().toString()
        val partial = activeRun.state.text.trim()
        val existing = directMissions[missionId]
        val baseHist = existing?.rows("history")?.map { it.raw }.orEmpty().toMutableList()
        if (partial.isNotEmpty()) {
            baseHist.add(mapOf("role" to "assistant", "content" to partial, "created_at" to nowIso))
        }
        val nextMap = (existing?.raw ?: emptyMap()).toMutableMap().apply {
            this["id"] = missionId
            this["status"] = "interrupted"
            this["local_run_active"] = false
            this["direct_local_linfer"] = true
            this["updated_at"] = nowIso
            this["history"] = baseHist
        }
        directMissions[missionId] = OrbRow(missionId, nextMap)
        persistDirectMissionsToDisk()
        activeRun.state = activeRun.state.copy(done = true, exitCode = 0, error = null)
    }

    fun launchDirectLocalMission(
        projectSlug: String,
        folder: String? = null,
        prompt: String,
        model: String,
        effort: String? = null,
        title: String
    ): OrbRow {
        ensureDirectDiskLoaded()
        val id = "$DIRECT_LINFER_MISSION_PREFIX${UUID.randomUUID()}"
        val nowIso = Instant.now().toString()
        val effectiveModel = canonicalLocalModel(model)
        val slug = projectSlug.ifBlank { "default" }
        val initialHistory = listOf(
            mapOf<String, Any?>(
                "role" to "user",
                "content" to prompt,
                "created_at" to nowIso
            )
        )
        val map = mutableMapOf<String, Any?>(
            "id" to id,
            "title" to title.ifBlank { prompt.lineSequence().firstOrNull()?.take(72) ?: "Local chat" },
            "project" to slug,
            "backend" to DIRECT_LINFER_BACKEND,
            "model_override" to effectiveModel,
            "status" to "active",
            "direct_local_linfer" to true,
            "local_run_active" to true,
            "local_sync_pending" to true,
            "created_at" to nowIso,
            "updated_at" to nowIso,
            "history" to initialHistory,
            "tags" to listOf(CLIENT_DEVICE_LABEL_TAG + deviceLabel(runCatching { android.os.Build.MODEL }.getOrNull()))
        )
        if (!folder.isNullOrBlank()) map["folder"] = folder
        if (!effort.isNullOrBlank()) map["effort"] = effort
        val row = OrbRow(id, map)
        directMissions[id] = row
        persistDirectMissionsToDisk()
        startDirectMissionStream(id, initialHistory, effectiveModel, effort)
        return row
    }

    fun sendDirectLocalFollowUp(
        mission: OrbRow,
        prompt: String,
        model: String,
        effort: String? = null,
        existingMessages: List<OrbRow> = emptyList()
    ): OrbRow {
        ensureDirectDiskLoaded()
        val id = mission.id
        directRuns.remove(id)?.let { prev ->
            runCatching { prev.call?.cancel() }
            runCatching { prev.job?.cancel() }
        }
        val nowIso = Instant.now().toString()
        val stored = directMissions[id] ?: mission
        val baseHistory = stored.rows("history").ifEmpty { existingMessages }.map { msg ->
            val r = (msg.str("role", "sender", "author") ?: "user").lowercase(Locale.ROOT)
            val normRole = if (r in setOf("user", "operator", "human")) "user" else "assistant"
            mapOf<String, Any?>(
                "role" to normRole,
                "content" to (msg.str("content", "text", "message") ?: ""),
                "created_at" to (msg.str("created_at", "timestamp") ?: nowIso)
            )
        }.filter { (it["content"] as? String)?.isNotBlank() == true }.toMutableList()

        val lastIsSameUser = baseHistory.lastOrNull()?.let {
            it["role"] == "user" && (it["content"] as? String)?.trim() == prompt.trim()
        } == true
        if (!lastIsSameUser) {
            baseHistory.add(
                mapOf(
                    "role" to "user",
                    "content" to prompt,
                    "created_at" to nowIso
                )
            )
        }
        val effectiveModel = canonicalLocalModel(model.ifBlank { stored.str("model_override", "model").orEmpty() })
        val effectiveEffort = effort?.ifBlank { null } ?: stored.str("effort")
        val updatedMap = stored.raw.toMutableMap().apply {
            this["id"] = id
            this["backend"] = DIRECT_LINFER_BACKEND
            this["model_override"] = effectiveModel
            if (!effectiveEffort.isNullOrBlank()) this["effort"] = effectiveEffort
            this["status"] = "active"
            this["direct_local_linfer"] = true
            this["local_run_active"] = true
            this["local_sync_pending"] = true
            this["updated_at"] = nowIso
            this["history"] = baseHistory
            remove("status_message")
        }
        val updatedRow = OrbRow(id, updatedMap)
        directMissions[id] = updatedRow
        persistDirectMissionsToDisk()
        startDirectMissionStream(id, baseHistory, effectiveModel, effectiveEffort)
        return updatedRow
    }

    fun getDirectBtwTurns(parentId: String): List<OrbSideAgent.Turn> {
        directBtwTurns[parentId]?.let { return it }
        val loaded = runCatching {
            val arr = OrbJSON.dictList(OrbDisk.read("direct_btw_$parentId"))
            arr.mapNotNull { item ->
                val id = OrbJSON.str(item, "id") ?: return@mapNotNull null
                val q = OrbJSON.str(item, "question") ?: return@mapNotNull null
                val a = OrbJSON.str(item, "answer") ?: return@mapNotNull null
                OrbSideAgent.Turn(
                    id = id,
                    question = q,
                    answer = a,
                    narration = emptyList(),
                    at = OrbJSON.str(item, "at").orEmpty(),
                    missionId = parentId
                )
            }
        }.getOrDefault(emptyList())
        directBtwTurns[parentId] = loaded
        return loaded
    }

    suspend fun askDirectBtwQuestion(
        parentId: String,
        question: String,
        contextTurns: List<OrbTurn>,
        priorTurns: List<OrbSideAgent.Turn>,
        model: String = DEFAULT_LOCAL_NPU_MODEL,
        onProgress: (answer: String, thinking: String) -> Unit = { _, _ -> }
    ): OrbSideAgent.Turn {
        val ctxText = OrbSideAgent.context(contextTurns)
        val sideHist = if (priorTurns.isEmpty()) "" else {
            "\n\nEarlier side questions:\n" +
                priorTurns.takeLast(4).joinToString("\n\n") { "Q: ${it.question}\nA: ${it.answer}" }
        }
        val userContent = buildString {
            if (ctxText.isNotBlank() || sideHist.isNotBlank()) {
                append("<main_conversation_context>\n")
                append(ctxText.takeLast(12_000))
                append(sideHist)
                append("\n</main_conversation_context>\n\n")
            }
            append("Side question:\n")
            append(question.trim())
        }
        val history = listOf(
            mapOf<String, Any?>(
                "role" to "system",
                "content" to "You are a concise /btw side assistant answering a quick side question about the conversation context without modifying the main thread."
            ),
            mapOf<String, Any?>(
                "role" to "user",
                "content" to userContent
            )
        )
        val (answer, _) = streamDirectChatCompletion(
            history = history,
            model = model,
            onProgress = onProgress
        )
        val nowIso = Instant.now().toString()
        val turn = OrbSideAgent.Turn(
            id = "btw:$parentId:${UUID.randomUUID()}",
            question = question.trim(),
            answer = answer.trim(),
            narration = emptyList(),
            at = nowIso,
            missionId = parentId
        )
        val updated = getDirectBtwTurns(parentId) + turn
        directBtwTurns[parentId] = updated
        if (directDiskPersistenceEnabled) {
            directScope.launch {
                runCatching {
                    OrbDisk.write(
                        "direct_btw_$parentId",
                        updated.map {
                            mapOf(
                                "id" to it.id,
                                "question" to it.question,
                                "answer" to it.answer,
                                "at" to it.at
                            )
                        }
                    )
                }
            }
        }
        return turn
    }

    /** Fast non-root check: only enables SideSystem integration when the companion app is present. */
    fun isInstalled(context: Context): Boolean {
        cachedInstalled?.let { return it }
        val present = SIDESYSTEM_PKGS.any { pkg ->
            runCatching {
                context.packageManager.getPackageInfo(pkg, PackageManager.PackageInfoFlags.of(0))
                true
            }.getOrDefault(false)
        } || File(CTL_BIN).exists()
        cachedInstalled = present
        return present
    }

    private fun runSuCommand(cmd: String, timeoutSec: Long = 35L): String {
        val proc = ProcessBuilder("su", "-c", cmd)
            .redirectErrorStream(false)
            .start()
        val stdout = proc.inputStream.bufferedReader().readText()
        val stderr = proc.errorStream.bufferedReader().readText()
        if (!proc.waitFor(timeoutSec, TimeUnit.SECONDS)) {
            proc.destroyForcibly()
            throw OrbError("SideSystem timed out starting headless NixOS.")
        }
        if (proc.exitValue() != 0) {
            val detail = stderr.trim().ifEmpty { stdout.trim() }.ifEmpty { "exit ${proc.exitValue()}" }
            if (detail.contains("permission denied", ignoreCase = true) || proc.exitValue() == 13) {
                throw OrbError("Root permission denied for Orb. Grant superuser access to Orb in Magisk, or select 'razr' / 'Orb Core' in Machine.")
            }
            throw OrbError("SideSystem failed: $detail")
        }
        return stdout.trim()
    }

    /**
     * Ensures the NixOS SideSystem container and headless `orb-locald` daemon are
     * running (without starting Hyprland/wayvnc desktop) and returns connection info.
     */
    suspend fun ensureLocald(): LocaldSession = withContext(Dispatchers.IO) {
        val out = runSuCommand("$CTL_BIN orb-locald start")
        val line = out.lineSequence().map { it.trim() }.lastOrNull { it.startsWith("{") }
            ?: throw OrbError("Unexpected SideSystem response: $out")
        val obj = JSONObject(line)
        if (!obj.optBoolean("running", false)) {
            throw OrbError("Headless orb-locald is not running in SideSystem.")
        }
        val port = obj.optInt("port", 19579)
        val token = obj.optString("token", "")
        val hostname = obj.optString("hostname", "razr").ifBlank { "razr" }
        if (token.length < 32) {
            throw OrbError("SideSystem orb-locald returned an invalid token.")
        }
        LocaldSession(port = port, token = token, hostname = hostname).also {
            cachedSession = it
        }
    }

    private suspend fun rpcAuto(command: String, args: JSONObject = JSONObject()): Any? {
        val current = cachedSession ?: ensureLocald()
        return try {
            rpc(current, command, args)
        } catch (e: java.io.IOException) {
            cachedSession = null
            val refreshed = ensureLocald()
            rpc(refreshed, command, args)
        }
    }

    internal fun parsePollStateJson(raw: String): LocalPollState? = runCatching {
        if (raw.isBlank()) return@runCatching null
        val obj = OrbJSON.dict(OrbJSON.parse(raw)) ?: return@runCatching null
        val text = (obj["text"] as? String).orEmpty()
        val done = OrbJSON.bool(obj, "done") == true
        val exitCode = (obj["exit_code"] as? Number)?.toInt()
        val sessionId = OrbJSON.str(obj, "session_id")?.takeIf { it.isNotBlank() && it != "null" }
        val error = OrbJSON.str(obj, "error")?.takeIf { it.isNotBlank() && it != "null" }
        val activities = OrbJSON.dictList(obj["activities"])
        LocalPollState(
            text = text,
            done = done,
            activities = activities,
            exitCode = exitCode,
            sessionId = sessionId,
            error = error
        )
    }.getOrNull()

    suspend fun pollLocalRun(missionId: String): LocalPollState? {
        if (isDirectLocalMissionId(missionId) || directRuns.containsKey(missionId)) {
            return directRuns[missionId]?.state
        }
        return runCatching {
            val raw = rpcAuto("local_agents_poll", JSONObject().put("id", missionId)) ?: return@runCatching null
            parsePollStateJson(raw.toString())
        }.getOrNull()
    }

    suspend fun fetchLocalOrigin(core: OrbCore, missionId: String): OrbRow? {
        if (isDirectLocalMissionId(missionId)) {
            ensureDirectDiskLoaded()
            return directMissions[missionId]
        }
        return runCatching {
            val connObj = JSONObject()
                .put("api_url", core.baseURL)
                .put("token", core.token.orEmpty())
            val arr = rpcAuto("local_origin_list", JSONObject().put("connection", connObj)) as? JSONArray
                ?: return@runCatching null
            for (i in 0 until arr.length()) {
                val item = arr.optJSONObject(i) ?: continue
                if (item.optString("id") == missionId) {
                    val dict = OrbJSON.dict(OrbJSON.parse(item.toString())) ?: return@runCatching null
                    return@runCatching OrbRow(dict)
                }
            }
            null
        }.getOrNull()
    }

    suspend fun stopLocalRun(missionId: String): Boolean {
        if (isDirectLocalMissionId(missionId) || directRuns.containsKey(missionId)) {
            val run = directRuns[missionId] ?: return false
            runCatching { run.call?.cancel() }
            runCatching { run.job?.cancel() }
            commitInterruptedDirectMission(missionId, run)
            return true
        }
        return runCatching {
            rpcAuto("local_agents_stop", JSONObject().put("id", missionId))
            true
        }.getOrDefault(false)
    }

    suspend fun sendLocalFollowUp(
        core: OrbCore,
        mission: OrbRow,
        prompt: String,
        model: String,
        sessionId: String? = null
    ): OrbRow {
        if (isDirectLocalMission(mission)) {
            return sendDirectLocalFollowUp(mission = mission, prompt = prompt, model = model)
        }
        val session = cachedSession ?: ensureLocald()
        val agents = scanAgents(session)
        val effectiveBackend = mission.str("backend", "harness", "backend_id").orEmpty().ifBlank { "opencode" }
        val agent = agents.firstOrNull { it.id == effectiveBackend }
        val binPath = agent?.path?.takeIf { agent.installed }
            ?: (if (effectiveBackend == "pi") "/home/thomas/.local/bin/pi" else null)
            ?: throw OrbError("$effectiveBackend CLI is not installed in NixOS SideSystem.")

        val cwd = mission.str("working_directory").orEmpty().ifBlank {
            val slug = mission.str("project").orEmpty().ifBlank { "default" }
            (rpc(session, "local_agents_workspace", JSONObject().put("project", slug)) as? String)
                ?.takeIf { it.isNotBlank() }
                ?: "/home/thomas/.orb/workspaces/$slug"
        }

        val requestObj = JSONObject()
            .put("id", mission.id)
            .put("harness", effectiveBackend)
            .put("bin", binPath)
            .put("cwd", cwd)
            .put("prompt", prompt)
            .put("session_id", sessionId?.takeIf { it.isNotBlank() } ?: JSONObject.NULL)
            .put("image_paths", JSONArray())
        val rawModel = model.ifBlank { mission.str("model_override", "model", "model_id").orEmpty() }
        val configuredModels = if (effectiveBackend.equals("opencode", ignoreCase = true) && isLocalNpuModel(rawModel)) {
            discoverOpenCodeModels(session, binPath)
        } else emptyList()
        val effectiveModel = resolveLocalModel(effectiveBackend, rawModel, configuredModels)
        if (effectiveModel.isNotBlank()) requestObj.put("model", effectiveModel)

        val connObj = JSONObject()
            .put("api_url", core.baseURL)
            .put("token", core.token.orEmpty())

        val args = JSONObject()
            .put("request", requestObj)
            .put("connection", connObj)

        rpc(session, "local_run_launch", args)
        val updated = mission.raw.toMutableMap()
        updated["status"] = "active"
        updated["local_run_active"] = true
        updated["updated_at"] = java.time.Instant.now().toString()
        updated.remove("status_message")
        return OrbRow(mission.id, updated)
    }

    suspend fun rpc(session: LocaldSession, command: String, args: JSONObject = JSONObject()): Any? =
        withContext(Dispatchers.IO) {
            val payload = JSONObject()
                .put("command", command)
                .put("args", args)
                .toString()
            val req = Request.Builder()
                .url("http://127.0.0.1:${session.port}/__orb_rpc")
                .header("X-Orb-Token", session.token)
                .post(payload.toRequestBody(JSON_MEDIA))
                .build()
            httpClient.newCall(req).execute().use { resp ->
                val text = resp.body?.string().orEmpty()
                val parsed = runCatching { JSONObject(text) }.getOrNull()
                if (!resp.isSuccessful) {
                    val err = parsed?.optString("error")?.takeIf { it.isNotBlank() } ?: "HTTP ${resp.code}"
                    throw OrbError("SideSystem orb-locald error: $err")
                }
                val err = parsed?.optString("error")?.takeIf { it.isNotBlank() }
                if (err != null) throw OrbError(err)
                parsed?.opt("result")
            }
        }

    suspend fun scanAgents(session: LocaldSession): List<LocalAgent> {
        val arr = rpc(session, "local_agents_scan") as? JSONArray ?: return emptyList()
        return buildList {
            for (i in 0 until arr.length()) {
                val o = arr.optJSONObject(i) ?: continue
                add(
                    LocalAgent(
                        id = o.optString("id"),
                        bin = o.optString("bin"),
                        path = o.optString("path").takeIf { it.isNotBlank() && it != "null" },
                        version = o.optString("version").takeIf { it.isNotBlank() && it != "null" },
                        installed = o.optBoolean("installed", false),
                        authError = o.optString("auth_error").takeIf { it.isNotBlank() && it != "null" }
                    )
                )
            }
        }
    }

    /** How other devices name this phone for missions it runs (docs/client-placement-device.md). */
    fun deviceLabel(model: String?): String =
        model?.filter { it >= ' ' && it != '\u007F' }?.trim()?.take(64)?.takeIf { it.isNotEmpty() } ?: "Phone"

    fun isLocalNpuModel(model: String): Boolean {
        val m = model.trim().lowercase(Locale.ROOT)
        if (m.isEmpty()) return false
        val bare = m.substringAfterLast('/')
        return m in LOCAL_NPU_MODEL_ALIASES ||
            (m.contains('/') && (
                m.startsWith("local-npu/") ||
                    m.startsWith("bonsai-local/") ||
                    m.startsWith("lean-infer/") ||
                    m.startsWith("linfer/")
                ) && bare in LOCAL_NPU_MODEL_ALIASES) ||
            m.startsWith("local-npu/") ||
            m.startsWith("bonsai-local/") ||
            m.startsWith("lean-infer/") ||
            m.startsWith("linfer/") ||
            m.startsWith("ternary-bonsai-")
    }

    fun matchesLocalNpuQuery(query: String): Boolean {
        val q = query.trim().lowercase(Locale.ROOT)
        if (q.isEmpty()) return true
        return DEFAULT_LOCAL_NPU_LABEL.lowercase(Locale.ROOT).contains(q) ||
            DEFAULT_LOCAL_NPU_SUBTITLE.lowercase(Locale.ROOT).contains(q) ||
            LOCAL_NPU_MODEL_ALIASES.any { it.contains(q) } ||
            "heretic".contains(q) ||
            "uncensored".contains(q) ||
            "linfer".contains(q) ||
            "lean-infer".contains(q) ||
            "local npu".contains(q) ||
            "bonsai".contains(q)
    }

    /**
     * Resolves the model argument sent to `orb-locald`. Older/current `orb-locald` builds
     * unconditionally prepend `orb/` to any non-empty model passed to `pi` (`--model orb/<m>`),
     * which fails for local NPU providers such as `bonsai-local/qwen4-35b-a3b-heretic-v3`.
     * Omitting the override lets `pi` use its configured local default from `~/.pi/agent/settings.json`.
     * For `opencode`, when `availableModels` from `local_opencode_models` is supplied, resolve a
     * local NPU alias against the device's configured provider-prefixed ID so devices whose
     * `opencode.json` still registers a legacy alias keep working offline.
     */
    internal fun resolveLocalModel(
        backend: String,
        model: String,
        availableModels: List<String> = emptyList()
    ): String {
        val trimmed = model.trim()
        if (trimmed.isEmpty()) return ""
        if (backend.equals("pi", ignoreCase = true) && isLocalNpuModel(trimmed)) {
            return ""
        }
        if (backend.equals("opencode", ignoreCase = true) && isLocalNpuModel(trimmed) && availableModels.isNotEmpty()) {
            val lower = trimmed.lowercase(Locale.ROOT)
            val bare = lower.substringAfterLast('/')
            availableModels.firstOrNull { it.trim().equals(trimmed, ignoreCase = true) }?.let { return it.trim() }
            availableModels.firstOrNull { cand ->
                val c = cand.trim().lowercase(Locale.ROOT)
                c.endsWith("/$bare") && isLocalNpuModel(c)
            }?.let { return it.trim() }
            availableModels.firstOrNull { cand ->
                val c = cand.trim().lowercase(Locale.ROOT)
                isLocalNpuModel(c) || c.substringAfterLast('/') in LOCAL_NPU_MODEL_ALIASES
            }?.let { return it.trim() }
        }
        return trimmed
    }

    private suspend fun discoverOpenCodeModels(session: LocaldSession, binPath: String): List<String> =
        runCatching {
            val arr = rpc(session, "local_opencode_models", JSONObject().put("path", binPath)) as? JSONArray
                ?: return@runCatching emptyList()
            buildList {
                for (i in 0 until arr.length()) {
                    val pair = arr.optJSONArray(i) ?: continue
                    val id = pair.optString(0).trim()
                    if (id.isNotEmpty()) add(id)
                }
            }
        }.getOrDefault(emptyList())

    /** Both `pi` and `opencode` support the local lean-infer NPU; preserve them instead of switching harnesses. */
    internal fun resolveLocalNpuBackend(currentBackend: String): String =
        if (currentBackend.lowercase(Locale.ROOT) in setOf("pi", "opencode")) currentBackend.lowercase(Locale.ROOT) else "opencode"

    suspend fun launchLocalMission(
        core: OrbCore,
        projectSlug: String,
        prompt: String,
        backend: String,
        model: String,
        title: String,
        permissionMode: String? = null
    ): OrbRow {
        val session = ensureLocald()
        val agents = scanAgents(session)
        val effectiveBackend = backend.ifBlank { "claudecode" }
        val agent = agents.firstOrNull { it.id == effectiveBackend }
        val binPath = agent?.path?.takeIf { agent.installed }
            ?: (if (effectiveBackend == "pi") "/home/thomas/.local/bin/pi" else null)
            ?: throw OrbError("$effectiveBackend CLI is not installed in NixOS SideSystem.")

        val slug = projectSlug.ifBlank { "default" }
        val cwd = (rpc(session, "local_agents_workspace", JSONObject().put("project", slug)) as? String)
            ?.takeIf { it.isNotBlank() }
            ?: "/home/thomas/.orb/workspaces/$slug"

        val requestObj = JSONObject()
            .put("id", "")
            .put("harness", effectiveBackend)
            .put("bin", binPath)
            .put("cwd", cwd)
            .put("prompt", prompt)
            .put("session_id", JSONObject.NULL)
            .put("image_paths", JSONArray())
        val configuredModels = if (effectiveBackend.equals("opencode", ignoreCase = true) && isLocalNpuModel(model)) {
            discoverOpenCodeModels(session, binPath)
        } else emptyList()
        val resolvedModel = resolveLocalModel(effectiveBackend, model, configuredModels)
        if (resolvedModel.isNotBlank()) requestObj.put("model", resolvedModel)
        if (!permissionMode.isNullOrBlank() && effectiveBackend == "claudecode") {
            requestObj.put("permission_mode", permissionMode)
        }

        val draftObj = JSONObject()
            .put("key", UUID.randomUUID().toString())
            .put("title", title.ifBlank { prompt.lineSequence().firstOrNull()?.take(72) ?: "Local mission" })
            .put("project", slug)
            .put("prompt", prompt)
            .put("tags", JSONArray().put(CLIENT_DEVICE_LABEL_TAG + deviceLabel(android.os.Build.MODEL)))

        val connObj = JSONObject()
            .put("api_url", core.baseURL)
            .put("token", core.token.orEmpty())

        val args = JSONObject()
            .put("request", requestObj)
            .put("draft", draftObj)
            .put("connection", connObj)

        val raw = rpc(session, "local_origin_launch", args)
        val dict = OrbJSON.dict(OrbJSON.parse(raw?.toString() ?: "{}"))
            ?: throw OrbError("SideSystem orb-locald did not return a mission.")
        return OrbRow(dict)
    }
}

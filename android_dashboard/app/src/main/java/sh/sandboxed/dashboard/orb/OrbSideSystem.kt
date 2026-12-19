package sh.sandboxed.dashboard.orb

import android.content.Context
import android.content.pm.PackageManager
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.withContext
import okhttp3.MediaType.Companion.toMediaType
import okhttp3.OkHttpClient
import okhttp3.Request
import okhttp3.RequestBody.Companion.toRequestBody
import org.json.JSONArray
import org.json.JSONObject
import java.io.File
import java.util.Locale
import java.util.UUID
import java.util.concurrent.TimeUnit

/**
 * Headless NixOS SideSystem bridge (`com.th0rgal.sidesystem`) for running local
 * Orb agents (Claude Code, OpenCode, Codex) directly inside the phone's NixOS
 * container via `orb-locald` without starting the Hyprland/VNC desktop.
 */
object OrbSideSystem {
    const val LOCAL_NODE_ID = "local"
    const val LOCAL_LABEL = "SideSystem (Local)"
    const val DEFAULT_LOCAL_NPU_MODEL = "qwen4-35b-a3b-linfer"
    const val DEFAULT_LOCAL_NPU_LABEL = "Qwen4 35B · Local NPU"
    const val DEFAULT_LOCAL_NPU_SUBTITLE = "On-device · Hexagon V79 + Adreno + Oryon · Free"
    const val LEGACY_BONSAI_MODEL = "ternary-bonsai-2.5-27b"
    const val LEGACY_BONSAI_LABEL = "Bonsai 27B · Local NPU"
    val LOCAL_NPU_MODEL_ALIASES: Set<String> = setOf(
        DEFAULT_LOCAL_NPU_MODEL,
        "qwen4-35b-a3b-tri",
        "qwen4-35b-a3b",
        "qwen4-35b-a3b-engram",
        LEGACY_BONSAI_MODEL
    )
    private val SIDESYSTEM_PKGS = listOf("md.thomas.sidesystem", "com.th0rgal.sidesystem")
    private const val CTL_BIN = "/data/local/nixos/bin/sidesystem-ctl"
    private val JSON_MEDIA = "application/json; charset=utf-8".toMediaType()

    private val httpClient: OkHttpClient by lazy {
        OkHttpClient.Builder()
            .connectTimeout(10, TimeUnit.SECONDS)
            .readTimeout(60, TimeUnit.SECONDS)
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
        val error: String?
    )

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
            val req = Request.Builder().url("http://127.0.0.1:8090/health").get().build()
            healthClient.newCall(req).execute().use { resp ->
                if (!resp.isSuccessful) return@runCatching null
                parseBonsaiHealthJson(resp.body?.string().orEmpty())
            }
        }.getOrNull()
    }

    @Volatile
    private var cachedInstalled: Boolean? = null

    @Volatile
    private var cachedSession: LocaldSession? = null

    fun isLocalMission(row: OrbRow?): Boolean {
        if (row == null) return false
        if (row.bool("local_run_active") == true) return true
        if (row.bool("local_sync_pending") == true) return true
        if (row.str("placement_kind") == "client") return true
        return false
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

    suspend fun pollLocalRun(missionId: String): LocalPollState? = runCatching {
        val raw = rpcAuto("local_agents_poll", JSONObject().put("id", missionId)) ?: return@runCatching null
        parsePollStateJson(raw.toString())
    }.getOrNull()

    suspend fun fetchLocalOrigin(core: OrbCore, missionId: String): OrbRow? = runCatching {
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

    suspend fun stopLocalRun(missionId: String): Boolean = runCatching {
        rpcAuto("local_agents_stop", JSONObject().put("id", missionId))
        true
    }.getOrDefault(false)

    suspend fun sendLocalFollowUp(
        core: OrbCore,
        mission: OrbRow,
        prompt: String,
        model: String,
        sessionId: String? = null
    ): OrbRow {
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
        return m in LOCAL_NPU_MODEL_ALIASES ||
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
            "linfer".contains(q) ||
            "lean-infer".contains(q) ||
            "local npu".contains(q) ||
            "bonsai".contains(q)
    }

    /**
     * Resolves the model argument sent to `orb-locald`. Older/current `orb-locald` builds
     * unconditionally prepend `orb/` to any non-empty model passed to `pi` (`--model orb/<m>`),
     * which fails for local NPU providers such as `bonsai-local/qwen4-35b-a3b-tri`.
     * Omitting the override lets `pi` use its configured local default from `~/.pi/agent/settings.json`.
     * For `opencode`, when `availableModels` from `local_opencode_models` is supplied, resolve a
     * local NPU alias against the device's configured provider-prefixed ID so devices whose
     * `opencode.json` still registers a legacy alias (e.g. `bonsai-local/qwen4-35b-a3b-tri`) keep
     * working offline.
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

    /** Both `pi` and `opencode` support the local Tri-Engine NPU; preserve them instead of switching harnesses. */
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

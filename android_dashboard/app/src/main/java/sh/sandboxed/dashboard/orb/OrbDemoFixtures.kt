package sh.sandboxed.dashboard.orb

import java.net.URI
import java.net.URLDecoder
import java.time.Instant

/** Supported offline demo presets mirroring desktop `--demo=showcase|stress`. */
enum class OrbDemoPreset(val wire: String) {
    SHOWCASE("showcase"),
    STRESS("stress");

    companion object {
        fun parse(raw: String?): OrbDemoPreset? {
            val normalized = raw?.trim()?.lowercase() ?: return null
            return entries.firstOrNull { it.wire == normalized }
        }
    }
}

/**
 * Process-wide offline demo mode state.
 * Pure JVM (no Android framework types) so unit tests can verify parsing,
 * fixture determinism, and zero credential/storage mutation directly.
 */
object OrbDemoMode {
    @Volatile
    var activePreset: OrbDemoPreset? = null

    val isActive: Boolean
        get() = activePreset != null

    /**
     * Parses a demo preset from deep link query parameters:
     * - `?demo=1&preset=showcase|stress`
     * - `?demo=true&preset=stress`
     * - `?demo=showcase|stress`
     * - `?demo=1` (defaults to [OrbDemoPreset.SHOWCASE])
     */
    fun parseDeepLink(raw: String?): OrbDemoPreset? {
        val uri = try {
            URI(raw?.trim() ?: return null)
        } catch (_: java.net.URISyntaxException) {
            return null
        }
        val query = parseQuery(uri.rawQuery)
        val demoParam = query["demo"]
        val demoAsPreset = OrbDemoPreset.parse(demoParam)
        val enabled = demoAsPreset != null || isTruthy(demoParam)
        if (!enabled) return null
        return OrbDemoPreset.parse(query["preset"]) ?: demoAsPreset ?: OrbDemoPreset.SHOWCASE
    }

    /** Resolves an active demo preset from the `orb_demo_preset` launch extra or deep link URI. */
    fun resolvePreset(extraPreset: String?, dataString: String?): OrbDemoPreset? =
        OrbDemoPreset.parse(extraPreset) ?: parseDeepLink(dataString)

    private fun isTruthy(raw: String?): Boolean {
        val normalized = raw?.trim()?.lowercase() ?: return false
        return normalized == "1" || normalized == "true" || normalized == "yes" || normalized == "on"
    }

    private fun parseQuery(raw: String?): Map<String, String> {
        if (raw.isNullOrEmpty()) return emptyMap()
        val out = LinkedHashMap<String, String>()
        for (pair in raw.split('&')) {
            if (pair.isEmpty()) continue
            val i = pair.indexOf('=')
            val k = URLDecoder.decode((if (i < 0) pair else pair.substring(0, i)).replace("+", "%2B"), Charsets.UTF_8)
            val v = if (i < 0) "" else URLDecoder.decode(pair.substring(i + 1), Charsets.UTF_8)
            out.putIfAbsent(k, v)
        }
        return out
    }
}

/** Complete deterministic offline fixture payload for one demo preset. */
data class OrbDemoBundle(
    val preset: OrbDemoPreset,
    val defaultMissionId: String,
    val health: OrbDict,
    val authMe: OrbDict,
    val projects: List<OrbDict>,
    val missions: List<OrbDict>,
    val eventsByMission: Map<String, List<OrbDict>>,
    val queuedByMission: Map<String, List<OrbDict>>,
    val providers: List<OrbDict>,
    val providerUsage: Map<String, OrbDict>,
    val routingChains: List<OrbDict>,
    val routingHealth: List<OrbDict>,
    val backends: List<OrbDict>,
    val backendModels: OrbDict,
    val remoteNodes: OrbDict,
    val workspaces: List<OrbDict>,
    val assistantStatus: OrbDict,
    val inboxState: OrbDict,
    val inboxDigests: Map<String, OrbDict>,
    val approvalQueue: List<OrbDict>,
    val btwHistoryByMission: Map<String, List<OrbDict>>,
    val resourcesOverview: OrbDict,
) {
    /**
     * Deterministic offline API router for demo mode.
     * Handles read endpoints from fixture data and returns synthetic success
     * for mutations without performing any network call or disk write.
     */
    fun route(method: String, path: String, body: Any? = null): Any {
        val upperMethod = method.uppercase()
        val qIdx = path.indexOf('?')
        val cleanPath = (if (qIdx >= 0) path.substring(0, qIdx) else path).let {
            if (it.startsWith("/")) it else "/$it"
        }
        val query = if (qIdx >= 0) parseQuery(path.substring(qIdx + 1)) else emptyMap()
        val decodedPath = try {
            URLDecoder.decode(cleanPath, Charsets.UTF_8)
        } catch (_: Throwable) {
            cleanPath
        }

        if (upperMethod == "GET" || upperMethod == "HEAD") {
            return routeGet(decodedPath, query)
        }
        return routeMutation(upperMethod, decodedPath, body)
    }

    private fun routeGet(path: String, query: Map<String, String>): Any {
        if (path == "/api/health") return health
        if (path == "/api/auth/me") return authMe
        if (path == "/api/auth/status") return mapOf("auth_mode" to "single_tenant", "authenticated" to true)
        if (path == "/api/projects") return mapOf("projects" to projects)
        if (path == "/api/workspaces") return workspaces
        if (path == "/api/backends") return backends
        if (path == "/api/providers/backend-models") return mapOf("backends" to backendModels)
        if (path == "/api/ai/providers") return mapOf("providers" to providers)
        if (path == "/api/ai/providers/usage") return mapOf("entries" to providerUsage)
        if (path.startsWith("/api/ai/providers/") && path.endsWith("/usage")) {
            val pid = path.removePrefix("/api/ai/providers/").removeSuffix("/usage").trim('/')
            return providerUsage[pid] ?: mapOf("status" to "connected")
        }
        if (path == "/api/model-routing/health") return routingHealth
        if (path == "/api/model-routing/chains") return mapOf("chains" to routingChains)
        if (path == "/api/remote-nodes") return remoteNodes
        if (path == "/api/system/hermes-assistant/status") return assistantStatus
        if (path == "/api/control/inbox-state") return inboxState
        if (path.startsWith("/api/approvals/queue")) return mapOf("items" to approvalQueue, "desktop_controls" to emptyList<OrbDict>())
        if (path == "/api/approvals/devices") return mapOf("mode" to "off", "devices" to emptyList<OrbDict>())
        if (path == "/api/privilege-access") return mapOf("bunker_state" to 0, "requests" to emptyList<OrbDict>(), "bunker_incidents" to emptyList<OrbDict>())
        if (path == "/api/mesh/status") return mapOf("bunker_state" to 0, "enabled" to false)
        if (path.startsWith("/api/mission-access")) return mapOf("requests" to emptyList<OrbDict>(), "audit" to emptyList<OrbDict>())
        if (path == "/api/bitwarden/requests" || path == "/api/bitwarden/pending") return mapOf("requests" to emptyList<OrbDict>())
        if (path == "/api/cloud/accounts") return mapOf("items" to emptyList<OrbDict>())
        if (path == "/api/cloud/usage") return mapOf("accounts" to emptyMap<String, Any?>())
        if (path == "/api/resources/overview") return resourcesOverview
        if (path == "/api/telemetry/status") return mapOf("active" to false, "enabled" to false)

        if (path == "/api/control/queue") {
            val mid = query["mission_id"]?.trim()
            val items = if (!mid.isNullOrEmpty()) {
                queuedByMission[mid].orEmpty()
            } else {
                queuedByMission.values.flatten()
            }
            return mapOf("items" to items, "revision" to 1)
        }

        if (path == "/api/control/missions") {
            val limit = query["limit"]?.toIntOrNull()?.coerceAtLeast(1) ?: missions.size
            val projectFilter = query["project"]?.trim()?.lowercase()
            val filtered = if (!projectFilter.isNullOrEmpty()) {
                missions.filter { OrbJSON.str(it, "project")?.lowercase() == projectFilter }
            } else {
                missions
            }
            return filtered.take(limit)
        }

        if (path.startsWith("/api/control/missions/")) {
            val rest = path.removePrefix("/api/control/missions/")
            val segments = rest.split('/').filter { it.isNotEmpty() }
            if (segments.isEmpty()) return emptyMap<String, Any?>()
            val mid = segments[0]
            val mission = missions.firstOrNull { OrbJSON.str(it, "id") == mid }
            val sub = segments.drop(1).joinToString("/")
            val allEvents = eventsByMission[mid].orEmpty()
            return when (sub) {
                "" -> mission ?: emptyMap<String, Any?>()
                "events" -> mapOf("events" to filterEvents(allEvents, query))
                "open" -> {
                    val events = filterEvents(allEvents, query)
                    mapOf(
                        "protocol" to 1,
                        "mission" to (mission ?: emptyMap<String, Any?>()),
                        "events" to events,
                        "spine" to emptyList<OrbDict>(),
                        "has_more" to false,
                        "spine_has_more" to false,
                    )
                }
                "snapshot" -> mapOf(
                    "profile" to (query["profile"] ?: "presentation"),
                    "revision" to (OrbJSON.int(mission, "state_revision") ?: 1),
                    "activity" to "",
                    "events" to allEvents.filter {
                        (OrbJSON.str(it, "event_type") ?: "") in setOf("user_message", "assistant_message", "assistant_message_canonical")
                    },
                )
                "btw", "btw/history" -> mapOf("items" to btwHistoryByMission[mid].orEmpty())
                else -> emptyMap<String, Any?>()
            }
        }

        if (path.startsWith("/api/projects/")) {
            val rest = path.removePrefix("/api/projects/")
            return when {
                rest.endsWith("/files") -> mapOf("entries" to emptyList<OrbDict>())
                rest.endsWith("/file") -> mapOf("content" to "# Demo project\n\nOffline fixture document.\n", "revision" to 1)
                rest.endsWith("/context/manifest") -> mapOf("revision" to 1, "entries" to emptyMap<String, Any?>())
                else -> emptyMap<String, Any?>()
            }
        }

        return emptyMap<String, Any?>()
    }

    private fun routeMutation(method: String, path: String, body: Any?): Any {
        if (path.endsWith("/inbox-digest")) {
            val mid = path.removePrefix("/api/control/missions/").substringBefore('/')
            return inboxDigests[mid] ?: emptyMap<String, Any?>()
        }
        if (path == "/api/control/message") {
            val dict = OrbJSON.dict(body)
            val key = OrbJSON.str(dict, "idempotency_key", "client_message_id") ?: "demo-msg-ok"
            return mapOf("id" to key, "queued" to false, "demo" to true)
        }
        if (path.startsWith("/api/control/queue/")) {
            return mapOf("ok" to true, "demo" to true)
        }
        if (path.startsWith("/api/control/inbox-state/")) {
            return mapOf("ok" to true, "demo" to true)
        }
        if (path == "/api/telemetry/events") {
            return mapOf("enabled" to false, "accepted" to 0)
        }
        if (method == "DELETE") {
            return mapOf("ok" to true, "demo" to true)
        }
        return mapOf("ok" to true, "demo" to true)
    }

    private fun filterEvents(events: List<OrbDict>, query: Map<String, String>): List<OrbDict> {
        var rows = events
        val typesParam = query["types"]?.trim()
        if (!typesParam.isNullOrEmpty()) {
            val allowed = typesParam.split(',').map { it.trim() }.filter { it.isNotEmpty() }.toSet()
            if (allowed.isNotEmpty()) {
                rows = rows.filter { (OrbJSON.str(it, "event_type") ?: "") in allowed }
            }
        }
        val sinceSeq = query["since_seq"]?.toLongOrNull()
        val beforeSeq = query["before_seq"]?.toLongOrNull()
        val limit = query["limit"]?.toIntOrNull()?.coerceAtLeast(1)
        return when {
            beforeSeq != null -> {
                val earlier = rows.filter { ((it["sequence"] as? Number)?.toLong() ?: 0L) < beforeSeq }
                if (limit != null) earlier.takeLast(limit) else earlier
            }
            sinceSeq != null -> {
                val newer = rows.filter { ((it["sequence"] as? Number)?.toLong() ?: 0L) > sinceSeq }
                if (limit != null) newer.take(limit) else newer
            }
            limit != null -> rows.takeLast(limit)
            else -> rows
        }
    }

    private fun parseQuery(raw: String): Map<String, String> {
        if (raw.isEmpty()) return emptyMap()
        val out = LinkedHashMap<String, String>()
        for (pair in raw.split('&')) {
            if (pair.isEmpty()) continue
            val i = pair.indexOf('=')
            val k = URLDecoder.decode((if (i < 0) pair else pair.substring(0, i)).replace("+", "%2B"), Charsets.UTF_8)
            val v = if (i < 0) "" else URLDecoder.decode(pair.substring(i + 1), Charsets.UTF_8)
            out.putIfAbsent(k, v)
        }
        return out
    }
}

/**
 * Deterministic offline fixtures mirroring desktop `orb/src/demo/demoFixtures.ts`.
 * Fixed clock anchor ([DEMO_NOW_ISO]) ensures identical output across invocations.
 */
object OrbDemoFixtures {
    const val DEMO_BASE_URL = "https://demo.orb.local"
    const val DEMO_TOKEN = "orb-demo-jwt.v1.deterministic"
    const val DEMO_NOW_ISO = "2026-12-21T10:30:00.000Z"
    val DEMO_NOW_MS: Long = Instant.parse(DEMO_NOW_ISO).toEpochMilli()

    const val SHOWCASE_MISSION_ID = "demo-verity-001"
    const val STRESS_MISSION_ID = "demo-stress-scroll"

    private const val STRESS_TINY_PNG_DATA_URL =
        "data:image/png;base64,iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mP8z8BQDwAEhQGAhKmMIQAAAABJRU5ErkJggg=="

    private val SHOWCASE_VERITY_ANSWER = """
Verified the ERC-20 `transfer` invariant and patched the TypeScript harness to enforce strict post-condition checks.

### Lean 4 Proof (`Verity/Contracts/ERC20.lean`)

```lean
theorem transfer_preserves_total_supply
    (s : LedgerState) (sender recipient : Address) (amount : Nat)
    (h_bal : amount ≤ s.balanceOf sender) :
    (s.transfer sender recipient amount).totalSupply = s.totalSupply := by
  by_cases h_eq : sender = recipient
  · subst h_eq
    simp [LedgerState.transfer, LedgerState.totalSupply]
  · simp [LedgerState.transfer, LedgerState.totalSupply, h_eq,
      Nat.sub_add_cancel h_bal]
```

### TypeScript Harness Diff (`packages/verity-ts/src/erc20.ts`)

```diff
@@ -42,8 +42,11 @@ export function applyTransfer(
   if (amount < 0n) throw new Error("negative_amount");
-  const nextSender = state.balances.get(from) ?? 0n - amount;
+  const prevSender = state.balances.get(from) ?? 0n;
+  if (prevSender < amount) throw new Error("insufficient_balance");
+  const nextSender = prevSender - amount;
   const nextRecipient = (state.balances.get(to) ?? 0n) + amount;
   state.balances.set(from, nextSender);
   state.balances.set(to, nextRecipient);
+  assertTotalSupplyConserved(state);
 }
```

All 4 checks passed, including the nested subagent overflow lemma audit on `ashur`.
""".trimIndent()

    private fun isoOffset(offsetMs: Long): String =
        Instant.ofEpochMilli(DEMO_NOW_MS + offsetMs).toString()

    fun create(preset: OrbDemoPreset): OrbDemoBundle = when (preset) {
        OrbDemoPreset.SHOWCASE -> buildShowcase()
        OrbDemoPreset.STRESS -> buildStress()
    }

    private fun demoHealth(): OrbDict = mapOf(
        "status" to "ok",
        "version" to "0.13.0-demo",
        "build" to "demo-00000001",
        "build_time" to DEMO_NOW_ISO,
        "demo" to true,
    )

    private fun demoAuthMe(): OrbDict = mapOf(
        "auth_mode" to "single_tenant",
        "password_source" to "none",
        "dev_mode" to true,
        "auth_required" to false,
        "authenticated" to true,
        "user" to mapOf(
            "id" to "user-demo-thomas",
            "username" to "thomas",
            "role" to "admin",
            "unix_username" to "thomas",
            "daily_spend_cap_cents" to 15000,
            "spent_today_cents" to 1840,
        ),
        "capabilities" to mapOf(
            "can_manage_users" to true,
            "can_use_core_target" to true,
            "can_manage_global_providers" to true,
        ),
    )

    // Matches desktop --demo=showcase projects mapped to OrbProjectAppearance palette names.
    private fun demoProjects(): List<OrbDict> = listOf(
        mapOf(
            "slug" to "verity",
            "id" to "verity",
            "title" to "Verity",
            "name" to "Verity",
            "objective" to "Formal verification of EVM & kernel contracts in Lean 4",
            "status" to "active",
            "updated_at" to isoOffset(-60_000L),
            "color" to "purple",
            "controller_mission_id" to SHOWCASE_MISSION_ID,
        ),
        mapOf(
            "slug" to "leanui",
            "id" to "leanui",
            "title" to "LeanUI",
            "name" to "LeanUI",
            "objective" to "Native Wayland & macOS shell for Orb",
            "status" to "active",
            "updated_at" to isoOffset(-180_000L),
            "color" to "blue",
        ),
        mapOf(
            "slug" to "core",
            "id" to "core",
            "title" to "Core",
            "name" to "Core",
            "objective" to "Multi-agent control plane, durable job ledger & inference router",
            "status" to "active",
            "updated_at" to isoOffset(-300_000L),
            "color" to "green",
        ),
        mapOf(
            "slug" to "paloma",
            "id" to "paloma",
            "title" to "Paloma",
            "name" to "Paloma",
            "objective" to "Autonomous research & personal chief-of-staff workflows",
            "status" to "active",
            "updated_at" to isoOffset(-420_000L),
            "color" to "amber",
        ),
    )

    private fun demoProviders(): List<OrbDict> = listOf(
        mapOf(
            "id" to "prov-anthropic-opus",
            "provider_type" to "anthropic",
            "provider_type_name" to "Anthropic",
            "name" to "Claude Opus 5.5",
            "label" to "Claude Max · Opus 5.5",
            "enabled" to true,
            "globally_enabled" to true,
            "user_enabled" to true,
            "effective_enabled" to true,
            "uses_oauth" to true,
            "has_oauth" to true,
            "credential_owner" to "cli_proxy",
            "account_email" to "thomas@orb.demo",
            "priority" to 1,
            "status" to mapOf("type" to "connected"),
        ),
        mapOf(
            "id" to "prov-openai-astra",
            "provider_type" to "openai",
            "provider_type_name" to "OpenAI",
            "name" to "OpenAI GPT-6.3 Astra",
            "label" to "ChatGPT Pro · GPT-6.3 Astra",
            "enabled" to true,
            "globally_enabled" to true,
            "user_enabled" to true,
            "effective_enabled" to true,
            "uses_oauth" to true,
            "has_oauth" to true,
            "credential_owner" to "cli_proxy",
            "account_email" to "thomas+codex@orb.demo",
            "priority" to 2,
            "status" to mapOf("type" to "connected"),
        ),
        mapOf(
            "id" to "prov-google-neon",
            "provider_type" to "google",
            "provider_type_name" to "Google",
            "name" to "Gemini 4 Neon",
            "label" to "Google AI Ultra · Gemini 4 Neon",
            "enabled" to true,
            "globally_enabled" to true,
            "user_enabled" to true,
            "effective_enabled" to true,
            "uses_oauth" to true,
            "has_oauth" to true,
            "credential_owner" to "sandboxed_sh",
            "account_email" to "thomas@google.demo",
            "priority" to 3,
            "status" to mapOf("type" to "connected"),
        ),
        mapOf(
            "id" to "prov-xai-grok",
            "provider_type" to "xai",
            "provider_type_name" to "xAI",
            "name" to "xAI Grok 4.7",
            "label" to "SuperGrok · Grok 4.7",
            "enabled" to true,
            "globally_enabled" to true,
            "user_enabled" to true,
            "effective_enabled" to true,
            "uses_oauth" to true,
            "has_oauth" to true,
            "credential_owner" to "cli_proxy",
            "account_email" to "thomas@xai.demo",
            "priority" to 4,
            "status" to mapOf("type" to "connected"),
        ),
        mapOf(
            "id" to "prov-spark-gpu",
            "provider_type" to "custom",
            "provider_type_name" to "Custom",
            "name" to "Spark local GPU",
            "label" to "Spark RTX PRO 6000 · Local vLLM",
            "base_url" to "https://spark.internal:8000/v1",
            "rpm_limit" to 120,
            "max_concurrency" to 8,
            "enabled" to true,
            "globally_enabled" to true,
            "user_enabled" to true,
            "effective_enabled" to true,
            "uses_oauth" to false,
            "has_api_key" to true,
            "priority" to 5,
            "status" to mapOf("type" to "connected"),
            "custom_models" to listOf(
                mapOf(
                    "id" to "spark/qwen3-coder-480b",
                    "name" to "Qwen3 Coder 480B (Spark)",
                    "context_limit" to 262144,
                    "output_limit" to 32768,
                    "rpm_limit" to 120,
                    "max_concurrency" to 8,
                ),
                mapOf(
                    "id" to "spark/deepseek-r2-local",
                    "name" to "DeepSeek R2 Local (Spark)",
                    "context_limit" to 131072,
                    "output_limit" to 16384,
                    "rpm_limit" to 90,
                    "max_concurrency" to 4,
                ),
            ),
        ),
    )

    private fun demoProviderUsage(): Map<String, OrbDict> = mapOf(
        "prov-anthropic-opus" to mapOf(
            "provider_type" to "anthropic",
            "status" to "connected",
            "account_email" to "thomas@orb.demo",
            "organization" to "Verity Research",
            "unified_status" to "allowed",
            "unified_5h_utilization" to 34,
            "unified_5h_reset" to isoOffset(3 * 3_600_000L),
            "unified_5h_status" to "allowed",
            "unified_7d_utilization" to 19,
            "unified_7d_reset" to isoOffset(4 * 86_400_000L),
            "unified_7d_status" to "allowed",
            "anthropic_model_windows" to listOf(
                mapOf("label" to "Claude Opus 5.5 (5h)", "used_percent" to 34, "reset_at" to ((DEMO_NOW_MS + 3 * 3_600_000L) / 1000L)),
                mapOf("label" to "Claude Opus 5.5 (7d)", "used_percent" to 19, "reset_at" to ((DEMO_NOW_MS + 4 * 86_400_000L) / 1000L)),
            ),
        ),
        "prov-openai-astra" to mapOf(
            "provider_type" to "openai",
            "status" to "connected",
            "account_email" to "thomas+codex@orb.demo",
            "codex_plan_type" to "pro",
            "codex_primary_used_percent" to 42,
            "codex_primary_reset_at" to ((DEMO_NOW_MS + 9_000_000L) / 1000L),
            "codex_primary_window_minutes" to 300,
            "codex_primary_window_label" to "5h window",
            "codex_secondary_used_percent" to 28,
            "codex_secondary_reset_at" to ((DEMO_NOW_MS + 5 * 86_400_000L) / 1000L),
            "codex_secondary_window_minutes" to 10080,
            "codex_secondary_window_label" to "7d window",
        ),
        "prov-google-neon" to mapOf(
            "provider_type" to "google",
            "status" to "connected",
            "account_email" to "thomas@google.demo",
            "antigravity_plan" to "Google AI Ultra",
            "antigravity_windows" to listOf(
                mapOf("label" to "Gemini 4 Neon", "used_percent" to 16, "reset_at" to ((DEMO_NOW_MS + 5 * 3_600_000L) / 1000L)),
                mapOf("label" to "Gemini 4 Carbon", "used_percent" to 9, "reset_at" to ((DEMO_NOW_MS + 5 * 3_600_000L) / 1000L)),
            ),
        ),
        "prov-xai-grok" to mapOf(
            "provider_type" to "xai",
            "status" to "connected",
            "account_email" to "thomas@xai.demo",
            "xai_plan" to "SuperGrok",
            "xai_credit_label" to "SuperGrok quota",
            "xai_credit_used_percent" to 23,
            "xai_credit_remaining_percent" to 77,
            "xai_credit_reset" to ((DEMO_NOW_MS + 18 * 3_600_000L) / 1000L),
            "xai_credit_window_seconds" to 86400,
        ),
        "prov-spark-gpu" to mapOf(
            "provider_type" to "custom",
            "status" to "connected",
            "usage_note" to "Spark local GPU · 96 GB VRAM · 41% KV cache",
            "requests_limit" to 120,
            "requests_remaining" to 104,
            "requests_reset" to isoOffset(60_000L),
            "tokens_limit" to 2_000_000,
            "tokens_remaining" to 1_780_000,
            "tokens_reset" to isoOffset(60_000L),
        ),
    )

    private fun demoRoutingChains(): List<OrbDict> = listOf(
        mapOf(
            "id" to "chain-smart-default",
            "name" to "Smart Default",
            "is_default" to true,
            "strip_thinking" to false,
            "created_at" to isoOffset(-7 * 86_400_000L),
            "updated_at" to isoOffset(-3_600_000L),
            "entries" to listOf(
                mapOf("provider_id" to "prov-anthropic-opus", "model_id" to "claude-opus-5-5"),
                mapOf("provider_id" to "prov-openai-astra", "model_id" to "gpt-6.3-astra"),
                mapOf("provider_id" to "prov-google-neon", "model_id" to "gemini-4-neon"),
            ),
        ),
        mapOf(
            "id" to "chain-local-fast",
            "name" to "Local GPU + Grok",
            "is_default" to false,
            "strip_thinking" to true,
            "created_at" to isoOffset(-3 * 86_400_000L),
            "updated_at" to isoOffset(-1_800_000L),
            "entries" to listOf(
                mapOf("provider_id" to "prov-spark-gpu", "model_id" to "spark/qwen3-coder-480b"),
                mapOf("provider_id" to "prov-xai-grok", "model_id" to "grok-4.7"),
            ),
        ),
    )

    private fun demoRoutingHealth(): List<OrbDict> = listOf(
        mapOf(
            "account_id" to "prov-anthropic-opus",
            "provider_id" to "anthropic",
            "is_healthy" to true,
            "total_requests" to 412,
            "total_successes" to 410,
            "total_rate_limits" to 1,
            "total_errors" to 1,
            "avg_latency_ms" to 820,
            "total_input_tokens" to 1_820_000,
            "total_output_tokens" to 340_000,
            "account_state" to "available",
        ),
        mapOf(
            "account_id" to "prov-openai-astra",
            "provider_id" to "openai",
            "is_healthy" to true,
            "total_requests" to 295,
            "total_successes" to 294,
            "total_rate_limits" to 0,
            "total_errors" to 1,
            "avg_latency_ms" to 690,
            "total_input_tokens" to 1_190_000,
            "total_output_tokens" to 210_000,
            "account_state" to "available",
        ),
        mapOf(
            "account_id" to "prov-google-neon",
            "provider_id" to "google",
            "is_healthy" to true,
            "total_requests" to 518,
            "total_successes" to 518,
            "total_rate_limits" to 0,
            "total_errors" to 0,
            "avg_latency_ms" to 510,
            "total_input_tokens" to 2_450_000,
            "total_output_tokens" to 490_000,
            "account_state" to "available",
        ),
        mapOf(
            "account_id" to "prov-xai-grok",
            "provider_id" to "xai",
            "is_healthy" to true,
            "total_requests" to 134,
            "total_successes" to 134,
            "total_rate_limits" to 0,
            "total_errors" to 0,
            "avg_latency_ms" to 610,
            "total_input_tokens" to 610_000,
            "total_output_tokens" to 120_000,
            "account_state" to "available",
        ),
        mapOf(
            "account_id" to "prov-spark-gpu",
            "provider_id" to "custom",
            "provider_type" to "custom",
            "is_healthy" to true,
            "total_requests" to 890,
            "total_successes" to 890,
            "total_rate_limits" to 0,
            "total_errors" to 0,
            "avg_latency_ms" to 190,
            "total_input_tokens" to 4_120_000,
            "total_output_tokens" to 910_000,
            "account_state" to "available",
        ),
    )

    private fun demoBackends(): List<OrbDict> = listOf(
        mapOf("id" to "claudecode", "name" to "Claude Code"),
        mapOf("id" to "codex", "name" to "Codex"),
        mapOf("id" to "opencode", "name" to "OpenCode"),
        mapOf("id" to "pi", "name" to "Pi"),
    )

    private fun demoBackendModels(): OrbDict = mapOf(
        "claudecode" to listOf(
            mapOf("value" to "claude-opus-5-5", "label" to "Claude Opus 5.5", "provider" to "anthropic"),
            mapOf("value" to "claude-sonnet-5-2", "label" to "Claude Sonnet 5.2", "provider" to "anthropic"),
        ),
        "codex" to listOf(
            mapOf("value" to "gpt-6.3-astra", "label" to "GPT-6.3 Astra", "provider" to "openai"),
            mapOf("value" to "gpt-6.3-astra-fast", "label" to "GPT-6.3 Astra Fast", "provider" to "openai"),
        ),
        "opencode" to listOf(
            mapOf("value" to "google-ai-ultra/gemini-4-neon", "label" to "Gemini 4 Neon", "provider" to "google"),
            mapOf("value" to "xai/grok-4.7", "label" to "xAI Grok 4.7", "provider" to "xai"),
            mapOf("value" to "spark/qwen3-coder-480b", "label" to "Spark Qwen3 Coder 480B", "provider" to "custom"),
        ),
        "pi" to listOf(
            mapOf("value" to "builtin/smart", "label" to "Auto (Gemini 4 Neon)", "provider" to "google"),
            mapOf("value" to "google-ai-ultra/gemini-4-neon", "label" to "Gemini 4 Neon", "provider" to "google"),
            mapOf("value" to "xai/grok-4.7", "label" to "xAI Grok 4.7", "provider" to "xai"),
        ),
    )

    private fun demoRemoteNodes(): OrbDict = mapOf(
        "enabled" to true,
        "summary" to mapOf(
            "online" to 3,
            "total" to 3,
            "active_jobs" to 14,
        ),
        "nodes" to listOf(
            mapOf(
                "id" to "spark",
                "display_name" to "spark",
                "name" to "spark",
                "base_url" to "https://spark.orb.demo",
                "status" to "online",
                "labels" to listOf("gpu", "rtx-pro-6000", "local-llm", "lean4"),
                "version" to "0.13.0-demo",
                "capacity_total" to 16,
                "capacity_available" to 12,
                "active_jobs" to 4,
                "queued_jobs" to 0,
                "last_seen" to isoOffset(-2_000L),
                "cordoned" to false,
                "cpu_total" to 32,
                "mem_total_bytes" to (128L * 1024L * 1024L * 1024L),
                "mem_available_bytes" to (74L * 1024L * 1024L * 1024L),
            ),
            mapOf(
                "id" to "ashur",
                "display_name" to "ashur",
                "name" to "ashur",
                "base_url" to "https://ashur.orb.demo",
                "status" to "online",
                "labels" to listOf("lean4", "ci", "nvme", "x86_64"),
                "version" to "0.13.0-demo",
                "capacity_total" to 32,
                "capacity_available" to 24,
                "active_jobs" to 8,
                "queued_jobs" to 1,
                "last_seen" to isoOffset(-3_000L),
                "cordoned" to false,
                "cpu_total" to 64,
                "mem_total_bytes" to (256L * 1024L * 1024L * 1024L),
                "mem_available_bytes" to (168L * 1024L * 1024L * 1024L),
            ),
            mapOf(
                "id" to "babylon",
                "display_name" to "babylon",
                "name" to "babylon",
                "base_url" to "https://babylon.orb.demo",
                "status" to "online",
                "labels" to listOf("eu-west", "core-standby", "arm64"),
                "version" to "0.13.0-demo",
                "capacity_total" to 16,
                "capacity_available" to 14,
                "active_jobs" to 2,
                "queued_jobs" to 0,
                "last_seen" to isoOffset(-1_000L),
                "cordoned" to false,
                "cpu_total" to 16,
                "mem_total_bytes" to (64L * 1024L * 1024L * 1024L),
                "mem_available_bytes" to (48L * 1024L * 1024L * 1024L),
            ),
        ),
    )

    private fun buildShowcase(): OrbDemoBundle {
        val verityMission: OrbDict = mapOf(
            "id" to SHOWCASE_MISSION_ID,
            "title" to "Verify ERC-20 transfer invariants",
            "status" to "awaiting_user",
            "project" to "verity",
            "backend" to "claudecode",
            "model_override" to "claude-opus-5-5",
            "remote_node_id" to "ashur",
            "working_directory" to "/workspace/verity",
            "history" to listOf(
                mapOf(
                    "id" to "u-1",
                    "role" to "user",
                    "content" to "Prove that ERC-20 transfer preserves totalSupply in Lean 4 and fix the TypeScript reference check.",
                ),
                mapOf(
                    "id" to "a-1",
                    "role" to "assistant",
                    "content" to SHOWCASE_VERITY_ANSWER,
                ),
            ),
            "live_children_count" to 0,
            "run_generation" to 2,
            "state_revision" to 12,
            "created_at" to isoOffset(-600_000L),
            "updated_at" to isoOffset(-20_000L),
            "last_output_at" to isoOffset(-20_000L),
            "first_viewed_at" to isoOffset(-15_000L),
        )

        val veritySubagent: OrbDict = mapOf(
            "id" to "demo-verity-001-sub",
            "parent_mission_id" to SHOWCASE_MISSION_ID,
            "title" to "Audit overflow guard lemma",
            "status" to "completed",
            "project" to "verity",
            "backend" to "codex",
            "model_override" to "gpt-6.3-astra",
            "remote_node_id" to "ashur",
            "working_directory" to "/workspace/verity",
            "history" to listOf(
                mapOf("id" to "sub-u-1", "role" to "user", "content" to "Check whether sender == recipient causes double-credit in LedgerState.transfer."),
                mapOf("id" to "sub-a-1", "role" to "assistant", "content" to "Confirmed: self-transfer short-circuits cleanly and preserves totalSupply without overflow."),
            ),
            "run_generation" to 1,
            "state_revision" to 4,
            "created_at" to isoOffset(-540_000L),
            "updated_at" to isoOffset(-510_000L),
            "last_output_at" to isoOffset(-510_000L),
        )

        val leanuiMission: OrbDict = mapOf(
            "id" to "demo-leanui-001",
            "title" to "HiDPI fractional zoom scroll sync",
            "status" to "awaiting_user",
            "project" to "leanui",
            "backend" to "claudecode",
            "model_override" to "claude-opus-5-5",
            "remote_node_id" to "spark",
            "working_directory" to "/workspace/leanui",
            "history" to listOf(
                mapOf("id" to "lu-1", "role" to "user", "content" to "Verify scrollTop alignment under 1.6x Wayland scale factor."),
                mapOf("id" to "la-1", "role" to "assistant", "content" to "Subpixel remainder accumulator keeps paint layer and hit-testing aligned across 1.25x, 1.5x, and 1.6x."),
            ),
            "run_generation" to 1,
            "state_revision" to 6,
            "created_at" to isoOffset(-1_200_000L),
            "updated_at" to isoOffset(-180_000L),
            "last_output_at" to isoOffset(-180_000L),
        )

        val coreApprovalMission: OrbDict = mapOf(
            "id" to "demo-core-approval",
            "title" to "Deploy inference router canary to babylon",
            "status" to "waiting_for_input",
            "project" to "core",
            "backend" to "opencode",
            "model_override" to "google-ai-ultra/gemini-4-neon",
            "remote_node_id" to "babylon",
            "working_directory" to "/workspace/core",
            "history" to listOf(
                mapOf("id" to "cu-1", "role" to "user", "content" to "Prepare canary rollout of model-routing v2 on babylon and ask before promoting."),
            ),
            "run_generation" to 1,
            "state_revision" to 5,
            "created_at" to isoOffset(-900_000L),
            "updated_at" to isoOffset(-45_000L),
            "last_output_at" to isoOffset(-45_000L),
        )

        val palomaMission: OrbDict = mapOf(
            "id" to "demo-paloma-001",
            "title" to "Weekly fleet & quota digest",
            "status" to "completed",
            "project" to "paloma",
            "backend" to "pi",
            "model_override" to "google-ai-ultra/gemini-4-neon",
            "working_directory" to "/workspace/paloma",
            "history" to listOf(
                mapOf("id" to "pu-1", "role" to "user", "content" to "Summarize quota utilization across Claude, Codex, Gemini, Grok, and Spark."),
                mapOf("id" to "pa-1", "role" to "assistant", "content" to "All 5 providers are healthy. Spark local GPU handled 39% of total tokens with 190ms median latency."),
            ),
            "run_generation" to 1,
            "state_revision" to 3,
            "created_at" to isoOffset(-1_800_000L),
            "updated_at" to isoOffset(-360_000L),
            "last_output_at" to isoOffset(-360_000L),
        )

        // 4 paired tool calls spanning 8.2s -> collapsed "Worked" fold above the final Lean 4 / TS diff reply.
        val verityEvents: List<OrbDict> = listOf(
            mapOf(
                "id" to 1001,
                "mission_id" to SHOWCASE_MISSION_ID,
                "sequence" to 1,
                "event_type" to "user_message",
                "timestamp" to isoOffset(-60_000L),
                "event_id" to "ev-verity-u1",
                "content" to "Prove that ERC-20 transfer preserves totalSupply in Lean 4 and fix the TypeScript reference check.",
            ),
            mapOf(
                "id" to 1002,
                "mission_id" to SHOWCASE_MISSION_ID,
                "sequence" to 2,
                "event_type" to "tool_call",
                "timestamp" to isoOffset(-58_200L),
                "tool_call_id" to "tc-verity-1",
                "tool_name" to "read_file",
                "content" to """{"path":"Verity/Contracts/ERC20.lean","start_line":1,"end_line":120}""",
            ),
            mapOf(
                "id" to 1003,
                "mission_id" to SHOWCASE_MISSION_ID,
                "sequence" to 3,
                "event_type" to "tool_result",
                "timestamp" to isoOffset(-56_400L),
                "tool_call_id" to "tc-verity-1",
                "tool_name" to "read_file",
                "content" to """{"lines":118,"status":"ok"}""",
            ),
            mapOf(
                "id" to 1004,
                "mission_id" to SHOWCASE_MISSION_ID,
                "sequence" to 4,
                "event_type" to "tool_call",
                "timestamp" to isoOffset(-56_200L),
                "tool_call_id" to "tc-verity-2",
                "tool_name" to "grep_search",
                "content" to """{"query":"applyTransfer","path":"packages/verity-ts/src"}""",
            ),
            mapOf(
                "id" to 1005,
                "mission_id" to SHOWCASE_MISSION_ID,
                "sequence" to 5,
                "event_type" to "tool_result",
                "timestamp" to isoOffset(-54_800L),
                "tool_call_id" to "tc-verity-2",
                "tool_name" to "grep_search",
                "content" to """{"matches":["packages/verity-ts/src/erc20.ts:42"]}""",
            ),
            mapOf(
                "id" to 1006,
                "mission_id" to SHOWCASE_MISSION_ID,
                "sequence" to 6,
                "event_type" to "tool_call",
                "timestamp" to isoOffset(-54_500L),
                "tool_call_id" to "tc-verity-3",
                "tool_name" to "invoke_subagent",
                "content" to """{"role":"Overflow Auditor","child_mission_id":"demo-verity-001-sub","prompt":"Audit self-transfer overflow guard lemma in LedgerState.transfer"}""",
            ),
            mapOf(
                "id" to 1007,
                "mission_id" to SHOWCASE_MISSION_ID,
                "sequence" to 7,
                "event_type" to "tool_result",
                "timestamp" to isoOffset(-52_100L),
                "tool_call_id" to "tc-verity-3",
                "tool_name" to "invoke_subagent",
                "content" to """{"mission_id":"demo-verity-001-sub","status":"completed","summary":"Self-transfer short-circuit verified; no double-credit possible."}""",
            ),
            mapOf(
                "id" to 1008,
                "mission_id" to SHOWCASE_MISSION_ID,
                "sequence" to 8,
                "event_type" to "tool_call",
                "timestamp" to isoOffset(-52_000L),
                "tool_call_id" to "tc-verity-4",
                "tool_name" to "run_command",
                "content" to """{"command":"lake build Verity.Contracts.ERC20 && pnpm test"}""",
            ),
            mapOf(
                "id" to 1009,
                "mission_id" to SHOWCASE_MISSION_ID,
                "sequence" to 9,
                "event_type" to "tool_result",
                "timestamp" to isoOffset(-50_000L),
                "tool_call_id" to "tc-verity-4",
                "tool_name" to "run_command",
                "content" to """{"exit_code":0,"output":"Build completed successfully (0 warnings). 24 tests passed."}""",
            ),
            mapOf(
                "id" to 1010,
                "mission_id" to SHOWCASE_MISSION_ID,
                "sequence" to 10,
                "event_type" to "assistant_message",
                "timestamp" to isoOffset(-50_000L),
                "event_id" to "ev-verity-a1",
                "content" to SHOWCASE_VERITY_ANSWER,
                "metadata" to mapOf("success" to true, "duration_ms" to 8200),
            ),
        )

        val coreApprovalEvents: List<OrbDict> = listOf(
            mapOf(
                "id" to 2001,
                "mission_id" to "demo-core-approval",
                "sequence" to 1,
                "event_type" to "user_message",
                "timestamp" to isoOffset(-120_000L),
                "event_id" to "ev-core-u1",
                "content" to "Prepare canary rollout of model-routing v2 on babylon and ask before promoting.",
            ),
            mapOf(
                "id" to 2002,
                "mission_id" to "demo-core-approval",
                "sequence" to 2,
                "event_type" to "tool_call",
                "timestamp" to isoOffset(-45_000L),
                "tool_call_id" to "tc-approval-babylon-1",
                "tool_name" to "request_user_decision",
                "content" to """{"question":"Promote model-routing v2 canary on babylon to 100% traffic?","options":[{"label":"Approve rollout","action":"accept"},{"label":"Hold canary","action":"reject"}],"detail":"Canary error rate: 0.00% over 1,420 requests (p95 latency -18%)."}""",
            ),
        )

        val subEvents: List<OrbDict> = listOf(
            mapOf(
                "id" to 3001,
                "mission_id" to "demo-verity-001-sub",
                "sequence" to 1,
                "event_type" to "user_message",
                "timestamp" to isoOffset(-540_000L),
                "content" to "Check whether sender == recipient causes double-credit in LedgerState.transfer.",
            ),
            mapOf(
                "id" to 3002,
                "mission_id" to "demo-verity-001-sub",
                "sequence" to 2,
                "event_type" to "assistant_message",
                "timestamp" to isoOffset(-510_000L),
                "content" to "Confirmed: self-transfer short-circuits cleanly and preserves totalSupply without overflow.",
                "metadata" to mapOf("success" to true),
            ),
        )

        val leanuiEvents: List<OrbDict> = listOf(
            mapOf(
                "id" to 4001,
                "mission_id" to "demo-leanui-001",
                "sequence" to 1,
                "event_type" to "user_message",
                "timestamp" to isoOffset(-240_000L),
                "content" to "Verify scrollTop alignment under 1.6x Wayland scale factor.",
            ),
            mapOf(
                "id" to 4002,
                "mission_id" to "demo-leanui-001",
                "sequence" to 2,
                "event_type" to "assistant_message",
                "timestamp" to isoOffset(-180_000L),
                "content" to "Subpixel remainder accumulator keeps paint layer and hit-testing aligned across 1.25x, 1.5x, and 1.6x.",
                "metadata" to mapOf("success" to true),
            ),
        )

        val palomaEvents: List<OrbDict> = listOf(
            mapOf(
                "id" to 5001,
                "mission_id" to "demo-paloma-001",
                "sequence" to 1,
                "event_type" to "user_message",
                "timestamp" to isoOffset(-420_000L),
                "content" to "Summarize quota utilization across Claude, Codex, Gemini, Grok, and Spark.",
            ),
            mapOf(
                "id" to 5002,
                "mission_id" to "demo-paloma-001",
                "sequence" to 2,
                "event_type" to "assistant_message",
                "timestamp" to isoOffset(-360_000L),
                "content" to "All 5 providers are healthy. Spark local GPU handled 39% of total tokens with 190ms median latency.",
                "metadata" to mapOf("success" to true),
            ),
        )

        val inboxDigests: Map<String, OrbDict> = mapOf(
            "demo-core-approval" to mapOf(
                "schemaVersion" to 7,
                "context" to "Canary ready for promotion on babylon",
                "contextDetails" to "model-routing v2 ran 1,420 requests with 0% errors and -18% p95 latency.",
                "outcome" to "Awaiting approval to promote model-routing v2 canary to 100% traffic on babylon.",
                "unresolved" to "Canary promotion approval required.",
                "decision" to "Approve rollout or hold canary.",
                "suggestions" to listOf("Approve rollout", "Hold canary"),
                "sources" to listOf(mapOf("quote" to "Promote model-routing v2 canary on babylon to 100% traffic?", "eventSequence" to 2)),
                "model" to "builtin/smart",
                "sourceRevision" to "demo-showcase-v7",
                "sourceUpdatedAt" to isoOffset(-45_000L),
                "generatedAt" to isoOffset(-40_000L),
            ),
            SHOWCASE_MISSION_ID to mapOf(
                "schemaVersion" to 7,
                "context" to "ERC-20 transfer proof & TS diff ready",
                "contextDetails" to "Lean 4 invariant proved and TypeScript harness patched; 1 queued follow-up waiting.",
                "outcome" to "All 4 checks passed including the self-transfer overflow lemma audit.",
                "unresolved" to "1 queued follow-up waiting for mint/burn conservation check.",
                "decision" to "Review proof & diff or run the queued follow-up.",
                "suggestions" to listOf("Also check mint/burn totalSupply conservation and add a regression test."),
                "sources" to listOf(mapOf("quote" to "All 4 checks passed, including the nested subagent overflow lemma audit on ashur.", "eventSequence" to 10)),
                "model" to "builtin/smart",
                "sourceRevision" to "demo-showcase-v7",
                "sourceUpdatedAt" to isoOffset(-20_000L),
                "generatedAt" to isoOffset(-18_000L),
            ),
        )

        val approvalQueue: List<OrbDict> = listOf(
            mapOf(
                "kind" to "mission_access",
                "id" to "demo-acc-1",
                "requester_mission_id" to "demo-paloma-001",
                "requester_title" to "Weekly fleet & quota digest",
                "tier" to "read_mission",
                "target" to SHOWCASE_MISSION_ID,
                "risk" to "elevated",
                "reason" to "Include ERC-20 verification status in the weekly digest.",
                "created_at" to isoOffset(-120_000L),
                "digest" to "d-demo-acc-1",
                "request" to mapOf(
                    "id" to "demo-acc-1",
                    "requester_mission_id" to "demo-paloma-001",
                    "requester_title" to "Weekly fleet & quota digest",
                    "target_mission_id" to SHOWCASE_MISSION_ID,
                    "target_title" to "Verify ERC-20 transfer invariants",
                    "scope" to "read",
                    "ttl_hours" to 24,
                    "state" to "pending",
                    "reason" to "Include ERC-20 verification status in the weekly digest.",
                    "created_at" to isoOffset(-120_000L),
                ),
            ),
        )

        return OrbDemoBundle(
            preset = OrbDemoPreset.SHOWCASE,
            defaultMissionId = SHOWCASE_MISSION_ID,
            health = demoHealth(),
            authMe = demoAuthMe(),
            projects = demoProjects(),
            missions = listOf(verityMission, veritySubagent, leanuiMission, coreApprovalMission, palomaMission),
            eventsByMission = mapOf(
                SHOWCASE_MISSION_ID to verityEvents,
                "demo-verity-001-sub" to subEvents,
                "demo-leanui-001" to leanuiEvents,
                "demo-core-approval" to coreApprovalEvents,
                "demo-paloma-001" to palomaEvents,
            ),
            queuedByMission = mapOf(
                SHOWCASE_MISSION_ID to listOf(
                    mapOf(
                        "id" to "q-verity-followup-1",
                        "mission_id" to SHOWCASE_MISSION_ID,
                        "content" to "Also check mint/burn totalSupply conservation and add a regression test.",
                        "inflight" to false,
                        "revision" to 1,
                    ),
                ),
            ),
            providers = demoProviders(),
            providerUsage = demoProviderUsage(),
            routingChains = demoRoutingChains(),
            routingHealth = demoRoutingHealth(),
            backends = demoBackends(),
            backendModels = demoBackendModels(),
            remoteNodes = demoRemoteNodes(),
            workspaces = listOf(
                mapOf("id" to "ws-verity", "name" to "verity", "path" to "/workspace/verity"),
                mapOf("id" to "ws-leanui", "name" to "leanui", "path" to "/workspace/leanui"),
                mapOf("id" to "ws-core", "name" to "core", "path" to "/workspace/core"),
            ),
            assistantStatus = mapOf("enabled" to true, "status" to "ready"),
            inboxState = mapOf(
                "preferences" to mapOf(
                    "inboxEnabled" to true,
                    "aiSummary" to true,
                    "includeAutonomous" to true,
                    "model" to "builtin/smart",
                ),
                "_versions" to mapOf("preferences" to 1),
            ),
            inboxDigests = inboxDigests,
            approvalQueue = approvalQueue,
            btwHistoryByMission = mapOf(
                SHOWCASE_MISSION_ID to listOf(
                    mapOf(
                        "id" to "btw-verity-1",
                        "question" to "Does Nat.sub underflow in Lean 4 if amount > balance?",
                        "answer" to "In Lean 4, `Nat.sub` truncates at `0` (`a - b = 0` when `b ≥ a`), which is why the precondition `h_bal : amount ≤ s.balanceOf sender` is required before rewriting with `Nat.sub_add_cancel h_bal`.",
                        "at" to isoOffset(-25_000L),
                        "userEventId" to "btw-u-1",
                    ),
                ),
            ),
            resourcesOverview = mapOf(
                "active_missions" to 2,
                "total_tokens_24h" to 11_480_000,
                "estimated_cost_usd_24h" to 18.4,
                "nodes_online" to 3,
                "nodes_total" to 3,
            ),
        )
    }

    private fun buildStress(): OrbDemoBundle {
        val base = buildShowcase()
        val longEvents = ArrayList<OrbDict>(82)
        var seq = 1
        var idCounter = 10_000
        for (turn in 1..40) {
            val baseOffset = -(45 - turn) * 30_000L
            longEvents.add(
                mapOf(
                    "id" to idCounter++,
                    "mission_id" to STRESS_MISSION_ID,
                    "sequence" to seq++,
                    "event_type" to "user_message",
                    "timestamp" to isoOffset(baseOffset),
                    "event_id" to "ev-stress-u-$turn",
                    "content" to "Scroll-lock stress turn #$turn: verify transcript viewport stays anchored when reading older output.",
                )
            )
            longEvents.add(
                mapOf(
                    "id" to idCounter++,
                    "mission_id" to STRESS_MISSION_ID,
                    "sequence" to seq++,
                    "event_type" to "assistant_message",
                    "timestamp" to isoOffset(baseOffset + 4_000L),
                    "event_id" to "ev-stress-a-$turn",
                    "content" to "Turn #$turn result: verified invariant batch $turn/40.\n\n```ts\nexport const checkpoint_$turn = { turn: $turn, ok: true, latencyMs: ${120 + (turn % 7) * 11} };\n```",
                    "metadata" to mapOf("success" to true),
                )
            )
        }
        // Duplicate consecutive errors for error-dedup regression testing.
        longEvents.add(
            mapOf(
                "id" to idCounter++,
                "mission_id" to STRESS_MISSION_ID,
                "sequence" to seq++,
                "event_type" to "error",
                "timestamp" to isoOffset(-15_000L),
                "event_id" to "ev-stress-err-1",
                "content" to "Upstream rate limit exceeded (429) on provider prov-openai-astra — retrying with fallback chain.",
            )
        )
        longEvents.add(
            mapOf(
                "id" to idCounter,
                "mission_id" to STRESS_MISSION_ID,
                "sequence" to seq,
                "event_type" to "error",
                "timestamp" to isoOffset(-14_500L),
                "event_id" to "ev-stress-err-2",
                "content" to "Upstream rate limit exceeded (429) on provider prov-openai-astra — retrying with fallback chain.",
            )
        )

        val longBtw = (1..20).map { i ->
            mapOf(
                "id" to "btw-stress-$i",
                "question" to "Side check #$i: does scroll-lock hold while streaming deltas arrive?",
                "answer" to "Side answer #$i: yes — the side panel maintains its own scroll container and preserves scroll position when scrolled above the bottom threshold.",
                "at" to isoOffset(-(25 - i) * 10_000L),
                "userEventId" to "btw-stress-u-$i",
            )
        }

        val stressMission: OrbDict = mapOf(
            "id" to STRESS_MISSION_ID,
            "title" to "Stress: Scroll-lock, Error Dedup & Queued Image",
            "status" to "running",
            "project" to "verity",
            "backend" to "claudecode",
            "model_override" to "claude-opus-5-5",
            "remote_node_id" to "spark",
            "working_directory" to "/workspace/verity",
            "history" to listOf(
                mapOf("id" to "su-1", "role" to "user", "content" to "Run 40-turn scroll-lock & error-dedup stress harness."),
                mapOf("id" to "sa-1", "role" to "assistant", "content" to "Streaming rapid deltas while verifying queued image attachment edit."),
            ),
            "execution" to mapOf("state" to "running", "generation" to 3),
            "run_generation" to 3,
            "state_revision" to 48,
            "created_at" to isoOffset(-1_800_000L),
            "updated_at" to isoOffset(-2_000L),
            "last_output_at" to isoOffset(-2_000L),
        )

        return base.copy(
            preset = OrbDemoPreset.STRESS,
            defaultMissionId = STRESS_MISSION_ID,
            missions = listOf(stressMission) + base.missions,
            eventsByMission = base.eventsByMission + (STRESS_MISSION_ID to longEvents),
            queuedByMission = base.queuedByMission + (
                STRESS_MISSION_ID to listOf(
                    mapOf(
                        "id" to "q-stress-img-1",
                        "mission_id" to STRESS_MISSION_ID,
                        "content" to "Inspect the attached screenshot diff and verify pixel bounds.\n\n![stress-capture.png]($STRESS_TINY_PNG_DATA_URL)",
                        "inflight" to false,
                        "revision" to 1,
                    ),
                )
            ),
            btwHistoryByMission = base.btwHistoryByMission + (STRESS_MISSION_ID to longBtw),
        )
    }
}

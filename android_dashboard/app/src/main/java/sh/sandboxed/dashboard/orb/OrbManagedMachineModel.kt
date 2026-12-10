package sh.sandboxed.dashboard.orb

import java.time.Instant
import java.time.OffsetDateTime
import java.util.Locale

/**
 * Managed (boat.dev) machines: payload parsing and presentation logic.
 * Mirrors `orb/src/managedMachineModel.ts`; kept free of Android types so it
 * is covered by JVM unit tests.
 */
data class ManagedMachine(
    val id: String,
    /** Human name from the backend ("small-a"); null on older backends. */
    val name: String?,
    val nodeId: String,
    val size: String,
    val cpu: Int,
    val ramGb: Double,
    val diskGb: Double?,
    val usdPerHour: Double,
    val state: String,
    val createdAt: String,
    val expiresAt: String,
    val destroyedAt: String?,
    val costUsd: Double,
    val costIsMetered: Boolean,
    val ownerMissionId: String?,
    val reason: String?,
    val error: String?,
    val ledgerClosed: Boolean,
    val destroyReason: String?,
    /** Mission that rented it for the owner (e.g. a start_mission caller). */
    val requestedByMissionId: String? = null,
    /** "mission" | "user"; null on legacy rows ("No owner"). */
    val ownerKind: String? = null,
    /** When the lifecycle reaper will destroy it, and the reason it will record. */
    val reapAt: String? = null,
    val reapReason: String? = null,
    val provider: String? = null,
    val project: String? = null,
    val rootMissionId: String? = null,
    val activeMissionIds: List<String> = emptyList(),
    val deletableAt: String? = null,
    val hasExecutedJob: Boolean = false,
    /** Set when the instance default could not take the rental and this provider did. */
    val providerFallback: ProviderFallback? = null,
    /** Seconds from the reservation to the node's first relay poll; null until ready. */
    val spawnToReadySec: Long? = null,
    /** Present while the provider (lean.ci) holds the machine in its queue for capacity. */
    val queue: ManagedQueueWait? = null
)

data class ProviderFallback(val from: String, val to: String, val reason: String)

/** A spawn waiting in its provider's queue: lean.ci boots it when an engine has room.
 *  [position] and [etaSecs] are null when the provider does not report them; a
 *  [position] with a null [etaSecs] means no engine can ever fit it. */
data class ManagedQueueWait(
    val state: String,
    val queuedAt: String,
    val waitedSecs: Long,
    val maxWaitSecs: Long,
    /** Set when the request moves to Boat after this long in the queue. */
    val fallbackAfterSecs: Long? = null,
    val position: Int? = null,
    val etaSecs: Long? = null
)

/** Active machines, stopped (resumable) machines, and the missions using either. */
data class MachineCounts(val active: Int, val stopped: Int, val missions: Int)

data class ManagedSize(
    val size: String,
    val cpu: Int,
    val ramGb: Double,
    val diskGb: Double?,
    val usdPerHour: Double,
    val gpu: String? = null,
    val arch: String? = null,
    val minBillingHours: Int? = null,
    /** lean.ci only, from its live capabilities: "available_now", or "waits_for_capacity"
     *  when the pool can boot this size but no engine has room now. Null: unknown. */
    val capacity: String? = null
)

data class ManagedProviderAvailability(
    val status: String,
    val reason: String? = null,
    val schedulableVcpus: Int? = null,
    val schedulableMemoryMib: Int? = null,
    val largestBootableVcpus: Int? = null,
    val largestBootableMemoryMib: Int? = null,
    val onlineEngines: Int? = null,
    val activeVms: Int? = null,
    val queuedSpawns: Int? = null,
    val checkedAt: String? = null
)

data class ManagedProviderInfo(
    val provider: String,
    val displayName: String,
    val configured: Boolean,
    val supportsSnapshots: Boolean,
    val supportsFreeStop: Boolean,
    val sizes: List<ManagedSize>,
    val enabled: Boolean = true,
    val globallyEnabled: Boolean = enabled,
    val userEnabled: Boolean = provider == "boat",
    val effectiveEnabled: Boolean = globallyEnabled && userEnabled,
    val credentialSource: String? = null,
    val keyHint: String? = null,
    val availability: ManagedProviderAvailability? = null,
    val supportsExtend: Boolean? = null
)

data class ManagedProviderGroup(
    val provider: String,
    val label: String,
    val machines: List<ManagedMachine>
)

data class ManagedBudget(
    val spentTodayUsd: Double,
    val committedUsd: Double,
    /** null = unlimited. */
    val dailyCapUsd: Double?,
    val active: Int,
    /** null = unlimited. */
    val maxConcurrent: Int?,
    val defaultTtlMinutes: Int,
    val maxTtlMinutes: Int,
    val defaultSize: String? = null,
    val maxSize: String? = null
)

/** One UTC day of managed spend from Core; missions/sizes highest first. */
data class DailySpend(
    val day: String,
    val usd: Double,
    /** (mission id or null for no mission, usd). */
    val missions: List<Pair<String?, Double>>,
    val sizes: List<Pair<String, Double>>
)

data class SpendSummary(val total: Double, val today: Double, val max: Double)

data class ManagedMachinesResponse(
    val enabled: Boolean,
    val provider: String?,
    val machines: List<ManagedMachine>,
    val budget: ManagedBudget,
    val sizes: List<ManagedSize> = emptyList(),
    val providers: List<ManagedProviderInfo> = emptyList(),
    /** Last 7 UTC days, oldest first; null on Cores that predate the spend chart. */
    val dailySpend: List<DailySpend>? = null
)

object OrbManagedMachines {
    const val PATH = "/api/managed-machines"
    const val EXTEND_MINUTES = 60

    fun parseSize(d: OrbDict): ManagedSize? {
        val size = OrbJSON.str(d, "size") ?: return null
        return ManagedSize(
            size = size,
            cpu = OrbJSON.int(d, "cpu") ?: 0,
            ramGb = OrbJSON.double(d, "ram_gb") ?: 0.0,
            diskGb = OrbJSON.double(d, "disk_gb"),
            usdPerHour = OrbJSON.double(d, "usd_per_hour") ?: 0.0,
            gpu = OrbJSON.str(d, "gpu"),
            arch = OrbJSON.str(d, "arch"),
            minBillingHours = OrbJSON.int(d, "min_billing_hours"),
            capacity = OrbJSON.str(d, "capacity")
        )
    }

    fun parseAvailability(raw: Any?): ManagedProviderAvailability? {
        val d = OrbJSON.dict(raw) ?: return null
        val status = OrbJSON.str(d, "status") ?: return null
        return ManagedProviderAvailability(
            status = status,
            reason = OrbJSON.str(d, "reason"),
            schedulableVcpus = OrbJSON.int(d, "schedulable_vcpus"),
            schedulableMemoryMib = OrbJSON.int(d, "schedulable_memory_mib"),
            largestBootableVcpus = OrbJSON.int(d, "largest_bootable_vcpus"),
            largestBootableMemoryMib = OrbJSON.int(d, "largest_bootable_memory_mib"),
            onlineEngines = OrbJSON.int(d, "online_engines"),
            activeVms = OrbJSON.int(d, "active_vms"),
            queuedSpawns = OrbJSON.int(d, "queued_spawns"),
            checkedAt = OrbJSON.str(d, "checked_at")
        )
    }

    fun parseProvider(d: OrbDict): ManagedProviderInfo? {
        val p = OrbJSON.str(d, "provider") ?: return null
        val globallyEnabled = OrbJSON.bool(d, "globally_enabled") ?: (OrbJSON.bool(d, "enabled") ?: true)
        val userEnabled = OrbJSON.bool(d, "user_enabled") ?: (p == "boat")
        val effectiveEnabled = globallyEnabled && userEnabled && OrbJSON.bool(d, "effective_enabled") != false
        return ManagedProviderInfo(
            provider = p,
            displayName = OrbJSON.str(d, "display_name") ?: providerLabel(p),
            configured = OrbJSON.bool(d, "configured") ?: false,
            supportsSnapshots = OrbJSON.bool(d, "supports_snapshots") ?: false,
            supportsFreeStop = OrbJSON.bool(d, "supports_free_stop") ?: false,
            supportsExtend = OrbJSON.bool(d, "supports_extend"),
            sizes = OrbJSON.dictList(d["sizes"]).mapNotNull { parseSize(it) },
            enabled = globallyEnabled,
            globallyEnabled = globallyEnabled,
            userEnabled = userEnabled,
            effectiveEnabled = effectiveEnabled,
            credentialSource = OrbJSON.str(d, "credential_source"),
            keyHint = OrbJSON.str(d, "key_hint"),
            availability = parseAvailability(d["availability"])
        )
    }

    fun parseMachine(d: OrbDict): ManagedMachine? {
        val id = OrbJSON.str(d, "id") ?: return null
        val activeIds = (d["active_mission_ids"] as? List<*>)?.mapNotNull { it as? String } ?: emptyList()
        return ManagedMachine(
            id = id,
            name = OrbJSON.str(d, "name"),
            nodeId = OrbJSON.str(d, "node_id") ?: "managed-$id",
            size = OrbJSON.str(d, "size") ?: "custom",
            cpu = OrbJSON.int(d, "cpu") ?: 0,
            ramGb = OrbJSON.double(d, "ram_gb") ?: 0.0,
            diskGb = OrbJSON.double(d, "disk_gb"),
            usdPerHour = OrbJSON.double(d, "usd_per_hour") ?: 0.0,
            state = OrbJSON.str(d, "state") ?: "provisioning",
            createdAt = OrbJSON.str(d, "created_at") ?: "",
            expiresAt = OrbJSON.str(d, "expires_at") ?: "",
            destroyedAt = OrbJSON.str(d, "destroyed_at"),
            costUsd = OrbJSON.double(d, "cost_usd") ?: 0.0,
            costIsMetered = OrbJSON.bool(d, "cost_is_metered") ?: false,
            ownerMissionId = OrbJSON.str(d, "owner_mission_id"),
            reason = OrbJSON.str(d, "reason"),
            error = OrbJSON.str(d, "error"),
            ledgerClosed = OrbJSON.bool(d, "ledger_closed") ?: false,
            destroyReason = OrbJSON.str(d, "destroy_reason"),
            requestedByMissionId = OrbJSON.str(d, "requested_by_mission_id"),
            ownerKind = OrbJSON.str(d, "owner_kind"),
            reapAt = OrbJSON.str(d, "reap_at"),
            reapReason = OrbJSON.str(d, "reap_reason"),
            provider = OrbJSON.str(d, "provider"),
            project = OrbJSON.str(d, "project"),
            rootMissionId = OrbJSON.str(d, "root_mission_id"),
            activeMissionIds = activeIds,
            deletableAt = OrbJSON.str(d, "deletable_at"),
            hasExecutedJob = OrbJSON.bool(d, "has_executed_job") ?: false,
            providerFallback = (d["provider_fallback"] as? Map<*, *>)?.let { f ->
                val from = f["from"] as? String
                if (from.isNullOrEmpty()) null
                else ProviderFallback(from, f["to"] as? String ?: "", f["reason"] as? String ?: "")
            },
            spawnToReadySec = (d["spawn_to_ready_sec"] as? Number)?.toLong(),
            queue = parseQueueWait(d["queue"])
        )
    }

    fun parseQueueWait(raw: Any?): ManagedQueueWait? {
        val q = raw as? Map<*, *> ?: return null
        return ManagedQueueWait(
            state = q["state"] as? String ?: "waiting_for_capacity",
            queuedAt = q["queued_at"] as? String ?: "",
            waitedSecs = (q["waited_secs"] as? Number)?.toLong() ?: 0,
            maxWaitSecs = (q["max_wait_secs"] as? Number)?.toLong() ?: 0,
            fallbackAfterSecs = (q["fallback_after_secs"] as? Number)?.toLong(),
            position = (q["position"] as? Number)?.toInt(),
            etaSecs = (q["eta_secs"] as? Number)?.toLong()
        )
    }

    fun parseDailySpend(raw: Any?): List<DailySpend>? = (raw as? List<*>)?.let {
        OrbJSON.dictList(raw).map { day ->
            DailySpend(
                day = OrbJSON.str(day, "day") ?: "",
                usd = OrbJSON.double(day, "usd") ?: 0.0,
                missions = OrbJSON.dictList(day["missions"]).map { OrbJSON.str(it, "mission_id") to (OrbJSON.double(it, "usd") ?: 0.0) },
                sizes = OrbJSON.dictList(day["sizes"]).map { (OrbJSON.str(it, "size") ?: "") to (OrbJSON.double(it, "usd") ?: 0.0) }
            )
        }
    }

    /** Spend chart header: the window's sum, today (the last day) and the tallest bar. */
    fun spendSummary(days: List<DailySpend>): SpendSummary =
        SpendSummary(days.sumOf { it.usd }, days.lastOrNull()?.usd ?: 0.0, days.maxOfOrNull { it.usd } ?: 0.0)

    /** Bar height as a 0…1 fraction of the tallest day; zero days stay 0 (a baseline). */
    fun spendFraction(usd: Double, max: Double): Double = if (max > 0 && usd > 0) maxOf(usd / max, 0.04) else 0.0

    /** First [top] mission ids of a day (null = no mission) and how many more there are. */
    fun topMissions(d: DailySpend, top: Int = 2): Pair<List<String?>, Int> =
        d.missions.take(top).map { it.first } to maxOf(0, d.missions.size - top)

    private fun spendDate(day: String): java.time.LocalDate? = runCatching { java.time.LocalDate.parse(day) }.getOrNull()
    /** "Mon" for a UTC `YYYY-MM-DD` day. */
    fun spendWeekday(day: String): String =
        spendDate(day)?.format(java.time.format.DateTimeFormatter.ofPattern("EEE", Locale.getDefault())) ?: day
    /** "Mon 20 Oct". */
    fun spendDayLabel(day: String): String =
        spendDate(day)?.format(java.time.format.DateTimeFormatter.ofPattern("EEE d MMM", Locale.getDefault())) ?: day

    /** "Mon 20 Oct · $0.53 · Fix login $0.50, No mission $0.03 +1 more". */
    fun spendDayDetail(d: DailySpend, titles: Map<String, String?>, top: Int = 2): String {
        if (d.usd <= 0) return "${spendDayLabel(d.day)} · no spend"
        val parts = d.missions.take(top).map { (id, v) ->
            val name = id?.let { titles[it] ?: "Mission ${it.take(8)}" } ?: "No mission"
            "$name ${usd(v)}"
        }
        val more = topMissions(d, top).second
        return "${spendDayLabel(d.day)} · ${usd(d.usd)}" + (if (parts.isEmpty()) "" else " · " + parts.joinToString(", ")) + (if (more > 0) " +$more more" else "")
    }

    /** "$0.25 today of $20.00 daily cap" / "$0.25 today". */
    fun spendTodayLine(today: Double, b: ManagedBudget): String =
        "${usd(today)} today" + (b.dailyCapUsd?.let { " of ${usd(it)} daily cap" } ?: "")

    /** "1 of 3 running" / "1 running". */
    fun runningLine(b: ManagedBudget): String = "${b.active}" + (b.maxConcurrent?.let { " of $it" } ?: "") + " running"

    fun parse(d: OrbDict): ManagedMachinesResponse {
        val b = OrbJSON.dict(d["budget"])
        return ManagedMachinesResponse(
            enabled = OrbJSON.bool(d, "enabled") ?: false,
            provider = OrbJSON.str(d, "provider"),
            machines = OrbJSON.dictList(d["machines"]).mapNotNull { parseMachine(it) },
            budget = ManagedBudget(
                spentTodayUsd = OrbJSON.double(b, "spent_today_usd") ?: 0.0,
                committedUsd = OrbJSON.double(b, "committed_usd") ?: 0.0,
                dailyCapUsd = OrbJSON.double(b, "daily_cap_usd"),
                active = OrbJSON.int(b, "active") ?: 0,
                maxConcurrent = OrbJSON.int(b, "max_concurrent"),
                defaultTtlMinutes = OrbJSON.int(b, "default_ttl_minutes") ?: 60,
                maxTtlMinutes = OrbJSON.int(b, "max_ttl_minutes") ?: 0,
                defaultSize = OrbJSON.str(b, "default_size"),
                maxSize = OrbJSON.str(b, "max_size")
            ),
            sizes = OrbJSON.dictList(d["sizes"]).mapNotNull { parseSize(it) },
            providers = OrbJSON.dictList(d["providers"]).mapNotNull { parseProvider(it) },
            dailySpend = parseDailySpend(d["daily_spend"])
        )
    }

    /** Older backends answer 404/405: the section is hidden. */
    fun isUnsupported(status: Int?): Boolean = status == 404 || status == 405

    /** Remote nodes provisioned by the managed-machine service. */
    fun isManagedNode(id: String?, labels: List<String>?): Boolean =
        labels?.contains("managed") == true || id?.startsWith("managed-") == true

    fun isManagedNode(node: OrbRow): Boolean =
        isManagedNode(node.str("id") ?: node.id, nodeLabels(node))

    fun nodeLabels(node: OrbRow): List<String> =
        (node.raw["labels"] as? List<*>)?.mapNotNull { it as? String } ?: emptyList()

    fun isAdminOnlyNode(node: OrbDict): Boolean {
        val id = (OrbJSON.str(node, "id", "name") ?: "").trim()
        if (id == "core" || id == "dgx-spark-admin") return true
        if (OrbJSON.bool(node, "admin_only") == true) return true
        val labels = (node["labels"] as? List<*>)?.mapNotNull { it as? String } ?: emptyList()
        return labels.any { it.trim().equals("admin-only", ignoreCase = true) }
    }

    fun isAdminOnlyNode(node: OrbRow): Boolean = isAdminOnlyNode(node.raw)

    fun parseLabelsOwner(labels: List<String>?): String? {
        for (raw in labels.orEmpty()) {
            val l = raw.trim().lowercase(Locale.US)
            if (l.startsWith("owner=")) return l.removePrefix("owner=")
        }
        return null
    }

    fun ownerByNodeId(machines: List<ManagedMachine>): Map<String, String> {
        val out = LinkedHashMap<String, String>()
        for (m in machines) {
            val kind = if (!m.ownerMissionId.isNullOrEmpty() || !m.requestedByMissionId.isNullOrEmpty()) {
                "mission"
            } else {
                (m.ownerKind ?: "").trim().lowercase(Locale.US)
            }
            if (kind.isEmpty()) continue
            if (m.nodeId.isNotEmpty()) out[m.nodeId] = kind
            out["managed-${m.id}"] = kind
        }
        return out
    }

    fun isAgentSpawnedManagedNode(node: OrbRow, ownerMap: Map<String, String> = emptyMap()): Boolean {
        val id = node.str("id") ?: node.id
        val labels = nodeLabels(node)
        if (!isManagedNode(id, labels)) return false
        val direct = (node.str("owner_kind") ?: "").trim().lowercase(Locale.US)
        val kind = if (direct.isNotEmpty()) {
            direct
        } else {
            (parseLabelsOwner(labels) ?: ownerMap[id] ?: "").trim().lowercase(Locale.US)
        }
        return kind == "mission"
    }

    fun isUserManagedNode(node: OrbRow, ownerMap: Map<String, String> = emptyMap()): Boolean =
        isManagedNode(node) && !isAgentSpawnedManagedNode(node, ownerMap)

    data class AutoManagedTarget(val provider: String?, val size: String?)

    fun parseAutoManagedTarget(raw: String?): AutoManagedTarget? {
        val trimmed = (raw ?: "").trim()
        if (trimmed.isEmpty()) return null
        if (trimmed.equals("auto-managed", ignoreCase = true)) return AutoManagedTarget(null, null)
        if (!trimmed.lowercase(Locale.US).startsWith("auto-managed:")) return null
        val rest = trimmed.substring("auto-managed:".length).trim()
        if (rest.isEmpty()) return AutoManagedTarget(null, null)
        val parts = rest.split(':').map { it.trim() }.filter { it.isNotEmpty() }
        return when (parts.size) {
            1 -> AutoManagedTarget(parts[0].lowercase(Locale.US), null)
            2 -> AutoManagedTarget(parts[0].lowercase(Locale.US), parts[1])
            else -> null
        }
    }

    fun isAutoManagedTarget(raw: String?): Boolean = parseAutoManagedTarget(raw) != null

    fun formatAutoManagedTarget(provider: String, size: String): String =
        "auto-managed:${provider.trim().lowercase(Locale.US)}:${size.trim()}"

    fun autoManagedLabel(raw: String?): String? {
        val parsed = parseAutoManagedTarget(raw) ?: return null
        if (parsed.provider != null && parsed.size != null) {
            return "${providerLabel(parsed.provider)} · ${sizeLabel(parsed.size)}"
        }
        if (parsed.provider != null) {
            return providerLabel(parsed.provider)
        }
        return "Cloud VM"
    }

    fun allowedSizes(sizes: List<ManagedSize>, maxSize: String?): List<ManagedSize> {
        if (maxSize.isNullOrEmpty()) return sizes
        val idx = sizes.indexOfFirst { it.size == maxSize }
        return if (idx < 0) sizes else sizes.subList(0, idx + 1)
    }

    fun usableProviders(res: ManagedMachinesResponse?): List<ManagedProviderInfo> {
        if (res == null) return emptyList()
        var providers = res.providers
        if (providers.isEmpty() && res.enabled && res.sizes.isNotEmpty()) {
            providers = listOf(
                ManagedProviderInfo(
                    provider = "boat",
                    displayName = "boat.dev",
                    configured = true,
                    supportsSnapshots = true,
                    supportsFreeStop = true,
                    sizes = res.sizes,
                    enabled = true
                )
            )
        }
        if (!res.enabled && providers.none { isProviderUsable(it) }) return emptyList()
        return providers.filter { isProviderUsable(it) && allowedSizes(it.sizes, res.budget.maxSize).isNotEmpty() }
    }

    fun is24hCommitmentSize(size: ManagedSize?): Boolean = (size?.minBillingHours ?: 0) >= 24

    /** True when the provider lists this size but has no room for it now. Starting it with
     *  the provider named fails at once (`provider_at_capacity`); it is not queued. */
    fun waitsForCapacity(size: ManagedSize?): Boolean = size?.capacity == "waits_for_capacity"

    const val WAITS_FOR_CAPACITY_LABEL = "Waits for capacity"
    const val WAITS_FOR_CAPACITY_HINT =
        "No engine has room for this size now. It waits in lean.ci's queue and boots when one does, up to 30 minutes by default; sizes Boat can match move to Boat after about 3 minutes when no provider was named."

    fun compactSizeSpec(s: ManagedSize): String {
        val parts = mutableListOf("${s.cpu} vCPU · ${num(s.ramGb)} GB")
        if (!s.gpu.isNullOrEmpty()) parts.add(s.gpu)
        if (!s.arch.isNullOrEmpty() && s.arch != "x86_64") parts.add(s.arch)
        return parts.joinToString(" · ")
    }

    fun nodeProvider(labels: List<String>?): String? {
        val known = setOf("boat", "leanci", "hetzner", "vastai", "scaleway", "colab")
        for (raw in labels.orEmpty()) {
            val l = raw.trim().lowercase(Locale.US)
            if (l.startsWith("provider=")) return l.removePrefix("provider=")
            if (l in known) return l
        }
        return null
    }

    fun isProviderEnabled(p: ManagedProviderInfo): Boolean = p.globallyEnabled && p.userEnabled && p.effectiveEnabled

    fun isProviderUsable(p: ManagedProviderInfo): Boolean = p.configured && isProviderEnabled(p)

    fun credentialSourceLabel(source: String?): String = when (source) {
        "settings" -> "Settings"
        "bitwarden" -> "Bitwarden"
        "environment" -> "Environment"
        else -> source.orEmpty()
    }

    fun providerStatusLine(p: ManagedProviderInfo): String {
        if (!p.configured) return if (isProviderEnabled(p)) "Not configured" else "Disabled · Not configured"
        val cred = listOf(credentialSourceLabel(p.credentialSource), p.keyHint.orEmpty())
            .filter { it.isNotEmpty() }
            .joinToString(" ")
        val avail = if (isProviderEnabled(p)) when (p.availability?.status) {
            "saturated" -> "At capacity"
            "degraded" -> "Limited capacity"
            else -> ""
        } else ""
        val statusLabel = when {
            isProviderEnabled(p) -> "Configured"
            !p.globallyEnabled -> "Disabled by admin"
            !p.userEnabled -> "Skipped for your missions"
            else -> "Disabled"
        }
        return listOf(
            statusLabel,
            avail,
            cred
        ).filter { it.isNotEmpty() }.joinToString(" · ")
    }

    /** Row title: the machine's name, falling back to its id. */
    fun title(m: ManagedMachine): String = m.name ?: m.id

    /** Fleet row title: `display_name` for nodes that have one, else the id. */
    fun nodeTitle(nodeId: String, node: OrbRow): String = node.str("display_name") ?: nodeId

    /** Optimistic Destroy: the row flips to "destroying" before the call returns. */
    fun markDestroying(machines: List<ManagedMachine>, id: String): List<ManagedMachine> =
        machines.map { if (it.id == id) it.copy(state = "destroying") else it }

    /** Undo `markDestroying` for one machine after a failed call. */
    fun revert(machines: List<ManagedMachine>, original: ManagedMachine): List<ManagedMachine> =
        machines.map { if (it.id == original.id) original else it }

    private fun stateKind(state: String): Int = when (state) {
        "provisioning" -> 0
        "enrolling" -> 1
        "online", "ready" -> 2
        "destroying" -> 3
        "destroyed" -> 4
        "failed" -> 5
        "stopped" -> 6
        else -> 2
    }

    fun isLive(m: ManagedMachine): Boolean =
        OrbKernel.machineActionAdmitted(stateKind(m.state)).isLive

    fun canAct(m: ManagedMachine): Boolean =
        OrbKernel.machineActionAdmitted(stateKind(m.state)).canAct

    fun isStopped(m: ManagedMachine): Boolean =
        OrbKernel.machineActionAdmitted(stateKind(m.state)).isStopped

    fun canResume(m: ManagedMachine, busy: Boolean = false): Boolean =
        OrbKernel.machineActionAdmitted(stateKind(m.state), isBusy = busy).canResume

    fun canExtend(m: ManagedMachine, providers: List<ManagedProviderInfo> = emptyList()): Boolean {
        if (m.state != "online" && m.state != "ready") return false
        val p = m.provider ?: "boat"
        return providers.firstOrNull { it.provider == p }?.supportsExtend ?: (p == "boat" || p == "colab")
    }

    fun canStop(m: ManagedMachine, providers: List<ManagedProviderInfo> = emptyList()): Boolean {
        if (m.state != "online" && m.state != "ready") return false
        val p = m.provider ?: "boat"
        return providers.firstOrNull { it.provider == p }?.supportsFreeStop ?: (p == "boat")
    }

    fun providerLabel(provider: String?): String = when ((provider ?: "boat").lowercase(Locale.US)) {
        "boat" -> "boat.dev"
        "leanci" -> "lean.ci"
        "hetzner" -> "Hetzner"
        "vastai" -> "Vast.ai"
        "scaleway" -> "Scaleway"
        "colab", "google-colab" -> "Google Colab"
        else -> provider ?: "boat.dev"
    }

    const val GROUP_PREVIEW_LIMIT = 5

    fun machineProviderKey(provider: String?): String {
        val key = (provider ?: "").trim().lowercase(Locale.US)
        return key.ifEmpty { "boat" }
    }

    fun providerDisplayLabel(provider: String?, providers: List<ManagedProviderInfo> = emptyList()): String {
        val key = machineProviderKey(provider)
        val found = providers.firstOrNull { machineProviderKey(it.provider) == key }?.displayName?.trim()
        return if (!found.isNullOrEmpty()) found else providerLabel(key)
    }

    fun groupMachinesByProvider(
        machines: List<ManagedMachine>,
        providers: List<ManagedProviderInfo> = emptyList()
    ): List<ManagedProviderGroup> {
        val buckets = LinkedHashMap<String, MutableList<ManagedMachine>>()
        for (m in machines) {
            val key = machineProviderKey(m.provider)
            buckets.getOrPut(key) { mutableListOf() }.add(m)
        }
        val order = mutableListOf<String>()
        fun push(raw: String?) {
            val key = machineProviderKey(raw)
            if (key !in order) order.add(key)
        }
        for (p in providers) push(p.provider)
        for (p in listOf("boat", "leanci", "hetzner", "vastai", "scaleway", "colab")) push(p)
        for (key in buckets.keys) push(key)
        return order.mapNotNull { key ->
            val list = buckets[key]?.takeIf { it.isNotEmpty() } ?: return@mapNotNull null
            ManagedProviderGroup(
                provider = key,
                label = providerDisplayLabel(key, providers),
                machines = list
            )
        }
    }

    fun providerGroupSummary(machines: List<ManagedMachine>): String {
        val running = machines.filter { isLive(it) }
        val rate = machines
            .filter { it.state == "online" || it.state == "ready" || it.state == "provisioning" || it.state == "enrolling" }
            .sumOf { it.usdPerHour }
        if (running.isNotEmpty()) {
            return "${running.size} running" + if (rate > 0.0) " · ${usdPerHour(rate)}" else ""
        }
        val stoppedCount = machines.count { isStopped(it) }
        if (stoppedCount > 0 && stoppedCount == machines.size) {
            return "$stoppedCount stopped"
        }
        return "${machines.size} ${if (machines.size == 1) "machine" else "machines"}"
    }

    fun sectionTitle(providers: List<ManagedProviderInfo>, machines: List<ManagedMachine>): String {
        val multiConfigured = providers.any { isProviderUsable(it) && it.provider != "boat" }
        val multiActive = machines.any { !it.provider.isNullOrEmpty() && it.provider != "boat" }
        return if (multiConfigured || multiActive) "Managed cloud" else "Managed (boat.dev)"
    }

    fun ttlChoices(defaultMinutes: Int, maxMinutes: Int): List<Int> {
        val cap = if (maxMinutes > 0) maxMinutes else 720
        return listOf(15, 30, 60, 120, 240, 480, 720, 1440, defaultMinutes, cap)
            .filter { it in 1..cap }
            .distinct()
            .sorted()
    }

    fun minutesLabel(minutes: Int): String {
        val h = minutes / 60
        val m = minutes % 60
        return when {
            h > 0 && m > 0 -> "$h h $m min"
            h > 0 -> "$h h"
            else -> "$m min"
        }
    }

    fun parseTime(s: String?): Long? {
        if (s.isNullOrBlank()) return null
        return try {
            Instant.parse(s).toEpochMilli()
        } catch (_: Throwable) {
            try {
                OffsetDateTime.parse(s).toInstant().toEpochMilli()
            } catch (_: Throwable) {
                null
            }
        }
    }

    /** "$0.42", "$12.30", "<$0.01" for tiny non-zero amounts. */
    fun usd(amount: Double?): String {
        if (amount == null || !amount.isFinite()) return "—"
        if (amount > 0 && amount < 0.01) return "<$0.01"
        return "$" + String.format(Locale.US, "%.2f", amount)
    }

    /** "$0.12/h"; three decimals under ten cents so cheap sizes stay distinct. */
    fun usdPerHour(rate: Double?): String {
        if (rate == null || !rate.isFinite()) return "—"
        val digits = if (rate > 0 && rate < 0.1) 3 else 2
        return "$" + String.format(Locale.US, "%.${digits}f", rate) + "/h"
    }

    /** Time left until `expiresAt`: "1h 05m", "4m 09s", "Expired". */
    fun ttlLeft(expiresAt: String, now: Long): String {
        val end = parseTime(expiresAt) ?: return "—"
        val s = Math.floorDiv(end - now, 1000L)
        if (s <= 0) return "Expired"
        val h = s / 3600
        val m = (s % 3600) / 60
        val sec = s % 60
        return if (h > 0) String.format(Locale.US, "%dh %02dm", h, m)
        else String.format(Locale.US, "%dm %02ds", m, sec)
    }

    /** Under ten minutes left: the countdown is highlighted. */
    fun ttlUrgent(expiresAt: String, now: Long): Boolean {
        val end = parseTime(expiresAt) ?: return false
        return end - now < 10 * 60_000L
    }

    /** Cost so far, extrapolated between polls so it ticks with the countdown. */
    fun liveCost(m: ManagedMachine, fetchedAt: Long, now: Long): Double {
        if (m.state != "online" && m.state != "ready" && m.state != "enrolling" && m.state != "provisioning") return m.costUsd
        val until = minOf(now, parseTime(m.expiresAt) ?: now)
        return m.costUsd + maxOf(0L, until - fetchedAt) / 3_600_000.0 * m.usdPerHour
    }

    fun stateLabel(s: String): String = when (s) {
        "provisioning" -> "Provisioning"
        "enrolling" -> "Enrolling"
        "online", "ready" -> "Online"
        "destroying" -> "Destroying…"
        "destroyed" -> "Destroyed"
        "failed" -> "Failed"
        "stopped" -> "Stopped"
        else -> s
    }

    private fun num(v: Double): String =
        if (v == Math.floor(v)) v.toLong().toString() else String.format(Locale.US, "%.1f", v)

    /** "2 vCPU · 4 GB" (plus " · 40 GB disk" when known). */
    fun sizeSpec(m: ManagedMachine): String =
        "${m.cpu} vCPU · ${num(m.ramGb)} GB" + (m.diskGb?.let { " · ${num(it)} GB disk" } ?: "")

    /**
     * "$1.20 spent today of $20.00 · 1 of 3 running"; a null cap or limit is
     * unlimited and drops its "of …" ("$0.11 spent today · 1 running").
     */
    fun budgetLine(b: ManagedBudget): String {
        val spent = "${usd(b.spentTodayUsd)} spent today" + (b.dailyCapUsd?.let { " of ${usd(it)}" } ?: "")
        val running = "${b.active}" + (b.maxConcurrent?.let { " of $it" } ?: "") + " running"
        return "$spent · $running"
    }

    /** True when a cap or limit is set and reached. */
    fun budgetFull(b: ManagedBudget): Boolean =
        (b.maxConcurrent?.let { b.active >= it } ?: false) || (b.dailyCapUsd?.let { b.spentTodayUsd >= it } ?: false)

    /** Size shown to people: the backend's "default" size is "medium". */
    fun sizeLabel(size: String): String = if (size == "default") "medium" else size

    /** "4 vCPU · 8 GB RAM · 50 GB" (disk dropped when unknown). */
    fun specLine(m: ManagedMachine): String =
        "${m.cpu} vCPU · ${num(m.ramGb)} GB RAM" + (m.diskGb?.let { " · ${num(it)} GB" } ?: "")

    /** Owner chip kind, mirroring `machineOwner` in managedMachineModel.ts. */
    sealed interface Owner {
        data class Mission(val id: String) : Owner
        data object User : Owner
        data object None : Owner
    }

    fun owner(m: ManagedMachine): Owner = when {
        !m.ownerMissionId.isNullOrEmpty() -> Owner.Mission(m.ownerMissionId)
        m.ownerKind == "user" -> Owner.User
        else -> Owner.None
    }

    fun reapReasonLabel(reason: String): String = when (reason) {
        "ttl_expired" -> "TTL"
        "idle_no_owner" -> "idle, no owner"
        "idle_user_owned", "working_owner_idle" -> "idle"
        "owner_missing" -> "owner deleted"
        else -> reason.replaceFirst(Regex("^owner_"), "owner ").replace(Regex("_idle$"), ", idle").replace('_', ' ')
    }

    fun machineCounts(machines: List<ManagedMachine>): MachineCounts {
        val missions = mutableSetOf<String>()
        var active = 0
        var stopped = 0
        for (m in machines) {
            when {
                isLive(m) -> active++
                isStopped(m) -> stopped++
                else -> continue
            }
            m.ownerMissionId?.takeIf { it.isNotEmpty() }?.let { missions += it }
            m.activeMissionIds.filter { it.isNotEmpty() }.forEach { missions += it }
        }
        return MachineCounts(active, stopped, missions.size)
    }

    /** "3 active · 1 stopped · 2 missions". */
    fun machineCountsLine(c: MachineCounts): String =
        "${c.active} active · ${c.stopped} stopped · ${c.missions} ${if (c.missions == 1) "mission" else "missions"}"

    /** Why a provider was skipped: "provider_at_capacity" -> "at capacity". */
    fun fallbackReasonLabel(reason: String): String = when (reason) {
        "provider_at_capacity", "default_provider_at_capacity" -> "at capacity"
        "provider_disabled" -> "disabled"
        "provider_disabled_for_user" -> "off for you"
        "managed_provider_unavailable" -> "not configured"
        "managed_spawn_rejected" -> "over its limit"
        else -> reason.replace('_', ' ')
    }

    /** "45 s", "1 min 34 s", "1 h 05 min". */
    fun secondsLabel(sec: Long): String {
        val s = maxOf(0L, sec)
        if (s < 60) return "$s s"
        if (s < 3600) return "${s / 60} min" + (if (s % 60 != 0L) " ${s % 60} s" else "")
        return String.format(Locale.US, "%d h %02d min", s / 3600, s % 3600 / 60)
    }

    /** "Fell back from lean.ci (at capacity) · Ready in 1 min 34 s"; null when there is neither. */
    fun provenanceLine(m: ManagedMachine): String? {
        val parts = mutableListOf<String>()
        m.providerFallback?.let { parts += "Fell back from ${providerLabel(it.from)} (${fallbackReasonLabel(it.reason)})" }
        m.spawnToReadySec?.let { parts += "Ready in ${secondsLabel(it)}" }
        return parts.takeIf { it.isNotEmpty() }?.joinToString(" · ")
    }

    private fun waitSpan(secs: Long): String = if (secs < 60) "${maxOf(0L, secs)} s" else "${Math.round(secs / 60.0)} min"

    /** "Waiting for capacity · 4 min of 30 min · ETA 6 min · #2 in queue" for a machine in
     *  its provider's queue; null otherwise. Same text as desktop's `queueLine`. */
    fun queueLine(q: ManagedQueueWait?, now: Long): String? {
        if (q == null) return null
        val since = parseTime(q.queuedAt)
        val waited = if (since != null) maxOf(q.waitedSecs, Math.round((now - since) / 1000.0)) else q.waitedSecs
        return listOfNotNull(
            "Waiting for capacity",
            "${waitSpan(waited)} of ${waitSpan(q.maxWaitSecs)}",
            q.etaSecs?.let { "ETA ${waitSpan(it)}" } ?: q.position?.let { "can't fit on any engine" },
            q.position?.let { "#$it in queue" },
            q.fallbackAfterSecs?.let { "Boat after ${waitSpan(it)}" }
        ).joinToString(" · ")
    }

    /** "Reaps in 5 min (owner completed)", "Reap due (…)"; null when nothing is scheduled. */
    fun reapLine(m: ManagedMachine, now: Long): String? {
        if (!isLive(m)) return null
        if (m.reapReason?.startsWith("awaiting_deletable_at:") == true) {
            val at = parseTime(m.deletableAt ?: m.reapAt) ?: return null
            val mins = Math.ceil((at - now) / 60_000.0).toLong()
            if (mins <= 0) return "24h lease ended · deleting"
            if (mins < 60) return "Deletes when 24h lease ends in $mins min"
            return String.format(Locale.US, "Deletes when 24h lease ends in %d h %02d min", mins / 60, mins % 60)
        }
        val at = parseTime(m.reapAt) ?: return null
        val why = m.reapReason?.let { " (${reapReasonLabel(it)})" } ?: ""
        val mins = Math.ceil((at - now) / 60_000.0).toLong()
        if (mins <= 0) return "Reap due$why"
        if (mins < 60) return "Reaps in $mins min$why"
        return String.format(Locale.US, "Reaps in %d h %02d min", mins / 60, mins % 60) + why
    }

    /** Short TTL: "21 min left", "1 h 05 min left", "<1 min left", "Expired". */
    fun ttlShort(expiresAt: String, now: Long): String {
        val end = parseTime(expiresAt) ?: return "—"
        val left = end - now
        if (left <= 0) return "Expired"
        val mins = left / 60_000
        if (mins < 1) return "<1 min left"
        val h = mins / 60
        val m = mins % 60
        return if (h > 0) String.format(Locale.US, "%d h %02d min left", h, m) else "$mins min left"
    }

    /** Fraction of the TTL left (0..1), from created_at to expires_at; null when unknown. */
    fun ttlFraction(m: ManagedMachine, now: Long): Float? {
        val start = parseTime(m.createdAt) ?: return null
        val end = parseTime(m.expiresAt) ?: return null
        if (end <= start) return null
        return ((end - now).toDouble() / (end - start)).coerceIn(0.0, 1.0).toFloat()
    }

    /** "<$0.01 so far · $0.036/h". */
    fun costLine(m: ManagedMachine, fetchedAt: Long, now: Long): String =
        "${usd(liveCost(m, fetchedAt, now))} so far · ${usdPerHour(m.usdPerHour)}"

    /** Final cost line for a destroyed/failed machine. */
    fun finalCostLine(m: ManagedMachine): String = "${usd(m.costUsd)} total"

    /** Mission chip text: the title (truncated) or the short id. */
    fun missionChip(missionId: String, title: String?, max: Int = 24): String {
        val t = title?.trim()?.takeIf { it.isNotEmpty() } ?: return missionId.take(8)
        return if (t.length > max) t.take(max - 1).trimEnd() + "…" else t
    }

    /** Title from GET /api/control/missions/:id (bare mission or `{mission: …}`). */
    fun missionTitle(d: OrbDict): String? =
        OrbJSON.str(OrbJSON.dict(d["mission"]) ?: d, "title", "name")

    /** Machines destroyed or failed during the last 24 hours, newest first. */
    fun recentMachines(machines: List<ManagedMachine>, now: Long): List<ManagedMachine> =
        machines.filter { !isLive(it) && !isStopped(it) }
            .mapNotNull { m -> (parseTime(m.destroyedAt) ?: parseTime(m.createdAt))?.let { m to it } }
            .filter { now - it.second <= 86_400_000L }
            .sortedByDescending { it.second }
            .map { it.first }

    /** Human message for a failed managed-machine request. */
    fun errorMessage(e: Throwable): String {
        val err = e as? OrbError ?: return e.message ?: e.toString()
        val body = OrbJSON.dict(err.body?.let { OrbJSON.parse(it) })
        val code = OrbJSON.str(body, "error") ?: ""
        val message = OrbJSON.str(body, "message") ?: ""
        val prefix = when (code) {
            "budget_exceeded" -> "Daily budget reached"
            "quota_exceeded" -> "Machine limit reached"
            "provider_disabled" -> "Provider disabled"
            "provider_at_capacity" -> "Provider at capacity"
            else -> ""
        }
        if (prefix.isNotEmpty()) return if (message.isNotEmpty()) "$prefix: $message" else "$prefix."
        return message.ifEmpty { err.message.ifEmpty { "Request failed (${err.status})" } }
    }
}

package sh.sandboxed.dashboard.orb

import android.content.Context
import android.content.SharedPreferences
import android.util.Base64
import androidx.compose.runtime.Immutable
import androidx.compose.ui.graphics.Color
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.CompletableDeferred
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.Job
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.async
import kotlinx.coroutines.awaitAll
import kotlinx.coroutines.coroutineScope
import kotlinx.coroutines.delay
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.SharingStarted
import kotlinx.coroutines.flow.distinctUntilChanged
import kotlinx.coroutines.flow.stateIn
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.flow.asStateFlow
import kotlinx.coroutines.isActive
import kotlinx.coroutines.launch
import kotlinx.coroutines.sync.Mutex
import kotlinx.coroutines.sync.withLock
import kotlinx.coroutines.withContext
import kotlinx.coroutines.withTimeoutOrNull
import kotlinx.serialization.json.Json
import kotlinx.serialization.json.JsonArray
import kotlinx.serialization.json.JsonElement
import kotlinx.serialization.json.JsonNull
import kotlinx.serialization.json.JsonObject
import kotlinx.serialization.json.JsonPrimitive
import kotlinx.serialization.json.booleanOrNull
import kotlinx.serialization.json.contentOrNull
import kotlinx.serialization.json.doubleOrNull
import kotlinx.serialization.json.intOrNull
import kotlinx.serialization.json.longOrNull
import okhttp3.MediaType.Companion.toMediaType
import okhttp3.OkHttpClient
import okhttp3.Protocol
import okhttp3.Request
import okhttp3.RequestBody.Companion.toRequestBody
import okhttp3.Response
import okhttp3.ResponseBody.Companion.toResponseBody
import okhttp3.WebSocket
import okhttp3.WebSocketListener
import okhttp3.sse.EventSource
import okhttp3.sse.EventSourceListener
import okhttp3.sse.EventSources
import sh.sandboxed.dashboard.util.TokenCrypto
import java.io.File
import java.io.IOException
import java.net.URLEncoder
import java.security.MessageDigest
import java.time.Instant
import java.time.OffsetDateTime
import java.time.format.DateTimeFormatter
import java.util.UUID
import java.util.concurrent.ConcurrentHashMap
import java.util.concurrent.TimeUnit

typealias OrbDict = Map<String, Any?>

object OrbJSON {
    private val json = Json {
        ignoreUnknownKeys = true
        isLenient = true
    }

    fun parse(bytes: ByteArray): Any? = try {
        parse(bytes.decodeToString())
    } catch (_: Throwable) {
        null
    }

    fun parse(text: String): Any? = try {
        val elem = json.parseToJsonElement(text)
        fromJsonElement(elem)
    } catch (_: Throwable) {
        null
    }

    private fun fromJsonElement(elem: JsonElement): Any? = when (elem) {
        is JsonNull -> null
        is JsonPrimitive -> {
            if (elem.isString) {
                elem.content
            } else {
                elem.booleanOrNull
                    ?: elem.longOrNull?.let { l ->
                        if (l in Int.MIN_VALUE..Int.MAX_VALUE) l.toInt() else l
                    }
                    ?: elem.doubleOrNull
                    ?: elem.contentOrNull
            }
        }
        is JsonArray -> elem.map { fromJsonElement(it) }
        is JsonObject -> elem.entries.associate { (k, v) -> k to fromJsonElement(v) }
    }

    fun toJsonElement(value: Any?): JsonElement = when (value) {
        null -> JsonNull
        is JsonElement -> value
        is Boolean -> JsonPrimitive(value)
        is Number -> JsonPrimitive(value)
        is String -> JsonPrimitive(value)
        is Map<*, *> -> JsonObject(
            value.entries.mapNotNull { (k, v) ->
                (k as? String)?.let { key -> key to toJsonElement(v) }
            }.toMap()
        )
        is Iterable<*> -> JsonArray(value.map { toJsonElement(it) })
        is Array<*> -> JsonArray(value.map { toJsonElement(it) })
        else -> JsonPrimitive(value.toString())
    }

    fun stringify(value: Any?): String = try {
        json.encodeToString(JsonElement.serializer(), toJsonElement(value))
    } catch (_: Throwable) {
        "{}"
    }

    @Suppress("UNCHECKED_CAST")
    fun dict(value: Any?): OrbDict? = value as? OrbDict

    @Suppress("UNCHECKED_CAST")
    fun dictList(value: Any?): List<OrbDict> = when (value) {
        is List<*> -> value.mapNotNull { it as? OrbDict }
        else -> emptyList()
    }

    fun str(dict: OrbDict?, vararg keys: String): String? {
        if (dict == null) return null
        for (key in keys) {
            when (val raw = dict[key]) {
                is String -> {
                    val trimmed = raw.trim()
                    if (trimmed.isNotEmpty()) return trimmed
                }
                is Int -> return raw.toString()
                is Long -> return raw.toString()
                is Double -> return raw.toLong().toString()
            }
        }
        return null
    }

    fun rawStr(dict: OrbDict?, vararg keys: String): String? {
        if (dict == null) return null
        for (key in keys) {
            val raw = dict[key] as? String
            if (!raw.isNullOrEmpty()) return raw
        }
        return null
    }

    fun int(dict: OrbDict?, vararg keys: String): Int? {
        if (dict == null) return null
        for (key in keys) {
            when (val raw = dict[key]) {
                is Int -> return raw
                is Long -> return raw.toInt()
                is Double -> return raw.toInt()
                is Number -> return raw.toInt()
                is String -> raw.trim().toIntOrNull()?.let { return it }
            }
        }
        return null
    }

    fun double(dict: OrbDict?, vararg keys: String): Double? {
        if (dict == null) return null
        for (key in keys) {
            when (val raw = dict[key]) {
                is Double -> return raw
                is Float -> return raw.toDouble()
                is Int -> return raw.toDouble()
                is Long -> return raw.toDouble()
                is Number -> return raw.toDouble()
                is String -> raw.trim().toDoubleOrNull()?.let { return it }
            }
        }
        return null
    }

    fun bool(dict: OrbDict?, vararg keys: String): Boolean? {
        if (dict == null) return null
        for (key in keys) {
            when (val raw = dict[key]) {
                is Boolean -> return raw
                is Number -> return raw.toInt() != 0
                is String -> when (raw.trim().lowercase()) {
                    "true", "1", "yes" -> return true
                    "false", "0", "no" -> return false
                }
            }
        }
        return null
    }

    fun strList(dict: OrbDict?, vararg keys: String): List<String> {
        if (dict == null) return emptyList()
        for (key in keys) {
            val list = dict[key] as? List<*> ?: continue
            val strings = list.mapNotNull { (it as? String)?.trim()?.takeIf { s -> s.isNotEmpty() } }
            if (strings.isNotEmpty()) return strings
        }
        return emptyList()
    }

    fun dateEpochMs(raw: String?): Long? {
        val text = raw?.trim()?.takeIf { it.isNotEmpty() } ?: return null
        return try {
            Instant.parse(text).toEpochMilli()
        } catch (_: Throwable) {
            try {
                OffsetDateTime.parse(text, DateTimeFormatter.ISO_OFFSET_DATE_TIME).toInstant().toEpochMilli()
            } catch (_: Throwable) {
                null
            }
        }
    }

    fun relative(raw: String?, nowMs: Long = System.currentTimeMillis()): String {
        val epochMs = dateEpochMs(raw) ?: return ""
        return relativeSeconds(maxOf(0L, (nowMs - epochMs) / 1000L))
    }

    /** Elapsed seconds -> "now" / "Nm" (min 1) / "Nh" / "Nd" / "Nw"; see shared/orb-spec/fixtures/relative-time.json. */
    fun relativeSeconds(elapsed: Long): String =
        OrbKernel.relativeTimeString(elapsed.coerceIn(0L, Int.MAX_VALUE.toLong()))

    fun cleanTitle(raw: String?): String {
        val value = raw?.trim()?.takeIf { it.isNotEmpty() }?.let { OrbSkillSlash.skillPreview(it) } ?: return "Untitled"
        val firstLine = value.lineSequence()
            .map { it.trim() }
            .firstOrNull { it.isNotEmpty() } ?: "Untitled"
        val stripped = firstLine.replace(Regex("^[#*\\-`>\\s]+"), "")
        return if (stripped.isEmpty()) firstLine else stripped
    }
}

data class ClientPlacementDevice(val id: String?, val label: String?)

const val CLIENT_DEVICE_TAG = "client-device:"
const val CLIENT_DEVICE_LABEL_TAG = "client-device-label:"
const val ANOTHER_DEVICE_LABEL = "Another device"

@Immutable
data class OrbRow(
    val id: String,
    val raw: OrbDict
) {
    constructor(raw: OrbDict, fallback: String = UUID.randomUUID().toString()) : this(
        // Persisted multiplex rows still need a distinct display key, but
        // their sequence does not identify a database row.
        id = (if (raw["id"] == null && raw["event_type"] is String) (raw["sequence"] as? Number)?.toString() else null)
            ?: OrbJSON.str(raw, "id", "slug", "session_id", "mission_id", "name", "key", "path") ?: fallback,
        raw = raw
    )

    // Precompute a compact revision stamp once per immutable row so Compose structural
    // equality checks stay O(1) instead of recursively walking nested JSON maps/lists.
    private val revisionStamp: Int = computeRevisionStamp(raw)

    fun str(vararg keys: String): String? = OrbJSON.str(raw, *keys)
    fun int(vararg keys: String): Int? = OrbJSON.int(raw, *keys)
    fun double(vararg keys: String): Double? = OrbJSON.double(raw, *keys)
    fun bool(vararg keys: String): Boolean? = OrbJSON.bool(raw, *keys)
    fun dict(key: String): OrbDict? = OrbJSON.dict(raw[key])
    fun rows(key: String): List<OrbRow> = OrbJSON.dictList(raw[key]).mapIndexed { idx, item ->
        OrbRow(item, "$id-$key-$idx")
    }

    val isParticipant: Boolean
        get() = str("viewer_role") == "participant"

    val ownerUsername: String?
        get() = str("owner_username")?.trim()?.takeIf { it.isNotEmpty() }

    fun isClientPlacement(): Boolean {
        val pk = str("placement_kind")?.trim() ?: ""
        if (pk.isNotEmpty()) {
            return pk == "client" || pk.startsWith("client:")
        }
        return str("origin") == "orb-client" ||
            OrbJSON.strList(raw, "tags").contains("placement:client")
    }

    /** The device that runs a client-placed mission (docs/client-placement-device.md); null on a server. */
    fun clientPlacementDevice(): ClientPlacementDevice? {
        if (!isClientPlacement()) return null
        val tags = OrbJSON.strList(raw, "tags")
        fun tag(prefix: String) = tags.firstOrNull { it.startsWith(prefix) }?.removePrefix(prefix)?.trim()?.takeIf { it.isNotEmpty() }
        val pk = str("placement_kind")?.trim() ?: ""
        val id = pk.takeIf { it.startsWith("client:") }?.removePrefix("client:")?.trim()?.takeIf { it.isNotEmpty() }
            ?: tag(CLIENT_DEVICE_TAG)
        return ClientPlacementDevice(id, tag(CLIENT_DEVICE_LABEL_TAG))
    }

    /** Runs here when this device holds its local binding or Core recorded this device's machine id. */
    fun isOnThisDevice(thisDeviceId: String?, hasLocalBinding: Boolean): Boolean {
        if (hasLocalBinding) return true
        val id = clientPlacementDevice()?.id ?: return false
        val mine = thisDeviceId?.trim()?.takeIf { it.isNotEmpty() } ?: return false
        return id.equals(mine, ignoreCase = true)
    }

    /** "This phone", the other device's label, or null for a mission on a server. */
    fun clientMachineLabel(thisDeviceId: String?, hasLocalBinding: Boolean, thisDeviceLabel: String = "This phone"): String? {
        if (isOnThisDevice(thisDeviceId, hasLocalBinding)) return thisDeviceLabel
        val device = clientPlacementDevice() ?: return null
        return device.label ?: ANOTHER_DEVICE_LABEL
    }

    fun supersededSuccessorId(): String? =
        str("superseded_by_mission_id")?.trim()?.takeIf { it.isNotEmpty() }

    fun hasTypedSuperseded(): Boolean {
        val st = (str("status") ?: "").trim().lowercase()
        return st == "superseded" || supersededSuccessorId() != null
    }

    override fun equals(other: Any?): Boolean {
        if (this === other) return true
        if (other !is OrbRow) return false
        if (id != other.id || revisionStamp != other.revisionStamp || raw.size != other.raw.size) return false
        return raw === other.raw || raw == other.raw
    }

    override fun hashCode(): Int = 31 * id.hashCode() + revisionStamp

    companion object {
        private fun computeRevisionStamp(raw: OrbDict): Int {
            var h = raw.size
            h = 31 * h + (raw["updated_at"]?.hashCode() ?: 0)
            h = 31 * h + (raw["status"]?.hashCode() ?: raw["state"]?.hashCode() ?: 0)
            h = 31 * h + (raw["title"]?.hashCode() ?: raw["name"]?.hashCode() ?: 0)
            h = 31 * h + (raw["sequence"]?.hashCode() ?: 0)
            h = 31 * h + (raw["first_viewed_at"]?.hashCode() ?: 0)
            h = 31 * h + (raw["enabled"]?.hashCode() ?: 0)
            h = 31 * h + (raw["effective_enabled"]?.hashCode() ?: 0)
            h = 31 * h + (raw["viewer_role"]?.hashCode() ?: 0)
            h = 31 * h + (raw["project"]?.hashCode() ?: 0)
            h = 31 * h + (raw["folder"]?.hashCode() ?: 0)
            h = 31 * h + (raw["placement_revision"]?.hashCode() ?: 0)
            return h
        }
    }
}

data class OrbPlacementCommitItem(
    val missionId: String,
    val project: String?,
    val folder: String,
    val placementRevision: Long,
    val explicitProject: Boolean = false,
    val isPreview: Boolean = false
)

class OrbApprovalTransferConfirmationException(
    override val message: String,
    val targetProject: String,
    val activeGrants: List<ActiveGrant>,
    val pendingRequests: List<PendingRequest>
) : Exception(message) {
    data class ActiveGrant(val id: String, val secretName: String, val sourceProject: String?)
    data class PendingRequest(val id: String, val secretName: String, val operation: String)

    companion object {
        fun parse(error: Throwable): OrbApprovalTransferConfirmationException? {
            val http = error as? OrbError ?: return null
            if (http.status != 409 || http.body.isNullOrBlank()) return null
            val json = OrbJSON.dict(OrbJSON.parse(http.body)) ?: return null
            if (OrbJSON.str(json, "code") != "approval_transfer_confirmation_required") return null
            val grantsRaw = OrbJSON.dictList(json["active_grants"]).ifEmpty { OrbJSON.dictList(json["grants"]) }
            val grants = grantsRaw.map { g ->
                ActiveGrant(
                    id = OrbJSON.str(g, "id") ?: "",
                    secretName = OrbJSON.str(g, "secret_name") ?: "",
                    sourceProject = OrbJSON.str(g, "source_project")
                )
            }
            val pendingRaw = OrbJSON.dictList(json["pending_requests"]).ifEmpty { OrbJSON.dictList(json["pending"]) }
            val pending = pendingRaw.map { p ->
                PendingRequest(
                    id = OrbJSON.str(p, "id") ?: "",
                    secretName = OrbJSON.str(p, "secret_name") ?: "",
                    operation = OrbJSON.str(p, "operation") ?: ""
                )
            }
            val msg = OrbJSON.str(json, "error", "message")
                ?: "Secret approvals on this conversation will be affected by moving to another project."
            return OrbApprovalTransferConfirmationException(
                message = msg,
                targetProject = OrbJSON.str(json, "target_project") ?: "",
                activeGrants = grants,
                pendingRequests = pending
            )
        }
    }
}

data class OrbNestedMission(
    val mission: OrbRow,
    val children: List<OrbNestedMission>,
    val depth: Int,
    /** An earlier version (fork) of the conversation it is listed in. */
    val version: Boolean = false
) {
    val id: String get() = mission.id
    private val launched: List<OrbNestedMission> get() = children.filterNot { it.version }
    val childCount: Int get() = launched.size + launched.sumOf { it.childCount }
    val runningChildCount: Int
        get() = launched.count { OrbMissionTree.isLive(it.mission) } +
            launched.sumOf { it.runningChildCount }
    val versionCount: Int get() = children.count { it.version }
}

object OrbMissionTree {
    private const val LEGACY_FORK_SUFFIX = " · fork"

    /** The conversation this one was forked from (a `fork-of:` tag, or an older fork stored as a child). */
    fun forkSource(mission: OrbRow): String? {
        OrbJSON.strList(mission.raw, "tags").firstOrNull { it.startsWith("fork-of:") }?.let { return it.drop(8) }
        val parent = mission.str("parent_mission_id")
        return if (!parent.isNullOrEmpty() && (mission.str("title") ?: "").endsWith(LEGACY_FORK_SUFFIX)) parent else null
    }

    /** Forks share the conversation's name. */
    fun forkTitle(title: String): String = title.removeSuffix(LEGACY_FORK_SUFFIX)

    data class Seen(
        val title: String? = null,
        val project: String? = null,
        val status: String? = null,
        val backend: String? = null
    )

    private data class CachedAncestor(val row: OrbRow, val fetchedAtMs: Long)

    const val ANCESTOR_TTL_MS = 60_000L
    const val RECENT_OPEN_MS = 7L * 24 * 60 * 60 * 1000
    private val LIVE_OPEN_STATES = setOf(
        "active", "running", "pending", "queued", "awaiting_user", "resuming", "starting", "waiting_background"
    )
    private val RECENT_OPEN_STATES = setOf("interrupted", "failed", "paused", "blocked")

    /** Parent links and `/btw` subtree markers are sticky (docs/specs/sidebar-hierarchy.md):
     * a payload that omits the link never moves a known child to the root or leaks a `/btw` worker. */
    private data class KnownParent(val id: String, val revision: Long, val direct: Boolean)
    private val knownParents = java.util.concurrent.ConcurrentHashMap<String, KnownParent>()
    private val knownBtw = java.util.concurrent.ConcurrentHashMap.newKeySet<String>()
    private val seenFacts = java.util.concurrent.ConcurrentHashMap<String, Seen>()
    private val ancestorCache = java.util.concurrent.ConcurrentHashMap<String, CachedAncestor>()
    private val goneIds = java.util.concurrent.ConcurrentHashMap.newKeySet<String>()

    data class PlacementState(
        val project: String,
        val folder: String,
        val revision: Long,
        val pendingOpId: Int = 0,
        val optimisticProject: String? = null,
        val optimisticFolder: String? = null
    )

    val localClientId: String = java.util.UUID.randomUUID().toString()
    private val placements = java.util.concurrent.ConcurrentHashMap<String, PlacementState>()
    private val stagedRows = java.util.concurrent.ConcurrentHashMap<String, OrbRow>()
    private val nextPlacementOpId = java.util.concurrent.atomic.AtomicInteger(0)

    fun resolveLocalAckOpId(clientOpId: Int, clientId: String?): Int {
        if (clientOpId <= 0 || clientId.isNullOrEmpty()) return 0
        return if (clientId == localClientId) clientOpId else 0
    }

    fun retainStagedRows(rows: Collection<OrbRow>) {
        if (rows.isEmpty()) return
        if (stagedRows.size > 256) stagedRows.clear()
        for (row in rows) {
            if (row.id.isNotEmpty()) stagedRows[row.id] = row
        }
    }

    fun stagedRow(id: String): OrbRow? = if (id.isEmpty()) null else stagedRows[id]

    /** Merges any in-flight optimistic destination preview rows (`pendingOpId != 0`) into `rows`
     * so a concurrent destination `projectMissions()` load finishing before `POST /move` commits never drops the preview. */
    fun mergePendingStagedRows(rows: List<OrbRow>, projectSlug: String): List<OrbRow> {
        val target = projectSlug.trim()
        if (target.isEmpty()) return rows
        val existingIds = rows.mapTo(HashSet()) { it.id }
        val previews = ArrayList<OrbRow>()
        for ((mid, st) in placements) {
            if (st.pendingOpId == 0 || mid in existingIds) continue
            val effProj = st.optimisticProject ?: st.project
            if (!effProj.equals(target, ignoreCase = true)) continue
            val base = stagedRows[mid] ?: continue
            if (isBtwMission(base)) continue
            val isChild = parentId(base) != null
            val patched = OrbReadCache.patchRowPlacement(
                base,
                OrbPlacementCommitItem(
                    missionId = mid,
                    project = effProj,
                    folder = if (isChild) "" else (st.optimisticFolder ?: st.folder),
                    placementRevision = st.revision,
                    explicitProject = true,
                    isPreview = true
                )
            )
            previews.add(patched)
        }
        if (previews.isEmpty()) return rows
        val out = ArrayList<OrbRow>(rows.size + previews.size).apply { addAll(rows) }
        for (preview in previews) {
            OrbReadCache.insertRowByRecency(out, preview)
        }
        return out
    }

    fun normalizeFolder(raw: String?): String {
        if (raw.isNullOrBlank()) return ""
        return raw.trim().trim('/')
            .split('/')
            .map { it.trim() }
            .filter { it.isNotEmpty() }
            .joinToString("/")
    }

    fun allocateOpId(): Int {
        while (true) {
            val cur = nextPlacementOpId.get()
            val next = if (cur >= 65535) 1 else cur + 1
            if (nextPlacementOpId.compareAndSet(cur, next)) return next
        }
    }

    fun placementOf(id: String): PlacementState? = if (id.isEmpty()) null else placements[id]

    fun hasAuthoritativePlacement(mission: OrbRow): Boolean {
        val id = mission.str("id") ?: mission.id
        if (id.isEmpty()) return false
        val st = placements[id] ?: return false
        return st.revision > 0L || st.pendingOpId != 0
    }

    /** Filters a fetched project mission list (`ownIds` + `withAncestors`) by each row's reconciled
     * project so stale in-flight refreshes never reinsert conversations moved out optimistically or authoritatively. */
    fun filterToProjectScope(rows: List<OrbRow>, projectSlug: String, ownIds: Set<String>): List<OrbRow> {
        val target = projectSlug.trim()
        return rows.filter { m ->
            val effective = effectiveProject(m)
            if (effective.isNotEmpty()) {
                effective.equals(target, ignoreCase = true)
            } else if (hasAuthoritativePlacement(m)) {
                false
            } else {
                m.id in ownIds
            }
        }
    }

    /** Snapshots root missions under `oldFolder` before any async move runs and groups IDs by
     * destination folder so fork-family expansion on the leader never corrupts sibling suffixes. */
    fun planVirtualFolderMigration(
        missions: List<OrbRow>,
        oldFolder: String,
        destination: String
    ): List<Pair<String, List<String>>> {
        val normOld = normalizeFolder(oldFolder)
        val normDest = normalizeFolder(destination)
        if (normOld.isEmpty() || normOld == normDest) return emptyList()
        val byTarget = LinkedHashMap<String, MutableList<String>>()
        val seenIds = HashSet<String>()
        for (m in missions) {
            if (m.id.isEmpty() || parentId(m) != null || !seenIds.add(m.id)) continue
            val f = folderPath(m) ?: ""
            if (f == normOld || f.startsWith("$normOld/")) {
                val suffix = f.removePrefix(normOld)
                val targetFolder = normalizeFolder(normDest + suffix)
                byTarget.getOrPut(targetFolder) { mutableListOf() }.add(m.id)
            }
        }
        return byTarget.entries
            .filter { it.value.isNotEmpty() }
            .map { it.key to it.value.toList() }
    }

    fun projectSlug(mission: OrbRow): String? {
        observe(mission)
        val id = mission.str("id") ?: mission.id
        placements[id]?.let { state ->
            val effective = state.optimisticProject ?: state.project
            return effective.takeIf { it.isNotEmpty() }
        }
        val pName = (mission.str("project", "project_slug", "project_id", "project_name") ?: "").trim()
        if (pName.isNotEmpty()) return pName
        return seenFacts[id]?.project?.takeIf { it.isNotEmpty() }
    }

    /** Resolves the mission's effective project slug, honoring an authoritative unassigned (`""`) placement over stale row fields. */
    fun effectiveProject(mission: OrbRow, fallback: String? = null): String {
        val slug = projectSlug(mission)
        if (slug != null) return slug
        val id = mission.str("id") ?: mission.id
        if (id.isNotEmpty() && placements.containsKey(id)) return ""
        val pName = (mission.str("project", "project_slug", "project_id", "project_name") ?: "").trim()
        if (pName.isNotEmpty()) return pName
        return fallback?.trim() ?: ""
    }

    fun stageOptimisticPlacement(
        missionIds: Collection<String>,
        opId: Int,
        targetProject: String?,
        targetFolder: String
    ) {
        val cleanFolder = normalizeFolder(targetFolder)
        val cleanProject = targetProject?.trim()
        for (id in missionIds) {
            if (id.isEmpty()) continue
            val isChild = knownParents.containsKey(id)
            val effFolder = if (isChild) "" else cleanFolder
            placements.compute(id) { _, prev ->
                val curRev = prev?.revision ?: 0L
                val verdict = OrbKernel.placementMergeStep(
                    curRev = curRev,
                    incRev = curRev,
                    pendingOpId = prev?.pendingOpId ?: 0,
                    ackOpId = opId,
                    sourceKind = 2,
                    hasPlacement = true
                )
                if (!verdict.admitted) {
                    prev
                } else {
                    val curProj = cleanProject ?: prev?.project ?: seenFacts[id]?.project ?: ""
                    PlacementState(
                        project = prev?.project ?: curProj,
                        folder = prev?.folder ?: effFolder,
                        revision = curRev,
                        pendingOpId = opId,
                        optimisticProject = curProj,
                        optimisticFolder = effFolder
                    )
                }
            }
        }
    }

    fun rollbackOptimisticPlacement(opId: Int): List<OrbPlacementCommitItem> {
        if (opId <= 0) return emptyList()
        val reverted = mutableListOf<OrbPlacementCommitItem>()
        for (id in placements.keys.toList()) {
            placements.computeIfPresent(id) { _, cur ->
                val verdict = OrbKernel.placementMergeStep(
                    curRev = cur.revision,
                    incRev = cur.revision,
                    pendingOpId = cur.pendingOpId,
                    ackOpId = opId,
                    sourceKind = 3,
                    hasPlacement = false
                )
                if (!verdict.admitted) {
                    cur
                } else {
                    reverted.add(
                        OrbPlacementCommitItem(
                            missionId = id,
                            project = cur.project.takeIf { it.isNotEmpty() },
                            folder = if (knownParents.containsKey(id)) "" else cur.folder,
                            placementRevision = cur.revision
                        )
                    )
                    cur.copy(pendingOpId = 0, optimisticProject = null, optimisticFolder = null)
                }
            }
        }
        return reverted
    }

    fun commitAuthoritativePlacements(
        items: List<OrbPlacementCommitItem>,
        ackOpId: Int = 0
    ): List<OrbPlacementCommitItem> {
        val accepted = mutableListOf<OrbPlacementCommitItem>()
        for (candidate in items) {
            if (candidate.missionId.isEmpty()) continue
            val item = if (versionNumber(candidate.placementRevision) != null) candidate else candidate.copy(placementRevision = 0L)
            val isChild = knownParents.containsKey(item.missionId)
            val incFolder = if (isChild) "" else normalizeFolder(item.folder)
            val incProj = item.project?.trim() ?: ""
            var committedItem: OrbPlacementCommitItem? = null
            placements.compute(item.missionId) { _, prev ->
                val curRev = prev?.revision ?: 0L
                val pendingOp = prev?.pendingOpId ?: 0
                val verdict = OrbKernel.placementMergeStep(
                    curRev = curRev,
                    incRev = item.placementRevision,
                    pendingOpId = pendingOp,
                    ackOpId = ackOpId,
                    sourceKind = 1,
                    hasPlacement = true
                )
                if (!verdict.admitted) {
                    if (ackOpId != 0 && prev != null && pendingOp == ackOpId && item.placementRevision < curRev) {
                        val rbVerdict = OrbKernel.placementMergeStep(
                            curRev = curRev,
                            incRev = curRev,
                            pendingOpId = pendingOp,
                            ackOpId = ackOpId,
                            sourceKind = 3,
                            hasPlacement = false
                        )
                        if (rbVerdict.admitted) {
                            val settledFolder = if (isChild) "" else prev.folder
                            val resolved = OrbPlacementCommitItem(
                                missionId = item.missionId,
                                project = prev.project.takeIf { it.isNotEmpty() },
                                folder = settledFolder,
                                placementRevision = curRev,
                                explicitProject = true
                            )
                            committedItem = resolved
                            accepted.add(resolved)
                            prev.copy(
                                folder = settledFolder,
                                pendingOpId = 0,
                                optimisticProject = null,
                                optimisticFolder = null
                            )
                        } else {
                            prev
                        }
                    } else {
                        prev
                    }
                } else {
                    val effProj = if (item.explicitProject) incProj else incProj.ifEmpty { prev?.project ?: seenFacts[item.missionId]?.project ?: "" }
                    val nextRev = maxOf(curRev, item.placementRevision, verdict.nextRev32)
                    val nextPending = if (verdict.clearPending) 0 else pendingOp
                    if (verdict.clearPending || nextPending == 0) {
                        val resolved = OrbPlacementCommitItem(
                            missionId = item.missionId,
                            project = effProj.takeIf { it.isNotEmpty() },
                            folder = incFolder,
                            placementRevision = nextRev,
                            explicitProject = item.explicitProject || effProj.isNotEmpty()
                        )
                        committedItem = resolved
                        accepted.add(resolved)
                    }
                    PlacementState(
                        project = effProj,
                        folder = incFolder,
                        revision = nextRev,
                        pendingOpId = nextPending,
                        optimisticProject = if (verdict.clearPending) null else prev?.optimisticProject,
                        optimisticFolder = if (verdict.clearPending) null else prev?.optimisticFolder
                    )
                }
            }
            committedItem?.let { committed ->
                ancestorCache.computeIfPresent(item.missionId) { _, entry ->
                    entry.copy(row = OrbReadCache.patchRowPlacement(entry.row, committed))
                }
                if (incProj.isNotEmpty()) {
                    seenFacts.compute(item.missionId) { _, cur ->
                        (cur ?: Seen()).copy(project = incProj)
                    }
                } else if (item.explicitProject) {
                    seenFacts.compute(item.missionId) { _, cur ->
                        cur?.copy(project = null)
                    }
                }
            }
        }
        return accepted
    }

    /** Parses an incoming `mission_placement_changed` WS/SSE payload and commits authoritative revisions. */
    fun commitIncomingPlacementEvent(rawEvent: Any?): List<OrbPlacementCommitItem> {
        val root = OrbJSON.dict(rawEvent) ?: return emptyList()
        val rawMoves = OrbJSON.dictList(root["moves"]).ifEmpty { OrbJSON.dictList(root["moved"]) }
        if (rawMoves.isEmpty()) return emptyList()
        val rawOpId = maxOf(0, (root["client_op_id"] as? Number)?.toInt() ?: 0)
        val ackOpId = resolveLocalAckOpId(rawOpId, root["client_id"] as? String)
        val items = rawMoves.mapNotNull { m ->
            val mid = OrbJSON.str(m, "mission_id", "id") ?: return@mapNotNull null
            val hasProjectKey = m.containsKey("project") && (m["project"] == null || m["project"] is String)
            val proj = if (hasProjectKey) {
                (m["project"] as? String)?.trim()?.takeIf { it.isNotEmpty() }
            } else {
                OrbJSON.str(m, "project")?.takeIf { it.isNotEmpty() }
            }
            val fld = normalizeFolder(m["folder"] as? String)
            val rev = versionNumber(m["placement_revision"]) ?: 0L
            OrbPlacementCommitItem(
                missionId = mid,
                project = proj,
                folder = fld,
                placementRevision = rev,
                explicitProject = hasProjectKey
            )
        }
        if (items.isEmpty()) return emptyList()
        return commitAuthoritativePlacements(items, ackOpId = ackOpId)
    }

    /** Full moving family closure (co-located fork siblings when moving a group leader + launched descendants at any depth) for optimistic staging. */
    fun subtree(missions: List<OrbRow>, rootIds: Collection<String>): List<OrbRow> {
        if (rootIds.isEmpty()) return emptyList()
        for (m in missions) observe(m)
        val byId = LinkedHashMap<String, OrbRow>(missions.size)
        for (m in missions) byId.putIfAbsent(m.id, m)
        val buckets = LinkedHashMap<String, MutableList<OrbRow>>()
        for (m in byId.values) {
            val bucket = effectiveProject(m).ifEmpty { "default" }
            buckets.getOrPut(bucket) { mutableListOf() }.add(m)
        }
        val leadersByBucket = buckets.mapValues { (_, list) -> forkLeaders(list) }
        val childrenByParent = HashMap<String, MutableList<String>>()
        for (m in byId.values) {
            parentId(m)?.let { p -> childrenByParent.getOrPut(p) { mutableListOf() }.add(m.id) }
        }
        val visited = LinkedHashSet<String>()
        val queue = ArrayDeque<String>()
        for (rid in rootIds) {
            if (rid.isEmpty()) continue
            if (visited.add(rid)) queue.add(rid)
            val target = byId[rid] ?: continue
            val bucket = effectiveProject(target).ifEmpty { "default" }
            val leaders = leadersByBucket[bucket]
            if (leaders?.get(rid)?.id == rid) {
                for (sibling in buckets[bucket].orEmpty()) {
                    if (leaders[sibling.id]?.id == rid && visited.add(sibling.id)) {
                        queue.add(sibling.id)
                    }
                }
            }
        }
        while (queue.isNotEmpty()) {
            val cur = queue.removeFirst()
            for (kid in childrenByParent[cur].orEmpty()) {
                if (visited.add(kid)) queue.add(kid)
            }
        }
        return visited.mapNotNull { byId[it] }
    }

    /** Explicit re-parent (null detaches): the only way a remembered parent changes. */
    fun reparent(id: String, parent: String?) {
        if (parent.isNullOrEmpty()) {
            knownParents.remove(id)
        } else {
            knownParents.compute(id) { _, prior -> KnownParent(parent, (prior?.revision ?: 0L) + 1, direct = true) }
            placements.computeIfPresent(id) { _, cur ->
                cur.copy(folder = "", optimisticFolder = cur.optimisticFolder?.let { "" })
            }
        }
    }

    /** Forget every remembered link (connection switch, tests). */
    fun resetHierarchy() {
        knownParents.clear()
        knownBtw.clear()
        seenFacts.clear()
        ancestorCache.clear()
        goneIds.clear()
        placements.clear()
        stagedRows.clear()
        nextPlacementOpId.set(0)
    }

    private fun hasDirectBtwTag(mission: OrbRow): Boolean =
        OrbJSON.strList(mission.raw, "tags").any { it.startsWith("btw-parent:") || it == "btw-subagent" }

    fun isPlaceholder(mission: OrbRow): Boolean = mission.bool("orb_placeholder") == true

    fun observe(mission: OrbRow) {
        if (isPlaceholder(mission)) return
        val id = mission.str("id") ?: mission.id
        if (id.isEmpty()) return
        goneIds.remove(id)
        val isChild = parentId(mission) != null
        if (hasDirectBtwTag(mission)) knownBtw.add(id)
        val rawTitle = mission.str("title")
        val hasProjectKey = mission.raw.containsKey("project") && (mission.raw["project"] == null || mission.raw["project"] is String)
        val rawProject = if (hasProjectKey) ((mission.raw["project"] as? String)?.trim() ?: "") else null
        val hasFolderKey = mission.raw.containsKey("folder") && mission.raw["folder"] is String
        val rawFolder = if (isChild) "" else if (hasFolderKey) normalizeFolder(mission.raw["folder"] as String) else null
        val incRev = versionNumber(mission.raw["placement_revision"]) ?: 0L
        val isProjectedPreview = mission.bool("orb_projected_move") == true
        val hasPlacementPayload = !isProjectedPreview && (hasProjectKey || hasFolderKey || mission.raw.containsKey("placement_revision"))
        var resolvedProject = if (isProjectedPreview) null else rawProject?.takeIf { it.isNotEmpty() }
        var clearSeenProject = !isProjectedPreview && hasProjectKey && resolvedProject == null
        if (hasPlacementPayload) {
            placements.compute(id) { _, prev ->
                val curRev = prev?.revision ?: 0L
                val pendingOp = prev?.pendingOpId ?: 0
                val candProj = if (hasProjectKey) (rawProject ?: "") else (prev?.project ?: seenFacts[id]?.project ?: "")
                val candFolder = if (isChild) "" else (rawFolder ?: prev?.folder ?: "")
                if (prev == null) {
                    PlacementState(project = candProj, folder = candFolder, revision = incRev)
                } else {
                    val verdict = OrbKernel.placementMergeStep(
                        curRev = curRev,
                        incRev = incRev,
                        pendingOpId = pendingOp,
                        ackOpId = 0,
                        sourceKind = 0,
                        hasPlacement = true
                    )
                    if (!verdict.admitted) {
                        resolvedProject = (prev.optimisticProject ?: prev.project).takeIf { it.isNotEmpty() }
                        clearSeenProject = false
                        prev
                    } else {
                        val nextRev = maxOf(curRev, incRev, verdict.nextRev32)
                        val nextPending = if (verdict.clearPending) 0 else pendingOp
                        val nextOptProj = if (verdict.clearPending) null else prev.optimisticProject
                        val nextOptFolder = if (verdict.clearPending) null else prev.optimisticFolder
                        val effSeenProj = nextOptProj ?: candProj
                        resolvedProject = effSeenProj.takeIf { it.isNotEmpty() }
                        clearSeenProject = (nextOptProj != null && nextOptProj.isEmpty()) ||
                            (nextOptProj == null && hasProjectKey && resolvedProject == null)
                        PlacementState(
                            project = candProj,
                            folder = candFolder,
                            revision = nextRev,
                            pendingOpId = nextPending,
                            optimisticProject = nextOptProj,
                            optimisticFolder = nextOptFolder
                        )
                    }
                }
            }
        } else if (isChild) {
            placements.computeIfPresent(id) { _, cur ->
                cur.copy(folder = "", optimisticFolder = cur.optimisticFolder?.let { "" })
            }
        }
        val rawStatus = mission.str("status", "state")?.takeIf { it != "unknown" }
        val rawBackend = mission.str("backend")
        seenFacts.compute(id) { _, prev ->
            val cur = prev ?: Seen()
            Seen(
                title = rawTitle ?: cur.title,
                project = if (clearSeenProject) null else (resolvedProject ?: cur.project),
                status = rawStatus ?: cur.status,
                backend = rawBackend ?: cur.backend
            )
        }
    }

    fun seen(id: String): Seen? = seenFacts[id]

    fun cachedAncestor(id: String, nowMs: Long = System.currentTimeMillis(), allowStale: Boolean = false): OrbRow? {
        val entry = ancestorCache[id] ?: return null
        return if (allowStale || nowMs - entry.fetchedAtMs < ANCESTOR_TTL_MS) entry.row else null
    }

    fun storeAncestor(row: OrbRow, nowMs: Long = System.currentTimeMillis()) {
        if (row.id.isEmpty()) return
        observe(row)
        ancestorCache[row.id] = CachedAncestor(row, nowMs)
        goneIds.remove(row.id)
    }

    fun markGone(id: String) {
        if (id.isEmpty()) return
        ancestorCache.remove(id)
        goneIds.add(id)
    }

    fun isGone(id: String): Boolean {
        if (id.isEmpty()) return false
        if (isBtwMission(OrbRow(id, mapOf("id" to id)))) return true
        return goneIds.contains(id)
    }

    /** True for `/btw` side-question forks (`btw-parent:*`), `btw-subagent` workers, and every descendant in their subtrees. */
    fun isBtwMission(mission: OrbRow, byId: Map<String, OrbRow>? = null): Boolean {
        val id = mission.str("id") ?: mission.id
        if (hasDirectBtwTag(mission)) {
            if (id.isNotEmpty()) knownBtw.add(id)
            return true
        }
        if (id.isNotEmpty() && knownBtw.contains(id)) return true
        val seen = mutableSetOf<String>()
        if (id.isNotEmpty()) seen.add(id)
        var cursor = parentId(mission)
        while (cursor != null && seen.size < 16 && seen.add(cursor)) {
            if (knownBtw.contains(cursor)) return true
            val anc = byId?.get(cursor)
            if (anc != null && hasDirectBtwTag(anc)) {
                knownBtw.add(cursor)
                return true
            }
            cursor = if (anc != null) parentId(anc) else knownParents[cursor]?.id
        }
        return false
    }

    /** Observe hierarchy links across the batch first, then exclude `/btw` missions and their descendants. */
    fun filterMobile(missions: List<OrbRow>): List<OrbRow> {
        for (m in missions) observe(m)
        val byId = missions.associateBy { it.id }
        return missions.filterNot { isBtwMission(it, byId) }
    }

    /** The mission that launched this one. A fork is another version, never launched work. */
    fun parentId(mission: OrbRow): String? {
        val id = mission.id
        val direct = mission.str("parent_mission_id")?.takeIf { it.isNotEmpty() && it != forkSource(mission) }
        val found = direct ?: fallbackParentId(mission)
        if (id.isEmpty()) return found
        if (found == null) return knownParents[id]?.id
        val revision = (mission.raw["state_revision"] as? Number)?.toLong() ?: 0L
        return knownParents.compute(id) { _, prior ->
            if (prior != null && (prior.direct && direct == null || prior.direct == (direct != null) && prior.revision > revision)) prior
            else KnownParent(found, revision, direct != null)
        }?.id
    }

    private fun fallbackParentId(mission: OrbRow): String? {
        mission.str(
            "callback_parent_mission_id",
            "parentMissionId",
            "parent_id",
            "parentId"
        )?.let { return it }
        for (tag in OrbJSON.strList(mission.raw, "tags")) {
            val lower = tag.lowercase()
            for (prefix in listOf("parent:", "parent_mission:", "parent-mission:", "spawned_by:", "spawned-by:")) {
                if (lower.startsWith(prefix)) {
                    val value = tag.drop(prefix.length).trim()
                    if (value.isNotEmpty()) return value
                }
            }
        }
        return null
    }

    fun isLive(mission: OrbRow): Boolean {
        return MissionState.of(mission)?.live == true
    }

    fun isGoal(mission: OrbRow): Boolean {
        if (mission.bool("goal_mode") == true) return true
        val title = mission.str("title", "name", "headline", "summary") ?: ""
        if (title.trimStart().startsWith("/goal ") || title.trim() == "/goal") return true
        val tags = OrbJSON.strList(mission.raw, "tags").map { it.lowercase() }
        if (tags.contains("orb-mode:goal") || tags.contains("mode:goal") || tags.contains("goal")) return true
        val mode = (mission.str("mode", "execution_mode", "run_mode") ?: "").lowercase()
        return mode == "goal"
    }

    fun isArchived(mission: OrbRow): Boolean {
        val status = (mission.str("status", "state") ?: "").lowercase()
        if (status == "acknowledged" || status == "archived") return true
        if (mission.bool("archived") == true) return true
        return OrbJSON.strList(mission.raw, "tags").any {
            val tag = it.lowercase()
            tag == "archived" || tag == "orb-archived"
        }
    }

    fun folderPath(mission: OrbRow): String? {
        observe(mission)
        if (parentId(mission) != null) return null
        val id = mission.str("id") ?: mission.id
        placements[id]?.let { state ->
            val effective = state.optimisticFolder ?: state.folder
            return effective.takeIf { it.isNotEmpty() }
        }
        return normalizeFolder(mission.str("folder")).takeIf { it.isNotEmpty() }
    }

    private fun reaches(byId: Map<String, OrbRow>, from: OrbRow, target: String): Boolean {
        val seen = mutableSetOf<String>()
        var current: OrbRow? = from
        while (current != null && seen.add(current.id)) {
            if (current.id == target) return true
            current = parentId(current)?.let { byId[it] }
        }
        return false
    }

    /** Keep archived/completed parents as context for visible child workers without restoring all archived missions. */
    fun treeRows(missions: List<OrbRow>, visible: (OrbRow) -> Boolean): List<OrbRow> {
        val byId = LinkedHashMap<String, OrbRow>(missions.size)
        for (m in missions) byId.putIfAbsent(m.id, m)
        val retained = missions.filter(visible).mapTo(mutableSetOf()) { it.id }
        for (m in missions) {
            if (!visible(m)) continue
            val seen = mutableSetOf(m.id)
            var parent = parentId(m)
            while (parent != null && seen.add(parent)) {
                val row = byId[parent] ?: break
                retained.add(parent)
                parent = parentId(row)
            }
        }
        return missions.filter { it.id in retained }
    }

    fun isSuperseded(mission: OrbRow): Boolean {
        if (isLive(mission)) return false
        return mission.hasTypedSuperseded()
    }

    /**
     * Missions filed in `folder` or a subfolder that block deleting it. Same rule as desktop
     * `isBlockingFolderMission` and Core's virtual-folder listing: archived, superseded and
     * launched missions (children, `/btw`; `folderPath` is null for them) never block.
     */
    fun blockingFolderMissions(missions: List<OrbRow>, folder: String, project: String? = null): List<OrbRow> {
        val norm = folder.trim('/')
        if (norm.isEmpty()) return emptyList()
        return missions.filter { m ->
            if (project != null && (m.str("project") ?: "") != project) return@filter false
            if (isArchived(m) || isSuperseded(m)) return@filter false
            val f = (folderPath(m) ?: "").trim('/')
            f == norm || f.startsWith("$norm/")
        }.distinctBy { it.id }
    }

    fun hasBlockingFolderMissions(missions: List<OrbRow>, folder: String): Boolean =
        blockingFolderMissions(missions, folder).isNotEmpty()

    /** Names what still blocks a folder delete; null when nothing does. Mirrors desktop `folderWorkMessage`. */
    fun folderWorkMessage(missions: List<OrbRow>, folder: String, project: String? = null): String? {
        val blocking = blockingFolderMissions(missions, folder, project)
        if (blocking.isEmpty()) return null
        fun label(m: OrbRow) = "\"" + ((m.str("title") ?: "").trim().ifEmpty { m.id.take(8) }) + "\""
        if (blocking.size == 1) return "${label(blocking[0])} is still in this folder. Move or archive it before deleting the folder."
        val shown = blocking.take(2).map(::label)
        val more = blocking.size - shown.size
        val suffix = if (more > 0) " and $more more" else ""
        return "${blocking.size} agents are still in this folder (${shown.joinToString(", ")}$suffix). Move or archive them before deleting the folder."
    }

    /** Legacy tag-archived rows (`tags: ["archived"]`, non-acknowledged status) filed under `folder`. */
    fun legacyTagArchivedInFolder(missions: List<OrbRow>, folder: String): List<OrbRow> {
        val norm = folder.trim('/')
        if (norm.isEmpty()) return emptyList()
        return missions.filter { m ->
            if (!isArchived(m)) return@filter false
            val status = (m.str("status", "state") ?: "").lowercase()
            if (status == "acknowledged" || status == "archived") return@filter false
            val f = (folderPath(m) ?: "").trim('/')
            f == norm || f.startsWith("$norm/")
        }
    }

    /** True when a mission or any of its ancestors is superseded and this mission is not actively running. */
    fun isSupersededInTree(mission: OrbRow, byId: Map<String, OrbRow>): Boolean {
        if (isLive(mission)) return false
        if (isSuperseded(mission)) return true
        val seen = mutableSetOf(mission.id)
        var parent = parentId(mission)
        while (parent != null && seen.add(parent)) {
            val row = byId[parent] ?: break
            if (isSuperseded(row)) return true
            parent = parentId(row)
        }
        return false
    }

    /** Open missions older than the history page (`sidebar-hierarchy.md` M2):
     * live ones always; stopped ones within 7 days; children only when live or their parent is listed. */
    fun openBeyondPage(history: List<OrbRow>, extra: List<OrbRow>, nowMs: Long = System.currentTimeMillis()): List<OrbRow> {
        return projectPageRows(history, extra, nowMs).second
    }

    internal fun projectPageRows(history: List<OrbRow>, live: List<OrbRow>, nowMs: Long = System.currentTimeMillis()): Pair<List<OrbRow>, List<OrbRow>> {
        val byId = checkNotNull(snapshotIndex(live, history)) { SNAPSHOT_ERROR }
        for (row in byId.values) observe(row)
        val listed = history.mapTo(mutableSetOf()) { it.id }
        val wanted = byId.values.filter { m ->
            if (m.id in listed || isBtwMission(m, byId)) return@filter false
            val status = (m.str("status", "state") ?: "").lowercase()
            if (status in LIVE_OPEN_STATES) return@filter true
            if (status in RECENT_OPEN_STATES) {
                val ts = activityMs(m)
                return@filter ts > 0L && nowMs - ts <= RECENT_OPEN_MS
            }
            false
        }
        val ids = HashSet<String>(listed.size + wanted.size).apply {
            addAll(listed)
            for (m in wanted) add(m.id)
        }
        return listed.map { byId.getValue(it) } to wanted.filter { m ->
            val p = parentId(m) ?: return@filter true
            val status = (m.str("status", "state") ?: "").lowercase()
            status in LIVE_OPEN_STATES || p in ids
        }
    }

    /** Parents referenced by loaded rows that the rows do not contain. */
    fun missingParentIds(rows: List<OrbRow>): List<String> {
        val ids = rows.mapTo(mutableSetOf()) { it.id }
        val missing = LinkedHashSet<String>()
        for (row in rows) {
            val p = parentId(row)
            if (p != null && p !in ids) missing.add(p)
        }
        return missing.toList()
    }

    /** Fetch missing ancestors up to [maxDepth] and place each fetched ancestor right before its first descendant. */
    suspend fun withAncestors(
        rows: List<OrbRow>,
        maxDepth: Int = 8,
        fetchById: suspend (String) -> OrbRow?
    ): List<OrbRow> {
        val known = LinkedHashMap<String, OrbRow>(rows.size)
        for (row in rows) {
            observe(row)
            known.putIfAbsent(row.id, row)
        }
        val fetched = LinkedHashMap<String, OrbRow>()
        val tried = mutableSetOf<String>()
        for (depth in 0 until maxDepth) {
            val wanted = missingParentIds(known.values.toList()).filter { it !in tried }
            if (wanted.isEmpty()) break
            tried.addAll(wanted)
            val results = coroutineScope {
                wanted.map { id ->
                    async {
                        try {
                            fetchById(id)
                        } catch (e: CancellationException) {
                            throw e
                        } catch (_: Throwable) {
                            null
                        }
                    }
                }.awaitAll()
            }
            for (row in results) {
                if (row != null) {
                    observe(row)
                    if (!known.containsKey(row.id)) {
                        known[row.id] = row
                        fetched[row.id] = row
                    }
                }
            }
        }
        if (fetched.isEmpty()) return rows
        val out = ArrayList<OrbRow>(rows.size + fetched.size)
        val placed = mutableSetOf<String>()
        fun place(row: OrbRow, seen: MutableSet<String>) {
            val parent = parentId(row)
            val anc = if (parent != null) fetched[parent] else null
            if (parent != null && anc != null && parent !in placed && seen.add(parent)) {
                place(anc, seen)
            }
            if (placed.add(row.id)) {
                out.add(row)
            }
        }
        for (row in rows) {
            place(row, mutableSetOf(row.id))
        }
        return out
    }

    /** Stand-in row for a parent that is not in the loaded rows (cross-project, or transient fetch error).
     * Returns null only when Core confirmed the parent is gone (404) or in a `/btw` subtree. */
    fun placeholderParent(projectSlug: String): (String, OrbRow) -> OrbRow? = { parentId, child ->
        if (isGone(parentId)) {
            null
        } else {
            val known = seen(parentId)
            val knownPlacement = placementOf(parentId)
            val resolvedProject = if (knownPlacement != null) {
                (knownPlacement.optimisticProject ?: knownPlacement.project).ifEmpty { projectSlug }
            } else {
                known?.project ?: projectSlug
            }
            val resolvedFolder = knownPlacement?.let { it.optimisticFolder ?: it.folder } ?: ""
            val dict = LinkedHashMap<String, Any?>().apply {
                put("id", parentId)
                put("title", known?.title)
                put("status", known?.status ?: "unknown")
                put("project", resolvedProject)
                put("folder", resolvedFolder)
                put("placement_revision", knownPlacement?.revision ?: 0L)
                put("tags", emptyList<String>())
                put("history", emptyList<OrbDict>())
                put("created_at", child.str("created_at"))
                put("updated_at", activity(child))
                put("orb_placeholder", true)
                if (!known?.backend.isNullOrEmpty()) {
                    put("backend", known?.backend)
                }
            }
            OrbRow(parentId, dict)
        }
    }

    const val SNAPSHOT_ERROR = "Orb's native kernel is unavailable. Update Orb to resolve overlapping mission versions."

    private fun observation(previous: Long?, incoming: Long?): Int = when {
        previous == null || incoming == null || previous == incoming -> 0
        incoming < previous -> 1
        else -> 2
    }

    // Only repeated IDs need the kernel. A missing library or an older JNI
    // surface invalidates the entire lookup, never just the second row.
    internal class SnapshotAdmission(
        private val loaded: () -> Boolean = { OrbKernel.nativeLoaded },
        private val decide: (Int, Int, Int) -> Long = { generation, revision, updated ->
            OrbKernel.orbSnapshotAdmitted(generation, revision, updated)
        }
    ) {
        fun admitted(prev: OrbRow, next: OrbRow): Boolean? {
            if (!loaded()) return null
            val previousTime = prev.str("updated_at")
            val incomingTime = next.str("updated_at")
            return try {
                decide(
                    observation(versionNumber(prev.raw["run_generation"]), versionNumber(next.raw["run_generation"])),
                    observation(versionNumber(prev.raw["state_revision"]), versionNumber(next.raw["state_revision"])),
                    if (previousTime == incomingTime || previousTime == null || incomingTime == null) 0
                    else observation(OrbJSON.dateEpochMs(previousTime), OrbJSON.dateEpochMs(incomingTime))
                ) == 1L
            } catch (_: UnsatisfiedLinkError) {
                null
            }
        }
    }

    private val nativeAdmission = SnapshotAdmission()

    /** Equal versions prefer the first snapshot. Reuse the JNI ordering
     * in both directions because missing observations cannot break ties. */
    internal fun newestMission(snapshot: OrbRow?, candidate: OrbRow?): OrbRow? {
        if (snapshot == null) return candidate
        if (candidate == null || candidate.id != snapshot.id || candidate === snapshot) return snapshot
        return if (nativeAdmission.admitted(snapshot, candidate) == true &&
            nativeAdmission.admitted(candidate, snapshot) == false) candidate else snapshot
    }

    internal fun statusUpdate(current: OrbRow, event: OrbDict): OrbRow? {
        val status = OrbJSON.str(event, "status")?.takeIf { it.isNotBlank() } ?: return null
        if (OrbJSON.str(event, "mission_id")?.let { it != current.id } == true) return null
        val patch = mutableMapOf<String, Any?>("status" to status)
        for (field in listOf("run_generation", "state_revision")) {
            if (event.containsKey(field)) patch[field] = versionNumber(event[field]) ?: return null
        }
        OrbJSON.str(event, "at", "updated_at")?.takeIf { OrbJSON.dateEpochMs(it) != null }?.let { patch["updated_at"] = it }
        // Match desktop statusAdmission. A fresh delivery time cannot revive
        // a duplicate or compensate for a missing server revision.
        if (nativeAdmission.admitted(current, OrbRow(current.id, patch)) != true) return null
        val advancedRun = observation(versionNumber(current.raw["run_generation"]), versionNumber(patch["run_generation"])) == 2
        val revision = versionNumber(current.raw["state_revision"])
        if (!advancedRun && revision != null && observation(revision, versionNumber(patch["state_revision"])) != 2) return null
        if ("reason" in event || "terminal_reason" in event || current.str("status") != status) {
            patch["terminal_reason"] = OrbJSON.str(event, "reason", "terminal_reason")
        }
        return OrbRow(current.id, current.raw + patch)
    }

    internal fun snapshotIndex(
        rows: List<OrbRow>, known: List<OrbRow> = rows, admission: SnapshotAdmission = nativeAdmission
    ): Map<String, OrbRow>? {
        val byId = LinkedHashMap<String, OrbRow>()
        fun add(page: List<OrbRow>): Boolean {
            for (m in page) {
                val prev = byId[m.id]
                if (prev === m) continue
                if (prev == null || (admission.admitted(prev, m) ?: return false)) byId[m.id] = m
            }
            return true
        }
        if (known !== rows && !add(known)) return null
        return if (add(rows)) byId else null
    }

    // Resolve duplicates before projecting lineage. Re-indexing projected
    // duplicates could compare partial snapshots twice with different winners.
    internal fun linkedSnapshotIndex(
        rows: List<OrbRow>, admission: SnapshotAdmission = nativeAdmission
    ): Map<String, OrbRow>? {
        val byId = snapshotIndex(rows, admission = admission) ?: return null
        val admitted = if (byId.size == rows.size) rows else byId.values.toList()
        val linked = linkRows(admitted, byId)
        return if (linked === admitted) byId else linked.associateBy { it.id }
    }

    internal fun projectSnapshotIndex(rows: List<OrbRow>, projectSlug: String): Map<String, OrbRow>? {
        val admitted = snapshotIndex(rows) ?: return null
        val scoped = filterToProjectScope(admitted.values.toList(), projectSlug, admitted.keys)
        return linkedSnapshotIndex(scoped)
    }

    /**
     * F3 (`orb/docs/specs/sidebar-hierarchy.md`, desktop `linkSupersedeChains`): a harness transfer
     * stores its destination X as a child of the source P and sets `P.superseded_by_mission_id = X`.
     * The chain is one conversation: a successor without its `fork-of:` tag gets it back, and work
     * launched by a stopped, superseded version is shown under the chain's newest version. Only a
     * successor that is a version of P (its child or `fork-of:P`) forms a chain.
     */
    fun linkSupersedeChains(rows: List<OrbRow>, known: List<OrbRow> = rows): List<OrbRow> {
        val byId = snapshotIndex(rows, known) ?: return rows
        return linkRows(rows, byId)
    }

    private fun linkRows(rows: List<OrbRow>, byId: Map<String, OrbRow>): List<OrbRow> {
        fun versionSuccessor(p: OrbRow): String? {
            val next = p.supersededSuccessorId() ?: return null
            val x = byId[next] ?: return null
            return if (x.str("parent_mission_id")?.trim() == p.id || forkSource(x) == p.id) next else null
        }
        if (byId.values.none { it.supersededSuccessorId() != null }) return rows
        val heads = mutableMapOf<String, String>()
        fun newest(id: String): String = heads.getOrPut(id) { latestVersionId(id) { byId[it] } }
        return rows.map { m ->
            val parent = m.str("parent_mission_id")?.trim()?.takeIf { it.isNotEmpty() } ?: return@map m
            val p = byId[parent] ?: return@map m
            if (versionSuccessor(p) == m.id && newest(parent) != parent) {
                if (forkSource(m) != null) m
                else OrbRow(m.id, m.raw + ("tags" to OrbJSON.strList(m.raw, "tags") + "fork-of:$parent"))
            } else if (forkSource(m) == parent) {
                m
            } else {
                val head = newest(parent)
                if (head == parent || head == m.id) m else OrbRow(m.id, m.raw + ("parent_mission_id" to head))
            }
        }
    }

    /** Core resolves the complete chain in one authorized snapshot. Validate
     * only the projection against the local cache, never invent a partial head. */
    fun latestVersionId(id: String, lookup: (String) -> OrbRow?): String {
        val source = lookup(id) ?: return id
        if (!source.raw.containsKey("lineage")) return legacyVersion(id, lookup)
        return projectedVersion(source, id, lookup, mutableSetOf(id))
    }

    private fun projectedVersion(source: OrbRow, id: String, lookup: (String) -> OrbRow?, seen: MutableSet<String>): String {
        val decision = source.dict("lineage") ?: return id
        val path = decision["path"] as? List<*> ?: return id
        val version = versionNumber(decision["revision"]) ?: return id
        if (source.id != id || !source.transferArchived() || decision["kind"] != "current" ||
            version != versionNumber(source.raw["state_revision"]) || path.isEmpty() || seen.size + path.size > 16) return id
        var head = id
        for ((index, raw) in path.withIndex()) {
            val hop = OrbJSON.dict(raw) ?: return id
            val key = hop["id"] as? String ?: return id
            val revision = versionNumber(hop["revision"]) ?: return id
            val generation = versionNumber(hop["generation"]) ?: return id
            if (key.isBlank() || !seen.add(key) || (index == 0 && key != source.supersededSuccessorId())) return id
            val row = lookup(key)
            if (row != null) {
                if (row.raw.containsKey("lineage")) {
                    val nested = row.dict("lineage") ?: return id
                    if (nested["kind"] != "current" || versionNumber(nested["revision"]) != revision) return id
                    val suffix = if ("path" in nested) nested["path"] as? List<*> ?: return id else emptyList<Any>()
                    if (suffix.size != path.size - index - 1) return id
                    for ((offset, entry) in suffix.withIndex()) {
                        val cached = OrbJSON.dict(entry) ?: return id
                        val expected = OrbJSON.dict(path[index + 1 + offset]) ?: return id
                        if (cached["id"] != expected["id"] ||
                            versionNumber(cached["revision"]) != versionNumber(expected["revision"]) ||
                            versionNumber(cached["generation"]) != versionNumber(expected["generation"])) return id
                    }
                }
                val next = OrbJSON.dict(path.getOrNull(index + 1))?.get("id")
                if (row.id != key || versionNumber(row.raw["state_revision"]) != revision ||
                    versionNumber(row.raw["run_generation"]) != generation ||
                    (next != null && !row.transferArchived()) ||
                    row.supersededSuccessorId() != next) return id
            }
            head = key
        }
        return head
    }

    private fun OrbRow.transferArchived() = str("status") == "acknowledged" || str("status") == "archived"

    internal fun versionNumber(value: Any?): Long? = when (value) {
        is Int -> value.toLong()
        is Long -> value
        is Double -> value.takeIf { it.isFinite() && it % 1.0 == 0.0 }?.toLong()
        else -> null
    }?.takeIf { it in 0L..9_007_199_254_740_991L } // exact JSON integers on both clients

    // Compatibility for unprojected older servers. Never stop at an intermediate ID.
    private fun legacyVersion(id: String, lookup: (String) -> OrbRow?): String {
        val seen = mutableSetOf(id)
        var current = id
        repeat(16) {
            val row = lookup(current) ?: return id
            val next = row.supersededSuccessorId()
            if (row.raw.containsKey("lineage")) {
                if (next == null) {
                    val d = row.dict("lineage") ?: return id
                    val revision = versionNumber(d["revision"]) ?: return id
                    return if (d["kind"] == "current" && revision == versionNumber(row.raw["state_revision"]) &&
                        (!d.containsKey("path") || (d["path"] as? List<*>)?.isEmpty() == true)) current else id
                }
                val head = projectedVersion(row, current, lookup, seen)
                return if (head == current) id else head
            }
            if (next == null) return current
            if (isLive(row) || !seen.add(next)) return id
            val successor = lookup(next) ?: return id
            if (successor.str("parent_mission_id")?.trim() != current && forkSource(successor) != current) return id
            current = next
        }
        return id
    }

    /** Resolve [mission] to the newest version row in [missions] (for Inbox, deep links, and notifications). */
    fun latestVersion(mission: OrbRow, missions: List<OrbRow>): OrbRow {
        if (mission.id.isBlank() || missions.isEmpty()) return mission
        return latestFromIndex(mission, linkedSnapshotIndex(missions))
    }

    internal fun latestFromIndex(mission: OrbRow, byId: Map<String, OrbRow>?): OrbRow {
        if (byId == null) return mission
        return byId[latestVersionId(mission.id) { byId[it] }] ?: mission
    }

    /** Prefer the confirmed head even when the source sorts before it. Short
     * links are usable only when their prefix names one distinct mission. */
    internal fun focusId(target: String, visible: Collection<String>, byId: Map<String, OrbRow>?): String? {
        if (target.isBlank()) return null
        val known = byId?.keys ?: visible
        val source = known.firstOrNull { it.equals(target, ignoreCase = true) }
            ?: known.filter { it.startsWith(target, ignoreCase = true) }.distinct().singleOrNull()
            ?: return null
        val latest = latestVersionId(source) { byId?.get(it) }
        return visible.firstOrNull { it == latest } ?: visible.firstOrNull { it == source }
    }

    fun nest(
        listed: List<OrbRow>,
        placeholder: ((String, OrbRow) -> OrbRow?)? = null,
        known: List<OrbRow> = emptyList()
    ): List<OrbNestedMission> {
        val linkedKnown = if (known.isEmpty()) known else linkSupersedeChains(known, known + listed)
        val deduped = OrbContinuation.collapse(linkSupersedeChains(listed, linkedKnown + listed))
        val byId = deduped.associateBy { it.id }
        val childrenByParent = mutableMapOf<String, MutableList<OrbRow>>()
        val placeholders = mutableMapOf<String, OrbRow>()
        val roots = mutableListOf<OrbRow>()
        val groups = forkGroups(deduped, linkedKnown)
        val leaders = groups.leaders
        val versionsByLeader = mutableMapOf<String, MutableList<OrbRow>>()

        for (mission in deduped) {
            val leader = leaders[mission.id]
            if (leader != null && leader.id != mission.id) {
                versionsByLeader.getOrPut(leader.id) { mutableListOf() }.add(mission)
                continue
            }
            // The current version takes the place of the conversation it continues: where its first
            // version sits, even when that version is archived and not listed (F3).
            val place = if (forkSource(mission) != null) groups.rootOf(mission.id) ?: mission else mission
            val parent = parentId(place)
            val parentRow = if (parent != null) byId[parent] else null
            if (parent != null && parentRow != null && parent != mission.id && !reaches(byId, parentRow, mission.id)) {
                childrenByParent.getOrPut(parent) { mutableListOf() }.add(mission)
            } else if (parent != null && parent != mission.id && parentRow == null && placeholder != null) {
                val existing = placeholders[parent]
                if (existing != null) {
                    childrenByParent.getOrPut(existing.id) { mutableListOf() }.add(mission)
                } else {
                    val standIn = placeholder(parent, place)
                    if (standIn != null) {
                        placeholders[parent] = standIn
                        roots.add(standIn)
                        childrenByParent.getOrPut(standIn.id) { mutableListOf() }.add(mission)
                    } else {
                        roots.add(mission)
                    }
                }
            } else {
                roots.add(mission)
            }
        }

        fun build(row: OrbRow, depth: Int, visited: Set<String>): OrbNestedMission {
            if (visited.contains(row.id)) return OrbNestedMission(row, emptyList(), depth)
            val nextVisited = visited + row.id
            val kids = (childrenByParent[row.id] ?: emptyList())
                .filterNot { it.id in nextVisited }
                .map { build(it, depth + 1, nextVisited) }
            val versions = (versionsByLeader[row.id] ?: emptyList())
                .sortedByDescending { activity(it) }
                .map { build(it, depth + 1, nextVisited).copy(version = true) }
            return OrbNestedMission(row, kids + versions, depth)
        }

        return roots.map { build(it, 0, emptySet()) }
    }

    private const val FORK_SETTLE_MS = 15_000L

    private fun activity(mission: OrbRow): String = mission.str("updated_at", "created_at") ?: ""
    private fun activityMs(mission: OrbRow): Long = OrbJSON.dateEpochMs(mission.str("updated_at", "created_at")) ?: 0L
    private fun createdAtMs(mission: OrbRow): Long = OrbJSON.dateEpochMs(mission.str("created_at")) ?: 0L

    private fun isRetiredVersion(mission: OrbRow): Boolean = isArchived(mission) || mission.hasTypedSuperseded()

    /** Maps each listed fork to its conversation's leader using the normative
     * `(unretired, live, effectiveActivity, forkDepth)` rank (`docs/specs/sidebar-hierarchy.md` F1). */
    fun forkLeaders(missions: List<OrbRow>, known: List<OrbRow> = emptyList()): Map<String, OrbRow> =
        forkGroups(missions, known).leaders

    class ForkGroups(val leaders: Map<String, OrbRow>, val rootOf: (String) -> OrbRow?)

    /** Lineage resolves through `known` rows too (archived or superseded versions hidden from the
     * tree), so the listed versions of one conversation form one group (F3). */
    fun forkGroups(missions: List<OrbRow>, known: List<OrbRow>): ForkGroups {
        val byId = LinkedHashMap<String, OrbRow>(known.size + missions.size)
        for (mission in known) byId[mission.id] = mission
        for (mission in missions) byId[mission.id] = mission
        data class Lineage(val rootId: String, val depth: Int, val ancestors: List<String>)
        fun lineage(mission: OrbRow): Lineage {
            var current = mission
            val seen = mutableSetOf<String>()
            val ancestors = mutableListOf<String>()
            while (true) {
                val source = forkSource(current) ?: break
                val next = byId[source] ?: break
                if (seen.contains(source) || !seen.add(current.id)) break
                current = next
                ancestors.add(current.id)
            }
            return Lineage(current.id, ancestors.size, ancestors)
        }
        val info = missions.associate { it.id to lineage(it) }
        val rootOf: (String) -> OrbRow? = { id -> byId[id]?.let { row -> byId[(info[id] ?: lineage(row)).rootId] } }
        val leaders = mutableMapOf<String, OrbRow>()
        for (group in missions.groupBy { info.getValue(it.id).rootId }.values) {
            if (group.size < 2) continue
            val effective = HashMap<String, Long>(group.size)
            for (m in group) effective[m.id] = activityMs(m)
            for (m in group) {
                val created = createdAtMs(m)
                if (created <= 0L) continue
                for (ancId in info.getValue(m.id).ancestors) {
                    val ancAct = effective[ancId]
                    if (ancAct != null && ancAct <= created + FORK_SETTLE_MS) {
                        effective[ancId] = minOf(ancAct, created)
                    }
                }
            }
            fun beats(a: OrbRow, b: OrbRow): Boolean {
                val ua = if (isRetiredVersion(a)) 0 else 1
                val ub = if (isRetiredVersion(b)) 0 else 1
                if (ua != ub) return ua > ub
                val la = if (isLive(a)) 1 else 0
                val lb = if (isLive(b)) 1 else 0
                if (la != lb) return la > lb
                val ea = effective[a.id] ?: 0L
                val eb = effective[b.id] ?: 0L
                if (ea != eb) return ea > eb
                return info.getValue(a.id).depth > info.getValue(b.id).depth
            }
            var leader = group.first()
            for (m in group.drop(1)) {
                if (beats(m, leader)) leader = m
            }
            for (mission in group) leaders[mission.id] = leader
        }
        return ForkGroups(leaders, rootOf)
    }

    fun flatten(nodes: List<OrbNestedMission>, expandedIds: Set<String>): List<OrbNestedMission> {
        val out = mutableListOf<OrbNestedMission>()
        fun visit(node: OrbNestedMission) {
            out.add(node)
            if (expandedIds.contains(node.id)) {
                node.children.forEach { visit(it) }
            }
        }
        nodes.forEach { visit(it) }
        return out
    }
}

object OrbContinuation {
    fun parentSessionId(row: OrbRow): String? =
        row.str("parent_session_id", "parentSessionId", "continued_from_session_id", "continuedFromSessionId")

    fun chainIds(forId: String, rows: List<OrbRow>): List<String> {
        if (rows.isEmpty()) return listOf(forId)
        val parentById = mutableMapOf<String, String>()
        val childrenByParent = mutableMapOf<String, MutableList<String>>()
        for (row in rows) {
            val parent = parentSessionId(row)
            if (!parent.isNullOrEmpty() && parent != row.id) {
                parentById[row.id] = parent
                childrenByParent.getOrPut(parent) { mutableListOf() }.add(row.id)
            }
        }
        var root = forId
        var seen = setOf(root)
        while (true) {
            val next = parentById[root] ?: break
            if (seen.contains(next)) break
            seen = seen + next
            root = next
        }
        val ordered = mutableListOf<String>()
        var visited = emptySet<String>()
        fun walk(id: String) {
            if (visited.contains(id)) return
            visited = visited + id
            ordered.add(id)
            for (child in childrenByParent[id] ?: emptyList()) {
                walk(child)
            }
        }
        walk(root)
        return if (ordered.contains(forId)) ordered else listOf(forId)
    }

    fun collapse(rows: List<OrbRow>): List<OrbRow> {
        val byId = rows.associateBy { it.id }
        val superseded = mutableSetOf<String>()
        val rootStartedAt = mutableMapOf<String, String>()

        for (row in rows) {
            val parent = parentSessionId(row)
            if (!parent.isNullOrEmpty() && parent != row.id && byId.containsKey(parent)) {
                superseded.add(parent)
            }
        }

        for (row in rows) {
            val chain = chainIds(row.id, rows)
            val firstId = chain.firstOrNull()
            val firstRow = firstId?.let { byId[it] }
            val start = firstRow?.str("started_at", "created_at")
            if (start != null) {
                rootStartedAt[row.id] = start
            }
        }

        return rows.mapNotNull { row ->
            if (superseded.contains(row.id)) return@mapNotNull null
            val chain = chainIds(row.id, rows)
            if (chain.size <= 1) return@mapNotNull row
            val raw = row.raw.toMutableMap()
            raw["_continuation_chain_ids"] = chain
            raw["_continuation_count"] = chain.size
            rootStartedAt[row.id]?.let { raw.putIfAbsent("root_started_at", it) }
            OrbRow(row.id, raw)
        }
    }
}

object OrbDisk {
    private var appContext: Context? = null
    private var accountScope: String = "anonymous"

    fun init(context: Context) {
        appContext = context.applicationContext
    }

    @Synchronized
    fun setAccountScope(baseURL: String, token: String?) {
        val trimmedBase = baseURL.trim().lowercase()
        val trimmedToken = (token ?: "").trim()
        if (trimmedBase.isEmpty() && trimmedToken.isEmpty()) {
            accountScope = "anonymous"
            return
        }
        // A renewed orb-jwt-v2 token for the same user keeps the same cache scope.
        val identity = OrbAccessToken.parse(trimmedToken)?.let { "orb-jwt-v2:${it.userId}" } ?: trimmedToken
        val material = "$trimmedBase|$identity"
        val digest = MessageDigest.getInstance("SHA-256").digest(material.toByteArray())
        accountScope = digest.take(10).joinToString("") { "%02x".format(it) }
    }

    @Synchronized
    internal fun currentScope(): String = accountScope

    private fun rootDir(): File {
        val ctx = appContext
        val dir = if (ctx != null) File(ctx.filesDir, "Orb") else File(System.getProperty("java.io.tmpdir"), "Orb")
        if (!dir.exists()) dir.mkdirs()
        return dir
    }

    private fun file(key: String, scope: String = currentScope()): File {
        val safe = "${scope}_$key".replace(Regex("[^a-zA-Z0-9._-]"), "_")
        return File(rootDir(), "$safe.json")
    }

    /** A cold checkpoint may replace an absent file or an empty row array only. */
    internal fun emptyRowFile(key: String, account: String): Boolean = runCatching {
        val target = file(key, account)
        !target.exists() || (target.length() == 2L && target.readText() == "[]")
    }.getOrDefault(false)

    fun read(key: String): Any? {
        if (OrbDemoMode.isActive) return null
        return try {
            val f = file(key)
            if (!f.exists()) return null
            OrbJSON.parse(f.readBytes())
        } catch (t: Throwable) {
            OrbLog.w(OrbLog.Category.Cache, "disk read $key failed", t)
            null
        }
    }

    private val writesSincePrune = java.util.concurrent.atomic.AtomicInteger(0)

    /** Only per-entity read-cache records rebuildable from Core are eligible for
     * bounded disk eviction; user-owned state (`draft_*`, `pending_*`, `document_*`)
     * and account bootstrap singletons (`missions`, `projects`, `workspaces`, etc.) are never evicted. */
    internal fun isPrunableReadCacheKey(key: String): Boolean =
        key.startsWith("mission_events_") ||
        key.startsWith("mission_msgs_") ||
        key.startsWith("mission_") ||
        key.startsWith("cloud_") ||
        key.startsWith("project_missions_") ||
        key.startsWith("presentation_") ||
        key.startsWith("btw_turns_")

    internal fun isPrunableReadCacheFileName(name: String): Boolean {
        if (!name.endsWith(".json")) return false
        val keyPart = name.removeSuffix(".json").substringAfter('_', "")
        return isPrunableReadCacheKey(keyPart)
    }

    /** Every disk write goes through `OrbPersistable.persistablePayload` (docs/specs/client-persistence.md). */
    fun write(key: String, value: Any?) {
        if (OrbDemoMode.isActive) return
        writeScoped(key, value, currentScope()) { rename -> rename() }
    }

    // Prepare bytes off-lock. The owner fences and installs under its own
    // lock. Never copy over a good file if atomic replacement is unavailable.
    internal fun writeScoped(
        key: String, value: Any?, account: String, install: (() -> Boolean) -> Boolean
    ): Boolean {
        if (OrbDemoMode.isActive) return false
        return try {
            val f = file(key, account)
            val tmp = File(f.parentFile, "${f.name}.tmp.${System.nanoTime()}")
            try {
                val encoded = OrbJSON.stringify(OrbPersistable.persistablePayload(value))
                if (encoded == "{}" && value is List<*>) throw java.io.IOException("cache serialization failed")
                tmp.writeText(encoded)
                val installed = install {
                    synchronized(this) {
                        if (account != accountScope) return@synchronized false
                        if (!tmp.renameTo(f)) throw java.io.IOException("atomic rename failed")
                        true
                    }
                }
                if (!installed) return false
            } finally {
                tmp.delete()
            }
            if (isPrunableReadCacheKey(key) && (writesSincePrune.incrementAndGet() and 63) == 0) {
                pruneReadCacheFiles(maxFiles = 550)
            }
            true
        } catch (t: Throwable) {
            OrbLog.w(OrbLog.Category.Cache, "disk write $key failed", t)
            false
        }
    }

    internal fun pruneReadCacheFiles(maxFiles: Int, scopeFilter: String? = null) {
        try {
            val scopePrefix = scopeFilter?.let { "${it}_" }
            val cacheFiles = rootDir().listFiles { f ->
                f.isFile &&
                    isPrunableReadCacheFileName(f.name) &&
                    (scopePrefix == null || f.name.startsWith(scopePrefix))
            } ?: return
            if (cacheFiles.size <= maxFiles) return
            val sorted = cacheFiles.sortedBy { it.lastModified() }
            val excess = sorted.size - maxFiles
            for (i in 0 until excess) {
                sorted[i].delete()
            }
        } catch (t: Throwable) {
            OrbLog.w(OrbLog.Category.Cache, "pruning disk cache failed", t)
        }
    }

    fun clearCurrentScope() {
        try {
            val prefix = "${currentScope()}_"
            rootDir().listFiles()?.forEach { f ->
                if (f.name.startsWith(prefix)) f.delete()
            }
        } catch (t: Throwable) {
            OrbLog.w(OrbLog.Category.Cache, "clearing disk cache failed", t)
        }
    }
}

object OrbReadCache {
    /** Missions' rows kept in memory, least recently used dropped first (disk keeps them). */
    const val MAX_ROW_KEYS = 64
    /** Tool output kept per event, as on iOS (`StoredEvent.resultKeepUTF8`); the timeline never shows it. */
    const val RESULT_KEEP_CHARS = 4096

    private val rowsByKey = object : LinkedHashMap<String, List<OrbRow>>(16, 0.75f, true) {
        override fun removeEldestEntry(eldest: MutableMap.MutableEntry<String, List<OrbRow>>?) = size > MAX_ROW_KEYS
    }
    private val dictByKey = ConcurrentHashMap<String, OrbDict>()
    private val cachedProjectSlugs = ConcurrentHashMap.newKeySet<String>()
    private val clearEpochCounter = java.util.concurrent.atomic.AtomicLong(0L)
    private val missionMutationGens = ConcurrentHashMap<String, java.util.concurrent.atomic.AtomicLong>()
    private val ioScope = CoroutineScope(SupervisorJob() + Dispatchers.IO)
    private val writeJobs = ConcurrentHashMap<String, Job>()
    // Guarded by rowsByKey. A write owns its slot until superseded or settled,
    // even if its memory entry is evicted. A flush wakes that same writer.
    private class RowWrite(val account: String, val rows: List<OrbRow>, val flush: CompletableDeferred<Unit>?)
    private val rowWrites = mutableMapOf<String, RowWrite>()
    private val writeLocks = ConcurrentHashMap<String, Any>()

    fun clearEpoch(): Long = clearEpochCounter.get()

    fun noteMissionMutation(missionId: String) {
        if (missionId.isEmpty()) return
        missionMutationGens.computeIfAbsent(missionId) { java.util.concurrent.atomic.AtomicLong(0L) }.incrementAndGet()
    }

    fun missionMutationGeneration(missionId: String): Long = missionMutationGens[missionId]?.get() ?: 0L

    private fun trackProjectKey(key: String) {
        if (key.startsWith("project_missions_")) {
            val slug = key.removePrefix("project_missions_")
            if (slug.isNotEmpty()) cachedProjectSlugs.add(slug)
        }
    }

    fun clearMemory() {
        synchronized(rowsByKey) {
            clearEpochCounter.incrementAndGet()
            rowsByKey.clear()
            rowWrites.clear()
            writeJobs.values.forEach { it.cancel() }
            writeJobs.clear()
        }
        missionMutationGens.clear()
        OrbWarmSyncCoordinator.resetCaches()
        dictByKey.clear()
        cachedProjectSlugs.clear()
    }

    fun flushPendingWrites() {
        val signals = synchronized(rowsByKey) { rowWrites.values.mapNotNull { it.flush } }
        signals.forEach { it.complete(Unit) }
    }

    /** Event rows as the client keeps them: long tool results cut to their head. */
    fun compactEvents(rows: List<OrbRow>): List<OrbRow> = rows.map { row ->
        val content = row.raw["content"] as? String
        if (row.raw["event_type"] != "tool_result" || content == null || content.length <= RESULT_KEEP_CHARS) row
        else row.copy(raw = row.raw + ("content" to content.take(RESULT_KEEP_CHARS)))
    }

    private fun bounded(key: String, rows: List<OrbRow>) = if (key.startsWith("mission_events_")) compactEvents(rows) else rows

    fun loadRows(key: String): List<OrbRow> {
        trackProjectKey(key)
        val account = OrbDisk.currentScope()
        val epoch = clearEpoch()
        // An evicted snapshot may still be newer than the file on disk.
        fun resident() = rowsByKey[key] ?: rowWrites[key]?.takeIf { it.account == account }?.rows?.also {
            rowsByKey[key] = it
        }
        synchronized(rowsByKey) { resident() }?.let { return it }
        // Keep the key lock through admission. Otherwise a newer file could
        // replace this snapshot and leave the LRU before we publish it.
        synchronized(writeLocks.getOrPut(key) { Any() }) {
            synchronized(rowsByKey) {
                if (epoch != clearEpoch() || account != OrbDisk.currentScope()) return emptyList()
                resident()?.let { return it }
            }
            val raw = OrbDisk.read(key)
            val rows = bounded(key, OrbJSON.dictList(raw).map { OrbRow(it) })
            synchronized(rowsByKey) {
                if (epoch != clearEpoch() || account != OrbDisk.currentScope()) return emptyList()
                resident()?.let { return it }
                if (rows.isNotEmpty()) rowsByKey[key] = rows
                return rows
            }
        }
    }

    /** Safe for composition: never performs disk I/O or JSON decoding. */
    fun readMemoryRows(key: String): List<OrbRow> {
        trackProjectKey(key)
        return synchronized(rowsByKey) { rowsByKey[key] } ?: emptyList()
    }

    suspend fun loadRowsAsync(key: String): List<OrbRow> {
        val account = OrbDisk.currentScope()
        val rows = withContext(Dispatchers.IO) { loadRows(key) }
        if (account != OrbDisk.currentScope()) throw CancellationException("Cache account changed")
        return rows
    }

    /** A bounded global roster cannot replace a project's more complete cached list. */
    fun seedProjectRows(project: String, rows: List<OrbRow>, fresh: Boolean = false) {
        val key = "project_missions_$project"
        val cached = loadRows(key)
        if (cached.isEmpty()) saveRowsMemoryOnly(key, rows)
        else if (fresh) {
            val incoming = rows.associateBy { it.id }
            val known = cached.mapTo(mutableSetOf()) { it.id }
            saveRowsMemoryOnly(key, cached.map { incoming[it.id] ?: it } + rows.filter { it.id !in known })
        }
    }

    fun hasRowsInMemory(key: String): Boolean = synchronized(rowsByKey) { rowsByKey.containsKey(key) }

    fun saveRowsMemoryOnly(key: String, rows: List<OrbRow>) {
        trackProjectKey(key)
        synchronized(rowsByKey) {
            if (key.startsWith("mission_events_")) cancelRowWrite(key)
            rowsByKey[key] = bounded(key, rows)
        }
    }

    private fun cancelRowWrite(key: String) {
        if (rowWrites.remove(key) != null) writeJobs.remove(key)?.cancel()
    }

    /** Capture the actual cache object for compare-and-set, including
     * an evicted pending write or a cold disk load. Never filter this list. */
    internal suspend fun answerBase(id: String): List<OrbRow> = loadRowsAsync("mission_events_$id")

    /** A delayed save or flush must not overwrite a newer accepted page. */
    internal fun commitAnswer(
        account: String, id: String, expected: List<OrbRow>, rows: List<OrbRow>,
        delivery: OrbAnswerRecovery.Delivery, allowRowsOnly: Boolean = false, current: () -> Boolean,
    ): Boolean {
        val key = "mission_events_$id"
        val kept = compactEvents(rows)
        val payload = OrbAnswerRecovery.checkpoint(account, id, expected, kept, delivery, allowRowsOnly) ?: return false
        return synchronized(writeLocks.getOrPut(key) { Any() }) {
            // A fresh /open can attest the body already restored from disk.
            // Compare the entire checkpoint, including the notice. A pending
            // ordinary writer could still strip its trailer, so fence it below.
            if (!delivery.observation.commit && delivery.observation.action == OrbAnswerRecovery.Action.COMPLETE &&
                payload.size == kept.size + 1 && expected.size == kept.size &&
                expected.indices.all { expected[it].raw == kept[it].raw } && OrbDisk.read(key) == payload
            ) {
                synchronized(rowsByKey) {
                    if (rowsByKey[key] === expected && key !in rowWrites) {
                        return current() && account == OrbDisk.currentScope()
                    }
                }
            }
            // The LRU may have lost a completed writer since the original
            // empty read. Check disk under the key lock, outside the LRU lock.
            val cold = expected.isEmpty() && OrbDisk.emptyRowFile(key, account)
            OrbDisk.writeScoped(key, payload, account) { rename ->
                synchronized(rowsByKey) {
                    // An empty disk load returns an unseeded list. Once a key
                    // exists even a replacement with equal rows is a new writer.
                    val cached = rowsByKey[key] ?: rowWrites[key]?.rows
                    val unchanged = if (cached == null) cold else cached === expected
                    if (!unchanged || !current() || !rename()) false
                    else {
                        cancelRowWrite(key)
                        rowsByKey[key] = kept
                        true
                    }
                }
            }
        }
    }

    // Called in the same critical section as publication to memory.
    private fun scheduleRowDiskWrite(key: String, kept: List<OrbRow>, account: String, debounceMs: Long = 0L) {
        cancelRowWrite(key)
        val write = RowWrite(account, kept, if (debounceMs > 0) CompletableDeferred() else null)
        rowWrites[key] = write
        writeJobs[key] = ioScope.launch {
            try {
                write.flush?.let { withTimeoutOrNull(debounceMs) { it.await() } }
                if (account != OrbDisk.currentScope()) return@launch
                synchronized(writeLocks.getOrPut(key) { Any() }) {
                    if (key.startsWith("mission_msgs_")) {
                        val tailKey = "mission_tail_${key.removePrefix("mission_msgs_")}"
                        OrbDisk.writeScoped(tailKey, OrbTranscriptLattice.tail(kept), account) { rename ->
                            synchronized(rowsByKey) { rowWrites[key] === write && rename() }
                        }
                    }
                    OrbDisk.writeScoped(key, kept.map { it.raw }, account) { rename ->
                        synchronized(rowsByKey) { rowWrites[key] === write && rename() }
                    }
                }
            } finally {
                synchronized(rowsByKey) {
                    if (rowWrites[key] === write) {
                        rowWrites.remove(key)
                        writeJobs.remove(key)
                    }
                }
            }
        }
    }

    fun saveRows(key: String, rows: List<OrbRow>, debounceMs: Long = 0L) {
        val account = OrbDisk.currentScope()
        val epoch = clearEpoch()
        trackProjectKey(key)
        val kept = bounded(key, rows)
        synchronized(rowsByKey) {
            if (epoch != clearEpoch() || account != OrbDisk.currentScope()) return
            rowsByKey[key] = kept
            scheduleRowDiskWrite(key, kept, account, debounceMs)
        }
    }

    // Hold the writer lock from admission through publication. A newer save
    // can still enter the LRU and be evicted, but its pending slot cannot be
    // retired by a completed disk write until we have checked both sources.
    private inline fun reconcileRows(
        key: String, expectedAccount: String, expectedClearEpoch: Long,
        prepare: () -> List<OrbRow>,
        merge: (List<OrbRow>, List<OrbRow>) -> List<OrbRow>,
    ): List<OrbRow> {
        if (expectedAccount != OrbDisk.currentScope() || expectedClearEpoch != clearEpoch()) return emptyList()
        return synchronized(writeLocks.getOrPut(key) { Any() }) {
            val loaded = loadRows(key)
            val page = prepare()
            if (page.isEmpty()) return emptyList()
            synchronized(rowsByKey) {
                if (expectedAccount != OrbDisk.currentScope() || expectedClearEpoch != clearEpoch()) return emptyList()
                val existing = rowsByKey[key] ?: rowWrites[key]?.takeIf { it.account == expectedAccount }?.rows ?: loaded
                val merged = merge(existing, page)
                rowsByKey[key] = merged
                if (merged.isNotEmpty()) scheduleRowDiskWrite(key, merged, expectedAccount)
                merged
            }
        }
    }

    /** Atomically reconciles background-prefetched events against any newer live/warm-sync rows. */
    fun reconcilePrefetchedEvents(
        key: String,
        incoming: List<OrbRow>,
        expectedAccount: String = OrbDisk.currentScope(),
        expectedClearEpoch: Long = clearEpoch()
    ): List<OrbRow> {
        if (incoming.isEmpty()) return emptyList()
        return reconcileRows(key, expectedAccount, expectedClearEpoch,
            prepare = { OrbLiveEventReducer.mergeMissionEvents(emptyList(), incoming) }
        ) { existing, page ->
            val fresh = OrbTranscriptLattice.prefetchUpdates(existing, page)
            bounded(key, OrbLiveEventReducer.mergeMissionEvents(existing, fresh))
        }
    }

    /** Atomically reconciles complete background-prefetched conversation history without dropping newer live rows. */
    fun reconcilePrefetchedHistory(
        key: String,
        incomingEvents: List<OrbRow>,
        expectedAccount: String = OrbDisk.currentScope(),
        expectedClearEpoch: Long = clearEpoch()
    ): List<OrbRow> {
        if (incomingEvents.isEmpty()) return emptyList()
        return reconcileRows(key, expectedAccount, expectedClearEpoch,
            prepare = { OrbConversationHistory.merge(emptyList(), incomingEvents) }
        ) { rows, incomingHist ->
            val existing = rows.filter { it.raw["inbox_preview"] != true }
            when {
                existing.isEmpty() -> incomingHist
                existing.all { it.int("sequence") != null } && incomingHist.all { it.int("sequence") != null } ->
                    OrbTranscriptLattice.merge(existing, OrbTranscriptLattice.prefetchUpdates(existing, incomingHist))
                else -> OrbConversationHistory.merge(existing, incomingEvents)
            }
        }
    }

    fun replaceResetTranscript(id: String, expected: List<OrbRow>, incoming: List<OrbRow>, account: String, epoch: Long, generation: Long): Boolean {
        val eventKey = "mission_events_$id"
        val messageKey = "mission_msgs_$id"
        val events = OrbLiveEventReducer.mergeMissionEvents(emptyList(), incoming)
        val messages = OrbConversationHistory.merge(emptyList(), events)
        synchronized(rowsByKey) {
            if (account != OrbDisk.currentScope() || epoch != clearEpoch() || generation != missionMutationGeneration(id)) return false
            if ((rowsByKey[eventKey] ?: rowWrites[eventKey]?.rows) !== expected) return false
            rowsByKey[eventKey] = events
            rowsByKey[messageKey] = messages
            scheduleRowDiskWrite(eventKey, events, account)
            scheduleRowDiskWrite(messageKey, messages, account)
            return true
        }
    }

    fun prewarmRecentConversations(rows: List<OrbRow>, maxCount: Int = 8) {
        val ids = rows.take(maxCount).map { it.id }.filter { it.isNotEmpty() }
        if (ids.isEmpty()) return
        ioScope.launch {
            for (id in ids) {
                loadRows("mission_msgs_$id")
                loadRows("mission_events_$id")
            }
        }
    }

    /** Safe for composition: never performs disk I/O or JSON decoding. */
    fun readMemoryDict(key: String): OrbDict? = dictByKey[key]

    fun loadDict(key: String): OrbDict? {
        dictByKey[key]?.let { return it }
        val dict = OrbJSON.dict(OrbDisk.read(key))
        if (dict != null) {
            dictByKey[key] = dict
        }
        return dict
    }

    suspend fun loadDictAsync(key: String): OrbDict? {
        val account = OrbDisk.currentScope()
        val dict = withContext(Dispatchers.IO) { loadDict(key) }
        if (account != OrbDisk.currentScope()) throw CancellationException("Cache account changed")
        return dict
    }

    fun saveDict(key: String, dict: OrbDict) {
        dictByKey[key] = dict
        val account = OrbDisk.currentScope()
        writeJobs.remove(key)?.cancel()
        writeJobs[key] = ioScope.launch {
            if (account != OrbDisk.currentScope()) return@launch
            val lock = writeLocks.getOrPut(key) { Any() }
            synchronized(lock) {
                if (account == OrbDisk.currentScope()) {
                    OrbDisk.write(key, dict)
                }
            }
        }
    }

    /** Reconciles cached per-project mission rosters immediately on optimistic or authoritative placement commits. */
    fun applyPlacementCommit(
        accepted: List<OrbPlacementCommitItem>,
        fallbackRows: Map<String, OrbRow> = emptyMap(),
        persistToDisk: Boolean = true
    ) {
        if (accepted.isEmpty()) return
        for (item in accepted) {
            noteMissionMutation(item.missionId)
        }
        val byId = accepted.associateBy { it.missionId }
        val touchedProjects = LinkedHashSet<String>(cachedProjectSlugs)
        for (item in accepted) {
            item.project?.trim()?.takeIf { it.isNotEmpty() }?.let { touchedProjects.add(it) }
        }
        val memoryKeys = synchronized(rowsByKey) { rowsByKey.keys.toList() }
        for (k in memoryKeys) {
            if (k.startsWith("project_missions_")) {
                val slug = k.removePrefix("project_missions_")
                if (slug.isNotEmpty()) touchedProjects.add(slug)
            }
        }
        for (slug in touchedProjects) {
            val key = "project_missions_$slug"
            val hadInMemory = hasRowsInMemory(key)
            val existing = if (hadInMemory) readMemoryRows(key) else loadRows(key)
            var changed = false
            val updated = ArrayList<OrbRow>(existing.size + accepted.size)
            val presentIds = HashSet<String>(existing.size)
            for (row in existing) {
                val item = byId[row.id]
                if (item == null) {
                    presentIds.add(row.id)
                    updated.add(row)
                    continue
                }
                val targetProj = item.project?.trim()?.takeIf { it.isNotEmpty() }
                if ((targetProj == null && item.explicitProject) || (targetProj != null && !targetProj.equals(slug, ignoreCase = true))) {
                    changed = true
                    continue
                }
                changed = true
                presentIds.add(row.id)
                updated.add(patchRowPlacement(row, item))
            }
            for (item in accepted) {
                val targetProj = item.project?.trim()?.takeIf { it.isNotEmpty() } ?: continue
                if (targetProj.equals(slug, ignoreCase = true) && item.missionId !in presentIds) {
                    val base = fallbackRows[item.missionId] ?: OrbMissionTree.stagedRow(item.missionId)
                    if (base != null && !OrbMissionTree.isBtwMission(base)) {
                        changed = true
                        presentIds.add(item.missionId)
                        insertRowByRecency(updated, patchRowPlacement(base, item))
                    }
                }
            }
            if (changed) {
                if (persistToDisk) {
                    saveRows(key, updated)
                } else {
                    saveRowsMemoryOnly(key, updated)
                }
            }
        }
    }

    private fun rowRecencyEpochMs(row: OrbRow): Long =
        OrbJSON.dateEpochMs(row.str("updated_at", "created_at")) ?: 0L

    internal fun insertRowByRecency(rows: MutableList<OrbRow>, candidate: OrbRow) {
        val ts = rowRecencyEpochMs(candidate)
        if (ts <= 0L) {
            rows.add(0, candidate)
            return
        }
        val insertIdx = rows.indexOfFirst { rowRecencyEpochMs(it) < ts }
        if (insertIdx < 0) rows.add(candidate) else rows.add(insertIdx, candidate)
    }

    fun patchRowPlacement(row: OrbRow, item: OrbPlacementCommitItem): OrbRow {
        val next = LinkedHashMap<String, Any?>(row.raw)
        if (!item.project.isNullOrBlank()) {
            next["project"] = item.project
        } else if (item.explicitProject) {
            next["project"] = null
        }
        next["folder"] = if (OrbMissionTree.parentId(row) != null) "" else OrbMissionTree.normalizeFolder(item.folder)
        next["placement_revision"] = item.placementRevision
        if (item.isPreview) {
            next["orb_projected_move"] = true
        } else {
            next.remove("orb_projected_move")
        }
        return OrbRow(row.id, next)
    }
}

class OrbError(
    override val message: String,
    val status: Int? = null,
    /** Raw response body, so callers can read structured `{error, message}` errors. */
    val body: String? = null,
    /** Request-specific diagnostic log (`METHOD /path -> HTTP status\n...`) for this error. */
    val remoteLog: String? = null
) : Exception(message)

object OrbKeychain {
    private const val PREFS_NAME = "orb_secure_store"
    private var prefs: SharedPreferences? = null

    fun init(context: Context) {
        if (prefs == null) {
            prefs = context.applicationContext.getSharedPreferences(PREFS_NAME, Context.MODE_PRIVATE)
        }
    }

    fun read(service: String, account: String): String? {
        val p = prefs ?: return null
        val key = "$service|$account"
        val stored = p.getString(key, null) ?: return null
        return TokenCrypto.decrypt(stored) ?: stored.takeIf { !it.startsWith("v1:") }
    }

    fun write(service: String, account: String, value: String?) {
        if (OrbDemoMode.isActive) return
        val p = prefs ?: return
        val key = "$service|$account"
        if (value.isNullOrEmpty()) {
            p.edit().remove(key).apply()
        } else {
            val encrypted = TokenCrypto.encrypt(value) ?: value
            p.edit().putString(key, encrypted).apply()
        }
    }
}

/** Core can spend 40 s waiting for Google after preparing the account's VPN route.
 * Starting a second session on transport failure could strand the first sign-in. */
internal fun OkHttpClient.forGooglePlanStart(method: String, path: String): OkHttpClient? =
    if (method == "POST" && path == "/api/google-ai-plan/sign-in") {
        newBuilder().readTimeout(120, TimeUnit.SECONDS).retryOnConnectionFailure(false).build()
    } else null

class OrbCore private constructor(context: Context) {
    data class CurrentUser(
        val id: String,
        val username: String,
        val role: String,
        val unixUsername: String?,
        val dailySpendCapCents: Int?,
        val spentTodayCents: Int,
    )

    data class AuthCapabilities(
        val canManageUsers: Boolean,
        val canUseCoreTarget: Boolean,
        val canManageGlobalProviders: Boolean,
    )

    companion object {
        private const val KEYCHAIN_SERVICE = "md.thomas.orb.core"
        private const val CREDENTIALS_SERVICE = "md.thomas.orb.credentials"
        private const val PREFS_NAME = "orb_core_prefs"
        private const val BASE_URL_KEY = "orb.baseURL"
        private const val TOKEN_FALLBACK_KEY = "orb.tokenFallback"
        /** Refresh credential (`orb-rt-v1_…`), encrypted like the token; keyed by endpoint and user. */
        private const val REFRESH_SERVICE = "md.thomas.orb.refresh"
        private const val SESSION_EXPIRED_KEY = "orb.sessionExpired"

        fun computeIsAdmin(authMode: String, user: CurrentUser?): Boolean =
            if (authMode == "multi_user") user?.role == "admin"
            else (user == null || user.role == "admin")

        internal fun shouldBlacklistOpenBundle(status: Int?, message: String?, body: String? = null): Boolean {
            if (status == 405 || status == 501) return true
            if (status == 404) {
                val combined = "${message.orEmpty()}\n${body.orEmpty()}"
                return !combined.contains("mission_not_found", ignoreCase = true)
            }
            return false
        }

        @Volatile
        private var instance: OrbCore? = null

        fun getInstance(context: Context): OrbCore {
            return instance ?: synchronized(this) {
                instance ?: OrbCore(context.applicationContext).also { instance = it }
            }
        }

        val shared: OrbCore
            get() = checkNotNull(instance) { "OrbCore.getInstance(context) must be called first" }

        internal fun drainSyncSubscribersOnHubClose(
            closingHub: Any?,
            toNotify: List<SyncStreamSub>,
        ) {
            for (sub in toNotify) {
                if (sub.currentHub === closingHub) sub.currentHub = null
                sub.reprobeJob?.cancel()
                sub.reprobeJob = null
                sub.delegateSource?.cancel()
                if (!sub.cancelled) {
                    runCatching { sub.onClosed(null) }
                }
            }
        }
    }

    private val prefs: SharedPreferences =
        context.getSharedPreferences(PREFS_NAME, Context.MODE_PRIVATE)
    val scope = CoroutineScope(SupervisorJob() + Dispatchers.Main)

    private val _demoPreset = MutableStateFlow<OrbDemoPreset?>(null)
    val demoPresetFlow: StateFlow<OrbDemoPreset?> = _demoPreset.asStateFlow()
    val isDemoMode: Boolean
        get() = _demoPreset.value != null || OrbDemoMode.isActive
    @Volatile
    private var demoBundle: OrbDemoBundle? = null

    val httpClient: OkHttpClient = OkHttpClient.Builder()
        .connectionPool(okhttp3.ConnectionPool(8, 5, TimeUnit.MINUTES))
        .connectTimeout(15, TimeUnit.SECONDS)
        .readTimeout(45, TimeUnit.SECONDS)
        .writeTimeout(45, TimeUnit.SECONDS)
        .pingInterval(15, TimeUnit.SECONDS)
        .retryOnConnectionFailure(true)
        .addInterceptor { chain ->
            val bundle = demoBundle
            if (bundle == null && !OrbDemoMode.isActive) {
                chain.proceed(chain.request())
            } else {
                val activeBundle = bundle ?: OrbDemoFixtures.create(OrbDemoMode.activePreset ?: OrbDemoPreset.SHOWCASE)
                val req = chain.request()
                val pathWithQuery = buildString {
                    append(req.url.encodedPath)
                    req.url.encodedQuery?.let { append('?').append(it) }
                }
                val bodyObj = req.body?.let { rb ->
                    try {
                        val buf = okio.Buffer()
                        rb.writeTo(buf)
                        val text = buf.readUtf8()
                        if (text.isBlank()) null else OrbJSON.parse(text)
                    } catch (_: Throwable) {
                        null
                    }
                }
                val json = OrbJSON.stringify(activeBundle.route(req.method, pathWithQuery, bodyObj))
                Response.Builder()
                    .request(req)
                    .protocol(Protocol.HTTP_1_1)
                    .code(200)
                    .message("OK (demo)")
                    .body(json.toResponseBody("application/json; charset=utf-8".toMediaType()))
                    .build()
            }
        }
        .build()

    val sseHttpClient: OkHttpClient = httpClient.newBuilder()
        .connectTimeout(15, TimeUnit.SECONDS)
        .readTimeout(0, TimeUnit.MILLISECONDS)
        .pingInterval(15, TimeUnit.SECONDS)
        .retryOnConnectionFailure(true)
        .build()

    private val _baseURL = MutableStateFlow("")
    val baseURLFlow: StateFlow<String> = _baseURL.asStateFlow()
    var baseURL: String
        get() = _baseURL.value
        set(value) {
            _baseURL.value = value
            persistSession()
        }

    private val _token = MutableStateFlow<String?>(null)
    /** The live bearer: changes on every renewal. Key effects and guards by [accountTokenFlow] instead. */
    val tokenFlow: StateFlow<String?> = _token.asStateFlow()
    var token: String?
        get() = _token.value
        set(value) {
            _token.value = value
            persistSession()
        }

    /**
     * The bearer as of the last account change: a renewal for the same user does not emit, so
     * effects keyed by it do not restart. Requests sent with it as `explicitToken` use the live bearer.
     */
    val accountTokenFlow: StateFlow<String?> = _token
        .distinctUntilChanged { a, b -> sessionIdentity(a) == sessionIdentity(b) }
        .stateIn(scope, SharingStarted.Eagerly, null)

    /** Endpoint + signed-in user; unchanged by a session renewal. */
    val accountKey: String
        get() = inboxAccountScope(_baseURL.value.trim(), _token.value)

    /** Core refused to renew the session: "Session expired — sign in again" (URL and username kept). */
    private val _sessionExpired = MutableStateFlow(false)
    val sessionExpired: StateFlow<Boolean> = _sessionExpired.asStateFlow()

    private val sessionRefresher = OrbSessionRefresher(object : OrbSessionHost {
        override val baseURL: String get() = _baseURL.value.trim().trimEnd('/')
        override val accessToken: String? get() = _token.value?.trim()?.takeIf { it.isNotEmpty() }
        override val refreshToken: String? get() = readRefreshCredential(baseURL, accessToken)
        override fun nowEpochSec(): Long = System.currentTimeMillis() / 1000L
        override suspend fun send(method: String, baseURL: String, path: String, body: Map<String, Any?>?, bearer: String?) =
            sendAuthRequest(method, baseURL, path, body, bearer)
        override fun adopt(baseURL: String, grant: OrbAuthGrant): Boolean = adoptGrant(baseURL, grant)
        override fun expire(baseURL: String) = expireSession(baseURL)
        override suspend fun legacyRelogin(baseURL: String): OrbRenewal = renewSessionFromSavedCredentials(baseURL)
    })

    private val _projects = MutableStateFlow<List<OrbRow>>(emptyList())
    val projects: StateFlow<List<OrbRow>> = _projects.asStateFlow()

    private val _missions = MutableStateFlow<List<OrbRow>>(emptyList())
    val missions: StateFlow<List<OrbRow>> = _missions.asStateFlow()

    private val _placementVersion = MutableStateFlow(0L)
    val placementVersion: StateFlow<Long> = _placementVersion.asStateFlow()

    private val _hermesSessions = MutableStateFlow<List<OrbRow>>(emptyList())
    val hermesSessions: StateFlow<List<OrbRow>> = _hermesSessions.asStateFlow()

    private val _workspaces = MutableStateFlow<List<OrbRow>>(emptyList())
    val workspaces: StateFlow<List<OrbRow>> = _workspaces.asStateFlow()

    private val _backends = MutableStateFlow<List<OrbRow>>(emptyList())
    val backends: StateFlow<List<OrbRow>> = _backends.asStateFlow()

    private val _backendModels = MutableStateFlow<OrbDict>(emptyMap())
    val backendModels: StateFlow<OrbDict> = _backendModels.asStateFlow()

    private val _repositories = MutableStateFlow<List<OrbRow>>(emptyList())
    val repositories: StateFlow<List<OrbRow>> = _repositories.asStateFlow()

    private val _providers = MutableStateFlow<List<OrbRow>>(emptyList())
    val providers: StateFlow<List<OrbRow>> = _providers.asStateFlow()

    private val _providerPortfolio = MutableStateFlow<OrbDict>(emptyMap())
    val providerPortfolio: StateFlow<OrbDict> = _providerPortfolio.asStateFlow()

    private val _nodes = MutableStateFlow<List<OrbRow>>(emptyList())
    val nodes: StateFlow<List<OrbRow>> = _nodes.asStateFlow()

    private val _fleetSummary = MutableStateFlow<OrbDict>(emptyMap())
    val fleetSummary: StateFlow<OrbDict> = _fleetSummary.asStateFlow()

    private val _pendingSecretRequests = MutableStateFlow(0)
    /** Pending Bitwarden broker requests; a mission is blocked until one is answered. */
    val pendingSecretRequests: StateFlow<Int> = _pendingSecretRequests.asStateFlow()

    fun updatePendingSecretRequests(count: Int) {
        _pendingSecretRequests.value = count
    }

    suspend fun refreshSecretRequests() {
        if (!isConfigured) return
        runCatching { OrbBitwardenApi.pending(OrbBitwardenApi.broker(this)).size }
            .onSuccess { _pendingSecretRequests.value = it }
    }

    private val _assistantStatus = MutableStateFlow<OrbDict>(emptyMap())
    val assistantStatus: StateFlow<OrbDict> = _assistantStatus.asStateFlow()

    private val _authModeFlow = MutableStateFlow("single_tenant")
    val authModeFlow: StateFlow<String> = _authModeFlow.asStateFlow()

    private val _currentUserFlow = MutableStateFlow<CurrentUser?>(null)
    val currentUserFlow: StateFlow<CurrentUser?> = _currentUserFlow.asStateFlow()

    private val _authCapabilitiesFlow = MutableStateFlow<AuthCapabilities?>(null)
    val authCapabilitiesFlow: StateFlow<AuthCapabilities?> = _authCapabilitiesFlow.asStateFlow()

    val isAdminUser: Boolean
        get() = computeIsAdmin(_authModeFlow.value, _currentUserFlow.value)

    suspend fun refreshCurrentUser() {
        if (!isConfigured) return
        try {
            val res = OrbJSON.dict(request("/api/auth/me")) ?: return
            OrbJSON.str(res, "auth_mode")?.trim()?.takeIf { it.isNotEmpty() }?.let {
                _authModeFlow.value = it
            }
            val u = OrbJSON.dict(res["user"])
            if (u != null) {
                val id = OrbJSON.str(u, "id")?.trim().orEmpty()
                val username = OrbJSON.str(u, "username")?.trim().orEmpty()
                if (id.isNotEmpty() && username.isNotEmpty()) {
                    val role = if (OrbJSON.str(u, "role") == "admin") "admin" else "member"
                    val unix = OrbJSON.str(u, "unix_username")?.trim()?.takeIf { it.isNotEmpty() }
                    val cap = OrbJSON.double(u, "daily_spend_cap_cents")?.let { kotlin.math.round(it).toInt() }
                    val spent = OrbJSON.double(u, "spent_today_cents")?.let { maxOf(0, kotlin.math.round(it).toInt()) } ?: 0
                    _currentUserFlow.value = CurrentUser(
                        id = id,
                        username = username,
                        role = role,
                        unixUsername = unix,
                        dailySpendCapCents = cap,
                        spentTodayCents = spent,
                    )
                } else {
                    _currentUserFlow.value = null
                }
            } else {
                _currentUserFlow.value = null
            }
            val caps = OrbJSON.dict(res["capabilities"])
            _authCapabilitiesFlow.value = if (caps != null) {
                AuthCapabilities(
                    canManageUsers = OrbJSON.bool(caps, "can_manage_users") == true,
                    canUseCoreTarget = OrbJSON.bool(caps, "can_use_core_target") == true,
                    canManageGlobalProviders = OrbJSON.bool(caps, "can_manage_global_providers") == true,
                )
            } else {
                null
            }
        } catch (ce: CancellationException) {
            throw ce
        } catch (err: OrbError) {
            if (err.status == 404) {
                runCatching {
                    val st = OrbJSON.dict(request("/api/auth/status"))
                    if (st != null) {
                        _authModeFlow.value = OrbJSON.str(st, "auth_mode")?.trim()?.takeIf { it.isNotEmpty() } ?: "single_tenant"
                        _currentUserFlow.value = null
                        _authCapabilitiesFlow.value = null
                    }
                }
            }
        } catch (_: Throwable) {
            // Keep prior cached identity across transient network blips.
        }
    }


    private val _pendingProjectFocus = MutableStateFlow<String?>(null)
    val pendingProjectFocus: StateFlow<String?> = _pendingProjectFocus.asStateFlow()

    private val _pendingMissionFocus = MutableStateFlow<String?>(null)
    val pendingMissionFocus: StateFlow<String?> = _pendingMissionFocus.asStateFlow()

    private val _pendingDocumentsFocus = MutableStateFlow<String?>(null)
    val pendingDocumentsFocus: StateFlow<String?> = _pendingDocumentsFocus.asStateFlow()

    private val _pendingInboxOpen = MutableStateFlow(false)
    val pendingInboxOpen: StateFlow<Boolean> = _pendingInboxOpen.asStateFlow()

    private val _pendingSettingsOpen = MutableStateFlow(false)
    val pendingSettingsOpen: StateFlow<Boolean> = _pendingSettingsOpen.asStateFlow()

    private val _isLoading = MutableStateFlow(false)
    val isLoading: StateFlow<Boolean> = _isLoading.asStateFlow()


    /** A follow-up is being re-posted while Core restarts (a deploy). */
    private val _coreRestarting = MutableStateFlow(false)
    val coreRestarting: StateFlow<Boolean> = _coreRestarting.asStateFlow()

    private val _hasLoadedSuccessfully = MutableStateFlow(false)
    val hasLoadedSuccessfully: StateFlow<Boolean> = _hasLoadedSuccessfully.asStateFlow()

    private val _lastError = MutableStateFlow<String?>(null)
    val lastError: StateFlow<String?> = _lastError.asStateFlow()

    /** Log attached to the current error notice. Every value set here also lands in [OrbLog.ring]. */
    private val _lastErrorLog = MutableStateFlow<String?>(null)
    val lastErrorLog: StateFlow<String?> = _lastErrorLog.asStateFlow()

    /** Set when the server cannot be reached at all; the home screen shows an actionable card. */
    private val _connectionIssue = MutableStateFlow<OrbConnectionIssue?>(null)
    val connectionIssue: StateFlow<OrbConnectionIssue?> = _connectionIssue.asStateFlow()

    /** Last successful [refreshAll], epoch ms (shown on Debug info). */
    private val _lastRefreshAtMs = MutableStateFlow<Long?>(null)
    val lastRefreshAtMs: StateFlow<Long?> = _lastRefreshAtMs.asStateFlow()

    private fun recordErrorLog(log: String?, message: String? = null) {
        _lastErrorLog.value = log
        if (log != null || message != null) {
            OrbLog.e(OrbLog.Category.Network, message ?: log!!.lineSequence().first(), detail = log)
        }
    }

    internal fun isExpectedBackgroundInboxConflict(method: String, path: String, status: Int): Boolean {
        val cleanPath = path.substringBefore('?')
        if (!method.equals("PUT", ignoreCase = true) || !cleanPath.startsWith("/api/control/inbox-state/")) {
            return false
        }
        if (status == 409) return true
        if ((status == 400 || status == 404) && cleanPath.startsWith("/api/control/inbox-state/seen/")) return true
        return false
    }

    init {
        OrbDisk.init(context)
        OrbCrashBreadcrumbs.install(context)
        OrbSharedInboxState.init(context)
        OrbKeychain.init(context)
        OrbBackgroundSyncMonitor.init(context)
        OrbWarmSyncCoordinator.bindCore(this)
        val savedBase = prefs.getString(BASE_URL_KEY, null) ?: ""
        val cleanBase = savedBase.trim().trimEnd('/')
        _baseURL.value = cleanBase
        val loadedToken = if (cleanBase.isEmpty()) {
            null
        } else {
            OrbKeychain.read(KEYCHAIN_SERVICE, cleanBase)
                ?: prefs.getString("$TOKEN_FALLBACK_KEY.$cleanBase", null)
        }
        _token.value = loadedToken
        _sessionExpired.value = cleanBase.isNotEmpty() && loadedToken.isNullOrEmpty() &&
            prefs.getBoolean("$SESSION_EXPIRED_KEY.$cleanBase", false)
        if (cleanBase.isNotEmpty() && !loadedToken.isNullOrEmpty()) {
            _isLoading.value = true
        }
        OrbDisk.setAccountScope(cleanBase, loadedToken)
        scope.launch(Dispatchers.IO) {
            loadCachedSnapshots()
        }
        startLiveRefreshLoop()
        registerNetworkRenewal(context)
    }

    /** Renews a session that came due while the phone was offline as soon as a network is back. */
    private fun registerNetworkRenewal(context: Context) {
        val cm = context.getSystemService(Context.CONNECTIVITY_SERVICE) as? android.net.ConnectivityManager ?: return
        runCatching {
            cm.registerDefaultNetworkCallback(object : android.net.ConnectivityManager.NetworkCallback() {
                override fun onAvailable(network: android.net.Network) {
                    renewSessionIfDue()
                }
            })
        }
    }

    /** Early renewal (less than half the access token's lifetime left); a no-op otherwise. */
    fun renewSessionIfDue() {
        if (isDemoMode || !isConfigured || _token.value.isNullOrBlank()) return
        scope.launch(Dispatchers.IO) { runCatching { sessionRefresher.renewIfDue() } }
    }

    /**
     * Boots Orb into an isolated offline demo session backed by [OrbDemoFixtures].
     * Never writes to SharedPreferences, OrbKeychain, or OrbDisk, and never makes network calls.
     */
    fun enterDemoMode(preset: OrbDemoPreset) {
        val bundle = OrbDemoFixtures.create(preset)
        OrbDemoMode.activePreset = preset
        demoBundle = bundle
        _demoPreset.value = preset
        closeSyncHub()
        resetInMemoryAccountState()
        OrbDisk.setAccountScope(OrbDemoFixtures.DEMO_BASE_URL, OrbDemoFixtures.DEMO_TOKEN)
        OrbReadCache.clearMemory()
        _baseURL.value = OrbDemoFixtures.DEMO_BASE_URL
        _token.value = OrbDemoFixtures.DEMO_TOKEN
        _sessionExpired.value = false

        val projectRows = bundle.projects.map { OrbRow(it) }
        val missionRows = OrbMissionTree.filterMobile(bundle.missions.map { OrbRow(it) })
        val workspaceRows = bundle.workspaces.map { OrbRow(it) }
        val backendRows = bundle.backends.map { OrbRow(it) }
        val providerRows = bundle.providers.map { OrbRow(it) }
        val nodeRows = OrbJSON.dictList(bundle.remoteNodes["nodes"]).map { OrbRow(it) }

        _projects.value = projectRows
        _missions.value = missionRows
        _workspaces.value = workspaceRows
        _backends.value = backendRows
        _backendModels.value = bundle.backendModels
        _providers.value = providerRows
        _providerPortfolio.value = mapOf("entries" to bundle.providerUsage)
        _nodes.value = nodeRows
        _fleetSummary.value = OrbJSON.dict(bundle.remoteNodes["summary"]) ?: emptyMap()
        _assistantStatus.value = bundle.assistantStatus
        applyAuthMe(bundle.authMe)

        seedMissionAndProjectCaches(missionRows, fresh = true)
        for ((mid, events) in bundle.eventsByMission) {
            val evRows = events.map { OrbRow(it) }
            OrbReadCache.saveRowsMemoryOnly("mission_events_$mid", evRows)
            val msgRows = evRows.filter {
                (it.str("event_type", "type") ?: "") in OrbConversationHistory.eventTypes
            }
            if (msgRows.isNotEmpty()) {
                OrbReadCache.saveRowsMemoryOnly("mission_msgs_$mid", msgRows)
            }
        }

        _lastRefreshAtMs.value = OrbDemoFixtures.DEMO_NOW_MS
        _hasLoadedSuccessfully.value = true
        _isLoading.value = false
        _lastError.value = null
        _lastErrorLog.value = null
        _connectionIssue.value = null
    }

    private fun applyAuthMe(res: OrbDict) {
        OrbJSON.str(res, "auth_mode")?.trim()?.takeIf { it.isNotEmpty() }?.let {
            _authModeFlow.value = it
        }
        val u = OrbJSON.dict(res["user"])
        if (u != null) {
            val id = OrbJSON.str(u, "id")?.trim().orEmpty()
            val username = OrbJSON.str(u, "username")?.trim().orEmpty()
            if (id.isNotEmpty() && username.isNotEmpty()) {
                val role = if (OrbJSON.str(u, "role") == "admin") "admin" else "member"
                val unix = OrbJSON.str(u, "unix_username")?.trim()?.takeIf { it.isNotEmpty() }
                val cap = OrbJSON.double(u, "daily_spend_cap_cents")?.let { kotlin.math.round(it).toInt() }
                val spent = OrbJSON.double(u, "spent_today_cents")?.let { maxOf(0, kotlin.math.round(it).toInt()) } ?: 0
                _currentUserFlow.value = CurrentUser(
                    id = id,
                    username = username,
                    role = role,
                    unixUsername = unix,
                    dailySpendCapCents = cap,
                    spentTodayCents = spent,
                )
            } else {
                _currentUserFlow.value = null
            }
        } else {
            _currentUserFlow.value = null
        }
        val caps = OrbJSON.dict(res["capabilities"])
        _authCapabilitiesFlow.value = if (caps != null) {
            AuthCapabilities(
                canManageUsers = OrbJSON.bool(caps, "can_manage_users") == true,
                canUseCoreTarget = OrbJSON.bool(caps, "can_use_core_target") == true,
                canManageGlobalProviders = OrbJSON.bool(caps, "can_manage_global_providers") == true,
            )
        } else {
            null
        }
    }

    fun configureSession(baseURL: String, token: String?, password: String? = null, username: String? = null) {
        if (isDemoMode) return
        val cleanBase = baseURL.trim().trimEnd('/')
        val cleanToken = token?.trim()?.takeIf { it.isNotEmpty() }
        val previousBase = _baseURL.value.trim().trimEnd('/')
        val previousToken = _token.value?.trim()
        // A renewed token for the same user is the same account: keep caches and streams.
        val accountChanged = previousBase != cleanBase || sessionIdentity(previousToken) != sessionIdentity(cleanToken)

        OrbDisk.setAccountScope(cleanBase, cleanToken)
        if (accountChanged) {
            OrbReadCache.clearMemory()
            resetInMemoryAccountState()
            scope.launch(Dispatchers.IO) {
                loadCachedSnapshots()
            }
        }
        if (previousBase != cleanBase) {
            transportEpoch.applyEndpoint(cleanBase, System.currentTimeMillis())
        }
        _baseURL.value = cleanBase
        _token.value = cleanToken
        if (previousBase != cleanBase) {
            _sessionExpired.value = cleanToken == null && cleanBase.isNotEmpty() &&
                prefs.getBoolean("$SESSION_EXPIRED_KEY.$cleanBase", false)
        }
        if (!password.isNullOrEmpty() && cleanBase.isNotEmpty()) {
            OrbKeychain.write(CREDENTIALS_SERVICE, cleanBase, password)
            val cleanUser = username?.trim()?.takeIf { it.isNotEmpty() }
            prefs.edit().apply {
                if (cleanUser != null) putString("orb.username.$cleanBase", cleanUser)
                else remove("orb.username.$cleanBase")
            }.apply()
        }
        persistSession()
    }

    fun savedUsername(baseURL: String = _baseURL.value): String =
        prefs.getString("orb.username.${baseURL.trim().trimEnd('/')}", null).orEmpty()

    /** Explicit sign-out: revokes this device's session on Core (best effort), then [clearSession]. */
    suspend fun signOut() {
        if (isDemoMode) return
        val cleanBase = _baseURL.value.trim().trimEnd('/')
        val credential = readRefreshCredential(cleanBase, _token.value)
        clearSession()
        if (cleanBase.isEmpty() || credential == null) return
        runCatching {
            sendAuthRequest("POST", cleanBase, OrbSessionPolicy.LOGOUT_PATH, mapOf("refresh_token" to credential), null)
        }
    }

    /** Drops the credentials and the account cache. Keeps the URL and the username (spec rule 5). */
    fun clearSession() {
        if (isDemoMode) return
        val cleanBase = _baseURL.value.trim().trimEnd('/')
        if (cleanBase.isNotEmpty()) {
            writeRefreshCredential(cleanBase, _token.value, null)
            OrbKeychain.write(KEYCHAIN_SERVICE, cleanBase, null)
            OrbKeychain.write(CREDENTIALS_SERVICE, cleanBase, null)
            prefs.edit().remove("$TOKEN_FALLBACK_KEY.$cleanBase").apply()
        }
        OrbReadCache.clearMemory()
        OrbDisk.clearCurrentScope()
        _token.value = null
        OrbDisk.setAccountScope(cleanBase, null)
        resetInMemoryAccountState()
        persistSession()
    }

    fun requestProjectFocus(slugOrName: String) {
        val trimmed = slugOrName.trim()
        if (trimmed.isNotEmpty()) {
            _pendingProjectFocus.value = trimmed
        }
    }

    fun consumeProjectFocus(): String? {
        val v = _pendingProjectFocus.value
        _pendingProjectFocus.value = null
        return v
    }

    fun requestInboxOpen() {
        _pendingInboxOpen.value = true
    }

    fun consumeInboxOpen(): Boolean {
        val v = _pendingInboxOpen.value
        _pendingInboxOpen.value = false
        return v
    }

    fun requestMissionFocus(missionId: String) {
        val trimmed = missionId.trim()
        if (trimmed.isNotEmpty()) {
            _pendingMissionFocus.value = trimmed
        }
    }

    fun consumeMissionFocus(): String? {
        val v = _pendingMissionFocus.value
        _pendingMissionFocus.value = null
        return v
    }

    fun requestDocumentsFocus(projectSlug: String) {
        val trimmed = projectSlug.trim()
        if (trimmed.isNotEmpty()) {
            _pendingDocumentsFocus.value = trimmed
        }
    }

    fun consumeDocumentsFocus(): String? {
        val v = _pendingDocumentsFocus.value
        _pendingDocumentsFocus.value = null
        return v
    }

    fun requestSettingsOpen() {
        _pendingSettingsOpen.value = true
    }

    fun consumeSettingsOpen(): Boolean {
        val v = _pendingSettingsOpen.value
        _pendingSettingsOpen.value = false
        return v
    }

    private fun resetInMemoryAccountState() {
        presentationHeads.clear()
        revisions.clear()
        latestBtw.clear()
        OrbMissionTree.resetHierarchy()
        _projects.value = emptyList()
        _missions.value = emptyList()
        _hermesSessions.value = emptyList()
        _workspaces.value = emptyList()
        _backends.value = emptyList()
        _backendModels.value = emptyMap()
        _repositories.value = emptyList()
        _providers.value = emptyList()
        _providerPortfolio.value = emptyMap()
        _nodes.value = emptyList()
        _fleetSummary.value = emptyMap()
        _assistantStatus.value = emptyMap()
        _authModeFlow.value = "single_tenant"
        _currentUserFlow.value = null
        _authCapabilitiesFlow.value = null
        _pendingSecretRequests.value = 0
        _hasLoadedSuccessfully.value = false
        _lastError.value = null
        _lastErrorLog.value = null
        _connectionIssue.value = null
        endpointCooldownUntilMs.clear()
        resetMissionDeltaState()
    }

    /** Fresh rows update known missions without removing older rows absent from the global page. */
    private fun seedMissionAndProjectCaches(missionsList: List<OrbRow>, fresh: Boolean = false) {
        val byProject = mutableMapOf<String, MutableList<OrbRow>>()
        for (m in OrbMissionTree.filterMobile(missionsList)) {
            val tags = OrbJSON.strList(m.raw, "tags")
            val hist = m.rows("history")
            if (hist.isNotEmpty()) {
                OrbReadCache.saveRowsMemoryOnly("mission_msgs_${m.id}", hist)
            }
            val projTag = tags.firstOrNull { it.startsWith("project:") }?.removePrefix("project:")
            val proj = OrbMissionTree.effectiveProject(m, fallback = projTag).lowercase().trim()
            if (proj.isNotEmpty()) {
                byProject.getOrPut(proj) { mutableListOf() }.add(m)
            }
        }
        for ((proj, rows) in byProject) {
            OrbReadCache.seedProjectRows(proj, rows, fresh)
        }
    }

    private fun loadCachedSnapshots() {
        if (isDemoMode) return
        val p = OrbJSON.dictList(OrbDisk.read("projects")).map { OrbRow(it) }
        val m = OrbMissionTree.filterMobile(OrbJSON.dictList(OrbDisk.read("missions")).map { OrbRow(it) })
        val h = OrbJSON.dictList(OrbDisk.read("hermes_sessions")).map { OrbRow(it) }
        val w = OrbJSON.dictList(OrbDisk.read("workspaces")).map { OrbRow(it) }
        val b = OrbJSON.dictList(OrbDisk.read("backends")).map { OrbRow(it) }
        val bm = OrbJSON.dict(OrbDisk.read("backend_models")) ?: emptyMap()
        val r = OrbJSON.dictList(OrbDisk.read("repositories")).map { OrbRow(it) }
        val pr = OrbJSON.dictList(OrbDisk.read("providers")).map { OrbRow(it) }
        val n = OrbJSON.dictList(OrbDisk.read("nodes")).map { OrbRow(it) }
        if (isDemoMode) return
        seedMissionAndProjectCaches(m)
        _projects.value = p
        _missions.value = m
        _hermesSessions.value = h
        _workspaces.value = w
        _backends.value = b
        _backendModels.value = bm
        _repositories.value = r
        _providers.value = pr
        _nodes.value = n
        if (p.isNotEmpty() || m.isNotEmpty() || h.isNotEmpty()) {
            _hasLoadedSuccessfully.value = true
            _isLoading.value = false
        }
        OrbReadCache.prewarmRecentConversations(m)
    }

    /** "host:port" of the HTTP proxy the system routes [base] through, or null for direct. */
    private fun systemProxyFor(base: String): String? = try {
        java.net.ProxySelector.getDefault()?.select(java.net.URI(base))
            ?.firstOrNull { it.type() != java.net.Proxy.Type.DIRECT }
            ?.address()?.let { it as? java.net.InetSocketAddress }
            ?.let { "${it.hostString}:${it.port}" }
    } catch (_: Exception) {
        null
    }

    /** GET /api/health on the default server without credentials; true when it answers. */
    private fun probeDefaultServer(): Boolean {
        if (isDemoMode) return false
        return try {
            val req = okhttp3.Request.Builder().url("${OrbConnection.DEFAULT_BASE_URL}/api/health").get().build()
            httpClient.newCall(req).execute().use { it.code in 200..499 }
        } catch (t: Throwable) {
            OrbLog.w(OrbLog.Category.Network, "default server probe failed", t)
            false
        }
    }

    /** Switch to [OrbConnection.DEFAULT_BASE_URL], reusing a token saved for it, then refresh. */
    suspend fun useDefaultServer() {
        if (isDemoMode) return
        val base = OrbConnection.DEFAULT_BASE_URL
        val saved = OrbKeychain.read(KEYCHAIN_SERVICE, base) ?: prefs.getString("$TOKEN_FALLBACK_KEY.$base", null)
        configureSession(base, saved, null)
        refreshAll()
    }

    private fun persistSession() {
        if (isDemoMode) return
        val cleanBase = _baseURL.value.trim().trimEnd('/')
        val cleanToken = _token.value?.trim()?.takeIf { it.isNotEmpty() }
        OrbDisk.setAccountScope(cleanBase, cleanToken)
        prefs.edit().putString(BASE_URL_KEY, cleanBase).apply()
        if (cleanToken != null && _sessionExpired.value) {
            _sessionExpired.value = false
            prefs.edit().remove("$SESSION_EXPIRED_KEY.$cleanBase").apply()
        }
        if (cleanBase.isNotEmpty()) {
            OrbKeychain.write(KEYCHAIN_SERVICE, cleanBase, cleanToken)
            if (cleanToken == null) {
                prefs.edit().remove("$TOKEN_FALLBACK_KEY.$cleanBase").apply()
            } else {
                prefs.edit().putString("$TOKEN_FALLBACK_KEY.$cleanBase", cleanToken).apply()
            }
        }
    }

    val isConfigured: Boolean
        get() = _baseURL.value.trim().isNotEmpty()

    private val _isForeground = MutableStateFlow(false)
    val isForeground: StateFlow<Boolean> = _isForeground.asStateFlow()

    private val quietRefreshMutex = Mutex()
    @Volatile private var lastMissionsDiskWriteAtMs: Long = 0L
    @Volatile private var dirtyMissionsSnapshot: Pair<List<OrbRow>, List<OrbRow>>? = null
    @Volatile private var missionDeltaScope: String = ""
    @Volatile private var missionDeltaCursor: String? = null
    @Volatile private var missionDeltaPolls: Int = 0
    @Volatile private var missionDeltaLastFullAtMs: Long = 0L
    @Volatile private var missionDeltaCache: List<OrbRow> = emptyList()

    private fun resetMissionDeltaState() {
        missionDeltaScope = ""
        missionDeltaCursor = null
        missionDeltaPolls = 0
        missionDeltaLastFullAtMs = 0L
        missionDeltaCache = emptyList()
        closeSyncHub()
    }

    private fun advanceMissionDeltaCursor(rows: List<OrbRow>) {
        var maxEpoch = OrbJSON.dateEpochMs(missionDeltaCursor) ?: 0L
        for (row in rows) {
            val epoch = OrbJSON.dateEpochMs(row.str("updated_at", "created_at")) ?: 0L
            if (epoch > maxEpoch) maxEpoch = epoch
            val metaEpoch = OrbJSON.dateEpochMs(row.str("metadata_updated_at")) ?: 0L
            if (metaEpoch > maxEpoch) maxEpoch = metaEpoch
        }
        if (maxEpoch > 0L) {
            missionDeltaCursor = Instant.ofEpochMilli(maxOf(0L, maxEpoch - 2_000L)).toString()
        }
    }

    private suspend fun syncRecentMissions(limit: Int = 100, forceFull: Boolean = false): List<OrbRow> {
        val currentScope = "$accountKey|$limit"
        val now = System.currentTimeMillis()
        val needFull = forceFull ||
            missionDeltaScope != currentScope ||
            missionDeltaCursor == null ||
            missionDeltaCache.isEmpty() ||
            missionDeltaPolls >= 20 ||
            (now - missionDeltaLastFullAtMs) >= 600_000L

        if (needFull) {
            val full = fetchRows("/api/control/missions?limit=$limit&all=true", null)
            missionDeltaScope = currentScope
            missionDeltaCache = full
            missionDeltaPolls = 0
            missionDeltaLastFullAtMs = now
            missionDeltaCursor = null
            advanceMissionDeltaCursor(full)
            return full
        }

        val cursor = missionDeltaCursor.orEmpty()
        val delta = fetchRows("/api/control/missions?all=true&updated_since=${encodeComponent(cursor)}", null)
        missionDeltaPolls += 1
        if (delta.isNotEmpty()) {
            val byId = LinkedHashMap<String, OrbRow>()
            for (existing in missionDeltaCache) byId[existing.id] = existing
            for (updated in delta) {
                OrbMissionTree.observe(updated)
                byId[updated.id] = updated
            }
            val merged = byId.values.sortedByDescending {
                OrbJSON.dateEpochMs(it.str("updated_at", "created_at")) ?: 0L
            }.take(limit)
            missionDeltaCache = merged
            advanceMissionDeltaCursor(delta)
        }
        return missionDeltaCache
    }

    fun onForeground() {
        val wasBackground = !_isForeground.value
        _isForeground.value = true
        if (isDemoMode) return
        if (wasBackground) renewSessionIfDue()
        if (wasBackground && isConfigured && !_isLoading.value) {
            scope.launch { refreshMissionsQuietly() }
        }
    }

    /** Reconciles an authoritative single-mission update into in-memory and project caches immediately. */
    fun upsertMissionInMemory(updated: OrbRow) {
        if (updated.id.isEmpty()) return
        OrbReadCache.noteMissionMutation(updated.id)
        val current = _missions.value
        if (current.any { it.id == updated.id }) {
            _missions.value = current.map { if (it.id == updated.id) updated else it }
        } else if (OrbSideSystem.isLocalMission(updated)) {
            _missions.value = listOf(updated) + current
        }
        val delta = missionDeltaCache
        if (delta.any { it.id == updated.id }) {
            missionDeltaCache = delta.map { if (it.id == updated.id) updated else it }
        }
        val proj = updated.str("project", "project_id")
        if (!proj.isNullOrEmpty()) {
            OrbReadCache.seedProjectRows(proj, listOf(updated), fresh = true)
        }
    }

    /** Removes a mission from in-memory and delta caches (e.g. after leaving a shared mission). */
    fun removeMissionInMemory(missionId: String) {
        if (missionId.isEmpty()) return
        OrbReadCache.noteMissionMutation(missionId)
        _missions.value = _missions.value.filterNot { it.id == missionId }
        missionDeltaCache = missionDeltaCache.filterNot { it.id == missionId }
    }

    fun onBackground() {
        _isForeground.value = false
        if (isDemoMode) return
        val snapshot = dirtyMissionsSnapshot
        if (snapshot != null) {
            dirtyMissionsSnapshot = null
            lastMissionsDiskWriteAtMs = System.currentTimeMillis()
            val account = OrbDisk.currentScope()
            scope.launch(Dispatchers.IO) {
                if (account == OrbDisk.currentScope()) {
                    OrbDisk.write("missions", snapshot.first.map { it.raw })
                    OrbDisk.write("projects", snapshot.second.map { it.raw })
                }
            }
        }
    }

    private fun startLiveRefreshLoop() {
        scope.launch {
            while (isActive) {
                val intervalMs = if (OrbPresentation.isConnected) 30_000L else 8_000L
                delay(intervalMs)
                if (isDemoMode || !_isForeground.value || !isConfigured || _isLoading.value || _sessionExpired.value) continue
                runCatching { sessionRefresher.renewIfDue() }
                refreshMissionsQuietly()
            }
        }
    }

    suspend fun refreshMissionsQuietly(forceDiskFlush: Boolean = false, forceFull: Boolean = false) {
        if (isDemoMode) return
        if (!quietRefreshMutex.tryLock()) return
        var liveRows: List<OrbRow> = emptyList()
        try {
            coroutineScope {
                val mDeferred = async { syncRecentMissions(limit = 100, forceFull = forceFull) }
                val pDeferred = async { fetchRows("/api/projects", "projects") }
                val m = OrbSideSystem.mergePersistedDirectLocalMissions(OrbMissionTree.filterMobile(mDeferred.await()))
                val p = pDeferred.await()
                _missions.value = m
                _projects.value = p
                _hasLoadedSuccessfully.value = true
                val now = System.currentTimeMillis()
                val shouldWriteDisk = forceDiskFlush || !_isForeground.value || (now - lastMissionsDiskWriteAtMs >= 30_000L)
                if (shouldWriteDisk) {
                    dirtyMissionsSnapshot = null
                    lastMissionsDiskWriteAtMs = now
                } else {
                    dirtyMissionsSnapshot = m to p
                }
                withContext(Dispatchers.IO) {
                    seedMissionAndProjectCaches(m, fresh = true)
                    if (shouldWriteDisk) {
                        OrbDisk.write("missions", m.map { it.raw })
                        OrbDisk.write("projects", p.map { it.raw })
                    }
                }
                liveRows = m.filter { OrbMissionTree.isLive(it) && it.str("backend")?.startsWith("cloud_") != true }.take(8)

            }
        } catch (t: Throwable) {
            if (t !is CancellationException) OrbLog.w(OrbLog.Category.Network, "quiet missions refresh failed", t)
            return
        } finally {
            quietRefreshMutex.unlock()
        }

        OrbWarmSyncCoordinator.noteLiveMissionIds(this, liveRows.map { it.id })
    }

    suspend fun refreshAll() {
        if (!isConfigured) return
        if (isDemoMode) {
            _isLoading.value = false
            _hasLoadedSuccessfully.value = true
            return
        }
        _isLoading.value = true
        _lastError.value = null
        _lastErrorLog.value = null

        coroutineScope {
            val meTask = async { runCatching { refreshCurrentUser() } }
            val pTask = async { orbTry(OrbLog.Category.Network, "/api/projects") { fetchRows("/api/projects", "projects") } }
            val mTask = async { orbTry(OrbLog.Category.Network, "/api/control/missions") { syncRecentMissions(limit = 100, forceFull = true) } }
            val wTask = async { orbTry(OrbLog.Category.Network, "/api/workspaces") { fetchRows("/api/workspaces", null) } }
            val bTask = async { orbTry(OrbLog.Category.Network, "/api/backends") { fetchRows("/api/backends", null) } }
            val bmTask = async { orbTry(OrbLog.Category.Network, "/api/providers/backend-models") { fetchDict("/api/providers/backend-models") } }
            val prTask = async { orbTry(OrbLog.Category.Network, "/api/ai/providers") { fetchRows("/api/ai/providers", "providers") } }
            val nTask = async { orbTry(OrbLog.Category.Network, "/api/remote-nodes") { fetchDict("/api/remote-nodes") } }
            val aTask = async { orbTry(OrbLog.Category.Network, "/api/system/hermes-assistant/status") { fetchDict("/api/system/hermes-assistant/status") } }

            meTask.await()
            val pResult = pTask.await()
            val mResult = mTask.await()
            var anyCoreSuccess = false

            pResult.onSuccess { p ->
                _projects.value = p
                anyCoreSuccess = true
                launch(Dispatchers.IO) { OrbDisk.write("projects", p.map { it.raw }) }
            }
            mResult.onSuccess { rawM ->
                val m = OrbSideSystem.mergePersistedDirectLocalMissions(OrbMissionTree.filterMobile(rawM))
                _missions.value = m
                anyCoreSuccess = true
                launch(Dispatchers.IO) {
                    seedMissionAndProjectCaches(m, fresh = true)
                    OrbDisk.write("missions", m.map { it.raw })
                    val liveRows = m.filter { OrbMissionTree.isLive(it) && it.str("backend")?.startsWith("cloud_") != true }.take(8)
                    OrbWarmSyncCoordinator.noteLiveMissionIds(this@OrbCore, liveRows.map { it.id })
                }
            }
            wTask.await().onSuccess { w ->
                _workspaces.value = w
                launch(Dispatchers.IO) { OrbDisk.write("workspaces", w.map { it.raw }) }
            }
            bTask.await().onSuccess { b ->
                _backends.value = b
                launch(Dispatchers.IO) { OrbDisk.write("backends", b.map { it.raw }) }
            }
            bmTask.await().onSuccess { bm ->
                val map = OrbJSON.dict(bm["backends"]) ?: bm
                _backendModels.value = map
                launch(Dispatchers.IO) { OrbDisk.write("backend_models", map) }
            }
            prTask.await().onSuccess { rows ->
                _providers.value = rows
                launch(Dispatchers.IO) { OrbDisk.write("providers", rows.map { it.raw }) }
            }
            nTask.await().onSuccess { nodesObj ->
                OrbJSON.dict(nodesObj["summary"])?.let { _fleetSummary.value = it }
                val rows = OrbJSON.dictList(nodesObj["nodes"]).map { OrbRow(it) }
                _nodes.value = rows
                launch(Dispatchers.IO) { OrbDisk.write("nodes", rows.map { it.raw }) }
            }
            aTask.await().onSuccess { status ->
                _assistantStatus.value = status
            }

            val projectsFailedWhileEmpty = pResult.isFailure && _projects.value.isEmpty()
            if (anyCoreSuccess && !projectsFailedWhileEmpty) {
                _lastRefreshAtMs.value = System.currentTimeMillis()
                _hasLoadedSuccessfully.value = true
                _lastError.value = null
                _lastErrorLog.value = null
                _connectionIssue.value = null
            } else {
                val err = pResult.exceptionOrNull() ?: mResult.exceptionOrNull()
                if (err != null) {
                    _lastError.value = err.message ?: "Request failed"
                    recordErrorLog("baseURL=${_baseURL.value}\nerror=${err.message}", "refresh failed: ${err.message}")
                    if (!anyCoreSuccess) {
                        val failedBase = _baseURL.value
                        val proxy = systemProxyFor(failedBase)
                        _connectionIssue.value = OrbConnection.issue(failedBase, err.message, defaultReachable = null, proxy = proxy)
                        if (OrbConnection.shouldProbeDefault(failedBase, err.message)) {
                            launch(Dispatchers.IO) {
                                val reachable = probeDefaultServer()
                                if (_baseURL.value == failedBase && _connectionIssue.value != null) {
                                    _connectionIssue.value = OrbConnection.issue(failedBase, err.message, reachable, proxy)
                                }
                            }
                        }
                    } else {
                        _connectionIssue.value = null
                    }
                }
            }
        }
        _isLoading.value = false
    }

    private val endpointCooldownUntilMs = ConcurrentHashMap<String, Long>()
    private val openBundleUnsupportedScopes = ConcurrentHashMap.newKeySet<String>()
    private val inFlightSinglePrefetches = ConcurrentHashMap.newKeySet<String>()
    private val prefetchScope = CoroutineScope(SupervisorJob() + Dispatchers.IO)

    private val latestBtw = ConcurrentHashMap<String, OrbDict>()
    private val revisions = ConcurrentHashMap<String, Pair<Long, Long>>()
    private val prefetchGate = kotlinx.coroutines.sync.Semaphore(2)
    private val presentationHeads = ConcurrentHashMap<String, Pair<Long, Long>>()

    fun validatedHead(id: String): Boolean {
        val key = "${OrbDisk.currentScope()}|$id"
        val head = presentationHeads[key] ?: return false
        if (!isMultiplexSyncHealthy || head != revisions[key] || OrbWarmSyncCoordinator.isDirty(this, id)) return false
        val rows = OrbReadCache.readMemoryRows("mission_events_$id")
        return rows.lastOrNull()?.sequenceLong() == head.first && OrbTranscriptLattice.coversThrough(rows, head.first)
    }

    fun activeBtw(parent: String): OrbDict? = latestBtw["${OrbDisk.currentScope()}|$parent"]
        ?: _missions.value.firstOrNull { it.id == parent }?.dict("active_btw")

    suspend fun fetchMissionOpenBundle(
        id: String,
        sinceSeq: Long? = null,
        limit: Int = 150,
        maxPayload: Int = 256,
        spineLimit: Int = 400
    ): OrbDict? {
        val base = _baseURL.value.trim().trimEnd('/')
        if (base.isEmpty()) return null
        val scopeKey = "$base|${transportEpoch.serverBuild.orEmpty()}"
        if (openBundleUnsupportedScopes.contains(scopeKey)) return null
        val cacheKey = "${OrbDisk.currentScope()}|$id"
        val revision = revisions[cacheKey]?.takeIf { it.first == sinceSeq }?.second
        val sinceParam = sinceSeq?.takeIf { it >= 0L }?.let { "&since_seq=$it" }.orEmpty() +
            revision?.let { "&known_revision=$it" }.orEmpty()
        val path = "/api/control/missions/${encodeComponent(id)}/open?limit=$limit&max_payload=$maxPayload&spine_limit=$spineLimit&recovery=1&include_history=false&tail_on_lag=1&tail_turns=8$sinceParam"
        return try {
            val raw = request(path)
            val dict = OrbJSON.dict(raw) ?: return null
            val proto = (dict["protocol"] as? Number)?.toInt()
            if (proto != 1) {
                openBundleUnsupportedScopes.add(scopeKey)
                null
            } else {
                val head = (dict["max_seq"] as? Number)?.toLong()
                val version = (dict["state_revision"] as? Number)?.toLong()
                if (head != null && version != null) revisions[cacheKey] = head to version
                if (dict.containsKey("active_btw")) latestBtw[cacheKey] = OrbJSON.dict(dict["active_btw"]) ?: emptyMap()
                dict
            }
        } catch (err: OrbError) {
            if (shouldBlacklistOpenBundle(err.status, err.message, err.body)) {
                openBundleUnsupportedScopes.add(scopeKey)
            }
            null
        } catch (ce: CancellationException) {
            throw ce
        } catch (_: Throwable) {
            null
        }
    }

    fun prefetchMissionSingle(missionId: String, isCloud: Boolean = false, speculative: Boolean = false) {
        if (missionId.isEmpty() || isCloud) return
        if (validatedHead(missionId)) return
        fun speculativeAllowed() = OrbBackgroundSyncMonitor.active && !OrbBackgroundSyncMonitor.state.dataSaver &&
            OrbBackgroundSyncMonitor.linkBudget.p2Cap > 0
        if (speculative && !speculativeAllowed()) return
        val account = OrbDisk.currentScope()
        val inflightKey = "$account|$missionId"
        if (!inFlightSinglePrefetches.add(inflightKey)) return
        prefetchScope.launch {
            var acquired = false
            try {
                if (speculative) {
                    prefetchGate.acquire()
                    acquired = true
                    val budget = OrbBackgroundSyncMonitor.linkBudget.p2Cap
                    if (!speculativeAllowed() || (budget == 1 && prefetchGate.availablePermits == 0)) return@launch
                }
                val clearEp = OrbReadCache.clearEpoch()
                val missionGenBefore = OrbReadCache.missionMutationGeneration(missionId)
                if (account != OrbDisk.currentScope()) return@launch
                val cached = OrbReadCache.loadRows("mission_events_$missionId")
                val response = fetchMissionOpenBundle(missionId, cached.lastOrNull()?.sequenceLong()) ?: return@launch
                val reset = response["reset"] == true
                val bundle = if (reset) {
                    revisions.remove(inflightKey)
                    presentationHeads.remove(inflightKey)
                    if (account != OrbDisk.currentScope() || clearEp != OrbReadCache.clearEpoch()) return@launch
                    fetchMissionOpenBundle(missionId)?.takeUnless { it["reset"] == true } ?: return@launch
                } else response
                if (bundle["unchanged"] == true) return@launch
                if (account != OrbDisk.currentScope() || clearEp != OrbReadCache.clearEpoch()) return@launch
                val spineRows = OrbTranscriptLattice.spine(bundle)
                val tailRows = OrbJSON.dictList(bundle["events"]).map { OrbRow(it) }
                val spineHasMore = bundle["spine_has_more"] as? Boolean
                val isColdSpineTruncated =
                    OrbJSON.bool(bundle, "has_more") == true &&
                        (spineHasMore == true || (spineHasMore == null && spineRows.size >= 80))
                val combined = if (reset) {
                    if (!OrbReadCache.replaceResetTranscript(missionId, cached, spineRows + tailRows, account, clearEp, missionGenBefore)) return@launch
                    OrbWarmSyncCoordinator.resetCursor(this@OrbCore, missionId)
                    OrbReadCache.readMemoryRows("mission_events_$missionId")
                } else OrbReadCache.reconcilePrefetchedEvents(
                    "mission_events_$missionId",
                    spineRows + tailRows,
                    account,
                    clearEp
                )
                val histSource = combined.ifEmpty { spineRows + tailRows }
                val histCandidates = histSource.filter {
                    (it.str("event_type", "type") ?: "") in OrbConversationHistory.eventTypes
                }
                histCandidates.takeLast(4).forEach { row ->
                    row.str("content")?.let { OrbMdCache.parse(cleanRichText(it)) }
                }
                if (!reset && !isColdSpineTruncated && histCandidates.isNotEmpty()) {
                    OrbReadCache.reconcilePrefetchedHistory(
                        "mission_msgs_$missionId",
                        histCandidates,
                        account,
                        clearEp
                    )
                }
                OrbJSON.dict(bundle["mission"])?.let { detail ->
                    withContext(Dispatchers.Main) {
                        if (account == OrbDisk.currentScope() &&
                            clearEp == OrbReadCache.clearEpoch() &&
                            missionGenBefore == OrbReadCache.missionMutationGeneration(missionId)
                        ) {
                            val existingRow = _missions.value.firstOrNull { it.id == missionId }
                                ?: missionDeltaCache.firstOrNull { it.id == missionId }
                            val fetchedMs = OrbJSON.dateEpochMs(OrbJSON.str(detail, "updated_at"))
                            val existingMs = OrbJSON.dateEpochMs(existingRow?.str("updated_at"))
                            if (fetchedMs == null || existingMs == null || fetchedMs >= existingMs) {
                                upsertMissionInMemory(OrbRow(missionId, detail))
                            }
                        }
                    }
                }
            } finally {
                if (acquired) prefetchGate.release()
                inFlightSinglePrefetches.remove(inflightKey)
            }
        }
    }

    private fun orderedCandidateEndpoints(primary: String): List<String> {
        val candidates = OrbConnection.candidateEndpoints(primary)
        if (candidates.size <= 1) return candidates
        val now = System.currentTimeMillis()
        val healthy = mutableListOf<String>()
        val cooling = mutableListOf<String>()
        for (url in candidates) {
            if ((endpointCooldownUntilMs[url] ?: 0L) > now) cooling.add(url) else healthy.add(url)
        }
        return healthy + cooling
    }

    fun makeURL(path: String, explicitBase: String? = null): String {
        val base = (explicitBase ?: _baseURL.value).trim().trimEnd('/')
        if (base.isEmpty()) throw OrbError("No server URL configured")
        val normalized = if (path.startsWith("/")) path else "/$path"
        return "$base$normalized"
    }

    suspend fun request(
        path: String,
        method: String = "GET",
        body: Any? = null,
        headers: Map<String, String> = emptyMap(),
        allowAuthRetry: Boolean = true,
        /** Exact JSON text to send (device-signed requests hash these bytes). */
        rawBody: String? = null,
        explicitBaseURL: String? = null,
        explicitToken: String? = null,
        /** Re-post a follow-up while Core restarts (`OrbSendRetry`); off for the inner attempts. */
        retryWhileRestarting: Boolean = true,
        /** Optional owner check, also applied to renewal and transport retries on IO threads. */
        stillCurrent: (() -> Boolean)? = null,
        /** False for background reconciliation probes whose handled non-2xx responses must not overwrite user error banners. */
        recordError: Boolean = true
    ): Any? = withContext(Dispatchers.IO) {
        fun checkOwner() {
            if (stillCurrent != null && (!isActive || !stillCurrent())) throw OrbRequestSuperseded()
        }
        checkOwner()
        val activeDemo = demoBundle
        if (activeDemo != null) {
            val parsedBody = body ?: rawBody?.let { OrbJSON.parse(it) }
            return@withContext activeDemo.route(method, path, parsedBody)
        }
        val upperMethod = method.uppercase()
        val effectiveHeaders = LinkedHashMap<String, String>(headers)
        if (effectiveHeaders.keys.none { it.equals("Idempotency-Key", ignoreCase = true) } &&
            OrbConnection.shouldAttachIdempotencyKey(upperMethod, path)
        ) {
            effectiveHeaders["Idempotency-Key"] = UUID.randomUUID().toString()
        }
        // Every attempt carries the same body and Idempotency-Key, so Core answers a repeat with the first receipt.
        if (retryWhileRestarting && upperMethod == "POST" && path == "/api/control/message") {
            return@withContext OrbSendRetry.untilCoreAnswers(onRestarting = { _coreRestarting.value = it }) {
                request(path, method, body, effectiveHeaders, allowAuthRetry, rawBody, explicitBaseURL, explicitToken,
                    retryWhileRestarting = false, stillCurrent = stillCurrent)
            }
        }
        val hasIdemKey = effectiveHeaders.entries.any {
            it.key.equals("Idempotency-Key", ignoreCase = true) && it.value.isNotBlank()
        }
        val signInClient = httpClient.forGooglePlanStart(upperMethod, path)
        val idempotent = upperMethod == "GET" || upperMethod == "HEAD" || (hasIdemKey && signInClient == null)
        val primaryBase = (explicitBaseURL ?: _baseURL.value).trim().trimEnd('/')
        if (primaryBase.isEmpty()) throw OrbError("No server URL configured")
        val candidates = if (idempotent) orderedCandidateEndpoints(primaryBase) else listOf(primaryBase)

        val sameAccount = explicitToken == null || sessionIdentity(explicitToken) == sessionIdentity(_token.value)
        if (allowAuthRetry && sameAccount && explicitBaseURL.let { it == null || it.trim().trimEnd('/') == _baseURL.value.trim().trimEnd('/') } &&
            OrbSessionPolicy.renewsOn401(path)
        ) {
            sessionRefresher.renewIfDue()
        }
        val cleanToken = liveBearer(explicitToken)
        val requestBody = when {
            rawBody != null -> rawBody.toRequestBody("application/json; charset=utf-8".toMediaType())
            body != null -> {
                val jsonText = OrbJSON.stringify(body)
                jsonText.toRequestBody("application/json; charset=utf-8".toMediaType())
            }
            upperMethod in setOf("POST", "PUT", "PATCH") -> {
                "".toRequestBody("application/json; charset=utf-8".toMediaType())
            }
            else -> null
        }

        // A 503 with Retry-After: 0 can be retried inside one OkHttp Call.
        // Check the owner at the network boundary, not just once per Call.
        val baseClient = signInClient ?: httpClient
        val client = if (stillCurrent == null) baseClient else baseClient.newBuilder()
            .addNetworkInterceptor { chain ->
                checkOwner()
                chain.proceed(chain.request())
            }.build()
        var code = 599
        var bytes = ByteArray(0)
        var lastIoError: IOException? = null
        outer@ for ((idx, base) in candidates.withIndex()) {
            val isLastCandidate = idx + 1 == candidates.size
            val maxAttempts = if (idempotent) 2 else 1
            for (attempt in 0 until maxAttempts) {
                checkOwner()
                val url = makeURL(path, explicitBase = base)
                val reqBuilder = Request.Builder().url(url).header("Accept", "application/json")
                if (cleanToken != null) {
                    reqBuilder.header("Authorization", "Bearer $cleanToken")
                }
                for ((k, v) in effectiveHeaders) {
                    reqBuilder.header(k, v)
                }
                reqBuilder.method(upperMethod, requestBody)
                val startedNs = System.nanoTime()
                try {
                    val response = client.newCall(reqBuilder.build()).execute()
                    code = response.code
                    bytes = response.body?.bytes() ?: ByteArray(0)
                    response.close()
                    val elapsedMs = (System.nanoTime() - startedNs) / 1_000_000L
                    if (elapsedMs >= 1_500L) {
                        OrbPerfMonitor.recordSlowRequest(upperMethod, path, elapsedMs, bytes.size)
                    }
                    lastIoError = null
                    // A completed mutation must still reach its original journal.
                    // A stale read or refusal must not advance it or renew a session.
                    if (code !in 200..299 || upperMethod == "GET" || upperMethod == "HEAD") checkOwner()
                    if (idempotent && OrbConnection.isFastRetryableStatus(code)) {
                        if (attempt + 1 < maxAttempts) {
                            delay(250L)
                            continue
                        }
                        if (!isLastCandidate) {
                            endpointCooldownUntilMs[base] = System.currentTimeMillis() + 20_000L
                            continue@outer
                        }
                    }
                    if (code < 500) endpointCooldownUntilMs.remove(base)
                    break@outer
                } catch (io: IOException) {
                    if (io is OrbRequestSuperseded) throw io
                    checkOwner()
                    lastIoError = io
                    if (!idempotent) throw io
                    if (attempt + 1 < maxAttempts) {
                        delay(250L)
                        continue
                    }
                    if (!isLastCandidate) {
                        endpointCooldownUntilMs[base] = System.currentTimeMillis() + 20_000L
                    }
                }
            }
        }
        if (lastIoError != null) throw lastIoError

        val sameConnectionForRetry =
            (explicitBaseURL == null || _baseURL.value.trim().trimEnd('/') == primaryBase) &&
                (explicitToken == null || sessionIdentity(_token.value) == sessionIdentity(explicitToken))
        if (code == 401 && allowAuthRetry && sameConnectionForRetry && OrbSessionPolicy.renewsOn401(path)) {
            if (sessionRefresher.recover(path, cleanToken) is OrbRenewal.Renewed) {
                return@withContext request(
                    path = path,
                    method = method,
                    body = body,
                    headers = effectiveHeaders,
                    allowAuthRetry = false,
                    rawBody = rawBody,
                    explicitBaseURL = explicitBaseURL,
                    retryWhileRestarting = false,
                    stillCurrent = stillCurrent,
                    recordError = recordError
                )
            }
        }

        if (code !in 200..299) {
            val raw = bytes.decodeToString()
            val parsed = OrbJSON.dict(OrbJSON.parse(bytes))
            val message = OrbJSON.str(parsed, "error", "message", "detail")
                ?: if (raw.isEmpty()) "HTTP $code" else OrbSendRetry.plainErrorDetail(code, raw).take(240)
            val logEntry = "$method $path -> HTTP $code\n${raw.take(2000)}"
            if (recordError && !isExpectedBackgroundInboxConflict(method, path, code)) {
                recordErrorLog(logEntry, "$method $path -> HTTP $code")
            }
            throw OrbError(message, status = code, body = raw, remoteLog = logEntry)
        }
        if (path.substringBefore('?') == "/api/health") {
            val parsed = OrbJSON.dict(OrbJSON.parse(bytes))
            transportEpoch.noteServerBuild(OrbJSON.str(parsed, "version"), System.currentTimeMillis())
        }
        if (bytes.isEmpty()) return@withContext emptyMap<String, Any?>()
        OrbJSON.parse(bytes) ?: emptyMap<String, Any?>()
    }

    /** [explicitToken] when it belongs to another account; otherwise the live (possibly renewed) bearer. */
    private fun liveBearer(explicitToken: String?): String? {
        val live = _token.value
        val chosen = if (explicitToken == null || sessionIdentity(explicitToken) == sessionIdentity(live)) live else explicitToken
        return chosen?.trim()?.takeIf { it.isNotEmpty() }
    }

    private fun refreshCredentialAccount(baseURL: String, token: String?): String =
        "${baseURL.trim().trimEnd('/')}|${sessionIdentity(token)}"

    private fun readRefreshCredential(baseURL: String, token: String?): String? {
        if (baseURL.isBlank() || token.isNullOrBlank()) return null
        return OrbKeychain.read(REFRESH_SERVICE, refreshCredentialAccount(baseURL, token))?.trim()?.takeIf { it.isNotEmpty() }
    }

    private fun writeRefreshCredential(baseURL: String, token: String?, credential: String?) {
        if (baseURL.isBlank() || token.isNullOrBlank()) return
        OrbKeychain.write(REFRESH_SERVICE, refreshCredentialAccount(baseURL, token), credential)
    }

    /** One JSON exchange with Core's auth endpoints (refresh, logout, session check, legacy login). */
    private suspend fun sendAuthRequest(
        method: String,
        baseURL: String,
        path: String,
        body: Map<String, Any?>?,
        bearer: String?,
    ): Pair<Int, ByteArray> = withContext(Dispatchers.IO) {
        val activeDemo = demoBundle
        if (activeDemo != null) {
            return@withContext 200 to OrbJSON.stringify(activeDemo.route(method, path, body)).toByteArray(Charsets.UTF_8)
        }
        val builder = Request.Builder().url(makeURL(path, explicitBase = baseURL)).header("Accept", "application/json")
        if (!bearer.isNullOrBlank()) builder.header("Authorization", "Bearer $bearer")
        val requestBody = if (method.uppercase() == "GET") null
        else OrbJSON.stringify(body ?: emptyMap<String, Any?>()).toRequestBody("application/json; charset=utf-8".toMediaType())
        builder.method(method.uppercase(), requestBody)
        httpClient.newCall(builder.build()).execute().use { resp ->
            resp.code to (resp.body?.bytes() ?: ByteArray(0))
        }
    }

    /**
     * Stores the credentials of a login, refresh or change-password response for the current
     * endpoint. Same user: swaps the bearer only (no cache, flow or stream reset). A refresh
     * credential replaces the saved password, which is then no longer needed.
     */
    fun adoptAuthResponse(response: OrbDict?): Boolean {
        val grant = OrbAuthGrant.from(response) ?: return false
        return adoptGrant(_baseURL.value.trim().trimEnd('/'), grant)
    }

    private fun adoptGrant(baseURL: String, grant: OrbAuthGrant): Boolean {
        if (isDemoMode) return false
        val cleanBase = baseURL.trim().trimEnd('/')
        if (cleanBase.isEmpty() || _baseURL.value.trim().trimEnd('/') != cleanBase) return false
        writeRefreshCredential(cleanBase, grant.token, grant.refreshToken)
        if (grant.refreshToken != null) OrbKeychain.write(CREDENTIALS_SERVICE, cleanBase, null)
        _token.value = grant.token
        persistSession()
        return true
    }

    /**
     * Core refused to renew: drop the token and the refresh credential, keep the URL and the
     * username for the sign-in form, and show "Session expired — sign in again".
     */
    private fun expireSession(baseURL: String) {
        if (isDemoMode) return
        val cleanBase = baseURL.trim().trimEnd('/')
        if (cleanBase.isEmpty() || _baseURL.value.trim().trimEnd('/') != cleanBase) return
        OrbLog.w(OrbLog.Category.Auth, "session expired: Core refused renewal")
        writeRefreshCredential(cleanBase, _token.value, null)
        OrbKeychain.write(CREDENTIALS_SERVICE, cleanBase, null)
        prefs.edit().putBoolean("$SESSION_EXPIRED_KEY.$cleanBase", true).apply()
        _token.value = null
        _sessionExpired.value = true
        persistSession()
    }

    /** Legacy renewal for Cores that issue no refresh credential: re-login with the saved password. */
    private suspend fun renewSessionFromSavedCredentials(cleanBase: String): OrbRenewal = withContext(Dispatchers.IO) {
        if (cleanBase.isEmpty()) return@withContext OrbRenewal.Unavailable
        val password = OrbKeychain.read(CREDENTIALS_SERVICE, cleanBase)?.trim()?.takeIf { it.isNotEmpty() }
            ?: return@withContext OrbRenewal.Unavailable
        val savedUser = prefs.getString("orb.username.$cleanBase", null)?.trim()?.takeIf { it.isNotEmpty() }
        try {
            val loginMap = LinkedHashMap<String, Any?>().apply {
                put("password", password)
                if (savedUser != null) put("username", savedUser)
                put("client", "android")
            }
            val (code, bytes) = sendAuthRequest("POST", cleanBase, "/api/auth/login", loginMap, null)
            when {
                code == 401 -> OrbRenewal.Expired
                code !in 200..299 -> OrbRenewal.Transient
                else -> {
                    val grant = OrbAuthGrant.from(OrbJSON.dict(OrbJSON.parse(bytes)))
                    if (grant != null && adoptGrant(cleanBase, grant)) OrbRenewal.Renewed(grant.token) else OrbRenewal.Transient
                }
            }
        } catch (ce: CancellationException) {
            throw ce
        } catch (t: Throwable) {
            OrbLog.w(OrbLog.Category.Auth, "session renewal failed", t)
            OrbRenewal.Transient
        }
    }

    suspend fun requestBytes(
        path: String,
        method: String = "GET",
        headers: Map<String, String> = emptyMap(),
        rawBytes: ByteArray? = null,
        contentType: String? = null,
        allowAuthRetry: Boolean = true,
        explicitBaseURL: String? = null,
        explicitToken: String? = null,
        recordError: Boolean = true
    ): ByteArray = withContext(Dispatchers.IO) {
        val activeDemo = demoBundle
        if (activeDemo != null) {
            return@withContext OrbJSON.stringify(activeDemo.route(method, path, null)).toByteArray(Charsets.UTF_8)
        }
        val upperMethod = method.uppercase()
        val targetBase = (explicitBaseURL ?: _baseURL.value).trim().trimEnd('/')
        val url = makeURL(path, explicitBase = targetBase)
        if (allowAuthRetry && targetBase == _baseURL.value.trim().trimEnd('/') &&
            (explicitToken == null || sessionIdentity(explicitToken) == sessionIdentity(_token.value))
        ) {
            sessionRefresher.renewIfDue()
        }
        val cleanToken = liveBearer(explicitToken)
        val reqBody = rawBytes?.toRequestBody((contentType ?: "application/octet-stream").toMediaType())
        val reqBuilder = Request.Builder().url(url)
        if (cleanToken != null) {
            reqBuilder.header("Authorization", "Bearer $cleanToken")
        }
        for ((k, v) in headers) {
            reqBuilder.header(k, v)
        }
        reqBuilder.method(upperMethod, reqBody)
        val resp = httpClient.newCall(reqBuilder.build()).execute()
        val code = resp.code
        val bytes = resp.body?.bytes() ?: ByteArray(0)
        resp.close()
        val sameConnectionForRetry =
            (explicitBaseURL == null || _baseURL.value.trim().trimEnd('/') == targetBase) &&
                (explicitToken == null || sessionIdentity(_token.value) == sessionIdentity(explicitToken))
        if (code == 401 && allowAuthRetry && sameConnectionForRetry && sessionRefresher.recover(path, cleanToken) is OrbRenewal.Renewed) {
            return@withContext requestBytes(
                path = path,
                method = method,
                headers = headers,
                rawBytes = rawBytes,
                contentType = contentType,
                allowAuthRetry = false,
                explicitBaseURL = explicitBaseURL,
                recordError = recordError
            )
        }
        if (code !in 200..299) {
            val raw = bytes.decodeToString()
            val parsed = OrbJSON.dict(OrbJSON.parse(bytes))
            val message = OrbJSON.str(parsed, "error", "message", "detail")
                ?: if (raw.isEmpty()) "HTTP $code" else OrbSendRetry.plainErrorDetail(code, raw).take(240)
            val logEntry = "$method $path -> HTTP $code\n${raw.take(2000)}"
            if (recordError && !isExpectedBackgroundInboxConflict(method, path, code)) {
                recordErrorLog(logEntry, "$method $path -> HTTP $code")
            }
            throw OrbError(message, status = code, body = raw.take(2000), remoteLog = logEntry)
        }
        bytes
    }

    suspend fun fetchDict(path: String): OrbDict {
        val res = request(path)
        return OrbJSON.dict(res) ?: emptyMap()
    }

    private suspend fun fetchAncestor(id: String): OrbRow? {
        OrbMissionTree.cachedAncestor(id)?.let { return it }
        return try {
            val raw = fetchDict("/api/control/missions/${encodeComponent(id)}?include_history=false")
            if (raw.isEmpty()) return null
            val row = OrbRow(raw, id)
            val hist = row.rows("history")
            if (hist.isNotEmpty()) {
                OrbReadCache.saveRowsMemoryOnly("mission_msgs_${row.id}", hist)
            }
            OrbMissionTree.storeAncestor(row)
            row
        } catch (e: CancellationException) {
            throw e
        } catch (e: OrbError) {
            if (e.status == 404) {
                OrbMissionTree.markGone(id)
                null
            } else {
                OrbMissionTree.cachedAncestor(id, allowStale = true)
            }
        } catch (_: Throwable) {
            OrbMissionTree.cachedAncestor(id, allowStale = true)
        }
    }

    /** Core budgets unfinished work per folder. Archive browsing still pages full history. */
    suspend fun projectMissions(projectSlug: String, includeArchived: Boolean = false): List<OrbRow> = coroutineScope {
        val encoded = encodeComponent(projectSlug)
        val history = ArrayList<OrbRow>()
        if (includeArchived) {
            var offset = 0
            while (true) {
                val page = fetchRows("/api/control/missions?project=$encoded&all=true&limit=100&offset=$offset", null)
                val existingIds = history.mapTo(mutableSetOf()) { it.id }
                history.addAll(page)
                if (page.size < 100 || page.none { it.id !in existingIds }) break
                offset += page.size
            }
        } else {
            history.addAll(fetchRows("/api/control/missions?project=$encoded&limit=200&sidebar=true", null))
        }

        val (pageRows, _) = OrbMissionTree.projectPageRows(history, emptyList())
        val merged = pageRows.sortedByDescending {
            OrbJSON.dateEpochMs(it.str("updated_at", "created_at")) ?: 0L
        }
        val ownIds = merged.mapTo(mutableSetOf()) { it.id }
        val withParents = OrbMissionTree.withAncestors(merged) { fetchAncestor(it) }
        val scoped = OrbMissionTree.filterToProjectScope(withParents, projectSlug = projectSlug, ownIds = ownIds)
        OrbMissionTree.mergePendingStagedRows(OrbMissionTree.filterMobile(scoped), projectSlug = projectSlug)
    }

    /** Reconciles in-memory mission lists, delta cache, and per-project read caches after optimistic or authoritative placement changes. */
    fun applyPlacementCommit(
        accepted: List<OrbPlacementCommitItem>,
        extraRows: Collection<OrbRow> = emptyList()
    ) {
        if (accepted.isEmpty()) return
        val byId = accepted.associateBy { it.missionId }
        val fallbackRows = LinkedHashMap<String, OrbRow>()
        for (r in extraRows) fallbackRows[r.id] = r
        for (r in _missions.value) fallbackRows.putIfAbsent(r.id, r)
        for (r in missionDeltaCache) fallbackRows.putIfAbsent(r.id, r)

        if (_missions.value.any { it.id in byId }) {
            _missions.value = _missions.value.map { row ->
                val item = byId[row.id] ?: return@map row
                OrbReadCache.patchRowPlacement(row, item)
            }
        }
        if (missionDeltaCache.any { it.id in byId }) {
            missionDeltaCache = missionDeltaCache.map { row ->
                val item = byId[row.id] ?: return@map row
                OrbReadCache.patchRowPlacement(row, item)
            }
        }
        val persistToDisk = accepted.none { it.isPreview }
        OrbReadCache.applyPlacementCommit(accepted, fallbackRows, persistToDisk = persistToDisk)
        _placementVersion.value = _placementVersion.value + 1L
    }

    /** Batch-moves root missions (and their full family subtrees on Core) atomically via `POST /api/control/missions/move`. */
    suspend fun moveMissions(
        ids: List<String>,
        project: String?,
        folder: String = "",
        approvalPolicy: String = "check",
        clientOpId: Int = 0
    ): List<OrbPlacementCommitItem> {
        val cleanFolder = OrbMissionTree.normalizeFolder(folder)
        val body = LinkedHashMap<String, Any?>().apply {
            put("mission_ids", ids)
            put("folder", cleanFolder)
            put("approval_policy", approvalPolicy)
            if (!project.isNullOrBlank()) put("project", project.trim())
            if (clientOpId > 0) {
                put("client_op_id", clientOpId)
                put("client_id", OrbMissionTree.localClientId)
            }
        }
        val response = try {
            request("/api/control/missions/move", method = "POST", body = body)
        } catch (t: Throwable) {
            OrbApprovalTransferConfirmationException.parse(t)?.let { throw it }
            throw t
        }
        val root = OrbJSON.dict(response)
        val rawMoves = OrbJSON.dictList(root?.get("moved")).ifEmpty { OrbJSON.dictList(root?.get("moves")) }
        val rawRespOpId = (root?.get("client_op_id") as? Number)?.toInt() ?: clientOpId
        val respClientId = (root?.get("client_id") as? String)?.takeIf { it.isNotEmpty() } ?: OrbMissionTree.localClientId
        val respOpId = OrbMissionTree.resolveLocalAckOpId(rawRespOpId, respClientId)
        val items = rawMoves.mapNotNull { m ->
            val mid = OrbJSON.str(m, "mission_id", "id") ?: return@mapNotNull null
            val proj = OrbJSON.str(m, "project")?.takeIf { it.isNotEmpty() } ?: project?.trim()?.takeIf { it.isNotEmpty() }
            val fld = OrbMissionTree.normalizeFolder((m["folder"] as? String) ?: cleanFolder)
            val rev = OrbMissionTree.versionNumber(m["placement_revision"]) ?: 0L
            OrbPlacementCommitItem(missionId = mid, project = proj, folder = fld, placementRevision = rev)
        }
        val accepted = OrbMissionTree.commitAuthoritativePlacements(items, ackOpId = respOpId)
        applyPlacementCommit(accepted)
        return accepted
    }

    /** Reconciles `moved_missions` returned by `POST /api/projects/:slug/file/transfer` folder rename/move cascades. */
    fun applyTransferMovedMissions(response: Any?, fallbackProject: String) {
        val root = OrbJSON.dict(response) ?: return
        val rawMoved = OrbJSON.dictList(root["moved_missions"])
        if (rawMoved.isEmpty()) return
        val items = rawMoved.mapNotNull { m ->
            val mid = OrbJSON.str(m, "mission_id", "id") ?: return@mapNotNull null
            val proj = OrbJSON.str(m, "project")?.takeIf { it.isNotEmpty() } ?: fallbackProject
            val fld = OrbMissionTree.normalizeFolder(m["folder"] as? String)
            val rev = OrbMissionTree.versionNumber(m["placement_revision"]) ?: 0L
            OrbPlacementCommitItem(missionId = mid, project = proj, folder = fld, placementRevision = rev)
        }
        val accepted = OrbMissionTree.commitAuthoritativePlacements(items, ackOpId = 0)
        applyPlacementCommit(accepted)
    }

    /** Commits incoming `mission_placement_changed` WS/SSE payloads into `OrbMissionTree`, caches, and UI state. */
    fun applyIncomingPlacementEvent(rawEvent: Any?): List<OrbPlacementCommitItem> {
        val accepted = OrbMissionTree.commitIncomingPlacementEvent(rawEvent)
        if (accepted.isNotEmpty()) {
            applyPlacementCommit(accepted)
        }
        return accepted
    }

    suspend fun fetchRows(path: String, key: String?): List<OrbRow> {
        val value = request(path)
        if (key != null) {
            val dict = OrbJSON.dict(value)
            if (dict != null) {
                return OrbJSON.dictList(dict[key]).map { OrbRow(it) }
            }
        }
        val list = OrbJSON.dictList(value)
        if (list.isNotEmpty()) {
            return list.map { OrbRow(it) }
        }
        val dict = OrbJSON.dict(value)
        if (dict != null) {
            for (candidate in listOf("items", "missions", "projects", "sessions", "workspaces", "backends", "repos", "nodes", "events", "messages", "files", "entries")) {
                val items = OrbJSON.dictList(dict[candidate])
                if (items.isNotEmpty()) {
                    return items.map { OrbRow(it) }
                }
            }
        }
        return emptyList()
    }

    internal data class SyncStreamSub(
        val id: String,
        val missionId: String?,
        val kindFilter: String?,
        @Volatile var sinceSeq: Long?,
        val request: Request,
        val onEvent: (eventType: String?, data: String) -> Unit,
        val onClosed: (Throwable?) -> Unit,
        val fallbackFactory: (Long?) -> Unit,
        val onWsReady: () -> Unit = {},
        @Volatile var delegateSource: EventSource? = null,
        @Volatile var reprobeJob: Job? = null,
        @Volatile var currentHub: ControlSyncHub? = null,
        @Volatile var cancelled: Boolean = false
    )

    internal class TransportEpochState(
        var failThreshold: Int = DEFAULT_FAIL_THRESHOLD,
        var cooldownDurationMs: Long = DEFAULT_COOLDOWN_MS
    ) {
        data class ConnectEval(val allowWebSocket: Boolean, val sinceSeq: Long?)
        data class FailureEval(val fallbackToSse: Boolean, val sinceSeq: Long?)

        private val lock = Any()
        var mode: Int = MODE_WS_ACTIVE
            private set
        var everReady: Boolean = false
            private set
        var stickyUnsupported: Boolean = false
            private set
        var endpointClass: Int = 3
            private set
        var normalizedBaseURL: String = ""
            private set
        var serverBuild: String? = null
            private set
        var failureStreak: Int = 0
            private set
        var cooldownUntilMs: Long = 0L
            private set
        private var retryAtMs = 0L
        private var retryDelayMs = 2_000L

        private fun resetRetry() {
            retryAtMs = 0L
            retryDelayMs = 2_000L
        }

        fun reconnectDelayMs(nowMs: Long = System.currentTimeMillis()): Long = synchronized(lock) {
            maxOf(0L, retryAtMs - nowMs, reprobeDelayMs(nowMs) ?: 0L)
        }

        fun applyEndpoint(url: String, nowMs: Long, sinceSeq: Long? = null): Long? = synchronized(lock) {
            val clean = OrbConnection.normalize(url)
            val newClass = classifyEndpoint(clean)
            if (normalizedBaseURL.isEmpty()) {
                normalizedBaseURL = clean
                endpointClass = newClass
                return sinceSeq
            }
            if (clean == normalizedBaseURL) return sinceSeq
            resetRetry()
            val prevClass = endpointClass
            normalizedBaseURL = clean
            endpointClass = newClass
            serverBuild = null
            val event = if (newClass != prevClass) EVENT_COOLDOWN_CHECK else EVENT_SERVER_BUILD_CHANGED
            val (hasSeq, seq32) = packSinceSeq(sinceSeq)
            val verdict = OrbKernel.transportEpochStep(
                mode = mode,
                eventKind = event,
                everReady = everReady,
                stickyUnsupported = stickyUnsupported,
                endpointClass = newClass,
                prevEndpointClass = prevClass,
                hasSinceSeq = hasSeq,
                failureStreak = failureStreak,
                failThreshold = failThreshold,
                httpStatus = 0,
                sinceSeq32 = seq32,
                nowMs = nowMs.coerceAtLeast(0L),
                cooldownUntilMs = cooldownUntilMs
            )
            applyVerdictLocked(verdict)
            cooldownUntilMs = 0L
            everReady = false
            return unpackSinceSeq(verdict, sinceSeq)
        }

        fun noteServerBuild(build: String?, nowMs: Long, sinceSeq: Long? = null): Long? = synchronized(lock) {
            val clean = build?.trim()?.takeIf { it.isNotEmpty() } ?: return sinceSeq
            if (serverBuild == null) {
                serverBuild = clean
                return sinceSeq
            }
            if (serverBuild == clean) return sinceSeq
            resetRetry()
            serverBuild = clean
            val (hasSeq, seq32) = packSinceSeq(sinceSeq)
            val verdict = OrbKernel.transportEpochStep(
                mode = mode,
                eventKind = EVENT_SERVER_BUILD_CHANGED,
                everReady = everReady,
                stickyUnsupported = stickyUnsupported,
                endpointClass = endpointClass,
                prevEndpointClass = endpointClass,
                hasSinceSeq = hasSeq,
                failureStreak = failureStreak,
                failThreshold = failThreshold,
                httpStatus = 0,
                sinceSeq32 = seq32,
                nowMs = nowMs.coerceAtLeast(0L),
                cooldownUntilMs = cooldownUntilMs
            )
            applyVerdictLocked(verdict)
            cooldownUntilMs = 0L
            return unpackSinceSeq(verdict, sinceSeq)
        }

        fun noteWsReady(nowMs: Long) = synchronized(lock) {
            resetRetry()
            val verdict = OrbKernel.transportEpochStep(
                mode = mode,
                eventKind = EVENT_WS_READY,
                everReady = true,
                stickyUnsupported = stickyUnsupported,
                endpointClass = endpointClass,
                prevEndpointClass = endpointClass,
                hasSinceSeq = false,
                failureStreak = failureStreak,
                failThreshold = failThreshold,
                httpStatus = 0,
                sinceSeq32 = 0,
                nowMs = nowMs.coerceAtLeast(0L),
                cooldownUntilMs = cooldownUntilMs
            )
            everReady = true
            applyVerdictLocked(verdict)
            cooldownUntilMs = 0L
        }

        fun noteWsFailure(httpStatus: Int?, nowMs: Long, sinceSeq: Long? = null): FailureEval = synchronized(lock) {
            val safeNow = nowMs.coerceAtLeast(0L)
            retryAtMs = safeNow + retryDelayMs
            retryDelayMs = minOf(30_000L, retryDelayMs * 2)
            val (hasSeq, seq32) = packSinceSeq(sinceSeq)
            val event = if (httpStatus != null) EVENT_HTTP_STATUS_FAILURE else EVENT_TRANSIENT_WS_FAILURE
            val normalizedStatus = if (isPermanentUnsupportedHttpStatus(httpStatus)) 404 else (httpStatus ?: 0).coerceAtLeast(0)
            val verdict = OrbKernel.transportEpochStep(
                mode = mode,
                eventKind = event,
                everReady = everReady,
                stickyUnsupported = stickyUnsupported,
                endpointClass = endpointClass,
                prevEndpointClass = endpointClass,
                hasSinceSeq = hasSeq,
                failureStreak = failureStreak,
                failThreshold = failThreshold,
                httpStatus = normalizedStatus,
                sinceSeq32 = seq32,
                nowMs = safeNow,
                cooldownUntilMs = cooldownUntilMs
            )
            applyVerdictLocked(verdict)
            if (verdict.fallbackActiveNext && !verdict.stickyUnsupportedNext) {
                cooldownUntilMs = safeNow + cooldownDurationMs
            } else if (verdict.stickyUnsupportedNext) {
                cooldownUntilMs = Long.MAX_VALUE
            }
            FailureEval(verdict.fallbackActiveNext, unpackSinceSeq(verdict, sinceSeq))
        }

        fun reprobeDelayMs(nowMs: Long): Long? = synchronized(lock) {
            if (mode != MODE_SSE_FALLBACK || stickyUnsupported) return null
            val safeNow = nowMs.coerceAtLeast(0L)
            if (cooldownUntilMs > safeNow) cooldownUntilMs - safeNow else 0L
        }

        fun evaluateForConnect(url: String, nowMs: Long, sinceSeq: Long? = null): ConnectEval = synchronized(lock) {
            val syncedSeq = applyEndpoint(url, nowMs, sinceSeq)
            if (mode != MODE_SSE_FALLBACK) {
                return ConnectEval(allowWebSocket = true, sinceSeq = syncedSeq)
            }
            val (hasSeq, seq32) = packSinceSeq(syncedSeq)
            val verdict = OrbKernel.transportEpochStep(
                mode = mode,
                eventKind = EVENT_COOLDOWN_CHECK,
                everReady = everReady,
                stickyUnsupported = stickyUnsupported,
                endpointClass = endpointClass,
                prevEndpointClass = endpointClass,
                hasSinceSeq = hasSeq,
                failureStreak = failureStreak,
                failThreshold = failThreshold,
                httpStatus = 0,
                sinceSeq32 = seq32,
                nowMs = nowMs.coerceAtLeast(0L),
                cooldownUntilMs = cooldownUntilMs
            )
            applyVerdictLocked(verdict)
            ConnectEval(allowWebSocket = !verdict.fallbackActiveNext, sinceSeq = unpackSinceSeq(verdict, syncedSeq))
        }

        private fun applyVerdictLocked(verdict: OrbKernel.TransportEpochVerdict) {
            if (!verdict.admitted) return
            mode = verdict.nextMode
            stickyUnsupported = verdict.stickyUnsupportedNext
            failureStreak = verdict.nextFailureStreak
        }

        companion object {
            const val MODE_WS_ACTIVE = 0
            const val MODE_SSE_FALLBACK = 1
            const val MODE_WS_REPROBE = 2

            const val EVENT_WS_READY = 0
            const val EVENT_TRANSIENT_WS_FAILURE = 1
            const val EVENT_HTTP_STATUS_FAILURE = 2
            const val EVENT_COOLDOWN_CHECK = 3
            const val EVENT_SERVER_BUILD_CHANGED = 4

            const val DEFAULT_FAIL_THRESHOLD = 3
            const val DEFAULT_COOLDOWN_MS = 30_000L

            fun isPermanentUnsupportedHttpStatus(status: Int?): Boolean =
                status == 404 || status == 405 || status == 501 || status == 426

            fun classifyEndpoint(url: String): Int {
                val lower = OrbConnection.normalize(url).lowercase()
                return when (lower) {
                    OrbConnection.CLOUDFLARE_EDGE_BASE_URL -> 0
                    OrbConnection.ORBCORE_BASE_URL -> 1
                    OrbConnection.KNOWN_DIRECT_BASE_URL -> 2
                    else -> 3
                }
            }

            private fun packSinceSeq(sinceSeq: Long?): Pair<Boolean, Int> {
                if (sinceSeq == null || sinceSeq < 0L) return false to 0
                val clamped = if (sinceSeq > 0xFFFF_FFFFL) 0xFFFF_FFFFL else sinceSeq
                return true to clamped.toInt()
            }

            private fun unpackSinceSeq(verdict: OrbKernel.TransportEpochVerdict, original: Long?): Long? {
                if (!verdict.hasPreservedSinceSeq) return null
                if (original != null && original > 0xFFFF_FFFFL) return original
                return verdict.preservedSinceSeq32
            }
        }
    }

    internal inner class ControlSyncHub(
        val hubScope: String,
        private val candidates: List<String>,
        private val token: String
    ) {
        private val lock = Any()
        private val subs = LinkedHashMap<String, SyncStreamSub>()
        private val subscribedMissions = HashSet<String>()
        private var presentationSent: Boolean? = null
        @Volatile var opened = false
        @Volatile var closed = false
        private var candidateIndex = 0
        private var ws: WebSocket? = null
        private var pingJob: Job? = null

        init {
            connectCandidate()
        }

        private fun toWsUrl(base: String): String {
            val trimmed = base.trim().trimEnd('/')
            return when {
                trimmed.startsWith("https://", ignoreCase = true) -> "wss://${trimmed.substring(8)}/api/control/sync"
                trimmed.startsWith("http://", ignoreCase = true) -> "ws://${trimmed.substring(7)}/api/control/sync"
                else -> "$trimmed/api/control/sync"
            }
        }

        private fun connectCandidate() {
            if (closed || candidates.isEmpty()) {
                fallbackOrCloseAll(IOException("No sync candidates"), null)
                return
            }
            val base = candidates[candidateIndex % candidates.size]
            val budget = OrbBackgroundSyncMonitor.linkBudget
            val connectClient = sseHttpClient.newBuilder()
                .connectTimeout(maxOf(6_000L, budget.connectDeadlineMs.toLong()), java.util.concurrent.TimeUnit.MILLISECONDS)
                .build()
            val req = Request.Builder()
                .url(toWsUrl(base))
                .header("Sec-WebSocket-Protocol", "orb-sync.v1")
                .header("Authorization", "Bearer $token")
                .build()
            synchronized(lock) {
                subscribedMissions.clear()
                presentationSent = null
            }
            var awaitingPongSinceMs: Long? = null
            ws = connectClient.newWebSocket(req, object : WebSocketListener() {
                override fun onOpen(webSocket: WebSocket, response: Response) {
                    if (closed) {
                        webSocket.close(1000, null)
                        return
                    }
                    presentationHeads.clear()
                    opened = true
                    transportEpoch.noteWsReady(System.currentTimeMillis())
                    val readySnapshot = synchronized(lock) { subs.values.toList() }
                    for (sub in readySnapshot) {
                        sub.onWsReady()
                    }
                    syncSubscriptions()
                    webSocket.send(OrbJSON.stringify(mapOf("op" to "ping", "ts" to System.currentTimeMillis())))
                    pingJob?.cancel()
                    pingJob = scope.launch(Dispatchers.IO) {
                        while (isActive && !closed) {
                            delay(10_000L)
                            if (!closed && opened) {
                                val nowMs = System.currentTimeMillis()
                                val pongDeadlineMs = OrbBackgroundSyncMonitor.linkBudget.pongDeadlineMs.toLong()
                                val waitingSince = awaitingPongSinceMs
                                if (waitingSince != null && nowMs - waitingSince >= pongDeadlineMs) {
                                    webSocket.cancel()
                                    break
                                }
                                if (waitingSince == null) {
                                    awaitingPongSinceMs = nowMs
                                }
                                webSocket.send(OrbJSON.stringify(mapOf("op" to "ping", "ts" to nowMs)))
                            }
                        }
                    }
                }

                override fun onMessage(webSocket: WebSocket, text: String) {
                    if (closed || text.isEmpty()) return
                    awaitingPongSinceMs = null
                    val parsed = OrbJSON.dict(OrbJSON.parse(text)) ?: return
                    val eventType = OrbJSON.str(parsed, "type") ?: return
                    if (eventType == "pong") {
                        val ts = (parsed["ts"] as? Number)?.toLong()
                        if (ts != null) {
                            val rtt = (System.currentTimeMillis() - ts).toInt()
                            if (rtt in 0..120_000) {
                                OrbBackgroundSyncMonitor.notePingRtt(rtt)
                            }
                        }
                        return
                    }
                    if (eventType in setOf("sync_ready", "heartbeat", "subscribed", "unsubscribed")) return
                    if (eventType == "stream_lagged") {
                        val targetMid = OrbJSON.str(parsed, "mission_id")?.trim()
                        if (targetMid.isNullOrEmpty()) {
                            OrbBackgroundSyncMonitor.noteStreamLagged()
                        }
                    }
                    val snapshot = synchronized(lock) { subs.values.toList() }
                    if (eventType == "mission_presentation") {
                        val id = OrbJSON.str(parsed, "mission_id")
                        val head = (parsed["max_seq"] as? Number)?.toLong()
                        val revision = (parsed["state_revision"] as? Number)?.toLong()
                        if (id != null && activeSyncHub === this@ControlSyncHub) {
                            val key = "${OrbDisk.currentScope()}|$id"
                            if (head != null && revision != null) presentationHeads[key] = head to revision
                            else presentationHeads.remove(key)
                            if (parsed.containsKey("active_btw")) latestBtw[key] = OrbJSON.dict(parsed["active_btw"]) ?: emptyMap()
                        }
                        for (sub in snapshot) {
                            if (sub.kindFilter == "presentation") sub.onEvent(eventType, text)
                        }
                        return
                    }
                    if (eventType == "inbox_answer_push") {
                        OrbWarmSyncCoordinator.ingestInboxAnswerPush(this@OrbCore, parsed)
                        return
                    }
                    if (eventType == "mission_placement_changed") {
                        applyIncomingPlacementEvent(parsed)
                        for (sub in snapshot) {
                            if (sub.kindFilter == "presentation" || sub.missionId != null || sub.kindFilter == null) {
                                sub.onEvent(eventType, text)
                            }
                        }
                        return
                    }
                    if (eventType == "fido_sign_request") {
                        for (sub in snapshot) {
                            if (sub.kindFilter == "fido" || sub.missionId != null) sub.onEvent(eventType, text)
                        }
                        return
                    }
                    val targetMid = OrbJSON.str(parsed, "mission_id")
                    for (sub in snapshot) {
                        if (sub.missionId != null) {
                            if (targetMid == null || targetMid == sub.missionId) {
                                sub.onEvent(eventType, text)
                            }
                        } else if (sub.kindFilter == null) {
                            sub.onEvent(eventType, text)
                        }
                    }
                }

                override fun onClosed(webSocket: WebSocket, code: Int, reason: String) {
                    handleDisconnect(null, null)
                }

                override fun onFailure(webSocket: WebSocket, t: Throwable, response: Response?) {
                    handleDisconnect(t, response?.code)
                }
            })
        }

        private fun handleDisconnect(err: Throwable?, httpStatus: Int?) {
            pingJob?.cancel()
            pingJob = null
            if (closed) return
            val permHttpStatus = TransportEpochState.isPermanentUnsupportedHttpStatus(httpStatus)
            if (!opened && !permHttpStatus && candidateIndex + 1 < candidates.size) {
                candidateIndex += 1
                connectCandidate()
                return
            }
            fallbackOrCloseAll(err, httpStatus)
        }

        private fun fallbackOrCloseAll(err: Throwable?, httpStatus: Int?) {
            val wasOpened = opened
            val remaining: List<SyncStreamSub>
            synchronized(lock) {
                if (closed) return
                closed = true
                remaining = subs.values.toList()
                subs.clear()
            }
            ws?.cancel()
            ws = null
            if (activeSyncHub === this) activeSyncHub = null
            val failureEval = transportEpoch.noteWsFailure(httpStatus, System.currentTimeMillis())
            if (wasOpened) {
                OrbBackgroundSyncMonitor.noteUnexpectedDisconnect()
            }
            if (failureEval.fallbackToSse) {
                for (sub in remaining) {
                    if (sub.currentHub === this) sub.currentHub = null
                    val curSeq = sub.sinceSeq
                    val preserved = transportEpoch.evaluateForConnect(
                        _baseURL.value,
                        System.currentTimeMillis(),
                        curSeq
                    ).sinceSeq ?: curSeq
                    sub.fallbackFactory(preserved)
                }
            } else {
                for (sub in remaining) {
                    if (sub.currentHub === this) sub.currentHub = null
                    sub.reprobeJob?.cancel()
                    sub.reprobeJob = null
                    val oldDelegate = sub.delegateSource
                    sub.delegateSource = null
                    oldDelegate?.cancel()
                    sub.onClosed(err ?: IOException("Control sync WebSocket disconnected"))
                }
            }
        }

        private fun sendJson(payload: Map<String, Any?>) {
            val socket = ws ?: return
            if (!opened || closed) return
            socket.send(OrbJSON.stringify(payload))
        }

        private fun syncSubscriptions() {
            if (!opened || closed) return
            val commands = mutableListOf<Map<String, Any?>>()
            synchronized(lock) {
                val wantPres = subs.values.any { it.kindFilter == "presentation" }
                if (presentationSent != wantPres) {
                    presentationSent = wantPres
                    commands.add(mapOf("op" to "set_presentation", "enabled" to wantPres))
                }
                val wantedMissions = LinkedHashMap<String, Long?>()
                for (sub in subs.values) {
                    val mid = sub.missionId ?: continue
                    val seq = sub.sinceSeq
                    if (!wantedMissions.containsKey(mid)) {
                        wantedMissions[mid] = seq
                    } else {
                        val prev = wantedMissions[mid]
                        wantedMissions[mid] = if (prev != null && seq != null) minOf(prev, seq) else null
                    }
                }
                val toRemove = subscribedMissions.filter { it !in wantedMissions }
                for (mid in toRemove) {
                    subscribedMissions.remove(mid)
                    commands.add(mapOf("op" to "unsubscribe", "mission_id" to mid))
                }
                for ((mid, seq) in wantedMissions) {
                    if (subscribedMissions.add(mid)) {
                        val cmd = LinkedHashMap<String, Any?>()
                        cmd["op"] = "subscribe"
                        cmd["mission_id"] = mid
                        cmd["max_payload"] = 256
                        cmd["delta_mode"] = "incremental"
                        if (seq != null) cmd["since_seq"] = seq
                        commands.add(cmd)
                    }
                }
            }
            for (cmd in commands) sendJson(cmd)
        }

        fun register(sub: SyncStreamSub) {
            var alreadyOpened = false
            val useFallback = synchronized(lock) {
                if (closed || sub.cancelled) true else {
                    sub.currentHub = this
                    subs[sub.id] = sub
                    alreadyOpened = opened
                    false
                }
            }
            if (sub.cancelled) return
            if (useFallback) {
                sub.fallbackFactory(sub.sinceSeq)
                return
            }
            if (alreadyOpened) {
                sub.onWsReady()
            }
            syncSubscriptions()
        }

        fun unregister(id: String) {
            val removed: SyncStreamSub?
            val emptyNow: Boolean
            synchronized(lock) {
                removed = subs.remove(id)
                if (removed?.currentHub === this) removed.currentHub = null
                emptyNow = subs.isEmpty()
            }
            removed?.reprobeJob?.cancel()
            removed?.reprobeJob = null
            removed?.delegateSource?.cancel()
            if (emptyNow) {
                close()
            } else {
                syncSubscriptions()
            }
        }

        fun close() {
            val toNotify: List<SyncStreamSub>
            synchronized(lock) {
                if (closed) return
                closed = true
                toNotify = subs.values.toList()
                subs.clear()
            }
            pingJob?.cancel()
            pingJob = null
            ws?.close(1000, null)
            ws = null
            if (activeSyncHub === this) activeSyncHub = null
            drainSyncSubscribersOnHubClose(this, toNotify)
        }
    }

    @Volatile private var activeSyncHub: ControlSyncHub? = null
    internal val transportEpoch = TransportEpochState()

    val canUseMultiplexSync: Boolean
        get() {
            val cleanToken = _token.value?.trim()
            val primaryBase = _baseURL.value.trim()
            if (cleanToken.isNullOrEmpty() || primaryBase.isEmpty()) return false
            return transportEpoch.evaluateForConnect(primaryBase, System.currentTimeMillis()).allowWebSocket
        }

    val isMultiplexSyncHealthy: Boolean
        get() {
            val cleanToken = _token.value?.trim()?.takeIf { it.isNotEmpty() } ?: return false
            val primaryBase = _baseURL.value.trim().trimEnd('/').takeIf { it.isNotEmpty() } ?: return false
            val hub = activeSyncHub ?: return false
            return !hub.closed && hub.opened && hub.hubScope == "$primaryBase|$cleanToken"
        }

    private fun closeSyncHub() {
        activeSyncHub?.close()
        activeSyncHub = null
    }

    private fun parseControlStreamQuery(path: String): Triple<String?, String?, Long?>? {
        if (!path.startsWith("/api/control/stream")) return null
        val qIdx = path.indexOf('?')
        if (qIdx < 0) return Triple(null, null, null)
        var missionId: String? = null
        var profile: String? = null
        var kinds: String? = null
        var sinceSeq: Long? = null
        for (part in path.substring(qIdx + 1).split('&')) {
            val eq = part.indexOf('=')
            if (eq <= 0) continue
            val k = part.substring(0, eq)
            val v = java.net.URLDecoder.decode(part.substring(eq + 1), Charsets.UTF_8.name())
            when (k) {
                "mission" -> missionId = v.takeIf { it.isNotEmpty() }
                "profile" -> profile = v
                "kinds" -> kinds = v
                "since_seq" -> sinceSeq = v.toLongOrNull()
            }
        }
        val kindFilter = when {
            missionId != null -> null
            profile == "presentation" || kinds == "mission_presentation" -> "presentation"
            kinds == "fido" -> "fido"
            else -> return null
        }
        return Triple(missionId, kindFilter, sinceSeq)
    }

    private fun rewriteControlStreamSinceSeq(path: String, sinceSeq: Long?): String {
        if (sinceSeq == null || !path.startsWith("/api/control/stream")) return path
        val qIdx = path.indexOf('?')
        if (qIdx < 0) return "$path?since_seq=$sinceSeq"
        val base = path.substring(0, qIdx)
        val kept = path.substring(qIdx + 1)
            .split('&')
            .filter { it.isNotEmpty() && !it.startsWith("since_seq=") }
            .toMutableList()
        kept.add("since_seq=$sinceSeq")
        return "$base?${kept.joinToString("&")}"
    }

    fun openSync(
        path: String,
        onEvent: (eventType: String?, data: String) -> Unit,
        onClosed: (Throwable?) -> Unit = {},
        allowSse: Boolean = false
    ): EventSource {
        if (isDemoMode || (!allowSse && (_token.value.isNullOrBlank() || _baseURL.value.isBlank()))) {
            val dummyReq = Request.Builder().url("${OrbDemoFixtures.DEMO_BASE_URL}/api/control/stream").build()
            return object : EventSource {
                override fun request(): Request = dummyReq
                override fun cancel() = Unit
            }
        }
        val cleanToken = _token.value?.trim()?.takeIf { it.isNotEmpty() }
        val primaryBase = _baseURL.value.trim().trimEnd('/')
        val queryInfo = if (cleanToken != null && primaryBase.isNotEmpty()) {
            parseControlStreamQuery(path)
        } else {
            null
        }
        val connectEval = if (queryInfo != null && cleanToken != null) {
            transportEpoch.evaluateForConnect(primaryBase, System.currentTimeMillis(), queryInfo.third)
        } else {
            null
        }
        if (queryInfo != null && cleanToken != null && connectEval != null) {
            val (missionId, kindFilter, _) = queryInfo
            val effectiveSinceSeq = connectEval.sinceSeq
            val scopeKey = "$primaryBase|$cleanToken"
            val subId = UUID.randomUUID().toString()
            val placeholderReq = Request.Builder().url(makeURL(rewriteControlStreamSinceSeq(path, effectiveSinceSeq))).build()

            fun getOrCreateSyncHub(): ControlSyncHub = synchronized(this) {
                val cur = activeSyncHub
                if (cur != null && !cur.closed && cur.hubScope == scopeKey) {
                    cur
                } else {
                    cur?.close()
                    ControlSyncHub(scopeKey, orderedCandidateEndpoints(primaryBase), cleanToken).also {
                        activeSyncHub = it
                    }
                }
            }

            lateinit var sub: SyncStreamSub
            val observedOnEvent: (String?, String) -> Unit = { type, data ->
                if (!sub.cancelled) {
                    val parsed = OrbJSON.dict(OrbJSON.parse(data))
                    if (parsed != null) {
                        val obsSeq = ((parsed["sequence"] as? Number)?.toLong()?.takeIf { it >= 0L })

                        if (obsSeq != null) {
                            val curSeq = sub.sinceSeq
                            if (obsSeq > (curSeq ?: 0L)) sub.sinceSeq = obsSeq
                        }
                    }
                    onEvent(type, data)
                }
            }

            fun scheduleSubReprobe() {
                sub.reprobeJob?.cancel()
                sub.reprobeJob = null
                if (sub.cancelled) return
                sub.reprobeJob = scope.launch(Dispatchers.IO) {
                    while (isActive && !sub.cancelled) {
                        val curToken = _token.value?.trim()?.takeIf { it.isNotEmpty() }
                        val curBase = _baseURL.value.trim().trimEnd('/')
                        if (curToken == null || curBase.isEmpty() || "$curBase|$curToken" != scopeKey) return@launch
                        val delayMs = transportEpoch.reconnectDelayMs()
                        if (delayMs > 0L || transportEpoch.stickyUnsupported) {
                            delay(if (delayMs > 0L) delayMs else 2_000L)
                            continue
                        }
                        if (!isActive || sub.cancelled) return@launch
                        val curSeq = sub.sinceSeq
                        val eval = transportEpoch.evaluateForConnect(curBase, System.currentTimeMillis(), curSeq)
                        if (eval.sinceSeq != null) sub.sinceSeq = eval.sinceSeq
                        if (eval.allowWebSocket && !sub.cancelled) {
                            sub.reprobeJob = null
                            getOrCreateSyncHub().register(sub)
                            return@launch
                        }
                    }
                }
            }

            fun attachSseFallback(preservedSeq: Long?) {
                if (sub.cancelled) return
                if (preservedSeq != null) {
                    val curSeq = sub.sinceSeq
                    if (curSeq == null || preservedSeq > curSeq) sub.sinceSeq = preservedSeq
                }
                if (sub.delegateSource == null) {
                    lateinit var rawSource: EventSource
                    rawSource = openRawSSE(
                        rewriteControlStreamSinceSeq(path, sub.sinceSeq),
                        observedOnEvent,
                        onClosed = { t ->
                            if (sub.delegateSource === rawSource && !sub.cancelled) {
                                sub.delegateSource = null
                                sub.reprobeJob?.cancel()
                                sub.reprobeJob = null
                                sub.currentHub?.unregister(subId)
                                onClosed(t)
                            }
                        }
                    )
                    if (sub.cancelled) {
                        rawSource.cancel()
                        return
                    }
                    sub.delegateSource = rawSource
                }
                scheduleSubReprobe()
            }

            sub = SyncStreamSub(
                id = subId,
                missionId = missionId,
                kindFilter = kindFilter,
                sinceSeq = effectiveSinceSeq,
                request = placeholderReq,
                onEvent = observedOnEvent,
                onClosed = onClosed,
                fallbackFactory = { preservedSeq ->
                    if (allowSse) attachSseFallback(preservedSeq) else onClosed(IOException("Sync disconnected"))
                },
                onWsReady = {
                    sub.reprobeJob?.cancel()
                    sub.reprobeJob = null
                    val oldDelegate = sub.delegateSource
                    sub.delegateSource = null
                    oldDelegate?.cancel()
                }
            )

            if (connectEval.allowWebSocket && transportEpoch.reconnectDelayMs() == 0L) {
                getOrCreateSyncHub().register(sub)
            } else if (allowSse) {
                attachSseFallback(effectiveSinceSeq)
            } else {
                scheduleSubReprobe()
            }

            return object : EventSource {
                override fun request(): Request = sub.delegateSource?.request() ?: placeholderReq
                override fun cancel() {
                    sub.cancelled = true
                    sub.reprobeJob?.cancel()
                    sub.reprobeJob = null
                    val oldDelegate = sub.delegateSource
                    sub.delegateSource = null
                    oldDelegate?.cancel()
                    sub.currentHub?.unregister(subId)
                    sub.currentHub = null
                }
            }
        }
        require(allowSse) { "Expected a multiplex subscription" }
        val ssePath = if (connectEval != null) rewriteControlStreamSinceSeq(path, connectEval.sinceSeq) else path
        return openRawSSE(ssePath, onEvent, onClosed)
    }

    private fun openRawSSE(
        path: String,
        onEvent: (eventType: String?, data: String) -> Unit,
        onClosed: (Throwable?) -> Unit = {}
    ): EventSource {
        val url = makeURL(path)
        val reqBuilder = Request.Builder()
            .url(url)
            .header("Accept", "text/event-stream")
            .header("Cache-Control", "no-cache")
        _token.value?.trim()?.takeIf { it.isNotEmpty() }?.let { t ->
            reqBuilder.header("Authorization", "Bearer $t")
        }
        return EventSources.createFactory(sseHttpClient).newEventSource(
            reqBuilder.build(),
            object : EventSourceListener() {
                override fun onEvent(
                    eventSource: EventSource,
                    id: String?,
                    type: String?,
                    data: String
                ) {
                    if (type == "mission_placement_changed") {
                        applyIncomingPlacementEvent(OrbJSON.parse(data))
                    }
                    onEvent(type, data)
                }

                override fun onClosed(eventSource: EventSource) {
                    onClosed(null)
                }

                override fun onFailure(
                    eventSource: EventSource,
                    t: Throwable?,
                    response: Response?
                ) {
                    onClosed(t)
                }
            }
        )
    }

    fun encodeComponent(value: String): String =
        URLEncoder.encode(value, Charsets.UTF_8.name()).replace("+", "%20")
}

/** Compact snapshots never own the full transcript or its pagination cursor. */
object OrbPresentation {
    private val recent = LinkedHashSet<String>()
    private val pending = LinkedHashSet<String>()
    @Volatile private var listChanged = false
    @Volatile var isConnected: Boolean = false
        private set
    private val revisions = LinkedHashMap<String, Long>()
    private val labels = androidx.compose.runtime.mutableStateMapOf<String, String>()
    @Synchronized fun activity(id: String): String? = labels["${OrbDisk.currentScope()}|$id"]
    private var rememberedScope = ""
    @Synchronized private fun ensureScope() {
        val current = OrbDisk.currentScope()
        if (current == rememberedScope) return
        rememberedScope = current
        recent.clear(); pending.clear(); labels.clear(); revisions.clear(); listChanged = false
    }
    @Synchronized fun remember(id: String) {
        ensureScope()
        recent.remove(id); recent.add(id)
        while (recent.size > 12) {
            val evicted = recent.first()
            recent.remove(evicted)
            labels.remove("$rememberedScope|$evicted")
        }
    }
    @Synchronized private fun changed(id: String?) {
        if (id == null) pending.addAll(recent) else if (id in recent) pending.add(id)
    }
    @Synchronized private fun batch(): List<String> = pending.take(3).also { pending.removeAll(it.toSet()) }
    fun history(snapshot: Map<String, Any?>): List<OrbRow> {
        return (OrbJSON.dictList(snapshot["spine"]) + OrbJSON.dictList(snapshot["events"])).mapNotNull { event ->
            val type = OrbJSON.str(event, "event_type")
            if ((OrbJSON.dict(event["metadata"])?.get("queued") as? Boolean) == true || (type != "assistant_message" && type != "assistant_message_canonical" && type != "user_message")) null
            else OrbRow("presentation:${event["sequence"] ?: event["id"]}", mapOf("role" to if (type == "user_message") "user" else "assistant", "content" to event["content"]))
        }
    }
    suspend fun load(id: String, core: OrbCore): List<OrbRow> {
        val account = OrbDisk.currentScope()
        val snapshot = core.fetchDict("/api/control/missions/${core.encodeComponent(id)}/open?limit=1&spine_limit=2&max_payload=256&include_history=false")
        if (account != OrbDisk.currentScope()) return emptyList()
        val rows = history(snapshot)
        synchronized(this) {
            if (account != OrbDisk.currentScope()) return emptyList()
            val key = "$account|$id"
            val revision = (snapshot["max_seq"] as? Number)?.toLong() ?: 0
            if ((revisions[key] ?: -1) >= revision) return OrbReadCache.readMemoryRows("presentation_$id")
            if (revisions.size >= 256) { revisions.clear(); labels.clear() }
            revisions[key] = revision
            labels[key] = ""
            OrbReadCache.saveRows("presentation_$id", rows)
        }
        return rows
    }
    suspend fun monitor(core: OrbCore) {
        if (!core.isConfigured || core.isDemoMode) return
        while (kotlinx.coroutines.currentCoroutineContext().isActive) {
            ensureScope()
            val account = OrbDisk.currentScope()
            val closed = java.util.concurrent.atomic.AtomicBoolean(false)
            val stream = core.openSync("/api/control/stream?profile=presentation&kinds=mission_presentation", onEvent = { type, data ->
                isConnected = true
                if (type == "status" || type == "stream_lagged") {
                    changed(null)
                    OrbWarmSyncCoordinator.notePresentationStreamDisrupted(core)
                }
                if (type == "mission_placement_changed") {
                    listChanged = true
                    return@openSync
                }
                if (type == "mission_presentation") {
                    val hint = OrbJSON.dict(OrbJSON.parse(data))
                    val id = OrbJSON.str(hint, "mission_id")
                    val kind = OrbJSON.str(hint, "kind")
                    if (!id.isNullOrEmpty()) {
                        OrbWarmSyncCoordinator.notePresentationHint(
                            core = core,
                            missionId = id,
                            kind = kind,
                            btwParentId = OrbJSON.str(hint, "btw_parent_id"),
                        )
                    }
                    if (kind == "mission_activity") {
                        synchronized(this) {
                            if (id in recent && account == OrbDisk.currentScope()) labels["$account|$id"] = OrbJSON.str(hint, "label")?.take(160) ?: ""
                        }
                    } else {
                        synchronized(this) { labels.remove("$account|$id") }
                        listChanged = true
                        if (id == null || !OrbWarmSyncCoordinator.isMissionWarmLive(core, id)) {
                            changed(id)
                        }
                    }
                }
            }, onClosed = {
                isConnected = false
                closed.set(true)
            })
            isConnected = true
            changed(null)
            try {
                while (kotlinx.coroutines.currentCoroutineContext().isActive && account == OrbDisk.currentScope() && !closed.get()) {
                    if (listChanged) { listChanged = false; core.refreshMissionsQuietly() }
                    for (id in batch()) {
                        try { load(id, core) } catch (e: Exception) { if (e is CancellationException) throw e }
                    }
                    delay(1000)
                }
            } finally {
                isConnected = false
                stream.cancel()
            }
            delay(core.transportEpoch.reconnectDelayMs().coerceAtLeast(2_000L))
        }
    }
}

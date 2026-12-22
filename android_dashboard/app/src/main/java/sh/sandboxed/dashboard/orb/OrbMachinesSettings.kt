package sh.sandboxed.dashboard.orb

import android.content.Intent
import android.net.Uri
import androidx.compose.foundation.background
import androidx.compose.foundation.border
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.PaddingValues
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.text.BasicTextField
import androidx.compose.foundation.text.KeyboardOptions
import androidx.compose.foundation.verticalScroll
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.automirrored.filled.ArrowBack
import androidx.compose.material.icons.filled.Add
import androidx.compose.material.icons.filled.ChevronRight
import androidx.compose.material.icons.filled.Cloud
import androidx.compose.material.icons.filled.Delete
import androidx.compose.material.icons.filled.Dns
import androidx.compose.material.icons.filled.Edit
import androidx.compose.material.icons.filled.Info
import androidx.compose.material.icons.filled.Key
import androidx.compose.material.icons.filled.Lock
import androidx.compose.material.icons.filled.Memory
import androidx.compose.material.icons.filled.Psychology
import androidx.compose.material.icons.filled.Mic
import androidx.compose.material.icons.filled.Check
import androidx.compose.material.icons.filled.Pause
import androidx.compose.material.icons.filled.Person
import androidx.compose.material.icons.filled.PlayArrow
import androidx.compose.material.icons.filled.Refresh
import androidx.compose.material.icons.filled.Storage
import androidx.compose.material.icons.filled.Terminal
import androidx.compose.material3.CircularProgressIndicator
import androidx.compose.material3.ExperimentalMaterial3Api
import androidx.compose.material3.HorizontalDivider
import androidx.compose.material3.Icon
import androidx.compose.material3.ModalBottomSheet
import androidx.compose.material3.Text
import androidx.compose.material3.pulltorefresh.PullToRefreshBox
import androidx.compose.material3.rememberModalBottomSheetState
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.collectAsState
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableIntStateOf
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberCoroutineScope
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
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
import androidx.compose.ui.text.input.KeyboardType
import androidx.compose.ui.text.input.PasswordVisualTransformation
import androidx.compose.ui.text.input.VisualTransformation
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.async
import kotlinx.coroutines.coroutineScope
import kotlinx.coroutines.delay
import kotlinx.coroutines.isActive
import kotlinx.coroutines.launch
import kotlin.math.roundToInt

@OptIn(ExperimentalMaterial3Api::class)
@Composable
fun OrbMachinesSettingsPage(
    core: OrbCore,
    onBack: () -> Unit
) {
    val scope = rememberCoroutineScope()
    val cachedNodes by core.nodes.collectAsState()
    val currentUser by core.currentUserFlow.collectAsState()
    val authMode by core.authModeFlow.collectAsState()
    val isAdmin = OrbCore.computeIsAdmin(authMode, currentUser)
    var nodes by remember(cachedNodes) { mutableStateOf(cachedNodes) }
    var expandedNodeIds by remember { mutableStateOf<Set<String>>(emptySet()) }
    var isRefreshing by remember { mutableStateOf(false) }
    var errorBanner by remember { mutableStateOf<String?>(null) }
    var busy by remember { mutableStateOf(false) }
    var computers by remember { mutableStateOf<List<OrbRow>>(emptyList()) }
    var computersReady by remember { mutableStateOf(false) }
    var managedReloadKey by remember { mutableIntStateOf(0) }
    var managedEnabled by remember { mutableStateOf(false) }
    var capacityDrafts by remember { mutableStateOf<Map<String, String>>(emptyMap()) }
    var savingCapacityNodeId by remember { mutableStateOf<String?>(null) }
    val fleetNodes = remember(nodes, managedEnabled, isAdmin) {
        val visibleNodes = if (isAdmin) nodes else nodes.filterNot { OrbManagedMachines.isAdminOnlyNode(it) }
        if (!managedEnabled) visibleNodes
        else visibleNodes.filterNot { node ->
            val nodeId = node.str("id", "name") ?: node.id
            OrbManagedMachines.isManagedNode(nodeId, OrbManagedMachines.nodeLabels(node))
        }
    }

    suspend fun loadMachines() = coroutineScope {
        managedReloadKey += 1
        // Computers are independent of the fleet: one failing never hides the other.
        val computersTask = async { runCatching { loadClientComputers(core) } }
        val remoteTask = async { runCatching { core.fetchDict("/api/remote-nodes") } }
        computersTask.await()
            .onFailure { if (it is CancellationException) throw it }
            .onSuccess {
                computers = it
                computersReady = true
            }
        remoteTask.await()
            .onSuccess { remoteObj ->
                nodes = OrbJSON.dictList(remoteObj["nodes"]).map { OrbRow(it) }
                errorBanner = null
            }
            .onFailure { e ->
                if (e is CancellationException) throw e
                errorBanner = "Fleet unavailable. ${e.message ?: ""}"
            }
    }

    val lifecycleOwner = LocalLifecycleOwner.current
    LaunchedEffect(lifecycleOwner) {
        lifecycleOwner.lifecycle.repeatOnLifecycle(Lifecycle.State.STARTED) {
            val showInitialSpinner = nodes.isEmpty() && computers.isEmpty()
            if (showInitialSpinner) isRefreshing = true
            try {
                loadMachines()
            } finally {
                if (showInitialSpinner) isRefreshing = false
            }
        }
    }

    fun toggleCordon(node: OrbRow) {
        if (busy) return
        busy = true
        val nodeId = node.str("id", "name") ?: node.id
        val cordoned = node.bool("cordoned", "paused") == true
        val action = if (cordoned) "uncordon" else "cordon"
        scope.launch {
            try {
                core.request("/api/nodes/${core.encodeComponent(nodeId)}/$action", method = "POST")
                loadMachines()
                core.refreshAll()
            } catch (e: Throwable) {
                errorBanner = e.message
            } finally {
                busy = false
            }
        }
    }

    fun saveNodeCapacity(nodeId: String, rawDraft: String) {
        if (busy) return
        val parsed = OrbNodeCapacity.parseDraft(rawDraft)
        if (parsed == null) {
            errorBanner = "Job slot limit must be an integer between 1 and 256."
            return
        }
        val prevNodes = nodes
        nodes = OrbNodeCapacity.applyOptimisticCapacity(nodes, nodeId, parsed)
        savingCapacityNodeId = nodeId
        busy = true
        errorBanner = null
        scope.launch {
            try {
                val resp = core.request(
                    path = "/api/nodes/${core.encodeComponent(nodeId)}/capacity",
                    method = "POST",
                    body = mapOf("capacity" to parsed)
                )
                val updated = OrbJSON.dict(resp)
                if (updated != null) {
                    val updatedRow = OrbRow(updated)
                    val updatedId = updatedRow.str("id", "name") ?: nodeId
                    nodes = nodes.map { row ->
                        if ((row.str("id", "name") ?: row.id) == updatedId) updatedRow else row
                    }
                    capacityDrafts = capacityDrafts - nodeId
                } else {
                    loadMachines()
                }
                core.refreshAll()
            } catch (e: Throwable) {
                nodes = prevNodes
                errorBanner = "Could not update slot limit: ${e.message ?: "Request failed"}"
            } finally {
                savingCapacityNodeId = null
                busy = false
            }
        }
    }

    fun formatBytesGiB(totalBytes: Double?, availBytes: Double?): String {
        if (totalBytes == null || availBytes == null || totalBytes <= 0.0) return "Unavailable"
        val usedGiB = (totalBytes - availBytes) / 1073741824.0
        val totalGiB = totalBytes / 1073741824.0
        return String.format("%.1f / %.1f GiB", usedGiB, totalGiB)
    }

    Column(
        modifier = Modifier
            .fillMaxSize()
            .background(OrbStyle.background)
    ) {
        Row(
            modifier = Modifier
                .fillMaxWidth()
                .padding(horizontal = 16.dp, vertical = 12.dp),
            verticalAlignment = Alignment.CenterVertically
        ) {
            Box(
                modifier = Modifier
                    .size(38.dp)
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
                    modifier = Modifier.size(17.dp)
                )
            }
            Text(
                text = "Machines",
                color = Color.White,
                fontSize = 17.sp,
                fontWeight = FontWeight.SemiBold,
                modifier = Modifier.weight(1f),
                textAlign = androidx.compose.ui.text.style.TextAlign.Center
            )
            Box(
                modifier = Modifier
                    .size(38.dp)
                    .clip(CircleShape)
                    .background(OrbStyle.surface)
                    .border(1.dp, OrbStyle.border, CircleShape)
                    .orbPressClickable {
                        scope.launch {
                            isRefreshing = true
                            loadMachines()
                            core.refreshAll()
                            isRefreshing = false
                        }
                    },
                contentAlignment = Alignment.Center
            ) {
                Icon(
                    imageVector = Icons.Default.Refresh,
                    contentDescription = "Refresh",
                    tint = Color.White,
                    modifier = Modifier.size(16.dp)
                )
            }
        }

        PullToRefreshBox(
            isRefreshing = isRefreshing,
            onRefresh = {
                scope.launch {
                    isRefreshing = true
                    loadMachines()
                    core.refreshAll()
                    isRefreshing = false
                }
            },
            modifier = Modifier.fillMaxSize()
        ) {
            LazyColumn(
                modifier = Modifier.fillMaxSize(),
                contentPadding = PaddingValues(horizontal = 20.dp, vertical = 10.dp),
                verticalArrangement = Arrangement.spacedBy(16.dp)
            ) {
                errorBanner?.let { err ->
                    item { OrbNotice(title = err, log = core.lastErrorLog.collectAsState().value) }
                }

                item { OrbComputersBlock(core = core, computers = computers, ready = computersReady) }

                item {
                    OrbManagedMachinesBlock(
                        core = core,
                        reloadKey = managedReloadKey,
                        onActiveChanged = { managedEnabled = it }
                    )
                }

                // Section("Fleet")
                item {
                    Text(
                        text = "FLEET",
                        color = OrbStyle.textMuted,
                        fontSize = 11.sp,
                        fontWeight = FontWeight.Bold,
                        letterSpacing = 0.7.sp
                    )
                }

                if (fleetNodes.isEmpty() && !isRefreshing) {
                    item {
                        Text(
                            text = "No static remote nodes registered.",
                            color = OrbStyle.textMuted,
                            fontSize = 14.sp
                        )
                    }
                } else if (fleetNodes.isNotEmpty()) {
                    item {
                        Column(
                            modifier = Modifier
                                .fillMaxWidth()
                                .clip(RoundedCornerShape(16.dp))
                                .background(OrbStyle.surface)
                                .border(1.dp, OrbStyle.border, RoundedCornerShape(16.dp))
                        ) {
                            fleetNodes.forEachIndexed { idx, node ->
                                val nodeId = node.str("id", "name") ?: node.id
                                val statusText = node.str("status", "state") ?: "online"
                                val cordoned = node.bool("cordoned", "paused") == true
                                val subtitle = statusText + if (cordoned) " · New jobs paused" else ""
                                val expanded = expandedNodeIds.contains(nodeId)

                                Column(
                                    modifier = Modifier
                                        .fillMaxWidth()
                                        .orbPressClickable {
                                            expandedNodeIds = if (expanded) expandedNodeIds - nodeId else expandedNodeIds + nodeId
                                        }
                                        .padding(horizontal = 16.dp, vertical = 13.dp),
                                    verticalArrangement = Arrangement.spacedBy(10.dp)
                                ) {
                                    Row(
                                        modifier = Modifier.fillMaxWidth(),
                                        verticalAlignment = Alignment.CenterVertically
                                    ) {
                                        Column(
                                            modifier = Modifier.weight(1f),
                                            verticalArrangement = Arrangement.spacedBy(2.dp)
                                        ) {
                                            Row(
                                                verticalAlignment = Alignment.CenterVertically,
                                                horizontalArrangement = Arrangement.spacedBy(8.dp)
                                            ) {
                                                Text(
                                                    text = OrbManagedMachines.nodeTitle(nodeId, node),
                                                    color = Color.White,
                                                    fontSize = 15.sp,
                                                    fontWeight = FontWeight.Medium,
                                                    maxLines = 1,
                                                    overflow = TextOverflow.Ellipsis,
                                                    modifier = Modifier.weight(1f, fill = false)
                                                )
                                                val nodeLabels = OrbManagedMachines.nodeLabels(node)
                                                if (OrbManagedMachines.isManagedNode(nodeId, nodeLabels)) {
                                                    OrbManagedBadge()
                                                    val nodeProv = OrbManagedMachines.nodeProvider(nodeLabels)
                                                    if (!nodeProv.isNullOrEmpty() && nodeProv != "boat") {
                                                        Text(
                                                            text = OrbManagedMachines.providerLabel(nodeProv),
                                                            color = OrbStyle.inboxBlue,
                                                            fontSize = 11.sp,
                                                            fontWeight = FontWeight.Medium
                                                        )
                                                    }
                                                }
                                            }
                                            Text(
                                                text = subtitle,
                                                color = OrbStyle.textSecondary,
                                                fontSize = 12.sp
                                            )
                                        }
                                        OrbNodeCapacity.slotSummary(node)?.let { slotSummary ->
                                            Text(
                                                text = slotSummary,
                                                color = OrbStyle.textMuted,
                                                fontSize = 11.sp,
                                                fontFamily = FontFamily.Monospace,
                                                maxLines = 1,
                                                softWrap = false,
                                                modifier = Modifier.padding(end = 6.dp)
                                            )
                                        }
                                        Icon(
                                            imageVector = Icons.Default.ChevronRight,
                                            contentDescription = null,
                                            tint = OrbStyle.textMuted,
                                            modifier = Modifier.size(16.dp)
                                        )
                                    }

                                    if (expanded) {
                                        val activeJobs = OrbNodeCapacity.slotSummary(node)
                                            ?: node.int("active_jobs")?.toString()
                                            ?: "Unavailable"
                                        val nodeLabels = OrbManagedMachines.nodeLabels(node)
                                        val isStaticNode = !OrbManagedMachines.isManagedNode(nodeId, nodeLabels)
                                        val currentCap = node.int("capacity_total")
                                        val memStr = formatBytesGiB(
                                            node.double("mem_total_bytes"),
                                            node.double("mem_available_bytes")
                                        )
                                        val diskStr = formatBytesGiB(
                                            node.double("disk_total_bytes"),
                                            node.double("disk_available_bytes")
                                        )
                                        val history = node.rows("resource_history")
                                        val lastSample = history.lastOrNull()
                                        val cpuVal = lastSample?.double("cpu")?.let { "${it.roundToInt()}%" }
                                            ?: node.double("cpu_total")?.let { "${it.roundToInt()} cores" }
                                        val gpuVal = lastSample?.double("gpu")?.let { "${it.roundToInt()}%" }

                                        Column(
                                            modifier = Modifier.fillMaxWidth(),
                                            verticalArrangement = Arrangement.spacedBy(6.dp)
                                        ) {
                                            OrbKeyValueLine("Status", statusText)
                                            OrbKeyValueLine("Active jobs", activeJobs)
                                            if (isAdmin && isStaticNode && currentCap != null) {
                                                val draftRaw = capacityDrafts[nodeId] ?: currentCap.toString()
                                                val parsedDraft = OrbNodeCapacity.parseDraft(draftRaw)
                                                val isDirty = parsedDraft != null && parsedDraft != currentCap
                                                val isSavingThis = savingCapacityNodeId == nodeId
                                                Row(
                                                    modifier = Modifier.fillMaxWidth(),
                                                    horizontalArrangement = Arrangement.spacedBy(8.dp),
                                                    verticalAlignment = Alignment.CenterVertically
                                                ) {
                                                    Text(
                                                        text = "Job slot limit",
                                                        color = Color.White,
                                                        fontSize = 13.sp,
                                                        maxLines = 1,
                                                        overflow = TextOverflow.Ellipsis,
                                                        modifier = Modifier.weight(1f)
                                                    )
                                                    Box(
                                                        modifier = Modifier
                                                            .size(28.dp)
                                                            .clip(CircleShape)
                                                            .background(OrbStyle.card)
                                                            .border(1.dp, OrbStyle.border, CircleShape)
                                                            .orbPressClickable {
                                                                val base = parsedDraft ?: currentCap
                                                                val next = (base - 1).coerceAtLeast(1)
                                                                capacityDrafts = capacityDrafts + (nodeId to next.toString())
                                                            },
                                                        contentAlignment = Alignment.Center
                                                    ) {
                                                        Text(
                                                            text = "−",
                                                            color = Color.White,
                                                            fontSize = 14.sp,
                                                            fontWeight = FontWeight.SemiBold
                                                        )
                                                    }
                                                    Box(
                                                        modifier = Modifier
                                                            .width(52.dp)
                                                            .clip(RoundedCornerShape(8.dp))
                                                            .background(OrbStyle.card)
                                                            .border(1.dp, OrbStyle.border, RoundedCornerShape(8.dp))
                                                            .padding(horizontal = 8.dp, vertical = 5.dp),
                                                        contentAlignment = Alignment.Center
                                                    ) {
                                                        BasicTextField(
                                                            value = draftRaw,
                                                            onValueChange = { next ->
                                                                capacityDrafts = capacityDrafts + (nodeId to next.filter { it.isDigit() }.take(3))
                                                            },
                                                            enabled = !isSavingThis,
                                                            singleLine = true,
                                                            keyboardOptions = KeyboardOptions(keyboardType = KeyboardType.Number),
                                                            textStyle = TextStyle(
                                                                color = Color.White,
                                                                fontSize = 13.sp,
                                                                fontFamily = FontFamily.Monospace,
                                                                textAlign = androidx.compose.ui.text.style.TextAlign.Center
                                                            ),
                                                            cursorBrush = SolidColor(Color.White),
                                                            modifier = Modifier.fillMaxWidth()
                                                        )
                                                    }
                                                    Box(
                                                        modifier = Modifier
                                                            .size(28.dp)
                                                            .clip(CircleShape)
                                                            .background(OrbStyle.card)
                                                            .border(1.dp, OrbStyle.border, CircleShape)
                                                            .orbPressClickable {
                                                                val base = parsedDraft ?: currentCap
                                                                val next = (base + 1).coerceAtMost(OrbNodeCapacity.MAX_CAPACITY)
                                                                capacityDrafts = capacityDrafts + (nodeId to next.toString())
                                                            },
                                                        contentAlignment = Alignment.Center
                                                    ) {
                                                        Text(
                                                            text = "+",
                                                            color = Color.White,
                                                            fontSize = 14.sp,
                                                            fontWeight = FontWeight.SemiBold
                                                        )
                                                    }
                                                    if (isDirty || isSavingThis) {
                                                        Box(
                                                            modifier = Modifier
                                                                .clip(CircleShape)
                                                                .background(OrbStyle.card)
                                                                .border(1.dp, OrbStyle.border, CircleShape)
                                                                .orbPressClickable {
                                                                    if (!isSavingThis) saveNodeCapacity(nodeId, draftRaw)
                                                                }
                                                                .padding(horizontal = 10.dp, vertical = 5.dp)
                                                        ) {
                                                            Text(
                                                                text = if (isSavingThis) "Saving…" else "Save",
                                                                color = OrbStyle.inboxBlue,
                                                                fontSize = 12.sp,
                                                                fontWeight = FontWeight.Medium,
                                                                maxLines = 1,
                                                                softWrap = false
                                                            )
                                                        }
                                                    }
                                                }
                                            }
                                            OrbKeyValueLine("Memory", memStr)
                                            OrbKeyValueLine("Disk", diskStr)
                                            if (isStaticNode) {
                                                val identity = node.dict("coding_identity")?.takeIf { node.str("status") == "online" }
                                                Text("Last coding identity check", fontSize = 13.sp, color = OrbStyle.textSecondary)
                                                Text(codingIdentityLine(identity), fontSize = 13.sp, color = OrbStyle.textSecondary)
                                            }
                                            workerUpdateLine(node)?.let { OrbKeyValueLine("Orb worker", it) }
                                            if (node.str("status") == "online" && node.double("disk_available_bytes") != null) {
                                                when {
                                                    node.bool("disk_pressure_pinned") == true -> OrbKeyValueLine("Storage", "Job admission paused")
                                                    node.bool("disk_auto_admissible") == false -> OrbKeyValueLine("Storage", "Automatic placement paused")
                                                }
                                                for ((key, label) in listOf(
                                                    "disk_available_bytes" to "Free",
                                                    "disk_reserved_bytes" to "Reserved for jobs",
                                                    "min_free_disk_bytes" to "Minimum free",
                                                    "disk_reclaimable_bytes" to "Reclaimable scratch",
                                                    "disk_reclaimed_bytes" to "Freed on last sweep"
                                                )) {
                                                    node.double(key)?.let { OrbKeyValueLine(label, String.format("%.1f GiB", it / 1073741824.0)) }
                                                }
                                                node.double("last_cleanup_epoch")?.takeIf { it > 0 }?.let {
                                                    OrbKeyValueLine("Last sweep", java.text.DateFormat.getDateTimeInstance().format(java.util.Date(it.toLong() * 1000L)))
                                                }
                                            }
                                            if (cpuVal != null) {
                                                OrbKeyValueLine("CPU", cpuVal)
                                            }
                                            if (gpuVal != null) {
                                                OrbKeyValueLine("GPU", gpuVal)
                                            }
                                            if (isAdmin) {
                                                Spacer(modifier = Modifier.height(4.dp))
                                                Box(
                                                    modifier = Modifier
                                                        .clip(CircleShape)
                                                        .background(OrbStyle.card)
                                                        .border(1.dp, OrbStyle.border, CircleShape)
                                                        .orbPressClickable { toggleCordon(node) }
                                                        .padding(horizontal = 12.dp, vertical = 6.dp)
                                                ) {
                                                    Text(
                                                        text = if (cordoned) "Allow new jobs" else "Pause new jobs",
                                                        color = OrbStyle.inboxBlue,
                                                        fontSize = 13.sp,
                                                        fontWeight = FontWeight.Medium,
                                                        maxLines = 1,
                                                        softWrap = false
                                                    )
                                                }
                                            }
                                        }
                                    }
                                }

                                if (idx < fleetNodes.lastIndex) {
                                    HorizontalDivider(
                                        color = OrbStyle.border,
                                        modifier = Modifier.padding(start = 16.dp)
                                    )
                                }
                            }
                        }
                    }
                }

                if (isAdmin) {
                    item {
                        OrbAgentSoftwareBlock(
                            core = core,
                            fleetNodes = fleetNodes,
                            reloadKey = managedReloadKey
                        )
                    }
                }
            }
        }
    }
}

/** Core relies on worker behaviour this node does not report yet. */
internal fun workerUpdateLine(node: OrbRow): String? =
    if (node.str("status") == "online" && node.bool("outdated") == true) "Update pending" else null

internal fun codingIdentityLine(check: OrbDict?): String {
    val github = check?.get("github") as? Boolean ?: return "Unknown"
    val signing = check["signing"] as? Boolean ?: return "Unknown"
    return "GitHub ${if (github) "passed" else "failed"} · Signing ${if (signing) "passed" else "failed"}"
}

@Composable
internal fun OrbKeyValueLine(label: String, value: String) {
    Row(
        modifier = Modifier.fillMaxWidth(),
        horizontalArrangement = Arrangement.spacedBy(12.dp),
        verticalAlignment = Alignment.CenterVertically
    ) {
        Text(
            text = label,
            color = Color.White,
            fontSize = 13.sp,
            maxLines = 1,
            overflow = TextOverflow.Ellipsis,
            modifier = Modifier.weight(1f)
        )
        Text(
            text = value,
            color = OrbStyle.textSecondary,
            fontSize = 13.sp,
            maxLines = 1,
            softWrap = false
        )
    }
}

@Composable
internal fun OrbMiniField(
    label: String,
    value: String,
    secret: Boolean = false,
    enabled: Boolean = true,
    onValueChange: (String) -> Unit
) {
    Column(verticalArrangement = Arrangement.spacedBy(4.dp)) {
        Text(text = label, color = OrbStyle.textMuted, fontSize = 11.sp, fontWeight = FontWeight.Medium)
        Box(
            modifier = Modifier
                .fillMaxWidth()
                .clip(RoundedCornerShape(10.dp))
                .background(OrbStyle.card)
                .border(1.dp, OrbStyle.border, RoundedCornerShape(10.dp))
                .padding(horizontal = 10.dp, vertical = 9.dp)
        ) {
            BasicTextField(
                value = value,
                onValueChange = onValueChange,
                enabled = enabled,
                textStyle = TextStyle(color = Color.White, fontSize = 13.sp),
                cursorBrush = SolidColor(Color.White),
                singleLine = true,
                visualTransformation = if (secret) PasswordVisualTransformation() else VisualTransformation.None,
                modifier = Modifier.fillMaxWidth()
            )
        }
    }
}

object OrbNodeCapacity {
    const val MAX_CAPACITY = 256

    fun slotSummary(node: OrbRow): String? {
        val active = node.int("active_jobs")
        val total = node.int("capacity_total")
        val queued = node.int("queued_jobs") ?: 0
        val head = when {
            active != null && total != null && total > 0 -> "$active / $total active"
            active != null && active > 0 -> "$active active"
            else -> null
        }
        return when {
            head != null && queued > 0 -> "$head · $queued queued"
            head != null -> head
            queued > 0 -> "$queued queued"
            else -> null
        }
    }

    fun parseDraft(raw: String): Int? {
        val trimmed = raw.trim()
        if (trimmed.isEmpty() || !trimmed.all { it.isDigit() }) return null
        val n = trimmed.toIntOrNull() ?: return null
        return if (n in 1..MAX_CAPACITY) n else null
    }

    fun applyOptimisticCapacity(nodes: List<OrbRow>, nodeId: String, capacity: Int): List<OrbRow> {
        return nodes.map { row ->
            val id = row.str("id", "name") ?: row.id
            if (id != nodeId) return@map row
            val active = (row.int("active_jobs") ?: 0).coerceAtLeast(0)
            val updated = row.raw.toMutableMap()
            updated["capacity_total"] = capacity
            updated["capacity_available"] = (capacity - active).coerceAtLeast(0)
            OrbRow(updated)
        }
    }
}

/**
 * Shared auto-schedulable compute node derivation (mirrors desktop
 * `orb/src/machineLoad.tsx` and iOS `OrbSelection`).
 */
object OrbComputePlacement {
    const val MIN_AUTO_NODE_MEM_BYTES: Long = 8L * 1024L * 1024L * 1024L
    const val MIN_AUTO_NODE_DISK_BYTES: Long = 20L * 1024L * 1024L * 1024L

    fun isUsableComputeNode(node: OrbDict): Boolean {
        if (OrbJSON.str(node, "status") != "online" || node["cordoned"] == true) return false
        val labels = (node["labels"] as? List<*>)?.mapNotNull { it as? String } ?: emptyList()
        return "manual-only" !in labels
    }

    fun isAutoSchedulableNode(node: OrbDict, backend: String? = null): Boolean {
        if (OrbJSON.str(node, "status") != "online" || node["cordoned"] == true || node["disk_pressure_pinned"] == true || node["disk_auto_admissible"] == false) return false
        val labels = (node["labels"] as? List<*>)?.mapNotNull { it as? String } ?: emptyList()
        if ("manual-only" in labels || "managed" in labels || "small" in labels) return false
        val mem = (node["mem_available_bytes"] as? Number)?.toLong()
        if (mem != null && mem < MIN_AUTO_NODE_MEM_BYTES) return false
        val disk = (node["disk_available_bytes"] as? Number)?.toLong()
        if (node["disk_auto_admissible"] !is Boolean && disk != null && disk < MIN_AUTO_NODE_DISK_BYTES) return false
        if (!backend.isNullOrEmpty()) {
            val quarantined = (node["quarantined_harnesses"] as? List<*>)?.mapNotNull { it as? String } ?: emptyList()
            if (backend in quarantined) return false
        }
        return true
    }

    fun sortedComputeNodes(rawNodes: List<OrbDict>, includeAdminNodes: Boolean = true): List<OrbDict> {
        val roleFiltered = if (includeAdminNodes) rawNodes else rawNodes.filterNot { OrbManagedMachines.isAdminOnlyNode(it) }
        val hasSparkAdmin = roleFiltered.any { OrbJSON.str(it, "id") == "dgx-spark-admin" && OrbJSON.str(it, "status") == "online" }
        val filtered = if (hasSparkAdmin) roleFiltered.filter { OrbJSON.str(it, "id") != "dgx-spark" } else roleFiltered
        return filtered.sortedWith(
            Comparator { a, b ->
                val aUsable = isUsableComputeNode(a)
                val bUsable = isUsableComputeNode(b)
                if (aUsable != bUsable) return@Comparator if (aUsable) -1 else 1
                val aJobs = (a["active_jobs"] as? Number)?.toLong() ?: 0L
                val bJobs = (b["active_jobs"] as? Number)?.toLong() ?: 0L
                if (aJobs != bJobs) return@Comparator aJobs.compareTo(bJobs)
                val aFree = (a["mem_available_bytes"] as? Number)?.toDouble() ?: -1.0
                val bFree = (b["mem_available_bytes"] as? Number)?.toDouble() ?: -1.0
                if (aFree != bFree) return@Comparator bFree.compareTo(aFree)
                (OrbJSON.str(a, "id") ?: "").compareTo(OrbJSON.str(b, "id") ?: "")
            }
        )
    }

    fun firstAvailableNodeId(rawNodes: List<OrbDict>, backend: String? = null, includeAdminNodes: Boolean = true): String? {
        val first = sortedComputeNodes(rawNodes, includeAdminNodes = includeAdminNodes)
            .firstOrNull { isAutoSchedulableNode(it, backend) } ?: return null
        return OrbJSON.str(first, "id")?.takeIf { it.isNotEmpty() }
    }

    @JvmName("sortedComputeNodeRows")
    fun sortedComputeNodes(rows: List<OrbRow>, includeAdminNodes: Boolean = true): List<OrbRow> =
        sortedComputeNodes(rows.map { it.raw }, includeAdminNodes = includeAdminNodes).map { OrbRow(it) }

    @JvmName("firstAvailableNodeIdFromRows")
    fun firstAvailableNodeId(rows: List<OrbRow>, backend: String? = null, includeAdminNodes: Boolean = true): String? =
        firstAvailableNodeId(rows.map { it.raw }, backend = backend, includeAdminNodes = includeAdminNodes)
}

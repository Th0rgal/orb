package sh.sandboxed.dashboard.orb

import android.content.Context
import androidx.biometric.BiometricManager
import androidx.biometric.BiometricPrompt
import androidx.compose.foundation.background
import androidx.compose.foundation.border
import androidx.compose.foundation.horizontalScroll
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.items
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.text.BasicTextField
import androidx.compose.foundation.text.KeyboardOptions
import androidx.compose.ui.text.input.KeyboardCapitalization
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.automirrored.filled.ArrowBack
import androidx.compose.material.icons.filled.Add
import androidx.compose.material.icons.filled.Check
import androidx.compose.material.icons.filled.ContentCopy
import androidx.compose.material.icons.filled.Delete
import androidx.compose.material.icons.filled.Edit
import androidx.compose.material.icons.filled.Fingerprint
import androidx.compose.material.icons.filled.Lock
import androidx.compose.material.icons.filled.MoreHoriz
import androidx.compose.material.icons.filled.Visibility
import androidx.compose.material.icons.filled.VisibilityOff
import androidx.compose.material3.AlertDialog
import androidx.compose.material3.Checkbox
import androidx.compose.material3.CheckboxDefaults
import androidx.compose.material3.Icon
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.collectAsState
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateMapOf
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
import androidx.compose.ui.text.TextStyle
import androidx.compose.ui.text.font.FontFamily
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.input.PasswordVisualTransformation
import androidx.compose.ui.text.input.VisualTransformation
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import androidx.core.content.ContextCompat
import kotlinx.coroutines.delay
import kotlinx.coroutines.isActive
import kotlinx.coroutines.launch

/** Bitwarden secrets broker API (`src/api/bitwarden.rs`, nested at `/api/bitwarden`). */
object OrbBitwardenApi {
    const val BASE = "/api/bitwarden"

    suspend fun broker(core: OrbCore): OrbDict = core.fetchDict("$BASE/broker")

    /** Core returns named lists and reports BWS errors in a successful HTTP response.
     * Older servers return the list directly. Only server-issued IDs can be save targets. */
    fun listRows(value: Any?, field: String): List<OrbRow> {
        val envelope = OrbJSON.dict(value)
        OrbJSON.str(envelope, "error")?.let { throw OrbError(it) }
        return OrbJSON.dictList(envelope?.get(field) ?: value).mapNotNull { item ->
            OrbJSON.str(item, "id")?.let { OrbRow(it, item) }
        }
    }

    suspend fun projects(core: OrbCore) = listRows(core.request("$BASE/projects"), "projects")

    fun selectProject(projects: List<OrbRow>, selected: String?, default: String?): String? =
        selected?.takeIf { id -> projects.any { it.id == id } }
            ?: default?.takeIf { id -> projects.any { it.id == id } }
            ?: projects.firstOrNull()?.id

    fun secretsForProject(secrets: List<OrbRow>, projectId: String?): List<OrbRow> =
        secrets.filter { projectId != null && it.str("projectId", "project_id") == projectId }

    fun pending(broker: OrbDict): List<OrbRow> =
        OrbJSON.dictList(broker["requests"]).map { OrbRow(it) }.filter { it.str("status") == "pending" }

    /** Human summary of a request, like iOS `describe()`. */
    fun describe(request: OrbRow, projectName: (String?) -> String?): String {
        val key = request.str("key")
        val project = projectName(request.str("project_id"))
        return when (request.str("kind")) {
            "write" -> "Store ${key ?: "a secret"}" + (project?.let { " in $it" } ?: "")
            "delete" -> "Delete ${key ?: "a secret"}" + (project?.let { " from $it" } ?: "")
            "move" -> "Move ${key ?: "a secret"}" + (project?.let { " from $it" } ?: "") +
                (projectName(request.str("target_project_id"))?.let { " to $it" } ?: "")
            else -> describeRead(request, key, project)
        }
    }

    private fun describeRead(request: OrbRow, key: String?, project: String?): String {
        return when {
            key != null -> "Read $key"
            request.bool("all_projects") == true -> "Read every project"
            else -> "Read project ${project ?: request.str("project_id") ?: ""}".trim()
        }
    }

    fun describeGrant(grant: OrbRow, projectName: (String?) -> String?): String {
        val scope = grant.dict("scope")
        return when (OrbJSON.str(scope, "kind")) {
            "all" -> "All projects"
            "project" -> "Project ${projectName(OrbJSON.str(scope, "project_id")) ?: OrbJSON.str(scope, "project_id") ?: ""}"
            else -> "Secret ${OrbJSON.str(scope, "key") ?: ""}"
        }
    }
}

/** Device-owner gate (biometric or device credential). Unlocks only in onAuthenticationSucceeded. */
private fun authenticateOwner(context: Context, onResult: (Boolean, String?) -> Unit) {
    val activity = context.fragmentActivity()
    val authenticators = BiometricManager.Authenticators.BIOMETRIC_STRONG or
        BiometricManager.Authenticators.DEVICE_CREDENTIAL
    if (activity == null) {
        onResult(false, "Biometric prompt unavailable")
        return
    }
    // Fail closed: without an enrolled biometric or device credential the page stays locked.
    if (BiometricManager.from(activity).canAuthenticate(authenticators) != BiometricManager.BIOMETRIC_SUCCESS) {
        onResult(false, "Set up a screen lock or biometric to use Secrets.")
        return
    }
    val prompt = BiometricPrompt(
        activity,
        ContextCompat.getMainExecutor(activity),
        object : BiometricPrompt.AuthenticationCallback() {
            override fun onAuthenticationSucceeded(result: BiometricPrompt.AuthenticationResult) {
                onResult(true, null)
            }

            override fun onAuthenticationError(errorCode: Int, errString: CharSequence) {
                if (errorCode == BiometricPrompt.ERROR_USER_CANCELED ||
                    errorCode == BiometricPrompt.ERROR_NEGATIVE_BUTTON ||
                    errorCode == BiometricPrompt.ERROR_CANCELED
                ) {
                    onResult(false, null)
                } else {
                    onResult(false, errString.toString())
                }
            }
        }
    )
    prompt.authenticate(
        BiometricPrompt.PromptInfo.Builder()
            .setTitle("Unlock secrets")
            .setSubtitle("Unlock secrets and mission access requests")
            .setAllowedAuthenticators(authenticators)
            .build()
    )
}


@Composable
fun OrbBitwardenSettingsPage(
    core: OrbCore,
    onBack: () -> Unit,
    onOpenRequests: () -> Unit
) {
    val context = LocalContext.current
    val scope = rememberCoroutineScope()
    val palomaProjects by core.projects.collectAsState()

    var unlocked by remember { mutableStateOf(false) }
    var authError by remember { mutableStateOf<String?>(null) }
    var error by remember { mutableStateOf<String?>(null) }
    var notice by remember { mutableStateOf<String?>(null) }

    var status by remember { mutableStateOf<OrbDict>(emptyMap()) }
    var projects by remember { mutableStateOf<List<OrbRow>>(emptyList()) }
    var secrets by remember { mutableStateOf<List<OrbRow>>(emptyList()) }
    var selectedProjectId by remember { mutableStateOf<String?>(null) }
    val pendingCount by core.pendingSecretRequests.collectAsState()
    val revealed = remember { mutableStateMapOf<String, String>() }
    var copiedSecretId by remember { mutableStateOf<String?>(null) }
    var filter by remember { mutableStateOf("") }
    var tokenDraft by remember { mutableStateOf("") }
    var busy by remember { mutableStateOf(false) }
    var showAccountSettings by remember { mutableStateOf(false) }

    var editorTarget by remember { mutableStateOf<OrbRow?>(null) }
    var editorProjectId by remember { mutableStateOf<String?>(null) }
    var editorOpen by remember { mutableStateOf(false) }
    var editorKey by remember { mutableStateOf("") }
    var editorValue by remember { mutableStateOf("") }
    var editorNote by remember { mutableStateOf("") }
    var deleteTarget by remember { mutableStateOf<OrbRow?>(null) }
    var accessSlug by remember { mutableStateOf<String?>(null) }
    var showDefaultProjectPicker by remember { mutableStateOf(false) }

    val configured = OrbJSON.bool(status, "configured") == true
    fun projectName(id: String?): String? = id?.let { pid -> projects.firstOrNull { it.id == pid }?.str("name") }

    fun unlock() {
        authError = null
        authenticateOwner(context) { ok, message ->
            unlocked = ok
            if (!ok) authError = message
        }
    }

    suspend fun revealSecret(secret: OrbRow): OrbDict = OrbJSON.dict(
        OrbApprovalKey.signedRequest(
            core, context.fragmentActivity(), "GET", "${OrbBitwardenApi.BASE}/secrets/${core.encodeComponent(secret.id)}/reveal",
            body = null, summary = "Reveal Bitwarden secret"
        )
    ) ?: throw OrbError("Invalid Bitwarden response")

    suspend fun loadSecrets() {
        secrets = OrbBitwardenApi.listRows(core.request("${OrbBitwardenApi.BASE}/secrets"), "secrets")
    }

    suspend fun loadAll() {
        error = null
        try {
            status = core.fetchDict("${OrbBitwardenApi.BASE}/status")
            if (OrbJSON.bool(status, "configured") == true) {
                projects = OrbBitwardenApi.projects(core)
                selectedProjectId = OrbBitwardenApi.selectProject(projects, selectedProjectId, OrbJSON.str(status, "default_project_id"))
                loadSecrets()
            }
        } catch (e: Throwable) {
            error = e.message
        }
        core.refreshSecretRequests()
    }

    fun act(block: suspend () -> Unit) {
        if (busy || !unlocked) return
        busy = true
        scope.launch {
            try {
                block()
            } catch (e: Throwable) {
                error = e.message
            } finally {
                busy = false
            }
        }
    }

    LaunchedEffect(Unit) { unlock() }
    // Never keep secrets unlocked across backgrounding.
    val lifecycleOwner = androidx.lifecycle.compose.LocalLifecycleOwner.current
    androidx.compose.runtime.DisposableEffect(lifecycleOwner) {
        val observer = androidx.lifecycle.LifecycleEventObserver { _, event ->
            if (event == androidx.lifecycle.Lifecycle.Event.ON_STOP) {
                unlocked = false
                revealed.clear()
                editorOpen = false
                editorValue = ""
                tokenDraft = ""
            }
        }
        lifecycleOwner.lifecycle.addObserver(observer)
        onDispose { lifecycleOwner.lifecycle.removeObserver(observer) }
    }
    LaunchedEffect(unlocked) {
        if (!unlocked) return@LaunchedEffect
        loadAll()
    }
    LaunchedEffect(notice, copiedSecretId) {
        if (notice != null || copiedSecretId != null) {
            delay(1800)
            notice = null
            copiedSecretId = null
        }
    }

    Column(
        modifier = Modifier
            .fillMaxSize()
            .background(OrbStyle.background)
            .padding(horizontal = 20.dp, vertical = 16.dp),
        verticalArrangement = Arrangement.spacedBy(14.dp)
    ) {
        Row(modifier = Modifier.fillMaxWidth(), verticalAlignment = Alignment.CenterVertically) {
            OrbBwCircleButton(Icons.AutoMirrored.Filled.ArrowBack, "Back") { onBack() }
            Text(
                text = "Secrets vault",
                color = Color.White,
                fontSize = 17.sp,
                fontWeight = FontWeight.SemiBold,
                modifier = Modifier.weight(1f),
                textAlign = androidx.compose.ui.text.style.TextAlign.Center
            )
            if (unlocked) {
                OrbBwCircleButton(Icons.Default.Lock, "Lock") {
                    unlocked = false
                    revealed.clear()
                }
            } else {
                Spacer(modifier = Modifier.width(38.dp))
            }
        }

        if (!unlocked) {
            Column(
                modifier = Modifier
                    .fillMaxWidth()
                    .padding(top = 80.dp),
                horizontalAlignment = Alignment.CenterHorizontally,
                verticalArrangement = Arrangement.spacedBy(12.dp)
            ) {
                Icon(Icons.Default.Fingerprint, contentDescription = null, tint = Color.White, modifier = Modifier.size(42.dp))
                OrbBwPill("Unlock", primary = true) { unlock() }
                authError?.let { Text(it, color = OrbStyle.error, fontSize = 12.sp) }
            }
            return@Column
        }

        error?.let { Text(it, color = OrbStyle.error, fontSize = 12.sp) }
        notice?.let { Text(it, color = OrbStyle.success, fontSize = 12.sp) }

        val needle = filter.trim().lowercase()
        val visibleSecrets = OrbBitwardenApi.secretsForProject(secrets, selectedProjectId).filter {
            needle.isEmpty() || (it.str("key") ?: "").lowercase().contains(needle) ||
                (it.str("note") ?: "").lowercase().contains(needle)
        }

        LazyColumn(verticalArrangement = Arrangement.spacedBy(12.dp), modifier = Modifier.weight(1f)) {
            if (pendingCount > 0) {
                item(key = "access") {
                    // Approvals are device-signed on the Secrets page (OrbApprovals); this vault page has no approval path.
                    OrbBwSection("MISSION ACCESS") {
                        Text(
                            "$pendingCount request${if (pendingCount == 1) "" else "s"} waiting for a signed approval.",
                            color = Color.White,
                            fontSize = 13.sp
                        )
                        OrbBwPill("Open Approvals", primary = true) { onOpenRequests() }
                    }
                }
            }

            if (configured) {
                item(key = "secrets_header") {
                    OrbBwSection("SECRETS · ${projectName(selectedProjectId) ?: "—"} (${visibleSecrets.size})") {
                        Row(
                            modifier = Modifier.fillMaxWidth(),
                            horizontalArrangement = Arrangement.spacedBy(6.dp),
                            verticalAlignment = Alignment.CenterVertically
                        ) {
                            Row(
                                modifier = Modifier
                                    .weight(1f)
                                    .horizontalScrollCompat(),
                                horizontalArrangement = Arrangement.spacedBy(6.dp)
                            ) {
                                projects.forEach { p ->
                                    OrbBwChip(p.str("name") ?: p.id, selected = p.id == selectedProjectId) {
                                        selectedProjectId = p.id
                                        revealed.clear()
                                    }
                                }
                            }
                            OrbBwCircleButton(Icons.Default.Add, "New secret") {
                                error = null
                                editorTarget = null
                                editorProjectId = selectedProjectId
                                editorKey = ""
                                editorValue = ""
                                editorNote = ""
                                editorOpen = true
                            }
                        }
                        OrbBwField("Filter keys or notes", filter) { filter = it }
                    }
                }
                items(visibleSecrets, key = { "s-${it.id}" }) { secret ->
                    val value = revealed[secret.id]
                    val isCopied = copiedSecretId == secret.id
                    var menuOpen by remember(secret.id) { mutableStateOf(false) }
                    Column(
                        modifier = Modifier
                            .fillMaxWidth()
                            .clip(RoundedCornerShape(12.dp))
                            .background(OrbStyle.surface)
                            .border(1.dp, OrbStyle.border, RoundedCornerShape(12.dp))
                            .padding(horizontal = 12.dp, vertical = 10.dp),
                        verticalArrangement = Arrangement.spacedBy(6.dp)
                    ) {
                        Row(verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(6.dp)) {
                            Column(modifier = Modifier.weight(1f), verticalArrangement = Arrangement.spacedBy(2.dp)) {
                                Text(
                                    secret.str("key") ?: "",
                                    color = Color.White,
                                    fontSize = 13.sp,
                                    fontFamily = FontFamily.Monospace,
                                    fontWeight = FontWeight.Medium,
                                    maxLines = 1,
                                    overflow = TextOverflow.Ellipsis
                                )
                                secret.str("note")?.takeIf { it.isNotBlank() }?.let {
                                    Text(it, color = OrbStyle.textMuted, fontSize = 11.sp, maxLines = 1, overflow = TextOverflow.Ellipsis)
                                }
                            }
                            OrbBwIcon(
                                if (isCopied) Icons.Default.Check else Icons.Default.ContentCopy,
                                "Copy",
                                tint = if (isCopied) OrbStyle.success else OrbStyle.textSecondary
                            ) {
                                act {
                                    val v = revealed[secret.id] ?: OrbJSON.rawStr(
                                        revealSecret(secret),
                                        "value"
                                    ) ?: ""
                                    OrbStyle.copyToClipboard(context, v)
                                    copiedSecretId = secret.id
                                    notice = "Copied ${secret.str("key") ?: "secret"}"
                                }
                            }
                            OrbBwIcon(
                                if (value != null) Icons.Default.VisibilityOff else Icons.Default.Visibility,
                                if (value != null) "Hide" else "Reveal",
                                tint = if (value != null) Color.White else OrbStyle.textSecondary
                            ) {
                                if (value != null) {
                                    revealed.remove(secret.id)
                                } else {
                                    act {
                                        val d = revealSecret(secret)
                                        revealed[secret.id] = OrbJSON.rawStr(d, "value") ?: ""
                                    }
                                }
                            }
                            Box {
                                OrbBwIcon(Icons.Default.MoreHoriz, "Actions") { menuOpen = true }
                                androidx.compose.material3.DropdownMenu(
                                    expanded = menuOpen,
                                    onDismissRequest = { menuOpen = false },
                                    containerColor = OrbStyle.elevated
                                ) {
                                    androidx.compose.material3.DropdownMenuItem(
                                        text = { Text("Copy Value", color = Color.White) },
                                        onClick = {
                                            menuOpen = false
                                            act {
                                                val v = revealed[secret.id] ?: OrbJSON.rawStr(
                                                    revealSecret(secret),
                                                    "value"
                                                ) ?: ""
                                                OrbStyle.copyToClipboard(context, v)
                                                copiedSecretId = secret.id
                                                notice = "Copied ${secret.str("key") ?: "secret"}"
                                            }
                                        }
                                    )
                                    androidx.compose.material3.DropdownMenuItem(
                                        text = { Text("Copy Key Name", color = Color.White) },
                                        onClick = {
                                            menuOpen = false
                                            OrbStyle.copyToClipboard(context, secret.str("key") ?: "")
                                            notice = "Copied key name"
                                        }
                                    )
                                    androidx.compose.material3.DropdownMenuItem(
                                        text = { Text("Edit", color = Color.White) },
                                        onClick = {
                                            menuOpen = false
                                            act {
                                                val d = revealSecret(secret)
                                                editorTarget = secret
                                                editorKey = secret.str("key") ?: ""
                                                editorValue = OrbJSON.rawStr(d, "value") ?: ""
                                                editorNote = OrbJSON.rawStr(d, "note") ?: secret.str("note") ?: ""
                                                editorOpen = true
                                            }
                                        }
                                    )
                                    androidx.compose.material3.DropdownMenuItem(
                                        text = { Text("Delete", color = OrbStyle.error) },
                                        onClick = {
                                            menuOpen = false
                                            deleteTarget = secret
                                        }
                                    )
                                }
                            }
                        }
                        value?.let {
                            Box(
                                modifier = Modifier
                                    .fillMaxWidth()
                                    .clip(RoundedCornerShape(8.dp))
                                    .background(OrbStyle.card)
                                    .padding(horizontal = 10.dp, vertical = 8.dp)
                            ) {
                                Text(it, color = OrbStyle.textSecondary, fontSize = 12.sp, fontFamily = FontFamily.Monospace)
                            }
                        }
                    }
                }
            }

            item(key = "account") {
                OrbBwSection("MACHINE ACCOUNT") {
                    Row(
                        modifier = Modifier
                            .fillMaxWidth()
                            .orbPressClickable { if (configured) showAccountSettings = !showAccountSettings },
                        verticalAlignment = Alignment.CenterVertically,
                        horizontalArrangement = Arrangement.spacedBy(8.dp)
                    ) {
                        Box(
                            modifier = Modifier
                                .size(8.dp)
                                .clip(CircleShape)
                                .background(if (configured) OrbStyle.success else OrbStyle.warning)
                        )
                        Text(
                            text = if (configured) {
                                "Connected" + (OrbJSON.str(status, "token_hint")?.let { " · …$it" } ?: "")
                            } else if (OrbJSON.bool(status, "bws_installed") == false) {
                                "bws CLI is not installed on the backend"
                            } else {
                                "Not connected"
                            },
                            color = Color.White,
                            fontSize = 14.sp,
                            modifier = Modifier.weight(1f)
                        )
                        if (configured) {
                            OrbBwPill(if (showAccountSettings) "Hide" else "Configure") {
                                showAccountSettings = !showAccountSettings
                            }
                        }
                    }
                    if (!configured || showAccountSettings) {
                        OrbBwField("Machine account access token", tokenDraft, secret = true) { tokenDraft = it }
                        Row(horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                            OrbBwPill(if (configured) "Replace token" else "Connect", primary = true, enabled = tokenDraft.isNotBlank()) {
                                act {
                                    status = OrbJSON.dict(
                                        core.request("${OrbBitwardenApi.BASE}/config", method = "PUT", body = mapOf("access_token" to tokenDraft.trim()))
                                    ) ?: status
                                    tokenDraft = ""
                                    loadAll()
                                }
                            }
                            if (configured) {
                                OrbBwPill("Clear token", destructive = true) {
                                    act {
                                        status = OrbJSON.dict(
                                            core.request("${OrbBitwardenApi.BASE}/config", method = "PUT", body = mapOf("access_token" to ""))
                                        ) ?: status
                                        projects = emptyList()
                                        secrets = emptyList()
                                    }
                                }
                            }
                        }
                        if (configured) {
                            val defaultId = OrbJSON.str(status, "default_project_id")
                            Row(verticalAlignment = Alignment.CenterVertically) {
                                Column(modifier = Modifier.weight(1f)) {
                                    Text("Default project", color = OrbStyle.textMuted, fontSize = 11.sp)
                                    Text(projectName(defaultId) ?: defaultId ?: "None", color = Color.White, fontSize = 13.sp)
                                }
                                Box {
                                    OrbBwPill("Change") { showDefaultProjectPicker = true }
                                    androidx.compose.material3.DropdownMenu(
                                        expanded = showDefaultProjectPicker,
                                        onDismissRequest = { showDefaultProjectPicker = false },
                                        containerColor = OrbStyle.elevated
                                    ) {
                                        projects.forEach { p ->
                                            androidx.compose.material3.DropdownMenuItem(
                                                text = { Text(p.str("name") ?: p.id, color = Color.White) },
                                                onClick = {
                                                    showDefaultProjectPicker = false
                                                    act {
                                                        status = OrbJSON.dict(
                                                            core.request("${OrbBitwardenApi.BASE}/config", method = "PUT", body = mapOf("default_project_id" to p.id))
                                                        ) ?: status
                                                    }
                                                }
                                            )
                                        }
                                    }
                                }
                            }
                        }
                    }
                }
            }

            if (configured && showAccountSettings && palomaProjects.isNotEmpty()) {
                item(key = "default_access") {
                    OrbBwSection("READ WITHOUT ASKING") {
                        Text(
                            "Missions in these projects may read the chosen Bitwarden projects without a request.",
                            color = OrbStyle.textMuted,
                            fontSize = 12.sp
                        )
                        val access = OrbJSON.dict(status["default_access"]) ?: emptyMap()
                        palomaProjects.forEach { p ->
                            val slug = p.str("slug", "id") ?: p.id
                            val ids = OrbJSON.strList(access, slug)
                            Row(
                                modifier = Modifier
                                    .fillMaxWidth()
                                    .orbPressClickable { accessSlug = slug }
                                    .padding(vertical = 4.dp),
                                verticalAlignment = Alignment.CenterVertically
                            ) {
                                Text(p.str("name", "title") ?: slug, color = Color.White, fontSize = 13.sp, modifier = Modifier.weight(1f))
                                Text(
                                    if (ids.isEmpty()) "Ask" else ids.joinToString(", ") { projectName(it) ?: it.take(8) },
                                    color = OrbStyle.textMuted,
                                    fontSize = 12.sp,
                                    maxLines = 1,
                                    overflow = TextOverflow.Ellipsis,
                                    modifier = Modifier.weight(1f),
                                    textAlign = androidx.compose.ui.text.style.TextAlign.End
                                )
                            }
                        }
                    }
                }
            }
        }
    }

    if (editorOpen && unlocked) {
        AlertDialog(
            onDismissRequest = { editorOpen = false },
            containerColor = OrbStyle.elevated,
            titleContentColor = Color.White,
            title = { Text(if (editorTarget == null) "New secret" else "Edit secret", fontWeight = FontWeight.SemiBold) },
            text = {
                Column(verticalArrangement = Arrangement.spacedBy(8.dp)) {
                    if (editorTarget == null) {
                        Text(if (projects.isEmpty()) "No Bitwarden projects available" else "Project", color = OrbStyle.textSecondary, fontSize = 13.sp)
                        Row(modifier = Modifier.horizontalScrollCompat(), horizontalArrangement = Arrangement.spacedBy(6.dp)) {
                            projects.forEach { project ->
                                OrbBwChip(project.str("name") ?: project.id, selected = project.id == editorProjectId) {
                                    editorProjectId = project.id
                                }
                            }
                        }
                    }
                    error?.let { Text(it, color = OrbStyle.error, fontSize = 12.sp) }
                    OrbBwField("Key", editorKey) { editorKey = it }
                    OrbBwField("Value", editorValue, secret = true) { editorValue = it }
                    OrbBwField("Note", editorNote) { editorNote = it }
                }
            },
            confirmButton = {
                TextButton(enabled = editorKey.isNotBlank() && !busy && (editorTarget != null || projects.any { it.id == editorProjectId }), onClick = {
                    val target = editorTarget
                    act {
                        if (target != null) {
                            OrbApprovalKey.signedRequest(
                                core, context.fragmentActivity(), "PUT",
                                "${OrbBitwardenApi.BASE}/secrets/${core.encodeComponent(target.id)}",
                                summary = "Edit Bitwarden secret",
                                body = buildMap {
                                    put("key", editorKey.trim())
                                    put("value", editorValue)
                                    put("note", editorNote)
                                    selectedProjectId?.let { put("project_id", it) }
                                }
                            )
                            revealed.remove(target.id)
                        } else {
                            val pid = editorProjectId ?: throw OrbError("Choose a Bitwarden project.")
                            OrbApprovalKey.signedRequest(
                                core, context.fragmentActivity(), "POST",
                                "${OrbBitwardenApi.BASE}/projects/${core.encodeComponent(pid)}/secrets",
                                summary = "Create Bitwarden secret",
                                body = mapOf("key" to editorKey.trim(), "value" to editorValue, "note" to editorNote.ifBlank { null })
                            )
                            selectedProjectId = pid
                            revealed.clear()
                        }
                        editorOpen = false
                        editorValue = ""
                        loadSecrets()
                    }
                }) { Text("Save", color = Color.White, fontWeight = FontWeight.SemiBold) }
            },
            dismissButton = {
                TextButton(onClick = { editorOpen = false }) { Text("Cancel", color = OrbStyle.textSecondary) }
            }
        )
    }

    deleteTarget?.let { target ->
        AlertDialog(
            onDismissRequest = { deleteTarget = null },
            containerColor = OrbStyle.elevated,
            titleContentColor = Color.White,
            textContentColor = OrbStyle.textSecondary,
            title = { Text("Delete ${target.str("key") ?: "secret"}?", fontWeight = FontWeight.SemiBold) },
            text = { Text("This removes the secret from Bitwarden for every machine and mission.") },
            confirmButton = {
                TextButton(onClick = {
                    deleteTarget = null
                    act {
                        core.request("${OrbBitwardenApi.BASE}/secrets/${core.encodeComponent(target.id)}", method = "DELETE")
                        revealed.remove(target.id)
                        loadSecrets()
                    }
                }) { Text("Delete", color = OrbStyle.error, fontWeight = FontWeight.SemiBold) }
            },
            dismissButton = {
                TextButton(onClick = { deleteTarget = null }) { Text("Cancel", color = OrbStyle.textSecondary) }
            }
        )
    }

    accessSlug?.let { slug ->
        val current = OrbJSON.strList(OrbJSON.dict(status["default_access"]), slug)
        val chosen = remember(slug) { mutableStateMapOf<String, Boolean>().apply { current.forEach { put(it, true) } } }
        AlertDialog(
            onDismissRequest = { accessSlug = null },
            containerColor = OrbStyle.elevated,
            titleContentColor = Color.White,
            title = { Text("Read without asking · $slug", fontWeight = FontWeight.SemiBold) },
            text = {
                Column {
                    projects.forEach { p ->
                        Row(
                            modifier = Modifier
                                .fillMaxWidth()
                                .orbPressClickable { chosen[p.id] = chosen[p.id] != true },
                            verticalAlignment = Alignment.CenterVertically
                        ) {
                            Checkbox(
                                checked = chosen[p.id] == true,
                                onCheckedChange = { chosen[p.id] = it },
                                colors = CheckboxDefaults.colors(checkedColor = Color.White, checkmarkColor = Color.Black)
                            )
                            Text(p.str("name") ?: p.id, color = Color.White, fontSize = 14.sp)
                        }
                    }
                }
            },
            confirmButton = {
                TextButton(onClick = {
                    val ids = chosen.filterValues { it }.keys.toList()
                    accessSlug = null
                    act {
                        status = OrbJSON.dict(
                            core.request(
                                "${OrbBitwardenApi.BASE}/default-access/${core.encodeComponent(slug)}",
                                method = "PUT",
                                body = mapOf("project_ids" to ids)
                            )
                        ) ?: status
                    }
                }) { Text("Save", color = Color.White, fontWeight = FontWeight.SemiBold) }
            },
            dismissButton = {
                TextButton(onClick = { accessSlug = null }) { Text("Cancel", color = OrbStyle.textSecondary) }
            }
        )
    }
}

@Composable
private fun Modifier.horizontalScrollCompat(): Modifier =
    this.horizontalScroll(androidx.compose.foundation.rememberScrollState())

@Composable
private fun OrbBwSection(title: String, content: @Composable () -> Unit) {
    Column(verticalArrangement = Arrangement.spacedBy(8.dp)) {
        Text(title, color = OrbStyle.textMuted, fontSize = 10.sp, fontWeight = FontWeight.Bold, letterSpacing = 0.7.sp)
        Column(
            modifier = Modifier
                .fillMaxWidth()
                .clip(RoundedCornerShape(16.dp))
                .background(OrbStyle.surface)
                .border(1.dp, OrbStyle.border, RoundedCornerShape(16.dp))
                .padding(14.dp),
            verticalArrangement = Arrangement.spacedBy(10.dp)
        ) { content() }
    }
}

@Composable
private fun OrbBwField(label: String, value: String, secret: Boolean = false, onChange: (String) -> Unit) {
    Box(
        modifier = Modifier
            .fillMaxWidth()
            .clip(RoundedCornerShape(10.dp))
            .background(OrbStyle.card)
            .border(1.dp, OrbStyle.border, RoundedCornerShape(10.dp))
            .padding(horizontal = 10.dp, vertical = 9.dp)
    ) {
        if (value.isEmpty()) Text(label, color = OrbStyle.textMuted, fontSize = 13.sp)
        BasicTextField(
            value = value,
            onValueChange = onChange,
            textStyle = TextStyle(color = Color.White, fontSize = 13.sp),
            cursorBrush = SolidColor(Color.White),
            singleLine = true,
            keyboardOptions = KeyboardOptions(capitalization = KeyboardCapitalization.None, autoCorrectEnabled = false),
            visualTransformation = if (secret) PasswordVisualTransformation() else VisualTransformation.None,
            modifier = Modifier.fillMaxWidth()
        )
    }
}

@Composable
private fun OrbBwPill(
    label: String,
    primary: Boolean = false,
    destructive: Boolean = false,
    enabled: Boolean = true,
    onClick: () -> Unit
) {
    Box(
        modifier = Modifier
            .clip(CircleShape)
            .background(if (primary && enabled) Color.White else OrbStyle.card)
            .border(1.dp, OrbStyle.border, CircleShape)
            .orbPressClickable(enabled = enabled) { onClick() }
            .padding(horizontal = 12.dp, vertical = 6.dp)
    ) {
        Text(
            label,
            color = when {
                primary && enabled -> Color.Black
                destructive -> OrbStyle.error
                enabled -> Color.White
                else -> OrbStyle.textMuted
            },
            fontSize = 12.sp,
            fontWeight = FontWeight.SemiBold,
            maxLines = 1
        )
    }
}

@Composable
private fun OrbBwChip(label: String, selected: Boolean, onClick: () -> Unit) {
    Box(
        modifier = Modifier
            .clip(CircleShape)
            .background(if (selected) Color.White else OrbStyle.card)
            .border(1.dp, OrbStyle.border, CircleShape)
            .orbPressClickable { onClick() }
            .padding(horizontal = 10.dp, vertical = 4.dp)
    ) {
        Text(label, color = if (selected) Color.Black else OrbStyle.textSecondary, fontSize = 11.sp, fontWeight = FontWeight.Medium, maxLines = 1)
    }
}

@Composable
private fun OrbBwIcon(icon: ImageVector, description: String, tint: Color = OrbStyle.textSecondary, onClick: () -> Unit) {
    Box(
        modifier = Modifier
            .size(30.dp)
            .clip(CircleShape)
            .orbPressClickable { onClick() },
        contentAlignment = Alignment.Center
    ) {
        Icon(icon, contentDescription = description, tint = tint, modifier = Modifier.size(16.dp))
    }
}

@Composable
private fun OrbBwCircleButton(icon: ImageVector, description: String, onClick: () -> Unit) {
    Box(
        modifier = Modifier
            .size(38.dp)
            .clip(CircleShape)
            .background(OrbStyle.surface)
            .border(1.dp, OrbStyle.border, CircleShape)
            .orbPressClickable { onClick() },
        contentAlignment = Alignment.Center
    ) {
        Icon(icon, contentDescription = description, tint = Color.White, modifier = Modifier.size(17.dp))
    }
}

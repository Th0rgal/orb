package sh.sandboxed.dashboard.orb

import android.content.Intent
import android.net.Uri
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.padding
import androidx.compose.material3.ExperimentalMaterial3Api
import androidx.compose.material3.ModalBottomSheet
import androidx.compose.material3.OutlinedTextField
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.material3.rememberModalBottomSheetState
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableIntStateOf
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberCoroutineScope
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.launch
import androidx.lifecycle.Lifecycle
import androidx.lifecycle.compose.LocalLifecycleOwner
import androidx.lifecycle.repeatOnLifecycle

/**
 * Google AI Ultra plan sign-ins per Antigravity account (Google's third-party pilot until
 * 9 January 2027): up to one for OpenCode and one for Pi, made with the harness's own login on
 * Core, lent to one turn at a time. Core owns the state (`GET /api/google-ai-plan`); the plan's
 * models reach the pickers through Core's model catalog. Mirrors desktop `googleAiPlan.ts`.
 */
internal object OrbGooglePlan {
    const val NOTICE =
        "Google's Unpaid Services terms apply: Google may log, review and use these prompts and code to improve its products."
    const val OWNER_NOTICE = "Ask the account owner, a plan manager or an admin to reconnect this sign-in."
    val HARNESSES = listOf("opencode", "pi")
    val NAMES = mapOf("opencode" to "OpenCode", "pi" to "Pi")
    private val STATUSES = setOf("ok", "monthly_used", "reconnect", "not_eligible", "ended")
    private val SHORT = mapOf(
        "ok" to "available", "monthly_used" to "monthly used", "reconnect" to "sign in again",
        "not_eligible" to "not eligible", "ended" to "ended",
    )

    data class Login(
        val harness: String,
        val status: String,
        val detail: String = "",
        val parkedUntil: Double = 0.0,
        val inUse: Boolean = false,
        val available: Boolean? = null
    ) {
        fun ready(now: Double) = available ?: (status == "ok" && !inUse && parkedUntil <= now)
    }
    /** The vendor reports one third-party allowance, independent of either sign-in. */
    data class Account(
        val id: String,
        val manage: Boolean,
        val logins: List<Login>,
        val monthlyExhausted: Boolean = false,
        val monthlyUsedPercent: Double? = null,
        val monthlyUntil: QuotaReset.At? = null,
    ) {
        fun monthlyWindow(): OrbQuotaWindow? {
            val used = if (monthlyExhausted) 1.0 else monthlyUsedPercent?.div(100) ?: return null
            return OrbQuotaWindow("Monthly", used, monthlyUntil)
        }
    }
    data class Overview(val ended: Boolean = false, val accounts: List<Account> = emptyList()) {
        fun account(id: String): Account? = accounts.firstOrNull { it.id == id }

        fun pool(harness: String, providers: List<OrbRow>, now: Double = System.currentTimeMillis() / 1000.0): Pool {
            val enabled = providers.filter {
                it.str("provider_type") == "antigravity" && effectiveProviderEnabled(it)
            }.map { it.id }.toSet()
            val entries = accounts.filter { it.id in enabled }.mapNotNull { account ->
                account.logins.firstOrNull { it.harness == harness }?.let { account to it }
            }
            return Pool(entries.size, if (ended) 0 else entries.count { (account, login) -> !account.monthlyExhausted && login.ready(now) },
                entries.filter { it.second.status == "reconnect" }.map { it.first })
        }
    }
    data class Pool(val configured: Int, val available: Int, val reconnect: List<Account>)

    /** Sync status errors can arrive without a transcript error event. */
    fun failure(raw: OrbDict?): String? {
        if (OrbJSON.str(raw, "status", "state") != "failed") return null
        return OrbJSON.str(OrbJSON.dict(raw?.get("metadata")), "error")
            ?: OrbJSON.str(raw, "status_message", "summary", "error")
    }

    fun recoveryHarness(message: String?, backend: String?): String? {
        if (backend !in HARNESSES || message == null) return null
        val error = message.lowercase()
        return backend.takeIf {
            "google_ai_plan_unavailable" in error || "reconnect the ai ultra plan" in error ||
                ("google ai ultra" in error && ("sign in" in error || "sign-in" in error || "reconnect" in error))
        }
    }

    data class Chip(val text: String, val level: OrbQuotaLevel)

    enum class SignInPhase { Waiting, Completing, Completed, Failed }

    /** A sign-in's answer (`POST` / `GET /api/google-ai-plan/sign-in/:id`): `pending` while it waits for
     *  the paste, `completing` while the harness exchanges the code, then `completed` or `failed`. */
    fun signInPhase(raw: Any?): SignInPhase = when (OrbJSON.str(OrbJSON.dict(raw), "status")) {
        "pending", "waiting" -> SignInPhase.Waiting
        "completing" -> SignInPhase.Completing
        "completed" -> SignInPhase.Completed
        else -> SignInPhase.Failed
    }

    /** Core's answer, keeping only well-formed rows. */
    fun parseOverview(raw: Any?): Overview {
        val d = OrbJSON.dict(raw) ?: return Overview()
        val accounts = OrbJSON.dictList(d["accounts"]).mapNotNull { a ->
            val id = a["account_id"] as? String ?: return@mapNotNull null
            val percent = (a["monthly_used_percent"] as? Number)?.toDouble()?.takeIf { it in 0.0..100.0 }
            val exhausted = a["monthly_exhausted"] == true || percent == 100.0
            val logins = OrbJSON.dictList(a["logins"]).mapNotNull { l ->
                val h = l["harness"] as? String
                if (h == null || h !in HARNESSES) return@mapNotNull null
                val status = (l["status"] as? String)?.takeIf { it in STATUSES } ?: "ok"
                val available = if (exhausted) false else l["available"] as? Boolean
                Login(h, status, l["detail"] as? String ?: "", (l["parked_until"] as? Number)?.toDouble() ?: 0.0, l["in_use"] == true, available)
            }
            val until = (a["monthly_until"] as? Number)?.toLong()?.takeIf { it in 1..Long.MAX_VALUE / 1000 }
            Account(id, a["manage"] == true, logins, exhausted, percent,
                until?.let { QuotaReset.At(it * 1000, resetKnown = a["monthly_reset_known"] == true) })
        }
        return Overview(d["ended"] == true, accounts)
    }

    fun statusLabel(login: Login, nowSec: Double = System.currentTimeMillis() / 1000.0): String = when (login.status) {
        // A parked sign-in may only have a retry deadline. The account row owns reset details.
        "monthly_used" -> "Monthly allowance used"
        "reconnect" -> "Sign in again"
        "not_eligible" -> "Account not eligible"
        "ended" -> "Pilot ended"
        else -> when {
            login.inUse -> "In use"
            !login.ready(nowSec) -> "Unavailable"
            else -> "Available"
        }
    }

    /** The account row's chip: which harnesses are connected and what needs attention. */
    fun chip(account: Account?): Chip? {
        val logins = account?.logins.orEmpty()
        if (logins.isEmpty()) return null
        val names = logins.joinToString(" + ") { NAMES[it.harness] ?: it.harness }
        fun reason(login: Login) = when {
            login.status != "ok" -> SHORT[login.status]
            login.inUse -> "in use"
            account?.monthlyExhausted == true || login.available == false -> "unavailable"
            else -> null
        }
        val reasons = logins.map(::reason).distinct()
        val shared = reasons.singleOrNull()
        if (reasons.size > 1) {
            val text = logins.joinToString(" · ") { login ->
                NAMES[login.harness].orEmpty() + reason(login)?.let { " $it" }.orEmpty()
            }
            return Chip(text, OrbQuotaLevel.Warning)
        }
        if (shared == null) return Chip(names, OrbQuotaLevel.Normal)
        val level = if (logins.first().status in setOf("ok", "monthly_used")) OrbQuotaLevel.Warning else OrbQuotaLevel.Exhausted
        return Chip("$names · $shared", level)
    }
}

/** The account row's third quota line: "AI Ultra plan · OpenCode + Pi". */
@Composable
internal fun OrbGooglePlanChip(account: OrbGooglePlan.Account?) {
    val chip = OrbGooglePlan.chip(account) ?: return
    Text(
        text = "AI Ultra plan · ${chip.text}",
        color = chip.level.color(OrbStyle.textSecondary),
        fontSize = 12.sp
    )
}

/** Per harness: the sign-in's state and one action; Connect opens the sign-in sheet. */
@Composable
internal fun OrbGooglePlanSection(
    core: OrbCore,
    accountId: String,
    overview: OrbGooglePlan.Overview,
    email: String?,
    onChanged: suspend () -> Unit
) {
    val account = overview.account(accountId) ?: return
    if (overview.ended) return
    if (!account.manage) {
        if (account.logins.any { it.status == "reconnect" }) {
            Text(OrbGooglePlan.OWNER_NOTICE, color = OrbStyle.textSecondary, fontSize = 12.sp)
        }
        return
    }
    val scope = rememberCoroutineScope()
    // Bring the account's VPN exit up while the row is open, so a Connect finds it warm.
    LaunchedEffect(accountId) {
        runCatching { core.request("/api/google-ai-plan/prepare", method = "POST", body = mapOf("provider_id" to accountId)) }
            .onFailure { if (it is CancellationException) throw it }
    }
    var connecting by remember(accountId) { mutableStateOf<String?>(null) }
    var busy by remember(accountId) { mutableStateOf(false) }
    var error by remember(accountId) { mutableStateOf("") }
    fun change(harness: String, action: String) {
        busy = true
        error = ""
        scope.launch {
            try {
                core.request("/api/google-ai-plan/logins/$action", method = "POST",
                    body = mapOf("provider_id" to accountId, "harness" to harness))
                onChanged()
            } catch (e: Throwable) {
                if (e is CancellationException) throw e
                error = providerWriteError(e, "Could not change the AI Ultra plan sign-in")
            } finally {
                busy = false
            }
        }
    }
    Column(verticalArrangement = Arrangement.spacedBy(4.dp)) {
        Text("AI Ultra plan", color = OrbStyle.textPrimary, fontSize = 13.sp, fontWeight = FontWeight.Medium)
        OrbGooglePlan.HARNESSES.forEach { harness ->
            val login = account.logins.firstOrNull { it.harness == harness }
            Row(verticalAlignment = Alignment.CenterVertically) {
                Text(
                    text = "${OrbGooglePlan.NAMES[harness]} · ${login?.let { OrbGooglePlan.statusLabel(it) } ?: "Not connected"}",
                    color = OrbStyle.textSecondary,
                    fontSize = 12.sp,
                    modifier = Modifier.weight(1f)
                )
                if (login != null && login.status != "ok" && login.status != "reconnect") {
                    TextButton(enabled = !busy, onClick = { change(harness, "clear") }) { Text("Clear") }
                }
                TextButton(enabled = !busy, onClick = { connecting = harness }) { Text(if (login == null) "Connect" else "Reconnect") }
                if (login != null) {
                    TextButton(enabled = !busy, onClick = { change(harness, "disconnect") }) { Text("Disconnect") }
                }
            }
        }
        if (error.isNotEmpty()) Text(error, color = OrbStyle.error, fontSize = 12.sp)
    }
    connecting?.let { harness ->
        OrbGooglePlanSignInSheet(core, accountId, harness, email,
            onDismiss = { connecting = null },
            onConnected = {
                connecting = null
                scope.launch { onChanged() }
            })
    }
}

/**
 * The harness's own sign-in, run on Core: open (or share) Google's link, sign in with the
 * account's Google account, then paste the address the browser ends on. Retry starts over.
 */
@OptIn(ExperimentalMaterial3Api::class)
@Composable
internal fun OrbGooglePlanSignInSheet(
    core: OrbCore,
    accountId: String,
    harness: String,
    email: String?,
    onDismiss: () -> Unit,
    onConnected: () -> Unit
) {
    val context = LocalContext.current
    val scope = rememberCoroutineScope()
    var sessionId by remember { mutableStateOf<String?>(null) }
    var url by remember { mutableStateOf<String?>(null) }
    var paste by remember { mutableStateOf("") }
    var message by remember { mutableStateOf("Starting the sign-in on Orb Core…") }
    var busy by remember { mutableStateOf(true) }
    var attempt by remember { mutableIntStateOf(0) }
    val name = OrbGooglePlan.NAMES[harness] ?: harness
    suspend fun cancelSession() {
        val sid = sessionId ?: return
        sessionId = null
        runCatching { core.request("/api/google-ai-plan/sign-in/${core.encodeComponent(sid)}", method = "DELETE") }
            .onFailure { if (it is CancellationException) throw it }
    }
    fun open(link: String) {
        runCatching { context.startActivity(Intent(Intent.ACTION_VIEW, Uri.parse(link))) }
    }
    LaunchedEffect(attempt) {
        busy = true
        url = null
        paste = ""
        try {
            val d = OrbJSON.dict(core.request("/api/google-ai-plan/sign-in", method = "POST",
                body = mapOf("provider_id" to accountId, "harness" to harness)))
            sessionId = OrbJSON.str(d, "session_id")
            url = OrbJSON.str(d, "auth_url")
            message = OrbJSON.str(d, "instructions")
                ?: "Sign in with this account's Google account, then paste the address your browser ends on."
            url?.let { open(it) }
        } catch (e: Throwable) {
            if (e is CancellationException) throw e
            message = providerWriteError(e, "Could not start the sign-in")
        } finally {
            busy = false
        }
    }
    fun dismiss() {
        scope.launch {
            cancelSession()
            onDismiss()
        }
    }
    fun submit() {
        val sid = sessionId ?: return
        busy = true
        scope.launch {
            try {
                var r = OrbJSON.dict(core.request("/api/google-ai-plan/sign-in/${core.encodeComponent(sid)}", method = "POST",
                    body = mapOf("url" to paste.trim())))
                // Core answers the paste at once and finishes in the background: poll until it ends.
                var polls = 0
                while (OrbGooglePlan.signInPhase(r) == OrbGooglePlan.SignInPhase.Completing && polls < 75) {
                    message = "Checking the sign-in…"
                    kotlinx.coroutines.delay(2_000)
                    polls += 1
                    r = OrbJSON.dict(core.request("/api/google-ai-plan/sign-in/${core.encodeComponent(sid)}"))
                }
                if (OrbGooglePlan.signInPhase(r) == OrbGooglePlan.SignInPhase.Completed) {
                    sessionId = null
                    onConnected()
                } else {
                    sessionId = null
                    message = (OrbJSON.str(r, "message") ?: "The sign-in failed.") + " Retry to start again."
                }
            } catch (e: Throwable) {
                if (e is CancellationException) throw e
                message = providerWriteError(e, "The sign-in failed")
            } finally {
                busy = false
            }
        }
    }
    ModalBottomSheet(onDismissRequest = { dismiss() }, sheetState = rememberModalBottomSheetState(skipPartiallyExpanded = true)) {
        Column(
            modifier = Modifier.fillMaxWidth().padding(horizontal = 16.dp, vertical = 12.dp),
            verticalArrangement = Arrangement.spacedBy(10.dp)
        ) {
            Text("Connect the AI Ultra plan for $name", color = Color.White, fontSize = 16.sp, fontWeight = FontWeight.SemiBold)
            if (!email.isNullOrEmpty()) Text("Google account: $email", color = OrbStyle.textSecondary, fontSize = 12.sp)
            Text(OrbGooglePlan.NOTICE, color = OrbStyle.textSecondary, fontSize = 12.sp)
            Text(message, color = OrbStyle.textSecondary, fontSize = 12.sp)
            url?.let { link ->
                Row {
                    TextButton(onClick = { open(link) }) { Text("Open Google sign-in") }
                    TextButton(onClick = {
                        val share = Intent(Intent.ACTION_SEND).apply {
                            type = "text/plain"
                            putExtra(Intent.EXTRA_TEXT, link)
                        }
                        runCatching { context.startActivity(Intent.createChooser(share, "Google sign-in")) }
                    }) { Text("Share link") }
                }
            }
            OutlinedTextField(
                value = paste,
                onValueChange = { paste = it },
                label = { Text("Address your browser ended on") },
                placeholder = { Text("http://127.0.0.1:…/oauth2callback?code=…&state=…") },
                singleLine = true,
                modifier = Modifier.fillMaxWidth()
            )
            Row {
                TextButton(enabled = !busy && sessionId != null && paste.isNotBlank(), onClick = { submit() }) {
                    Text(if (busy && sessionId != null) "Connecting…" else "Connect")
                }
                TextButton(enabled = !busy, onClick = {
                    scope.launch {
                        cancelSession()
                        attempt += 1
                    }
                }) { Text("Retry") }
                TextButton(onClick = { dismiss() }) { Text("Cancel") }
            }
        }
    }
}

/** One action per sign-in, scoped to accounts the viewer can manage. */
@Composable
internal fun OrbPlanReconnect(
    core: OrbCore,
    account: OrbGooglePlan.Account?,
    harness: String,
    label: String?,
    onChanged: () -> Unit,
) {
    if (account == null || !account.manage || account.logins.none { it.harness == harness && it.status == "reconnect" }) return
    var signingIn by remember(account.id, harness) { mutableStateOf(false) }
    TextButton(onClick = { signingIn = true }) {
        Text("Reconnect ${OrbGooglePlan.NAMES[harness]}" + label?.let { " · $it" }.orEmpty(), color = OrbStyle.error)
    }
    if (signingIn) OrbGooglePlanSignInSheet(core, account.id, harness, label,
        onDismiss = { signingIn = false }, onConnected = { signingIn = false; onChanged() })
}

@Composable
internal fun OrbPlanRecovery(
    core: OrbCore,
    harness: String,
    canSend: Boolean,
    onRetry: () -> Unit,
    onPicker: (String?) -> Unit,
) {
    var revision by remember { mutableIntStateOf(0) }
    var view by remember { mutableStateOf<Pair<OrbGooglePlan.Overview, List<OrbRow>>?>(null) }
    var failed by remember { mutableStateOf(false) }
    val owner = LocalLifecycleOwner.current
    LaunchedEffect(owner, core, revision) {
        owner.lifecycle.repeatOnLifecycle(Lifecycle.State.STARTED) {
            failed = false
            try {
                val overview = OrbGooglePlan.parseOverview(core.request("/api/google-ai-plan"))
                view = overview to core.fetchRows("/api/ai/providers", "providers")
            } catch (e: CancellationException) {
                throw e
            } catch (_: Exception) {
                failed = true
            }
        }
    }
    Column(modifier = Modifier.fillMaxWidth().padding(12.dp), verticalArrangement = Arrangement.spacedBy(4.dp)) {
        val name = OrbGooglePlan.NAMES[harness]
        Text("Google AI Ultra · $name", color = OrbStyle.textPrimary, fontWeight = FontWeight.SemiBold)
        if (failed) {
            Text("Could not check sign-ins.", color = OrbStyle.error)
            TextButton(onClick = { revision++ }) { Text("Retry check") }
        } else if (view == null) {
            OrbSkeletonRow()
        } else view?.let { (overview, providers) ->
            val pool = overview.pool(harness, providers)
            Text(when {
                overview.ended -> "The Google AI Ultra pilot has ended."
                pool.available > 0 -> "$name has ${pool.available} available sign-ins."
                pool.reconnect.isNotEmpty() -> "No available sign-ins. ${pool.reconnect.size} need reconnection."
                else -> "No sign-ins are available. Check AI Ultra under Inference."
            }, color = OrbStyle.textSecondary)
            if (!overview.ended) {
                pool.reconnect.forEach { account ->
                    val row = providers.firstOrNull { it.id == account.id } ?: return@forEach
                    val display = splitProviderDisplayName(row, providers)
                    if (account.manage) {
                        OrbPlanReconnect(core, account, harness, display.account.ifEmpty { display.title }) { revision++ }
                    } else {
                        Text("${display.title} · ${OrbGooglePlan.OWNER_NOTICE}", color = OrbStyle.textSecondary)
                    }
                }
                if (pool.available > 0) TextButton(enabled = canSend, onClick = onRetry) { Text("Resume mission") }
                if (harness == "opencode" && overview.pool("pi", providers).available > 0) {
                    TextButton(enabled = canSend, onClick = { onPicker("pi") }) { Text("Switch to Pi…") }
                }
            }
        }
        TextButton(enabled = canSend, onClick = { onPicker(null) }) { Text("Change model") }
    }
}

@Composable
internal fun OrbPlanCounts(
    overview: OrbGooglePlan.Overview,
    providers: List<OrbRow>,
    usage: Map<String, OrbDict>,
) {
    val google = providers.filter { it.str("provider_type") == "antigravity" && effectiveProviderEnabled(it) }
    if (google.isEmpty()) return
    Column(modifier = Modifier.fillMaxWidth().padding(12.dp), verticalArrangement = Arrangement.spacedBy(4.dp)) {
        val gemini = google.mapNotNull { provider ->
            providerQuotaWindows(usage[provider.id]).filter { it.label.startsWith("Gemini", ignoreCase = true) }
                .takeIf { it.isNotEmpty() }
        }
        if (gemini.isNotEmpty()) {
            val left = gemini.count { windows -> windows.none { OrbQuotaLevel.of(it.used) == OrbQuotaLevel.Exhausted } }
            Text("Antigravity · Gemini quota remaining on $left of ${gemini.size}", color = OrbStyle.textSecondary)
        }
        OrbGooglePlan.HARNESSES.forEach { h ->
            val pool = overview.pool(h, google)
            Text("AI Ultra · ${OrbGooglePlan.NAMES[h]} · ${pool.available} of ${pool.configured} sign-ins available",
                color = if (pool.available == 0 && pool.reconnect.isNotEmpty()) OrbStyle.error else OrbStyle.textSecondary)
        }
    }
}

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

/**
 * Google AI Ultra plan sign-ins per Antigravity account (Google's third-party pilot until
 * 9 January 2027): up to one for OpenCode and one for Pi, made with the harness's own login on
 * Core, lent to one turn at a time. Core owns the state (`GET /api/google-ai-plan`); the plan's
 * models reach the pickers through Core's model catalog. Mirrors desktop `googleAiPlan.ts`.
 */
internal object OrbGooglePlan {
    const val NOTICE =
        "Google's Unpaid Services terms apply: Google may log, review and use these prompts and code to improve its products."
    val HARNESSES = listOf("opencode", "pi")
    val NAMES = mapOf("opencode" to "OpenCode", "pi" to "Pi")
    private val STATUSES = setOf("ok", "monthly_used", "reconnect", "not_eligible", "ended")
    private val SHORT = mapOf(
        "ok" to "available", "monthly_used" to "monthly used", "reconnect" to "sign in again",
        "not_eligible" to "not eligible", "ended" to "ended",
    )

    data class Login(val harness: String, val status: String, val detail: String = "", val parkedUntil: Double = 0.0, val inUse: Boolean = false)
    data class Account(val id: String, val manage: Boolean, val logins: List<Login>)
    data class Overview(val ended: Boolean = false, val accounts: List<Account> = emptyList()) {
        fun account(id: String): Account? = accounts.firstOrNull { it.id == id }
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
            val logins = OrbJSON.dictList(a["logins"]).mapNotNull { l ->
                val h = l["harness"] as? String
                if (h == null || h !in HARNESSES) return@mapNotNull null
                val status = (l["status"] as? String)?.takeIf { it in STATUSES } ?: "ok"
                Login(h, status, l["detail"] as? String ?: "", (l["parked_until"] as? Number)?.toDouble() ?: 0.0, l["in_use"] == true)
            }
            Account(id, a["manage"] == true, logins)
        }
        return Overview(d["ended"] == true, accounts)
    }

    fun statusLabel(login: Login, nowSec: Double = System.currentTimeMillis() / 1000.0): String = when (login.status) {
        "monthly_used" -> {
            val secs = login.parkedUntil - nowSec
            val days = (secs / 86400).toInt()
            val whenText = login.detail.ifEmpty {
                when {
                    secs <= 0 -> ""
                    days >= 1 -> "$days day${if (days == 1) "" else "s"}"
                    else -> "${maxOf(1, kotlin.math.ceil(secs / 3600).toInt())} h"
                }
            }
            if (whenText.isEmpty()) "Monthly allowance used" else "Monthly allowance used · resets in $whenText"
        }
        "reconnect" -> "Sign in again"
        "not_eligible" -> "Account not eligible"
        "ended" -> "Pilot ended"
        else -> if (login.inUse) "Available · in use" else "Available"
    }

    /** The account row's chip: which harnesses are connected and what needs attention. */
    fun chip(account: Account?): Chip? {
        val logins = account?.logins.orEmpty()
        if (logins.isEmpty()) return null
        val names = logins.joinToString(" + ") { NAMES[it.harness] ?: it.harness }
        val off = logins.filter { it.status != "ok" }
        if (off.isEmpty()) return Chip(names, OrbQuotaLevel.Normal)
        val first = off.first()
        if (off.size < logins.size) return Chip("$names · ${NAMES[first.harness]} ${SHORT[first.status]}", OrbQuotaLevel.Warning)
        return Chip("$names · ${SHORT[first.status]}", if (first.status == "monthly_used") OrbQuotaLevel.Warning else OrbQuotaLevel.Exhausted)
    }
}

/** The account row's third quota line: "AI Ultra plan · OpenCode + Pi". */
@Composable
internal fun OrbGooglePlanChip(account: OrbGooglePlan.Account?) {
    val chip = OrbGooglePlan.chip(account) ?: return
    Text(
        text = "AI Ultra plan · ${chip.text}",
        color = chip.level.color(OrbStyle.textSecondary),
        fontSize = 12.sp,
        maxLines = 1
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
    if (!account.manage || overview.ended) return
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
private fun OrbGooglePlanSignInSheet(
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

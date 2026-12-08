package sh.sandboxed.dashboard.orb

import android.content.Intent
import android.net.Uri
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.ExperimentalLayoutApi
import androidx.compose.foundation.layout.FlowRow
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.padding
import androidx.compose.material3.AlertDialog
import androidx.compose.material3.HorizontalDivider
import androidx.compose.material3.LinearProgressIndicator
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberCoroutineScope
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.platform.testTag
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import kotlinx.coroutines.launch

/**
 * The Google accounts behind the Colab machine provider (admin only), as Core
 * reports them at `/api/managed-machines/providers/colab/accounts`. Mirrors the
 * desktop's colabAccountsModel.ts / ColabAccounts.tsx; shared cases in
 * shared/orb-spec/fixtures/colab-accounts.json.
 */
data class ColabAccountQuota(
    val ccuMilli: Int,
    val planCcuMilli: Int,
    val burnMilliPerHour: Int,
    val eligibleGpus: List<String>,
    val eligibleTpus: List<String>,
)

data class ColabAccount(
    val email: String,
    val priority: Int,
    val usable: Boolean,
    val needsLogin: Boolean,
    val disabled: Boolean,
    val cooldownSecs: Int,
    val lastError: String,
    val tier: String?,
    val quota: ColabAccountQuota? = null,
    val runtimes30d: Int,
    val live: Int,
    val estimatedCents30d: Int,
)

data class ColabAccountsResponse(
    val accounts: List<ColabAccount>,
    val supportsOrder: Boolean,
    val supportsDisable: Boolean,
)

object OrbColabAccounts {
    private const val BASE = "/api/managed-machines/providers/colab/accounts"
    private const val TPU_BURN_MILLI_PER_HOUR = 5370

    fun parse(d: OrbDict?): ColabAccountsResponse {
        val rows = (d?.get("accounts") as? List<*>).orEmpty().mapNotNull { OrbJSON.dict(it) }
        return ColabAccountsResponse(
            accounts = rows.map { a ->
                val usage = OrbJSON.dict(a["usage"])
                val q = OrbJSON.dict(a["quota"])
                val quota = q?.let {
                    ColabAccountQuota(
                        ccuMilli = OrbJSON.int(it, "ccu_milli") ?: 0,
                        planCcuMilli = OrbJSON.int(it, "plan_ccu_milli") ?: 0,
                        burnMilliPerHour = OrbJSON.int(it, "burn_milli_per_hour") ?: 0,
                        eligibleGpus = (it["eligible_gpus"] as? List<*>).orEmpty().mapNotNull { g -> g as? String },
                        eligibleTpus = (it["eligible_tpus"] as? List<*>).orEmpty().mapNotNull { t -> t as? String },
                    )
                }
                ColabAccount(
                    email = OrbJSON.str(a, "email").orEmpty(),
                    priority = OrbJSON.int(a, "priority") ?: 0,
                    usable = OrbJSON.bool(a, "usable") ?: false,
                    needsLogin = OrbJSON.bool(a, "needs_login") ?: false,
                    disabled = OrbJSON.bool(a, "disabled") ?: false,
                    cooldownSecs = OrbJSON.int(a, "cooldown_secs") ?: 0,
                    lastError = OrbJSON.str(a, "last_error").orEmpty(),
                    tier = OrbJSON.str(a, "tier"),
                    quota = quota,
                    runtimes30d = OrbJSON.int(usage, "runtimes_30d") ?: 0,
                    live = OrbJSON.int(usage, "live") ?: 0,
                    estimatedCents30d = OrbJSON.int(usage, "estimated_cents_30d") ?: 0,
                )
            },
            supportsOrder = OrbJSON.bool(d, "supports_order") ?: false,
            supportsDisable = OrbJSON.bool(d, "supports_disable") ?: false,
        )
    }

    fun status(a: ColabAccount): String = when {
        a.disabled -> "disabled"
        a.needsLogin -> "needs_login"
        a.cooldownSecs > 0 -> "cooldown"
        !a.usable -> "unavailable"
        a.quota != null && a.quota.ccuMilli <= 0 -> "exhausted"
        else -> "ready"
    }

    /** "2 h 5 min", "14 min", "<1 min". */
    fun cooldownLabel(secs: Int): String {
        val minutes = secs / 60
        if (minutes < 1) return "<1 min"
        val h = minutes / 60
        val m = minutes % 60
        return if (h > 0) (if (m > 0) "$h h $m min" else "$h h") else "$m min"
    }

    fun statusLabel(a: ColabAccount): String = when (status(a)) {
        "disabled" -> "Disabled"
        "needs_login" -> "Sign in again"
        "cooldown" -> "Cooling down · ${cooldownLabel(a.cooldownSecs)}"
        "exhausted" -> "Out of compute units"
        "ready" -> "Ready"
        else -> "Unavailable"
    }

    fun hasPaidAccess(quota: ColabAccountQuota?): Boolean {
        if (quota == null) return false
        if (quota.ccuMilli > 0 || quota.eligibleTpus.isNotEmpty()) return true
        return quota.eligibleGpus.any {
            val up = it.uppercase()
            up != "T4" && up != "NONE"
        }
    }

    fun tierLabel(tier: String?, quota: ColabAccountQuota? = null, usable: Boolean = false): String? = when (tier) {
        "SUBSCRIPTION_TIER_PRO_PLUS" -> "Colab Pro+"
        "SUBSCRIPTION_TIER_PRO" -> "Colab Pro"
        "SUBSCRIPTION_TIER_NONE", "SUBSCRIPTION_TIER_FREE" -> when {
            hasPaidAccess(quota) -> "Paid"
            quota == null && usable -> null
            else -> "Free"
        }
        else -> null
    }

    fun formatCcu(milli: Int): String {
        if (milli <= 0) return "0"
        if (milli >= 100_000) return String.format(java.util.Locale.US, "%,d", Math.round(milli / 1000.0))
        val tenths = Math.round(milli / 100.0) / 10.0
        val raw = String.format(java.util.Locale.US, "%.1f", tenths)
        return if (raw.endsWith(".0")) raw.dropLast(2) else raw
    }

    fun tpuHours(quota: ColabAccountQuota?): Int {
        if (quota == null || quota.ccuMilli <= 0 || quota.eligibleTpus.isEmpty()) return 0
        return quota.ccuMilli / TPU_BURN_MILLI_PER_HOUR
    }

    fun quotaUsedPct(quota: ColabAccountQuota?): Int? {
        if (quota == null) return null
        if (quota.ccuMilli <= 0 || quota.planCcuMilli <= 0) return 100
        val used = maxOf(0, quota.planCcuMilli - quota.ccuMilli)
        return ((used * 100.0) / quota.planCcuMilli).let { Math.round(it).toInt().coerceIn(0, 100) }
    }

    fun quotaSummary(quota: ColabAccountQuota?): String? {
        if (quota == null) return null
        if (quota.ccuMilli <= 0) return "0 CCU left · Free T4/CPU only"
        val left = formatCcu(quota.ccuMilli)
        val base = if (quota.planCcuMilli > 0 && quota.ccuMilli < quota.planCcuMilli) {
            "$left / ${formatCcu(quota.planCcuMilli)} CCU left"
        } else {
            "$left CCU left"
        }
        val parts = mutableListOf(base)
        val tpuH = tpuHours(quota)
        if (tpuH > 0) parts += "≈$tpuH h TPU"
        if (quota.burnMilliPerHour > 0) parts += "${formatCcu(quota.burnMilliPerHour)} CCU/h active"
        return parts.joinToString(" · ")
    }

    fun usageLine(a: ColabAccount): String {
        if (a.runtimes30d == 0) return "No runtimes in 30 days"
        val parts = mutableListOf("${a.runtimes30d} runtime${if (a.runtimes30d == 1) "" else "s"}")
        if (a.live > 0) parts += "${a.live} live"
        if (a.estimatedCents30d > 0) parts += "≈$" + String.format(java.util.Locale.US, "%.2f", a.estimatedCents30d / 100.0)
        return parts.joinToString(" · ") + " in 30 days"
    }

    /** `list` in the order `emails` gives, priorities renumbered from 1. */
    fun applyOrder(list: List<ColabAccount>, emails: List<String>): List<ColabAccount> {
        val rank = emails.withIndex().associate { it.value to it.index }
        return list.sortedBy { rank[it.email] ?: it.priority }.mapIndexed { i, a -> a.copy(priority = i + 1) }
    }

    suspend fun list(core: OrbCore) = parse(OrbJSON.dict(core.request(BASE)))
    private suspend fun post(core: OrbCore, path: String, body: Map<String, Any?>) =
        parse(OrbJSON.dict(core.request("$BASE$path", method = "POST", body = body)))
    suspend fun startLogin(core: OrbCore, email: String?): String? =
        OrbJSON.str(OrbJSON.dict(core.request("$BASE/login", method = "POST", body = mapOf("email" to (email ?: "")))), "url")
    suspend fun finishLogin(core: OrbCore, url: String) = post(core, "/callback", mapOf("url" to url))
    suspend fun reset(core: OrbCore, email: String) = post(core, "/reset", mapOf("email" to email))
    suspend fun remove(core: OrbCore, email: String) = post(core, "/remove", mapOf("email" to email))
    suspend fun setDisabled(core: OrbCore, email: String, disabled: Boolean) = post(core, "/disable", mapOf("email" to email, "disabled" to disabled))
    suspend fun order(core: OrbCore, emails: List<String>) = post(core, "/order", mapOf("emails" to emails))
}

/** Account list under the Colab provider row: the same pills as Inference accounts. */
@OptIn(ExperimentalLayoutApi::class)
@Composable
internal fun OrbColabAccountsSection(core: OrbCore) {
    val scope = rememberCoroutineScope()
    val context = LocalContext.current
    var data by remember { mutableStateOf<ColabAccountsResponse?>(null) }
    var loadError by remember { mutableStateOf<String?>(null) }
    var actionError by remember { mutableStateOf<String?>(null) }
    var retry by remember { mutableStateOf<(() -> Unit)?>(null) }
    var loginFor by remember { mutableStateOf<String?>(null) }
    var loginOpen by remember { mutableStateOf(false) }
    var loginUrl by remember { mutableStateOf<String?>(null) }
    var pasted by remember { mutableStateOf("") }
    var loginBusy by remember { mutableStateOf(false) }
    var removing by remember { mutableStateOf<ColabAccount?>(null) }

    fun load() {
        scope.launch {
            try { data = OrbColabAccounts.list(core); loadError = null }
            catch (e: Throwable) { loadError = OrbManagedMachines.errorMessage(e) }
        }
    }
    LaunchedEffect(Unit) { load() }

    /** Show `next` at once; keep Core's answer or put the previous list back. */
    fun optimistic(next: ColabAccountsResponse, failure: String, again: () -> Unit, save: suspend () -> ColabAccountsResponse) {
        val previous = data
        actionError = null
        data = next
        scope.launch {
            try { data = save() }
            catch (e: Throwable) { data = previous; actionError = "$failure: ${OrbManagedMachines.errorMessage(e)}"; retry = again }
        }
    }

    fun move(a: ColabAccount, to: Int) {
        val cur = data ?: return
        val emails = cur.accounts.map { it.email }.toMutableList()
        val from = emails.indexOf(a.email)
        if (from < 0 || to < 0 || to >= emails.size || to == from) return
        emails.add(to, emails.removeAt(from))
        optimistic(cur.copy(accounts = OrbColabAccounts.applyOrder(cur.accounts, emails)),
            "Could not change the order of Colab accounts", { move(a, to) }) { OrbColabAccounts.order(core, emails) }
    }
    fun setDisabled(a: ColabAccount, disabled: Boolean) {
        val cur = data ?: return
        optimistic(cur.copy(accounts = cur.accounts.map { if (it.email == a.email) it.copy(disabled = disabled, usable = !disabled && it.usable) else it }),
            "Could not ${if (disabled) "disable" else "enable"} ${a.email}", { setDisabled(a, disabled) }) { OrbColabAccounts.setDisabled(core, a.email, disabled) }
    }
    fun reset(a: ColabAccount) {
        val cur = data ?: return
        optimistic(cur.copy(accounts = cur.accounts.map { if (it.email == a.email) it.copy(cooldownSecs = 0, lastError = "", usable = !it.needsLogin && !it.disabled) else it }),
            "Could not clear the cooldown of ${a.email}", { reset(a) }) { OrbColabAccounts.reset(core, a.email) }
    }
    fun beginLogin(email: String?) {
        loginFor = email; loginOpen = true; loginUrl = null; pasted = ""; actionError = null
        scope.launch {
            try {
                val url = OrbColabAccounts.startLogin(core, email) ?: throw OrbError("colab-api returned no sign-in link")
                loginUrl = url
                runCatching { context.startActivity(Intent(Intent.ACTION_VIEW, Uri.parse(url))) }
            } catch (e: Throwable) { actionError = OrbManagedMachines.errorMessage(e); loginOpen = false }
        }
    }

    Column(
        modifier = Modifier.fillMaxWidth().padding(horizontal = 16.dp, vertical = 6.dp).testTag("managed.colab.accounts"),
        verticalArrangement = Arrangement.spacedBy(8.dp)
    ) {
        Row(verticalAlignment = Alignment.CenterVertically, modifier = Modifier.fillMaxWidth()) {
            Column(modifier = Modifier.weight(1f)) {
                Text("Google accounts", color = Color.White, fontSize = 13.sp, fontWeight = FontWeight.Medium)
                val d = data
                Text(
                    when {
                        d == null -> if (loadError != null) "Could not read the account pool" else "Loading…"
                        d.accounts.isEmpty() -> "No account yet"
                        else -> "${d.accounts.count { OrbColabAccounts.status(it) == "ready" }} of ${d.accounts.size} ready · tried in this order"
                    },
                    color = OrbStyle.textSecondary, fontSize = 12.sp
                )
            }
            OrbProviderPill("Add account") { beginLogin(null) }
        }
        loadError?.takeIf { data == null }?.let { Text(it, color = OrbStyle.warning, fontSize = 12.sp) }
        actionError?.let { msg ->
            Row(verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                Text(msg, color = OrbStyle.warning, fontSize = 12.sp, modifier = Modifier.weight(1f))
                retry?.let { again -> OrbProviderPill("Retry") { actionError = null; retry = null; again() } }
            }
        }
        val d = data
        d?.accounts?.forEachIndexed { index, a ->
            val status = OrbColabAccounts.status(a)
            val usedPct = OrbColabAccounts.quotaUsedPct(a.quota)
            val qText = OrbColabAccounts.quotaSummary(a.quota)
            Column(verticalArrangement = Arrangement.spacedBy(4.dp), modifier = Modifier.testTag("managed.colab.account.${a.email}")) {
                Text(a.email, color = if (a.disabled) OrbStyle.textMuted else Color.White, fontSize = 13.sp, maxLines = 1, overflow = TextOverflow.Ellipsis)
                Text(
                    listOfNotNull(
                        if (status == "ready") null else OrbColabAccounts.statusLabel(a),
                        OrbColabAccounts.tierLabel(a.tier, a.quota, a.usable && !a.needsLogin && !a.disabled),
                        OrbColabAccounts.usageLine(a),
                    ).joinToString(" · "),
                    color = when (status) {
                        "exhausted" -> OrbStyle.error
                        "needs_login", "cooldown" -> OrbStyle.warning
                        else -> OrbStyle.textSecondary
                    },
                    fontSize = 12.sp
                )
                if (usedPct != null && qText != null) {
                    val barColor = when {
                        usedPct >= 100 -> OrbStyle.error
                        usedPct >= 80 -> OrbStyle.warning
                        else -> OrbStyle.inboxBlue
                    }
                    Row(verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(8.dp), modifier = Modifier.fillMaxWidth()) {
                        LinearProgressIndicator(
                            progress = { (usedPct / 100f).coerceIn(0f, 1f) },
                            color = barColor,
                            trackColor = OrbStyle.border,
                            modifier = Modifier.weight(1f)
                        )
                        Text(qText, color = if (usedPct >= 100) OrbStyle.error else OrbStyle.textSecondary, fontSize = 11.sp)
                    }
                }
                if (status != "ready" && a.lastError.isNotEmpty()) Text(a.lastError, color = OrbStyle.textSecondary, fontSize = 11.sp, maxLines = 2, overflow = TextOverflow.Ellipsis)
                FlowRow(horizontalArrangement = Arrangement.spacedBy(6.dp), verticalArrangement = Arrangement.spacedBy(6.dp)) {
                    OrbProviderPill(if (status == "needs_login") "Reconnect" else "Re-authenticate") { beginLogin(a.email) }
                    if (status == "cooldown") OrbProviderPill("Clear cooldown") { reset(a) }
                    if (d.supportsOrder && d.accounts.size > 1) {
                        if (index > 0) OrbProviderPill("Try earlier") { move(a, index - 1) }
                        if (index < d.accounts.lastIndex) OrbProviderPill("Try later") { move(a, index + 1) }
                    }
                    if (d.supportsDisable) OrbProviderPill(if (a.disabled) "Enable" else "Disable") { setDisabled(a, !a.disabled) }
                    OrbProviderPill("Remove…") { removing = a }
                }
            }
            if (index < d.accounts.lastIndex) HorizontalDivider(color = OrbStyle.border)
        }
        if (d != null && !d.supportsOrder) {
            Text("Order and disable need a newer colab-api on Core’s host; accounts are tried in the order they were added.", color = OrbStyle.textMuted, fontSize = 11.sp)
        }
    }

    if (loginOpen) {
        AlertDialog(
            onDismissRequest = { if (!loginBusy) loginOpen = false },
            title = { Text(loginFor?.let { "Reconnect $it" } ?: "Add a Google account to Colab") },
            text = {
                Column(verticalArrangement = Arrangement.spacedBy(10.dp)) {
                    Text(
                        if (loginUrl == null) "Starting the sign-in…"
                        else "Sign in with the Google account in the browser. The page it lands on (127.0.0.1:8790) does not load: copy its full address and paste it here.",
                        color = OrbStyle.textSecondary, fontSize = 12.sp
                    )
                    loginUrl?.let { url -> OrbProviderPill("Open sign-in page") { runCatching { context.startActivity(Intent(Intent.ACTION_VIEW, Uri.parse(url))) } } }
                    OrbMiniField("Address after sign-in", pasted, enabled = loginUrl != null && !loginBusy) { pasted = it }
                }
            },
            confirmButton = {
                TextButton(enabled = !loginBusy && pasted.isNotBlank(), onClick = {
                    loginBusy = true
                    scope.launch {
                        try { data = OrbColabAccounts.finishLogin(core, pasted.trim()); loginOpen = false }
                        catch (e: Throwable) { actionError = OrbManagedMachines.errorMessage(e) }
                        finally { loginBusy = false }
                    }
                }) { Text(if (loginBusy) "Submitting…" else "Submit") }
            },
            dismissButton = { TextButton(enabled = !loginBusy, onClick = { loginOpen = false }) { Text("Cancel") } }
        )
    }

    removing?.let { a ->
        AlertDialog(
            onDismissRequest = { removing = null },
            title = { Text("Remove ${a.email}?") },
            text = { Text("Core stops renting Colab runtimes with this account and colab-api forgets its sign-in. Add it again to use it.") },
            confirmButton = {
                TextButton(onClick = {
                    removing = null
                    scope.launch {
                        try { data = OrbColabAccounts.remove(core, a.email) }
                        catch (e: Throwable) { actionError = "Could not remove ${a.email}: ${OrbManagedMachines.errorMessage(e)}"; retry = null }
                    }
                }) { Text("Remove", color = OrbStyle.error) }
            },
            dismissButton = { TextButton(onClick = { removing = null }) { Text("Cancel") } }
        )
    }
}

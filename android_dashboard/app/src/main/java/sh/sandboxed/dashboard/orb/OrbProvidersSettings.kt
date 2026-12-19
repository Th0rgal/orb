package sh.sandboxed.dashboard.orb

import android.content.Context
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
import androidx.compose.material3.AlertDialog
import androidx.compose.material3.CircularProgressIndicator
import androidx.compose.material3.ExperimentalMaterial3Api
import androidx.compose.material3.HorizontalDivider
import androidx.compose.material3.Icon
import androidx.compose.material3.ModalBottomSheet
import androidx.compose.material3.Switch
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.material3.pulltorefresh.PullToRefreshBox
import androidx.compose.material3.rememberModalBottomSheetState
import androidx.compose.runtime.Composable
import androidx.compose.ui.semantics.semantics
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
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.Job
import kotlinx.coroutines.async
import kotlinx.coroutines.coroutineScope
import kotlinx.coroutines.delay
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.isActive
import kotlinx.coroutines.launch
import kotlin.math.roundToInt

/** Provider directory hint preference & constants. Spec: shared/orb-spec/fixtures/provider-directory-hint.json. */
internal object OrbProviderDirectoryHint {
    private const val PREFS_NAME = "orb_ui_prefs"
    const val STORAGE_KEY = "orb.providerDirectoryHints"
    const val DEFAULT_ENABLED = true
    const val URL = "https://mozhenzhen.com/go/orb"
    const val COPY = "Compare model prices & check API authenticity on Mozhenzhen"
    const val SETTING_TITLE = "Provider directory link"
    const val SETTING_DESCRIPTION = "Show the Mozhenzhen model pricing and API authenticity link in provider setup."

    fun resolveEnabled(stored: Boolean?): Boolean = stored ?: DEFAULT_ENABLED

    private val _enabled = MutableStateFlow(DEFAULT_ENABLED)
    val enabled: StateFlow<Boolean> = _enabled
    @Volatile private var loaded = false

    fun ensureLoaded(context: Context) {
        if (loaded) return
        val prefs = context.applicationContext.getSharedPreferences(PREFS_NAME, Context.MODE_PRIVATE)
        val stored = if (prefs.contains(STORAGE_KEY)) prefs.getBoolean(STORAGE_KEY, DEFAULT_ENABLED) else null
        _enabled.value = resolveEnabled(stored)
        loaded = true
    }

    fun setEnabled(context: Context, value: Boolean) {
        val prefs = context.applicationContext.getSharedPreferences(PREFS_NAME, Context.MODE_PRIVATE)
        prefs.edit().putBoolean(STORAGE_KEY, value).apply()
        _enabled.value = value
        loaded = true
    }
}

/** Anthropic unified rate-limit badge. Spec: shared/orb-spec/fixtures/usage-limit-status.json. */
internal data class UsageLimitStatus(val tone: String, val label: String)

private val usageLimitClaims = mapOf(
    "five_hour" to ("5h" to "unified_5h_utilization"),
    "seven_day" to ("weekly" to "unified_7d_utilization"),
    "seven_day_opus" to ("weekly Opus" to null),
    "seven_day_sonnet" to ("weekly Sonnet" to null),
)

/** Same mapping as desktop `usageLimitStatus` and iOS `OrbUsageLimitStatus`; null = show nothing. */
internal fun usageLimitStatus(detail: OrbDict?, nowSec: Double = System.currentTimeMillis() / 1000.0): UsageLimitStatus? {
    val status = OrbJSON.str(detail, "unified_status")?.trim()?.lowercase() ?: ""
    val claimKey = OrbJSON.str(detail, "unified_representative_claim")?.trim()?.lowercase() ?: ""
    val usedKey = usageLimitClaims[claimKey]?.second
    val used = usedKey?.let { OrbJSON.double(detail, it) }?.takeIf { it.isFinite() }
    val left = OrbJSON.double(detail, "unified_reset")?.minus(nowSec)
    val hasReset = left != null && left.isFinite() && left > 0.0
    return OrbKernel.usageLimitBadge(
        status = status,
        claim = claimKey,
        hasUtilization = used != null,
        utilizationPct = used?.let { (it * 100.0).roundToInt() } ?: 0,
        hasReset = hasReset,
        resetRemSecs = if (hasReset) left!!.toLong() else 0L
    )
}

internal fun codexWindowLabel(
    minutes: Double?,
    fallback: String,
    otherMinutes: Double? = null,
    explicitLabel: String? = null
): String {
    val trimmed = explicitLabel?.trim()
    if (!trimmed.isNullOrEmpty()) return trimmed
    if (minutes == null || !minutes.isFinite() || minutes <= 0.0) return fallback
    val mins = minutes.roundToInt()
    val base = when {
        mins == 10080 -> "Weekly"
        mins >= 1440 && mins % 1440 == 0 -> "${mins / 1440}d"
        mins >= 60 && mins % 60 == 0 -> "${mins / 60}h"
        else -> "${mins}m"
    }
    return if (otherMinutes != null && otherMinutes.isFinite() && otherMinutes > 0.0 && otherMinutes.roundToInt() == mins) {
        "$base (secondary)"
    } else {
        base
    }
}

internal sealed interface QuotaReset {
    data class At(val millis: Long, val resetKnown: Boolean = true) : QuotaReset
    data class In(val duration: String) : QuotaReset
}

internal data class OrbQuotaWindow(val label: String, val used: Double, val reset: QuotaReset? = null)

private val quotaDuration = Regex("""(?:\d+(?:\.\d+)?(?:ms|s|m|h|d)\s*)+""", RegexOption.IGNORE_CASE)

private fun quotaReset(raw: Any?): QuotaReset? {
    val value = when (raw) {
        is Number -> raw.toDouble()
        is String -> {
            val text = raw.trim()
            if (quotaDuration.matches(text)) return QuotaReset.In(text)
            text.toDoubleOrNull() ?: return OrbJSON.dateEpochMs(text)?.takeIf { it > 0 }?.let { QuotaReset.At(it) }
        }
        else -> return null
    }
    val millis = if (value < 1e12) value * 1000 else value
    return millis.takeIf { it >= 1 && it < Long.MAX_VALUE.toDouble() }?.let { QuotaReset.At(it.toLong()) }
}

internal fun providerQuotaWindows(detail: OrbDict?): List<OrbQuotaWindow> {
    if (detail == null) return emptyList()
    val result = mutableListOf<OrbQuotaWindow>()
    fun add(label: String, key: String, resetKey: String, scale: Double = 100.0, remaining: Boolean = false) {
        val raw = OrbJSON.double(detail, key) ?: return
        if (!raw.isFinite()) return
        val ratio = if (remaining) 1.0 - (raw / scale) else raw / scale
        result.add(OrbQuotaWindow(label, ratio.coerceIn(0.0, 1.0), quotaReset(detail[resetKey])))
    }
    add("5h", "unified_5h_utilization", "unified_5h_reset", scale = 1.0)
    add("Weekly", "unified_7d_utilization", "unified_7d_reset", scale = 1.0)
    val primaryMins = OrbJSON.double(detail, "codex_primary_window_minutes")
    val secondaryMins = OrbJSON.double(detail, "codex_secondary_window_minutes")
    if ((primaryMins ?: 1.0) != 0.0) {
        add(
            codexWindowLabel(primaryMins, "Primary", explicitLabel = OrbJSON.str(detail, "codex_primary_window_label")),
            "codex_primary_used_percent", "codex_primary_reset_at"
        )
    }
    if ((secondaryMins ?: 1.0) != 0.0) {
        val otherMins = if (OrbJSON.double(detail, "codex_primary_used_percent") != null) primaryMins else null
        add(
            codexWindowLabel(
                secondaryMins,
                "Secondary",
                otherMinutes = otherMins,
                explicitLabel = OrbJSON.str(detail, "codex_secondary_window_label")
            ),
            "codex_secondary_used_percent", "codex_secondary_reset_at"
        )
    }
    add("Credits", "xai_credit_used_percent", "xai_credit_reset")
    val kimiWindows = OrbJSON.dictList(detail["kimi_windows"])
    if (kimiWindows.isEmpty()) {
        add("5h", "kimi_5h_used_percent", "kimi_5h_reset")
        add("Weekly", "kimi_weekly_used_percent", "kimi_weekly_reset")
    } else {
        for (w in kimiWindows) {
            val pct = OrbJSON.double(w, "used_percent") ?: continue
            if (pct.isFinite()) {
                val lbl = OrbJSON.str(w, "label") ?: "Window"
                result.add(OrbQuotaWindow(lbl, (pct / 100.0).coerceIn(0.0, 1.0), quotaReset(w["reset_at"])))
            }
        }
    }
    add("5h", "minimax_interval_remaining_percent", "minimax_interval_reset", remaining = true)
    add("Weekly", "minimax_weekly_remaining_percent", "minimax_weekly_reset", remaining = true)
    add("5h", "zai_5h_used_percent", "zai_5h_reset")
    add("Weekly", "zai_weekly_used_percent", "zai_weekly_reset")
    if (detail["zai_5h_used_percent"] == null && detail["zai_weekly_used_percent"] == null) {
        add("Tokens", "zai_tokens_percentage", "zai_tokens_reset")
    }
    add("5h", "muse_5h_used_percent", "muse_5h_reset")
    add("Weekly", "muse_weekly_used_percent", "muse_weekly_reset")
    add("Monthly", "mistral_monthly_used_percent", "mistral_monthly_reset")
    for (key in listOf("antigravity_windows", "anthropic_model_windows")) {
        for (w in OrbJSON.dictList(detail[key])) {
            val label = OrbJSON.str(w, "label") ?: "Window"
            val reset = quotaReset(w["reset_at"])
            // Google omits a zero remaining fraction for exhausted windows.
            val pct = OrbJSON.double(w, "used_percent")
                ?: if (key == "antigravity_windows" && w["used_percent"] == null && reset != null) 100.0 else continue
            if (pct.isFinite()) result.add(OrbQuotaWindow(label, (pct / 100.0).coerceIn(0.0, 1.0), reset))
        }
    }
    return result
}

/** "Gemini · 5h" belongs to the Gemini pool; a plain "5h" to the whole account (""). */
internal fun quotaPool(label: String): String = label.indexOf(" · ").let { if (it < 0) "" else label.substring(0, it) }

/** Same as orb/src/providerUsage.ts quotaLevel; spec: shared/orb-spec/fixtures/quota-level.json.
 *  < 80% normal, 80-99% warning, 100% (rounded, as shown) exhausted. */
internal enum class OrbQuotaLevel(val wire: String) {
    Normal("normal"), Warning("warning"), Exhausted("exhausted");

    /** Neutral text for normal; the shared warning / error tokens otherwise. */
    fun color(neutral: Color): Color = when (this) { Exhausted -> OrbStyle.error; Warning -> OrbStyle.warning; Normal -> neutral }

    companion object {
        const val WARNING_PERCENT = 80
        fun of(used: Double?, hasReset: Boolean = false): OrbQuotaLevel {
            if (used == null || !used.isFinite()) return if (hasReset) Exhausted else Normal
            val pct = (used * 100.0).roundToInt()
            return if (pct >= 100) Exhausted else if (pct >= WARNING_PERCENT) Warning else Normal
        }
    }
}

internal data class OrbQuotaStatus(val level: OrbQuotaLevel, val label: String, val accountWide: Boolean)

/** "Gemini", "Claude & GPT and Gemini", "A, B and C". */
internal fun providerLoginStatusLabel(status: String): String? =
    if (status == "needs_reauth") "Sign in again" else null

private fun joinNames(names: List<String>): String =
    if (names.size < 2) names.joinToString("") else names.dropLast(1).joinToString(", ") + " and " + names.last()

/** Same as orb/src/providerUsage.ts quotaStatus; spec: shared/orb-spec/fixtures/quota-exhausted.json. */
internal fun quotaStatus(windows: List<OrbQuotaWindow>): OrbQuotaStatus? {
    val levels = LinkedHashMap<String, OrbQuotaLevel>()
    val pcts = HashMap<String, Int>()
    for ((label, used) in windows) {
        val pool = quotaPool(label)
        val level = OrbQuotaLevel.of(used)
        val prev = levels[pool]
        if (prev == null || level.ordinal > prev.ordinal) levels[pool] = level
        pcts[pool] = maxOf(pcts[pool] ?: 0, (used.coerceIn(0.0, 1.0) * 100.0).roundToInt())
    }
    for (level in listOf(OrbQuotaLevel.Exhausted, OrbQuotaLevel.Warning)) {
        val hit = levels.filterValues { it == level }.keys.toList()
        if (hit.isEmpty()) continue
        val accountWindow = "" in hit
        val names = joinNames(hit.filter { it.isNotEmpty() })
        val subject = if (accountWindow || names.isEmpty()) "Quota" else "$names quota"
        val pct = hit.maxOf { pcts[it] ?: 0 }
        return if (level == OrbQuotaLevel.Exhausted) OrbQuotaStatus(level, "$subject exhausted", accountWindow || hit.size == levels.size)
        else OrbQuotaStatus(level, "$subject at $pct%", accountWindow)
    }
    return null
}

internal fun quotaExhaustedLabel(windows: List<OrbQuotaWindow>): String? =
    quotaStatus(windows)?.takeIf { it.level == OrbQuotaLevel.Exhausted }?.label

internal fun globallyProviderEnabled(provider: OrbRow): Boolean =
    provider.bool("globally_enabled") ?: (provider.bool("enabled") != false)

internal fun isProviderUserSkipped(provider: OrbRow): Boolean =
    provider.bool("user_enabled") == false

internal fun effectiveProviderEnabled(provider: OrbRow): Boolean =
    provider.bool("effective_enabled") ?: (
        globallyProviderEnabled(provider) && !isProviderUserSkipped(provider)
        )

internal fun canManageProvider(provider: OrbRow, isAdmin: Boolean): Boolean =
    isAdmin || provider.bool("added_by_me") == true

internal fun canEditProviderCredentials(provider: OrbRow, isAdmin: Boolean): Boolean =
    canManageProvider(provider, isAdmin) &&
        !(provider.str("provider_type") == "mistral" && provider.bool("uses_oauth") == true) &&
        (provider.bool("has_api_key") == true || provider.bool("uses_oauth") != true)

internal fun canEditProviderBaseUrl(provider: OrbRow?, providerType: String, isAdmin: Boolean): Boolean =
    providerType.trim() == "custom" && (provider == null || canManageProvider(provider, isAdmin))

internal fun canReconnectProviderOAuth(provider: OrbRow, isAdmin: Boolean): Boolean {
    if (!canManageProvider(provider, isAdmin)) return false
    if (provider.bool("uses_oauth") != true) return false
    if (provider.str("provider_type") == "mistral") return isAdmin
    if (provider.bool("has_oauth") != true && provider.bool("has_api_key") == true) return false
    val pType = provider.str("provider_type", "type") ?: ""
    val owner = provider.str("credential_owner") ?: ""
    val proxy = pType != "google" && (owner == "cli_proxy" || (owner.isEmpty() && pType in OrbProviderLoginFlow.subscriptionTypes))
    if (!isAdmin && !proxy) return false
    return pType == "kimi"
        || proxy
        || (owner.isEmpty() && pType == "google")
        || (owner == "sandboxed_sh" && pType in setOf("anthropic", "openai", "google"))
}

internal fun availableOAuthPresetTypes(isAdmin: Boolean): Set<String> =
    if (isAdmin) OrbProviderLoginFlow.subscriptionTypes + "mistral" else OrbProviderLoginFlow.subscriptionTypes - "google"

internal fun isMemberCustomBaseUrlAllowed(raw: String): Boolean {
    val trimmed = raw.trim()
    if (!trimmed.lowercase().startsWith("https://")) return false
    if (!isValidHttpUrl(trimmed)) return false
    val rest = trimmed.substring("https://".length)
    val hostPort = rest.takeWhile { it != '/' && it != '?' && it != '#' }
    if (hostPort.isEmpty() || hostPort.contains('[') || hostPort.contains(']')) return false
    val host = hostPort.takeWhile { it != ':' }.lowercase()
    if (host.isEmpty()
        || host == "localhost"
        || host.endsWith(".localhost")
        || host.endsWith(".internal")
        || host.endsWith(".local")
        || host.startsWith("127.")
        || host.startsWith("10.")
        || host.startsWith("192.168.")
        || host.startsWith("169.254.")
        || host.startsWith("0.")
    ) {
        return false
    }
    if (host.startsWith("172.")) {
        val after = host.substring(4)
        val second = after.takeWhile { it != '.' }.toIntOrNull()
        if (second != null && second in 16..31) return false
    }
    if (host.startsWith("100.")) {
        val after = host.substring(4)
        if (after.isNotEmpty() && after.all { it.isDigit() || it == '.' }) return false
    }
    return true
}

internal fun isCustomBaseUrlAllowed(raw: String, isAdmin: Boolean): Boolean =
    if (isAdmin) isValidHttpUrl(raw) else isMemberCustomBaseUrlAllowed(raw)

internal fun providerWriteError(error: Throwable, fallback: String): String {
    val rawCode = when (error) {
        is OrbError -> {
            if (error.status != 403 && error.status != 0) return fallback
            val parsed = error.body?.let { OrbJSON.dict(OrbJSON.parse(it)) }
            OrbJSON.str(parsed, "error", "message", "detail") ?: error.message
        }
        else -> error.message.orEmpty()
    }.trim()
    val code = if (rawCode.startsWith("{")) {
        val parsed = OrbJSON.dict(OrbJSON.parse(rawCode))
        OrbJSON.str(parsed, "error", "message", "detail") ?: rawCode
    } else rawCode
    return when (code) {
        "not_account_owner" -> "Only the person who added this account, or an admin, can change its credentials or remove it."
        "base_url_not_allowed" -> "Members can set a base URL only on custom accounts they added, and only to a public https:// address."
        "admin_required" -> "Only an admin can change this setting."
        "account_disabled" -> "Your account is disabled."
        else -> fallback
    }
}

/** Quota severity of a provider row; null when another state (disabled, reconnect, error) wins or all is below 80%. */
internal fun providerQuotaStatus(provider: OrbRow, detail: OrbDict?): OrbQuotaStatus? {
    val statusType = OrbJSON.str(provider.dict("status"), "type") ?: provider.str("status", "state")
    if (!effectiveProviderEnabled(provider) || statusType == "needs_reauth" || OrbJSON.str(detail, "status") == "needs_reauth" || !OrbJSON.str(detail, "error").isNullOrEmpty()) return null
    return quotaStatus(providerQuotaWindows(detail))
}

internal data class ProviderTitleSplit(val title: String, val account: String)

internal fun splitProviderDisplayName(provider: OrbRow, providers: List<OrbRow> = emptyList()): ProviderTitleSplit {
    val explicitEmail = provider.str("account_email", "email").orEmpty()
    val name = provider.str("name", "label")
    if (provider.str("provider_type") == "antigravity" && explicitEmail.isEmpty()) {
        // Core projects safe names like “Antigravity 2” for shared accounts. Never
        // substitute a provider id, auth filename or a usage response's email.
        val projected = name?.takeUnless {
            val generic = it.lowercase().removeSuffix(" subscription")
            it == provider.id || it.contains("@") || generic == "antigravity" || generic == "google antigravity"
        }
        if (projected != null) return ProviderTitleSplit(projected, "")
        val group = providers.filter { it.str("provider_type") == "antigravity" }
        val index = group.indexOfFirst { it.id == provider.id }
        val suffix = if (group.size > 1 && index >= 0) " ${index + 1}" else ""
        return ProviderTitleSplit("Google Antigravity$suffix", "")
    }
    val rawName = name ?: if (provider.str("provider_type") == "antigravity") "Google Antigravity" else provider.id
    val openIdx = rawName.lastIndexOf(" (")
    if (openIdx > 0 && rawName.endsWith(")")) {
        val prefix = rawName.substring(0, openIdx).trim()
        val inside = rawName.substring(openIdx + 2, rawName.length - 1).trim()
        if (prefix.isNotEmpty() && inside.isNotEmpty()) {
            return ProviderTitleSplit(prefix, explicitEmail.ifEmpty { inside })
        }
    }
    return ProviderTitleSplit(rawName, explicitEmail)
}

internal data class OrbSubscriptionResetSummary(
    val availableCount: Int,
    val usableNow: Boolean,
    val badge: String,
    val detail: String,
    val primaryGrantId: String?
)

/** Same as desktop `supportsSubscriptionReset`; spec: shared/orb-spec/fixtures/subscription-resets.json. */
internal fun supportsSubscriptionReset(provider: OrbDict?): Boolean {
    if (provider == null) return false
    if (OrbJSON.bool(provider, "uses_oauth") != true) return false
    if (OrbJSON.bool(provider, "has_api_key") == true && OrbJSON.bool(provider, "has_oauth") == false) return false
    val pType = OrbJSON.str(provider, "provider_type") ?: OrbJSON.str(provider, "type") ?: ""
    return pType == "anthropic" || pType == "openai"
}

internal fun supportsSubscriptionReset(provider: OrbRow): Boolean = supportsSubscriptionReset(provider.raw)

private fun formatResetExpirySpan(expiresAt: Double, nowSec: Double): String? {
    val delta = expiresAt - nowSec
    if (!delta.isFinite() || delta <= 0.0) return null
    val mins = (delta / 60.0).roundToInt()
    if (mins < 60) return "expires in ${maxOf(1, mins)}m"
    val hours = (mins / 60.0).roundToInt()
    if (hours < 48) return "expires in ${hours}h"
    return "expires in ${(hours / 24.0).roundToInt()}d"
}

/** Same as desktop `subscriptionResetSummary`; spec: shared/orb-spec/fixtures/subscription-resets.json. */
internal fun subscriptionResetSummary(
    detail: OrbDict?,
    nowSec: Double = System.currentTimeMillis() / 1000.0
): OrbSubscriptionResetSummary? {
    val resets = OrbJSON.dict(detail?.get("subscription_resets")) ?: return null
    val rawCount = OrbJSON.double(resets, "available_count") ?: return null
    if (!rawCount.isFinite() || rawCount <= 0.0) return null
    val availableCount = kotlin.math.floor(rawCount).toInt()
    if (availableCount <= 0) return null
    val usableNow = OrbJSON.bool(resets, "usable_now") == true
    val grants = OrbJSON.dictList(resets["grants"])
    val primary = grants.firstOrNull { OrbJSON.bool(it, "usable_now") == true } ?: grants.firstOrNull()
    val parts = mutableListOf<String>()
    if (primary != null) {
        val clears = OrbJSON.strList(primary, "clears")
        if (clears.isNotEmpty()) {
            parts.add("Clears ${joinNames(clears)}")
        }
    }
    val expiry = primary?.let { OrbJSON.double(it, "expires_at") }
        ?: grants.mapNotNull { OrbJSON.double(it, "expires_at") }.firstOrNull { it > nowSec }
    if (expiry != null) {
        formatResetExpirySpan(expiry, nowSec)?.let { parts.add(it) }
    }
    if (!usableNow) {
        val reason = (OrbJSON.str(resets, "unavailable_reason")?.takeIf { it.isNotBlank() }
            ?: primary?.let { OrbJSON.str(it, "unavailable_reason") })?.trim().orEmpty()
        if (reason.isNotEmpty()) parts.add(reason)
    }
    val grantId = primary?.let { OrbJSON.str(it, "id") }?.takeIf { it.isNotBlank() }
    return OrbSubscriptionResetSummary(
        availableCount = availableCount,
        usableNow = usableNow,
        badge = if (availableCount == 1) "1 reset available" else "$availableCount resets available",
        detail = parts.joinToString(" · "),
        primaryGrantId = grantId
    )
}

internal fun formatCooldownSecs(secs: Long): String {
    val s = secs.coerceAtLeast(0L)
    if (s < 60L) return "${s}s"
    if (s < 3600L) {
        val mins = s / 60L
        val rem = s % 60L
        return if (s < 600L && rem > 0L) "${mins}m ${rem}s" else "${mins}m"
    }
    if (s < 86400L) {
        val hrs = s / 3600L
        val mins = (s % 3600L) / 60L
        return if (mins > 0L) "${hrs}h ${mins}m" else "${hrs}h"
    }
    val days = s / 86400L
    val hrs = (s % 86400L) / 3600L
    return if (hrs > 0L) "${days}d ${hrs}h" else "${days}d"
}

internal fun providerCooldownRemainingSecs(health: OrbRow?): Long =
    (health?.double("cooldown_remaining_secs") ?: health?.double("cooldown_secs_remaining") ?: 0.0)
        .toLong()
        .coerceAtLeast(0L)

internal fun isQuotaCooldownMismatch(statusType: String, health: OrbRow?, detail: OrbDict?): Boolean {
    val healthState = health?.str("account_state").orEmpty()
    val cooldownSecs = providerCooldownRemainingSecs(health)
    if (cooldownSecs <= 0L) return false
    if (statusType != "quota_exhausted" && healthState != "quota_exhausted") return false
    val windows = providerQuotaWindows(detail)
    if (windows.isEmpty()) return false
    return quotaStatus(windows)?.level != OrbQuotaLevel.Exhausted
}

internal fun providerStatusSubtitle(provider: OrbRow, detail: OrbDict?, health: OrbRow? = null): String {
    val providerType = provider.str("provider_type", "type") ?: ""
    val statusObj = provider.dict("status")
    val statusType = OrbJSON.str(statusObj, "type") ?: provider.str("status", "state") ?: "ready"
    val detailStatus = OrbJSON.str(detail, "status") ?: ""
    val detailError = OrbJSON.str(detail, "error") ?: ""
    var showResetBadge = false
    val healthState = health?.str("account_state").orEmpty()
    val state = when {
        healthState == "disabled_by_provider" -> "Disabled by provider"
        healthState == "disabled" -> "Disabled"
        !effectiveProviderEnabled(provider) -> when {
            provider.bool("globally_enabled") == false -> "Disabled by admin"
            provider.bool("user_enabled") == false -> "Skipped for your missions"
            else -> "Disabled"
        }
        detailStatus == "needs_verification" -> "Verification required"
        // Same as desktop effectiveProviderStatus: Kimi's usage `{}` (no plan, no window).
        detailStatus == "no_plan" -> "No active plan"
        providerLoginStatusLabel(statusType) != null -> providerLoginStatusLabel(statusType)!!
        providerLoginStatusLabel(detailStatus) != null -> providerLoginStatusLabel(detailStatus)!!
        providerType == "mistral" && detail?.get("mistral_verified") != true && statusType in setOf("ready", "connected") ->
            if (detailError.isNotEmpty()) "Configured · verification unavailable" else "Configured · unverified"
        detailError.isNotEmpty() -> "Usage unavailable"
        else -> {
            val q = quotaStatus(providerQuotaWindows(detail))
            if (isQuotaCooldownMismatch(statusType, health, detail)) {
                "Cooling down"
            } else if (q != null) {
                showResetBadge = true
                q.label
            } else {
                if (OrbJSON.str(detail, "unified_status")?.trim()?.lowercase() == "rejected") {
                    showResetBadge = true
                }
                statusType.replace("_", " ")
            }
        }
    }
    val resetSuffix = if (showResetBadge) {
        subscriptionResetSummary(detail)?.badge.orEmpty()
    } else ""
    val rpmBadge = provider.int("rpm_limit")?.let { "$it RPM" }.orEmpty()
    val concBadge = provider.int("max_concurrency")?.let { "$it concurrent" }.orEmpty()
    val cyberBadge = OrbAccountCyberAccess.subtitleBadge(provider.raw["cyber_access"])
    return listOf(providerType, cyberBadge, state, rpmBadge, concBadge, resetSuffix)
        .filter { it.isNotEmpty() }
        .joinToString(" · ")
}

internal fun parseOptionalProviderCap(raw: String, min: Int, max: Int): Pair<Boolean, Int?> {
    val trimmed = raw.trim()
    if (trimmed.isEmpty()) return true to null
    val parsed = trimmed.toIntOrNull() ?: return false to null
    if (parsed < min || parsed > max) return false to null
    return true to parsed
}

internal fun isValidHttpUrl(raw: String): Boolean {
    return try {
        val uri = java.net.URI(raw.trim())
        (uri.scheme == "http" || uri.scheme == "https") && !uri.host.isNullOrBlank()
    } catch (_: Throwable) {
        false
    }
}

/**
 * Where the owner verifies an Antigravity account Google refuses: Google's
 * validation page when the refusal carried one, else signing in to
 * Antigravity with that account. Same as the desktop `verificationUrl`.
 */
internal fun antigravityVerificationUrl(detail: OrbDict?, email: String?): String {
    OrbJSON.str(detail, "verification_url")?.takeIf { it.startsWith("https://") }?.let { return it }
    val query = buildString {
        append("continue=").append(java.net.URLEncoder.encode("https://antigravity.google/", "UTF-8"))
        if (!email.isNullOrEmpty()) append("&Email=").append(java.net.URLEncoder.encode(email, "UTF-8"))
    }
    return "https://accounts.google.com/AccountChooser?$query"
}

/** A compact action pill; shared by inference and Colab account rows. */
@Composable
internal fun OrbProviderPill(text: String, onClick: () -> Unit) {
    Box(
        modifier = Modifier
            .clip(CircleShape)
            .background(OrbStyle.card)
            .border(1.dp, OrbStyle.border, CircleShape)
            .orbPressClickable(onClick = onClick)
            .padding(horizontal = 12.dp, vertical = 6.dp)
    ) {
        Text(text = text, color = Color.White, fontSize = 12.sp, fontWeight = FontWeight.Medium, maxLines = 1, softWrap = false)
    }
}

@OptIn(ExperimentalMaterial3Api::class, androidx.compose.foundation.layout.ExperimentalLayoutApi::class)
@Composable
fun OrbProvidersSettingsPage(
    core: OrbCore,
    onBack: () -> Unit
) {
    val context = LocalContext.current
    LaunchedEffect(context) { OrbProviderDirectoryHint.ensureLoaded(context) }
    val showDirectoryHints by OrbProviderDirectoryHint.enabled.collectAsState()
    val scope = rememberCoroutineScope()
    val cachedProviders by core.providers.collectAsState()
    val currentUser by core.currentUserFlow.collectAsState()
    val authMode by core.authModeFlow.collectAsState()
    val isAdmin = OrbCore.computeIsAdmin(authMode, currentUser)
    var providers by remember(cachedProviders) { mutableStateOf(cachedProviders) }
    var usageEntries by remember { mutableStateOf<Map<String, OrbDict>>(emptyMap()) }
    var planOverview by remember { mutableStateOf(OrbGooglePlan.Overview()) }
    var healthByProvider by remember { mutableStateOf<Map<String, OrbRow>>(emptyMap()) }
    var cloudAccounts by remember { mutableStateOf<List<OrbRow>>(emptyList()) }
    var cloudUsage by remember { mutableStateOf<Map<String, OrbDict>>(emptyMap()) }
    var expandedIds by remember { mutableStateOf<Set<String>>(emptySet()) }
    var expandedCloudIds by remember { mutableStateOf<Set<String>>(emptySet()) }
    var isRefreshing by remember { mutableStateOf(false) }
    var hasLoadedProviders by remember(cachedProviders) { mutableStateOf(cachedProviders.isNotEmpty()) }
    var editingProvider by remember { mutableStateOf<OrbRow?>(null) }
    var showAddKeyModal by remember { mutableStateOf(false) }
    var addKeyProviderType by remember { mutableStateOf("openai") }
    var nameDraft by remember { mutableStateOf("") }
    var apiKeyDraft by remember { mutableStateOf("") }
    var baseUrlDraft by remember { mutableStateOf("") }
    var rpmLimitDraft by remember { mutableStateOf("") }
    var maxConcurrencyDraft by remember { mutableStateOf("") }
    var savingKey by remember { mutableStateOf(false) }
    var statusBanner by remember { mutableStateOf<String?>(null) }
    var errorBanner by remember { mutableStateOf<String?>(null) }
    var busy by remember { mutableStateOf(false) }
    var removePrompt by remember { mutableStateOf<OrbRow?>(null) }
    var resetPrompt by remember { mutableStateOf<Triple<OrbRow, OrbSubscriptionResetSummary, String>?>(null) }
    var resetBusy by remember { mutableStateOf(false) }
    var resetDialogError by remember { mutableStateOf<String?>(null) }

    var showConnectSubscriptionMenu by remember { mutableStateOf(false) }
    var oauthProviderType by remember { mutableStateOf<String?>(null) }
    var oauthHardwareKey by remember { mutableStateOf(false) }
    var oauthReauthProvider by remember { mutableStateOf<OrbRow?>(null) }
    var oauthAuthUrl by remember { mutableStateOf<String?>(null) }
    var oauthUserCode by remember { mutableStateOf<String?>(null) }
    var oauthVerificationUri by remember { mutableStateOf<String?>(null) }
    var oauthCallbackInput by remember { mutableStateOf("") }
    var oauthStatusMessage by remember { mutableStateOf<String?>(null) }
    var oauthLoading by remember { mutableStateOf(false) }
    var oauthChecking by remember { mutableStateOf(false) }
    var oauthAttempt by remember { mutableStateOf(0) }
    var oauthSessionId by remember { mutableStateOf<String?>(null) }
    var oauthUsesProxy by remember { mutableStateOf(false) }

    val oauthPresets = remember(isAdmin) {
        val allowed = availableOAuthPresetTypes(isAdmin)
        listOf(
            "anthropic" to "Anthropic (Claude Max / Pro)",
            "openai" to "OpenAI (ChatGPT Plus / Pro)",
            "google" to "Google (Gemini / Antigravity)",
            "xai" to "xAI (Grok)",
            "mistral" to "Mistral Vibe",
            "kimi" to "Kimi"
        ).filter { (type, _) -> type in allowed }
    }

    var usageRefreshJob by remember { mutableStateOf<Job?>(null) }

    suspend fun loadGooglePlan() {
        runCatching { OrbGooglePlan.parseOverview(core.request("/api/google-ai-plan")) }
            .onSuccess { planOverview = it }
            .onFailure { if (it is CancellationException) throw it }
    }

    suspend fun loadProvidersAndUsage(forceUsage: Boolean = false) = coroutineScope {
        val planTask = async { loadGooglePlan() }
        var loadedProviders = providers
        val providersTask = async { runCatching { core.fetchRows("/api/ai/providers", "providers") } }
        val usageTask = async { runCatching { core.fetchDict("/api/ai/providers/usage") } }
        val healthTask = async {
            runCatching {
                OrbJSON.dictList(core.request("/api/model-routing/health"))
                    .map { OrbRow(it, (it["account_id"] as? String).orEmpty()) }
            }
        }
        val cloudAccountsTask = if (isAdmin) async { runCatching { core.fetchRows("/api/cloud/accounts", "items") } } else null
        val cloudUsageTask = if (isAdmin) async { runCatching { core.fetchDict("/api/cloud/usage") } } else null

        providersTask.await()
            .onSuccess { loaded ->
                providers = loaded
                loadedProviders = loaded
                errorBanner = null
            }
            .onFailure { e ->
                if (e is CancellationException) throw e
                errorBanner = e.message
            }

        healthTask.await()
            .onFailure { if (it is CancellationException) throw it }
            .onSuccess { rows ->
                val byProvider = mutableMapOf<String, OrbRow>()
                for (row in rows) {
                    val pid = row.str("provider_id").orEmpty().ifEmpty { row.str("account_id").orEmpty() }
                    if (pid.isNotEmpty()) byProvider[pid] = row
                    val aid = row.str("account_id").orEmpty()
                    if (aid.isNotEmpty()) byProvider[aid] = row
                }
                healthByProvider = byProvider
            }

        usageTask.await()
            .onFailure { if (it is CancellationException) throw it }
            .onSuccess { usageResp ->
                val entriesDict = OrbJSON.dict(usageResp["entries"]) ?: emptyMap()
                val mutableEntries = mutableMapOf<String, OrbDict>()
                for ((k, v) in entriesDict) {
                    OrbJSON.dict(v)?.let { mutableEntries[k] = it }
                }
                // Publish bulk usage immediately so quota colors/labels render without waiting on per-account probes.
                usageEntries = mutableEntries.toMap()
                val refreshTargets = loadedProviders.filter { p ->
                    val pType = p.str("provider_type") ?: ""
                    val tracked = pType in setOf("kimi", "minimax", "zai", "muse-code", "mistral") || p.bool("uses_oauth") == true
                    val cached = mutableEntries[p.id]
                    tracked && (forceUsage || cached == null || OrbJSON.bool(cached, "stale") == true)
                }
                val needsFollowupSnapshot = !forceUsage && mutableEntries.isNotEmpty()
                usageRefreshJob?.cancel()
                if (refreshTargets.isNotEmpty() || needsFollowupSnapshot) {
                    usageRefreshJob = scope.launch {
                        val refreshedIds = java.util.Collections.synchronizedSet(mutableSetOf<String>())
                        val probeSem = kotlinx.coroutines.sync.Semaphore(4)
                        val jobs = refreshTargets.map { target ->
                            launch {
                                val id = target.id
                                val query = if (forceUsage) "?force=true" else ""
                                probeSem.acquire()
                                val detail = try {
                                    orbTry(OrbLog.Category.Network, "/api/ai/providers") {
                                        core.fetchDict("/api/ai/providers/${core.encodeComponent(id)}/usage$query")
                                    }.getOrNull()
                                } finally {
                                    probeSem.release()
                                }
                                if (detail != null && detail.isNotEmpty()) {
                                    refreshedIds.add(id)
                                    usageEntries = usageEntries + (id to detail)
                                }
                            }
                        }
                        jobs.forEach { it.join() }
                        if (needsFollowupSnapshot) {
                            // Pick up background refreshes kicked off by list_all_provider_usage for entries > REFRESH_AFTER.
                            delay(2500)
                            val followup = orbTry(OrbLog.Category.Network, "/api/ai/providers/usage") {
                                core.fetchDict("/api/ai/providers/usage")
                            }.getOrNull()
                            val followupEntries = OrbJSON.dict(followup?.get("entries")) ?: emptyMap()
                            val merged = usageEntries.toMutableMap()
                            for ((k, v) in followupEntries) {
                                if (k !in refreshedIds) {
                                    OrbJSON.dict(v)?.let { merged[k] = it }
                                }
                            }
                            usageEntries = merged.toMap()
                        }
                    }
                }
            }

        cloudAccountsTask?.await()
            ?.onFailure { if (it is CancellationException) throw it }
            ?.onSuccess { cloudAccounts = it }
        planTask.await()

        cloudUsageTask?.await()
            ?.onFailure { if (it is CancellationException) throw it }
            ?.onSuccess { cUsage ->
                val accountsDict = OrbJSON.dict(cUsage["accounts"]) ?: emptyMap()
                val mapped = mutableMapOf<String, OrbDict>()
                for ((k, v) in accountsDict) {
                    OrbJSON.dict(v)?.let { mapped[k] = it }
                }
                cloudUsage = mapped
            }
    }

    // Mistral and CLIProxy use polled sessions. The remaining OAuth providers use a callback.
    fun usesPolledLogin(providerType: String, existingProvider: OrbRow?): Boolean {
        if (providerType == "mistral") return true // Core-managed polling, including reconnects
        if (providerType == "google") return false
        if (existingProvider == null) return true
        val owner = existingProvider.str("credential_owner") ?: ""
        return owner == "cli_proxy" || (owner.isEmpty() && providerType in OrbProviderLoginFlow.subscriptionTypes)
    }

    fun finishOauth(pType: String, message: String? = null) {
        oauthProviderType = null
        oauthHardwareKey = false
        oauthReauthProvider = null
        oauthSessionId = null
        oauthChecking = false
        // Core explains outcomes the user must act on, such as a reconnected account that stays turned off.
        statusBanner = message?.takeIf { it != "Connected" } ?: "Connected $pType"
        scope.launch {
            loadProvidersAndUsage()
            core.refreshAll()
        }
    }

    fun applyProxyState(pType: String, dict: OrbDict?) {
        when (OrbJSON.str(dict, "status")) {
            "completed" -> finishOauth(pType, OrbJSON.str(dict, "message"))
            "failed" -> {
                oauthSessionId = null
                oauthChecking = false
                oauthStatusMessage = OrbJSON.str(dict, "message") ?: "Sign-in failed. Close and try again."
            }
            // Core accepted the callback and is confirming the credential; polling ends it.
            "completing" -> {
                oauthChecking = true
                oauthStatusMessage = OrbJSON.str(dict, "message") ?: "Callback received. Checking the new sign-in…"
            }
            else -> OrbJSON.str(dict, "auth_url")?.let { oauthAuthUrl = it }
        }
    }

    fun cancelLoginSession(type: String?, sid: String) {
        val path = providerLoginPath(type)
        scope.launch {
            orbTry(OrbLog.Category.Network, path) {
                core.request("$path/${core.encodeComponent(sid)}", method = "DELETE")
            }
        }
    }

    fun cancelOauthFlow() {
        oauthAttempt++
        oauthSessionId?.let { cancelLoginSession(oauthProviderType, it) }
        oauthSessionId = null
        oauthProviderType = null
        oauthHardwareKey = false
        oauthReauthProvider = null
        oauthChecking = false
    }

    fun startOauthFlow(
        providerType: String,
        existingProvider: OrbRow? = null,
        hardwareKey: Boolean = false,
        markDaybreak: Boolean = false
    ) {
        if (oauthProviderType != null) cancelOauthFlow()
        val attempt = ++oauthAttempt
        oauthChecking = false
        oauthProviderType = providerType
        oauthHardwareKey = hardwareKey && providerType == "openai"
        oauthReauthProvider = existingProvider
        oauthAuthUrl = null
        oauthUserCode = null
        oauthVerificationUri = null
        oauthCallbackInput = ""
        oauthStatusMessage = "Starting authentication…"
        oauthLoading = true
        val proxy = usesPolledLogin(providerType, existingProvider)
        oauthUsesProxy = proxy
        scope.launch {
            try {
                val resp = if (proxy) {
                    val body = mutableMapOf<String, Any?>("provider" to providerType)
                    existingProvider?.id?.let { body["provider_id"] = it }
                    if (hardwareKey && providerType == "openai") {
                        body["hardware_key"] = true
                        if (markDaybreak && isAdmin) body["mark_daybreak"] = true
                    }
                    val path = providerLoginPath(providerType)
                    core.request(path = path, method = "POST", body = body)
                } else {
                    val idOrType = existingProvider?.id ?: providerType
                    core.request(
                        path = "/api/ai/providers/${core.encodeComponent(idOrType)}/oauth/authorize",
                        method = "POST",
                        body = mapOf("method_index" to 0)
                    )
                }
                val dict = OrbJSON.dict(resp)
                val session = if (proxy) OrbJSON.str(dict, "session_id") else null
                if (attempt != oauthAttempt) {
                    session?.let { cancelLoginSession(providerType, it) }
                    return@launch
                }
                oauthSessionId = session
                val url = OrbJSON.str(dict, "auth_url", "url", "authorize_url")
                oauthAuthUrl = url
                oauthUserCode = OrbJSON.str(dict, "user_code")
                oauthVerificationUri = OrbJSON.str(dict, "verification_uri", "verification_uri_complete")
                oauthStatusMessage = OrbJSON.str(dict, "instructions", "message")
                    ?: if (providerType == "mistral") "Complete sign-in in your browser, then return to Orb."
                    else "Open the sign-in page in your browser, then paste the callback URL or code if prompted."
                val targetOpenUrl = url ?: oauthVerificationUri
                if (!targetOpenUrl.isNullOrEmpty()) {
                    runCatching {
                        context.startActivity(Intent(Intent.ACTION_VIEW, Uri.parse(targetOpenUrl)))
                    }
                }
            } catch (e: Throwable) {
                if (e is CancellationException) throw e
                if (attempt == oauthAttempt) oauthStatusMessage = providerWriteError(e, "Failed to start OAuth flow")
            } finally {
                if (attempt == oauthAttempt) oauthLoading = false
            }
        }
    }

    // Both session types are polled on the route that issued the session.
    LaunchedEffect(oauthSessionId) {
        val sid = oauthSessionId ?: return@LaunchedEffect
        val pType = oauthProviderType ?: return@LaunchedEffect
        while (isActive && oauthSessionId == sid) {
            delay(2000)
            val path = providerLoginPath(pType)
            val state = orbTry(OrbLog.Category.Network, path) {
                OrbJSON.dict(core.request("$path/${core.encodeComponent(sid)}"))
            }.getOrNull() ?: continue
            if (oauthSessionId == sid) applyProxyState(pType, state)
        }
    }

    fun completeOauthCallback() {
        val pType = oauthProviderType ?: return
        val existing = oauthReauthProvider
        val trimmed = oauthCallbackInput.trim()
        val sid = oauthSessionId
        if (oauthChecking || (trimmed.isEmpty() && pType != "kimi")) return
        oauthLoading = true
        scope.launch {
            try {
                if (oauthUsesProxy) {
                    if (sid == null) throw OrbError("The sign-in session expired. Start again.")
                    val state = core.request(
                        path = "/api/ai/providers/cli-proxy-login/${core.encodeComponent(sid)}/callback",
                        method = "POST",
                        body = mapOf("url" to trimmed)
                    )
                    applyProxyState(pType, OrbJSON.dict(state))
                } else {
                    val idOrType = existing?.id ?: pType
                    val body = mutableMapOf<String, Any?>("method_index" to 0)
                    if (trimmed.isNotEmpty()) body["code"] = trimmed
                    core.request(
                        path = "/api/ai/providers/${core.encodeComponent(idOrType)}/oauth/callback",
                        method = "POST",
                        body = body
                    )
                    finishOauth(pType)
                }
            } catch (e: Throwable) {
                oauthStatusMessage = providerWriteError(e, "Callback failed")
            } finally {
                oauthLoading = false
            }
        }
    }

    val lifecycleOwner = LocalLifecycleOwner.current
    LaunchedEffect(lifecycleOwner) {
        lifecycleOwner.lifecycle.repeatOnLifecycle(Lifecycle.State.STARTED) {
            val showInitialSpinner = providers.isEmpty()
            if (showInitialSpinner) isRefreshing = true
            try {
                loadProvidersAndUsage()
            } finally {
                hasLoadedProviders = true
                if (showInitialSpinner) isRefreshing = false
            }
            while (isActive) {
                delay(30_000)
                loadProvidersAndUsage()
            }
        }
    }

    fun toggleGlobalProvider(provider: OrbRow) {
        if (busy) return
        busy = true
        val currentlyEnabled = globallyProviderEnabled(provider)
        scope.launch {
            try {
                core.request(
                    path = "/api/ai/providers/${core.encodeComponent(provider.id)}",
                    method = "PUT",
                    body = mapOf("enabled" to !currentlyEnabled)
                )
                loadProvidersAndUsage()
                core.refreshAll()
            } catch (e: Throwable) {
                errorBanner = providerWriteError(e, "Could not update provider.")
            } finally {
                busy = false
            }
        }
    }

    fun toggleUserProviderPreference(provider: OrbRow) {
        if (busy) return
        if (!globallyProviderEnabled(provider)) return
        busy = true
        val enable = isProviderUserSkipped(provider)
        scope.launch {
            try {
                core.request(
                    path = "/api/ai/providers/${core.encodeComponent(provider.id)}/preference",
                    method = "PUT",
                    body = mapOf("enabled" to enable)
                )
                loadProvidersAndUsage()
                core.refreshAll()
            } catch (e: Throwable) {
                errorBanner = providerWriteError(e, "Could not update provider preference.")
            } finally {
                busy = false
            }
        }
    }

    fun moveProvider(fromIndex: Int, toIndex: Int) {
        if (busy) return
        if (fromIndex !in providers.indices || toIndex !in providers.indices || fromIndex == toIndex) return
        busy = true
        val reordered = providers.toMutableList().apply {
            val item = removeAt(fromIndex)
            add(toIndex, item)
        }
        providers = reordered
        scope.launch {
            try {
                core.request(
                    path = "/api/ai/providers/reorder",
                    method = "POST",
                    body = mapOf("ids" to reordered.map { it.id })
                )
                loadProvidersAndUsage()
                core.refreshAll()
            } catch (e: Throwable) {
                errorBanner = providerWriteError(e, "Could not reorder providers.")
                loadProvidersAndUsage()
            } finally {
                busy = false
            }
        }
    }

    fun removeProvider(provider: OrbRow) {
        if (busy) return
        busy = true
        scope.launch {
            try {
                core.request(
                    path = "/api/ai/providers/${core.encodeComponent(provider.id)}",
                    method = "DELETE"
                )
                removePrompt = null
                editingProvider = editingProvider?.takeIf { it.id != provider.id }
                expandedIds = expandedIds - provider.id
                statusBanner = "Removed ${provider.str("name", "label", "id") ?: provider.id}"
                loadProvidersAndUsage()
                core.refreshAll()
            } catch (e: Throwable) {
                errorBanner = providerWriteError(e, "Could not remove provider.")
            } finally {
                busy = false
            }
        }
    }

    fun setAutoReset(provider: OrbRow, autoReset: Boolean) {
        if (busy) return
        busy = true
        scope.launch {
            try {
                core.request(
                    path = "/api/ai/providers/${core.encodeComponent(provider.id)}",
                    method = "PUT",
                    body = mapOf("auto_reset_on_limit" to autoReset)
                )
                loadProvidersAndUsage()
                core.refreshAll()
            } catch (e: Throwable) {
                errorBanner = providerWriteError(e, "Could not update auto-reset setting.")
            } finally {
                busy = false
            }
        }
    }

    fun canSaveProvider(provider: OrbRow?): Boolean {
        val pType = provider?.str("provider_type", "type") ?: addKeyProviderType.trim()
        val (rpmOk, _) = parseOptionalProviderCap(rpmLimitDraft, 1, 100_000)
        val (concOk, _) = parseOptionalProviderCap(maxConcurrencyDraft, 1, 1024)
        if (!rpmOk || !concOk) return false
        if (provider == null && apiKeyDraft.trim().isEmpty()) return false
        if (canEditProviderBaseUrl(provider, pType, isAdmin) && !isCustomBaseUrlAllowed(baseUrlDraft, isAdmin)) return false
        return true
    }

    fun saveApiKey(provider: OrbRow?) {
        val pid = provider?.id
        val (rpmOk, rpmVal) = parseOptionalProviderCap(rpmLimitDraft, 1, 100_000)
        val (concOk, concVal) = parseOptionalProviderCap(maxConcurrencyDraft, 1, 1024)
        if (!rpmOk) {
            errorBanner = "RPM limit must be between 1 and 100,000."
            return
        }
        if (!concOk) {
            errorBanner = "Max concurrency must be between 1 and 1,024."
            return
        }
        val pType = provider?.str("provider_type", "type") ?: addKeyProviderType.trim()
        val canEditBase = canEditProviderBaseUrl(provider, pType, isAdmin)
        val canEditCreds = provider == null || canEditProviderCredentials(provider, isAdmin)
        if (canEditBase && !isCustomBaseUrlAllowed(baseUrlDraft, isAdmin)) {
            errorBanner = if (isAdmin) {
                "Custom providers require an http:// or https:// base URL."
            } else {
                "Members must use a public https:// base URL."
            }
            return
        }
        savingKey = true
        scope.launch {
            try {
                val body = mutableMapOf<String, Any?>(
                    "name" to nameDraft.trim().ifEmpty { provider?.str("name") ?: pType }
                )
                val trimmedKey = apiKeyDraft.trim()
                if (canEditCreds && trimmedKey.isNotEmpty()) {
                    body["api_key"] = trimmedKey
                }
                if (pid == null) {
                    body["provider_type"] = pType
                    if (canEditBase) {
                        body["base_url"] = baseUrlDraft.trim()
                    }
                    if (rpmVal != null) body["rpm_limit"] = rpmVal
                    if (concVal != null) body["max_concurrency"] = concVal
                } else {
                    if (canEditBase) {
                        body["base_url"] = baseUrlDraft.trim()
                    }
                    if (rpmVal != null || provider.int("rpm_limit") != null) {
                        body["rpm_limit"] = rpmVal
                    }
                    if (concVal != null || provider.int("max_concurrency") != null) {
                        body["max_concurrency"] = concVal
                    }
                }
                core.request(
                    path = if (pid == null) "/api/ai/providers" else "/api/ai/providers/${core.encodeComponent(pid)}",
                    method = if (pid == null) "POST" else "PUT",
                    body = body
                )
                editingProvider = null
                showAddKeyModal = false
                apiKeyDraft = ""
                nameDraft = ""
                baseUrlDraft = ""
                rpmLimitDraft = ""
                maxConcurrencyDraft = ""
                statusBanner = if (pid == null || (canEditCreds && trimmedKey.isNotEmpty())) "Saved API key" else "Saved provider settings"
                loadProvidersAndUsage()
                core.refreshAll()
            } catch (e: Throwable) {
                errorBanner = providerWriteError(e, "Could not save the provider settings. Check the connection and try again.")
            } finally {
                savingKey = false
            }
        }
    }

    Column(
        modifier = Modifier
            .fillMaxSize()
            .background(OrbStyle.background)
    ) {
        // Header matching iOS NavigationStack inline bar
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
                text = "Providers",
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
                            try {
                                loadProvidersAndUsage(forceUsage = true)
                                core.refreshAll()
                            } finally {
                                isRefreshing = false
                            }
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
                    try {
                        loadProvidersAndUsage(forceUsage = true)
                        core.refreshAll()
                    } finally {
                        isRefreshing = false
                    }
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
                statusBanner?.let { msg ->
                    item {
                        Box(
                            modifier = Modifier
                                .fillMaxWidth()
                                .clip(RoundedCornerShape(12.dp))
                                .background(OrbStyle.surface)
                                .border(1.dp, OrbStyle.border, RoundedCornerShape(12.dp))
                                .padding(12.dp)
                        ) {
                            Text(text = msg, color = OrbStyle.success, fontSize = 13.sp)
                        }
                    }
                }

                currentUser?.let { u ->
                    if (authMode == "multi_user" || u.dailySpendCapCents != null) {
                        item {
                            Column(verticalArrangement = Arrangement.spacedBy(8.dp)) {
                                Text(
                                    text = "DAILY SPEND",
                                    color = OrbStyle.textMuted,
                                    fontSize = 11.sp,
                                    fontWeight = FontWeight.Bold,
                                    letterSpacing = 0.7.sp
                                )
                                Row(
                                    modifier = Modifier
                                        .fillMaxWidth()
                                        .clip(RoundedCornerShape(16.dp))
                                        .background(OrbStyle.surface)
                                        .border(1.dp, OrbStyle.border, RoundedCornerShape(16.dp))
                                        .padding(horizontal = 16.dp, vertical = 13.dp),
                                    verticalAlignment = Alignment.CenterVertically,
                                    horizontalArrangement = Arrangement.SpaceBetween
                                ) {
                                    Text(
                                        text = "Spent today",
                                        color = Color.White,
                                        fontSize = 14.sp,
                                        fontWeight = FontWeight.Medium
                                    )
                                    Text(
                                        text = "${OrbUsersModel.formatUsdFromCents(u.spentTodayCents)} / ${OrbUsersModel.formatUsdFromCents(u.dailySpendCapCents)} today",
                                        color = OrbStyle.textSecondary,
                                        fontSize = 13.sp,
                                        fontFamily = FontFamily.Monospace
                                    )
                                }
                            }
                        }
                    }
                }

                // Section("Accounts")
                item {
                    Text(
                        text = "ACCOUNTS",
                        color = OrbStyle.textMuted,
                        fontSize = 11.sp,
                        fontWeight = FontWeight.Bold,
                        letterSpacing = 0.7.sp
                    )
                }

                if (planOverview.accounts.isNotEmpty() && !planOverview.ended) {
                    item(key = "google_plan_counts") { OrbPlanCounts(planOverview, providers, usageEntries) }
                }
                if (providers.isEmpty() && (!hasLoadedProviders || (isRefreshing && errorBanner == null))) {
                    item {
                        Column(
                            modifier = Modifier
                                .fillMaxWidth()
                                .clip(RoundedCornerShape(16.dp))
                                .background(OrbStyle.surface)
                                .border(1.dp, OrbStyle.border, RoundedCornerShape(16.dp))
                        ) {
                            repeat(3) { idx ->
                                OrbSkeletonRow()
                                if (idx < 2) {
                                    HorizontalDivider(color = OrbStyle.border, thickness = 0.5.dp)
                                }
                            }
                        }
                    }
                } else if (providers.isEmpty()) {
                    if (errorBanner == null) {
                        item {
                            Text(
                                text = "No providers configured.",
                                color = OrbStyle.textMuted,
                                fontSize = 14.sp
                            )
                        }
                    }
                } else {
                    item {
                        Column(
                            modifier = Modifier
                                .fillMaxWidth()
                                .clip(RoundedCornerShape(16.dp))
                                .background(OrbStyle.surface)
                                .border(1.dp, OrbStyle.border, RoundedCornerShape(16.dp))
                        ) {
                            providers.forEachIndexed { idx, provider ->
                                val pid = provider.id
                                val name = provider.str("name", "label", "id") ?: pid
                                val splitName = splitProviderDisplayName(provider, providers)
                                val providerType = provider.str("provider_type", "type") ?: ""
                                val detail = usageEntries[pid]
                                val providerHealth = healthByProvider[pid]
                                val rawSubtitle = providerStatusSubtitle(provider, detail, providerHealth)
                                val stateOnly = if (providerType.isNotEmpty() && rawSubtitle.startsWith("$providerType · ")) {
                                    rawSubtitle.removePrefix("$providerType · ")
                                } else {
                                    rawSubtitle
                                }
                                val subtitle = if (splitName.account.isNotEmpty()) {
                                    "${splitName.account} · $stateOnly"
                                } else {
                                    rawSubtitle
                                }
                                val healthState = providerHealth?.str("account_state").orEmpty()
                                val quotaLevel = if (healthState == "disabled_by_provider" || healthState == "disabled" || OrbJSON.str(detail, "status") == "no_plan") OrbQuotaLevel.Exhausted
                                    else providerQuotaStatus(provider, detail)?.level ?: OrbQuotaLevel.Normal
                                val expanded = expandedIds.contains(pid)
                                val windows = providerQuotaWindows(detail)
                                val manages = canManageProvider(provider, isAdmin)
                                val canEditCreds = canEditProviderCredentials(provider, isAdmin)
                                val canEditBase = canEditProviderBaseUrl(provider, providerType, isAdmin)
                                val canReconnect = canReconnectProviderOAuth(provider, isAdmin)
                                val globallyEnabled = globallyProviderEnabled(provider)
                                val userSkipped = isProviderUserSkipped(provider)

                                Column(
                                    modifier = Modifier
                                        .fillMaxWidth()
                                        .orbPressClickable {
                                            expandedIds = if (expanded) expandedIds - pid else expandedIds + pid
                                        }
                                        .padding(horizontal = 16.dp, vertical = 11.dp),
                                    verticalArrangement = Arrangement.spacedBy(10.dp)
                                ) {
                                    Row(
                                        modifier = Modifier.fillMaxWidth(),
                                        verticalAlignment = Alignment.CenterVertically,
                                        horizontalArrangement = Arrangement.spacedBy(12.dp)
                                    ) {
                                        OrbProviderLogo(
                                            type = providerType,
                                            name = name,
                                            size = 18.dp
                                        )
                                        Column(
                                            modifier = Modifier.weight(1f),
                                            verticalArrangement = Arrangement.spacedBy(2.dp)
                                        ) {
                                            Text(
                                                text = splitName.title,
                                                color = Color.White,
                                                fontSize = 15.sp,
                                                fontWeight = FontWeight.Medium,
                                                maxLines = 1,
                                                overflow = TextOverflow.Ellipsis
                                            )
                                            Text(
                                                text = subtitle,
                                                color = quotaLevel.color(OrbStyle.textSecondary),
                                                fontSize = 12.sp,
                                                maxLines = 1,
                                                overflow = TextOverflow.Ellipsis
                                            )
                                            if (providerType == "antigravity") OrbGooglePlanChip(planOverview.account(pid))
                                        }
                                        Icon(
                                            imageVector = Icons.Default.ChevronRight,
                                            contentDescription = null,
                                            tint = OrbStyle.textMuted,
                                            modifier = Modifier.size(16.dp)
                                        )
                                    }

                                    if (!expanded && providerType == "antigravity" && !planOverview.ended) {
                                        OrbGooglePlan.HARNESSES.forEach { harness ->
                                            OrbPlanReconnect(core, planOverview.account(pid), harness, splitName.account.ifEmpty { splitName.title }) {
                                                scope.launch { loadGooglePlan() }
                                            }
                                        }
                                    }
                                    if (expanded) {
                                        Column(
                                            modifier = Modifier
                                                .fillMaxWidth()
                                                .padding(top = 4.dp),
                                            verticalArrangement = Arrangement.spacedBy(10.dp)
                                        ) {
                                            if (manages && providerType == "antigravity") {
                                                AlternativeRouterSettings(core, pid)
                                                ReserveOnlySettings(core, pid, provider.bool("reserve_only") == true) {
                                                    scope.launch { loadProvidersAndUsage() }
                                                }
                                            }
                                            if (providerType == "mistral" && provider.bool("uses_oauth") == true) {
                                                OrbJSON.str(detail, "mistral_plan")?.let {
                                                    Text("Vibe plan · $it", color = OrbStyle.textSecondary)
                                                }
                                                if (manages && detail?.get("mistral_monthly_used_percent") == null) {
                                                    TextButton(onClick = {
                                                        runCatching { context.startActivity(Intent(Intent.ACTION_VIEW, Uri.parse("https://admin.mistral.ai/subscription"))) }
                                                    }) { Text("View monthly usage at Mistral") }
                                                }
                                            }
                                            AccountVpnSettings(core, pid, providerType == "antigravity")
                                            if (providerType == "antigravity") {
                                                OrbGooglePlanSection(core, pid, planOverview, splitName.account.ifEmpty { splitName.title }) { loadGooglePlan() }
                                            }
                                            usageLimitStatus(detail)?.let { limit ->
                                                Text(
                                                    text = limit.label,
                                                    color = if (limit.tone == "error") OrbStyle.error else OrbStyle.warning,
                                                    fontSize = 12.sp
                                                )
                                            }
                                            val plan = planOverview.account(pid)?.takeIf {
                                                providerType == "antigravity" && !planOverview.ended && it.logins.isNotEmpty()
                                            }
                                            if (windows.isEmpty() && plan == null) {
                                                Text(
                                                    text = "No quota information available.",
                                                    color = OrbStyle.textMuted,
                                                    fontSize = 12.sp
                                                )
                                            } else {
                                                // Keep each reset beside its own quota window.
                                                windows.groupBy { quotaPool(it.label) }.forEach { (pool, poolWindows) ->
                                                    OrbQuotaPoolRow(pool, poolWindows)
                                                }
                                            }

                                            if (plan != null) {
                                                OrbQuotaPoolRow("OpenCode + Pi", listOfNotNull(plan.monthlyWindow()), plan.monthlyUntil)
                                            }

                                            val cooldownSecs = providerCooldownRemainingSecs(providerHealth)
                                            val statusType = OrbJSON.str(provider.dict("status"), "type") ?: provider.str("status", "state") ?: "ready"
                                            if (isQuotaCooldownMismatch(statusType, providerHealth, detail)) {
                                                Text(
                                                    text = "Cooling down from an earlier rate limit (${formatCooldownSecs(cooldownSecs)} remaining); live usage shows quota available.",
                                                    color = OrbStyle.warning,
                                                    fontSize = 12.sp
                                                )
                                            }
                                            if (isAdmin && cooldownSecs > 0L) {
                                                OrbProviderPill("Clear cooldown") {
                                                    scope.launch {
                                                        runCatching {
                                                            core.request("/api/model-routing/health/${core.encodeComponent(pid)}/clear", method = "POST")
                                                        }
                                                        loadProvidersAndUsage(forceUsage = true)
                                                    }
                                                }
                                            }
                                            if (healthState == "disabled_by_provider") {
                                                Text(
                                                    text = providerHealth?.str("disabled_by_provider_message")?.takeIf { it.isNotEmpty() }
                                                        ?: "The provider disabled this account. Ask the provider to restore it, then clear the disabled state.",
                                                    color = OrbStyle.error,
                                                    fontSize = 12.sp
                                                )
                                            } else if (healthState == "disabled") {
                                                Text(
                                                    text = "This login is disabled in CLIProxyAPI. Re-enable the Core provider to restore it.",
                                                    color = OrbStyle.warning,
                                                    fontSize = 12.sp
                                                )
                                            }
                                            OrbJSON.str(detail, "error")?.takeIf { it.isNotEmpty() }?.let { errText ->
                                                Text(text = errText, color = OrbStyle.warning, fontSize = 12.sp)
                                            }
                                            val unverified = OrbJSON.str(detail, "status") == "needs_verification"
                                            if (unverified && manages) {
                                                // Google refuses this login until its owner verifies it; the
                                                // OAuth sign-in itself is fine, so no Reconnect here.
                                                Text(text = "Google requires you to verify this account.", color = OrbStyle.warning, fontSize = 12.sp)
                                                Row(horizontalArrangement = Arrangement.spacedBy(10.dp)) {
                                                    OrbProviderPill("Verify account") {
                                                        val url = antigravityVerificationUrl(detail, provider.str("account_email"))
                                                        runCatching { context.startActivity(Intent(Intent.ACTION_VIEW, Uri.parse(url))) }
                                                    }
                                                    if (isAdmin) {
                                                        OrbProviderPill("Check again") {
                                                            scope.launch {
                                                                runCatching {
                                                                    OrbJSON.dict(core.request("/api/ai/providers/${core.encodeComponent(pid)}/antigravity/recheck", method = "POST"))
                                                                }.getOrNull()?.let { usageEntries = usageEntries + (pid to it) }
                                                            }
                                                        }
                                                    }
                                                }
                                            }
                                            OrbJSON.str(detail, "usage_note")?.takeIf { it.isNotEmpty() }?.let { noteText ->
                                                Text(text = noteText, color = OrbStyle.textMuted, fontSize = 12.sp)
                                            }

                                            val resetSummary = subscriptionResetSummary(detail)
                                            val canAutoResetSub = supportsSubscriptionReset(provider)
                                            if ((isAdmin && resetSummary != null) || canAutoResetSub) {
                                                HorizontalDivider(color = OrbStyle.border)
                                                if (isAdmin && resetSummary != null) {
                                                    Row(
                                                        modifier = Modifier.fillMaxWidth(),
                                                        verticalAlignment = Alignment.CenterVertically,
                                                        horizontalArrangement = Arrangement.spacedBy(10.dp)
                                                    ) {
                                                        Column(modifier = Modifier.weight(1f), verticalArrangement = Arrangement.spacedBy(2.dp)) {
                                                            Text(text = resetSummary.badge, color = Color.White, fontSize = 12.sp, fontWeight = FontWeight.Medium)
                                                            if (resetSummary.detail.isNotEmpty()) {
                                                                Text(text = resetSummary.detail, color = OrbStyle.textSecondary, fontSize = 11.sp)
                                                            }
                                                        }
                                                        Box(
                                                            modifier = Modifier
                                                                .clip(CircleShape)
                                                                .background(OrbStyle.card)
                                                                .border(1.dp, OrbStyle.border, CircleShape)
                                                                .let { mod ->
                                                                    if (resetSummary.usableNow && !busy && !resetBusy) {
                                                                        mod.orbPressClickable {
                                                                            resetDialogError = null
                                                                            resetPrompt = Triple(provider, resetSummary, java.util.UUID.randomUUID().toString())
                                                                        }
                                                                    } else mod
                                                                }
                                                                .padding(horizontal = 12.dp, vertical = 6.dp)
                                                        ) {
                                                            Text(
                                                                text = "Use reset…",
                                                                color = if (resetSummary.usableNow) Color.White else OrbStyle.textMuted,
                                                                fontSize = 12.sp,
                                                                fontWeight = FontWeight.Medium,
                                                                maxLines = 1,
                                                                softWrap = false
                                                            )
                                                        }
                                                    }
                                                }
                                                if (canAutoResetSub) {
                                                    Row(
                                                        modifier = Modifier.fillMaxWidth(),
                                                        verticalAlignment = Alignment.CenterVertically,
                                                        horizontalArrangement = Arrangement.spacedBy(10.dp)
                                                    ) {
                                                        Column(modifier = Modifier.weight(1f)) {
                                                            Text(text = "Auto-use reset on limit", color = Color.White, fontSize = 12.sp, fontWeight = FontWeight.Medium)
                                                            Text(
                                                                text = "Automatically redeem a banked reset when every enabled account reaches a limit.",
                                                                color = OrbStyle.textSecondary,
                                                                fontSize = 11.sp
                                                            )
                                                        }
                                                        Switch(
                                                            checked = provider.bool("auto_reset_on_limit") == true,
                                                            enabled = !busy && !resetBusy,
                                                            onCheckedChange = { next -> setAutoReset(provider, next) }
                                                        )
                                                    }
                                                }
                                            }

                                            androidx.compose.foundation.layout.FlowRow(
                                                horizontalArrangement = Arrangement.spacedBy(10.dp),
                                                verticalArrangement = Arrangement.spacedBy(8.dp)
                                            ) {
                                                if (canReconnect && !unverified) {
                                                    Box(
                                                        modifier = Modifier
                                                            .clip(CircleShape)
                                                            .background(OrbStyle.card)
                                                            .border(1.dp, OrbStyle.border, CircleShape)
                                                            .orbPressClickable {
                                                                startOauthFlow(providerType.ifEmpty { "openai" }, provider)
                                                            }
                                                            .padding(horizontal = 12.dp, vertical = 6.dp)
                                                    ) {
                                                        Text(
                                                            text = "Reconnect",
                                                            color = Color.White,
                                                            fontSize = 12.sp,
                                                            fontWeight = FontWeight.Medium,
                                                            maxLines = 1,
                                                            softWrap = false
                                                        )
                                                    }
                                                    if (providerType == "openai") {
                                                        OrbProviderPill("Hardware key sign-in") {
                                                            startOauthFlow("openai", provider, hardwareKey = true)
                                                        }
                                                    }
                                                }
                                                Box(
                                                    modifier = Modifier
                                                        .clip(CircleShape)
                                                        .background(OrbStyle.card)
                                                        .border(1.dp, OrbStyle.border, CircleShape)
                                                        .orbPressClickable {
                                                            if (editingProvider?.id == pid) {
                                                                editingProvider = null
                                                            } else {
                                                                editingProvider = provider
                                                                nameDraft = name
                                                                apiKeyDraft = ""
                                                                baseUrlDraft = provider.str("base_url").orEmpty()
                                                                rpmLimitDraft = provider.int("rpm_limit")?.toString().orEmpty()
                                                                maxConcurrencyDraft = provider.int("max_concurrency")?.toString().orEmpty()
                                                            }
                                                        }
                                                        .padding(horizontal = 12.dp, vertical = 6.dp)
                                                ) {
                                                    Text(
                                                        text = if (canEditCreds) "Edit API key" else "Edit settings",
                                                        color = Color.White,
                                                        fontSize = 12.sp,
                                                        fontWeight = FontWeight.Medium,
                                                        maxLines = 1,
                                                        softWrap = false
                                                    )
                                                }
                                                if (idx > 0) {
                                                    OrbProviderPill("Try earlier") {
                                                        moveProvider(idx, idx - 1)
                                                    }
                                                }
                                                if (idx < providers.lastIndex) {
                                                    OrbProviderPill("Try later") {
                                                        moveProvider(idx, idx + 1)
                                                    }
                                                }
                                                if (isAdmin) Box(
                                                    modifier = Modifier
                                                        .clip(CircleShape)
                                                        .background(OrbStyle.card)
                                                        .border(1.dp, OrbStyle.border, CircleShape)
                                                        .orbPressClickable(enabled = !busy) { toggleGlobalProvider(provider) }
                                                        .padding(horizontal = 12.dp, vertical = 6.dp)
                                                ) {
                                                    Text(
                                                        text = if (globallyEnabled) "Disable" else "Enable",
                                                        color = if (globallyEnabled) OrbStyle.textSecondary else OrbStyle.success,
                                                        fontSize = 12.sp,
                                                        fontWeight = FontWeight.Medium,
                                                        maxLines = 1,
                                                        softWrap = false
                                                    )
                                                }
                                                if (currentUser != null) {
                                                    Box(
                                                        modifier = Modifier
                                                            .clip(CircleShape)
                                                            .background(OrbStyle.card)
                                                            .border(1.dp, OrbStyle.border, CircleShape)
                                                            .orbPressClickable(enabled = globallyEnabled && !busy) {
                                                                toggleUserProviderPreference(provider)
                                                            }
                                                            .padding(horizontal = 12.dp, vertical = 6.dp)
                                                    ) {
                                                        Text(
                                                            text = if (userSkipped) "Use for my missions" else "Skip for my missions",
                                                            color = when {
                                                                !globallyEnabled -> OrbStyle.textMuted
                                                                userSkipped -> OrbStyle.success
                                                                else -> OrbStyle.textSecondary
                                                            },
                                                            fontSize = 12.sp,
                                                            fontWeight = FontWeight.Medium,
                                                            maxLines = 1,
                                                            softWrap = false
                                                        )
                                                    }
                                                }
                                                if (manages) {
                                                    Box(
                                                        modifier = Modifier
                                                            .clip(CircleShape)
                                                            .background(OrbStyle.card)
                                                            .border(1.dp, OrbStyle.border, CircleShape)
                                                            .orbPressClickable(enabled = !busy) { removePrompt = provider }
                                                            .padding(horizontal = 12.dp, vertical = 6.dp)
                                                    ) {
                                                        Text(
                                                            text = "Remove…",
                                                            color = OrbStyle.error,
                                                            fontSize = 12.sp,
                                                            fontWeight = FontWeight.Medium,
                                                            maxLines = 1,
                                                            softWrap = false
                                                        )
                                                    }
                                                }
                                            }

                                            if (editingProvider?.id == pid) {
                                                val saveReady = !savingKey && canSaveProvider(provider)
                                                Column(
                                                    modifier = Modifier
                                                        .fillMaxWidth()
                                                        .clip(RoundedCornerShape(10.dp))
                                                        .background(OrbStyle.card)
                                                        .border(1.dp, OrbStyle.borderStrong, RoundedCornerShape(10.dp))
                                                        .padding(horizontal = 10.dp, vertical = 10.dp),
                                                    verticalArrangement = Arrangement.spacedBy(8.dp)
                                                ) {
                                                    OrbMiniField("Name", nameDraft, enabled = !savingKey) { nameDraft = it }
                                                    if (canEditCreds) {
                                                        OrbMiniField("New API key (optional)", apiKeyDraft, secret = true, enabled = !savingKey) { apiKeyDraft = it }
                                                    }
                                                    if (canEditBase) {
                                                        OrbMiniField(
                                                            if (isAdmin) "Base URL" else "Base URL (public https://)",
                                                            baseUrlDraft,
                                                            enabled = !savingKey
                                                        ) { baseUrlDraft = it }
                                                    }
                                                    OrbMiniField("Requests / min limit (optional, e.g. 300)", rpmLimitDraft, enabled = !savingKey) { rpmLimitDraft = it }
                                                    OrbMiniField("Max concurrent requests (optional, e.g. 10)", maxConcurrencyDraft, enabled = !savingKey) { maxConcurrencyDraft = it }
                                                    Row(horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                                                        Text(
                                                            text = if (savingKey) "Saving…" else "Save",
                                                            color = Color.Black,
                                                            fontSize = 12.sp,
                                                            fontWeight = FontWeight.SemiBold,
                                                            maxLines = 1,
                                                            softWrap = false,
                                                            modifier = Modifier
                                                                .clip(CircleShape)
                                                                .background(if (saveReady) Color.White else OrbStyle.border)
                                                                .orbPressClickable(enabled = saveReady) {
                                                                    saveApiKey(provider)
                                                                }
                                                                .padding(horizontal = 12.dp, vertical = 6.dp)
                                                        )
                                                    }
                                                }
                                            }
                                        }
                                    }
                                }

                                if (idx < providers.lastIndex) {
                                    HorizontalDivider(
                                        color = OrbStyle.border,
                                        modifier = Modifier.padding(start = 58.dp)
                                    )
                                }
                            }
                        }
                    }
                }

                // Section("Cloud agents") matching OrbCloudAccountsSettings (admin-only on backend)
                if (isAdmin) {
                    item {
                        Text(
                            text = "CLOUD AGENTS",
                            color = OrbStyle.textMuted,
                            fontSize = 11.sp,
                            fontWeight = FontWeight.Bold,
                            letterSpacing = 0.7.sp
                        )
                    }

                    item {
                        Column(
                            modifier = Modifier
                                .fillMaxWidth()
                                .clip(RoundedCornerShape(16.dp))
                                .background(OrbStyle.surface)
                                .border(1.dp, OrbStyle.border, RoundedCornerShape(16.dp))
                        ) {
                            if (cloudAccounts.isEmpty()) {
                                Text(
                                    text = "No cloud accounts configured.",
                                    color = OrbStyle.textMuted,
                                    fontSize = 14.sp,
                                    modifier = Modifier.padding(16.dp)
                                )
                            } else {
                                cloudAccounts.forEachIndexed { idx, account ->
                                    val cid = account.id
                                    val label = account.str("label", "name", "provider", "id") ?: cid
                                    val cloudProvider = account.str("provider") ?: ""
                                    val available = account.bool("available") == true
                                    val expanded = expandedCloudIds.contains(cid)
                                    val reason = account.str("reason") ?: ""
                                    val windows = OrbJSON.dictList(cloudUsage[cid]?.get("windows"))

                                    Column(
                                        modifier = Modifier
                                            .fillMaxWidth()
                                            .orbPressClickable {
                                                expandedCloudIds = if (expanded) expandedCloudIds - cid else expandedCloudIds + cid
                                            }
                                            .padding(horizontal = 16.dp, vertical = 13.dp),
                                        verticalArrangement = Arrangement.spacedBy(8.dp)
                                    ) {
                                        Row(
                                            modifier = Modifier.fillMaxWidth(),
                                            verticalAlignment = Alignment.CenterVertically,
                                            horizontalArrangement = Arrangement.spacedBy(12.dp)
                                        ) {
                                            OrbProviderLogo(
                                                type = cloudProvider,
                                                name = label,
                                                size = 18.dp
                                            )
                                            Column(
                                                modifier = Modifier.weight(1f),
                                                verticalArrangement = Arrangement.spacedBy(2.dp)
                                            ) {
                                                Text(
                                                    text = label,
                                                    color = Color.White,
                                                    fontSize = 15.sp,
                                                    fontWeight = FontWeight.Medium
                                                )
                                                Text(
                                                    text = if (available) "Available" else "Unavailable",
                                                    color = OrbStyle.textSecondary,
                                                    fontSize = 12.sp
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
                                            if (reason.isNotEmpty()) {
                                                Text(text = reason, color = OrbStyle.textSecondary, fontSize = 12.sp)
                                            }
                                            windows.forEach { w ->
                                                val wLabel = OrbJSON.str(w, "label") ?: "Usage"
                                                val pct = OrbJSON.double(w, "used_percent") ?: 0.0
                                                val ratio = (pct / 100.0).coerceIn(0.0, 1.0)
                                                Column(verticalArrangement = Arrangement.spacedBy(4.dp)) {
                                                    Row(
                                                        modifier = Modifier.fillMaxWidth(),
                                                        horizontalArrangement = Arrangement.spacedBy(8.dp),
                                                        verticalAlignment = Alignment.CenterVertically
                                                    ) {
                                                        Text(
                                                            text = wLabel,
                                                            color = Color.White,
                                                            fontSize = 12.sp,
                                                            maxLines = 1,
                                                            overflow = TextOverflow.Ellipsis,
                                                            modifier = Modifier.weight(1f)
                                                        )
                                                        Text(
                                                            text = "${pct.roundToInt()}% used",
                                                            color = OrbQuotaLevel.of(pct / 100.0).color(OrbStyle.textSecondary),
                                                            fontSize = 12.sp,
                                                            maxLines = 1,
                                                            softWrap = false
                                                        )
                                                    }
                                                    Box(
                                                        modifier = Modifier
                                                            .fillMaxWidth()
                                                            .height(4.dp)
                                                            .clip(CircleShape)
                                                            .background(OrbStyle.card)
                                                    ) {
                                                        Box(
                                                            modifier = Modifier
                                                                .fillMaxWidth(ratio.toFloat())
                                                                .height(4.dp)
                                                                .clip(CircleShape)
                                                                .background(OrbQuotaLevel.of(ratio.toDouble()).color(OrbStyle.inboxBlue))
                                                        )
                                                    }
                                                }
                                            }
                                        }
                                    }
                                    HorizontalDivider(
                                        color = OrbStyle.border,
                                        modifier = Modifier.padding(start = 58.dp)
                                    )
                                }
                            }

                            Row(
                                modifier = Modifier
                                    .fillMaxWidth()
                                    .orbPressClickable {
                                        scope.launch {
                                            isRefreshing = true
                                            loadProvidersAndUsage()
                                            isRefreshing = false
                                        }
                                    }
                                    .padding(horizontal = 16.dp, vertical = 13.dp),
                                verticalAlignment = Alignment.CenterVertically
                            ) {
                                Text(
                                    text = "Refresh cloud accounts",
                                    color = OrbStyle.inboxBlue,
                                    fontSize = 15.sp,
                                    fontWeight = FontWeight.Medium
                                )
                            }
                        }
                    }
                }

                // Bottom action section ("Connect subscription", "Add API key")
                item {
                    Column(
                        modifier = Modifier
                            .fillMaxWidth()
                            .clip(RoundedCornerShape(16.dp))
                            .background(OrbStyle.surface)
                            .border(1.dp, OrbStyle.border, RoundedCornerShape(16.dp))
                    ) {
                        Row(
                            modifier = Modifier
                                .fillMaxWidth()
                                .orbPressClickable {
                                    showConnectSubscriptionMenu = !showConnectSubscriptionMenu
                                }
                                .padding(horizontal = 16.dp, vertical = 13.dp),
                            verticalAlignment = Alignment.CenterVertically,
                            horizontalArrangement = Arrangement.spacedBy(10.dp)
                        ) {
                            Icon(
                                imageVector = Icons.Default.Person,
                                contentDescription = null,
                                tint = OrbStyle.inboxBlue,
                                modifier = Modifier.size(18.dp)
                            )
                            Text(
                                text = "Connect subscription",
                                color = OrbStyle.inboxBlue,
                                fontSize = 15.sp,
                                fontWeight = FontWeight.Medium
                            )
                        }

                        if (showConnectSubscriptionMenu) {
                            Column(
                                modifier = Modifier
                                    .fillMaxWidth()
                                    .padding(horizontal = 16.dp, vertical = 8.dp),
                                verticalArrangement = Arrangement.spacedBy(6.dp)
                            ) {
                                oauthPresets.forEach { (pType, pTitle) ->
                                    Row(
                                        modifier = Modifier
                                            .fillMaxWidth()
                                            .clip(RoundedCornerShape(10.dp))
                                            .background(OrbStyle.card)
                                            .border(1.dp, OrbStyle.border, RoundedCornerShape(10.dp))
                                            .orbPressClickable {
                                                showConnectSubscriptionMenu = false
                                                startOauthFlow(pType, null)
                                            }
                                            .padding(horizontal = 12.dp, vertical = 10.dp),
                                        verticalAlignment = Alignment.CenterVertically,
                                        horizontalArrangement = Arrangement.spacedBy(10.dp)
                                    ) {
                                        OrbProviderLogo(type = pType, name = pTitle, size = 16.dp)
                                        Text(
                                            text = pTitle,
                                            color = Color.White,
                                            fontSize = 14.sp,
                                            fontWeight = FontWeight.Medium,
                                            modifier = Modifier.weight(1f)
                                        )
                                        Icon(
                                            imageVector = Icons.Default.ChevronRight,
                                            contentDescription = null,
                                            tint = OrbStyle.textMuted,
                                            modifier = Modifier.size(15.dp)
                                        )
                                    }
                                }
                            }
                        }

                        if (oauthProviderType != null) {
                            Column(
                                modifier = Modifier
                                    .fillMaxWidth()
                                    .padding(horizontal = 16.dp, vertical = 10.dp),
                                verticalArrangement = Arrangement.spacedBy(8.dp)
                            ) {
                                Text(
                                    text = if (oauthHardwareKey) "Sign in with hardware key (Daybreak)" else "Connect ${oauthProviderType?.uppercase()}",
                                    color = Color.White,
                                    fontSize = 14.sp,
                                    fontWeight = FontWeight.SemiBold
                                )
                                if (oauthHardwareKey) {
                                    Text(
                                        text = "Use your authorized YubiKey when OpenAI prompts for MFA. If the browser skips MFA, open the link in a private tab.",
                                        color = OrbStyle.textSecondary,
                                        fontSize = 12.sp
                                    )
                                }
                                oauthStatusMessage?.let { msg ->
                                    Text(text = msg, color = OrbStyle.textSecondary, fontSize = 12.sp)
                                }
                                oauthUserCode?.takeIf { it.isNotEmpty() }?.let { code ->
                                    Text(
                                        text = "Code: $code",
                                        color = Color.White,
                                        fontSize = 14.sp,
                                        fontFamily = FontFamily.Monospace,
                                        fontWeight = FontWeight.Bold
                                    )
                                }
                                val openUrl = oauthAuthUrl ?: oauthVerificationUri
                                if (!openUrl.isNullOrEmpty()) {
                                    Box(
                                        modifier = Modifier
                                            .clip(CircleShape)
                                            .background(OrbStyle.card)
                                            .border(1.dp, OrbStyle.border, CircleShape)
                                            .orbPressClickable {
                                                runCatching {
                                                    context.startActivity(Intent(Intent.ACTION_VIEW, Uri.parse(openUrl)))
                                                }
                                            }
                                            .padding(horizontal = 12.dp, vertical = 6.dp)
                                    ) {
                                        Text("Open sign-in page in browser", color = OrbStyle.inboxBlue, fontSize = 12.sp)
                                    }
                                }
                                if (oauthProviderType != "mistral") OrbMiniField("Paste callback URL or authorization code", oauthCallbackInput) {
                                    oauthCallbackInput = it
                                }
                                Row(horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                                    if (oauthProviderType != "mistral") Box(
                                        modifier = Modifier
                                            .clip(CircleShape)
                                            .background(Color.White)
                                            .orbPressClickable(enabled = !oauthLoading && !oauthChecking && (oauthCallbackInput.trim().isNotEmpty() || oauthProviderType == "kimi")) {
                                                completeOauthCallback()
                                            }
                                            .padding(horizontal = 14.dp, vertical = 7.dp)
                                    ) {
                                        Text(
                                            text = if (oauthLoading) "Connecting…" else if (oauthChecking) "Checking…" else "Complete sign-in",
                                            color = Color.Black,
                                            fontSize = 13.sp,
                                            fontWeight = FontWeight.SemiBold
                                        )
                                    }
                                    Box(
                                        modifier = Modifier
                                            .clip(CircleShape)
                                            .background(OrbStyle.card)
                                            .border(1.dp, OrbStyle.border, CircleShape)
                                            .orbPressClickable { cancelOauthFlow() }
                                            .padding(horizontal = 14.dp, vertical = 7.dp)
                                    ) {
                                        Text("Cancel", color = OrbStyle.textSecondary, fontSize = 13.sp)
                                    }
                                }
                            }
                        }

                        HorizontalDivider(color = OrbStyle.border, modifier = Modifier.padding(start = 16.dp))

                        Row(
                            modifier = Modifier
                                .fillMaxWidth()
                                .orbPressClickable {
                                    showAddKeyModal = !showAddKeyModal
                                    nameDraft = ""
                                    apiKeyDraft = ""
                                    baseUrlDraft = ""
                                    rpmLimitDraft = ""
                                    maxConcurrencyDraft = ""
                                }
                                .padding(horizontal = 16.dp, vertical = 13.dp),
                            verticalAlignment = Alignment.CenterVertically,
                            horizontalArrangement = Arrangement.spacedBy(10.dp)
                        ) {
                            Icon(
                                imageVector = Icons.Default.Add,
                                contentDescription = null,
                                tint = OrbStyle.inboxBlue,
                                modifier = Modifier.size(18.dp)
                            )
                            Text(
                                text = "Add API key",
                                color = OrbStyle.inboxBlue,
                                fontSize = 15.sp,
                                fontWeight = FontWeight.Medium
                            )
                        }

                        if (showAddKeyModal) {
                            val addReady = !savingKey && canSaveProvider(null)
                            Column(
                                modifier = Modifier
                                    .fillMaxWidth()
                                    .padding(horizontal = 16.dp, vertical = 10.dp),
                                verticalArrangement = Arrangement.spacedBy(8.dp)
                            ) {
                                OrbMiniField("Provider type (openai, anthropic, infistar, google, xai, custom…)", addKeyProviderType, enabled = !savingKey) {
                                    addKeyProviderType = it
                                }
                                if (addKeyProviderType.trim().equals("infistar", ignoreCase = true)) {
                                    Text(
                                        text = "Endpoint: https://infistar.ai/v1 · Docs ↗",
                                        color = OrbStyle.textMuted,
                                        fontSize = 12.sp,
                                        lineHeight = 16.sp,
                                        modifier = Modifier.orbPressClickable {
                                            runCatching {
                                                context.startActivity(Intent(Intent.ACTION_VIEW, Uri.parse("https://doc.infistar.ai/en")))
                                            }
                                        }
                                    )
                                }
                                OrbMiniField("Name", nameDraft, enabled = !savingKey) { nameDraft = it }
                                OrbMiniField("API key", apiKeyDraft, secret = true, enabled = !savingKey) { apiKeyDraft = it }
                                if (addKeyProviderType.trim() == "custom") {
                                    OrbMiniField(
                                        if (isAdmin) "Base URL" else "Base URL (public https://)",
                                        baseUrlDraft,
                                        enabled = !savingKey
                                    ) { baseUrlDraft = it }
                                }
                                OrbMiniField("Requests / min limit (optional, e.g. 300)", rpmLimitDraft, enabled = !savingKey) { rpmLimitDraft = it }
                                OrbMiniField("Max concurrent requests (optional, e.g. 10)", maxConcurrencyDraft, enabled = !savingKey) { maxConcurrencyDraft = it }
                                Row(horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                                    Box(
                                        modifier = Modifier
                                            .clip(CircleShape)
                                            .background(if (addReady) Color.White else OrbStyle.border)
                                            .orbPressClickable(enabled = addReady) {
                                                saveApiKey(null)
                                            }
                                            .padding(horizontal = 14.dp, vertical = 7.dp)
                                    ) {
                                        Text(
                                            text = if (savingKey) "Saving…" else "Save",
                                            color = Color.Black,
                                            fontSize = 13.sp,
                                            fontWeight = FontWeight.SemiBold,
                                            maxLines = 1,
                                            softWrap = false
                                        )
                                    }
                                }
                                if (showDirectoryHints) {
                                    Text(
                                        text = "${OrbProviderDirectoryHint.COPY} ↗",
                                        color = OrbStyle.textMuted,
                                        fontSize = 12.sp,
                                        lineHeight = 16.sp,
                                        modifier = Modifier
                                            .orbPressClickable {
                                                runCatching {
                                                    context.startActivity(Intent(Intent.ACTION_VIEW, Uri.parse(OrbProviderDirectoryHint.URL)))
                                                }
                                            }
                                            .padding(top = 2.dp)
                                    )
                                }
                            }
                        }
                    }
                    if (showDirectoryHints) {
                        Text(
                            text = "${OrbProviderDirectoryHint.COPY} ↗",
                            color = OrbStyle.textMuted,
                            fontSize = 12.sp,
                            lineHeight = 16.sp,
                            modifier = Modifier
                                .padding(horizontal = 4.dp, vertical = 8.dp)
                                .orbPressClickable {
                                    runCatching {
                                        context.startActivity(Intent(Intent.ACTION_VIEW, Uri.parse(OrbProviderDirectoryHint.URL)))
                                    }
                                }
                        )
                    }
                }
            }
        }
    }

    removePrompt?.let { targetProvider ->
        val split = splitProviderDisplayName(targetProvider, providers)
        val label = split.account.ifEmpty { split.title }
        AlertDialog(
            onDismissRequest = {
                if (!busy) removePrompt = null
            },
            containerColor = OrbStyle.elevated,
            titleContentColor = Color.White,
            textContentColor = OrbStyle.textSecondary,
            title = { Text("Remove provider?", fontWeight = FontWeight.SemiBold) },
            text = {
                Text("Remove $label from shared inference accounts? Missions will no longer use its credentials.")
            },
            confirmButton = {
                TextButton(
                    enabled = !busy,
                    onClick = { removeProvider(targetProvider) }
                ) {
                    Text(if (busy) "Removing…" else "Remove", color = OrbStyle.error, fontWeight = FontWeight.SemiBold)
                }
            },
            dismissButton = {
                TextButton(
                    enabled = !busy,
                    onClick = { removePrompt = null }
                ) {
                    Text("Cancel", color = OrbStyle.textSecondary)
                }
            }
        )
    }

    resetPrompt?.let { (targetProvider, summary, idemKey) ->
        val split = splitProviderDisplayName(targetProvider, providers)
        val label = split.account.ifEmpty { split.title }
        val detailSentence = if (summary.detail.isNotEmpty()) "${summary.detail}. " else ""
        AlertDialog(
            onDismissRequest = {
                if (!resetBusy) {
                    resetDialogError = null
                    resetPrompt = null
                }
            },
            containerColor = OrbStyle.elevated,
            titleContentColor = Color.White,
            textContentColor = OrbStyle.textSecondary,
            title = { Text("Use subscription reset?", fontWeight = FontWeight.SemiBold) },
            text = {
                Column(verticalArrangement = Arrangement.spacedBy(8.dp)) {
                    Text("Redeem 1 banked subscription reset on $label? ${detailSentence}This immediately consumes a reset on your subscription and cannot be undone.")
                    resetDialogError?.takeIf { it.isNotEmpty() }?.let { errMsg ->
                        Text(errMsg, color = OrbStyle.error, fontSize = 12.sp)
                    }
                }
            },
            confirmButton = {
                TextButton(
                    enabled = !resetBusy,
                    onClick = {
                        resetBusy = true
                        resetDialogError = null
                        scope.launch {
                            try {
                                val body = mutableMapOf<String, Any?>("idempotency_key" to idemKey)
                                summary.primaryGrantId?.let { body["grant_id"] = it }
                                val resp = core.request(
                                    path = "/api/ai/providers/${core.encodeComponent(targetProvider.id)}/reset-usage",
                                    method = "POST",
                                    body = body
                                )
                                OrbJSON.dict(resp)?.let { usageEntries = usageEntries + (targetProvider.id to it) }
                                resetDialogError = null
                                resetPrompt = null
                                statusBanner = "Redeemed subscription reset"
                                loadProvidersAndUsage()
                                core.refreshAll()
                            } catch (e: Throwable) {
                                resetDialogError = e.message ?: "Reset failed; try again."
                                errorBanner = e.message
                            } finally {
                                resetBusy = false
                            }
                        }
                    }
                ) {
                    Text(if (resetBusy) "Resetting…" else "Use reset", color = OrbStyle.error, fontWeight = FontWeight.SemiBold)
                }
            },
            dismissButton = {
                TextButton(
                    enabled = !resetBusy,
                    onClick = {
                        resetDialogError = null
                        resetPrompt = null
                    }
                ) {
                    Text("Cancel", color = OrbStyle.textSecondary)
                }
            }
        )
    }
}


internal fun providerLoginPath(type: String?) =
    if (type == "mistral") "/api/ai/providers/mistral-login" else "/api/ai/providers/cli-proxy-login"

object OrbProviderLoginFlow {
    /** Subscription types offered by iOS `OrbProvidersSettingsView.subscriptionTypes`. */
    val subscriptionTypes = setOf("anthropic", "openai", "google", "xai", "kimi")
}

@Composable
private fun OrbQuotaPoolRow(pool: String, windows: List<OrbQuotaWindow>, monthlyUntil: QuotaReset.At? = null) {
    Column(modifier = Modifier.fillMaxWidth(), verticalArrangement = Arrangement.spacedBy(6.dp)) {
        if (pool.isNotEmpty()) {
            Text(text = pool, color = OrbStyle.textSecondary, fontSize = 12.sp, fontWeight = FontWeight.Medium)
        }
        if (windows.isEmpty()) {
            Text("Monthly · Not reported", color = OrbStyle.textSecondary, fontSize = 12.sp)
            OrbQuotaDeadline(monthlyUntil)
        }
        windows.forEach { (label, used, reset) ->
            val pct = (used * 100.0).roundToInt()
            val level = OrbQuotaLevel.of(used)
            Column(
                modifier = Modifier.fillMaxWidth().semantics(mergeDescendants = true) {},
                verticalArrangement = Arrangement.spacedBy(3.dp)
            ) {
                Text(
                    text = "${label.substringAfter(" · ")} · $pct% used",
                    color = level.color(OrbStyle.textSecondary),
                    fontWeight = if (level == OrbQuotaLevel.Normal) null else FontWeight.SemiBold,
                    fontSize = 12.sp
                )
                Box(modifier = Modifier.fillMaxWidth().height(4.dp).clip(CircleShape).background(OrbStyle.card)) {
                    Box(modifier = Modifier.fillMaxWidth(used.toFloat()).height(4.dp).clip(CircleShape).background(level.color(OrbStyle.inboxBlue)))
                }
                OrbQuotaDeadline(reset)
            }
        }
    }
}

@Composable
private fun OrbQuotaDeadline(reset: QuotaReset?) {
    val context = LocalContext.current
    val text = when (reset) {
        is QuotaReset.At -> {
            val date = java.util.Date(reset.millis)
            val day = android.text.format.DateFormat.getMediumDateFormat(context).format(date)
            val time = android.text.format.DateFormat.getTimeFormat(context).format(date)
            val label = if (reset.resetKnown) "Resets" else "Retry after"
            "$label $day, $time"
        }
        is QuotaReset.In -> "Resets in ${reset.duration}"
        null -> return
    }
    Text(text, color = OrbStyle.textSecondary, fontSize = 12.sp)
}

@Composable
private fun ReserveOnlySettings(core: OrbCore, account: String, initialValue: Boolean, onChanged: () -> Unit) {
    val scope = rememberCoroutineScope()
    var checked by remember(account, initialValue) { mutableStateOf(initialValue) }
    var saving by remember(account) { mutableStateOf(false) }
    var error by remember(account) { mutableStateOf("") }
    Column(verticalArrangement = Arrangement.spacedBy(4.dp)) {
        Row(
            modifier = Modifier.fillMaxWidth(),
            verticalAlignment = Alignment.CenterVertically,
            horizontalArrangement = Arrangement.SpaceBetween
        ) {
            Column(modifier = Modifier.weight(1f).padding(end = 8.dp)) {
                Text("Reserve only", color = Color.White, fontSize = 14.sp)
                Text(
                    "Use only when all non-reserve accounts are unavailable",
                    color = OrbStyle.textMuted,
                    fontSize = 12.sp
                )
            }
            Switch(
                checked = checked,
                enabled = !saving,
                onCheckedChange = { next ->
                    val prev = checked
                    checked = next
                    saving = true
                    error = ""
                    scope.launch {
                        try {
                            core.request(
                                "/api/ai/providers/${core.encodeComponent(account)}",
                                method = "PUT",
                                body = mapOf("reserve_only" to next)
                            )
                            onChanged()
                        } catch (e: Exception) {
                            if (e is kotlinx.coroutines.CancellationException) throw e
                            checked = prev
                            error = e.message?.takeIf { it.isNotBlank() } ?: "Could not update reserve-only setting."
                        } finally {
                            saving = false
                        }
                    }
                }
            )
        }
        if (error.isNotEmpty()) {
            Text(error, color = OrbStyle.error, fontSize = 12.sp)
        }
    }
}

@Composable
private fun AlternativeRouterSettings(core: OrbCore, account: String) {
    val scope = rememberCoroutineScope()
    var allowed by remember(core, account) { mutableStateOf<Boolean?>(null) }
    var requests by remember(core, account) { mutableStateOf(OrbAccountVpn.Requests()) }
    var error by remember(core, account) { mutableStateOf("") }
    val path = "/api/ai/providers/${core.encodeComponent(account)}/alternative-routers"
    suspend fun access(value: Boolean? = null): Boolean =
        OrbAccountVpn.routerAccess(
            if (value == null) core.request(path) else core.request(path, method = "PUT", body = mapOf("allowed" to value))
        ) ?: throw IllegalStateException("Missing router access")
    // A reread never disables the switch and never outlives a newer change.
    suspend fun update(value: Boolean? = null) {
        val started = requests.start(write = value != null) ?: return
        requests = started
        val request = started.latest
        var unconfirmed = ""
        try {
            if (value != null) {
                try {
                    allowed = access(value)
                    error = ""
                    return
                } catch (e: Exception) {
                    if (e is kotlinx.coroutines.CancellationException) throw e
                    // Core refused or could not confirm the change: show what it still reports.
                    unconfirmed = OrbAccountVpn.Labels.routerUnconfirmed
                }
            }
            val current = access()
            if (!requests.current(request)) return
            allowed = current
            error = unconfirmed
        } catch (e: Exception) {
            if (e is kotlinx.coroutines.CancellationException) throw e
            if (!requests.current(request)) return
            allowed = null
            error = OrbAccountVpn.readError(e, path, OrbAccountVpn.Labels.routerUpdate, OrbAccountVpn.Labels.routerUnavailable)
        } finally {
            if (value != null) requests = requests.saved()
        }
    }
    val lifecycleOwner = LocalLifecycleOwner.current
    LaunchedEffect(core, account, lifecycleOwner) {
        lifecycleOwner.lifecycle.repeatOnLifecycle(Lifecycle.State.RESUMED) { update() }
    }
    allowed?.let { current ->
        Row(verticalAlignment = Alignment.CenterVertically) {
            Text("Allow alternative routers")
            Switch(checked = current, enabled = !requests.saving, onCheckedChange = { value -> scope.launch { update(value) } })
        }
    }
    if (error.isNotEmpty()) Text(error)
    if (allowed == null && error.isNotEmpty()) {
        TextButton(onClick = { scope.launch { update() } }) { Text("Retry router settings") }
    }
}

@Composable
internal fun AccountVpnSettings(core: OrbCore, account: String, nativeAccount: Boolean, refreshKey: Int = 0) {
    val scope = rememberCoroutineScope()
    var route by remember(core, account) { mutableStateOf<OrbDict?>(null) }
    var requests by remember(core, account) { mutableStateOf(OrbAccountVpn.Requests()) }
    var error by remember(core, account) { mutableStateOf("") }
    var menu by remember(core, account) { mutableStateOf(false) }
    val path = "/api/ai/providers/${core.encodeComponent(account)}/vpn"
    // A reread never disables the controls and never outlives a newer selection.
    suspend fun update(country: String? = null) {
        val started = requests.start(write = country != null) ?: return
        requests = started
        val request = started.latest
        if (country != null) error = ""
        try {
            val result = if (country == null) core.request(path)
                else core.request(path, method = "PUT", body = OrbAccountVpn.write(country))
            if (!requests.current(request)) return
            val confirmed = OrbAccountVpn.route(result)
            // A reread keeps the message of a selection Core refused.
            if (route == null || confirmed == null) error = if (confirmed == null) OrbAccountVpn.Labels.routeUnavailable else ""
            route = confirmed
        } catch (e: Exception) {
            if (e is kotlinx.coroutines.CancellationException) throw e
            if (!requests.current(request)) return
            if (country == null) {
                // A failed read leaves the route unconfirmed.
                route = null
                error = OrbAccountVpn.readError(e, path, OrbAccountVpn.Labels.vpnUpdate, OrbAccountVpn.Labels.routeUnavailable)
            } else {
                error = e.localizedMessage ?: "Connection settings unavailable."
            }
        } finally {
            if (country != null) requests = requests.saved()
        }
    }
    val busy = requests.saving
    val view = route?.let { OrbAccountVpn.view(it, nativeAccount) }
    val lifecycleOwner = LocalLifecycleOwner.current
    LaunchedEffect(core, account, lifecycleOwner, refreshKey) {
        lifecycleOwner.lifecycle.repeatOnLifecycle(Lifecycle.State.RESUMED) { update() }
    }
    LaunchedEffect(core, account, lifecycleOwner, view?.poll == true) {
        // Verification is still running: reread until it settles or the row closes.
        if (view?.poll == true) lifecycleOwner.lifecycle.repeatOnLifecycle(Lifecycle.State.RESUMED) {
            while (true) {
                kotlinx.coroutines.delay(5_000)
                update()
            }
        }
    }
    view?.let { current ->
        Box {
            TextButton(enabled = current.editable && !busy, onClick = { menu = true }) {
                Text("Account connection · ${current.selectedLabel}")
            }
            androidx.compose.material3.DropdownMenu(expanded = menu, onDismissRequest = { menu = false }) {
                (listOf("") + current.countries).forEach { country ->
                    androidx.compose.material3.DropdownMenuItem(
                        text = { Text(if (country == current.selected) current.selectedLabel else country.ifEmpty { "Direct" }) },
                        onClick = { menu = false; scope.launch { update(country) } }
                    )
                }
            }
        }
        if (current.confirmDirect) {
            TextButton(enabled = !busy, onClick = { scope.launch { update("") } }) { Text("Confirm Direct route") }
        }
        if (current.notice.isNotEmpty()) Text(current.notice)
        if (!current.editable) {
            TextButton(enabled = !busy, onClick = { scope.launch { update() } }) { Text("Refresh connection settings") }
        }
        if (current.status.isNotEmpty()) Text(current.status)
        current.exits.forEach { address -> Text(address) }
        if (current.retry) {
            TextButton(enabled = current.editable && !busy, onClick = { scope.launch { update(current.selected) } }) {
                Text("Retry verification")
            }
        }
    }
    if (error.isNotEmpty()) Text(error)
    // Only an unread route is reread; a refused selection is made again from the row.
    if (route == null && error.isNotEmpty()) {
        TextButton(onClick = { scope.launch { update() } }) { Text("Retry connection settings") }
    }
}

package sh.sandboxed.dashboard.orb

import androidx.compose.foundation.background
import androidx.compose.foundation.border
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.filled.Close
import androidx.compose.material3.Icon
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.platform.testTag
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.StateFlow
import sh.sandboxed.dashboard.BuildConfig

/** Commit stamp of a build; null means unknown, and unknown never shows a notice. Core's stamp
 * may also say how far behind this app's build is (`client_commits_behind`, from its history),
 * which counts when the app does not know its own commit count. */
data class OrbBuildStamp(val sha: String?, val time: Long?, val commits: Long?, val clientCommitsBehind: Long? = null) {
    companion object {
        /** This app's stamp, baked into BuildConfig by app/build.gradle.kts. */
        val app: OrbBuildStamp
            get() = OrbBuildStamp(
                sha = BuildConfig.ORB_BUILD_SHA.ifBlank { null },
                time = OrbBuildSkew.stampNumber(BuildConfig.ORB_BUILD_TIME),
                commits = OrbBuildSkew.stampNumber(BuildConfig.ORB_BUILD_COMMITS),
            )
    }
}

data class OrbBuildSkewResult(val reason: Reason, val commitsBehind: Long?, val hoursBehind: Long?) {
    enum class Reason(val wire: String) { Commits("commits"), Age("age") }
}

/**
 * Is this app far behind the Core it talks to (docs/specs/version-skew.md)? Same rule
 * and names as desktop `buildSkew.ts` and iOS `OrbBuildSkew`, checked against
 * shared/orb-spec/fixtures/version-skew.json.
 */
object OrbBuildSkew {
    const val COMMITS_THRESHOLD = 5L
    const val AGE_THRESHOLD_SECONDS = 24L * 60 * 60
    private const val RECHECK_MS = 30L * 60 * 1000
    private val SHA = Regex("^[0-9a-f]{7,40}$")

    fun buildSkew(client: OrbBuildStamp, core: OrbBuildStamp): OrbBuildSkewResult? {
        val a = client.sha?.trim()?.lowercase().orEmpty()
        val b = core.sha?.trim()?.lowercase().orEmpty()
        if (!SHA.matches(a) || !SHA.matches(b) || a.startsWith(b) || b.startsWith(a)) return null
        val commitsBehind = if (client.commits != null && core.commits != null) core.commits - client.commits
            else core.clientCommitsBehind
        val age = if (client.time != null && core.time != null) core.time - client.time else null
        val hoursBehind = age?.takeIf { it >= 0 }?.let { it / 3600 }
        if (commitsBehind != null && commitsBehind >= COMMITS_THRESHOLD) {
            return OrbBuildSkewResult(OrbBuildSkewResult.Reason.Commits, commitsBehind, hoursBehind)
        }
        if (age != null && age >= AGE_THRESHOLD_SECONDS) {
            return OrbBuildSkewResult(OrbBuildSkewResult.Reason.Age, commitsBehind, hoursBehind)
        }
        return null
    }

    fun buildSkewMessage(skew: OrbBuildSkewResult): String {
        val days = maxOf(1L, (skew.hoursBehind ?: 24L) / 24)
        val behind = if (skew.reason == OrbBuildSkewResult.Reason.Commits) "${skew.commitsBehind} commits behind"
        else "about $days ${if (days == 1L) "day" else "days"} older than"
        return "This app is $behind Orb on the server. Update it to get the latest fixes."
    }

    /** A positive integer from BuildConfig or a health field; anything else is unknown. */
    fun stampNumber(value: Any?): Long? {
        val n = when (value) {
            is Int -> value.toLong()
            is Long -> value
            is Double -> if (value % 1.0 == 0.0 && kotlin.math.abs(value) < 9e15) value.toLong() else null
            is String -> value.trim().toLongOrNull()
            else -> null
        }
        return n?.takeIf { it > 0 }
    }

    private val serverBuildFlow = MutableStateFlow<OrbBuildStamp?>(null)
    /** Core's build stamp from the last `/api/health`; null until probed. */
    val serverBuild: StateFlow<OrbBuildStamp?> = serverBuildFlow

    fun stampFromHealth(health: Any?): OrbBuildStamp {
        val dict = OrbJSON.dict(health)
        return OrbBuildStamp(
            sha = (dict?.get("build") as? String)?.trim()?.ifEmpty { null },
            time = stampNumber(dict?.get("build_time")),
            commits = stampNumber(dict?.get("build_commits")),
            clientCommitsBehind = (dict?.get("client_commits_behind") as? Number)?.toLong()?.takeIf { it >= 0 },
        )
    }

    /** `/api/health`, asking Core how far behind this app's build is. */
    fun healthPath(app: OrbBuildStamp = OrbBuildStamp.app): String {
        val sha = app.sha?.trim()?.lowercase().orEmpty()
        return if (SHA.matches(sha)) "/api/health?client_build=$sha" else "/api/health"
    }

    /** Re-reads Core's stamp while the app is visible; a failure keeps the last one. */
    suspend fun monitor(core: OrbCore) {
        while (true) {
            try {
                serverBuildFlow.value = stampFromHealth(core.request(healthPath(), allowAuthRetry = false))
            } catch (e: CancellationException) {
                throw e
            } catch (t: Throwable) {
                OrbLog.w(OrbLog.Category.Network, "build stamp: /api/health unavailable", t)
            }
            kotlinx.coroutines.delay(RECHECK_MS)
        }
    }

    fun clear() { serverBuildFlow.value = null }
}

/** A calm home-screen note when this app is far behind Core (never a modal). */
@Composable
fun OrbBuildSkewBanner(skew: OrbBuildSkewResult, onDismiss: () -> Unit) {
    Row(
        modifier = Modifier
            .fillMaxWidth()
            .clip(RoundedCornerShape(12.dp))
            .background(OrbStyle.surface)
            .border(1.dp, OrbStyle.border, RoundedCornerShape(12.dp))
            .padding(horizontal = 12.dp, vertical = 8.dp)
            .testTag("home.build-skew"),
        verticalAlignment = Alignment.CenterVertically,
        horizontalArrangement = Arrangement.spacedBy(8.dp)
    ) {
        Box(modifier = Modifier.size(6.dp).clip(CircleShape).background(OrbStyle.warning))
        Text(
            text = OrbBuildSkew.buildSkewMessage(skew),
            color = OrbStyle.textSecondary,
            fontSize = 12.sp,
            modifier = Modifier.weight(1f)
        )
        Icon(
            Icons.Default.Close,
            contentDescription = "Dismiss",
            tint = OrbStyle.textMuted,
            modifier = Modifier.size(16.dp).orbPressClickable(onClick = onDismiss)
        )
    }
}

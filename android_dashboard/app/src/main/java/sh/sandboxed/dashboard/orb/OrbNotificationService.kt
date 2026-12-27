package sh.sandboxed.dashboard.orb

import android.app.Notification
import android.app.NotificationChannel
import android.app.NotificationManager
import android.app.Service
import android.content.BroadcastReceiver
import android.content.Context
import android.content.Intent
import android.content.pm.ServiceInfo
import android.os.IBinder
import androidx.core.app.RemoteInput
import androidx.core.content.ContextCompat
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.cancel
import kotlinx.coroutines.channels.Channel
import kotlinx.coroutines.delay
import kotlinx.coroutines.isActive
import kotlinx.coroutines.launch
import kotlinx.coroutines.selects.select
import kotlinx.coroutines.withTimeoutOrNull

/** Pure decisions for the background bridge, kept free of Android types so they unit-test on the JVM. */
object OrbNotificationBridgePolicy {
    const val SAFETY_POLL_MS = 60_000L
    const val DEBOUNCE_MS = 1_500L

    /** Which presentation-stream events can change the Inbox (activity labels cannot). */
    fun shouldRefresh(eventType: String?, kind: String?): Boolean = when (eventType) {
        "mission_presentation" -> kind != "mission_activity"
        "mission_placement_changed", "status", "stream_lagged" -> true
        else -> false
    }

    fun backoffMs(attempt: Int): Long = (2_000L shl attempt.coerceIn(0, 5)).coerceAtMost(60_000L)

    /** A typed reply that equals an option label answers the pending interaction; anything else is a message. */
    fun matchOption(pending: OrbInboxPendingInteraction?, text: String): OrbInboxInteractionOption? =
        pending?.options?.firstOrNull { it.label.equals(text.trim(), ignoreCase = true) }

    /**
     * Runs `Service.startForeground(...)` safely: Android 14+ throws
     * `ForegroundServiceStartNotAllowedException` inside `startForeground` (e.g. when the OS
     * restarts a `START_STICKY` service with a `null` intent in the background while the app is
     * not battery-exempt). Degrading to `false` lets `onStartCommand` `stopSelf()` and return
     * `START_NOT_STICKY` instead of crashing the app process.
     */
    inline fun tryPromoteForeground(
        promote: () -> Unit,
        onRefused: (Exception) -> Unit,
    ): Boolean = try {
        promote()
        true
    } catch (e: Exception) {
        onRefused(e)
        false
    }
}

/**
 * Foreground service that keeps a lightweight SSE connection to Core open so `Needs You` and
 * decision Inbox items raise OS notifications while Orb is closed. It reuses the in-app
 * pipeline (`refreshMissionsQuietly` → `OrbInboxModel.build` → `OrbNotifications.reconcile`),
 * so signatures/deduplication are shared with the foreground UI.
 */
class OrbNotificationService : Service() {
    private var scope: CoroutineScope? = null

    override fun onBind(intent: Intent?): IBinder? = null

    override fun onStartCommand(intent: Intent?, flags: Int, startId: Int): Int {
        if (!startForegroundCompat()) {
            isRunning = false
            stopSelf(startId)
            return START_NOT_STICKY
        }
        isRunning = true
        if (scope == null) {
            val s = CoroutineScope(SupervisorJob() + Dispatchers.IO)
            scope = s
            s.launch { run() }
        }
        return START_STICKY
    }

    override fun onDestroy() {
        isRunning = false
        scope?.cancel()
        scope = null
        super.onDestroy()
    }

    private fun startForegroundCompat(): Boolean = OrbNotificationBridgePolicy.tryPromoteForeground(
        promote = {
            val nm = getSystemService(NOTIFICATION_SERVICE) as NotificationManager
            // A channel's importance is frozen once created: installs that first made
            // "orb_bridge" at LOW kept a status-bar icon. Use a fresh id so MIN applies.
            LEGACY_BRIDGE_CHANNELS.forEach { runCatching { nm.deleteNotificationChannel(it) } }
            nm.createNotificationChannel(
                NotificationChannel(CHANNEL_BRIDGE, "Overview", NotificationManager.IMPORTANCE_MIN).apply {
                    description = "One quiet, updating summary of running and finished missions. Keeps Orb listening for approvals while the app is closed."
                    setShowBadge(false)
                    setSound(null, null)
                    enableVibration(false)
                }
            )
            OrbNotifications.init(applicationContext, startBridge = false)
            val n: Notification = OrbNotifications.foregroundNotification(this)
            startForeground(FGS_ID, n, ServiceInfo.FOREGROUND_SERVICE_TYPE_SPECIAL_USE)
        },
        onRefused = { e -> OrbLog.w(OrbLog.Category.Notify, "bridge startForeground refused", e) }
    )

    private suspend fun run() {
        val ctx = applicationContext
        OrbNotificationBridge.ensureInit(ctx)
        val core = OrbCore.getInstance(ctx)
        var attempt = 0
        while (scope?.isActive == true) {
            if (!OrbNotifications.notificationsEnabled) { stopSelf(); return }
            if (!core.isConfigured) { delay(30_000L); continue }
            val trigger = Channel<Unit>(Channel.CONFLATED)
            val closed = Channel<Unit>(Channel.CONFLATED)
            val source = core.openSync(
                path = "/api/control/stream?profile=presentation&kinds=mission_presentation",
                onEvent = { type, data ->
                    attempt = 0
                    val kind = if (type == "mission_presentation") {
                        OrbJSON.str(OrbJSON.dict(OrbJSON.parse(data)), "kind")
                    } else null
                    if (OrbNotificationBridgePolicy.shouldRefresh(type, kind)) trigger.trySend(Unit)
                },
                onClosed = { closed.trySend(Unit) }
            )
            try {
                OrbNotificationBridge.refreshAndReconcile(core)
                while (scope?.isActive == true) {
                    val which = withTimeoutOrNull(OrbNotificationBridgePolicy.SAFETY_POLL_MS) {
                        select<Int> {
                            trigger.onReceive { 1 }
                            closed.onReceive { 2 }
                        }
                    }
                    if (which == 2) break
                    if (which == 1) {
                        delay(OrbNotificationBridgePolicy.DEBOUNCE_MS)
                        trigger.tryReceive()
                    }
                    OrbNotificationBridge.refreshAndReconcile(core)
                }
            } finally {
                source.cancel()
            }
            delay(OrbNotificationBridgePolicy.backoffMs(attempt))
            attempt += 1
        }
    }

    companion object {
        const val CHANNEL_BRIDGE = "orb_overview"
        private val LEGACY_BRIDGE_CHANNELS = listOf("orb_bridge")
        const val FGS_ID = 0x0FB1D6E

        @Volatile var isRunning = false
            private set

        fun start(context: Context) {
            try {
                ContextCompat.startForegroundService(context, Intent(context, OrbNotificationService::class.java))
            } catch (e: Exception) {
                // Background-start restrictions: the next app launch or boot retries.
                OrbLog.w(OrbLog.Category.Notify, "bridge start refused", e)
            }
        }

        fun stop(context: Context) {
            context.stopService(Intent(context, OrbNotificationService::class.java))
        }
    }
}

/** Shared glue between the service, the reply receiver and the foreground-less process. */
internal object OrbNotificationBridge {
    fun ensureInit(context: Context) {
        val app = context.applicationContext
        OrbCore.getInstance(app)
        OrbProjectAppearance.init(app)
        OrbMissionUnreadStore.init(app)
        OrbInboxModel.init(app)
        OrbInboxSettings.init(app)
        OrbInboxDigestStore.init(app)
        OrbNotifications.init(app, startBridge = false)
    }

    suspend fun refreshAndReconcile(core: OrbCore) {
        if (core.isForeground.value) return // the Inbox UI reconciles itself
        core.refreshMissionsQuietly()
        val projects = core.projects.value
        val missions = core.missions.value
        OrbNotifications.reconcile(
            OrbInboxModel.build(projects, missions),
            OrbInboxModel.workingMissions(projects, missions)
        )
    }

    /** Answers an Inbox item from the notification shade. Returns true when Core accepted it. */
    suspend fun reply(context: Context, missionId: String, text: String): Boolean {
        ensureInit(context)
        val core = OrbCore.getInstance(context)
        if (!core.isConfigured || text.isBlank()) return false
        return try {
            if (!core.hasLoadedSuccessfully.value || core.missions.value.none { it.id == missionId }) {
                core.refreshMissionsQuietly()
            }
            val item = OrbInboxModel.build(core.projects.value, core.missions.value).firstOrNull { it.id == missionId }
            val pending = item?.pendingInteraction
            val option = OrbNotificationBridgePolicy.matchOption(pending, text)
            if (pending != null && option != null) {
                core.request(
                    path = "/api/control/tool_result",
                    method = "POST",
                    body = mapOf("tool_call_id" to pending.callId, "name" to pending.toolName, "result" to option.payload)
                )
            } else {
                core.sendMissionMessage(missionId, text.trim())
            }
            item?.let { OrbMissionUnreadStore.markSeen(it.mission) }
            core.refreshMissionsQuietly()
            true
        } catch (e: Exception) {
            OrbLog.w(OrbLog.Category.Notify, "notification reply failed", e)
            false
        }
    }
}

/** Receives the `RemoteInput` reply typed in the shade / on the Razr cover screen. */
class OrbNotificationReplyReceiver : BroadcastReceiver() {
    override fun onReceive(context: Context, intent: Intent) {
        val missionId = intent.getStringExtra(EXTRA_MISSION_ID)?.takeIf { it.isNotBlank() } ?: return
        val text = RemoteInput.getResultsFromIntent(intent)?.getCharSequence(KEY_REPLY)?.toString()?.trim()
        if (text.isNullOrEmpty()) return
        val app = context.applicationContext
        val result = goAsync()
        CoroutineScope(SupervisorJob() + Dispatchers.IO).launch {
            try {
                val ok = OrbNotificationBridge.reply(app, missionId, text)
                OrbNotifications.finishReply(app, missionId, ok)
            } finally {
                result.finish()
            }
        }
    }

    companion object {
        const val KEY_REPLY = "orb_reply_text"
        const val EXTRA_MISSION_ID = "orb_mission_id"
    }
}

/** Restarts the bridge after a reboot or app update. */
class OrbNotificationBootReceiver : BroadcastReceiver() {
    override fun onReceive(context: Context, intent: Intent) {
        val app = context.applicationContext
        OrbNotificationBridge.ensureInit(app)
        if (OrbNotifications.notificationsEnabled && OrbCore.getInstance(app).isConfigured) {
            OrbNotificationService.start(app)
        }
    }
}

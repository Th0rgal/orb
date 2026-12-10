package sh.sandboxed.dashboard.orb

import android.Manifest
import android.app.Notification
import android.app.NotificationChannel
import android.app.NotificationManager
import android.app.PendingIntent
import android.content.Context
import android.content.Intent
import android.content.SharedPreferences
import android.content.pm.PackageManager
import android.net.Uri
import android.os.Build
import android.os.Bundle
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.setValue
import androidx.core.app.NotificationCompat
import androidx.core.app.NotificationManagerCompat
import androidx.core.app.RemoteInput
import androidx.core.content.ContextCompat
import sh.sandboxed.dashboard.MainActivity
import sh.sandboxed.dashboard.R

data class OrbInboxFocusTarget(
    val missionId: String,
    val expandPeek: Boolean = true,
    val openReply: Boolean = false
)

object OrbNotifications {
    private const val PREFS_KEY = "orb.notifications.v1"
    private const val KEY_ENABLED = "enabled"
    private const val KEY_SEEDED_ACCOUNTS = "seeded_accounts_v2"
    private const val KEY_SIGNATURES_PREFIX = "alert:"
    private val LEGACY_KEY_PREFIXES = listOf("sig:", "seeded_accounts")

    const val CHANNEL_NEEDS_YOU = "orb_inbox_needs_you"
    private val LEGACY_CHANNELS = listOf("orb_inbox_ready", "orb_inbox_ready_quiet")
    private const val GROUP_NEEDS_YOU = "orb.needs_you"
    private const val GROUP_OVERVIEW = "orb.overview"
    private const val SUMMARY_ID = 0x0FB1D6F
    private const val OVERVIEW_REQUEST = 0x0FB1D70
    private val ACCENT = 0xFF86AEE4.toInt()

    private var appContext: Context? = null
    private var prefs: SharedPreferences? = null
    private val deliveredSignatures = mutableMapOf<String, String>()
    private val seededAccounts = mutableSetOf<String>()

    var notificationsEnabled by mutableStateOf(true)
        private set

    var pendingInboxFocus by mutableStateOf<OrbInboxFocusTarget?>(null)
        private set

    fun init(context: Context, startBridge: Boolean = true) {
        if (appContext != null) return
        val ctx = context.applicationContext
        appContext = ctx
        val p = ctx.getSharedPreferences(PREFS_KEY, Context.MODE_PRIVATE)
        prefs = p
        notificationsEnabled = p.getBoolean(KEY_ENABLED, true)
        seededAccounts.addAll(p.getStringSet(KEY_SEEDED_ACCOUNTS, emptySet()) ?: emptySet())
        // Older per-mission signatures used another format; drop them and re-seed silently once.
        val legacy = p.all.keys.filter { k -> k != KEY_SEEDED_ACCOUNTS && LEGACY_KEY_PREFIXES.any { k.startsWith(it) } }
        if (legacy.isNotEmpty()) p.edit().apply { legacy.forEach { remove(it) } }.apply()
        for ((k, v) in p.all) {
            if (k.startsWith(KEY_SIGNATURES_PREFIX) && v is String) {
                deliveredSignatures[k.removePrefix(KEY_SIGNATURES_PREFIX)] = v
            }
        }
        ensureChannels(ctx)
        if (startBridge && notificationsEnabled) startBridgeIfPossible(ctx)
    }

    /** Starts the background SSE bridge once an account is configured and notifications are allowed. */
    private fun startBridgeIfPossible(ctx: Context) {
        if (!canPostNotifications(ctx)) return
        if (!OrbCore.getInstance(ctx).isConfigured) return
        OrbNotificationService.start(ctx)
    }

    fun setEnabled(enabled: Boolean) {
        notificationsEnabled = enabled
        prefs?.edit()?.putBoolean(KEY_ENABLED, enabled)?.apply()
        if (!enabled) {
            appContext?.let {
                OrbNotificationService.stop(it)
                NotificationManagerCompat.from(it).cancelAll()
            }
        } else {
            appContext?.let { startBridgeIfPossible(it) }
        }
    }

    fun requestInboxFocus(missionId: String, expandPeek: Boolean = true, openReply: Boolean = false) {
        val clean = missionId.trim()
        if (clean.isNotEmpty()) {
            pendingInboxFocus = OrbInboxFocusTarget(clean, expandPeek, openReply)
        }
    }

    fun consumeInboxFocus(): OrbInboxFocusTarget? {
        val target = pendingInboxFocus
        pendingInboxFocus = null
        return target
    }

    private fun ensureChannels(context: Context) {
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.O) return
        val nm = context.getSystemService(Context.NOTIFICATION_SERVICE) as? NotificationManager ?: return
        // Routine results now live in the background overview, so the per-mission ready channels go.
        LEGACY_CHANNELS.forEach { runCatching { nm.deleteNotificationChannel(it) } }

        val needsYouChannel = NotificationChannel(
            CHANNEL_NEEDS_YOU,
            "Needs you",
            NotificationManager.IMPORTANCE_HIGH
        ).apply {
            description = "An agent is asking a question, waiting for an approval, or is blocked."
            setBypassDnd(true)
            enableVibration(true)
        }
        nm.createNotificationChannel(needsYouChannel)
    }

    data class ChannelState(val id: String, val name: String, val importance: Int, val enabled: Boolean)

    /** Permission + channel state for Settings → Debug info. */
    fun diagnostics(context: Context): Pair<Boolean, List<ChannelState>> {
        val permitted = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU) {
            ContextCompat.checkSelfPermission(context, Manifest.permission.POST_NOTIFICATIONS) == PackageManager.PERMISSION_GRANTED
        } else {
            NotificationManagerCompat.from(context).areNotificationsEnabled()
        }
        val nm = context.getSystemService(Context.NOTIFICATION_SERVICE) as? NotificationManager
        val channels = listOf(CHANNEL_NEEDS_YOU, OrbNotificationService.CHANNEL_BRIDGE).map { id ->
            val ch = nm?.getNotificationChannel(id)
            ChannelState(
                id = id,
                name = ch?.name?.toString() ?: "(missing)",
                importance = ch?.importance ?: -1,
                enabled = ch != null && ch.importance != NotificationManager.IMPORTANCE_NONE
            )
        }
        return permitted to channels
    }

    private fun canPostNotifications(context: Context): Boolean {
        if (!notificationsEnabled) return false
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU) {
            return ContextCompat.checkSelfPermission(
                context,
                Manifest.permission.POST_NOTIFICATIONS
            ) == PackageManager.PERMISSION_GRANTED
        }
        return NotificationManagerCompat.from(context).areNotificationsEnabled()
    }

    private fun notificationIdFor(missionId: String): Int =
        ("orb.inbox.$missionId").hashCode()

    @Volatile private var lastOverview: OrbNotificationOverview? = null
    private var postedOverviewSignature: String? = null

    /**
     * Single owner of what the shade shows. Routine work (running, ready, failed) updates the
     * background-connection notification in place; only missions that need the user get their own
     * card, and only a new question interrupts. Cards whose mission was read, resolved or resumed
     * are removed. A dismissed card stays dismissed until its question changes.
     */
    @Synchronized
    fun reconcile(items: List<OrbInboxItem>, workingMissions: List<OrbRow>) {
        val ctx = appContext ?: return
        val core = OrbCore.shared
        val account = inboxAccountScope(core.baseURL, core.token)
        if (account.isEmpty() || !core.isConfigured) return

        val plan = OrbNotificationModel.plan(items, workingMissions)
        val nm = NotificationManagerCompat.from(ctx)
        val alertIds = plan.alerts.map { it.missionId }.toSet()

        val stale = deliveredSignatures.keys.filter { it !in alertIds }
        if (stale.isNotEmpty()) {
            val editor = prefs?.edit()
            for (mid in stale) {
                nm.cancel(notificationIdFor(mid))
                val resolved = workingMissions.any { it.id == mid } || items.any { it.id == mid }
                if (resolved) {
                    deliveredSignatures.remove(mid)
                    editor?.remove("$KEY_SIGNATURES_PREFIX$mid")
                }
            }
            editor?.apply()
        }

        lastOverview = plan.overview
        if (!canPostNotifications(ctx)) return
        postOverview(ctx, nm, plan.overview)

        val seeding = seededAccounts.add(account)
        if (seeding) prefs?.edit()?.putStringSet(KEY_SEEDED_ACCOUNTS, seededAccounts.toSet())?.apply()

        val postedNow = mutableSetOf<String>()
        for (alert in plan.alerts) {
            if (deliveredSignatures[alert.missionId] == alert.signature) continue
            deliveredSignatures[alert.missionId] = alert.signature
            prefs?.edit()?.putString("$KEY_SIGNATURES_PREFIX${alert.missionId}", alert.signature)?.apply()
            val item = items.firstOrNull { it.id == alert.missionId } ?: continue
            // The first sync on an account records what is already pending without posting it.
            if (!seeding) {
                postAlert(ctx, nm, alert, item)
                postedNow.add(alert.missionId)
            }
        }
        postAlertSummary(ctx, nm, plan.alerts, postedNow)
    }

    private fun openInboxIntent(context: Context, missionId: String?, reply: Boolean, requestCode: Int): PendingIntent {
        val uri = if (missionId == null) "orb://inbox"
        else "orb://inbox/${Uri.encode(missionId)}?peek=1" + if (reply) "&reply=1" else ""
        val intent = Intent(context, MainActivity::class.java).apply {
            action = Intent.ACTION_VIEW
            data = Uri.parse(uri)
            flags = Intent.FLAG_ACTIVITY_SINGLE_TOP or Intent.FLAG_ACTIVITY_CLEAR_TOP
        }
        return PendingIntent.getActivity(context, requestCode, intent, PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE)
    }

    /** What the background service starts in the foreground with: the current overview. */
    @Synchronized
    fun foregroundNotification(context: Context): Notification {
        postedOverviewSignature = lastOverview?.signature
        return overviewNotification(context)
    }

    /** The quiet overview, shared with the background service so it never adds a second permanent card. */
    private fun overviewNotification(context: Context): Notification {
        val overview = lastOverview
        val builder = NotificationCompat.Builder(context, OrbNotificationService.CHANNEL_BRIDGE)
            .setSmallIcon(R.drawable.ic_stat_orb)
            .setColor(ACCENT)
            .setContentTitle(overview?.title ?: "Orb")
            .setContentText(overview?.text ?: OrbNotificationModel.IDLE_TEXT)
            .setContentIntent(openInboxIntent(context, null, false, OVERVIEW_REQUEST))
            .setOngoing(true)
            .setSilent(true)
            .setOnlyAlertOnce(true)
            .setShowWhen(false)
            .setGroup(GROUP_OVERVIEW)
            .setPriority(NotificationCompat.PRIORITY_MIN)
            .setCategory(NotificationCompat.CATEGORY_SERVICE)
        if (overview != null && overview.entries.isNotEmpty()) {
            builder.setStyle(NotificationCompat.InboxStyle().also { style ->
                overview.entries.forEach { style.addLine(it.line) }
            })
        }
        overview?.let { OrbNotificationModel.overviewBadge(it) }?.let { builder.setLargeIcon(OrbNotificationArt.icon(context, it)) }
        return builder.build()
    }

    private fun postOverview(context: Context, nm: NotificationManagerCompat, overview: OrbNotificationOverview) {
        if (!OrbNotificationService.isRunning) return
        val sig = overview.signature
        if (sig == postedOverviewSignature) return
        postedOverviewSignature = sig
        notifySafely(nm, OrbNotificationService.FGS_ID, overviewNotification(context))
    }

    private fun postAlert(
        context: Context,
        nm: NotificationManagerCompat,
        alert: OrbNotificationAlert,
        item: OrbInboxItem
    ) {
        val id = notificationIdFor(alert.missionId)
        val body = listOfNotNull(alert.text, alert.detail).joinToString("\n")
        val builder = NotificationCompat.Builder(context, CHANNEL_NEEDS_YOU)
            .setSmallIcon(R.drawable.ic_stat_orb)
            .setColor(ACCENT)
            .setLargeIcon(OrbNotificationArt.icon(context, OrbNotificationModel.badgeFor(alert.state)))
            .setContentTitle(alert.title)
            .setSubText(alert.header)
            .setContentText(alert.text)
            .setStyle(NotificationCompat.BigTextStyle().bigText(body))
            .setGroup(GROUP_NEEDS_YOU)
            .setAutoCancel(true)
            .setPriority(NotificationCompat.PRIORITY_HIGH)
            .setContentIntent(openInboxIntent(context, alert.missionId, false, id))
            .addExtras(Bundle().apply {
                putBoolean("monolith_banner", alert.interrupts)
                putString("monolith_tier", "priority")
                putString("monolith_badge", "ORB")
                putLong("monolith_accent", ACCENT.toLong() and 0xFFFFFFFFL)
            })
        updatedAtMillis(item)?.let { builder.setWhen(it).setShowWhen(true) }

        if (alert.opensReply) {
            // Direct reply from the shade / Razr cover screen; needs a MUTABLE explicit PendingIntent.
            val remoteInput = RemoteInput.Builder(OrbNotificationReplyReceiver.KEY_REPLY)
                .setLabel(if (alert.state == OrbAlertState.Question) "Answer" else "Reply")
                .apply { if (alert.choices.isNotEmpty()) setChoices(alert.choices.toTypedArray()) }
                .build()
            val replyBroadcast = Intent(context, OrbNotificationReplyReceiver::class.java).apply {
                putExtra(OrbNotificationReplyReceiver.EXTRA_MISSION_ID, alert.missionId)
            }
            val replyPendingIntent = PendingIntent.getBroadcast(
                context, id + 1, replyBroadcast,
                PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_MUTABLE
            )
            builder.addAction(
                NotificationCompat.Action.Builder(0, OrbNotificationModel.ACTION_REPLY, replyPendingIntent)
                    .addRemoteInput(remoteInput)
                    .setSemanticAction(NotificationCompat.Action.SEMANTIC_ACTION_REPLY)
                    .setShowsUserInterface(false)
                    .setAllowGeneratedReplies(false)
                    .build()
            )
        } else {
            builder.addAction(0, OrbNotificationModel.ACTION_REVIEW, openInboxIntent(context, alert.missionId, false, id + 2))
        }
        notifySafely(nm, id, builder.build())
    }

    /** Explicit group summary so several Needs-you cards collapse into one Orb stack. */
    private fun postAlertSummary(
        context: Context,
        nm: NotificationManagerCompat,
        alerts: List<OrbNotificationAlert>,
        postedNow: Set<String>
    ) {
        val system = context.getSystemService(Context.NOTIFICATION_SERVICE) as? NotificationManager
        val shown = runCatching { system?.activeNotifications?.map { it.id }?.toSet() }.getOrNull() ?: emptySet()
        val visible = alerts.filter { it.missionId in postedNow || notificationIdFor(it.missionId) in shown }
        if (visible.size < 2) {
            nm.cancel(SUMMARY_ID)
            return
        }
        val style = NotificationCompat.InboxStyle()
        visible.forEach { style.addLine("${it.title} · ${OrbNotificationModel.clip(it.text, OrbNotificationModel.MAX_DETAIL_CHARS)}") }
        val n = NotificationCompat.Builder(context, CHANNEL_NEEDS_YOU)
            .setSmallIcon(R.drawable.ic_stat_orb)
            .setColor(ACCENT)
            .setContentTitle("${visible.size} need you")
            .setStyle(style)
            .setGroup(GROUP_NEEDS_YOU)
            .setGroupSummary(true)
            .setGroupAlertBehavior(NotificationCompat.GROUP_ALERT_CHILDREN)
            .setSilent(true)
            .setAutoCancel(true)
            .setContentIntent(openInboxIntent(context, null, false, SUMMARY_ID))
            .build()
        notifySafely(nm, SUMMARY_ID, n)
    }

    private fun updatedAtMillis(item: OrbInboxItem): Long? =
        runCatching { java.time.Instant.parse(item.updatedAt ?: "").toEpochMilli() }.getOrNull()

    private fun notifySafely(nm: NotificationManagerCompat, id: Int, notification: Notification) {
        val ctx = appContext ?: return
        if (ContextCompat.checkSelfPermission(ctx, Manifest.permission.POST_NOTIFICATIONS) != PackageManager.PERMISSION_GRANTED) {
            OrbLog.w(OrbLog.Category.Notify, "notification $id skipped: permission not granted")
            return
        }
        try {
            nm.notify(id, notification)
        } catch (e: SecurityException) {
            OrbLog.w(OrbLog.Category.Notify, "post notification failed", e)
        }
    }

    /**
     * Resolves a shade reply: clears the notification on success (so the inline spinner stops),
     * or replaces it with a tap-to-open failure notice so the answer is never silently lost.
     */
    fun finishReply(context: Context, missionId: String, ok: Boolean) {
        val nm = NotificationManagerCompat.from(context)
        val id = notificationIdFor(missionId)
        if (ok) {
            nm.cancel(id)
            return
        }
        if (ContextCompat.checkSelfPermission(context, Manifest.permission.POST_NOTIFICATIONS) != PackageManager.PERMISSION_GRANTED) return
        val pi = openInboxIntent(context, missionId, true, id)
        try {
            nm.notify(
                id,
                NotificationCompat.Builder(context, CHANNEL_NEEDS_YOU)
                    .setSmallIcon(R.drawable.ic_stat_orb)
                    .setColor(ACCENT)
                    .setLargeIcon(OrbNotificationArt.icon(context, OrbNotificationBadge.Error))
                    .setContentTitle("Reply not sent")
                    .setContentText("Tap to open the Inbox and try again.")
                    .setGroup(GROUP_NEEDS_YOU)
                    .setAutoCancel(true)
                    .setContentIntent(pi)
                    .build()
            )
        } catch (e: SecurityException) {
            OrbLog.w(OrbLog.Category.Notify, "reply failure notice failed", e)
        }
    }
}

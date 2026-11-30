package sh.sandboxed.dashboard.orb

import android.Manifest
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
    private const val KEY_SEEDED_ACCOUNTS = "seeded_accounts"
    private const val KEY_SIGNATURES_PREFIX = "sig:"

    const val CHANNEL_NEEDS_YOU = "orb_inbox_needs_you"
    const val CHANNEL_READY = "orb_inbox_ready_quiet"
    private const val LEGACY_CHANNEL_READY = "orb_inbox_ready"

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
        // Clean up legacy default-importance ready channel so existing devices immediately pick up
        // the silent tray-only quiet channel without clearing app data.
        runCatching { nm.deleteNotificationChannel(LEGACY_CHANNEL_READY) }

        val needsYouChannel = NotificationChannel(
            CHANNEL_NEEDS_YOU,
            "Orb — Needs You (Priority & DND Bypass)",
            NotificationManager.IMPORTANCE_HIGH
        ).apply {
            description = "Urgent alerts when an agent needs your decision, approval, or is blocked. Pops over screen and bypasses Do Not Disturb."
            setBypassDnd(true)
            enableVibration(true)
        }
        val readyChannel = NotificationChannel(
            CHANNEL_READY,
            "Orb — Ready for Review (Quiet Tray)",
            NotificationManager.IMPORTANCE_LOW
        ).apply {
            description = "Silent tray-only AI Overviews when a background mission finishes. Visible only when opening the notification shade."
            setSound(null, null)
            enableVibration(false)
            setShowBadge(false)
        }
        nm.createNotificationChannel(needsYouChannel)
        nm.createNotificationChannel(readyChannel)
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
        val channels = listOf(CHANNEL_NEEDS_YOU, CHANNEL_READY).map { id ->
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

    @Synchronized
    fun reconcile(items: List<OrbInboxItem>, workingMissions: List<OrbRow>) {
        val ctx = appContext ?: return
        val core = OrbCore.shared
        val account = inboxAccountScope(core.baseURL, core.token)
        if (account.isEmpty() || !core.isConfigured) return

        val unreadItems = items.filter { it.isUnread }
        val activeUnreadIds = unreadItems.map { it.id }.toSet()
        val nm = NotificationManagerCompat.from(ctx)

        // Cancel notifications for missions already read/archived on PC or resumed into working
        val toRemove = deliveredSignatures.keys.filter { it !in activeUnreadIds }
        if (toRemove.isNotEmpty()) {
            val editor = prefs?.edit()
            for (mid in toRemove) {
                nm.cancel(notificationIdFor(mid))
                if (workingMissions.any { it.id == mid } || items.any { it.id == mid && !it.isUnread }) {
                    deliveredSignatures.remove(mid)
                    editor?.remove("$KEY_SIGNATURES_PREFIX$mid")
                }
            }
            editor?.apply()
        }

        if (!canPostNotifications(ctx)) return

        // First sync on a fresh account seeds existing unread items silently
        if (seededAccounts.add(account)) {
            val editor = prefs?.edit()
            editor?.putStringSet(KEY_SEEDED_ACCOUNTS, seededAccounts.toSet())
            for (item in unreadItems) {
                val sig = signatureFor(item)
                deliveredSignatures[item.id] = sig
                editor?.putString("$KEY_SIGNATURES_PREFIX${item.id}", sig)
            }
            editor?.apply()
            return
        }

        for (item in unreadItems.take(8)) {
            val sig = signatureFor(item)
            val prev = deliveredSignatures[item.id]
            if (prev == sig) continue

            val status = (item.mission.str("status", "state") ?: "").lowercase()
            val silentUpdate = prev != null && prev.startsWith("$status|${item.updatedAt ?: ""}|")

            deliveredSignatures[item.id] = sig
            prefs?.edit()?.putString("$KEY_SIGNATURES_PREFIX${item.id}", sig)?.apply()
            postNotification(ctx, nm, item, silentUpdate)
        }
    }

    private fun signatureFor(item: OrbInboxItem): String {
        val status = (item.mission.str("status", "state") ?: "").lowercase()
        val callId = item.pendingInteraction?.callId ?: ""
        val digestRev = item.aiOverview?.sourceRevision ?: ""
        return "$status|${item.updatedAt ?: ""}|$callId|$digestRev"
    }

    private fun postNotification(
        context: Context,
        nm: NotificationManagerCompat,
        item: OrbInboxItem,
        silentUpdate: Boolean
    ) {
        val projectName = item.project.str("title", "name", "slug") ?: "Project"
        val projectSlug = OrbProjectAppearance.slug(item.project)
        val isUrgent = item.kind == OrbInboxKind.NeedsInput || item.isAttention
        val channelId = if (isUrgent) CHANNEL_NEEDS_YOU else CHANNEL_READY

        val iconPrefix = when {
            item.pendingInteraction?.kind == "permission" -> "⚡"
            item.pendingInteraction?.kind == "plan" -> "📋"
            item.pendingInteraction != null -> "❓"
            item.badge == "Blocked" -> "⚠️"
            item.badge == "Failed" || item.badge == "Not feasible" -> "⛔"
            item.kind == OrbInboxKind.NeedsInput -> "💬"
            else -> "✅"
        }

        val title = "$iconPrefix $projectName · ${item.headline}"
        val subtitleParts = mutableListOf(item.badge)
        if (item.aiOverview != null && item.aiOverview.outcome.isNotBlank()) {
            subtitleParts.add("AI Summary")
        }
        if (!item.workReceipt.isNullOrBlank()) {
            subtitleParts.add(item.workReceipt)
        }
        val subText = subtitleParts.joinToString(" · ")

        val bodyLines = mutableListOf<String>()
        val digest = item.aiOverview
        if (digest != null && digest.outcome.isNotBlank() && item.pendingInteraction == null) {
            bodyLines.add(digest.outcome)
            if (digest.decision.isNotBlank()) {
                bodyLines.add("To decide: ${digest.decision}")
            } else if (digest.unresolved.isNotBlank()) {
                bodyLines.add("Open: ${digest.unresolved}")
            }
        } else {
            bodyLines.add(item.summary)
            if (!item.commandPreview.isNullOrBlank()) {
                bodyLines.add("$ ${item.commandPreview}")
            }
            if (digest != null && digest.outcome.isNotBlank() && digest.outcome != item.summary) {
                bodyLines.add("AI Summary: ${digest.outcome}")
            }
        }
        val body = bodyLines.filter { it.isNotBlank() }.joinToString("\n").ifEmpty {
            "Open Inbox to review the agent response."
        }

        val deepLinkUri = Uri.parse("orb://inbox/${Uri.encode(item.id)}?peek=1")
        val openInboxIntent = Intent(context, MainActivity::class.java).apply {
            action = Intent.ACTION_VIEW
            data = deepLinkUri
            flags = Intent.FLAG_ACTIVITY_SINGLE_TOP or Intent.FLAG_ACTIVITY_CLEAR_TOP
        }
        val contentPendingIntent = PendingIntent.getActivity(
            context,
            notificationIdFor(item.id),
            openInboxIntent,
            PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE
        )

        // Direct reply from the shade / Razr cover screen. Quick-answer choices come from the
        // pending interaction (decision) or the item's suggested options.
        val choices = (item.pendingInteraction?.options?.map { it.label } ?: item.quickOptions)
            .filter { it.isNotBlank() }.take(5)
        val remoteInput = RemoteInput.Builder(OrbNotificationReplyReceiver.KEY_REPLY)
            .setLabel(if (item.pendingInteraction != null) "Answer" else "Reply")
            .apply { if (choices.isNotEmpty()) setChoices(choices.toTypedArray()) }
            .build()
        val replyBroadcast = Intent(context, OrbNotificationReplyReceiver::class.java).apply {
            putExtra(OrbNotificationReplyReceiver.EXTRA_MISSION_ID, item.id)
        }
        // RemoteInput needs a MUTABLE PendingIntent; the intent is explicit so it cannot be hijacked.
        val replyPendingIntent = PendingIntent.getBroadcast(
            context,
            notificationIdFor(item.id) + 1,
            replyBroadcast,
            PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_MUTABLE
        )
        val replyAction = NotificationCompat.Action.Builder(0, "Reply", replyPendingIntent)
            .addRemoteInput(remoteInput)
            .setSemanticAction(NotificationCompat.Action.SEMANTIC_ACTION_REPLY)
            .setShowsUserInterface(false)
            .setAllowGeneratedReplies(false)
            .build()

        val monolithExtras = Bundle().apply {
            putBoolean("monolith_banner", isUrgent && !silentUpdate)
            putString("monolith_tier", if (isUrgent) "priority" else "quiet")
            putString("monolith_badge", "ORB")
            putLong("monolith_accent", 0xFF86AEE4L)
        }

        val builder = NotificationCompat.Builder(context, channelId)
            .setSmallIcon(R.mipmap.ic_launcher)
            .setContentTitle(title)
            .setSubText(subText)
            .setContentText(body.lineSequence().firstOrNull() ?: body)
            .setStyle(NotificationCompat.BigTextStyle().bigText(body).setSummaryText(subText))
            .setGroup("orb.project.$projectSlug")
            .setAutoCancel(true)
            .setOnlyAlertOnce(silentUpdate || !isUrgent)
            .setSilent(silentUpdate || !isUrgent)
            .setPriority(if (isUrgent) NotificationCompat.PRIORITY_HIGH else NotificationCompat.PRIORITY_LOW)
            .setContentIntent(contentPendingIntent)
            .addExtras(monolithExtras)
            .addAction(0, "Inspect Summary", contentPendingIntent)
            .addAction(replyAction)

        if (ContextCompat.checkSelfPermission(context, Manifest.permission.POST_NOTIFICATIONS) != PackageManager.PERMISSION_GRANTED) {
            OrbLog.w(OrbLog.Category.Notify, "notification for ${item.id} skipped: permission not granted")
            return
        }
        try {
            nm.notify(notificationIdFor(item.id), builder.build())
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
        val open = Intent(context, MainActivity::class.java).apply {
            action = Intent.ACTION_VIEW
            data = Uri.parse("orb://inbox/${Uri.encode(missionId)}?peek=1&reply=1")
            flags = Intent.FLAG_ACTIVITY_SINGLE_TOP or Intent.FLAG_ACTIVITY_CLEAR_TOP
        }
        val pi = PendingIntent.getActivity(context, id, open, PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE)
        try {
            nm.notify(
                id,
                NotificationCompat.Builder(context, CHANNEL_NEEDS_YOU)
                    .setSmallIcon(R.mipmap.ic_launcher)
                    .setContentTitle("Reply not sent")
                    .setContentText("Tap to open the Inbox and try again.")
                    .setAutoCancel(true)
                    .setContentIntent(pi)
                    .build()
            )
        } catch (e: SecurityException) {
            OrbLog.w(OrbLog.Category.Notify, "reply failure notice failed", e)
        }
    }
}

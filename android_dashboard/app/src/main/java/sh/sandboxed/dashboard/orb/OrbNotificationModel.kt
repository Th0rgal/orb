package sh.sandboxed.dashboard.orb

/**
 * What the shade shows, derived in one place from the Inbox model. Pure (no Android types) so the
 * grouping, copy and interruption rules unit-test on the JVM; `OrbNotifications` only renders it.
 *
 * - One quiet overview ("3 running · 2 ready") carries routine work: running missions, unread
 *   completions and failures. It never interrupts.
 * - A mission that needs the user (question, approval, plan review, blocked) gets its own card.
 *   Those are the only interruptive notifications.
 */
enum class OrbAlertState { Question, Approval, Blocked }

enum class OrbOverviewTone { Running, Ready, Failed, Waiting }

/** State overlay on the Orb image: colour is always paired with a symbol. */
enum class OrbNotificationBadge(val color: Long, val symbol: String) {
    Question(0xFFD6A16AL, "?"),
    Approval(0xFFD6A16AL, "!"),
    Error(0xFFEB6F6FL, "×"),
    Done(0xFF73C991L, "✓")
}

data class OrbNotificationAlert(
    val missionId: String,
    val state: OrbAlertState,
    val title: String,
    val project: String,
    val text: String,
    val detail: String?,
    val actionLabel: String,
    val choices: List<String>,
    val signature: String
) {
    val header: String
        get() = listOf(OrbNotificationModel.stateLabel(state), project).filter { it.isNotBlank() }.joinToString(" · ")
    val interrupts: Boolean get() = true
    val opensReply: Boolean get() = actionLabel == OrbNotificationModel.ACTION_REPLY
}

data class OrbOverviewEntry(
    val missionId: String,
    val tone: OrbOverviewTone,
    val name: String,
    val detail: String
) {
    val shortLine: String
        get() = "$name ${OrbNotificationModel.toneVerb(tone)}"
    val line: String
        get() = if (detail.isBlank()) shortLine else "$name · $detail"
}

data class OrbNotificationOverview(
    val running: Int,
    val ready: Int,
    val failed: Int,
    val needsYou: Int,
    val entries: List<OrbOverviewEntry>,
    val waiting: Int = 0
) {
    val isIdle: Boolean get() = running == 0 && ready == 0 && failed == 0 && needsYou == 0 && waiting == 0

    val title: String
        get() {
            if (isIdle) return OrbNotificationModel.IDLE_TITLE
            val parts = mutableListOf<String>()
            if (needsYou > 0) parts.add(if (needsYou == 1) "1 needs you" else "$needsYou need you")
            if (failed > 0) parts.add("$failed failed")
            if (running > 0) parts.add("$running running")
            if (waiting > 0) parts.add("$waiting waiting for quota")
            if (ready > 0) parts.add("$ready ready")
            return parts.joinToString(" · ")
        }

    val text: String
        get() = if (isIdle) OrbNotificationModel.IDLE_TEXT
        else entries.take(2).joinToString(" · ") { it.shortLine }

    /** Content identity: the overview is re-posted only when this changes. */
    val signature: String
        get() = title + "\n" + entries.joinToString("\n") { it.line }
}

data class OrbNotificationPlan(
    val overview: OrbNotificationOverview,
    val alerts: List<OrbNotificationAlert>
)

object OrbNotificationModel {
    const val ACTION_REPLY = "Reply"
    const val ACTION_REVIEW = "Review"
    const val IDLE_TITLE = "All caught up"
    const val IDLE_TEXT = "Listening for approvals and questions"
    const val MAX_NAME_CHARS = 40
    const val MAX_DETAIL_CHARS = 72
    const val MAX_ALERTS = 8
    const val MAX_OVERVIEW_LINES = 6

    fun stateLabel(state: OrbAlertState): String = when (state) {
        OrbAlertState.Question -> "Needs you"
        OrbAlertState.Approval -> "Needs approval"
        OrbAlertState.Blocked -> "Blocked"
    }

    fun badgeFor(state: OrbAlertState): OrbNotificationBadge = when (state) {
        OrbAlertState.Question -> OrbNotificationBadge.Question
        OrbAlertState.Approval -> OrbNotificationBadge.Approval
        OrbAlertState.Blocked -> OrbNotificationBadge.Error
    }

    fun overviewBadge(overview: OrbNotificationOverview): OrbNotificationBadge? = when {
        overview.failed > 0 -> OrbNotificationBadge.Error
        overview.ready > 0 -> OrbNotificationBadge.Done
        else -> null
    }

    fun toneVerb(tone: OrbOverviewTone): String = when (tone) {
        OrbOverviewTone.Waiting -> "waiting for quota"
        OrbOverviewTone.Running -> "running"
        OrbOverviewTone.Ready -> "ready"
        OrbOverviewTone.Failed -> "failed"
    }

    /** The individual-card state for an item, or null when it belongs in the quiet overview. */
    fun alertState(item: OrbInboxItem): OrbAlertState? {
        item.pendingInteraction?.let {
            return if (it.kind == "permission" || it.kind == "plan") OrbAlertState.Approval else OrbAlertState.Question
        }
        if (item.kind != OrbInboxKind.NeedsInput) return null
        return when (item.badge) {
            "Approval", "Plan review" -> OrbAlertState.Approval
            "Question" -> OrbAlertState.Question
            "Blocked" -> OrbAlertState.Blocked
            else -> null
        }
    }

    fun isFailure(item: OrbInboxItem): Boolean =
        item.kind == OrbInboxKind.NeedsInput && alertState(item) == null

    fun plan(items: List<OrbInboxItem>, workingMissions: List<OrbRow>): OrbNotificationPlan {
        val unread = items.filter { it.isUnread }
        val alerts = unread.mapNotNull { alertFor(it) }.take(MAX_ALERTS)
        val alertIds = alerts.map { it.missionId }.toSet()
        val failures = unread.filter { it.id !in alertIds && isFailure(it) }
        val finished = unread.filter { it.id !in alertIds && it.kind == OrbInboxKind.Finished }
        val (waiting, ready) = finished.partition { OrbMissionRecovery.quota(it.mission) != null }
        val entries = buildList {
            failures.forEach { add(OrbOverviewEntry(it.id, OrbOverviewTone.Failed, shortName(it.headline), failureCause(it))) }
            waiting.forEach { add(OrbOverviewEntry(it.id, OrbOverviewTone.Waiting, shortName(it.headline), OrbMissionRecovery.quota(it.mission).orEmpty())) }
            ready.forEach { add(OrbOverviewEntry(it.id, OrbOverviewTone.Ready, shortName(it.headline), clip(outcome(it), MAX_DETAIL_CHARS))) }
            workingMissions.forEach { add(OrbOverviewEntry(it.id, OrbOverviewTone.Running, shortName(OrbInboxModel.missionHeadline(it)), "")) }
        }.take(MAX_OVERVIEW_LINES)
        return OrbNotificationPlan(
            overview = OrbNotificationOverview(
                running = workingMissions.size,
                ready = ready.size,
                waiting = waiting.size,
                failed = failures.size,
                needsYou = alerts.size,
                entries = entries
            ),
            alerts = alerts
        )
    }

    fun alertFor(item: OrbInboxItem): OrbNotificationAlert? {
        val state = alertState(item) ?: return null
        val pending = item.pendingInteraction
        val text = when {
            pending != null -> pending.prompt
            state == OrbAlertState.Blocked -> failureCause(item, OrbInboxModel.MAX_SUMMARY_CHARS)
            else -> item.ownText.ifBlank { item.summary }
        }.ifBlank { "Open Orb to answer." }
        val detail = (pending?.commandPreview ?: item.commandPreview)?.takeIf { it.isNotBlank() }?.let { "$ $it" }
        val choices = (pending?.options?.map { it.label } ?: item.quickOptions).filter { it.isNotBlank() }.take(5)
        val action = if (state == OrbAlertState.Approval) ACTION_REVIEW else ACTION_REPLY
        return OrbNotificationAlert(
            missionId = item.id,
            state = state,
            title = shortName(item.headline),
            project = projectName(item),
            text = text,
            detail = detail,
            actionLabel = action,
            choices = choices,
            signature = alertSignature(item, state, text)
        )
    }

    /**
     * Stable per question: the same pending call, status and question never re-alert, so a
     * reconnect, an AI-summary refresh or a timestamp bump leaves a dismissed card dismissed.
     */
    fun alertSignature(item: OrbInboxItem, state: OrbAlertState, text: String): String {
        val status = (item.mission.str("status", "state") ?: "").lowercase()
        val callId = item.pendingInteraction?.callId
        return if (callId != null) "$state|$callId" else "$state|$status|${text.trim().hashCode()}"
    }

    fun projectName(item: OrbInboxItem): String = item.project.str("title", "name", "slug") ?: ""

    /** A digest written for an older turn must not describe the current state. */
    fun isFreshDigest(item: OrbInboxItem): Boolean {
        val digest = item.aiOverview ?: return false
        return digest.outcome.isNotBlank() && digest.updatedAt == (item.updatedAt ?: "")
    }

    /** The latest real outcome: a fresh AI summary, else the mission's own last text. */
    fun outcome(item: OrbInboxItem): String =
        OrbMissionRecovery.interruption(item.mission) ?:
            if (isFreshDigest(item)) item.aiOverview!!.outcome else item.ownText.ifBlank { item.summary }

    /**
     * Why a mission stopped: the mission's error fields, else its own latest error or reply. Never
     * the AI summary, which may describe an earlier successful turn.
     */
    fun failureCause(item: OrbInboxItem, max: Int = MAX_DETAIL_CHARS): String {
        val m = item.mission
        OrbMissionRecovery.interruption(m)?.let { return clip(it, max) }
        val cause = listOf(
            OrbJSON.str(m.dict("remote_job"), "error"),
            m.str("error"),
            item.ownText,
            m.str("terminal_reason")
        ).firstNotNullOfOrNull { raw -> raw?.let { OrbInboxModel.humanizeStatusText(it) }?.takeIf { it.isNotEmpty() } } ?: ""
        return clip(cause, max).ifEmpty {
            if (item.badge == "Blocked") "Blocked and needs your input" else "Stopped with an error"
        }
    }

    fun shortName(raw: String): String = clip(raw.lineSequence().firstOrNull()?.trim() ?: "", MAX_NAME_CHARS).ifEmpty { "Untitled" }

    fun clip(raw: String, max: Int): String {
        val s = raw.replace(Regex("\\s+"), " ").trim()
        if (s.length <= max) return s
        val cut = s.substring(0, max - 1)
        val space = cut.lastIndexOf(' ')
        return (if (space > max / 2) cut.substring(0, space) else cut).trimEnd(',', ';', ':', '.', ' ') + "…"
    }
}

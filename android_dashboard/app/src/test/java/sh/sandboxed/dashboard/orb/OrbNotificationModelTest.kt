package sh.sandboxed.dashboard.orb

import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNotEquals
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

class OrbNotificationModelTest {
    private val project = OrbRow("orb", mapOf("slug" to "orb", "title" to "Orb"))

    private fun mission(id: String, status: String, extra: Map<String, Any?> = emptyMap()) =
        OrbRow(id, mapOf<String, Any?>("id" to id, "status" to status, "title" to "Mission $id") + extra)

    private fun item(
        id: String,
        status: String,
        kind: OrbInboxKind,
        badge: String,
        summary: String = "",
        ownText: String = summary,
        headline: String = "Mission $id",
        pending: OrbInboxPendingInteraction? = null,
        digest: OrbInboxDigest? = null,
        unread: Boolean = true,
        updatedAt: String = "2026-12-10T10:00:00Z",
        missionExtra: Map<String, Any?> = emptyMap()
    ) = OrbInboxItem(
        id = id, mission = mission(id, status, missionExtra), project = project, kind = kind,
        tone = OrbInboxTone.Muted, badge = badge, headline = headline, summary = summary,
        lastRequest = null, workReceipt = null, aiOverview = digest, commandPreview = null,
        quickOptions = pending?.options?.map { it.label } ?: emptyList(), pendingInteraction = pending,
        updatedAt = updatedAt, isUnread = unread, isAttention = false, canRetry = false, isGoal = false,
        childCount = 0, completedChildCount = 0, runningChildCount = 0, failedChildCount = 0,
        failedChildren = emptyList(), ownText = ownText
    )

    @Test fun recoveryNoticesUseTheScheduledDeadlineAndTypedCause() {
        val wait = mapOf("state" to "scheduled", "trigger" to "time", "reason" to "Waiting for Antigravity quota", "next_at" to "2030-10-30T13:30:00Z")
        fun quota(vararg rows: Map<String, String>) = OrbMissionRecovery.quota(mission("a", "awaiting_wakeup",
            mapOf("continuation" to mapOf("items" to rows.toList()))))
        assertTrue(quota(wait)!!.contains("2030"))
        assertNull(quota(wait, mapOf("state" to "error")))
        assertNull(quota(wait + ("state" to "queued")))
        val waiting = item("a", "awaiting_user", OrbInboxKind.Finished, "Completed",
            missionExtra = mapOf("continuation" to mapOf("items" to listOf(wait))))
        val overview = OrbNotificationModel.plan(listOf(waiting), emptyList()).overview
        assertEquals("1 waiting for quota", overview.title)
        assertTrue(overview.entries.single().detail.contains("2030"))
        val crash = item("b", "interrupted", OrbInboxKind.NeedsInput, "Interrupted",
            missionExtra = mapOf("terminal_reason" to "codex_exit_101", "error" to "raw output"))
        assertEquals("Codex stopped unexpectedly. Review the last actions before resuming.", OrbNotificationModel.failureCause(crash))
    }

    @Test fun restartedWorkerExplainsRecoveryOnlyWhileStopped() {
        val fields = mapOf("terminal_reason" to "remote_node_restarted")
        assertEquals("Worker restarted. Review the last actions before resuming here.",
            OrbMissionRecovery.interruption(mission("a", "failed", fields)))
        assertNull(OrbMissionRecovery.interruption(mission("a", "active", fields)))
    }

    private fun question(callId: String, prompt: String) = OrbInboxPendingInteraction(
        callId = callId, toolName = "AskUserQuestion", kind = "question", prompt = prompt, commandPreview = null,
        options = listOf(OrbInboxInteractionOption("Yes", true, emptyMap()), OrbInboxInteractionOption("No", false, emptyMap()))
    )

    private fun permission(callId: String) = OrbInboxPendingInteraction(
        callId = callId, toolName = "ui_native_request", kind = "permission", prompt = "Run the migration",
        commandPreview = "psql -f up.sql",
        options = listOf(OrbInboxInteractionOption("Approve", true, emptyMap()), OrbInboxInteractionOption("Decline", false, emptyMap()))
    )

    private fun digest(outcome: String, updatedAt: String) = OrbInboxDigest(
        task = "", outcome = outcome, verdict = "", model = "m", updatedAt = updatedAt
    )

    @Test fun routineWorkCollapsesIntoOneQuietOverview() {
        val items = listOf(
            item("a", "completed", OrbInboxKind.Finished, "Completed", "lean-native merged"),
            item("b", "completed", OrbInboxKind.Finished, "Completed", "Shipped 1.98"),
            item("c", "failed", OrbInboxKind.NeedsInput, "Failed", "Build broke"),
            item("d", "failed", OrbInboxKind.NeedsInput, "Failed", "Out of disk"),
            item("e", "failed", OrbInboxKind.NeedsInput, "Failed", "Timeout"),
            item("f", "failed", OrbInboxKind.NeedsInput, "Failed", "Crash"),
        )
        val running = listOf(mission("r1", "active"), mission("r2", "active"), mission("r3", "active"))
        val plan = OrbNotificationModel.plan(items, running)
        assertTrue("failures and completions never get their own card", plan.alerts.isEmpty())
        assertEquals("4 failed · 3 running · 2 ready", plan.overview.title)
        assertEquals(OrbNotificationModel.MAX_OVERVIEW_LINES, plan.overview.entries.size)
        assertEquals(OrbOverviewTone.Failed, plan.overview.entries.first().tone)
        assertEquals("Mission c failed · Mission d failed", plan.overview.text)
        assertEquals(OrbNotificationBadge.Error, OrbNotificationModel.overviewBadge(plan.overview))
    }

    @Test fun overviewCopyMatchesTheDesign() {
        val plan = OrbNotificationModel.plan(
            listOf(
                item("a", "completed", OrbInboxKind.Finished, "Completed", "Merged", headline = "lean-native"),
                item("b", "completed", OrbInboxKind.Finished, "Completed", "Done", headline = "Docs"),
            ),
            listOf(mission("r", "active", mapOf("title" to "Orb tests")), mission("s", "active"), mission("t", "active"))
        )
        assertEquals("3 running · 2 ready", plan.overview.title)
        assertEquals("lean-native ready · Docs ready", plan.overview.text)
        assertEquals("lean-native · Merged", plan.overview.entries[0].line)
        assertEquals("Orb tests running", plan.overview.entries[2].shortLine)
        assertEquals(OrbNotificationBadge.Done, OrbNotificationModel.overviewBadge(plan.overview))
    }

    @Test fun idleOverviewIsCalm() {
        val plan = OrbNotificationModel.plan(emptyList(), emptyList())
        assertTrue(plan.overview.isIdle)
        assertEquals(OrbNotificationModel.IDLE_TITLE, plan.overview.title)
        assertNull(OrbNotificationModel.overviewBadge(plan.overview))
    }

    @Test fun onlyQuestionsApprovalsAndBlockersInterrupt() {
        val items = listOf(
            item("q", "awaiting_user", OrbInboxKind.NeedsInput, "Question", pending = question("call-1", "Approve the revised layout?"), headline = "Android notifications"),
            item("p", "awaiting_user", OrbInboxKind.NeedsInput, "Approval", pending = permission("call-2")),
            item("b", "blocked", OrbInboxKind.NeedsInput, "Blocked", "Needs a GitHub token"),
            item("t", "awaiting_user", OrbInboxKind.NeedsInput, "Question", "Should I also update desktop?"),
            item("f", "failed", OrbInboxKind.NeedsInput, "Failed", "Crash"),
            item("n", "not_feasible", OrbInboxKind.NeedsInput, "Not feasible", "Impossible"),
            item("c", "completed", OrbInboxKind.Finished, "Completed", "Done"),
            item("read", "awaiting_user", OrbInboxKind.NeedsInput, "Question", pending = question("call-9", "Old?"), unread = false),
        )
        val plan = OrbNotificationModel.plan(items, emptyList())
        assertEquals(listOf("q", "p", "b", "t"), plan.alerts.map { it.missionId })
        assertTrue(plan.alerts.all { it.interrupts })
        assertEquals(4, plan.overview.needsYou)
        assertEquals(2, plan.overview.failed)
        assertEquals(1, plan.overview.ready)
        assertEquals("4 need you · 2 failed · 1 ready", plan.overview.title)
    }

    @Test fun needsYouCardLeadsWithMissionNameAndTheActualQuestion() {
        val alert = OrbNotificationModel.alertFor(
            item("q", "awaiting_user", OrbInboxKind.NeedsInput, "Question",
                pending = question("call-1", "Approve the revised layout?"), headline = "Android notifications",
                digest = digest("Implemented the old layout successfully.", "2026-12-10T10:00:00Z"))
        )!!
        assertEquals("Android notifications", alert.title)
        assertEquals("Needs you · Orb", alert.header)
        assertEquals("Approve the revised layout?", alert.text)
        assertEquals(OrbNotificationModel.ACTION_REPLY, alert.actionLabel)
        assertTrue(alert.opensReply)
        assertEquals(listOf("Yes", "No"), alert.choices)
        assertFalse(alert.title.any { Character.getType(it) == Character.OTHER_SYMBOL.toInt() })
        assertFalse(alert.text.contains("AI Summary"))
    }

    @Test fun approvalsOfferReviewNotReply() {
        val alert = OrbNotificationModel.alertFor(item("p", "awaiting_user", OrbInboxKind.NeedsInput, "Approval", pending = permission("c")))!!
        assertEquals(OrbAlertState.Approval, alert.state)
        assertEquals(OrbNotificationModel.ACTION_REVIEW, alert.actionLabel)
        assertFalse(alert.opensReply)
        assertEquals("$ psql -f up.sql", alert.detail)
        assertEquals("Needs approval · Orb", alert.header)
        assertEquals(OrbNotificationBadge.Approval, OrbNotificationModel.badgeFor(alert.state))
    }

    @Test fun failureNeverShowsAStaleSuccessSummary() {
        val failed = item(
            "f", "failed", OrbInboxKind.NeedsInput, "Failed",
            summary = "All tests passed and the PR merged.",
            ownText = "",
            digest = digest("All tests passed and the PR merged.", "2026-12-09T08:00:00Z"),
            missionExtra = mapOf("terminal_reason" to "Provider quota exhausted for this account")
        )
        assertEquals("Provider quota exhausted for this account", OrbNotificationModel.failureCause(failed))
        val entry = OrbNotificationModel.plan(listOf(failed), emptyList()).overview.entries.single()
        assertEquals("Mission f · Provider quota exhausted for this account", entry.line)
    }

    @Test fun failureCausePrefersExplicitErrors() {
        val failed = item("f", "failed", OrbInboxKind.NeedsInput, "Failed", ownText = "I finished step one.",
            missionExtra = mapOf("remote_job" to mapOf("error" to "Node went offline")))
        assertEquals("Node went offline", OrbNotificationModel.failureCause(failed))
        val bare = item("g", "failed", OrbInboxKind.NeedsInput, "Failed", ownText = "")
        assertEquals("Stopped with an error", OrbNotificationModel.failureCause(bare))
    }

    @Test fun readyOutcomeUsesOnlyAFreshDigest() {
        val fresh = item("a", "completed", OrbInboxKind.Finished, "Completed", summary = "Merged PR #12", ownText = "raw reply",
            digest = digest("Merged PR #12", "2026-12-10T10:00:00Z"))
        assertEquals("Merged PR #12", OrbNotificationModel.outcome(fresh))
        val stale = fresh.copy(aiOverview = digest("Merged PR #12", "2026-12-01T00:00:00Z"))
        assertEquals("raw reply", OrbNotificationModel.outcome(stale))
    }

    @Test fun signatureIsStableAcrossReconnectsAndSummaryRefreshes() {
        val a = item("q", "awaiting_user", OrbInboxKind.NeedsInput, "Question", pending = question("call-1", "Ship it?"))
        val sigA = OrbNotificationModel.alertFor(a)!!.signature
        val refreshed = a.copy(updatedAt = "2026-12-10T11:00:00Z", aiOverview = digest("New summary", "2026-12-10T11:00:00Z"))
        assertEquals(sigA, OrbNotificationModel.alertFor(refreshed)!!.signature)
        val nextQuestion = a.copy(pendingInteraction = question("call-2", "Ship it?"))
        assertNotEquals(sigA, OrbNotificationModel.alertFor(nextQuestion)!!.signature)

        val blocked = item("b", "blocked", OrbInboxKind.NeedsInput, "Blocked", "Needs a token")
        val sigB = OrbNotificationModel.alertFor(blocked)!!.signature
        assertEquals(sigB, OrbNotificationModel.alertFor(blocked.copy(updatedAt = "2026-12-10T12:00:00Z"))!!.signature)
        assertNotEquals(sigB, OrbNotificationModel.alertFor(blocked.copy(ownText = "Needs SSH access"))!!.signature)
    }

    @Test fun namesAreShortAndSingleLine() {
        assertEquals("Fix the thing", OrbNotificationModel.shortName("Fix the thing\nwith more context"))
        val long = OrbNotificationModel.shortName("Investigate why the Android notification redesign truncates names")
        assertTrue(long.length <= OrbNotificationModel.MAX_NAME_CHARS)
        assertTrue(long.endsWith("…"))
        assertEquals("Untitled", OrbNotificationModel.shortName("  "))
    }

    @Test fun alertsAreCapped() {
        val items = (1..12).map { item("q$it", "awaiting_user", OrbInboxKind.NeedsInput, "Question", pending = question("c$it", "Q$it?")) }
        val plan = OrbNotificationModel.plan(items, emptyList())
        assertEquals(OrbNotificationModel.MAX_ALERTS, plan.alerts.size)
    }

    @Test fun foregroundPromotionRefusalDegradesCleanlyWithoutCrashing() {
        var refused: Exception? = null
        val ok = OrbNotificationBridgePolicy.tryPromoteForeground(
            promote = { throw IllegalStateException("ForegroundServiceStartNotAllowedException") },
            onRefused = { refused = it }
        )
        assertFalse(ok)
        assertEquals("ForegroundServiceStartNotAllowedException", refused?.message)

        var promoted = false
        val allowed = OrbNotificationBridgePolicy.tryPromoteForeground(
            promote = { promoted = true },
            onRefused = { error("unexpected refusal: $it") }
        )
        assertTrue(allowed)
        assertTrue(promoted)
    }
}

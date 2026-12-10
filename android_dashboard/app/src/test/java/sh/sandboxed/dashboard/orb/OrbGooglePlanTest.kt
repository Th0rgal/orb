package sh.sandboxed.dashboard.orb

import org.junit.Assert.assertEquals
import org.junit.Assert.assertNull
import org.junit.Test

class OrbGooglePlanTest {
    @Test fun readsCoreOverviewAndDropsMalformedRows() {
        val raw = OrbJSON.parse(
            """{"pilot_end":1799539200,"ended":false,"accounts":[
                {"account_id":"a1","manage":true,"logins":[
                  {"harness":"pi","status":"monthly_used","detail":"3 days","parked_until":5},
                  {"harness":"codex","status":"ok"},
                  {"harness":"opencode","status":"weird","in_use":true}]},
                {"manage":true}]}"""
        )
        val o = OrbGooglePlan.parseOverview(raw)
        assertEquals(1, o.accounts.size)
        assertEquals(listOf("pi" to "monthly_used", "opencode" to "ok"), o.accounts[0].logins.map { it.harness to it.status })
        assertEquals(true, o.accounts[0].logins[1].inUse)
        assertEquals(OrbGooglePlan.Overview(), OrbGooglePlan.parseOverview(null))
    }

    @Test fun labelsEachStatusLikeDesktop() {
        val l = OrbGooglePlan.Login("pi", "ok")
        assertEquals("Monthly allowance used · resets in 12 days", OrbGooglePlan.statusLabel(l.copy(status = "monthly_used", detail = "12 days")))
        assertEquals("Monthly allowance used · resets in 2 days", OrbGooglePlan.statusLabel(l.copy(status = "monthly_used", parkedUntil = 1000.0 + 2 * 86400), 1000.0))
        assertEquals("Sign in again", OrbGooglePlan.statusLabel(l.copy(status = "reconnect")))
        assertEquals("Account not eligible", OrbGooglePlan.statusLabel(l.copy(status = "not_eligible")))
        assertEquals("Available · in use", OrbGooglePlan.statusLabel(l.copy(inUse = true)))
    }

    @Test fun readsTheSignInPhase() {
        assertEquals(OrbGooglePlan.SignInPhase.Waiting, OrbGooglePlan.signInPhase(mapOf("status" to "pending")))
        assertEquals(OrbGooglePlan.SignInPhase.Completing, OrbGooglePlan.signInPhase(mapOf("status" to "completing")))
        assertEquals(OrbGooglePlan.SignInPhase.Completed, OrbGooglePlan.signInPhase(mapOf("status" to "completed", "message" to "Connected")))
        assertEquals(OrbGooglePlan.SignInPhase.Failed, OrbGooglePlan.signInPhase(mapOf("status" to "failed")))
        assertEquals(OrbGooglePlan.SignInPhase.Failed, OrbGooglePlan.signInPhase(null))
    }

    @Test fun chipNamesHarnessesAndWhatNeedsAttention() {
        assertNull(OrbGooglePlan.chip(null))
        assertNull(OrbGooglePlan.chip(OrbGooglePlan.Account("a", true, emptyList())))
        fun both(pi: String, oc: String) = OrbGooglePlan.chip(OrbGooglePlan.Account("a", true,
            listOf(OrbGooglePlan.Login("opencode", oc), OrbGooglePlan.Login("pi", pi))))
        assertEquals(OrbGooglePlan.Chip("OpenCode + Pi", OrbQuotaLevel.Normal), both("ok", "ok"))
        assertEquals(OrbGooglePlan.Chip("OpenCode + Pi · Pi sign in again", OrbQuotaLevel.Warning), both("reconnect", "ok"))
        assertEquals(OrbGooglePlan.Chip("OpenCode + Pi · monthly used", OrbQuotaLevel.Warning), both("monthly_used", "monthly_used"))
        assertEquals(OrbGooglePlan.Chip("OpenCode + Pi · sign in again", OrbQuotaLevel.Exhausted), both("reconnect", "reconnect"))
    }
}

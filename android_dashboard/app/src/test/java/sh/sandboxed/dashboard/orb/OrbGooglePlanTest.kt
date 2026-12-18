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
        assertEquals("Monthly allowance used", OrbGooglePlan.statusLabel(l.copy(status = "monthly_used", detail = "12 days")))
        assertEquals("Monthly allowance used", OrbGooglePlan.statusLabel(l.copy(status = "monthly_used", parkedUntil = 1000.0 + 2 * 86400), 1000.0))
        assertEquals("Sign in again", OrbGooglePlan.statusLabel(l.copy(status = "reconnect")))
        assertEquals("Account not eligible", OrbGooglePlan.statusLabel(l.copy(status = "not_eligible")))
        assertEquals("In use", OrbGooglePlan.statusLabel(l.copy(inUse = true)))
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
        assertEquals(OrbGooglePlan.Chip("OpenCode · Pi sign in again", OrbQuotaLevel.Warning), both("reconnect", "ok"))
        assertEquals(OrbGooglePlan.Chip("OpenCode + Pi · monthly used", OrbQuotaLevel.Warning), both("monthly_used", "monthly_used"))
        assertEquals(OrbGooglePlan.Chip("OpenCode + Pi · sign in again", OrbQuotaLevel.Exhausted), both("reconnect", "reconnect"))
    }

    @Test fun failedStatusRetainsGoogleSignInAndUsesTheCurrentHarness() {
        val error = "Your Google AI Ultra plan sign-in expired. Run /connect to sign in with Google again."
        val event = mapOf("type" to "mission_status_changed", "status" to "failed",
            "metadata" to mapOf("answer_generation" to "3", "answer_source" to "client", "error" to error))
        assertEquals(error, OrbGooglePlan.failure(event))
        assertEquals("opencode", OrbGooglePlan.recoveryHarness(OrbGooglePlan.failure(event), "opencode"))
        assertNull(OrbGooglePlan.failure(event + ("status" to "active")))
        assertNull(OrbGooglePlan.recoveryHarness(error, "codex"))
        assertNull(OrbGooglePlan.recoveryHarness("Build failed", "pi"))
        val summary = mapOf("status" to "failed", "summary" to
            "Core accounts: Google AI Ultra plan unavailable for Pi. All 4 configured accounts need to sign in again.")
        assertEquals("pi", OrbGooglePlan.recoveryHarness(OrbGooglePlan.failure(summary), "pi"))
    }

    @Test fun countsByHarnessAfterRotationAndReconnect() {
        val providers = (1..7).map { OrbRow("$it", mapOf("provider_type" to "antigravity", "effective_enabled" to true)) }
        val accounts = listOf(1, 2, 5, 7).map { OrbGooglePlan.Account("$it", true,
            listOf(OrbGooglePlan.Login("opencode", "reconnect"), OrbGooglePlan.Login("pi", "ok"))) }
        val overview = OrbGooglePlan.Overview(accounts = accounts)
        assertEquals(OrbGooglePlan.Pool(4, 0, accounts), overview.pool("opencode", providers))
        assertEquals(4, overview.pool("pi", providers).available)
        val reconnected = accounts.first().copy(logins = listOf(OrbGooglePlan.Login("opencode", "ok")))
        val updated = overview.copy(accounts = listOf(reconnected) + accounts.drop(1))
        assertEquals(1, updated.pool("opencode", providers).available)
        assertEquals(0, updated.pool("opencode", providers.drop(1)).available)
        assertEquals(0, updated.copy(ended = true).pool("opencode", providers).available)
        assertEquals(false, OrbGooglePlan.Login("pi", "ok", inUse = true).ready(0.0))
        assertEquals(false, OrbGooglePlan.Login("pi", "ok", parkedUntil = 100.0).ready(99.0))
        val blocked = OrbGooglePlan.parseOverview(OrbJSON.parse(
            """{"accounts":[{"account_id":"1","logins":[{"harness":"pi","status":"ok","available":false}]}]}"""))
        assertEquals(0, blocked.pool("pi", providers).available)
    }

    @Test fun mistralLoginAndUsageDistinguishSubscriptionsFromKeys() {
        val key = mapOf("provider_type" to "mistral", "has_api_key" to true, "status" to "connected")
        val sub = OrbRow("m", key + mapOf("uses_oauth" to true, "has_oauth" to true))
        assertEquals(false, canEditProviderCredentials(sub, true))
        assertEquals(true, canReconnectProviderOAuth(sub, true))
        assertEquals(false, canReconnectProviderOAuth(sub, false))
        assertEquals(true, canEditProviderCredentials(OrbRow("m", key), true))
        assertEquals(false, canReconnectProviderOAuth(OrbRow("m", key), true))
        assertEquals("/api/ai/providers/mistral-login", providerLoginPath("mistral"))
        assertEquals("/api/ai/providers/cli-proxy-login", providerLoginPath("openai"))
        assertEquals("mistral · Configured · unverified", providerStatusSubtitle(sub, null))
        assertEquals("mistral · connected", providerStatusSubtitle(sub, mapOf("mistral_verified" to true)))
    }

    @Test fun onlyPlanStartHasExtendedReadTimeoutWithoutTransportReplay() {
        val client = okhttp3.OkHttpClient.Builder().readTimeout(45, java.util.concurrent.TimeUnit.SECONDS).build()
        val path = "/api/google-ai-plan/sign-in"
        val start = requireNotNull(client.forGooglePlanStart("POST", path))
        assertEquals(120_000, start.readTimeoutMillis)
        assertEquals(false, start.retryOnConnectionFailure)
        assertEquals(45_000, client.readTimeoutMillis)
        assertNull(client.forGooglePlanStart("GET", path))
        assertNull(client.forGooglePlanStart("POST", "$path/session"))
        assertNull(client.forGooglePlanStart("POST", "/api/google-ai-plan/prepare"))
    }

    @Test fun usesMemberDisplayNamesAndNumberedFallbacksWithoutLeakingIdentifiers() {
        fun account(id: String, name: String?) = OrbRow(id, mapOf("provider_type" to "antigravity", "name" to name))
        val named = account("opaque-1", "Antigravity 1")
        val missing = account("private@example.test", null)
        val generic = account("opaque-3", "Google Antigravity")
        val hidden = account("opaque-4", "Antigravity (hidden@example.test)")
        val other = OrbRow("other", mapOf("provider_type" to "openai"))
        val providers = listOf(other, named, missing, generic, hidden)
        assertEquals(ProviderTitleSplit("Antigravity 1", ""), splitProviderDisplayName(named, providers))
        assertEquals(ProviderTitleSplit("Google Antigravity 2", ""), splitProviderDisplayName(missing, providers))
        assertEquals(ProviderTitleSplit("Google Antigravity 3", ""), splitProviderDisplayName(generic, providers))
        assertEquals(ProviderTitleSplit("Google Antigravity 4", ""), splitProviderDisplayName(hidden, providers))
        val owned = generic.copy(raw = generic.raw + ("account_email" to "mine@example.test"))
        assertEquals("mine@example.test", splitProviderDisplayName(owned, providers).account)
    }

    @Test fun delegatedSignInManagementDoesNotGrantProviderEditAccess() {
        val row = OrbRow("other", mapOf("provider_type" to "antigravity", "name" to "Antigravity 2",
            "added_by_me" to false, "account_email" to "shared@example.test"))
        val overview = OrbGooglePlan.parseOverview(OrbJSON.parse(
            """{"accounts":[{"account_id":"other","manage":true,"logins":[{"harness":"opencode","status":"reconnect"}]}]}"""))
        assertEquals(false, canManageProvider(row, isAdmin = false))
        assertEquals("shared@example.test", splitProviderDisplayName(row).account)
        assertEquals(true, overview.pool("opencode", listOf(row)).reconnect.single().manage)
    }

    @Test fun thirdPartyAllowanceIsSharedButTheSignInsStayIndependent() {
        val overview = OrbGooglePlan.parseOverview(OrbJSON.parse(
            """{"accounts":[{"account_id":"a","monthly_exhausted":true,
                "monthly_until":2000000000,"monthly_reset_known":false,
                "logins":[{"harness":"opencode","status":"reconnect"},
                          {"harness":"pi","status":"ok","available":true}]}]}"""))
        val account = overview.accounts.single()
        val providers = listOf(OrbRow("a", mapOf("provider_type" to "antigravity")))
        assertEquals(OrbQuotaWindow("Monthly", 1.0, QuotaReset.At(2_000_000_000_000L, resetKnown = false)), account.monthlyWindow())
        assertEquals(0, overview.pool("pi", providers).available)
        assertEquals(listOf(account), overview.pool("opencode", providers).reconnect)
        assertEquals("OpenCode sign in again · Pi unavailable", OrbGooglePlan.chip(account)?.text)
        assertEquals("Sign in again", OrbGooglePlan.statusLabel(account.logins.first()))
        assertEquals("Unavailable", OrbGooglePlan.statusLabel(account.logins.last()))
    }

    @Test fun monthlyMeterOnlyUsesReportedValuesAndKnownResets() {
        fun parse(percent: String) = OrbGooglePlan.parseOverview(OrbJSON.parse(
            """{"accounts":[{"account_id":"a","monthly_exhausted":false,"monthly_used_percent":$percent,
                "monthly_until":2000000000,"monthly_reset_known":true,
                "logins":[{"harness":"opencode","status":"ok"}]}]}""")).accounts.single()
        assertNull(parse("null").monthlyWindow())
        assertNull(parse("-2").monthlyWindow())
        assertNull(parse("160").monthlyWindow())
        assertEquals(true, parse("100").monthlyExhausted)
        assertNull(parse("\"85\"").monthlyWindow())
        assertEquals(0.0, parse("0").monthlyWindow()?.used)
        assertEquals(OrbQuotaWindow("Monthly", 0.675, QuotaReset.At(2_000_000_000_000L)), parse("67.5").monthlyWindow())
    }
}

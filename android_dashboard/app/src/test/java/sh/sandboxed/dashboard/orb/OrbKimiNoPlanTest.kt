package sh.sandboxed.dashboard.orb

import org.junit.Assert.assertEquals
import org.junit.Test

class OrbKimiNoPlanTest {
    @Test
    fun kimiLoginWithoutPlanIsNotConnected() {
        val provider = OrbRow(mapOf("provider_type" to "kimi", "enabled" to true, "status" to mapOf("type" to "connected")))
        // Core's projection of Kimi's `GET /coding/v1/usages` answering `{}`.
        val noPlan: OrbDict = mapOf(
            "status" to "no_plan",
            "kimi_subscription_active" to false,
            "error" to "Kimi Code subscription inactive"
        )
        assertEquals("kimi · No active plan", providerStatusSubtitle(provider, noPlan))
    }
}

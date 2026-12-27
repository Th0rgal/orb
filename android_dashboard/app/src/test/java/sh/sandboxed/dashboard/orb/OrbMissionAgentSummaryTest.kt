package sh.sandboxed.dashboard.orb

import org.junit.Assert.assertEquals
import org.junit.Test

class OrbMissionAgentSummaryTest {
    @Test
    fun aRouteNamesTheModelThatAnswered() {
        assertEquals("smart · openai/gpt-6.3-astra · Working", missionAgentSummary("smart", "openai/gpt-6.3-astra", "Working"))
        assertEquals("claude-opus-5-6 · Done", missionAgentSummary("claude-opus-5-6", null, "Done"))
        assertEquals("smart", missionAgentSummary("smart", "", ""))
    }
}

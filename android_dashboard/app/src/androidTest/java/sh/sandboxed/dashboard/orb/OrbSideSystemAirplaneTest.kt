package sh.sandboxed.dashboard.orb

import android.content.Context
import android.provider.Settings
import androidx.test.core.app.ApplicationProvider
import androidx.test.ext.junit.runners.AndroidJUnit4
import kotlinx.coroutines.delay
import kotlinx.coroutines.runBlocking
import org.junit.Assert.assertEquals
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test
import org.junit.runner.RunWith

/**
 * End-to-end on-device verification of local SideSystem missions (opencode + pi on Bonsai NPU)
 * while the device is in Airplane Mode.
 */
@RunWith(AndroidJUnit4::class)
class OrbSideSystemAirplaneTest {

    @Test
    fun opencodeAndPiWorkOfflineInAirplaneModeWithBonsaiStatus() = runBlocking {
        val context = ApplicationProvider.getApplicationContext<Context>()
        assertTrue("SideSystem must be installed on Motorola", OrbSideSystem.isInstalled(context))

        val airplaneOn = Settings.Global.getInt(context.contentResolver, Settings.Global.AIRPLANE_MODE_ON, 0)
        assertEquals("Airplane mode must be enabled for this test", 1, airplaneOn)
        assertEquals("qwen4-35b-a3b-heretic-v3", OrbSideSystem.DEFAULT_LOCAL_NPU_MODEL)
        assertTrue(OrbSideSystem.isLocalNpuModel("qwen4-35b-a3b-heretic-v3"))
        assertTrue(OrbSideSystem.isLocalNpuModel("heretic-v3"))
        assertTrue(OrbSideSystem.isLocalNpuModel("qwen4-35b-a3b-linfer"))
        assertTrue(OrbSideSystem.isLocalNpuModel("qwen4-35b-a3b-tri"))
        assertTrue(OrbSideSystem.isLocalNpuModel("qwen4-35b-a3b"))
        assertTrue(OrbSideSystem.isLocalNpuModel("qwen4-35b-a3b-engram"))
        assertTrue(OrbSideSystem.isLocalNpuModel(OrbSideSystem.LEGACY_BONSAI_MODEL))

        // 0) Direct Phone Mode (:8090) without su or SideSystem container boot
        val directRow = OrbSideSystem.launchDirectLocalMission(
            projectSlug = "default",
            prompt = "Reply with one word: DIRECT_PHONE_OK",
            model = OrbSideSystem.DEFAULT_LOCAL_NPU_MODEL,
            title = "Airplane Direct :8090 test"
        )
        assertTrue(OrbSideSystem.isDirectLocalMission(directRow))
        var directPoll: OrbSideSystem.LocalPollState? = null
        for (i in 0 until 450) {
            val p = OrbSideSystem.pollLocalRun(directRow.id)
            if (p != null && p.done) {
                directPoll = p
                break
            }
            delay(200L)
        }
        assertNotNull("Direct :8090 run did not finish in time", directPoll)
        assertNull("Direct :8090 run should have no error: ${directPoll?.error}", directPoll?.error)
        assertTrue("Direct :8090 reply should be non-empty", !directPoll?.text.isNullOrBlank())

        val core = OrbCore.getInstance(context)

        // 1) OpenCode + default local NPU model (qwen4-35b-a3b-linfer; tri/engram/bonsai remain aliases) in airplane mode
        val ocRow = OrbSideSystem.launchLocalMission(
            core = core,
            projectSlug = "default",
            prompt = "Reply with exactly one word: ANDROID_OC_OK",
            backend = "opencode",
            model = OrbSideSystem.DEFAULT_LOCAL_NPU_MODEL,
            title = "Airplane OC test"
        )
        assertTrue("ocRow.id should not be empty", ocRow.id.isNotBlank())
        assertTrue("ocRow should be recognized as local mission", OrbSideSystem.isLocalMission(ocRow))
        assertTrue("Initial history should contain user prompt", ocRow.rows("history").isNotEmpty())

        val ocObservedLabels = mutableSetOf<String>()
        var ocSawLocalInference = false
        val ocStartTokens = OrbSideSystem.pollBonsaiHealth()?.tokensGenerated ?: 0
        var ocFinalPoll: OrbSideSystem.LocalPollState? = null
        for (i in 0 until 450) {
            OrbSideSystem.pollBonsaiHealth()?.let { status ->
                if (status.isActive) ocObservedLabels.add(status.formatWorkingLabel())
                if (status.tokensGenerated > ocStartTokens || status.backend.equals("lean-infer", ignoreCase = true)) {
                    ocSawLocalInference = true
                }
            }
            val poll = OrbSideSystem.pollLocalRun(ocRow.id)
            if (poll != null && poll.done) {
                ocFinalPoll = poll
                break
            }
            delay(200L)
        }
        assertNotNull("OpenCode local run did not finish in time", ocFinalPoll)
        assertNull("OpenCode local run should have no error: ${ocFinalPoll?.error}", ocFinalPoll?.error)
        assertEquals("OpenCode exit code should be 0", 0, ocFinalPoll?.exitCode)
        assertTrue(
            "OpenCode final reply should be non-empty, got: '${ocFinalPoll?.text}'",
            !ocFinalPoll?.text.isNullOrBlank()
        )
        assertTrue(
            "Should observe local NPU status (Loading/Prefilling/Decoding) or linfer token progress, saw: $ocObservedLabels",
            ocObservedLabels.any { it == "Loading model…" || it == "Prefilling…" || it == "Decoding…" } || ocSawLocalInference
        )

        val ocOrigin = OrbSideSystem.fetchLocalOrigin(core, ocRow.id)
        assertNotNull("fetchLocalOrigin should return durable local mission", ocOrigin)
        assertEquals("awaiting_user", ocOrigin!!.str("status"))

        // 2) Follow-up turn on OpenCode in airplane mode
        val followRow = OrbSideSystem.sendLocalFollowUp(
            core = core,
            mission = ocOrigin,
            prompt = "Reply with exactly one word: FOLLOWUP_OK",
            model = OrbSideSystem.DEFAULT_LOCAL_NPU_MODEL,
            sessionId = ocFinalPoll?.sessionId
        )
        assertEquals("active", followRow.str("status"))
        var followPoll: OrbSideSystem.LocalPollState? = null
        for (i in 0 until 300) {
            val poll = OrbSideSystem.pollLocalRun(ocRow.id)
            if (poll != null && poll.done && poll.text != ocFinalPoll?.text) {
                followPoll = poll
                break
            }
            delay(200L)
        }
        assertNotNull("OpenCode follow-up did not finish in time", followPoll)
        assertNull("OpenCode follow-up should have no error: ${followPoll?.error}", followPoll?.error)
        assertEquals(0, followPoll?.exitCode)
        assertTrue("Follow-up reply should be non-empty", !followPoll?.text.isNullOrBlank())

        // 3) Pi + default local NPU model in airplane mode
        val piRow = OrbSideSystem.launchLocalMission(
            core = core,
            projectSlug = "default",
            prompt = "Reply with exactly one word: ANDROID_PI_OK",
            backend = "pi",
            model = OrbSideSystem.DEFAULT_LOCAL_NPU_MODEL,
            title = "Airplane PI test"
        )
        assertTrue("piRow.id should not be empty", piRow.id.isNotBlank())
        assertTrue("piRow should be recognized as local mission", OrbSideSystem.isLocalMission(piRow))

        val piObservedLabels = mutableSetOf<String>()
        var piSawLocalInference = false
        val piStartTokens = OrbSideSystem.pollBonsaiHealth()?.tokensGenerated ?: 0
        var piFinalPoll: OrbSideSystem.LocalPollState? = null
        for (i in 0 until 300) {
            OrbSideSystem.pollBonsaiHealth()?.let { status ->
                if (status.isActive) piObservedLabels.add(status.formatWorkingLabel())
                if (status.tokensGenerated > piStartTokens || status.backend.equals("lean-infer", ignoreCase = true)) {
                    piSawLocalInference = true
                }
            }
            val poll = OrbSideSystem.pollLocalRun(piRow.id)
            if (poll != null && poll.done) {
                piFinalPoll = poll
                break
            }
            delay(200L)
        }
        assertNotNull("Pi local run did not finish in time", piFinalPoll)
        assertNull("Pi local run should have no error: ${piFinalPoll?.error}", piFinalPoll?.error)
        assertEquals("Pi exit code should be 0", 0, piFinalPoll?.exitCode)
        assertTrue(
            "Pi final reply should be non-empty, got: '${piFinalPoll?.text}'",
            !piFinalPoll?.text.isNullOrBlank()
        )
        assertTrue(
            "Should observe local NPU status during Pi run (linfer or a legacy alias), saw: $piObservedLabels",
            piObservedLabels.any { it == "Loading model…" || it == "Prefilling…" || it == "Decoding…" } || piSawLocalInference
        )
    }
}

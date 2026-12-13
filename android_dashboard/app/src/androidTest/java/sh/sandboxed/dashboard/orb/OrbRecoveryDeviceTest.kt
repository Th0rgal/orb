package sh.sandboxed.dashboard.orb

import android.content.Context
import android.content.Intent
import android.os.Process
import androidx.test.ext.junit.runners.AndroidJUnit4
import androidx.test.platform.app.InstrumentationRegistry
import androidx.test.uiautomator.By
import androidx.test.uiautomator.UiDevice
import androidx.test.uiautomator.Until
import kotlinx.coroutines.delay
import kotlinx.coroutines.runBlocking
import kotlinx.coroutines.withTimeout
import org.junit.Assert.*
import org.junit.Test
import org.junit.runner.RunWith
import sh.sandboxed.dashboard.MainActivity
import sh.sandboxed.dashboard.orb.OrbAnswerRecovery.Action

/** Invoked in separate processes by TestsSupport/check-recovery-emulator.sh. */
@RunWith(AndroidJUnit4::class)
class OrbRecoveryDeviceTest {
    private val instrumentation = InstrumentationRegistry.getInstrumentation()
    private val context: Context = instrumentation.targetContext
    private val device = UiDevice.getInstance(instrumentation)
    private val mid = "replay-emulator"
    private val base = "http://127.0.0.1:18766"
    private val cacheKey = "mission_events_$mid"
    private val saved = "ORBREPLAYANSWER"

    private fun startMission() {
        context.startActivity(Intent(context, MainActivity::class.java)
            .addFlags(Intent.FLAG_ACTIVITY_NEW_TASK or Intent.FLAG_ACTIVITY_CLEAR_TASK)
            .putExtra("orb_base_url", base)
            .putExtra("orb_open_mission", mid))
        assertTrue("saved body not visible", device.wait(Until.hasObject(By.textContains(saved)), 30_000))
    }

    private suspend fun checkJni(core: OrbCore) {
        val cases = OrbJSON.dictList(OrbJSON.dict(core.request("/__kernel"))?.get("cases"))
        assertTrue(cases.isNotEmpty())
        for (case in cases) {
            val t = (case["tags"] as List<*>).map { (it as Number).toInt() }
            val w = (case["words"] as List<*>).map { (it as String).toULong().toLong() }
            val result = OrbKernel.orbRecoverAnswerStep(
                t[0], t[1], t[2], t[3], w[0], w[1], w[2], w[3], w[4], w[5], w[6], w[7]
            )
            assertEquals(case["name"] as String, (case["code"] as Number).toInt(), result)
        }
        assertEquals(0, OrbKernel.orbRecoverAnswerStep(257, 1, 1, 0, 84, 84, 94, 94, 93, 2, 93, 2))
    }

    @Test fun replay() = runBlocking {
        org.junit.Assume.assumeTrue(InstrumentationRegistry.getArguments().containsKey("phase"))
        check(context.packageName == "md.thomas.orb.preview")
        check(InstrumentationRegistry.getArguments().getString("disposable") == "true")
        assertTrue("app must load its packaged JNI library", OrbKernel.nativeLoaded)
        val core = OrbCore.getInstance(context)
        core.configureSession(base, null)
        val scope = OrbDisk.currentScope()
        when (val phase = InstrumentationRegistry.getArguments().getString("phase")) {
            "online" -> {
                checkJni(core)
                val page = checkNotNull(core.fetchMissionOpenBundle(mid))
                val rows = OrbJSON.dictList(page["events"]).map { OrbRow(it) }
                val obs = checkNotNull(OrbAnswerRecovery.observe(scope, mid, page, rows.asSequence(), null, null))
                assertEquals(Action.COMPLETE, obs.action)
                assertEquals(94uL, obs.through)
                assertEquals(Action.FETCH_BODY, OrbAnswerRecovery.observe(scope, mid, page, emptySequence(), null, null)?.action)
                val empty = checkNotNull(core.fetchMissionOpenBundle(mid, 94))
                val replay = checkNotNull(OrbAnswerRecovery.observe(scope, mid, empty, rows.asSequence(), 94, obs))
                assertFalse(replay.commit)
                assertEquals(Action.COMPLETE, replay.action)
                assertEquals(Action.REFUSED, OrbAnswerRecovery.observe(scope, mid, empty, rows.asSequence(), 94, null)?.action)
                startMission()
                try {
                    device.setOrientationLeft()
                    withTimeout(10_000) {
                        while (device.displayWidth <= device.displayHeight) delay(100)
                    }
                    assertTrue(device.wait(Until.hasObject(By.textContains(saved)), 10_000))
                } finally {
                    device.setOrientationNatural()
                    device.unfreezeRotation()
                }
                // Wait for the production asynchronous disk writer. Do not seed the answer here.
                withTimeout(15_000) {
                    while (OrbJSON.dictList(OrbDisk.read(cacheKey)).none { it["content"] == saved }) delay(100)
                }
                OrbDisk.write("draft_recovery_probe", mapOf("pid" to Process.myPid(), "draft" to "unsent"))
            }
            "offline", "legacy" -> {
                val draft = checkNotNull(OrbJSON.dict(OrbDisk.read("draft_recovery_probe")))
                assertNotEquals(Process.myPid(), (draft["pid"] as Number).toInt())
                assertEquals("unsent", draft["draft"])
                val rows = OrbReadCache.loadRowsAsync(cacheKey)
                assertEquals(1, rows.count { it.raw["content"] == saved })
                if (phase == "legacy") {
                    val page = checkNotNull(core.fetchMissionOpenBundle(mid))
                    assertFalse(page.containsKey("recovery"))
                    assertNull(OrbAnswerRecovery.observe(scope, mid, page, rows.asSequence(), null, null))
                }
                startMission()
            }
            else -> error("unknown phase")
        }
    }
}

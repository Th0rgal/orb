package sh.sandboxed.dashboard.orb

import org.junit.Assert.assertEquals
import org.junit.Assert.assertTrue
import org.junit.Test

/** Which device runs a client-placed mission, like desktop and iOS, via shared/orb-spec/fixtures/client-placement-device.json. */
@Suppress("UNCHECKED_CAST")
class OrbClientPlacementDeviceTest {
    private val spec = OrbSpec.dict("fixtures/client-placement-device.json")

    @Test fun matchesSharedFixture() {
        val cases = OrbJSON.dictList(spec["cases"])
        assertTrue(cases.isNotEmpty())
        val thisLabel = spec["this_device_label"] as String
        assertEquals(ANOTHER_DEVICE_LABEL, spec["another_device_label"])
        for (c in cases) {
            val name = c["name"] as String
            val row = OrbRow(c["mission"] as Map<String, Any?> + mapOf("id" to name))
            val myId = c["this_device_id"] as String?
            val bound = c["has_local_binding"] as Boolean
            val device = row.clientPlacementDevice()
            assertEquals(name, c["device_id"], device?.id)
            assertEquals(name, c["device_label"], device?.label)
            assertEquals(name, c["on_this_device"], row.isOnThisDevice(myId, bound))
            assertEquals(name, c["machine_label"], row.clientMachineLabel(myId, bound, thisLabel))
        }
    }

    @Test fun phoneLabelIsTheModelOrPhone() {
        assertEquals("motorola razr 2025", OrbSideSystem.deviceLabel(" motorola razr 2025 "))
        assertEquals("Phone", OrbSideSystem.deviceLabel(null))
        assertEquals("Phone", OrbSideSystem.deviceLabel("\u0007 "))
        assertEquals(64, OrbSideSystem.deviceLabel("x".repeat(100)).length)
    }
}

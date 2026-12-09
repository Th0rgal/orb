package sh.sandboxed.dashboard.orb

import org.junit.Assert.assertEquals
import org.junit.Assert.assertNull
import org.junit.Assert.assertThrows
import org.junit.Test

class OrbBitwardenVaultTest {
    private val projects = listOf(
        mapOf("id" to "engineering", "name" to "Engineering"),
        mapOf("id" to "personal", "name" to "Personal"),
        mapOf("id" to "ops", "name" to "Operations")
    )

    @Test fun selectedDestinationSurvivesWrappedListRefresh() {
        val listed = OrbBitwardenApi.listRows(mapOf("projects" to projects), "projects")
        assertEquals(listOf("engineering", "personal", "ops"), listed.map { it.id })
        assertEquals("ops", OrbBitwardenApi.selectProject(listed, "ops", "engineering"))
        assertEquals("personal", OrbBitwardenApi.selectProject(listed, "removed", "personal"))
        assertEquals("engineering", OrbBitwardenApi.selectProject(listed, null, null))
        assertEquals(listed, OrbBitwardenApi.listRows(projects, "projects"))
    }

    @Test fun cannotSaveToAnInventedProjectId() {
        val listed = OrbBitwardenApi.listRows(listOf(mapOf("name" to "No ID")), "projects")
        assertNull(OrbBitwardenApi.selectProject(listed, "missing", "unknown"))
        assertThrows(OrbError::class.java) {
            OrbBitwardenApi.listRows(mapOf("projects" to emptyList<Any>(), "error" to "unavailable"), "projects")
        }
    }

    @Test fun selectingAnotherProjectFiltersTheExistingMetadata() {
        val secrets = OrbBitwardenApi.listRows(mapOf("secrets" to listOf(
            mapOf("id" to "one", "projectId" to "engineering"),
            mapOf("id" to "two", "projectId" to "ops"),
            mapOf("id" to "orphan")
        )), "secrets")
        assertEquals(listOf("two"), OrbBitwardenApi.secretsForProject(secrets, "ops").map { it.id })
        assertEquals(listOf("one"), OrbBitwardenApi.secretsForProject(secrets, "engineering").map { it.id })
        assertEquals(emptyList<OrbRow>(), OrbBitwardenApi.secretsForProject(secrets, null))
    }
}

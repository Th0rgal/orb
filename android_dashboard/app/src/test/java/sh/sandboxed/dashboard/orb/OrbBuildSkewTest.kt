package sh.sandboxed.dashboard.orb

import org.junit.Assert.assertEquals
import org.junit.Assert.assertNull
import org.junit.Test

/** shared/orb-spec/fixtures/version-skew.json: when the app shows the version-skew notice
 * (docs/specs/version-skew.md), same cases as desktop and iOS. */
class OrbBuildSkewTest {
    private val fixture = OrbSpec.dict("fixtures/version-skew.json")

    private fun stamp(raw: Any?): OrbBuildStamp {
        val d = OrbJSON.dict(raw) ?: emptyMap()
        return OrbBuildStamp(d["sha"] as? String, (d["time"] as? Number)?.toLong(), (d["commits"] as? Number)?.toLong(),
            (d["client_commits_behind"] as? Number)?.toLong())
    }

    @Test
    fun thresholdsMatchSharedSpec() {
        assertEquals((fixture["commits_threshold"] as Number).toLong(), OrbBuildSkew.COMMITS_THRESHOLD)
        assertEquals((fixture["age_threshold_seconds"] as Number).toLong(), OrbBuildSkew.AGE_THRESHOLD_SECONDS)
    }

    @Test
    fun buildSkewMatchesSharedSpec() {
        val cases = OrbJSON.dictList(fixture["cases"])
        check(cases.isNotEmpty())
        for (c in cases) {
            val name = c["name"].toString()
            val skew = OrbBuildSkew.buildSkew(stamp(c["client"]), stamp(c["core"]))
            val expected = OrbJSON.dict(c["skew"])
            if (expected == null) {
                assertNull(name, skew)
                continue
            }
            requireNotNull(skew) { name }
            assertEquals(name, expected["reason"], skew.reason.wire)
            assertEquals(name, (expected["commits_behind"] as? Number)?.toLong(), skew.commitsBehind)
            assertEquals(name, (expected["hours_behind"] as? Number)?.toLong(), skew.hoursBehind)
            assertEquals(name, c["message"], OrbBuildSkew.buildSkewMessage(skew))
        }
    }

    @Test
    fun readsCoreStampFromHealth() {
        val health = OrbJSON.parse("""{"status":"ok","build":"f4b5c4668aa0","build_time":1764500000,"build_commits":2359}""")
        assertEquals(OrbBuildStamp("f4b5c4668aa0", 1764500000L, 2359L), OrbBuildSkew.stampFromHealth(health))
        assertEquals(OrbBuildStamp(null, null, null), OrbBuildSkew.stampFromHealth(OrbJSON.parse("""{"status":"ok"}""")))
        assertEquals(15L, OrbBuildSkew.stampFromHealth(OrbJSON.parse("""{"build":"f4b5c4668aa0","client_commits_behind":15}""")).clientCommitsBehind)
        assertEquals("/api/health?client_build=684693f57", OrbBuildSkew.healthPath(OrbBuildStamp("684693F57", null, null)))
        assertEquals("/api/health", OrbBuildSkew.healthPath(OrbBuildStamp("dev", null, null)))
    }

    @Test
    fun stampNumbers() {
        assertEquals(1764500000L, OrbBuildSkew.stampNumber("1764500000"))
        assertEquals(2359L, OrbBuildSkew.stampNumber(2359))
        for (unknown in listOf("", " ", "0", "abc", null, -3, 1.5)) assertNull(OrbBuildSkew.stampNumber(unknown))
    }
}

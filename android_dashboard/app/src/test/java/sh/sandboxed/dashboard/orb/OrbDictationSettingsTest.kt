package sh.sandboxed.dashboard.orb

import org.junit.Assert.assertEquals
import org.junit.Assert.assertTrue
import org.junit.Test

class OrbDictationSettingsTest {
    @Test fun defaultsPrioritizeElevenLabsAndArchiveToSpark() {
        assertTrue(OrbDictationSettings.preferElevenLabs)
        assertTrue(OrbDictationSettings.archiveToSpark)
        assertEquals(
            "/api/voice/transcribe?language=fr&provider=auto&archive=1",
            OrbDictationSettings.buildTranscribePath("fr", preferElevenLabs = true, archiveToSpark = true)
        )
    }

    @Test fun buildTranscribePathReflectsProviderAndArchiveToggles() {
        assertEquals(
            "/api/voice/transcribe?language=en&provider=auto&archive=0",
            OrbDictationSettings.buildTranscribePath("en", preferElevenLabs = true, archiveToSpark = false)
        )
        assertEquals(
            "/api/voice/transcribe?language=fr&provider=spark&archive=1",
            OrbDictationSettings.buildTranscribePath("fr", preferElevenLabs = false, archiveToSpark = true)
        )
        assertEquals(
            "/api/voice/transcribe?language=fr&provider=spark&archive=0",
            OrbDictationSettings.buildTranscribePath("fr", preferElevenLabs = false, archiveToSpark = false)
        )
    }
}

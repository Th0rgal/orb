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

    @Test fun realtimeAccumulatorStreamsPartialsAndCommitsIntoDraft() {
        val acc = OrbRealtimeTranscriptAccumulator()
        assertEquals("Bonjour", acc.onPartial("Bonjour"))
        assertEquals("Bonjour comment", acc.onPartial("Bonjour comment"))
        assertEquals("Bonjour comment ça va", acc.onCommitted("Bonjour comment ça va"))
        assertEquals("Bonjour comment ça va aujourd'hui", acc.onPartial("aujourd'hui"))
        assertEquals(
            "Note: Bonjour comment ça va aujourd'hui",
            OrbRealtimeTranscriptAccumulator.composeDraft("Note:", acc.fullText())
        )
        assertEquals(
            "Bonjour comment ça va aujourd'hui",
            OrbRealtimeTranscriptAccumulator.composeDraft("   ", acc.fullText())
        )
        acc.reset()
        assertEquals("", acc.fullText())
    }
}

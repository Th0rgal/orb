package sh.sandboxed.dashboard.orb

import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

class OrbUxFixesTest {
    @Test
    fun cleanUploadName_sanitizesSeparatorsControlsAndTraversal() {
        assertEquals("screenshot.jpg", OrbAttachmentUploader.cleanUploadName("screenshot.jpg"))
        assertEquals(".._secret_photo.png", OrbAttachmentUploader.cleanUploadName("../secret/photo.png"))
        assertEquals("attachment", OrbAttachmentUploader.cleanUploadName(".."))
        assertEquals("attachment", OrbAttachmentUploader.cleanUploadName("   "))
        assertEquals("a_b_c.txt", OrbAttachmentUploader.cleanUploadName("a\\b\u0007c.txt"))
    }

    @Test
    fun cleanUploadName_enforcesCore240Utf8ByteCapPreservingExtension() {
        val longAscii = "a".repeat(260) + ".jpg"
        val cleanedAscii = OrbAttachmentUploader.cleanUploadName(longAscii)
        assertTrue(cleanedAscii.endsWith(".jpg"))
        assertEquals(240, cleanedAscii.toByteArray(Charsets.UTF_8).size)

        // 4-byte emoji code points must never split mid-surrogate and must stay <= 240 UTF-8 bytes.
        val longEmoji = "\uD83E\uDD80".repeat(80) + ".png"
        val cleanedEmoji = OrbAttachmentUploader.cleanUploadName(longEmoji)
        assertTrue(cleanedEmoji.endsWith(".png"))
        assertTrue(cleanedEmoji.toByteArray(Charsets.UTF_8).size <= 240)
        assertEquals(cleanedEmoji, String(cleanedEmoji.toByteArray(Charsets.UTF_8), Charsets.UTF_8))
    }

    @Test
    fun resolveUploadNodeId_routesRemoteNodesAndKeepsCoreOrAutoOnCore() {
        assertNull(OrbAttachmentUploader.resolveUploadNodeId(null))
        assertNull(OrbAttachmentUploader.resolveUploadNodeId(""))
        assertNull(OrbAttachmentUploader.resolveUploadNodeId("core"))
        assertNull(OrbAttachmentUploader.resolveUploadNodeId("LOCAL"))
        assertNull(OrbAttachmentUploader.resolveUploadNodeId("client"))
        assertNull(OrbAttachmentUploader.resolveUploadNodeId("auto-managed:leanci:large"))
        assertEquals("nippur", OrbAttachmentUploader.resolveUploadNodeId("nippur"))
        assertEquals("managed-1234", OrbAttachmentUploader.resolveUploadNodeId("  managed-1234 "))
    }

    @Test
    fun userPromptParser_parsesBothAndroidAndWebDesktopUploadedLines() {
        val androidPrompt = """
            Clone Orb and fix the bug

            Attached context:
            - [image] screen.jpg: /var/lib/orb/uploads/u1/screen.jpg
            - [file] trace.log: /var/lib/orb/uploads/u1/trace.log
        """.trimIndent()
        val parsedAndroid = OrbUserPromptParser.parse(androidPrompt)
        assertEquals("Clone Orb and fix the bug", parsedAndroid.body)
        assertEquals(1, parsedAndroid.images.size)
        assertEquals("/var/lib/orb/uploads/u1/screen.jpg", parsedAndroid.images[0].path)
        assertEquals(1, parsedAndroid.files.size)
        assertEquals("/var/lib/orb/uploads/u1/trace.log", parsedAndroid.files[0].path)

        val webPrompt = """
            Fix this screenshot bug

            [Image #1] [Uploaded: /var/lib/sandboxed-node/uploads/35d2/image-c018.jpg]

            [Uploaded: /var/lib/sandboxed-node/uploads/35d2/report.pdf]
        """.trimIndent()
        val parsedWeb = OrbUserPromptParser.parse(webPrompt)
        assertEquals("Fix this screenshot bug", parsedWeb.body)
        assertEquals(1, parsedWeb.images.size)
        assertEquals("image-c018.jpg", parsedWeb.images[0].filename)
        assertEquals("/var/lib/sandboxed-node/uploads/35d2/image-c018.jpg", parsedWeb.images[0].path)
        assertEquals(1, parsedWeb.files.size)
        assertEquals("report.pdf", parsedWeb.files[0].filename)
    }
}

package sh.sandboxed.dashboard.orb

import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test

/** File links in replies open the file sheet (download + share), like desktop's file links. */
class OrbArtifactHrefTest {
    private val jar = "/var/lib/sandboxed-node/63f51d2e-3d3b-4b8c-9a93-7f711c74fd74/oraxen/build/libs/oraxen-1.222.1.jar"

    @Test fun fileUrlsAbsoluteAndRelativePathsAreFileLinks() {
        for (href in listOf("file://$jar", jar, "/opt/out/report.pdf", "oraxen/build/libs/oraxen-1.222.1.jar", "./build/out.jar", "notes.md#L12", "src/Main.kt:42")) {
            assertTrue(href, OrbMath.isArtifactHref(href))
        }
    }

    @Test fun webScriptAndNonFileLinksAreNot() {
        for (href in listOf("https://example.com/out.jar", "mailto:a@b.c", "javascript:alert(1)", "data:text/html,x", "vbscript:x",
            "//evil.example/x.jar", "#section", "docs", "C:/Users/x.jar", "/srv/.../out.jar", "")) {
            assertFalse(href, OrbMath.isArtifactHref(href))
        }
        assertFalse(OrbMath.isSafeHref("javascript:alert(1)"))
    }

    @Test fun markdownLinkToAJarIsAnArtifactToken() {
        val link = OrbMath.tokenizeInline("[oraxen-1.222.1.jar](file://$jar)").filterIsInstance<OrbInlineToken.Link>().single()
        assertEquals("file://$jar", link.url)
        assertTrue(link.isSafe && link.isArtifact)
    }
}

package sh.sandboxed.dashboard.orb

import org.junit.Assert.*
import org.junit.Test

class OrbDocumentTest {
    private val owner = "01234567-89ab-4cde-8fed-0123456789ab"
    private val root = "/var/lib/sandboxed-node/$owner"
    private val dir = ".gemini/antigravity-cli/brain/12345678-9abc-4def-8abc-123456789abc"
    private val image = "$dir/leankey-hero.svg"
    private val document = OrbDocument("workspace", "$dir/hackathon_readme_preview.md")

    @Test
    fun generatedDiagramResolvesThroughTheAdvertisedNodeRoot() {
        val alt = "LeanKey: Lean 4 Specification to RISC-V Machine Code to Baochip-1x Silicon"
        val markdown = "# Design\n\n![$alt]($root/$image)\n\nDetails"
        val block = parseMdBlocks(markdown).filterIsInstance<OrbMdBlock.ImageBlock>().single()
        assertEquals(alt, block.alt)
        assertEquals(image, OrbDocument.reference(document.target(block.url)!!, "$root/"))
        assertEquals(image, document.target("./leankey-hero.svg"))
        assertEquals(OrbFileKind.Svg, OrbFileKind.of(image))
        assertNull(OrbDocument.reference("$root-other/$image", root))
        assertNull(OrbDocument.reference("$root/$image", "/var/lib/sandboxed-node/other"))
    }

    @Test
    fun absoluteNodeLinksRequireUsableAdvertisedRoot() {
        val absolute = "$root/$image"
        val node = mapOf("id" to "workspace", "machine" to "node")
        assertTrue(OrbDocument.candidates(absolute, "workspace", listOf(node)).isEmpty())
        for (invalid in listOf(
            null, "", "/", "root", " $root", "$root ", "$root//", "/var//lib/$owner",
            "$root/.", "$root/..", "$root/ sub", "$root\n", "$root\\bad", "$root-other"
        )) {
            assertNull(invalid, OrbDocument.reference(absolute, invalid))
            val source = node + ("path" to invalid)
            assertTrue(OrbDocument.candidates(absolute, "workspace", listOf(source)).isEmpty())
            if (invalid?.startsWith("/") == true && invalid != "$root-other") {
                assertNull(OrbDocument.reference("$invalid/$image", invalid))
            }
        }
        for (bad in listOf("", "../$image", "./$image", "/$image", "$image ", "$image\n")) {
            assertNull(OrbDocument.reference("$root/$bad", root))
        }
        assertEquals(image, OrbDocument.reference(image, null))
        assertEquals("root/$image", OrbDocument.reference("root/$image", "root"))
        assertEquals(image, OrbDocument.reference(absolute, root))
    }

    @Test
    fun absoluteReferencesDoNotAcceptSuffixSearchHits() {
        val absolute = "/srv/workspace/docs/image.svg"
        val core = mapOf("id" to "workspace", "location" to "orb-core")
        assertTrue(OrbDocument.candidates(absolute, "workspace", listOf(core)).isEmpty())
        val result = mapOf("reference" to absolute, "matches" to listOf(mapOf("path" to "image.svg")))
        assertNull(OrbDocument("workspace", absolute).match(result))
    }

    @Test
    fun siblingsShareRootsOnlyUntilTheDocumentIsReopened() {
        val scope = OrbFileScope(owner, "ws")
        var requests = 0
        fun open(rootPath: String) = scope.inDocument(document) {
            requests++
            listOf(mapOf("id" to "workspace", "path" to rootPath))
        }
        val first = open(root)
        assertEquals(0, requests)
        repeat(3) { assertEquals(root, first.roots { error("unexpected lookup") }.single()["path"]) }
        assertEquals(1, requests)
        val next = open("$root-new")
        assertEquals("$root-new", next.roots { error("unexpected lookup") }.single()["path"])
        assertEquals(2, requests)
    }

    @Test
    fun publishedMarkdownIsBoundToOneMissionAndExactWorkspacePath() {
        val scope = OrbFileScope(owner, "ws")
        val ref = OrbFileRef("file", document.path, "preview.md")
        val roots = listOf(mapOf("id" to "workspace", "path" to root))
        val url = "https://fixture.test/api/fs/download?mission_id=$owner&workspace_id=ws&path=$root/${document.path}"
        assertEquals(document, OrbDocument.published(ref, scope, url) { roots })
        assertEquals(document, OrbDocument.published(ref.copy(path = "$root/${document.path}"), scope, url) { roots })
        assertNull(OrbDocument.published(ref, scope, url) { emptyList() })
        for (invalid in listOf(
            url.replace("mission_id=$owner", "mission_id=other"),
            url.replace("workspace_id=ws", "workspace_id=other"),
            url.replace("/api/fs/download", "/api/uploads"),
            url.replace("$root/", "$root/sub/"),
            url.replace("$root/", "$root-other/"),
            url + "&path=other.md",
            url + "&mission_id=other"
        )) assertNull(invalid, OrbDocument.published(ref, scope, invalid) { roots })
    }

    @Test
    fun relativeFilesStayWithinTheDocumentSource() {
        val earlier = OrbDocument("earlier:session-a", "pitch/docs/slides.md")
        assertEquals("pitch/assets/logo.svg", earlier.target("../assets/logo.svg"))
        assertEquals("shared.md", earlier.target("../../shared.md"))
        for (invalid in listOf("../../../escape.svg", "//external/image.svg", "javascript:x", "a\\b.svg", "foo\n.png")) {
            assertNull(invalid, earlier.target(invalid))
        }
    }

    @Test
    fun staleOrUnrelatedSourceCannotReplaceTheSelectedSession() {
        val earlier = "earlier:session-a"
        val workspace = mapOf("id" to "workspace", "path" to "$root-new")
        val session = mapOf("id" to earlier, "group" to "earlier", "path" to root)
        val both = listOf(workspace, session)
        val selected = OrbDocument(earlier, image)
        assertEquals(listOf(selected), OrbDocument.candidates("$root/$image", earlier, both))
        assertEquals(listOf(selected), OrbDocument.candidates(image, earlier, both))
        assertTrue(OrbDocument.candidates(image, earlier, listOf(workspace)).isEmpty())
        assertTrue(OrbDocument.candidates("$root/$image", "workspace", both).isEmpty())
        val valid = mapOf("path" to image)
        val result = mapOf("reference" to image, "matches" to listOf(valid))
        assertEquals(valid, selected.match(result))
        assertNull(selected.match(result + ("reference" to "old.md")))
        assertNull(selected.match(result + ("matches" to listOf(valid, valid))))
        assertNull(selected.match(result + ("matches" to listOf(mapOf("path" to "pitch/assets/leankey-hero.svg")))))
        assertNull(selected.match(result + ("matches" to listOf(mapOf("path" to "other/$image")))))
    }

    @Test
    fun nestedReferenceNeverSelectsASameNameUpload() {
        val unrelated = OrbSharedFile("leankey-hero.svg", 4431, "/api/fs/download?path=/pitch/assets/leankey-hero.svg", null)
        val match = unrelated.copy(url = "/api/fs/download?path=$root/$image")
        for (path in listOf(image, "$root/$image")) {
            val ref = OrbFileRef("image", path, "diagram")
            assertEquals(ref, OrbFileRefs.enrich(ref, listOf(unrelated)))
            assertEquals(match, OrbFileRefs.match(ref, listOf(unrelated, match)))
        }
        assertNull(OrbFileRefs.match(OrbFileRef("image", "leankey-hero.svg", "diagram"), listOf(unrelated, match)))
    }

    @Test
    fun onlyBareTranscriptReferencesAllowUniqueComponentSuffixes() {
        val candidate = OrbDocument("workspace", "src/File.kt")
        val match = mapOf("path" to "project/src/File.kt")
        val row = mapOf("reference" to candidate.path, "matches" to listOf(match))
        assertEquals(match, candidate.match(row, true))
        assertNull(candidate.match(row))
        assertNull(candidate.match(row + ("matches" to listOf(match, match)), true))
        assertNull(candidate.match(row + ("matches" to listOf(mapOf("path" to "other-src/File.kt"))), true))
    }

    @Test
    fun enrichedRelativeMarkdownMissAllowsOnlyUniqueMissionSuffixes() {
        val scope = OrbFileScope(owner, "current")

        val published = "$root/docs/preview.md"
        for (path in listOf("preview.md", "docs/preview.md", "./docs/preview.md")) {
            for (query in listOf("", "&workspace_id=old", "&workspace_id=old&mission_id=$owner")) {
                val url = "/api/fs/download?path=$published$query"
                val shared = OrbSharedFile("preview.md", 21, url, "text/markdown")
                val ref = OrbFileRefs.enrich(OrbFileRef("file", path, "preview.md"), listOf(shared))
                assertEquals(url, ref.url)
                val remote = "https://fixture.test${ref.url}"
                assertNotNull(OrbDocument.chipPath(ref, scope, remote))
                val candidate = OrbDocument("workspace", path)
                val match = mapOf("path" to "docs/preview.md")
                val row = mapOf("reference" to path, "matches" to listOf(match))
                val allow = OrbDocument.allowSuffix(ref, scope)
                assertEquals(match, candidate.match(row, allow))
                assertNull(candidate.match(row + ("matches" to listOf(match, match)), allow))
                val pinned = scope.inDocument(document) { error("must stay pinned") }
                assertFalse(OrbDocument.allowSuffix(ref, pinned))
                assertNull(OrbDocument.chipPath(ref, pinned, remote))
                assertSame(OrbFileError.Unauthorized, runCatching { OrbDocument.resolveChip(ref, scope, remote) { throw OrbFileError.Unauthorized } }.exceptionOrNull())
            }
        }
        val url = "https://fixture.test/api/fs/download?path=$published"
        val ref = OrbFileRef("file", "docs/preview.md", "preview.md")
        for (other in listOf(url.replace("/docs/", "/mydocs/"), url.replace("/docs/", "/../docs/"),
                "$url&path=$published", "$url&mission_id=foreign"))
            assertNull(OrbDocument.chipPath(ref, scope, other))
        assertFalse(OrbDocument.allowSuffix(ref.copy(path = published), scope))
        assertNull(OrbDocument.chipPath(ref.copy(path = "../docs/preview.md"), scope, url))
    }

    @Test
    fun remotePreviewMissCanUseTheMissionProxyWithoutReusingUrlSelectors() {
        val scope = OrbFileScope(owner, "ws")
        val path = "$root/preview.md"
        val ref = OrbFileRef("file", path, "preview.md")
        val url = "https://fixture.test/api/fs/download?path=$path"

        assertNotNull(OrbDocument.chipPath(ref, scope, url))
        assertNotNull(OrbDocument.chipPath(ref, scope, "$url&workspace_id=old"))
        assertNull(OrbDocument.chipPath(ref, scope, "$url&mission_id=other"))
        assertNull(OrbDocument.chipPath(ref, scope, "$url&path=x"))
        assertSame(OrbFileError.Unauthorized, runCatching { OrbDocument.resolveChip(ref, scope, url) { throw OrbFileError.Unauthorized } }.exceptionOrNull())
        val earlier = mapOf("id" to "earlier:1", "group" to "earlier", "path" to root)
        assertEquals(OrbDocument("earlier:1", "preview.md"),
            OrbDocument.published(ref, scope, "$url&mission_id=$owner") { listOf(earlier) })
    }

    @Test
    fun workspaceFirstEvenForRelativeUrlsOrStalePublishedCopies() {
        val scope = OrbFileScope(owner, "current")
        val ref = OrbFileRef("file", "preview.md", "preview.md")
        for (path in listOf("docs/preview.md", "$root/docs/preview.md")) {
            for (query in listOf("", "&workspace_id=old", "&mission_id=$owner&workspace_id=old")) {
                val url = "https://fixture.test/api/fs/download?path=$path$query"
                assertEquals(if (path.startsWith("/")) ref.path else path,
                    OrbDocument.resolveChip(ref, scope, url) { it.path })
                val missing = OrbFileError.NotFound(ref.label)
                assertSame(missing, runCatching { OrbDocument.resolveChip(ref, scope, url) { throw missing } }.exceptionOrNull())
                val foreign = "$url&mission_id=other"
                assertTrue(runCatching { OrbDocument.resolveChip(ref, scope, foreign) { error("foreign read") } }
                    .exceptionOrNull() is OrbFileError.NotFound)
            }
        }
    }

    @Test
    fun absoluteLocalLinksRequireExactCoreEvidence() {
        val absolute = "/var/lib/orb/$image"
        val source = mapOf("id" to "workspace", "location" to "orb-core", "available" to true)
        val local = OrbDocument.localAbsolute(absolute, null, listOf(source))!!
        val chip = OrbFileRef("file", "report.md", "report.md")
        val url = "https://fixture.test/api/fs/download?path=/work/docs/report.md"
        val scope = OrbFileScope(owner, "current")
        assertEquals("/work/docs/report.md",
            OrbDocument.resolveChip(chip, scope, url, { listOf(source) }) { it.path })
        assertNull(OrbDocument.chipPath(chip.copy(path = "/docs/report.md"), scope, url))
        assertEquals("docs/report.md", OrbDocument.chipPath(chip, scope, url.replace("/work/", "./")))
        assertNull(OrbDocument.chipPath(chip, scope, url.replace("/work/", ".//")))
        fun row(match: OrbDict) = mapOf("reference" to absolute, "matches" to listOf(match))
        val hit = mapOf("path" to image, "exact_reference" to absolute)
        assertEquals(hit, local.match(row(hit)))
        assertNull(local.match(row(hit - "exact_reference")))
        assertNull(local.match(row(hit + ("exact_reference" to "/different"))))
        assertNull(local.match(row(hit + ("path" to "elsewhere.svg"))))
        assertNull(OrbDocument.localAbsolute(absolute, null, listOf(source + ("location" to "node"))))
        assertNull(OrbDocument.localAbsolute(absolute, "earlier:a", listOf(source)))
        assertNull(OrbDocument.localAbsolute("/../$image", null, listOf(source)))
    }
}

package sh.sandboxed.dashboard.orb

import android.content.Context
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.ensureActive
import kotlinx.coroutines.sync.Mutex
import kotlinx.coroutines.sync.withLock
import kotlinx.coroutines.withContext
import okhttp3.HttpUrl.Companion.toHttpUrlOrNull
import okhttp3.MediaType.Companion.toMediaType
import okhttp3.Request
import okhttp3.RequestBody.Companion.toRequestBody
import java.io.File
import java.io.IOException
import java.net.ConnectException
import java.net.SocketTimeoutException
import java.net.UnknownHostException
import java.security.MessageDigest
import kotlin.coroutines.coroutineContext

/** Why a shared file could not be opened, in words the person can act on. */
sealed class OrbFileError(message: String, val rank: Int) : Exception(message) {
    class NotFound(name: String) : OrbFileError("$name is no longer in the mission workspace.", 0)
    class Failed(detail: String) : OrbFileError(detail, 1)
    object MachineOffline : OrbFileError("The machine running this mission is offline or unreachable. Try again when it is back.", 2)
    object Unauthorized : OrbFileError("Your session expired. Sign in again to open this file.", 3)
    object SourceChanged : OrbFileError("The file source changed. Reopen the workspace and try again.", 5)
    object Offline : OrbFileError("You’re offline. Connect to the internet and try again.", 4)

    companion object {
        /** Core's file routes answer with plain-text errors; map them to a cause. */
        fun from(status: Int, body: String, name: String): OrbFileError {
            val text = body.lowercase()
            if (status == 401 || status == 403) return Unauthorized
            if (listOf("unreachable", "destination unavailable", "remote file source is unavailable", "remote job is unavailable", "update the node").any { it in text } ||
                status in setOf(502, 503, 504)
            ) return MachineOffline
            if (status == 404 || listOf("not found", "no such file", "file is unavailable", "outside").any { it in text }) return NotFound(name)
            return Failed(if (body.isEmpty()) "Couldn’t open $name (HTTP $status)." else "Couldn’t open $name: ${body.take(200)}")
        }

        fun from(error: Throwable, name: String): OrbFileError = when (error) {
            is OrbFileError -> error
            is UnknownHostException -> Offline
            is ConnectException, is SocketTimeoutException -> Failed("Orb couldn’t reach the server. Try again.")
            is OrbError -> from(error.status ?: 0, error.body ?: error.message ?: "", name)
            else -> Failed(error.message ?: "Couldn’t open $name.")
        }
    }
}

data class OrbWorkspaceEntry(val name: String, val path: String, val isDirectory: Boolean, val size: Long?)

/** [source] names another session of the replacement chain (`earlier:<id>`); null is the mission's own workspace. */
data class OrbFileScope(
    val missionId: String?, val workspaceId: String?, val source: String? = null,
    val sourceRevision: String? = null,
    // Shared only by the links of one open document. Evaluated on the IO dispatcher.
    private val documentRoots: Lazy<List<OrbDict>>? = null,
) {
    internal fun inDocument(document: OrbDocument, load: () -> List<OrbDict>): OrbFileScope =
        copy(source = document.source, sourceRevision = document.sourceRevision, documentRoots = lazy(load))
    internal fun roots(load: () -> List<OrbDict>): List<OrbDict> = documentRoots?.value ?: load()
}

/** Actual source and workspace-relative path returned by this document's resolve. */
data class OrbDocument(val source: String, val path: String, val sourceRevision: String? = null) {
    internal fun fields(): OrbDict = buildMap {
        if (source.isBlank() || sourceRevision?.isBlank() == true) throw OrbFileError.SourceChanged
        put("source", source)
        sourceRevision?.let { put("source_revision", it) }
    }

    /** Once a revision has been advertised, an absent revision is also a mismatch. */
    internal fun confirmed(response: OrbDict): OrbDocument {
        val revision = revisionOf(response)
        if (sourceRevision != null && revision != sourceRevision) throw OrbFileError.SourceChanged
        return copy(sourceRevision = revision)
    }

    internal fun matchesOrigin(scope: OrbFileScope, roots: () -> List<OrbDict>): Boolean {
        if (scope.source != null && scope.source != source) return false
        if (scope.sourceRevision != null) return sourceRevision == scope.sourceRevision
        val current = scope.roots(roots).singleOrNull { it["id"] == source } ?: return false
        return revisionOf(current) == sourceRevision
    }

    fun target(raw: String): String? {
        if (raw.isBlank() || raw.startsWith("//") || raw.any { it.isISOControl() || it == '\\' } ||
            Regex("^[A-Za-z][A-Za-z0-9+.-]*:").containsMatchIn(raw)) return null
        if (raw.startsWith('/')) return raw
        val parts = path.split('/').dropLast(1).toMutableList()
        for (part in raw.split('/')) when (part) {
            "", "." -> continue
            ".." -> if (parts.isEmpty()) return null else parts.removeAt(parts.lastIndex)
            else -> parts.add(part)
        }
        return parts.joinToString("/").ifEmpty { null }
    }

    fun match(result: OrbDict, allowSuffix: Boolean = false): OrbDict? {
        if (result["reference"] != path) return null
        val match = OrbJSON.dictList(result["matches"]).singleOrNull() ?: return null
        val resolved = match["path"] as? String ?: return null
        if (resolved.isBlank() || resolved.startsWith("/") || resolved.any { it.isISOControl() || it == '\\' } ||
            resolved.split('/').any { it == ".." || it == "." || it.isEmpty() }) return null
        // Nodes can return suffix-search hits on a miss. A document link
        // must never silently become some other folder's file.
        val requested = OrbFileRefs.normalize(path)
        return match.takeIf {
            requested == resolved ||
                (canonicalAbsolute(path) && match["exact_reference"] == path && path.endsWith("/$resolved")) ||
                (allowSuffix && !path.startsWith('/') &&
                requested.isNotBlank() && resolved.endsWith("/$requested"))
        }
    }

    companion object {
        internal fun revisionOf(record: OrbDict): String? {
            if ("source_revision" !in record) return null
            return (record["source_revision"] as? String)?.takeIf { it.isNotBlank() }
                ?: throw OrbFileError.SourceChanged
        }

        internal fun fromOrigin(record: OrbDict): OrbDocument =
            OrbDocument(record["source"] as String, record["path"] as String, revisionOf(record))

        fun candidates(path: String, selected: String?, roots: List<OrbDict>, expectedRevision: String? = null): List<OrbDocument> {
            val pinned = selected ?: "workspace"
            val ids = if (selected != null) listOf(pinned) else
                listOf(pinned) + roots.filter { it["group"] is String }.mapNotNull { it["id"] as? String }
            return ids.mapNotNull { id ->
                val source = roots.singleOrNull { it["id"] == id } ?: return@mapNotNull null
                if ((source["available"] ?: true) != true) return@mapNotNull null
                reference(path, source["path"] as? String)?.let {
                    OrbDocument(id, it, expectedRevision).confirmed(source)
                }
            }
        }

        // A same-origin URL alone is not evidence that the file belongs
        // to the current workspace. Require the exact mission and path.
        fun published(ref: OrbFileRef, scope: OrbFileScope, sameOrigin: String, roots: () -> List<OrbDict>): OrbDocument? {
            val url = sameOrigin.toHttpUrlOrNull() ?: return null
            if (scope.missionId.isNullOrBlank() || url.encodedPath != "/api/fs/download" ||
                url.queryParameterValues("mission_id") != listOf(scope.missionId) ||
                ("workspace_id" in url.queryParameterNames &&
                    (scope.workspaceId.isNullOrBlank() || url.queryParameterValues("workspace_id") != listOf(scope.workspaceId)))
            ) return null
            val path = url.queryParameterValues("path").singleOrNull()?.takeIf { it.isNotBlank() } ?: return null
            val candidate = if (path.startsWith('/')) candidates(path, null, roots()).singleOrNull() ?: return null
                else OrbDocument("workspace", OrbFileRefs.normalize(path))
            return candidate.takeIf { ref.path == path || OrbFileRefs.normalize(ref.path) == it.path }
        }

        // A transcript chip can request a unique suffix. A link within an
        // open document or a node-absolute reference must resolve exactly.
        fun allowSuffix(ref: OrbFileRef, scope: OrbFileScope): Boolean =
            scope.source == null && canonicalAbsolute("/" + OrbFileRefs.normalize(ref.path))

        // A shared-files URL is a hint, never a substitute for the mission's
        // current resolver. Old workspace IDs are not forwarded to that resolver.
        inline fun <T> resolveChip(
            ref: OrbFileRef, scope: OrbFileScope, url: String,
            roots: () -> List<OrbDict> = { emptyList() }, read: (OrbFileRef) -> T,
        ): T {
            val path = chipPath(ref, scope, url) ?: throw OrbFileError.NotFound(ref.label)
            // A relative metadata path can disambiguate a bare filename. An
            // absolute node path still needs its advertised workspace root.
            if (path == ref.path) return read(ref)
            if (!path.startsWith('/')) return read(ref.copy(path = path))
            val current = roots()
            val exact = localAbsolute(path, null, current) != null ||
                candidates(path, "workspace", current).size == 1
            return read(if (exact) ref.copy(path = path) else ref)
        }

        fun chipPath(ref: OrbFileRef, scope: OrbFileScope, url: String): String? {
            val parsed = url.toHttpUrlOrNull() ?: return null
            val raw = parsed.queryParameterValues("path").singleOrNull() ?: return null
            val path = raw.removePrefix("./")
            if (path.startsWith('/') && path != raw) return null
            val requested = OrbFileRefs.normalize(ref.path)
            return path.takeIf { scope.source == null && !scope.missionId.isNullOrBlank() &&
                parsed.encodedPath == "/api/fs/download" &&
                parsed.queryParameterValues("mission_id").let { it.isEmpty() || it == listOf(scope.missionId) } &&
                canonicalAbsolute(if (path.startsWith('/')) path else "/$path") &&
                (path == requested || (allowSuffix(ref, scope) && path.endsWith("/$requested"))) }
        }

        // Local roots intentionally omit their disk path. Only Core can attest
        // the exact mapping from an absolute reference to a relative file.
        fun localAbsolute(path: String, selected: String?, roots: List<OrbDict>, expected: String? = null): OrbDocument? {
            if (!canonicalAbsolute(path)) return null
            val id = selected ?: "workspace"
            val root = roots.singleOrNull { it["id"] == id } ?: return null
            if (root["location"] != "orb-core" || root["available"] != true || root["path"] != null) return null
            return OrbDocument(id, path, expected).confirmed(root)
        }

        private fun canonicalAbsolute(value: String): Boolean =
            value.startsWith('/') && value.none { it.isISOControl() || it == '\\' } &&
                value.drop(1).split('/').all { it.isNotBlank() && it == it.trim() && it != "." && it != ".." }

        // Only a root returned by Core for this source can make a node path relative.
        fun reference(path: String, root: String?): String? {
            if (!path.startsWith('/')) return path
            val prefix = root?.removeSuffix("/") ?: return null
            if (!canonicalAbsolute(prefix) || !canonicalAbsolute(path) || !path.startsWith("$prefix/")) return null
            return path.removePrefix("$prefix/")
        }
    }
}

/** An earlier or later attempt of this mission on the same machine, browsable read-only. */
data class OrbFileSession(val id: String, val label: String, val later: Boolean, val sourceRevision: String?)

// Source revisions identify a workspace, not its contents. A regenerated QR
// can have the same size and path. Offline, surface the error instead of old bytes.
private val OrbFileRef.mutableImage: Boolean
    get() = type == "image" || kind == OrbFileKind.Image || kind == OrbFileKind.Svg

internal inline fun OrbFileRef.fetchPreview(cached: () -> File?, download: () -> File): File =
    if (mutableImage) download() else cached() ?: download()

/**
 * Fetches shared and workspace files for previews and the share sheet.
 *
 * Order, matching desktop Orb (`fileResources.ts`) and iOS `OrbFileService`:
 * 1. verified Markdown in its workspace, otherwise the `shared_files` URL Core published (`/api/fs/download`, streamed with progress);
 * 2. the mission's workspace through `POST /api/file-resources` (`resolve`, then 1 MiB
 *    `download` chunks). Core proxies this to remote nodes, managed machines and
 *    transferred workspaces, so it is the only path that reaches them;
 * 3. `/api/fs/download?path=…&mission_id=…` for Core paths outside the workspace.
 */
class OrbFileService(private val core: OrbCore, context: Context) {
    private val cacheRoot = File(context.cacheDir, "orb-files")
    private val locks = mutableMapOf<String, Mutex>()

    companion object {
        @Volatile private var instance: OrbFileService? = null
        fun get(core: OrbCore, context: Context): OrbFileService =
            instance ?: synchronized(this) { instance ?: OrbFileService(core, context.applicationContext).also { instance = it } }
    }

    private fun cacheKey(ref: OrbFileRef, scope: OrbFileScope): String {
        val raw = OrbJSON.stringify(listOf(
            runCatching { core.makeURL("/") }.getOrDefault(""), sessionIdentity(core.token),
            scope.workspaceId, scope.missionId, scope.source, scope.sourceRevision, ref.url, ref.path, ref.size
        ))
        val key = if (ref.kind == OrbFileKind.Markdown) "workspace-first:$raw" else raw
        return MessageDigest.getInstance("SHA-256").digest(key.toByteArray()).take(12).joinToString("") { "%02x".format(it) }
    }

    private fun destination(ref: OrbFileRef, scope: OrbFileScope): File {
        val name = ref.name.let { if (it in setOf("", ".", "..")) "file" else it.replace('/', '_') }
        return File(File(cacheRoot, cacheKey(ref, scope)), name)
    }

    private fun cached(ref: OrbFileRef, scope: OrbFileScope): File? {
        val file = destination(ref, scope).takeIf { it.isFile } ?: return null
        // A conversation link has no source revision in its cache key. Recheck
        // its provenance before allowing old bytes to grant sibling access.
        if (ref.kind == OrbFileKind.Markdown) {
            val origin = document(file) ?: return file.takeUnless { scope.source != null || File(it.path + ".origin").exists() }
            if (!origin.matchesOrigin(scope) { rootsBlocking(scope) }) return null
        }
        return file
    }

    /** Downloads [ref] to the cache. [progress] gets 0…1, or null while the size is unknown. */
    suspend fun fetch(ref: OrbFileRef, scope: OrbFileScope, progress: (Float?) -> Unit = {}): File {
        val key = cacheKey(ref, scope)
        val lock = synchronized(locks) { locks.getOrPut(key) { Mutex() } }
        return lock.withLock {
            if (key != cacheKey(ref, scope)) throw OrbFileError.Unauthorized
            val file = withContext(Dispatchers.IO) {
                ref.fetchPreview(
                    cached = { cached(ref, scope)?.also { progress(1f) } },
                    download = { download(ref, scope, progress) },
                )
            }
            if (key != cacheKey(ref, scope)) {
                file.delete()
                throw OrbFileError.Unauthorized
            }
            file
        }
    }

    private suspend fun download(ref: OrbFileRef, scope: OrbFileScope, progress: (Float?) -> Unit): File {
        val target = destination(ref, scope)
        target.parentFile?.mkdirs()
        val partial = File(target.path + ".part")
        partial.delete()
        var failure: OrbFileError = OrbFileError.NotFound(ref.label)
        fun remember(e: Throwable) {
            val mapped = OrbFileError.from(e, ref.label)
            if (mapped.rank > failure.rank) failure = mapped
        }
        // Never substitute a URL or unscoped upload for a document sibling.
        if (scope.source == null) sameOriginUrl(ref.url)?.let { url ->
            if (ref.kind == OrbFileKind.Markdown && scope.missionId != null &&
                url.toHttpUrlOrNull()?.encodedPath == "/api/fs/download") {
                val roots by lazy { rootsBlocking(scope) }
                return OrbDocument.resolveChip(ref, scope, url, { roots }) { chip ->
                    val published = OrbDocument.published(chip, scope, url) { roots }
                    val candidates = published?.let { listOf(it) } ?: downloadSources(chip, scope) { roots }
                    val origin = workspaceDownload(chip, scope.missionId, candidates, partial, progress,
                        allowSuffix = published == null && OrbDocument.allowSuffix(chip, scope), fileResources = ::fileResources)
                    finish(partial, target, origin)
                }
            }
            try { stream(url, partial, ref, progress); return finish(partial, target) }
            catch (e: Throwable) {
                coroutineContext.ensureActive()
                remember(e)
                if (failure.rank >= OrbFileError.Unauthorized.rank || ref.kind == OrbFileKind.Markdown) throw failure
            }
        }
        // 2. The mission workspace, wherever it runs.
        scope.missionId?.let { mission ->
            try {
                val origin = workspaceDownload(ref, mission, downloadSources(ref, scope), partial, progress,
                    allowSuffix = OrbDocument.allowSuffix(ref, scope), fileResources = ::fileResources)
                return finish(partial, target, origin.takeIf { ref.kind == OrbFileKind.Markdown })
            }
            catch (e: Throwable) { coroutineContext.ensureActive(); remember(e); if (failure.rank >= OrbFileError.MachineOffline.rank) throw failure }
        }
        if (scope.source != null) throw failure
        // 3. Core paths outside the workspace (context uploads).
        val queries = mutableListOf<String>()
        val path = core.encodeComponent(ref.path)
        scope.missionId?.let { mission ->
            val ws = scope.workspaceId?.takeIf { it.isNotEmpty() }?.let { "&workspace_id=${core.encodeComponent(it)}" } ?: ""
            queries.add("/api/fs/download?path=$path$ws&mission_id=${core.encodeComponent(mission)}")
        }
        if (ref.path.startsWith("/")) queries.add("/api/fs/download?path=$path")
        for (query in queries) {
            try { stream(core.makeURL(query), partial, ref, progress); return finish(partial, target) }
            catch (e: Throwable) { coroutineContext.ensureActive(); remember(e); if (failure.rank >= OrbFileError.Unauthorized.rank) throw failure }
        }
        throw failure
    }

    // Keep provenance next to the cached bytes. A published URL without
    // workspace evidence does not confer authority to open local siblings.
    internal fun document(file: File): OrbDocument? = runCatching {
        val record = OrbJSON.dict(OrbJSON.parse(File(file.path + ".origin").readText())) ?: return null
        OrbDocument.fromOrigin(record)
    }.getOrNull()

    private suspend fun finish(partial: File, target: File, document: OrbDocument? = null): File {
        coroutineContext.ensureActive()
        target.delete()
        val origin = File(target.path + ".origin")
        if (document == null) origin.delete()
        else origin.writeText(OrbJSON.stringify(document.fields() + ("path" to document.path)))
        if (!partial.renameTo(target)) throw OrbFileError.Failed("Couldn’t save ${target.name}.")
        return target
    }

    private fun sameOriginUrl(raw: String?): String? {
        if (raw.isNullOrEmpty()) return null
        val absolute = if (raw.startsWith("http://") || raw.startsWith("https://")) raw else runCatching { core.makeURL(raw) }.getOrNull() ?: return null
        val target = absolute.toHttpUrlOrNull() ?: return null
        val base = runCatching { core.makeURL("/").toHttpUrlOrNull() }.getOrNull() ?: return null
        return absolute.takeIf { target.scheme == base.scheme && target.host == base.host && target.port == base.port }
    }

    private fun authorized(builder: Request.Builder): Request.Builder = builder.apply {
        core.token?.trim()?.takeIf { it.isNotEmpty() }?.let { header("Authorization", "Bearer $it") }
    }

    /** Streams a GET to disk with byte progress (large files never sit in memory). */
    private suspend fun stream(url: String, file: File, ref: OrbFileRef, progress: (Float?) -> Unit) {
        val name = ref.label
        val request = authorized(Request.Builder().url(url).get())
        if (ref.mutableImage) request.header("Cache-Control", "no-cache, no-store")
        val response = try { core.httpClient.newCall(request.build()).execute() }
        catch (e: IOException) { throw OrbFileError.from(e, name) }
        response.use { resp ->
            if (!resp.isSuccessful) throw OrbFileError.from(resp.code, resp.body?.string()?.take(400) ?: "", name)
            val body = resp.body ?: throw OrbFileError.Failed("Empty response for $name.")
            val total = body.contentLength().takeIf { it > 0 }
            progress(if (total == null) null else 0f)
            body.byteStream().use { input ->
                file.outputStream().use { output ->
                    val buffer = ByteArray(64 * 1024)
                    var read = 0L
                    while (true) {
                        coroutineContext.ensureActive()
                        val n = input.read(buffer)
                        if (n < 0) break
                        output.write(buffer, 0, n)
                        read += n
                        if (total != null) progress((read.toFloat() / total).coerceIn(0f, 1f))
                    }
                }
            }
            progress(1f)
        }
    }

    private fun fileResources(body: Map<String, Any?>, name: String): OrbDict {
        val request = authorized(
            Request.Builder().url(core.makeURL("/api/file-resources"))
                .post(OrbJSON.stringify(body).toRequestBody("application/json; charset=utf-8".toMediaType()))
        ).header("Accept", "application/json").build()
        val response = try { core.httpClient.newCall(request).execute() } catch (e: IOException) { throw OrbFileError.from(e, name) }
        response.use { resp ->
            val bytes = resp.body?.bytes() ?: ByteArray(0)
            if (resp.code == 409) throw OrbFileError.SourceChanged
            if (!resp.isSuccessful) throw OrbFileError.from(resp.code, bytes.decodeToString().take(400), name)
            return OrbJSON.dict(OrbJSON.parse(bytes)) ?: throw OrbFileError.Failed("Invalid response for $name.")
        }
    }

    internal fun documentScope(scope: OrbFileScope, document: OrbDocument): OrbFileScope =
        scope.inDocument(document) { rootsBlocking(scope) }

    /** The workspace first; an absolute path cited from an earlier session resolves there (Core checks the chain). */
    private fun downloadSources(
        ref: OrbFileRef, scope: OrbFileScope, load: () -> List<OrbDict> = { rootsBlocking(scope) },
    ): List<OrbDocument> {
        if (!ref.path.startsWith("/") && (scope.source == null || scope.source == "workspace")) {
            return listOf(OrbDocument("workspace", ref.path, scope.sourceRevision))
        }
        val roots = scope.roots(load)
        return OrbDocument.candidates(ref.path, scope.source, roots, scope.sourceRevision).ifEmpty {
            listOfNotNull(OrbDocument.localAbsolute(ref.path, scope.source, roots, scope.sourceRevision))
        }
    }

    /** Whether the mission has a workspace, and the other sessions of its chain on the same machine. */
    suspend fun roots(scope: OrbFileScope): Pair<OrbFileScope?, List<OrbFileSession>> = withContext(Dispatchers.IO) {
        val sources = rootsBlocking(scope)
        val workspace = sources.singleOrNull { it["id"] == "workspace" }?.let {
            scope.copy(source = "workspace", sourceRevision = OrbDocument.revisionOf(it))
        }
        workspace to sources.filter { it["group"] is String }.map {
            val id = it["id"] as? String ?: ""
            OrbFileSession(id, it["label"] as? String ?: id, it["group"] == "later", OrbDocument.revisionOf(it))
        }
    }

    private fun rootsBlocking(scope: OrbFileScope): List<OrbDict> {
        val mission = scope.missionId ?: return emptyList()
        return OrbJSON.dictList(fileResources(mapOf("mission_id" to mission, "action" to "roots"), "workspace")["sources"])
            .filter { it["available"] != false }
    }

    /** Read-only listing of one workspace directory ("" is the root). */
    suspend fun list(scope: OrbFileScope, path: String): Pair<OrbFileScope, List<OrbWorkspaceEntry>> = withContext(Dispatchers.IO) {
        val mission = scope.missionId ?: return@withContext scope to emptyList()
        val name = path.ifEmpty { "Workspace" }
        try {
            val directory = OrbDocument(scope.source ?: "workspace", path, scope.sourceRevision)
            val listing = fileResources(directory.fields() + mapOf("mission_id" to mission, "action" to "list", "path" to path), name)
            val pinned = directory.confirmed(listing)
            scope.copy(source = pinned.source, sourceRevision = pinned.sourceRevision) to OrbJSON.dictList(listing["entries"])
                .map { OrbWorkspaceEntry(it["name"] as? String ?: "", it["path"] as? String ?: "", it["kind"] == "dir", (it["size"] as? Number)?.toLong()) }
        } catch (e: Throwable) { throw OrbFileError.from(e, name) }
    }

    /** Assistant messages of the mission (tags and `shared_files`), for chips and the Files tab. */
    suspend fun messages(scope: OrbFileScope): List<OrbFileRefs.Message> {
        val mission = scope.missionId ?: return emptyList()
        return try {
            OrbFileRefs.messages(core.request("/api/control/missions/${core.encodeComponent(mission)}/events?types=assistant_message&limit=4000&include_counts=false"))
        } catch (e: Throwable) { throw OrbFileError.from(e, "Files") }
    }
}

internal suspend fun workspaceDownload(
    ref: OrbFileRef, mission: String, sources: List<OrbDocument>, file: File,
    progress: (Float?) -> Unit, allowSuffix: Boolean = false, fileResources: (OrbDict, String) -> OrbDict,
): OrbDocument {
    var found: Pair<OrbDocument, OrbDict>? = null
    for (candidate in sources) {
        coroutineContext.ensureActive()
        val resolved = fileResources(candidate.fields() + mapOf("mission_id" to mission, "action" to "resolve", "paths" to listOf(candidate.path)), ref.label)
        val pinned = candidate.confirmed(resolved)
        val result = OrbJSON.dictList(resolved["results"]).singleOrNull() ?: continue
        val match = candidate.match(result, allowSuffix) ?: continue
        found = pinned to match
        break
    }
    val (selected, match) = found ?: throw OrbFileError.NotFound(ref.label)
    var document = selected
    val path = match["path"] as? String ?: throw OrbFileError.NotFound(ref.label)
    var total = (match["size"] as? Number)?.toLong() ?: ref.size
    var offset = 0L
    progress(total?.let { if (it > 0) 0f else 1f })
    try {
        file.outputStream().use { output ->
            while (true) {
                coroutineContext.ensureActive()
                val chunk = fileResources(document.fields() + mapOf("mission_id" to mission, "action" to "download", "path" to path, "offset" to offset), ref.label)
                val next = document.confirmed(chunk)
                // A legacy prefix cannot be authenticated by a later chunk.
                if (offset > 0 && next != document) throw OrbFileError.SourceChanged
                document = next
                val bytes = (chunk["bytes"] as? List<*>)?.let { list -> ByteArray(list.size) { (list[it] as Number).toInt().toByte() } } ?: ByteArray(0)
                output.write(bytes)
                total = (chunk["size"] as? Number)?.toLong() ?: total
                offset = (chunk["next"] as? Number)?.toLong() ?: (offset + bytes.size)
                total?.takeIf { it > 0 }?.let { progress((offset.toFloat() / it).coerceIn(0f, 1f)) }
                if (bytes.isEmpty() || total?.let { offset >= it } != false) break
            }
        }
    } catch (error: Throwable) {
        file.delete()
        throw error
    }
    progress(1f)
    return document.copy(path = path)
}

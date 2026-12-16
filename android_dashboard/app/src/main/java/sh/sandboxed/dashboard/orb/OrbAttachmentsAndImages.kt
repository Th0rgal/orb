package sh.sandboxed.dashboard.orb

import android.content.Context
import okhttp3.HttpUrl.Companion.toHttpUrlOrNull
import android.content.Intent
import android.graphics.Bitmap
import android.graphics.BitmapFactory
import android.net.Uri
import android.provider.OpenableColumns
import androidx.compose.foundation.Image
import androidx.compose.foundation.background
import androidx.compose.foundation.border
import androidx.compose.foundation.gestures.detectTransformGestures
import androidx.compose.foundation.horizontalScroll
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.offset
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.layout.widthIn
import androidx.compose.foundation.pager.HorizontalPager
import androidx.compose.foundation.pager.rememberPagerState
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.verticalScroll
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.filled.AttachFile
import androidx.compose.material.icons.filled.Close
import androidx.compose.material.icons.filled.Description
import androidx.compose.material.icons.filled.Image
import androidx.compose.material.icons.filled.Share
import androidx.compose.material3.CircularProgressIndicator
import androidx.compose.material3.ExperimentalMaterial3Api
import androidx.compose.material3.Icon
import androidx.compose.material3.ModalBottomSheet
import androidx.compose.material3.Text
import androidx.compose.material3.rememberModalBottomSheetState
import androidx.compose.runtime.Composable
import androidx.compose.runtime.collectAsState
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableFloatStateOf
import androidx.compose.runtime.mutableStateMapOf
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberCoroutineScope
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.asImageBitmap
import androidx.compose.ui.graphics.graphicsLayer
import androidx.compose.ui.input.pointer.pointerInput
import androidx.compose.ui.layout.ContentScale
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.text.font.FontFamily
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import androidx.compose.ui.window.Dialog
import androidx.compose.ui.window.DialogProperties
import androidx.core.content.FileProvider
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.launch
import kotlinx.coroutines.withContext
import okhttp3.MediaType.Companion.toMediaType
import okhttp3.MultipartBody
import okhttp3.Request
import okhttp3.RequestBody.Companion.toRequestBody
import java.io.ByteArrayOutputStream
import java.io.File
import java.net.URLEncoder
import java.util.UUID

data class OrbPendingAttachment(
    val id: String = UUID.randomUUID().toString(),
    val filename: String,
    val mimeType: String,
    val data: ByteArray,
    val thumbnail: Bitmap?
) {
    val isImage: Boolean get() = mimeType.startsWith("image/")
}

data class OrbUploadedAttachment(
    val filename: String,
    val remotePath: String,
    val url: String?,
    val isImage: Boolean
)

object OrbAttachmentUploader {
    internal const val SINGLE_UPLOAD_MAX_BYTES = 18 * 1024 * 1024
    internal const val SESSION_CHUNK_BYTES = 4 * 1024 * 1024
    internal const val MAX_UPLOAD_NAME_UTF8_BYTES = 240

    private fun utf8PrefixByCodePoints(text: String, maxBytes: Int): String {
        if (maxBytes <= 0 || text.isEmpty()) return ""
        val sb = StringBuilder(text.length)
        var used = 0
        var i = 0
        while (i < text.length) {
            val cp = text.codePointAt(i)
            val cpBytes = when {
                cp <= 0x7F -> 1
                cp <= 0x7FF -> 2
                cp <= 0xFFFF -> 3
                else -> 4
            }
            if (used + cpBytes > maxBytes) break
            sb.appendCodePoint(cp)
            used += cpBytes
            i += Character.charCount(cp)
        }
        return sb.toString()
    }

    /** Normalize an upload basename the same way Core (`validateUploadName`, <=240 UTF-8 bytes) & Web accept it. */
    internal fun cleanUploadName(name: String): String {
        val normalized = java.text.Normalizer.normalize(name, java.text.Normalizer.Form.NFC)
        val sb = StringBuilder(normalized.length)
        for (ch in normalized) {
            if (ch == '/' || ch == '\\' || ch <= '\u001f' || ch == '\u007f') {
                sb.append('_')
            } else {
                sb.append(ch)
            }
        }
        val clean = sb.toString().trim()
        if (clean.isEmpty() || clean == "." || clean == "..") return "attachment"
        if (clean.toByteArray(Charsets.UTF_8).size <= MAX_UPLOAD_NAME_UTF8_BYTES) return clean

        val dotIdx = clean.lastIndexOf('.')
        val ext = if (dotIdx > 0) clean.substring(dotIdx) else ""
        val extBytes = ext.toByteArray(Charsets.UTF_8).size
        val truncated = if (ext.isNotEmpty() && extBytes <= 24) {
            val stem = utf8PrefixByCodePoints(clean.substring(0, dotIdx), MAX_UPLOAD_NAME_UTF8_BYTES - extBytes).trimEnd()
            if (stem.isEmpty() || stem == "." || stem == "..") "attachment$ext" else "$stem$ext"
        } else {
            utf8PrefixByCodePoints(clean, MAX_UPLOAD_NAME_UTF8_BYTES).trim()
        }
        return if (truncated.isEmpty() || truncated == "." || truncated == "..") "attachment" else truncated
    }

    /** Route remote-node uploads directly to the target compute node; Core-hosted and auto-managed targets stay on Core. */
    internal fun resolveUploadNodeId(rawNodeId: String?): String? {
        val trimmed = rawNodeId?.trim().orEmpty()
        if (trimmed.isEmpty() ||
            trimmed.equals("core", ignoreCase = true) ||
            trimmed.equals("local", ignoreCase = true) ||
            trimmed.equals("client", ignoreCase = true) ||
            OrbManagedMachines.isAutoManagedTarget(trimmed)
        ) {
            return null
        }
        return trimmed
    }

    suspend fun upload(
        item: OrbPendingAttachment,
        core: OrbCore,
        nodeId: String? = null
    ): OrbUploadedAttachment =
        withContext(Dispatchers.IO) {
            val cleanName = cleanUploadName(item.filename)
            val targetNode = resolveUploadNodeId(nodeId)
            val parsed: OrbDict? = if (item.data.size <= SINGLE_UPLOAD_MAX_BYTES) {
                val payload = LinkedHashMap<String, Any?>().apply {
                    put("name", cleanName)
                    put("data_base64", android.util.Base64.encodeToString(item.data, android.util.Base64.NO_WRAP))
                    if (targetNode != null) put("node_id", targetNode)
                }
                OrbJSON.dict(core.request("/api/uploads", method = "POST", body = payload))
            } else {
                val uploadId = "up_${UUID.randomUUID().toString().replace("-", "")}"
                val initBody = LinkedHashMap<String, Any?>().apply {
                    put("upload_id", uploadId)
                    put("name", cleanName)
                    put("size", item.data.size)
                    put("chunk_size", SESSION_CHUNK_BYTES)
                    if (targetNode != null) put("node_id", targetNode)
                }
                val session = OrbJSON.dict(core.request("/api/uploads/sessions", method = "POST", body = initBody))
                val effectiveId = OrbJSON.str(session, "upload_id")?.takeIf { it.isNotBlank() } ?: uploadId
                val chunkSize = ((session?.get("chunk_size") as? Number)?.toInt() ?: SESSION_CHUNK_BYTES).coerceAtLeast(64 * 1024)
                val totalChunks = if (item.data.isEmpty()) 1 else ((item.data.size + chunkSize - 1) / chunkSize)
                val encUid = core.encodeComponent(effectiveId)
                val nodeQuery = if (targetNode != null) "?node_id=${core.encodeComponent(targetNode)}" else ""
                for (idx in 0 until totalChunks) {
                    val start = idx * chunkSize
                    val end = minOf(item.data.size, start + chunkSize)
                    val slice = if (start >= end) ByteArray(0) else item.data.copyOfRange(start, end)
                    core.requestBytes(
                        path = "/api/uploads/sessions/$encUid/chunks/$idx$nodeQuery",
                        method = "PUT",
                        rawBytes = slice,
                        contentType = "application/octet-stream"
                    )
                }
                val done = OrbJSON.dict(
                    core.request(
                        path = "/api/uploads/sessions/$encUid/complete$nodeQuery",
                        method = "POST",
                        body = emptyMap<String, Any?>()
                    )
                )
                OrbJSON.dict(done?.get("receipt")) ?: done
            }

            val remotePath = OrbJSON.str(parsed, "path", "file_path", "local_path", "url")
                ?.trim()
                ?.takeIf { it.isNotEmpty() }
                ?: throw OrbError("Upload succeeded without returning a saved file path. Your draft is kept.")
            val remoteURL = OrbJSON.str(parsed, "url", "download_url")
            if (item.isImage) {
                OrbRemoteImageLoader.seed(remotePath, remoteURL, item.thumbnail, item.data)
            }
            OrbUploadedAttachment(
                filename = cleanName,
                remotePath = remotePath,
                url = remoteURL,
                isImage = item.isImage
            )
        }

    fun formatPrompt(text: String, uploaded: List<OrbUploadedAttachment>): String {
        val trimmed = text.trim()
        if (uploaded.isEmpty()) return trimmed
        val lines = uploaded.map { item ->
            val kind = if (item.isImage) "image" else "file"
            if (!item.url.isNullOrEmpty()) {
                "- [$kind] ${item.filename}: ${item.remotePath} (${item.url})"
            } else {
                "- [$kind] ${item.filename}: ${item.remotePath}"
            }
        }
        val header = if (trimmed.isEmpty()) {
            "Please inspect the attached file(s):"
        } else {
            "$trimmed\n\nAttached context:"
        }
        return "$header\n${lines.joinToString("\n")}"
    }

    suspend fun readUri(context: Context, uri: Uri): OrbPendingAttachment? = withContext(Dispatchers.IO) {
        try {
            val cr = context.contentResolver
            val mime = cr.getType(uri) ?: "application/octet-stream"
            var name = "attachment"
            cr.query(uri, null, null, null, null)?.use { cursor ->
                val idx = cursor.getColumnIndex(OpenableColumns.DISPLAY_NAME)
                if (idx >= 0 && cursor.moveToFirst()) {
                    cursor.getString(idx)?.takeIf { it.isNotEmpty() }?.let { name = it }
                }
            }
            val rawBytes = cr.openInputStream(uri)?.use { it.readBytes() } ?: return@withContext null
            if (mime.startsWith("image/")) {
                val bmp = BitmapFactory.decodeByteArray(rawBytes, 0, rawBytes.size)
                if (bmp != null) {
                    val out = ByteArrayOutputStream()
                    bmp.compress(Bitmap.CompressFormat.JPEG, 85, out)
                    val jpgBytes = out.toByteArray()
                    val finalName = if (name.contains(".")) name else "photo-${UUID.randomUUID().toString().take(6)}.jpg"
                    return@withContext OrbPendingAttachment(
                        filename = finalName,
                        mimeType = "image/jpeg",
                        data = jpgBytes,
                        thumbnail = bmp
                    )
                }
            }
            OrbPendingAttachment(
                filename = name,
                mimeType = mime,
                data = rawBytes,
                thumbnail = null
            )
        } catch (_: Throwable) {
            null
        }
    }
}

@Composable
fun OrbAttachmentStrip(
    items: List<OrbPendingAttachment>,
    onRemove: (String) -> Unit,
    modifier: Modifier = Modifier
) {
    var previewItem by remember { mutableStateOf<OrbPendingAttachment?>(null) }

    Row(
        modifier = modifier
            .fillMaxWidth()
            .horizontalScroll(rememberScrollState())
            .padding(horizontal = 4.dp, vertical = 2.dp),
        horizontalArrangement = Arrangement.spacedBy(8.dp)
    ) {
        items.forEach { item ->
            Box(contentAlignment = Alignment.TopEnd) {
                if (item.thumbnail != null) {
                    Image(
                        bitmap = item.thumbnail.asImageBitmap(),
                        contentDescription = item.filename,
                        contentScale = ContentScale.Crop,
                        modifier = Modifier
                            .size(54.dp)
                            .clip(RoundedCornerShape(10.dp))
                            .border(1.dp, OrbStyle.border, RoundedCornerShape(10.dp))
                            .orbPressClickable { previewItem = item }
                    )
                } else {
                    Row(
                        modifier = Modifier
                            .height(54.dp)
                            .clip(RoundedCornerShape(10.dp))
                            .background(OrbStyle.card)
                            .border(1.dp, OrbStyle.border, RoundedCornerShape(10.dp))
                            .padding(horizontal = 10.dp),
                        verticalAlignment = Alignment.CenterVertically,
                        horizontalArrangement = Arrangement.spacedBy(6.dp)
                    ) {
                        Icon(
                            imageVector = Icons.Default.Description,
                            contentDescription = null,
                            tint = OrbStyle.textSecondary,
                            modifier = Modifier.size(13.dp)
                        )
                        Text(
                            text = item.filename,
                            color = OrbStyle.textPrimary,
                            fontSize = 12.sp,
                            fontWeight = FontWeight.Medium,
                            maxLines = 1,
                            overflow = TextOverflow.Ellipsis,
                            modifier = Modifier.widthIn(max = 120.dp)
                        )
                    }
                }
                Box(
                    modifier = Modifier
                        .offset(x = 5.dp, y = (-5).dp)
                        .size(18.dp)
                        .clip(CircleShape)
                        .background(OrbStyle.background.copy(alpha = 0.88f))
                        .border(0.5.dp, OrbStyle.borderStrong, CircleShape)
                        .orbPressClickable { onRemove(item.id) },
                    contentAlignment = Alignment.Center
                ) {
                    Icon(
                        imageVector = Icons.Default.Close,
                        contentDescription = "Remove",
                        tint = OrbStyle.textPrimary,
                        modifier = Modifier.size(9.dp)
                    )
                }
            }
        }
    }

    previewItem?.let { item ->
        val bmp = remember(item.id) { item.thumbnail ?: OrbRemoteImageLoader.decodeBounded(item.data) }
        if (bmp != null) {
            Dialog(
                onDismissRequest = { previewItem = null },
                properties = DialogProperties(usePlatformDefaultWidth = false)
            ) {
                Column(
                    modifier = Modifier
                        .fillMaxSize()
                        .background(OrbStyle.background.copy(alpha = 0.96f))
                        .padding(16.dp),
                    verticalArrangement = Arrangement.SpaceBetween
                ) {
                    Row(
                        modifier = Modifier.fillMaxWidth(),
                        verticalAlignment = Alignment.CenterVertically,
                        horizontalArrangement = Arrangement.SpaceBetween
                    ) {
                        Text(
                            text = item.filename,
                            color = OrbStyle.textPrimary,
                            fontSize = 14.sp,
                            fontWeight = FontWeight.SemiBold,
                            maxLines = 1,
                            overflow = TextOverflow.Ellipsis,
                            modifier = Modifier.weight(1f)
                        )
                        Row(horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                            Box(
                                modifier = Modifier
                                    .clip(CircleShape)
                                    .background(OrbStyle.surface)
                                    .border(1.dp, OrbStyle.border, CircleShape)
                                    .orbPressClickable {
                                        onRemove(item.id)
                                        previewItem = null
                                    }
                                    .padding(horizontal = 12.dp, vertical = 6.dp)
                            ) {
                                Text("Remove", color = OrbStyle.error, fontSize = 12.sp, fontWeight = FontWeight.SemiBold)
                            }
                            Box(
                                modifier = Modifier
                                    .size(34.dp)
                                    .clip(CircleShape)
                                    .background(OrbStyle.surface)
                                    .border(1.dp, OrbStyle.border, CircleShape)
                                    .orbPressClickable { previewItem = null },
                                contentAlignment = Alignment.Center
                            ) {
                                Icon(Icons.Default.Close, contentDescription = "Close preview", tint = OrbStyle.textPrimary, modifier = Modifier.size(16.dp))
                            }
                        }
                    }
                    Image(
                        bitmap = bmp.asImageBitmap(),
                        contentDescription = item.filename,
                        contentScale = ContentScale.Fit,
                        modifier = Modifier
                            .fillMaxWidth()
                            .weight(1f)
                            .padding(vertical = 12.dp)
                    )
                }
            }
        }
    }
}

data class OrbImageAttachmentRef(
    val id: String,
    val filename: String,
    val path: String,
    val url: String?
)

data class OrbParsedUserPrompt(
    val body: String,
    val images: List<OrbImageAttachmentRef>,
    val files: List<OrbImageAttachmentRef>
)

object OrbMessagePresentation {
    private val trailer = Regex("""\n\n<!-- paloma:attachment:([0-9a-f]{8}(?:-[0-9a-f]{4}){3}-[0-9a-f]{12}) -->\nAttached context: read `\.paloma/messages/\1/\.paloma/attach\.md` \(paths in that manifest are relative to `\.paloma/messages/\1`\)\.$""", RegexOption.IGNORE_CASE)

    data class Parsed(val text: String, val attached: Boolean)

    fun parse(content: String): Parsed {
        val match = trailer.find(content)
        val unwrapped = if (match != null) content.substring(0, match.range.first) else content
        if (unwrapped.contains("Current request:\n")) {
            return Parsed(OrbSideAgent.extractQuestion(unwrapped), match != null || unwrapped.contains("\nAttachment: "))
        }
        return if (match != null) Parsed(unwrapped, true) else Parsed(content, false)
    }

    fun replaceUserText(content: String, nextText: String): String {
        val match = trailer.find(content)
        val unwrapped = if (match != null) content.substring(0, match.range.first) else content
        val suffix = if (match != null) content.substring(match.range.first) else ""
        val updated = OrbSideAgent.replaceQuestion(unwrapped, nextText)
        val changed = updated != unwrapped || unwrapped.contains("Current request:\n")
        return (if (changed) updated else nextText) + suffix
    }
}

object OrbUserPromptParser {
    private val lineRegex = Regex("^\\s*-\\s*\\[(image|file)\\]\\s*([^:]+):\\s*(\\S+)(?:\\s*\\(([^)]+)\\))?\\s*$", RegexOption.IGNORE_CASE)
    private val webUploadedLineRegex = Regex("^\\s*(?:\\[Image\\s*#\\d+\\]\\s*)?\\[Uploaded:\\s*([^\\]]+)\\]\\s*$", RegexOption.IGNORE_CASE)
    private val imageExtensions = setOf("png", "jpg", "jpeg", "webp", "gif", "bmp", "heic", "heif")

    fun parse(raw: String): OrbParsedUserPrompt {
        val images = mutableListOf<OrbImageAttachmentRef>()
        val files = mutableListOf<OrbImageAttachmentRef>()
        val keptLines = mutableListOf<String>()

        for (line in raw.split("\n")) {
            val trimmed = line.trim()
            if (trimmed == "Attached context:" || trimmed == "Please inspect the attached file(s):") {
                continue
            }
            val m = lineRegex.matchEntire(line)
            if (m != null) {
                val kind = m.groupValues[1].lowercase()
                val filename = m.groupValues[2].trim()
                val path = m.groupValues[3].trim()
                val url = m.groupValues[4].trim().takeIf { it.isNotEmpty() }
                val ref = OrbImageAttachmentRef(
                    id = "$kind-$filename-$path",
                    filename = filename,
                    path = path,
                    url = url
                )
                if (kind == "image") images.add(ref) else files.add(ref)
                continue
            }
            val webMatch = webUploadedLineRegex.matchEntire(line)
            if (webMatch != null) {
                val path = webMatch.groupValues[1].trim()
                val filename = path.substringAfterLast('/').substringAfterLast('\\').ifEmpty { "attachment" }
                val ext = filename.substringAfterLast('.', "").lowercase()
                val isImg = ext in imageExtensions || line.contains("[Image #", ignoreCase = true)
                val kind = if (isImg) "image" else "file"
                val ref = OrbImageAttachmentRef(
                    id = "$kind-$filename-$path",
                    filename = filename,
                    path = path,
                    url = null
                )
                if (isImg) images.add(ref) else files.add(ref)
                continue
            }
            keptLines.add(line)
        }
        val body = keptLines.joinToString("\n").trim()
        return OrbParsedUserPrompt(body = body, images = images, files = files)
    }
}

object OrbRemoteImageLoader {
    /** Hard cap on bytes read per image (download or inline data URI). */
    const val MAX_IMAGE_BYTES = 20 * 1024 * 1024
    /** Decoded bitmaps are downsampled so neither side exceeds this. */
    private const val MAX_DIMENSION = 2048
    private const val MAX_CONCURRENT_LOADS = 3

    /** LRU cache bounded by decoded byte size (32 MB). */
    private val cache = object : android.util.LruCache<String, Bitmap>(32 * 1024 * 1024) {
        override fun sizeOf(key: String, value: Bitmap): Int = value.allocationByteCount
    }
    private val loadGate = kotlinx.coroutines.sync.Semaphore(MAX_CONCURRENT_LOADS)
    private val imageLocks = java.util.concurrent.ConcurrentHashMap<String, kotlinx.coroutines.sync.Mutex>()

    private val seededByPath = object : android.util.LruCache<String, Bitmap>(16 * 1024 * 1024) {
        override fun sizeOf(key: String, value: Bitmap): Int = value.allocationByteCount
    }

    fun seed(remotePath: String, remoteUrl: String?, thumbnail: Bitmap?, rawBytes: ByteArray) {
        val bmp = decodeBounded(rawBytes) ?: thumbnail ?: return
        seededByPath.put("${OrbDisk.currentScope()}|$remotePath", bmp)
        if (!remoteUrl.isNullOrEmpty()) {
            seededByPath.put("${OrbDisk.currentScope()}|$remoteUrl", bmp)
        }
    }

    fun key(ref: OrbImageAttachmentRef, workspaceId: String?): String =
        "${OrbDisk.currentScope()}|${workspaceId ?: ""}|${ref.path}|${ref.url ?: ""}|${System.currentTimeMillis() / 300_000}"

    fun cached(key: String): Bitmap? = cache.get(key)

    suspend fun load(
        ref: OrbImageAttachmentRef,
        workspaceId: String?,
        core: OrbCore
    ): Bitmap? = withContext(Dispatchers.IO) {
        val cacheKey = OrbRemoteImageLoader.key(ref, workspaceId)
        cache.get(cacheKey)?.let { return@withContext it }
        seededByPath.get("${OrbDisk.currentScope()}|${ref.path}")?.let { seeded ->
            cache.put(cacheKey, seeded)
            return@withContext seeded
        }
        if (!ref.url.isNullOrEmpty()) {
            seededByPath.get("${OrbDisk.currentScope()}|${ref.url}")?.let { seeded ->
                cache.put(cacheKey, seeded)
                return@withContext seeded
            }
        }

        val account = OrbDisk.currentScope()
        val imageLock = imageLocks.computeIfAbsent(cacheKey) { kotlinx.coroutines.sync.Mutex() }
        imageLock.lock()
        try {
        loadGate.acquire()
        try {
            if (account != OrbDisk.currentScope()) return@withContext null
            cache.get(cacheKey)?.let { return@withContext it }
            // Inline data URIs from replies are decoded locally, never sent to the server.
            val inline = ref.url ?: ref.path
            if (inline.startsWith("data:image/", ignoreCase = true)) {
                val payload = inline.substringAfter(',')
                // base64 expands 3 bytes to 4 chars; reject anything that would exceed the cap.
                if (payload.length.toLong() * 3 / 4 > MAX_IMAGE_BYTES) return@withContext null
                val bytes = runCatching {
                    android.util.Base64.decode(payload, android.util.Base64.DEFAULT)
                }.getOrNull() ?: return@withContext null
                val bmp = decodeBounded(bytes) ?: return@withContext null
                cache.put(cacheKey, bmp)
                return@withContext bmp
            }

            for (endpoint in candidateEndpoints(ref, workspaceId, core)) {
                val bytes = fetchBytes(endpoint, core) ?: continue
                val bmp = decodeBounded(bytes)
                if (bmp != null && account == OrbDisk.currentScope()) {
                    cache.put(cacheKey, bmp)
                    return@withContext bmp
                }
            }
            null
        } finally {
            loadGate.release()
        }
        } finally {
            imageLock.unlock()
            imageLocks.remove(cacheKey, imageLock)
        }
    }

    /** Decodes with inSampleSize so the result fits within [MAX_DIMENSION]. */
    fun decodeBounded(bytes: ByteArray): Bitmap? {
        val bounds = BitmapFactory.Options().apply { inJustDecodeBounds = true }
        BitmapFactory.decodeByteArray(bytes, 0, bytes.size, bounds)
        if (bounds.outWidth <= 0 || bounds.outHeight <= 0) return null
        var sample = 1
        while (bounds.outWidth / sample > MAX_DIMENSION || bounds.outHeight / sample > MAX_DIMENSION) sample *= 2
        val opts = BitmapFactory.Options().apply { inSampleSize = sample }
        return runCatching { BitmapFactory.decodeByteArray(bytes, 0, bytes.size, opts) }.getOrNull()
    }

    private fun candidateEndpoints(
        ref: OrbImageAttachmentRef,
        workspaceId: String?,
        core: OrbCore
    ): List<String> {
        val list = mutableListOf<String>()
        if (!ref.url.isNullOrEmpty()) list.add(ref.url)
        val encodedPath = core.encodeComponent(ref.path)
        val encodedName = core.encodeComponent(ref.filename)
        if (!workspaceId.isNullOrEmpty()) {
            list.add("/api/workspaces/$workspaceId/files/download?path=$encodedPath")
        }
        list.add("/api/fs/download?path=$encodedPath")
        list.add("/api/uploads/$encodedName")
        if (ref.path.startsWith("/api/") || ref.path.startsWith("http://") || ref.path.startsWith("https://")) {
            list.add(ref.path)
        }
        return list
    }

    /** True when [url] points at the configured backend (scheme, host and port match). */
    fun isBackendUrl(url: String, core: OrbCore): Boolean {
        val target = url.toHttpUrlOrNull() ?: return false
        val backend = runCatching { core.makeURL("/").toHttpUrlOrNull() }.getOrNull() ?: return false
        return target.scheme == backend.scheme && target.host == backend.host && target.port == backend.port
    }

    private fun fetchBytes(endpoint: String, core: OrbCore): ByteArray? {
        return try {
            val url = if (endpoint.startsWith("http://") || endpoint.startsWith("https://")) {
                endpoint
            } else {
                core.makeURL(endpoint)
            }
            val req = Request.Builder()
                .url(url)
                .get()
                .apply {
                    // Never send the JWT to a host other than the configured backend.
                    if (isBackendUrl(url, core)) {
                        core.token?.trim()?.takeIf { it.isNotEmpty() }?.let {
                            header("Authorization", "Bearer $it")
                        }
                    }
                }
                .build()
            core.httpClient.newCall(req).execute().use { resp ->
                if (resp.code !in 200..299) return null
                val body = resp.body ?: return null
                if (body.contentLength() > MAX_IMAGE_BYTES) return null
                readBounded(body.byteStream(), MAX_IMAGE_BYTES)?.takeIf { it.isNotEmpty() }
            }
        } catch (_: Throwable) {
            null
        }
    }

    /** Reads at most [limit] bytes; returns null if the stream is longer. */
    fun readBounded(input: java.io.InputStream, limit: Int): ByteArray? {
        val out = java.io.ByteArrayOutputStream()
        val buf = ByteArray(64 * 1024)
        while (true) {
            val n = input.read(buf)
            if (n < 0) break
            if (out.size() + n > limit) return null
            out.write(buf, 0, n)
        }
        return out.toByteArray()
    }
}

@Composable
fun OrbImageStrip(
    images: List<OrbImageAttachmentRef>,
    workspaceId: String?,
    core: OrbCore
) {
    var selectedIndex by remember { mutableStateOf<Int?>(null) }

    Row(
        modifier = Modifier.horizontalScroll(rememberScrollState()),
        horizontalArrangement = Arrangement.spacedBy(8.dp)
    ) {
        images.forEachIndexed { idx, ref ->
            OrbImageThumb(
                ref = ref,
                workspaceId = workspaceId,
                core = core,
                onTap = { selectedIndex = idx }
            )
        }
    }

    selectedIndex?.let { startIndex ->
        Dialog(
            onDismissRequest = { selectedIndex = null },
            properties = DialogProperties(usePlatformDefaultWidth = false)
        ) {
            OrbImageGallery(
                images = images,
                startIndex = startIndex,
                workspaceId = workspaceId,
                core = core,
                onDismiss = { selectedIndex = null }
            )
        }
    }
}

@Composable
private fun OrbImageThumb(
    ref: OrbImageAttachmentRef,
    workspaceId: String?,
    core: OrbCore,
    onTap: () -> Unit
) {
    val cacheKey = OrbRemoteImageLoader.key(ref, workspaceId)
    var bitmap by remember(cacheKey) { mutableStateOf(OrbRemoteImageLoader.cached(cacheKey)) }
    var failed by remember(cacheKey) { mutableStateOf(false) }

    LaunchedEffect(cacheKey) {
        if (bitmap == null) {
            val loaded = OrbRemoteImageLoader.load(ref, workspaceId, core)
            bitmap = loaded
            failed = loaded == null
        }
    }

    Box(
        modifier = Modifier
            .size(132.dp)
            .clip(RoundedCornerShape(14.dp))
            .background(OrbStyle.surface)
            .border(1.dp, OrbStyle.border, RoundedCornerShape(14.dp))
            .orbPressClickable { onTap() },
        contentAlignment = Alignment.Center
    ) {
        val bmp = bitmap
        if (bmp != null) {
            Image(
                bitmap = bmp.asImageBitmap(),
                contentDescription = ref.filename,
                contentScale = ContentScale.Crop,
                modifier = Modifier.fillMaxSize()
            )
        } else {
            Column(
                horizontalAlignment = Alignment.CenterHorizontally,
                verticalArrangement = Arrangement.spacedBy(6.dp),
                modifier = Modifier.padding(8.dp)
            ) {
                if (failed) {
                    Icon(
                        imageVector = Icons.Default.Image,
                        contentDescription = null,
                        tint = OrbStyle.textMuted,
                        modifier = Modifier.size(18.dp)
                    )
                } else {
                    CircularProgressIndicator(
                        color = OrbStyle.textSecondary,
                        strokeWidth = 2.dp,
                        modifier = Modifier.size(18.dp)
                    )
                }
                Text(
                    text = ref.filename,
                    color = OrbStyle.textSecondary,
                    fontSize = 10.sp,
                    maxLines = 1,
                    overflow = TextOverflow.Ellipsis
                )
            }
        }
    }
}

@Composable
fun OrbImageGallery(
    images: List<OrbImageAttachmentRef>,
    startIndex: Int,
    workspaceId: String?,
    core: OrbCore,
    onDismiss: () -> Unit
) {
    val pagerState = rememberPagerState(
        initialPage = startIndex.coerceIn(0, maxOf(0, images.lastIndex)),
        pageCount = { images.size }
    )
    val displayed = remember(images, workspaceId, OrbDisk.currentScope()) { androidx.compose.runtime.mutableStateMapOf<Int, Bitmap>() }
    val currentTitle = images.getOrNull(pagerState.currentPage)?.filename ?: ""

    Box(
        modifier = Modifier
            .fillMaxSize()
            .background(Color.Black.copy(alpha = 0.96f))
    ) {
        HorizontalPager(
            state = pagerState,
            modifier = Modifier.fillMaxSize()
        ) { page ->
            val ref = images[page]
            val cacheKey = OrbRemoteImageLoader.key(ref, workspaceId)
            val bitmap = displayed[page] ?: OrbRemoteImageLoader.cached(cacheKey)
            androidx.compose.runtime.DisposableEffect(displayed, page) {
                onDispose { displayed.remove(page) }
            }
            var scale by remember { mutableFloatStateOf(1f) }
            var offset by remember { mutableStateOf(Offset.Zero) }

            LaunchedEffect(cacheKey) {
                val loaded = bitmap ?: OrbRemoteImageLoader.load(ref, workspaceId, core)
                if (loaded != null) displayed[page] = loaded
            }

            Box(
                modifier = Modifier
                    .fillMaxSize()
                    .pointerInput(Unit) {
                        detectTransformGestures { _, pan, zoom, _ ->
                            scale = (scale * zoom).coerceIn(1f, 4f)
                            offset = if (scale > 1f) offset + pan else Offset.Zero
                        }
                    },
                contentAlignment = Alignment.Center
            ) {
                val bmp = bitmap
                if (bmp != null) {
                    Image(
                        bitmap = bmp.asImageBitmap(),
                        contentDescription = ref.filename,
                        contentScale = ContentScale.Fit,
                        modifier = Modifier
                            .fillMaxSize()
                            .padding(16.dp)
                            .graphicsLayer(
                                scaleX = scale,
                                scaleY = scale,
                                translationX = offset.x,
                                translationY = offset.y
                            )
                    )
                } else {
                    CircularProgressIndicator(color = Color.White)
                }
            }
        }

        Row(
            modifier = Modifier
                .fillMaxWidth()
                .padding(horizontal = 18.dp, vertical = 20.dp),
            verticalAlignment = Alignment.CenterVertically
        ) {
            Text(
                text = currentTitle,
                color = Color.White,
                fontSize = 14.sp,
                fontWeight = FontWeight.Medium,
                maxLines = 1,
                overflow = TextOverflow.Ellipsis,
                modifier = Modifier.weight(1f)
            )
            Spacer(modifier = Modifier.width(12.dp))
            // Share sheet: Save to Photos / Files, copy, send.
            val context = LocalContext.current
            val scope = rememberCoroutineScope()
            images.getOrNull(pagerState.currentPage)?.let { ref ->
                Box(
                    modifier = Modifier
                        .size(34.dp)
                        .clip(CircleShape)
                        .background(Color.White.copy(alpha = 0.14f))
                        .orbPressClickable {
                            val bmp = displayed[pagerState.currentPage] ?: return@orbPressClickable
                            scope.launch {
                                val png = withContext(Dispatchers.Default) {
                                    java.io.ByteArrayOutputStream().also { bmp.compress(Bitmap.CompressFormat.PNG, 100, it) }.toByteArray()
                                }
                                val name = ref.filename.substringBeforeLast('.').ifBlank { "image" } + ".png"
                                shareBytes(context, name, png, "image/png")
                            }
                        },
                    contentAlignment = Alignment.Center
                ) {
                    Icon(
                        imageVector = Icons.Default.Share,
                        contentDescription = "Share image",
                        tint = Color.White,
                        modifier = Modifier.size(14.dp)
                    )
                }
                Spacer(modifier = Modifier.width(8.dp))
            }
            Box(
                modifier = Modifier
                    .size(34.dp)
                    .clip(CircleShape)
                    .background(Color.White.copy(alpha = 0.14f))
                    .orbPressClickable { onDismiss() },
                contentAlignment = Alignment.Center
            ) {
                Icon(
                    imageVector = Icons.Default.Close,
                    contentDescription = "Close",
                    tint = Color.White,
                    modifier = Modifier.size(14.dp)
                )
            }
        }
    }
}

@OptIn(ExperimentalMaterial3Api::class)
@Composable
fun OrbPreviewSheet(
    core: OrbCore,
    path: String,
    workspaceId: String?,
    onDismiss: () -> Unit
) {
    val context = LocalContext.current
    val sheetState = rememberModalBottomSheetState(skipPartiallyExpanded = true)
    var content by remember { mutableStateOf("") }
    var imageBitmap by remember { mutableStateOf<Bitmap?>(null) }
    var rawBytes by remember { mutableStateOf<ByteArray?>(null) }
    var loading by remember { mutableStateOf(true) }
    var error by remember { mutableStateOf<String?>(null) }

    val fileName = remember(path) { path.substringAfterLast('/').ifEmpty { path } }

    LaunchedEffect(path, workspaceId) {
        loading = true
        error = null
        withContext(Dispatchers.IO) {
            val encoded = core.encodeComponent(path)
            val endpoint = if (!workspaceId.isNullOrEmpty()) {
                "/api/workspaces/$workspaceId/files/download?path=$encoded"
            } else {
                "/api/fs/download?path=$encoded"
            }
            try {
                val url = core.makeURL(endpoint)
                val req = Request.Builder().url(url).get().apply {
                    core.token?.trim()?.takeIf { it.isNotEmpty() }?.let {
                        header("Authorization", "Bearer $it")
                    }
                }.build()
                val resp = core.httpClient.newCall(req).execute()
                val code = resp.code
                val bytes = resp.body?.bytes() ?: ByteArray(0)
                resp.close()
                if (code !in 200..299) {
                    throw OrbError("HTTP $code")
                }
                rawBytes = bytes
                val bmp = BitmapFactory.decodeByteArray(bytes, 0, bytes.size)
                if (bmp != null) {
                    imageBitmap = bmp
                } else {
                    content = bytes.decodeToString()
                }
            } catch (e: Throwable) {
                error = e.message ?: "Failed to load file"
            } finally {
                loading = false
            }
        }
    }

    ModalBottomSheet(
        onDismissRequest = onDismiss,
        sheetState = sheetState,
        containerColor = OrbStyle.background,
        contentColor = Color.White
    ) {
        Column(
            modifier = Modifier
                .fillMaxWidth()
                .height(640.dp)
                .padding(horizontal = 16.dp)
        ) {
            Row(
                modifier = Modifier
                    .fillMaxWidth()
                    .padding(bottom = 12.dp),
                verticalAlignment = Alignment.CenterVertically
            ) {
                Text(
                    text = fileName,
                    color = Color.White,
                    fontSize = 16.sp,
                    fontWeight = FontWeight.SemiBold,
                    maxLines = 1,
                    overflow = TextOverflow.Ellipsis,
                    modifier = Modifier.weight(1f)
                )
                if (rawBytes != null) {
                    Box(
                        modifier = Modifier
                            .size(34.dp)
                            .clip(CircleShape)
                            .background(OrbStyle.surface)
                            .orbPressClickable {
                                shareBytes(context, fileName, rawBytes!!)
                            },
                        contentAlignment = Alignment.Center
                    ) {
                        Icon(
                            imageVector = Icons.Default.Share,
                            contentDescription = "Share",
                            tint = Color.White,
                            modifier = Modifier.size(16.dp)
                        )
                    }
                    Spacer(modifier = Modifier.width(8.dp))
                }
                Text(
                    text = "Done",
                    color = Color.White,
                    fontSize = 15.sp,
                    fontWeight = FontWeight.SemiBold,
                    maxLines = 1,
                    softWrap = false,
                    modifier = Modifier
                        .clip(CircleShape)
                        .orbPressClickable { onDismiss() }
                        .padding(horizontal = 10.dp, vertical = 6.dp)
                )
            }

            when {
                loading -> {
                    Box(modifier = Modifier.fillMaxSize(), contentAlignment = Alignment.Center) {
                        CircularProgressIndicator(color = OrbStyle.textSecondary)
                    }
                }
                error != null -> {
                    OrbNotice(title = error!!, log = core.lastErrorLog.collectAsState().value)
                }
                imageBitmap != null -> {
                    Box(modifier = Modifier.fillMaxSize(), contentAlignment = Alignment.Center) {
                        Image(
                            bitmap = imageBitmap!!.asImageBitmap(),
                            contentDescription = fileName,
                            contentScale = ContentScale.Fit,
                            modifier = Modifier.fillMaxSize()
                        )
                    }
                }
                else -> {
                    Column(
                        modifier = Modifier
                            .fillMaxSize()
                            .verticalScroll(rememberScrollState())
                            .padding(bottom = 24.dp)
                    ) {
                        if (path.lowercase().endsWith(".md")) {
                            OrbRichText(markdown = content, tone = OrbRichTextTone.Primary)
                        } else {
                            Text(
                                text = content,
                                color = Color.White,
                                fontSize = 12.sp,
                                fontFamily = FontFamily.Monospace
                            )
                        }
                    }
                }
            }
        }
    }
}

fun shareBytes(context: Context, fileName: String, bytes: ByteArray, mimeType: String = "*/*") {
    try {
        val dir = File(context.cacheDir, "orb_shared")
        if (!dir.exists()) dir.mkdirs()
        val file = File(dir, fileName.replace(Regex("[^a-zA-Z0-9._-]"), "_"))
        file.writeBytes(bytes)
        val uri = FileProvider.getUriForFile(context, "${context.packageName}.fileprovider", file)
        val intent = Intent(Intent.ACTION_SEND).apply {
            type = mimeType
            putExtra(Intent.EXTRA_STREAM, uri)
            addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION)
        }
        context.startActivity(Intent.createChooser(intent, fileName))
    } catch (_: Throwable) {
    }
}

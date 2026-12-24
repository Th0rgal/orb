package sh.sandboxed.dashboard.orb

import java.io.File
import java.nio.file.Files
import java.nio.file.StandardCopyOption
import java.security.MessageDigest
import java.util.UUID
import java.util.concurrent.ConcurrentHashMap
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.delay
import kotlinx.coroutines.withContext

internal data class OrbTransferVersion(val revision: Long, val generation: Long) {
    companion object {
        fun read(row: OrbDict): OrbTransferVersion {
            fun number(value: Any?): Long = when (value) {
                is Int -> value.toLong()
                is Long -> value
                else -> -1L
            }.takeIf { it >= 0 } ?: throw OrbError("Source version unavailable. Refresh before transferring.")
            return OrbTransferVersion(number(row["state_revision"]), number(row["run_generation"]))
        }
    }

    fun fences(): OrbDict = mapOf("expected_state_revision" to revision, "expected_run_generation" to generation)
}

internal data class OrbTransferReceipt(
    val version: OrbTransferVersion, val backend: String, val model: String, val id: String,
    val stage: Stage = Stage.Prepared, val durableFork: Boolean = false
) {
    enum class Stage { Stopping, WaitingForExit, Prepared, Starting, Archiving, Failed, Changed, Refused }
    val retry get() = stage !in setOf(Stage.Failed, Stage.Changed, Stage.Refused)

    // Match Core's fork normalization, not a catalog display name.
    private fun String.trimAscii() = trim { it == ' ' || it in '\t'..'\r' }
    val expectedBackend get() = backend.trimAscii().lowercase()
    val expectedModel get() = model.trimAscii()

    fun archive(): OrbDict = buildMap {
        putAll(version.fences())
        put("durable", true)
        put("status", "acknowledged")
        put("successor_mission_id", id)
        put("expected_successor_backend", expectedBackend)
        if (expectedModel.isNotEmpty()) put("expected_successor_model", expectedModel)
    }

    // Core's fork endpoint accepts an explicit primary key. Reusing the
    // idempotency header alone does not prevent duplicate forks there.
    fun fork(): OrbDict = buildMap {
        put("id", id)
        put("backend", backend)
        put("model_override", model)
        put("idempotency_key", id)
        if (durableFork) put("archive_after_fork", version.fences())
    }
}

internal typealias TransferRequest = suspend (id: String, suffix: String, body: OrbDict?) -> OrbDict

/** Only native replacement transfers use this journal. A cloud continuation
 * is a separate, non-archiving fork. The owner is the endpoint, user and
 * original mission, never the transient screen or selected agent. */
internal class OrbTransferJournal(root: File, account: String, private val source: String) {
    private val key = listOf(account, source)
    private val digest = MessageDigest.getInstance("SHA-256")
        .digest(OrbJSON.stringify(key).toByteArray()).joinToString("") { "%02x".format(it) }
    private val file = File(root, "handoff-$digest.json")

    companion object {
        private val busy = ConcurrentHashMap.newKeySet<String>()
    }

    // A parse error can be reviewed and set aside. A read failure must never
    // grant permission to remove a potentially valid pending operation.
    class Corrupt(val fingerprint: ByteArray) : Exception("Unreadable transfer receipt.")

    private fun decode(bytes: ByteArray): OrbTransferReceipt {
        val row = checkNotNull(OrbJSON.dict(OrbJSON.parse(bytes)))
        check(row["scope"] == key)
        val id = row["id"] as String
        check(UUID.fromString(id).toString() == id && id != source)
        val backend = (row["backend"] as String).also { check(it.isNotBlank()) }
        return OrbTransferReceipt(OrbTransferVersion.read(row), backend, row["model_override"] as String,
            id, OrbTransferReceipt.Stage.valueOf(row["stage"] as String), row.containsKey("archive_after_fork"))
    }

    suspend fun load(): OrbTransferReceipt? = withContext(Dispatchers.IO) {
        if (Files.notExists(file.toPath())) return@withContext null
        val bytes = file.readBytes()
        try {
            decode(bytes)
        } catch (_: Exception) {
            throw Corrupt(MessageDigest.getInstance("SHA-256").digest(bytes))
        }
    }

    suspend fun setAside(expected: Corrupt) {
        check(busy.add(digest))
        try {
            val current = try { load(); null } catch (e: Corrupt) { e }
            if (current == null || !expected.fingerprint.contentEquals(current.fingerprint))
                throw OrbError("The saved transfer changed. Reopen the agent picker.")
            withContext(Dispatchers.IO) {
                val backup = file.resolveSibling(file.name + ".invalid-" + UUID.randomUUID())
                Files.move(file.toPath(), backup.toPath(), StandardCopyOption.ATOMIC_MOVE)
            }
        } finally {
            busy.remove(digest)
        }
    }

    private suspend fun save(r: OrbTransferReceipt) = withContext(Dispatchers.IO) {
        val data = OrbJSON.stringify(r.fork() + mapOf("scope" to key, "stage" to r.stage.name,
            "state_revision" to r.version.revision, "run_generation" to r.version.generation))
        check(data != "{}")
        val temp = file.resolveSibling(file.name + ".tmp")
        java.io.FileOutputStream(temp).use { it.write(data.toByteArray()); it.fd.sync() }
        Files.move(temp.toPath(), file.toPath(), StandardCopyOption.ATOMIC_MOVE, StandardCopyOption.REPLACE_EXISTING)
        r
    }

    private suspend fun detail(id: String, request: TransferRequest): OrbDict =
        request(id, "", null).takeIf { it["id"] == id } ?: throw OrbError("Unexpected mission response.")

    private fun original(row: OrbDict) = (row["superseded_by_mission_id"] ?: "") == "" &&
        row["status"] is String && row["status"] !in setOf("acknowledged", "archived")

    /** Explicitly finish reviewing an obsolete attempt. No remote writes.
     * A stale screen cannot remove a newer receipt. */
    suspend fun dismiss(expected: OrbTransferReceipt, request: TransferRequest) {
        check(!expected.retry && busy.add(digest))
        try {
            check(load() == expected)
            detail(source, request)
            withContext(Dispatchers.IO) { check(file.delete()) }
        } finally {
            busy.remove(digest)
        }
    }

    /** Forget a fork request whose original conversation has since run again. Its reply was lost, and
     * Core only accepts the exact version it was saved for, so it can never finish. No remote writes.
     * Returns null when the request may still be live, else whether it had created a conversation. */
    suspend fun releaseAbandoned(expected: OrbTransferReceipt, request: TransferRequest): Boolean? {
        if (expected.stage != OrbTransferReceipt.Stage.Prepared || !busy.add(digest)) return null
        try {
            val row = detail(source, request)
            if (!original(row) || OrbTransferVersion.read(row).generation <= expected.version.generation) return null
            val created = try {
                val fork = detail(expected.id, request)
                fork["parent_mission_id"] == source && "fork-of:$source" in OrbJSON.strList(fork, "tags") && original(fork)
            } catch (e: OrbError) {
                if (e.status != 404) throw e
                false
            }
            if (load() != expected) return null
            withContext(Dispatchers.IO) { check(file.delete()) }
            return created
        } finally {
            busy.remove(digest)
        }
    }

    private suspend fun prepare(backend: String, model: String, request: TransferRequest): OrbTransferReceipt {
        val row = detail(source, request)
        if (!original(row)) throw OrbError("The original conversation changed. Reopen it before transferring.")
        val stage = if (OrbHarnessTransfer.sourceStopped(row)) OrbTransferReceipt.Stage.Prepared
            else OrbTransferReceipt.Stage.Stopping
        return save(OrbTransferReceipt(OrbTransferVersion.read(row), backend, model, UUID.randomUUID().toString(), stage,
            durableFork = row["placement_kind"] != "client" && row["origin"] != "client" &&
                (row["backend"] as? String)?.startsWith("cloud_") != true))
    }

    suspend fun transfer(
        backend: String, model: String, request: TransferRequest,
        preview: (OrbTransferReceipt) -> Unit
    ): OrbRow {
        if (!busy.add(digest)) throw OrbError("Transfer already in progress.")
        try {
            val prior = load()
            val same = prior?.backend == backend && prior.model == model
            if (prior != null && !same && prior.retry) throw OrbError("Resume the pending transfer to ${prior.backend} first.")
            if (prior != null && !prior.retry) throw OrbError("Review and dismiss the previous transfer first.")
            var receipt = prior ?: prepare(backend, model, request)
            preview(receipt)
            val id = receipt.id
            suspend fun changed(): Nothing {
                preview(save(receipt.copy(stage = OrbTransferReceipt.Stage.Changed)))
                detail(source, request)
                throw OrbError("The transfer changed. Review the original conversation before continuing.")
            }
            // Only Prepared may retry an unobserved fork with the same id.
            // A confirmed destination disappearing instead requires review.
            suspend fun destinationOrNull(): OrbDict? {
                val row = try { detail(id, request) } catch (e: OrbError) {
                    if (e.status == 404) return null
                    throw e
                }
                if (row["parent_mission_id"] != source || "fork-of:$source" !in OrbJSON.strList(row, "tags") ||
                    !original(row)) changed()
                return row
            }
            suspend fun post(suffix: String, body: OrbDict): OrbDict = try {
                request(source, suffix, body)
            } catch (e: OrbError) {
                // Older servers can ignore the version pair on operator
                // routes. A refusal must never dispatch a different request.
                if (e.status in setOf(400, 403, 404, 405, 422, 501))
                    preview(save(receipt.copy(stage = OrbTransferReceipt.Stage.Refused)))
                throw e
            }
            if (receipt.stage == OrbTransferReceipt.Stage.Stopping) {
                // A restart without the cancellation receipt cannot distinguish
                // our stop from a different run. Require a fresh decision.
                if (prior != null) changed()
                val stopped = try {
                    post("/transfer-stop", receipt.version.fences())
                } catch (e: OrbError) {
                    if (e.status == 409) changed()
                    throw e
                }
                if (stopped["ok"] != true || stopped["mission_id"] != source) changed()
                val committed = OrbTransferVersion.read(stopped)
                if (committed.revision <= receipt.version.revision ||
                    committed.generation != receipt.version.generation + 1) changed()
                receipt = save(receipt.copy(version = committed, stage = OrbTransferReceipt.Stage.WaitingForExit))
                preview(receipt)
            }
            if (receipt.stage == OrbTransferReceipt.Stage.WaitingForExit) {
                // A cancellation intent is not a terminal job observation.
                // Reopen this stage after process death without issuing another stop.
                for (attempt in 0..20) {
                    val row = detail(source, request)
                    if (!original(row) || OrbTransferVersion.read(row) != receipt.version) changed()
                    if (OrbHarnessTransfer.sourceStopped(row)) {
                        receipt = save(receipt.copy(stage = OrbTransferReceipt.Stage.Prepared))
                        preview(receipt)
                        break
                    }
                    delay(500)
                }
                if (receipt.stage == OrbTransferReceipt.Stage.WaitingForExit)
                    throw OrbError("Waiting for the original job to stop. Retry to check its status.")
            }
            if (receipt.stage == OrbTransferReceipt.Stage.Prepared) {
                // A lost fork response may have already created the destination.
                val existing = if (prior?.id == id) destinationOrNull() else null
                if (existing == null) {
                    if (prior?.id == id) {
                        val row = detail(source, request)
                        if (!original(row) || !OrbHarnessTransfer.sourceStopped(row) ||
                            OrbTransferVersion.read(row) != receipt.version) changed()
                    }
                    val result = post("/fork", receipt.fork())
                    if (result["id"] != id || result["forked_from"] != source)
                        throw OrbError("Fork not confirmed. Retry to check the destination.")
                }
                receipt = save(receipt.copy(stage = OrbTransferReceipt.Stage.Starting))
                preview(receipt)
            }

            var resumed: OrbDict? = null
            if (receipt.stage == OrbTransferReceipt.Stage.Archiving) {
                // A lost reply can also mean the archive already committed.
                // Replay that receipt even if the successor has since been edited.
                val row = detail(source, request)
                if (original(row)) {
                    if (OrbTransferVersion.read(row) != receipt.version || !OrbHarnessTransfer.sourceStopped(row)) changed()
                    // A worker can commit between this read and a destination check.
                    resumed = try {
                        post("/transfer-archive", receipt.archive() + ("poll_only" to true))
                    } catch (e: OrbError) {
                        val reason = OrbJSON.dict(OrbJSON.parse(e.body.orEmpty()))?.get("error")
                        val canRetry = (e.status == 409 && (reason == "transfer_not_submitted" || reason == "mission_running")) ||
                            (e.status == 503 && reason == "transfer_store_unavailable")
                        if (!canRetry) throw e
                        receipt = receipt.copy(stage = OrbTransferReceipt.Stage.Starting)
                        null
                    }
                } else if (row["status"] != "acknowledged" || row["superseded_by_mission_id"] != id) changed()
            }
            if (receipt.stage == OrbTransferReceipt.Stage.Starting) {
                for (attempt in 0..8) {
                    if (attempt > 0) delay(1000)
                    val target = destinationOrNull() ?: changed()
                    if (target["backend"] != receipt.expectedBackend ||
                        (receipt.expectedModel.isNotEmpty() && target["model_override"] != receipt.expectedModel)) changed()
                    val failed = setOf("failed", "cancelled", "canceled", "lost", "aborted", "interrupted")
                    // Match Core's terminal mission labels even for older imported rows.
                    val status = (target["status"] as? String)?.trim()?.lowercase()
                    if (status in failed || status in setOf("not_feasible", "error", "errored", "timed_out", "stopped") ||
                        OrbJSON.dict(target["remote_job"])?.get("node_state") in failed ||
                        OrbJSON.dict(target["execution"])?.get("state") in failed) {
                        preview(save(receipt.copy(stage = OrbTransferReceipt.Stage.Failed)))
                        throw OrbError("The destination failed to start. The original conversation was kept.")
                    }
                    // A plain Android fork has no prompt. Core makes it ready
                    // at awaiting_user. Copied transcript text is not activity.
                    if (target["status"] in setOf("awaiting_user", "completed") && OrbHarnessTransfer.sourceStopped(target)) {
                        receipt = save(receipt.copy(stage = OrbTransferReceipt.Stage.Archiving))
                        preview(receipt)
                        break
                    }
                }
                if (receipt.stage != OrbTransferReceipt.Stage.Archiving)
                    throw OrbError("Waiting for the destination to become ready. Retry to check startup.")
            }

            val expected = OrbTransferVersion(receipt.version.revision + 1, receipt.version.generation + 1)
            suspend fun submitArchive(): OrbDict {
                val body = receipt.archive()
                for (poll in 0..20) {
                    val result = if (poll == 0) resumed ?: post("/transfer-archive", body)
                        else post("/transfer-archive", body + ("poll_only" to true))
                    if (result["status"] != "pending") return result
                    if (result["ok"] != true || result["mission_id"] != source ||
                        result["successor_mission_id"] != id || poll == 20) break
                    val base = (result["retry_after_ms"] as? Number)?.toLong()?.coerceIn(500L, 5000L) ?: 750L
                    delay((base shl minOf(poll, 3)).coerceAtMost(5000L) + kotlin.random.Random.nextLong(200L))
                }
                throw OrbError("Waiting for archive confirmation. Check status again.")
            }
            val response = try {
                submitArchive()
            } catch (e: Exception) {
                val status = (e as? OrbError)?.status
                if (e is java.io.IOException || status in setOf(502, 503, 504) ||
                    (e is OrbError && status == null && (e.message.contains("timeout", true) || e.message.contains("timed out", true)))) {
                    val row = detail(source, request)
                    if (row["status"] != "acknowledged" || row["superseded_by_mission_id"] != id ||
                        OrbTransferVersion.read(row) != expected) throw e
                    row + mapOf("ok" to true, "mission_id" to source, "successor_mission_id" to id)
                } else {
                    if (e is OrbError && e.status == 409) {
                        val reason = OrbJSON.dict(OrbJSON.parse(e.body.orEmpty()))?.get("error")
                        if (reason != "mission_running") changed()
                        val row = detail(source, request)
                        if (!original(row) || !OrbHarnessTransfer.sourceStopped(row) ||
                            OrbTransferVersion.read(row) != receipt.version) changed()
                    }
                    throw e
                }
            }
            if (response["ok"] != true || response["mission_id"] != source || response["status"] != "acknowledged")
                throw OrbError("The archive was not confirmed. Retry to check it.")
            val next = destinationOrNull() ?: changed()
            if (response["successor_mission_id"] == id && response.containsKey("state_revision") &&
                response.containsKey("run_generation")) {
                if (OrbTransferVersion.read(response) != expected) changed()
            } else {
                val confirmed = detail(source, request)
                if (confirmed["status"] != "acknowledged" || confirmed["superseded_by_mission_id"] != id)
                    throw OrbError("The replacement is not confirmed. Refresh the original conversation.")
                if (OrbTransferVersion.read(confirmed) != expected) changed()
            }
            withContext(Dispatchers.IO) { file.delete() }
            return OrbRow(id, next)
        } finally {
            busy.remove(digest)
        }
    }
}

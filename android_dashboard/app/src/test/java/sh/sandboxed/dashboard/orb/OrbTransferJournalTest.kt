package sh.sandboxed.dashboard.orb

import kotlinx.coroutines.runBlocking
import org.junit.Assert.*
import org.junit.Rule
import org.junit.Test
import org.junit.rules.TemporaryFolder

class OrbTransferJournalTest {
    @get:Rule val temp = TemporaryFolder()
    private fun open(account: String = "user") = OrbTransferJournal(temp.root, account, "source")
    private val version = OrbTransferVersion(9007199254740993L, 9007199254740995L)
    private var current = version
    private var committed = false
    private var started = "awaiting_user"
    private var target: String? = null
    private val requests = mutableListOf<String>()
    private val archives = mutableListOf<OrbDict>()
    private val forks = mutableListOf<OrbDict>()
    private val previews = mutableListOf<OrbTransferReceipt.Stage>()

    private fun expectedArchive(id: String) = mapOf(
        "durable" to true,
        "expected_state_revision" to version.revision, "expected_run_generation" to version.generation,
        "successor_mission_id" to id, "status" to "acknowledged",
        "expected_successor_backend" to "codex", "expected_successor_model" to "model"
    )

    private fun source() = mapOf("id" to "source", "status" to if (committed) "acknowledged" else "paused",
        "superseded_by_mission_id" to if (committed) target else "",
        "state_revision" to current.revision, "run_generation" to current.generation)

    private val core: TransferRequest = { id, suffix, body ->
        requests.add(id + suffix)
        when {
            id == "source" && suffix == "" -> source()
            id == "source" && suffix == "/fork" -> {
                forks.add(body!!)
                target = body["id"] as String
                mapOf("forked_from" to "source", "id" to target)
            }
            id == target && suffix == "" -> mapOf("id" to id, "parent_mission_id" to "source",
                "backend" to "codex", "model_override" to "model",
                "tags" to listOf("fork-of:source"), "status" to started, "superseded_by_mission_id" to "")
            suffix == "" -> throw OrbError("missing", 404)
            id == "source" && suffix == "/transfer-archive" -> {
                if (body?.get("poll_only") == true && !committed)
                    throw OrbError("missing", 409, """{"error":"transfer_not_submitted"}""")
                archives.add(body!!)
                assertEquals(expectedArchive(target!!), body)
                committed = true
                current = version.copy(revision = version.revision + 1, generation = version.generation + 1)
                mapOf("ok" to true, "mission_id" to id, "status" to "acknowledged")
            }
            else -> error("unexpected write: $suffix")
        }
    }

    private suspend fun send(request: TransferRequest = core) =
        open().transfer("codex", "model", request) { previews.add(it.stage) }

    /** The fork reply was lost, then the original conversation kept running (mission cb59518a). */
    @Test fun aTransferTheOriginalOutlivedNoLongerBlocksTheNextOne() = runBlocking {
        for (forkExists in listOf(true, false)) {
            target = null
            current = version
            val lost: TransferRequest = { id, suffix, body ->
                if (suffix == "/fork") { if (forkExists) core(id, suffix, body); throw OrbError("timeout") }
                core(id, suffix, body)
            }
            assertTrue(runCatching { send(lost) }.isFailure)
            val saved = open().load()!!
            assertEquals(OrbTransferReceipt.Stage.Prepared, saved.stage)
            // Same run: the retry can still finish it.
            assertNull(open().releaseAbandoned(saved, core))
            // Offline: nothing is forgotten.
            current = version.copy(revision = version.revision + 79, generation = version.generation + 39)
            assertTrue(runCatching { open().releaseAbandoned(saved) { _, _, _ -> throw OrbError("offline") } }.isFailure)
            assertEquals(saved, open().load())
            assertEquals(forkExists, open().releaseAbandoned(saved, core))
            assertNull(open().load())
        }
        assertTrue(archives.isEmpty())
    }

    @Test fun runningSourceUsesInitialFenceAndArchivesOnlyTheCommittedStopVersion() = runBlocking {
        var running = true
        val initial = OrbTransferVersion(8, version.generation - 1)
        val result = send { id, suffix, body ->
            when {
                suffix == "/transfer-stop" -> {
                    assertEquals(initial.fences(), body)
                    running = false
                    mapOf("ok" to true, "mission_id" to "source", "state_revision" to version.revision,
                        "run_generation" to version.generation)
                }
                running -> source() + mapOf("status" to "active", "state_revision" to 8, "run_generation" to initial.generation)
                else -> core(id, suffix, body)
            }
        }
        assertEquals(target, result.id)
        assertEquals(expectedArchive(result.id), archives.single())
    }

    @Test fun staleLostOrLegacyStopCannotCancelAReplacementOrFork() = runBlocking {
        for (failure in listOf("stale", "lost", "legacy", "replaced")) {
            var cancellations = 0
            val request: TransferRequest = { id, suffix, body ->
                when {
                    suffix == "/transfer-stop" -> {
                        assertEquals(version.fences(), body)
                        cancellations++
                        when (failure) {
                            "stale" -> throw OrbError("changed", 409)
                            "lost" -> throw OrbError("timeout")
                            "legacy" -> mapOf("ok" to true, "mission_id" to "source")
                            else -> mapOf("ok" to true, "mission_id" to "source", "state_revision" to 4, "run_generation" to 2)
                        }
                    }
                    id == "source" && body == null -> source() + ("status" to "active")
                    else -> error("unexpected write")
                }
            }
            repeat(2) { assertTrue(runCatching { send(request) }.exceptionOrNull() is OrbError) }
            assertEquals(1, cancellations)
            assertEquals(OrbTransferReceipt.Stage.Changed, open().load()?.stage)
            open().dismiss(open().load()!!, request)
        }
    }

    @Test fun unavailableTransferEndpointsNeverDowngradeToOperatorRoutes() = runBlocking {
        for (endpoint in listOf("/transfer-stop", "/transfer-archive")) {
            val writes = mutableListOf<String>()
            val legacy: TransferRequest = { id, suffix, body ->
                if (body != null) writes.add(suffix)
                when {
                    suffix == endpoint -> throw OrbError("unsupported route", 404)
                    endpoint == "/transfer-stop" && suffix == "" -> source() + ("status" to "active")
                    else -> core(id, suffix, body)
                }
            }
            repeat(2) { assertTrue(runCatching { send(legacy) }.exceptionOrNull() is OrbError) }
            if (endpoint == "/transfer-stop") {
                assertEquals(listOf(endpoint), writes)
                open().dismiss(open().load()!!, legacy)
            } else {
                assertEquals(listOf("/fork", endpoint), writes)
                assertEquals(OrbTransferReceipt.Stage.Refused, open().load()?.stage)
                open().dismiss(open().load()!!, legacy)
            }
            assertFalse(committed)
        }
    }

    @Test fun interruptedJobExitPollReopensAtCommittedVersionWithoutAnotherStop() = runBlocking {
        var stops = 0
        val request: TransferRequest = { id, suffix, body ->
            when {
                suffix == "/transfer-stop" -> {
                    stops++
                    mapOf("ok" to true, "mission_id" to id, "state_revision" to version.revision,
                        "run_generation" to version.generation)
                }
                stops == 0 -> source() + mapOf("status" to "active", "state_revision" to 1,
                    "run_generation" to version.generation - 1)
                else -> throw OrbError("lost detail")
            }
        }
        assertTrue(runCatching { send(request) }.isFailure)
        assertEquals(OrbTransferReceipt.Stage.WaitingForExit, open().load()?.stage)
        assertEquals(version, open().load()?.version)
        var waiting = true
        send { id, suffix, body ->
            val row = core(id, suffix, body)
            if (waiting) {
                assertEquals("source", id)
                assertEquals("", suffix)
                waiting = false
                row + ("remote_job" to mapOf("node_state" to "cancel_requested"))
            } else row
        }
        assertEquals(1, stops)
        assertEquals(1, forks.size)
        assertTrue(committed)
    }

    @Test fun wrongArchiveGenerationCannotRedirectEvenWithAnAcknowledgedLink() = runBlocking {
        val result = runCatching { send { id, suffix, body ->
            val row = core(id, suffix, body)
            if (committed && id == "source" && suffix == "") row + ("run_generation" to version.generation)
            else row
        } }
        assertTrue(result.exceptionOrNull() is OrbError)
        assertEquals(OrbTransferReceipt.Stage.Changed, open().load()?.stage)
    }

    @Test fun rejectedForkRemainsReviewableWithoutSendingAgain() = runBlocking {
        var attempts = 0
        repeat(2) {
            assertTrue(runCatching { send { id, suffix, body ->
                if (suffix == "/fork") {
                    attempts++
                    throw OrbError("not allowed", 403)
                }
                core(id, suffix, body)
            } }.exceptionOrNull() is OrbError)
        }
        assertEquals(1, attempts)
        val refused = open().load()!!
        assertEquals(OrbTransferReceipt.Stage.Refused, refused.stage)
        open().dismiss(refused, core)
        assertNull(open().load())
        assertFalse(committed)
    }

    @Test fun cancellationIntentsAndUnknownJobStatesDoNotProveExit() {
        for (state in listOf("cancel_requested", "submitting", "uncertain", "launching", "running", "queued", null))
            assertFalse(OrbHarnessTransfer.sourceStopped(source() + ("remote_job" to mapOf("node_state" to state))))
        for (state in listOf("queued", "starting", "running", "stopping", "cancelling", null))
            assertFalse(OrbHarnessTransfer.sourceStopped(source() + ("execution" to mapOf("state" to state))))
        assertTrue(OrbHarnessTransfer.sourceStopped(source() + ("remote_job" to mapOf("node_state" to "cancelled"))))
    }

    @Test fun timeoutAfterCommitReconcilesWithoutAnotherWrite() = runBlocking {
        val result = send { id, suffix, body ->
            val response = core(id, suffix, body)
            if (suffix == "/transfer-archive") throw java.net.SocketTimeoutException("timeout")
            response
        }
        assertEquals(target, result.id)
        assertEquals(1, forks.size)
        assertEquals(1, archives.size)
        assertNull(open().load())
    }

    @Test fun retryAfterWorkerFailureRechecksTargetAndReusesFork() = runBlocking {
        val refused = OrbError("busy", 409, """{"error":"mission_running"}""")
        assertTrue(runCatching { send { id, suffix, body ->
            if (suffix == "/transfer-archive") throw refused
            core(id, suffix, body)
        } }.isFailure)
        val result = send { id, suffix, body ->
            if (suffix == "/transfer-archive" && body?.get("poll_only") == true) throw refused
            core(id, suffix, body)
        }
        assertEquals(target, result.id)
        assertEquals(1, forks.size)
        assertEquals(1, archives.size)
    }

    @Test fun pendingArchivePollsOnlyTheOriginalReceipt() = runBlocking {
        var pending: OrbDict? = null
        val result = send { id, suffix, body ->
            if (suffix == "/transfer-archive" && pending == null) {
                pending = body
                mapOf("ok" to true, "mission_id" to id, "successor_mission_id" to target, "status" to "pending")
            } else if (suffix == "/transfer-archive") {
                assertEquals(true, body?.get("poll_only"))
                core(id, suffix, body!! - "poll_only")
            } else core(id, suffix, body)
        }
        assertEquals(target, result.id)
        assertEquals(1, forks.size)
        assertEquals(pending, archives.single())
    }

    @Test fun exactStoppedVersionSurvivesProcessRestartAndLostCommit() = runBlocking {
        val lost = runCatching { send { id, suffix, body ->
            if (committed && id == "source" && suffix == "") throw OrbError("offline")
            val response = core(id, suffix, body)
            if (suffix == "/transfer-archive") throw OrbError("timeout")
            response
        } }
        assertTrue(lost.exceptionOrNull() is OrbError)
        assertTrue(committed)
        assertEquals(OrbTransferReceipt.Stage.Archiving, open().load()?.stage)
        assertNull(open("other").load())
        assertEquals(version, open().load()?.version)
        assertEquals(target, send().id)
        assertEquals(1, forks.size)
        assertEquals(listOf(expectedArchive(target!!), expectedArchive(target!!)), archives)
        assertNull(open().load())
    }

    @Test fun lostForkResponseFindsOneExactDestination() = runBlocking {
        assertTrue(runCatching { send { id, suffix, body ->
            val response = core(id, suffix, body)
            if (suffix == "/fork") throw OrbError("timeout")
            response
        } }.isFailure)
        assertFalse(committed)
        assertEquals(target, send().id)
        assertEquals(1, forks.size)
        assertEquals(forks.single()["id"], forks.single()["idempotency_key"])
        assertEquals(version.fences(), forks.single()["archive_after_fork"])
        assertTrue(OrbTransferReceipt.Stage.Starting in previews)
    }

    @Test fun unobservedForkRetryUsesTheSameBodyAndNeverStopsAgain() = runBlocking {
        var first: OrbDict? = null
        assertTrue(runCatching { send { id, suffix, body ->
            if (suffix == "/fork") { first = body; throw OrbError("timeout") }
            core(id, suffix, body)
        } }.isFailure)
        send()
        assertEquals(first, forks.single())
    }

    @Test fun staleConflictRefetchesAndCannotStopOrRedirectTheReplacement() = runBlocking {
        val result = runCatching { send { id, suffix, body ->
            if (suffix == "/transfer-archive") {
                current = version.copy(generation = version.generation + 1)
                throw OrbError("changed", 409, """{"error":"transfer_source_changed"}""")
            }
            core(id, suffix, body)
        } }
        assertTrue(result.exceptionOrNull() is OrbError)
        assertEquals("source", requests.last())
        assertEquals(OrbTransferReceipt.Stage.Changed, open().load()?.stage)
        val count = requests.size
        assertTrue(runCatching { send() }.isFailure)
        assertTrue(runCatching { open().transfer("another", "", core) {} }.isFailure)
        assertEquals(count, requests.size)
        val obsolete = open().load()!!
        open().dismiss(obsolete, core)
        assertNull(open().load())
        assertEquals(count + 1, requests.size)
        assertEquals("source", requests.last())
        assertFalse(committed)
    }

    @Test fun sameVersionButActiveSourceCannotBeStoppedByARecovery() = runBlocking {
        assertTrue(runCatching { send { id, suffix, body ->
            if (suffix == "/fork") throw OrbError("timeout")
            core(id, suffix, body)
        } }.isFailure)
        assertTrue(runCatching { send { id, suffix, body ->
            if (id == "source" && suffix == "") source() + ("status" to "active")
            else core(id, suffix, body)
        } }.exceptionOrNull() is OrbError)
        assertEquals(OrbTransferReceipt.Stage.Changed, open().load()?.stage)
        assertTrue(forks.isEmpty())
        assertTrue(archives.isEmpty())
    }

    @Test fun reawakenedSourceCannotAuthorizeAnUnfencedStop() = runBlocking {
        val result = runCatching { send { id, suffix, body ->
            if (suffix == "/transfer-archive") {
                current = current.copy(generation = current.generation + 1)
                throw OrbError("busy", 409, """{"error":"mission_running"}""")
            }
            core(id, suffix, body)
        } }
        assertTrue(result.exceptionOrNull() is OrbError)
        assertEquals(OrbTransferReceipt.Stage.Changed, open().load()?.stage)
        assertFalse(requests.any { it.endsWith("/transfer-stop") })
        assertFalse(committed)
    }

    @Test fun missingOrImpreciseVersionCannotAuthorizeAnyWrites() = runBlocking {
        for (invalid in listOf(null, "4", -1, 1.0, true)) {
            for (field in listOf("state_revision", "run_generation")) {
                val outcome = runCatching { send { id, suffix, body ->
                    assertNull(body)
                    core(id, suffix, body) + (field to invalid)
                } }
                assertTrue(outcome.exceptionOrNull() is OrbError)
            }
        }
        assertNull(open().load())
    }

    @Test fun failedStartupDoesNotArchiveOrDuplicateTheFork() = runBlocking {
        started = "failed"
        repeat(2) { assertTrue(runCatching { send() }.exceptionOrNull() is OrbError) }
        assertEquals(1, forks.size)
        assertTrue(archives.isEmpty())
        assertEquals(OrbTransferReceipt.Stage.Failed, open().load()?.stage)
    }

    @Test fun successWithoutAnObservedLinkNeverNavigates() = runBlocking {
        assertTrue(runCatching { send { id, suffix, body ->
            if (suffix == "/transfer-archive") mapOf("ok" to true, "mission_id" to "source", "status" to "acknowledged")
            else core(id, suffix, body)
        } }.exceptionOrNull() is OrbError)
        assertEquals(OrbTransferReceipt.Stage.Archiving, open().load()?.stage)
    }

    @Test fun neverArchivesAChildWithDifferentSettingsEvenAfterALostFork() = runBlocking {
        for (replacement in listOf("backend" to "antigravity", "model_override" to "other",
                "backend" to null, "model_override" to null)) {
            val count = forks.size
            if (replacement.first == "backend") {
                assertTrue(runCatching { send { id, suffix, body ->
                    val row = core(id, suffix, body)
                    if (suffix == "/fork") throw OrbError("timeout")
                    row
                } }.isFailure)
            }
            val attempt = runCatching { send { id, suffix, body ->
                val row = core(id, suffix, body)
                if (id == target) row + replacement else row
            } }
            assertTrue(attempt.exceptionOrNull() is OrbError)
            assertFalse(committed)
            assertEquals(count + 1, forks.size)
            assertTrue(archives.isEmpty())
            assertEquals(OrbTransferReceipt.Stage.Changed, open().load()?.stage)
            open().dismiss(open().load()!!, core)
        }
    }

    @Test fun changedTargetAfterUncommittedArchiveCannotBeAcceptedFromDisk() = runBlocking {
        assertTrue(runCatching { send { id, suffix, body ->
            if (suffix == "/transfer-archive") throw OrbError("offline")
            core(id, suffix, body)
        } }.isFailure)
        assertEquals(OrbTransferReceipt.Stage.Archiving, open().load()?.stage)
        val attempt = runCatching { send { id, suffix, body ->
            val row = core(id, suffix, body)
            if (id == target) row + ("model_override" to "changed") else row
        } }
        assertTrue(attempt.exceptionOrNull() is OrbError)
        assertEquals(OrbTransferReceipt.Stage.Changed, open().load()?.stage)
        assertTrue(archives.isEmpty())
        assertFalse(committed)
    }

    @Test fun aLaterSettingsEditDoesNotInvalidateAnAlreadyCommittedTransfer() = runBlocking {
        assertTrue(runCatching { send { id, suffix, body ->
            val row = core(id, suffix, body)
            if (suffix == "/transfer-archive") throw OrbError("lost reply")
            row
        } }.isFailure)
        assertTrue(committed)
        val child = send { id, suffix, body ->
            val row = core(id, suffix, body)
            if (id == target) row + ("model_override" to "new") else row
        }
        assertEquals(target, child.id)
        assertEquals("new", child.raw["model_override"])
        assertEquals(1, forks.size)
        assertEquals(listOf(expectedArchive(target!!), expectedArchive(target!!)), archives)
        assertNull(open().load())
    }

    @Test fun acceptsCoreBackendAndModelNormalization() = runBlocking {
        val child = open().transfer(" CoDeX ", " model ", core) {}
        assertEquals(target, child.id)
        assertTrue(committed)
    }

    @Test fun serverSideSuccessorConflictRequiresReviewAndNeverRetriesOrStopsAutomatically() = runBlocking {
        var attempts = 0
        val request: TransferRequest = { id, suffix, body ->
            if (suffix == "/transfer-archive") {
                attempts++
                assertEquals(expectedArchive(target!!) - "expected_successor_model", body)
                throw OrbError("changed", 409, """{"error":"successor_changed"}""")
            }
            core(id, suffix, body)
        }
        repeat(2) {
            assertTrue(runCatching { open().transfer("codex", " ", request) {} }.exceptionOrNull() is OrbError)
        }
        assertEquals(1, attempts)
        assertFalse(committed)
        assertFalse(requests.any { it.endsWith("/transfer-stop") })
        val obsolete = open().load()!!
        assertEquals(OrbTransferReceipt.Stage.Changed, obsolete.stage)
        open().dismiss(obsolete, core)
        assertNull(open().load())
    }

    @Test fun omittedSupersessionOnBothRowsMeansNoReplacement() = runBlocking {
        val result = send { id, suffix, body ->
            val row = core(id, suffix, body)
            if (suffix == "" && row["superseded_by_mission_id"] == "") row - "superseded_by_mission_id" else row
        }
        assertEquals(target, result.id)
    }

    @Test fun nullSupersessionSupportsUncommittedArchiveRecovery() = runBlocking {
        var loseFirst = true
        val request: TransferRequest = { id, suffix, body ->
            if (suffix == "/transfer-archive" && loseFirst) {
                loseFirst = false
                throw OrbError("offline")
            }
            val row = core(id, suffix, body)
            if (suffix == "" && row["superseded_by_mission_id"] == "") row + ("superseded_by_mission_id" to null)
            else row
        }
        assertTrue(runCatching { send(request) }.isFailure)
        assertEquals(OrbTransferReceipt.Stage.Archiving, open().load()?.stage)
        assertEquals(target, send(request).id)
        assertEquals(1, forks.size)
    }

    @Test fun malformedOrRealSuccessorNeverMeansOriginal() = runBlocking {
        for (link in listOf(0, false, " ", "successor")) {
            assertTrue(runCatching { send { id, suffix, body ->
                core(id, suffix, body) + ("superseded_by_mission_id" to link)
            } }.isFailure)
            assertNull(open().load())
        }
        assertTrue(forks.isEmpty())
    }

    @Test fun deletedConfirmedForkRequiresReviewAndCannotBeRecreatedByRetry() = runBlocking {
        suspend fun fail(status: Int) = runCatching { send { id, suffix, body ->
            if (id == target) throw OrbError("unavailable", status)
            core(id, suffix, body)
        } }.isFailure
        assertTrue(fail(503))
        assertEquals(OrbTransferReceipt.Stage.Starting, open().load()?.stage)
        assertTrue(fail(404))
        val receipt = open().load()!!
        assertEquals(OrbTransferReceipt.Stage.Changed, receipt.stage)
        assertTrue(runCatching { send() }.isFailure)
        open().dismiss(receipt, core)
        assertNull(open().load())
        assertEquals(1, forks.size)
        assertTrue(archives.isEmpty())
    }

    @Test fun deletionAfterArchiveCannotRedirectOrCauseAnotherArchive() = runBlocking {
        assertTrue(runCatching { send { id, suffix, body ->
            if (committed && id == target) throw OrbError("removed", 404)
            core(id, suffix, body)
        } }.isFailure)
        assertTrue(committed)
        assertEquals(OrbTransferReceipt.Stage.Changed, open().load()?.stage)
        assertTrue(runCatching { send() }.isFailure)
        assertEquals(1, archives.size)
    }

    @Test fun failedOrLostJobOverridesReadyMission() = runBlocking {
        for (row in listOf("remote_job" to mapOf("node_state" to "lost"),
                "remote_job" to mapOf("node_state" to "aborted"), "execution" to mapOf("state" to "failed"))) {
            assertTrue(runCatching { send { id, suffix, body ->
                val result = core(id, suffix, body)
                if (id == target) result + row else result
            } }.isFailure)
            val receipt = open().load()!!
            assertEquals(OrbTransferReceipt.Stage.Failed, receipt.stage)
            open().dismiss(receipt, core)
        }
        assertTrue(archives.isEmpty())
    }

    @Test fun explicitReviewQuarantinesOnlyTheSameUnreadableReceipt() = runBlocking {
        started = "failed"
        assertTrue(runCatching { send() }.isFailure)
        val file = temp.root.listFiles()!!.single()
        val valid = file.readBytes()
        file.writeText("{")
        val error = runCatching { open().load() }.exceptionOrNull() as OrbTransferJournal.Corrupt
        val before = requests.toList()
        assertTrue(runCatching { send() }.exceptionOrNull() is OrbTransferJournal.Corrupt)
        file.writeText("[]")
        assertTrue(runCatching { open().setAside(error) }.isFailure)
        assertEquals("[]", file.readText())
        file.writeBytes(valid)
        assertTrue(runCatching { open().setAside(error) }.isFailure)
        assertEquals(OrbTransferReceipt.Stage.Failed, open().load()?.stage)
        file.writeText("{")
        open().setAside(error)
        assertNull(open().load())
        assertEquals("{", temp.root.listFiles()!!.single().readText())
        assertEquals(before, requests)
    }
    @Test fun remoteJobFailureOverridesCopiedCompletedHistory() = runBlocking {
        for (state in listOf("failed", "cancelled", "lost", "aborted")) {
            for (status in listOf("completed", "awaiting_user")) {
                assertTrue(runCatching { send { id, suffix, body ->
                    val row = core(id, suffix, body)
                    if (id == target) row + mapOf(
                        "status" to status, "remote_job" to mapOf("node_state" to state, "phase" to "finished"),
                        "history" to listOf(mapOf("role" to "assistant", "content" to "Previous output"))
                    ) else row
                } }.isFailure)
                val r = open().load()!!
                assertEquals(OrbTransferReceipt.Stage.Failed, r.stage)
                open().dismiss(r, core)
            }
        }
        assertEquals(8, forks.size)
        assertTrue(archives.isEmpty())
    }

    @Test fun preparedForbiddenRetryCannotRecreateDestination() = runBlocking {
        assertTrue(runCatching { send { id, suffix, body ->
            val row = core(id, suffix, body)
            if (suffix == "/fork") throw java.io.IOException()
            row
        } }.isFailure)
        assertTrue(runCatching { send { id, suffix, body ->
            if (id == target) throw OrbError("owner_required", 403)
            core(id, suffix, body)
        } }.isFailure)
        assertEquals(OrbTransferReceipt.Stage.Prepared, open().load()?.stage)
        assertEquals(1, forks.size)
        assertTrue(archives.isEmpty())
        assertEquals(target, send().id)
        assertEquals(1, forks.size)
    }

    @Test fun terminalErrorLabelsAreReviewableWithoutPolling() = runBlocking {
        for (status in listOf("timed_out", "error", "errored", "stopped", " Error ")) {
            var polls = 0
            assertTrue(runCatching { send { id, suffix, body ->
                val row = core(id, suffix, body)
                if (id == target) {
                    if (++polls > 1) throw java.io.IOException("unexpected repoll")
                    row + ("status" to status)
                } else row
            } }.isFailure)
            val r = open().load()!!
            assertEquals(status, OrbTransferReceipt.Stage.Failed, r.stage)
            open().dismiss(r, core)
        }
        assertTrue(archives.isEmpty())
    }
}

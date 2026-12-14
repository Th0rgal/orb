package sh.sandboxed.dashboard.orb

import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

class OrbKernelTest {
    @Test
    fun snapshotPriorityMatchesSharedFixtures() {
        val cases = OrbJSON.dictList(OrbSpec.dict("fixtures/snapshot-admission.json")["scalars"])
        assertEquals(64, cases.size)
        for (c in cases) {
            val result = OrbKernel.orbSnapshotAdmitted(
                (c["generation"] as Number).toInt(),
                (c["revision"] as Number).toInt(),
                (c["updated"] as Number).toInt()
            )
            assertEquals(c.toString(), if (c["admitted"] as Boolean) 1L else 0L, result)
        }
        // Values that truncate to 2 or 0 must never become valid observations.
        for (bad in listOf(258, -256)) {
            assertEquals(0L, OrbKernel.orbSnapshotAdmitted(bad, 0, 0))
            assertEquals(0L, OrbKernel.orbSnapshotAdmitted(2, bad, 0))
            assertEquals(0L, OrbKernel.orbSnapshotAdmitted(2, 0, bad))
        }
    }

    @Test
    fun measurementsMatchSharedLeanFixtures() {
        val cases = OrbJSON.dictList(OrbSpec.dict("fixtures/answer-measurement.json")["cases"])
        assertTrue(cases.isNotEmpty())
        for (c in cases) {
            val t = (c["tags"] as List<*>).map { (it as Number).toInt() }
            val w = (c["words"] as List<*>).map { (it as String).toULong().toLong() }
            val result = OrbKernel.orbMeasureAnswerStep(
                t[0], t[1], t[2], t[3], w[0], w[1], w[2], w[3], w[4], w[5], w[6], w[7], w[8]
            )
            assertEquals(c["name"] as String, (c["code"] as Number).toLong(), result)
        }
        for (index in 0..3) {
            val t = intArrayOf(1, 0, 0, 15)
            t[index] += 256
            assertEquals(255L, OrbKernel.orbMeasureAnswerStep(
                t[0], t[1], t[2], t[3], 1, 0, 1, 1, 1, 1, 0, 1, 1
            ))
        }
    }

    @Test
    fun sendsMatchSharedLeanFixtures() {
        val cases = OrbJSON.dictList(OrbSpec.dict("fixtures/send-reconciliation.json")["cases"])
        assertTrue(cases.isNotEmpty())
        for (c in cases) {
            val t = (c["tags"] as List<*>).map { (it as Number).toInt() }
            val w = (c["words"] as List<*>).map { (it as String).toULong().toLong() }
            val result = OrbKernel.orbSendReconcileStep(t[0], t[1], t[2], t[3], t[4], t[5], w[0], w[1])
            assertEquals(c["name"] as String, (c["code"] as Number).toInt(), result)
        }
        assertEquals(255, OrbKernel.orbSendReconcileStep(1, 0, 1, 1, 257, 1, 0, 0))
        assertEquals(255, OrbKernel.orbSendReconcileStep(1, -1, 1, 1, 1, 1, 0, 0))
    }

    @Test
    fun recoveryMatchesSharedLeanFixtures() {
        val cases = OrbJSON.dictList(OrbSpec.dict("fixtures/answer-recovery.json")["cases"])
        assertTrue(cases.isNotEmpty())
        for (c in cases) {
            val tags = (c["tags"] as List<*>).map { (it as Number).toInt() }
            val w = (c["words"] as List<*>).map { (it as String).toULong().toLong() }
            val result = OrbKernel.orbRecoverAnswerStep(
                tags[0], tags[1], tags[2], tags[3],
                w[0], w[1], w[2], w[3], w[4], w[5], w[6], w[7]
            )
            assertEquals(c["name"] as String, (c["code"] as Number).toInt(), result)
        }
        // Casts must not let malformed versions or flags alias valid values.
        assertEquals(0, OrbKernel.orbRecoverAnswerStep(257, 1, 1, 0, 84, 84, 94, 94, 93, 2, 93, 2))
        assertEquals(0, OrbKernel.orbRecoverAnswerStep(1, 1, 1, -1, 84, 84, 94, 94, 93, 2, 93, 2))
    }

    @Test
    fun nativeJniLoadedAndSteppersMatchFixtures() {
        assertTrue("OrbKernel JNI library should load on JVM", OrbKernel.nativeLoaded)
        assertEquals("now", OrbKernel.relativeTimeString(0))
        assertEquals("now", OrbKernel.relativeTimeString(44))
        assertEquals("1m", OrbKernel.relativeTimeString(45))
        assertEquals("2h", OrbKernel.relativeTimeString(7200))
        assertEquals("3d", OrbKernel.relativeTimeString(259200))
        assertEquals("2w", OrbKernel.relativeTimeString(1209600))

        assertNull(OrbKernel.usageLimitBadge("allowed", "five_hour", true, 50, false, 0))
        val warn = OrbKernel.usageLimitBadge("allowed_warning", "five_hour", true, 84, false, 0)
        assertEquals(UsageLimitStatus("warning", "Approaching limit · 5h 84%"), warn)
        val rej = OrbKernel.usageLimitBadge("rejected", "five_hour", false, 0, true, 1800)
        assertEquals(UsageLimitStatus("error", "Limit reached · resets in 30m"), rej)

        val wf = OrbKernel.workfoldStep(2, false, true, true, true, false)
        assertTrue(wf.foldItem)
        val tsRaw = OrbKernel.orbTurnSummaryStep(2, 1, 0, 1)
        assertEquals(0x2000102L, tsRaw)

        assertTrue(OrbKernel.gfmPipeRowAdmitted(0, 12, 12, 3, 3, false))
        assertTrue(OrbKernel.richTagAdmitted(0, 24, 5, 14, 24, 1))
        assertEquals(1.toByte(), OrbKernel.leansysSseFrameScan(0, 60, 64, 1, 10, 10))
        val patchRaw = OrbKernel.orbTranscriptPatchStep(10, 10, 1, 128)
        assertEquals(128L, patchRaw and 0xFFFF_FFFFL)
        assertEquals(11L, (patchRaw ushr 32) and 0xFFFF_FFFFL)
    }

    @Test
    fun negativeRowOffsetIsRejected() {
        assertFalse(OrbKernel.gfmPipeRowAdmitted(-1, 12, 12, 3, 3))
        assertFalse(OrbKernel.gfmPipeRowAdmitted(4, 12, 12, 3, 3))
    }

    @Test
    fun tablesAreCappedAt64Columns() {
        assertTrue(OrbKernel.gfmPipeRowAdmitted(0, 200, 200, 64, 64))
        assertFalse(OrbKernel.gfmPipeRowAdmitted(0, 200, 200, 65, 65))
        fun wide(n: Int) = (0 until n).joinToString(" | ") { "c$it" }
        val src65 = "${wide(65)}\n${wide(65)}"
        assertEquals(src65, OrbPipeTables.normalize(src65))
        assertTrue(OrbPipeTables.normalize("${wide(64)}\n${wide(64)}").contains("| --- |"))
    }

    @Test
    fun tagKind4IsRejected() {
        assertTrue(OrbKernel.richTagAdmitted(0, 24, 5, 14, 24, 3))
        assertFalse(OrbKernel.richTagAdmitted(0, 24, 5, 14, 24, 4))
    }

    @Test
    fun utilizationOver100HidesThePercentage() {
        assertEquals(
            UsageLimitStatus("warning", "Approaching limit · 5h"),
            OrbKernel.usageLimitBadge("allowed_warning", "five_hour", true, 150, false, 0)
        )
        assertEquals(
            UsageLimitStatus("warning", "Approaching limit · 5h 100%"),
            OrbKernel.usageLimitBadge("allowed_warning", "five_hour", true, 100, false, 0)
        )
    }

    @Test
    fun wrappingDeltaSaturates() {
        val raw = OrbKernel.orbTranscriptPatchStep(0xFFFF_FFF0.toInt(), 7, 0, 0x20)
        assertEquals(0xFFFF_FFFFL, raw and 0xFFFF_FFFFL)
        assertEquals(8L, (raw ushr 32) and 0xFFFF_FFFFL)
    }

    @Test
    fun unknownEventKindLeavesStateUnchanged() {
        val raw = OrbKernel.orbTranscriptPatchStep(42, 9, 3, 100)
        assertEquals(42L, raw and 0xFFFF_FFFFL)
        assertEquals(9L, (raw ushr 32) and 0xFFFF_FFFFL)
    }

    @Test
    fun wave7DomainGatesAndSteppersMatchLeanSpec() {
        // Scroll policy
        assertEquals(3817L, OrbKernel.orbScrollMaxTop(4442, 625))
        assertEquals(101L, OrbKernel.orbScrollGap(4442, 625, 3716))
        assertEquals(0, OrbKernel.orbScrollShowsJump(0, 4442, 625, 3716, 160))
        assertEquals(1, OrbKernel.orbScrollShowsJump(0, 4442, 625, 2116, 160))
        assertEquals(1, OrbKernel.orbScrollUserStep(4442, 625, 3796, 40))

        // Stream coalescer, fence, commit, and token cost
        assertEquals(10L, OrbKernel.orbStreamCoalescerStep(1, 10, 0, 0))
        assertEquals(1L, OrbKernel.orbStreamCoalescerStep(1, 10, 4, 0) ushr 63)
        assertEquals(1 to 3, OrbKernel.streamFenceStep(1, 3, 2, 3))
        assertEquals(0 to 0, OrbKernel.streamFenceStep(1, 3, 1, 3))
        val commitInFence = OrbKernel.streamCommitStep(false, 1, 3, true, false, 0, 0, 5, 2)
        assertFalse(commitInFence.commits)
        assertEquals(2, commitInFence.commit)
        assertEquals(152L, OrbKernel.streamTokenCostStep(100, 40, 12))

        // Mission state classification & flags
        assertEquals(0, OrbKernel.missionSortRank(11))
        assertEquals(1, OrbKernel.missionSortRank(16))
        assertEquals(2, OrbKernel.missionSortRank(17))
        assertEquals(9, OrbKernel.missionSortRank(99))
        assertEquals(0, OrbKernel.missionInboxSection(0))
        assertEquals(1, OrbKernel.missionInboxSection(11))
        assertEquals(2, OrbKernel.missionInboxSection(22))
        assertEquals(3, OrbKernel.missionInboxSection(23))
        assertEquals(66, OrbKernel.missionFlags(25) and 66)

        // Connection issue triage
        val okConn = OrbKernel.connectionIssueClassify(false, false, true, true, true)
        assertFalse(okConn.showIssue)
        val proxyConn = OrbKernel.connectionIssueClassify(true, false, true, true, true)
        assertTrue(proxyConn.showIssue)
        assertFalse(proxyConn.recommendDefault)
        assertEquals(1, proxyConn.messageKind)
        val lanConn = OrbKernel.connectionIssueClassify(true, false, true, true, false)
        assertTrue(lanConn.recommendDefault)
        assertEquals(2, lanConn.messageKind)

        // Worked duration, turn outcome, numeric cell, file ref span, machine action, send flow
        val dur = OrbKernel.orbWorkedDurationBucket(185)
        assertEquals(1L, dur and 0xFFL)
        assertEquals(5L, (dur ushr 8) and 0xFFL)
        assertEquals(3L, (dur ushr 32) and 0xFFFF_FFFFL)
        assertEquals(1, OrbKernel.orbTurnOutcomeStep(0, 0, 2, 0, 0, 1))
        assertEquals(256, OrbKernel.orbTurnOutcomeStep(1, 0, 2, 0, 1, 1))
        assertTrue(OrbKernel.numericCellAdmitted(true, true, true, true))
        assertFalse(OrbKernel.numericCellAdmitted(true, true, false, true))
        assertEquals(true to 6, OrbKernel.fileRefLineSpan(10, 15, 20))
        assertEquals(false to 0, OrbKernel.fileRefLineSpan(15, 10, 20))
        val online = OrbKernel.machineActionAdmitted(2, false, false)
        assertTrue(online.isLive && online.canAct && online.meterLiveCost)
        val destroying = OrbKernel.machineActionAdmitted(3, false, false)
        assertTrue(destroying.isLive && !destroying.canAct && !destroying.meterLiveCost)
        val send = OrbKernel.sendFlowStep(true, true, true, false, false, 2, 204)
        assertEquals(2, send.tapAction)
        assertTrue(send.canDrain)
        assertEquals(1, send.editOutcome)

        // LeanSys mobile Jetsam and worker budgets
        assertEquals(1, OrbKernel.leansysVerifyIosJetsamBudget(100_000_000L, 16_384L, 1_400_000_000L, 16_383L, 0))
        assertEquals(1, OrbKernel.leansysVerifyWorkerBudget(4L, 6L, 8L, 4096L, 1))
    }

    @Test
    fun wave8PageAlignedBufferTopologyAndIsaGatesMatchLeanSpec() {
        // 4 KB (mask 4095) and 16 KB (mask 16383) page-aligned buffer gate (Android 15 / Pixel 8 4 KB & 16 KB kernels)
        assertTrue(OrbKernel.verifyPageAlignedBuffer(0x10000L, 12_000L, 16_384L, 100_000_000L, 1_400_000_000L, 16_383L))
        assertTrue(OrbKernel.verifyPageAlignedBuffer(0x10000L, 6_000L, 8_192L, 100_000_000L, 1_400_000_000L, 4_095L))
        assertFalse(OrbKernel.verifyPageAlignedBuffer(0x10000L, 6_000L, 8_192L, 100_000_000L, 1_400_000_000L, 16_383L))
        assertFalse(OrbKernel.verifyPageAlignedBuffer(0x10004L, 12_000L, 16_384L, 100_000_000L, 1_400_000_000L, 16_383L))
        assertFalse(OrbKernel.verifyPageAlignedBuffer(0x10000L, 12_000L, 16_384L, 100_000_000L, 1_400_000_000L, 8_191L))

        // 3-tier mobile topology (topologyKind = 2, e.g. Pixel 8 Tensor G3 1+4+4 -> maxWorkers <= 9)
        assertTrue(OrbKernel.verifyWorkerBudget(5L, 9L, 10L, 4096L, 2))
        assertTrue(OrbKernel.verifyWorkerBudget(9L, 9L, 18L, 4096L, 2))
        assertFalse(OrbKernel.verifyWorkerBudget(9L, 10L, 18L, 4096L, 2))
        assertFalse(OrbKernel.verifyWorkerBudget(5L, 7L, 10L, 4096L, 1))

        // ISA runtime dispatch selection & verification (0=Baseline[263], 1=AppleSilicon[775], 2=ApplePro16[799], 3=Armv82Server[895], 4=Armv9Sve2[927])
        assertEquals(4, OrbKernel.selectIsa(927L, 927L, 4, 4))
        assertEquals(0, OrbKernel.selectIsa(775L, 927L, 4, 4))
        assertTrue(OrbKernel.verifyIsaSelection(927L, 927L, 4, 4))
        assertTrue(OrbKernel.verifyIsaSelection(775L, 263L, 0, 4))
        assertFalse(OrbKernel.verifyIsaSelection(775L, 927L, 4, 4))
    }

    @Test
    fun wave9ScrollEpochAndCrossClientParityGatesMatchLeanSpec() {
        // 1. First scroll correction in layout epoch 7 is admitted (action=1, applyCorrection=true, nextCorrectionsInEpoch=1)
        val first = OrbKernel.scrollEpochStep(
            layoutEpoch = 7,
            lastCorrectedEpoch = 6,
            correctionsInEpoch = 0,
            isPinnedToBottom = true,
            userIsDragging = false,
            targetScrollTopPx = 3817,
            currentScrollTopPx = 3600
        )
        assertEquals(1, first.action)
        assertTrue(first.applyCorrection)
        assertEquals(1, first.nextCorrectionsInEpoch)
        assertEquals(3817, first.resolvedScrollTopPx)

        // 2. Duplicate scroll correction in the same layout epoch 7 is suppressed (action=2, applyCorrection=false, nextCorrectionsInEpoch=1)
        val second = OrbKernel.scrollEpochStep(
            layoutEpoch = 7,
            lastCorrectedEpoch = 7,
            correctionsInEpoch = first.nextCorrectionsInEpoch,
            isPinnedToBottom = true,
            userIsDragging = false,
            targetScrollTopPx = 3817,
            currentScrollTopPx = 3700
        )
        assertEquals(2, second.action)
        assertFalse(second.applyCorrection)
        assertEquals(1, second.nextCorrectionsInEpoch)
        assertEquals(3700, second.resolvedScrollTopPx)

        // 3. User dragging suppresses programmatic scroll correction (action=0 KeepCurrentScroll, applyCorrection=false)
        val dragging = OrbKernel.scrollEpochStep(
            layoutEpoch = 8,
            lastCorrectedEpoch = 7,
            correctionsInEpoch = 0,
            isPinnedToBottom = true,
            userIsDragging = true,
            targetScrollTopPx = 3817,
            currentScrollTopPx = 3500
        )
        assertEquals(0, dragging.action)
        assertFalse(dragging.applyCorrection)

        // 4. Cross-client parity across Core (0), iOS (1), Android (2), and Desktop wasm32 (3)
        val core = OrbKernel.clientParityStep(0, 1, 42, 7, 1, 1)
        val ios = OrbKernel.clientParityStep(1, 1, 42, 7, 1, 1)
        val android = OrbKernel.clientParityStep(2, 1, 42, 7, 1, 1)
        val wasm = OrbKernel.clientParityStep(3, 1, 42, 7, 1, 1)
        assertTrue(android.parityAdmitted)
        assertTrue(android.singleScrollCorrectionOk)
        assertEquals(core.digest32, ios.digest32)
        assertEquals(ios.digest32, android.digest32)
        assertEquals(android.digest32, wasm.digest32)

        // Double scroll correction in epoch (scrollCorrectedInEpoch=2) clears singleScrollCorrectionOk, and invalid schema (99) clears parityAdmitted
        val badScroll = OrbKernel.clientParityStep(2, 1, 42, 7, 1, 2)
        assertTrue(badScroll.parityAdmitted)
        assertFalse(badScroll.singleScrollCorrectionOk)
        val badSchema = OrbKernel.clientParityStep(2, 99, 42, 7, 1, 1)
        assertFalse(badSchema.parityAdmitted)

        // OrbTranscriptFollow production wrapper delegates directly to OrbKernel JNI without fallback
        val follow = OrbTranscriptFollow()
        assertTrue(follow.shouldCorrectInEpoch(targetTopPx = 800, currentTopPx = 400))
        assertFalse(follow.shouldCorrectInEpoch(targetTopPx = 900, currentTopPx = 800))
        val digest = follow.verifyClientParity(transcriptSeq = 42, markdownBlocksCount = 7, sendQueueDepth = 1)
        assertTrue(follow.parityAdmitted)
        assertEquals(android.digest32, digest)
        follow.advanceLayoutEpoch()
        assertTrue(follow.shouldCorrectInEpoch(targetTopPx = 1000, currentTopPx = 800))
    }

    @Test
    fun r4ScrollDomainAndFailClosedWrapperGuardsMatchLeanSpec() {
        // Signed scroll gap and anchor correction inside [-2^30, 2^30 - 1]
        assertEquals(480L, OrbKernel.scrollPolicyGap(1200L, 600L, 120L))
        assertEquals(-50L, OrbKernel.scrollPolicyGap(550L, 400L, 200L))
        assertEquals(300L, OrbKernel.scrollPolicyCorrect(1200L, 600L, 120L, 420L, 120L))

        // Out-of-domain coordinates (> 2^30 - 1 or < -2^30) fail closed with null
        assertEquals(null, OrbKernel.scrollPolicyGap(1L shl 30, 600L, 0L))
        assertEquals(null, OrbKernel.scrollPolicyGap(1200L, -(1L shl 30) - 1L, 0L))
        assertEquals(null, OrbKernel.scrollPolicyCorrect(1L shl 30, 600L, 120L, 420L, 120L))
        assertEquals(null, OrbKernel.scrollPolicyCorrect(1200L, 600L, 120L, -(1L shl 30) - 1L, 120L))

        // Negative or out-of-range enum/count arguments fail closed instead of coercing to valid enum 0
        val badOp = OrbKernel.scrollPolicyStep(
            opKind = -1,
            pinned = true,
            intent = false,
            resized = false,
            curTop = 250L,
            height = 1200L,
            client = 600L,
            arg = 0L
        )
        assertFalse(badOp.admitted)
        assertEquals(2, badOp.status)
        assertTrue(badOp.pinned)
        assertEquals(250L, badOp.top)

        val badDom = OrbKernel.scrollPolicyStep(
            opKind = 0,
            pinned = true,
            intent = false,
            resized = false,
            curTop = 250L,
            height = 1L shl 30,
            client = 600L,
            arg = 0L
        )
        assertFalse(badDom.admitted)
        assertEquals(3, badDom.status)
        assertEquals(250L, badDom.top)

        val badMachine = OrbKernel.machineActionAdmitted(stateKind = -1, isBusy = false, isMuted = false)
        assertFalse(badMachine.isLive)
        assertFalse(badMachine.canAct)

        val badParity = OrbKernel.clientParityStep(-1, 1, 42, 7, 1, 1)
        assertFalse(badParity.parityAdmitted)
        val negParity = OrbKernel.clientParityStep(2, 1, -1, 7, 1, 1)
        assertFalse(negParity.parityAdmitted)

        // Negative pointer/length/count guards on zero-copy slice steppers fail closed
        assertEquals(8, OrbKernel.wireVerifySliceIo(-1L, 32L, 64L, 64L, 32L))
        assertEquals(8, OrbKernel.wireEncodeSliceStep(-1L, 64L, 64L, 1, 1, 0, 1024))
        assertEquals(2, OrbKernel.wireEncodeSliceStep(0L, 64L, 64L, -1, 1, 0, 1024))
        assertEquals(3, OrbKernel.wireEncodeSliceStep(0L, 64L, 64L, 1, -1, 0, 1024))
        assertEquals(8, OrbKernel.wireDecodeSliceStep(-1L, 32L, false, 0x4F524257, 1, 1, 1, 24, 0, 0, 0, 1024))
        assertEquals(3, OrbKernel.wireDecodeSliceStep(0L, 32L, false, 0x4F524257, 1, 1, 1, -1, 0, 0, 0, 1024))

        val negScrollSlice = OrbKernel.wireScrollSliceStep(-1L, 32L, 64L, 64L, false, 0, true, false, false, 120L, 1200L, 600L, 0L)
        assertEquals(8L, negScrollSlice and 0xFFL)
        assertEquals(0L, (negScrollSlice ushr 8) and 1L)
        assertEquals(120L, (negScrollSlice ushr 32) and 0xFFFF_FFFFL)

        val negStreamSlice = OrbKernel.wireStreamSliceStep(0L, 32L, 64L, 64L, false, -1, 0, 64, 128, 0, 16384)
        assertEquals(3L, negStreamSlice and 0xFFL)
        assertEquals(0L, (negStreamSlice ushr 8) and 1L)
        assertEquals(64L, (negStreamSlice ushr 32) and 0xFFFF_FFFFL)

        val negTranscriptSlice = OrbKernel.wireTranscriptSliceStep(0L, 32L, 64L, 64L, false, -1L, 1L, 5, true, 0, false)
        assertEquals(3L, negTranscriptSlice and 0xFFL)
        assertEquals(0L, (negTranscriptSlice ushr 8) and 1L)
        assertEquals(5L, (negTranscriptSlice ushr 32) and 0xFFFF_FFFFL)

        val nullTranscriptSlice = OrbKernel.wireTranscriptSliceStep(0L, 16L, 64L, 64L, false, 1L, 2L, 5, false, 5, false)
        assertEquals(7L, nullTranscriptSlice and 0xFFL)
        assertEquals(0L, (nullTranscriptSlice ushr 8) and 1L)
        assertEquals(5L, (nullTranscriptSlice ushr 32) and 0xFFFF_FFFFL)

        val badTranscriptAction = OrbKernel.wireTranscriptSliceStep(16L, 16L, 64L, 64L, false, 1L, 2L, 5, false, -1, false)
        assertEquals(4L, badTranscriptAction and 0xFFL)
        assertEquals(0L, (badTranscriptAction ushr 8) and 1L)
        assertEquals(5L, (badTranscriptAction ushr 32) and 0xFFFF_FFFFL)
    }

    @Test
    fun r6aClientSteppersPreserveHighBitUnsignedWordsAndMatchLeanFixtures() {
        val highDelivered = OrbKernel.followupQueueStep(
            op = 3,
            serverRev = 5,
            incomingServerRev = 5,
            expectedServerRev = 5,
            clientMsgId = 0x1234L,
            trackedMsgId = 0x1234L,
            deliveredMsgId = 0x9000_0000_0000_0001uL.toLong(),
            postedAfterSeq = 10L,
            turnSeq = 11L,
            optimisticSending = false,
            serverListed = false,
            contentMatched = true,
            alreadyDelivered = false
        )
        assertEquals(
            OrbKernel.FollowupQueueVerdict(
                reasonCode = 4,
                admitted = false,
                optimisticLiveNext = true,
                retiredNow = false,
                nextServerRev = 5L
            ),
            highDelivered
        )

        val allOnesMatch = OrbKernel.followupQueueStep(
            op = 3,
            serverRev = 0x8000_0001u.toInt(),
            incomingServerRev = 0x8000_0001u.toInt(),
            expectedServerRev = 0x8000_0001u.toInt(),
            clientMsgId = -1L,
            trackedMsgId = 0x8000_0001L,
            deliveredMsgId = -1L,
            postedAfterSeq = 10L,
            turnSeq = 11L,
            optimisticSending = false,
            serverListed = false,
            contentMatched = true,
            alreadyDelivered = false
        )
        assertEquals(
            OrbKernel.FollowupQueueVerdict(
                reasonCode = 1,
                admitted = true,
                optimisticLiveNext = false,
                retiredNow = true,
                nextServerRev = 0x8000_0001L
            ),
            allOnesMatch
        )

        val cases = OrbJSON.dictList(OrbSpec.dict("fixtures/r6a-client-kernel.json")["cases"])
        assertTrue(cases.size >= 12)

        fun u32Int(item: OrbDict, key: String): Int =
            (OrbJSON.str(item, key) ?: error("missing $key")).toULong().toUInt().toInt()

        fun u32Long(item: OrbDict, key: String): Long =
            (OrbJSON.str(item, key) ?: error("missing $key")).toULong().toLong()

        fun u64Long(item: OrbDict, key: String): Long =
            (OrbJSON.str(item, key) ?: error("missing $key")).toULong().toLong()

        for ((idx, item) in cases.withIndex()) {
            val label = OrbJSON.str(item, "name") ?: "case-$idx"
            when (val op = OrbJSON.str(item, "op")) {
                "followupQueue" -> {
                    val got = OrbKernel.followupQueueStep(
                        op = OrbJSON.int(item, "queueOp") ?: 0,
                        serverRev = u32Int(item, "serverRev"),
                        incomingServerRev = u32Int(item, "incomingServerRev"),
                        expectedServerRev = u32Int(item, "expectedServerRev"),
                        clientMsgId = u64Long(item, "clientMsgId"),
                        trackedMsgId = u64Long(item, "trackedMsgId"),
                        deliveredMsgId = u64Long(item, "deliveredMsgId"),
                        postedAfterSeq = u64Long(item, "postedAfterSeq"),
                        turnSeq = u64Long(item, "turnSeq"),
                        optimisticSending = OrbJSON.bool(item, "optimisticSending") ?: false,
                        serverListed = OrbJSON.bool(item, "serverListed") ?: false,
                        contentMatched = OrbJSON.bool(item, "contentMatched") ?: false,
                        alreadyDelivered = OrbJSON.bool(item, "alreadyDelivered") ?: false
                    )
                    assertEquals(
                        label,
                        OrbKernel.FollowupQueueVerdict(
                            reasonCode = OrbJSON.int(item, "expectedReasonCode") ?: -1,
                            admitted = OrbJSON.bool(item, "expectedAdmitted") ?: false,
                            optimisticLiveNext = OrbJSON.bool(item, "expectedOptimisticLiveNext") ?: false,
                            retiredNow = OrbJSON.bool(item, "expectedRetiredNow") ?: false,
                            nextServerRev = u32Long(item, "expectedNextServerRev")
                        ),
                        got
                    )
                }

                "transportEpoch" -> {
                    val got = OrbKernel.transportEpochStep(
                        mode = OrbJSON.int(item, "mode") ?: 0,
                        eventKind = OrbJSON.int(item, "eventKind") ?: 0,
                        everReady = OrbJSON.bool(item, "everReady") ?: false,
                        stickyUnsupported = OrbJSON.bool(item, "stickyUnsupported") ?: false,
                        endpointClass = OrbJSON.int(item, "endpointClass") ?: 0,
                        prevEndpointClass = OrbJSON.int(item, "prevEndpointClass") ?: 0,
                        hasSinceSeq = OrbJSON.bool(item, "hasSinceSeq") ?: false,
                        failureStreak = u32Int(item, "failureStreak"),
                        failThreshold = u32Int(item, "failThreshold"),
                        httpStatus = u32Int(item, "httpStatus"),
                        sinceSeq32 = u32Int(item, "sinceSeq32"),
                        nowMs = u64Long(item, "nowMs"),
                        cooldownUntilMs = u64Long(item, "cooldownUntilMs")
                    )
                    assertEquals(
                        label,
                        OrbKernel.TransportEpochVerdict(
                            nextMode = OrbJSON.int(item, "expectedNextMode") ?: -1,
                            admitted = OrbJSON.bool(item, "expectedAdmitted") ?: false,
                            stickyUnsupportedNext = OrbJSON.bool(item, "expectedStickyUnsupportedNext") ?: false,
                            fallbackActiveNext = OrbJSON.bool(item, "expectedFallbackActiveNext") ?: false,
                            reprobeTriggered = OrbJSON.bool(item, "expectedReprobeTriggered") ?: false,
                            hasPreservedSinceSeq = OrbJSON.bool(item, "expectedHasPreservedSinceSeq") ?: false,
                            nextFailureStreak = OrbJSON.int(item, "expectedNextFailureStreak") ?: -1,
                            preservedSinceSeq32 = u32Long(item, "expectedPreservedSinceSeq32")
                        ),
                        got
                    )
                }

                "streamOpenTailCap" -> {
                    val got = OrbKernel.streamOpenTailCapStep(
                        prevLen = u32Int(item, "prevLen"),
                        prevCommit = u32Int(item, "prevCommit"),
                        prevCheckpoint = u32Int(item, "prevCheckpoint"),
                        newLen = u32Int(item, "newLen"),
                        rawCommit = u32Int(item, "rawCommit"),
                        maxOpenTailBytes = u32Int(item, "maxOpenTailBytes"),
                        openFenceActive = OrbJSON.bool(item, "openFenceActive") ?: false
                    )
                    assertEquals(
                        label,
                        OrbKernel.StreamOpenTailCapVerdict(
                            admitted = OrbJSON.bool(item, "expectedAdmitted") ?: false,
                            checkpointForced = OrbJSON.bool(item, "expectedCheckpointForced") ?: false,
                            openFenceCapped = OrbJSON.bool(item, "expectedOpenFenceCapped") ?: false,
                            nextCheckpoint = u32Long(item, "expectedNextCheckpoint")
                        ),
                        got
                    )
                }

                else -> error("unexpected R6-A fixture op $op in $label")
            }
        }
    }
}

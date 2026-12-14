#include <jni.h>
#include <stdint.h>
#include "../../../shared/orb-spec/cabi/orb_kernel.h"

static uint8_t sat_u8(jint v) {
    return v < 0 ? 0 : (v > 255 ? 255 : (uint8_t)v);
}

JNIEXPORT jlong JNICALL
Java_sh_sandboxed_dashboard_orb_OrbKernel_orbWorkfoldStep(JNIEnv *env, jclass clazz, jint itemKind, jint isCumulative, jint isNonEmpty, jint toolAhead, jint nextIsTool, jint foldHasTool) {
    return (jlong)orb_workfold_step((uint8_t)itemKind, (uint8_t)isCumulative, (uint8_t)isNonEmpty, (uint8_t)toolAhead, (uint8_t)nextIsTool, (uint8_t)foldHasTool);
}

JNIEXPORT jlong JNICALL
Java_sh_sandboxed_dashboard_orb_OrbKernel_orbTaskcardStep(JNIEnv *env, jclass clazz, jint turnEnded, jint allClosed, jint turnOutcomeFinished) {
    return (jlong)orb_taskcard_step((uint8_t)turnEnded, (uint8_t)allClosed, (uint8_t)turnOutcomeFinished);
}

JNIEXPORT jlong JNICALL
Java_sh_sandboxed_dashboard_orb_OrbKernel_orbTurnSummaryStep(JNIEnv *env, jclass clazz, jint rawStatus, jint turnEnded, jint allClosed, jint turnOutcomeFinished) {
    return (jlong)orb_turn_summary_step((uint8_t)rawStatus, (uint8_t)turnEnded, (uint8_t)allClosed, (uint8_t)turnOutcomeFinished);
}

JNIEXPORT jlong JNICALL
Java_sh_sandboxed_dashboard_orb_OrbKernel_orbUsageLimitStatus(JNIEnv *env, jclass clazz, jint statusKind, jint claimKind, jint hasUtilization, jint utilizationPct, jint hasReset, jlong resetRemSecs) {
    return (jlong)orb_usage_limit_status((uint8_t)statusKind, (uint8_t)claimKind, (uint8_t)hasUtilization, sat_u8(utilizationPct), (uint8_t)hasReset, (uint64_t)resetRemSecs);
}

JNIEXPORT jlong JNICALL
Java_sh_sandboxed_dashboard_orb_OrbKernel_orbRelativeTimeBucket(JNIEnv *env, jclass clazz, jlong elapsedSecs) {
    return (jlong)orb_relative_time_bucket((uint64_t)elapsedSecs);
}

JNIEXPORT jlong JNICALL
Java_sh_sandboxed_dashboard_orb_OrbKernel_orbTranscriptPatchStep(JNIEnv *env, jclass clazz, jint stateLen, jint stateSeq, jint eventKind, jint deltaLen) {
    return (jlong)orb_transcript_patch_step((uint32_t)stateLen, (uint32_t)stateSeq, (uint8_t)eventKind, (uint32_t)deltaLen);
}

JNIEXPORT jlong JNICALL
Java_sh_sandboxed_dashboard_orb_OrbKernel_orbScrollMaxTop(JNIEnv *env, jclass clazz, jlong content, jlong viewport) {
    return (jlong)orb_scroll_max_top((uint64_t)content, (uint64_t)viewport);
}

JNIEXPORT jlong JNICALL
Java_sh_sandboxed_dashboard_orb_OrbKernel_orbScrollClampTop(JNIEnv *env, jclass clazz, jlong content, jlong viewport, jlong top) {
    return (jlong)orb_scroll_clamp_top((uint64_t)content, (uint64_t)viewport, (uint64_t)top);
}

JNIEXPORT jlong JNICALL
Java_sh_sandboxed_dashboard_orb_OrbKernel_orbScrollGap(JNIEnv *env, jclass clazz, jlong content, jlong viewport, jlong top) {
    return (jlong)orb_scroll_gap((uint64_t)content, (uint64_t)viewport, (uint64_t)top);
}

JNIEXPORT jlong JNICALL
Java_sh_sandboxed_dashboard_orb_OrbKernel_orbScrollLayoutStep(JNIEnv *env, jclass clazz, jint pinned, jlong content, jlong viewport, jlong top) {
    return (jlong)orb_scroll_layout_step((uint8_t)pinned, (uint64_t)content, (uint64_t)viewport, (uint64_t)top);
}

JNIEXPORT jint JNICALL
Java_sh_sandboxed_dashboard_orb_OrbKernel_orbScrollUserStep(JNIEnv *env, jclass clazz, jlong content, jlong viewport, jlong top, jlong threshold) {
    return (jint)orb_scroll_user_step((uint64_t)content, (uint64_t)viewport, (uint64_t)top, (uint64_t)threshold);
}

JNIEXPORT jlong JNICALL
Java_sh_sandboxed_dashboard_orb_OrbKernel_orbScrollJumpStep(JNIEnv *env, jclass clazz, jlong content, jlong viewport) {
    return (jlong)orb_scroll_jump_step((uint64_t)content, (uint64_t)viewport);
}

JNIEXPORT jlong JNICALL
Java_sh_sandboxed_dashboard_orb_OrbKernel_orbScrollCorrect(JNIEnv *env, jclass clazz, jint pinned, jlong content, jlong viewport, jlong top) {
    return (jlong)orb_scroll_correct((uint8_t)pinned, (uint64_t)content, (uint64_t)viewport, (uint64_t)top);
}

JNIEXPORT jint JNICALL
Java_sh_sandboxed_dashboard_orb_OrbKernel_orbScrollShowsJump(JNIEnv *env, jclass clazz, jint pinned, jlong content, jlong viewport, jlong top, jlong pillThreshold) {
    return (jint)orb_scroll_shows_jump((uint8_t)pinned, (uint64_t)content, (uint64_t)viewport, (uint64_t)top, (uint64_t)pillThreshold);
}

JNIEXPORT jlong JNICALL
Java_sh_sandboxed_dashboard_orb_OrbKernel_orbStreamCoalescerStep(JNIEnv *env, jclass clazz, jint op, jint shownLen, jint pendingLen, jint deltaLen) {
    return (jlong)orb_stream_coalescer_step((uint8_t)op, (uint32_t)shownLen, (uint32_t)pendingLen, (uint32_t)deltaLen);
}

JNIEXPORT jlong JNICALL
Java_sh_sandboxed_dashboard_orb_OrbKernel_orbStreamFenceStep(JNIEnv *env, jclass clazz, jint openKind, jint openCount, jint markerKind, jint markerCount) {
    return (jlong)orb_stream_fence_step((uint8_t)openKind, (uint32_t)openCount, (uint8_t)markerKind, (uint32_t)markerCount);
}

JNIEXPORT jlong JNICALL
Java_sh_sandboxed_dashboard_orb_OrbKernel_orbStreamCommitStep(JNIEnv *env, jclass clazz, jint tick, jint openKind, jint openCount, jint lineBlank, jint lineTick, jint markerKind, jint markerCount, jint pos, jint commit) {
    return (jlong)orb_stream_commit_step((uint8_t)tick, (uint8_t)openKind, (uint32_t)openCount, (uint8_t)lineBlank, (uint8_t)lineTick, (uint8_t)markerKind, (uint32_t)markerCount, (uint32_t)pos, (uint32_t)commit);
}

JNIEXPORT jlong JNICALL
Java_sh_sandboxed_dashboard_orb_OrbKernel_orbStreamTokenCostStep(JNIEnv *env, jclass clazz, jlong prevCost, jlong newAdvance, jlong tailBytes) {
    return (jlong)orb_stream_token_cost_step((uint64_t)prevCost, (uint64_t)newAdvance, (uint64_t)tailBytes);
}

JNIEXPORT jint JNICALL
Java_sh_sandboxed_dashboard_orb_OrbKernel_orbMissionStateClassify(JNIEnv *env, jclass clazz, jint stateId) {
    return (jint)orb_mission_state_classify((uint8_t)stateId);
}

JNIEXPORT jint JNICALL
Java_sh_sandboxed_dashboard_orb_OrbKernel_orbMissionSortRank(JNIEnv *env, jclass clazz, jint stateId) {
    return (jint)orb_mission_sort_rank((uint8_t)stateId);
}

JNIEXPORT jint JNICALL
Java_sh_sandboxed_dashboard_orb_OrbKernel_orbMissionFlags(JNIEnv *env, jclass clazz, jint stateId) {
    return (jint)orb_mission_flags((uint8_t)stateId);
}

JNIEXPORT jint JNICALL
Java_sh_sandboxed_dashboard_orb_OrbKernel_orbMissionInboxSection(JNIEnv *env, jclass clazz, jint stateId) {
    return (jint)orb_mission_inbox_section((uint8_t)stateId);
}

JNIEXPORT jint JNICALL
Java_sh_sandboxed_dashboard_orb_OrbKernel_orbConnectionIssueClassify(JNIEnv *env, jclass clazz, jint isUnreachable, jint isUsingDefault, jint isPrivateAddr, jint defaultReachable, jint hasExternalProxy) {
    return (jint)orb_connection_issue_classify((uint8_t)isUnreachable, (uint8_t)isUsingDefault, (uint8_t)isPrivateAddr, (uint8_t)defaultReachable, (uint8_t)hasExternalProxy);
}

JNIEXPORT jlong JNICALL
Java_sh_sandboxed_dashboard_orb_OrbKernel_orbWorkedDurationBucket(JNIEnv *env, jclass clazz, jlong seconds) {
    return (jlong)orb_worked_duration_bucket((uint64_t)seconds);
}

JNIEXPORT jint JNICALL
Java_sh_sandboxed_dashboard_orb_OrbKernel_orbTurnOutcomeStep(JNIEnv *env, jclass clazz, jint prevOutcome, jint prevFailed, jint eventKind, jint isNarration, jint isSuccessFalse, jint isTextNonEmpty) {
    return (jint)orb_turn_outcome_step((uint8_t)prevOutcome, (uint8_t)prevFailed, (uint8_t)eventKind, (uint8_t)isNarration, (uint8_t)isSuccessFalse, (uint8_t)isTextNonEmpty);
}

JNIEXPORT jint JNICALL
Java_sh_sandboxed_dashboard_orb_OrbKernel_orbNumericCellScan(JNIEnv *env, jclass clazz, jint nonEmpty, jint hasLeadingDigitOrSign, jint hasDigit, jint allAllowedChars) {
    return (jint)orb_numeric_cell_scan((uint8_t)nonEmpty, (uint8_t)hasLeadingDigitOrSign, (uint8_t)hasDigit, (uint8_t)allAllowedChars);
}

JNIEXPORT jlong JNICALL
Java_sh_sandboxed_dashboard_orb_OrbKernel_orbFileRefLineSpan(JNIEnv *env, jclass clazz, jint startLine, jint endLine, jint totalLines) {
    return (jlong)orb_file_ref_line_span((uint32_t)startLine, (uint32_t)endLine, (uint32_t)totalLines);
}

JNIEXPORT jint JNICALL
Java_sh_sandboxed_dashboard_orb_OrbKernel_orbMachineActionAdmitted(JNIEnv *env, jclass clazz, jint stateKind, jint isBusy, jint isMuted) {
    return (jint)orb_machine_action_admitted((uint8_t)stateKind, (uint8_t)isBusy, (uint8_t)isMuted);
}

JNIEXPORT jint JNICALL
Java_sh_sandboxed_dashboard_orb_OrbKernel_orbSendFlowStep(JNIEnv *env, jclass clazz, jint isBusy, jint hasNonEmptyText, jint canQueue, jint awaitingAck, jint isDraining, jint pendingCount, jint httpStatus) {
    return (jint)orb_send_flow_step((uint8_t)isBusy, (uint8_t)hasNonEmptyText, (uint8_t)canQueue, (uint8_t)awaitingAck, (uint8_t)isDraining, (uint8_t)pendingCount, (uint32_t)httpStatus);
}

JNIEXPORT jint JNICALL
Java_sh_sandboxed_dashboard_orb_OrbKernel_orbWireValidateFrame(JNIEnv *env, jclass clazz, jint magic, jint abiVersion, jint schemaId, jint expectedSchemaId, jint totalLen, jint payloadLen, jint arenaOff, jint arenaLen, jint maxBudgetBytes, jint outCap, jint requiredOutBytes) {
    return (jint)orb_wire_validate_frame((uint32_t)magic, (uint32_t)abiVersion, (uint32_t)schemaId, (uint32_t)expectedSchemaId, (uint32_t)totalLen, (uint32_t)payloadLen, (uint32_t)arenaOff, (uint32_t)arenaLen, (uint32_t)maxBudgetBytes, (uint32_t)outCap, (uint32_t)requiredOutBytes);
}

JNIEXPORT jlong JNICALL
Java_sh_sandboxed_dashboard_orb_OrbKernel_orbWirePackRecord(JNIEnv *env, jclass clazz, jint tag, jint flags, jint len16, jint payload32) {
    return (jlong)orb_wire_pack_record((uint8_t)tag, (uint8_t)flags, (uint32_t)len16, (uint32_t)payload32);
}

JNIEXPORT jint JNICALL
Java_sh_sandboxed_dashboard_orb_OrbKernel_orbWireSchemaMigrateStep(JNIEnv *env, jclass clazz, jint fromSchema, jint toSchema, jint currentSchema, jlong payloadBytes, jlong maxBytes) {
    return (jint)orb_wire_schema_migrate_step((uint32_t)fromSchema, (uint32_t)toSchema, (uint32_t)currentSchema, (uint64_t)payloadBytes, (uint64_t)maxBytes);
}

JNIEXPORT jint JNICALL
Java_sh_sandboxed_dashboard_orb_OrbKernel_orbEffectAdmissible(JNIEnv *env, jclass clazz, jint effectKind, jint hasValidLease, jint sessionCreated, jint lineageVerified, jint isArchived, jint idempotencyFresh, jint accountBound, jint accountRejected, jint firstByteLocked, jint grammarAllowed, jint envScrubbed, jint budgetOk) {
    return (jint)orb_effect_admissible((uint8_t)effectKind, (uint8_t)hasValidLease, (uint8_t)sessionCreated, (uint8_t)lineageVerified, (uint8_t)isArchived, (uint8_t)idempotencyFresh, (uint8_t)accountBound, (uint8_t)accountRejected, (uint8_t)firstByteLocked, (uint8_t)grammarAllowed, (uint8_t)envScrubbed, (uint8_t)budgetOk);
}

JNIEXPORT jlong JNICALL
Java_sh_sandboxed_dashboard_orb_OrbKernel_orbProviderPoolStep(JNIEnv *env, jclass clazz, jint hasBoundAccount, jint boundAccountId, jint candidateAccountId, jint isRejected, jint firstByteSent, jint isFailoverAttempt, jint attempts, jint maxAttempts, jlong nowEpoch, jlong resetEpoch) {
    return (jlong)orb_provider_pool_step((uint8_t)hasBoundAccount, (uint32_t)boundAccountId, (uint32_t)candidateAccountId, (uint8_t)isRejected, (uint8_t)firstByteSent, (uint8_t)isFailoverAttempt, (uint32_t)attempts, (uint32_t)maxAttempts, (uint64_t)nowEpoch, (uint64_t)resetEpoch);
}

JNIEXPORT jlong JNICALL
Java_sh_sandboxed_dashboard_orb_OrbKernel_orbRouteArgminStep(JNIEnv *env, jclass clazz, jint hasBest, jint bestId, jlong bestScore, jint candId, jlong candScore, jint candAdmissible) {
    return (jlong)orb_route_argmin_step((uint8_t)hasBest, (uint32_t)bestId, (uint64_t)bestScore, (uint32_t)candId, (uint64_t)candScore, (uint8_t)candAdmissible);
}

JNIEXPORT jlong JNICALL
Java_sh_sandboxed_dashboard_orb_OrbKernel_orbMissionControlStep(JNIEnv *env, jclass clazz, jint isArchived, jint activeTrackWriters, jint hasLease, jint msgAlreadyDelivered, jint isResume, jint sessionCreated, jint lineageVerified, jint rolloutExists, jint hasFallbackPrompt) {
    return (jlong)orb_mission_control_step((uint8_t)isArchived, (uint32_t)activeTrackWriters, (uint8_t)hasLease, (uint8_t)msgAlreadyDelivered, (uint8_t)isResume, (uint8_t)sessionCreated, (uint8_t)lineageVerified, (uint8_t)rolloutExists, (uint8_t)hasFallbackPrompt);
}

JNIEXPORT jlong JNICALL
Java_sh_sandboxed_dashboard_orb_OrbKernel_orbForkHomeStep(JNIEnv *env, jclass clazz, jint isForkOrSide, jint sourceExists, jint sourceIsSymlink, jint sameWorkspace, jint sameNode, jint hasCommittedTransfer, jint requestedOverrideHome) {
    return (jlong)orb_fork_home_step((uint8_t)isForkOrSide, (uint8_t)sourceExists, (uint8_t)sourceIsSymlink, (uint8_t)sameWorkspace, (uint8_t)sameNode, (uint8_t)hasCommittedTransfer, (uint8_t)requestedOverrideHome);
}

JNIEXPORT jlong JNICALL
Java_sh_sandboxed_dashboard_orb_OrbKernel_orbPrivdCommandStep(JNIEnv *env, jclass clazz, jint leaseValid, jint grantScope, jint commandClass, jint unitMatchesAllowed, jint hasShellMetacharOrFlagBypass, jint hasPathTraversalOrSymlink, jint hasUnsafeEnvVar, jint requireForceCmd) {
    return (jlong)orb_privd_command_step((uint8_t)leaseValid, (uint8_t)grantScope, (uint8_t)commandClass, (uint8_t)unitMatchesAllowed, (uint8_t)hasShellMetacharOrFlagBypass, (uint8_t)hasPathTraversalOrSymlink, (uint8_t)hasUnsafeEnvVar, (uint8_t)requireForceCmd);
}

JNIEXPORT jlong JNICALL
Java_sh_sandboxed_dashboard_orb_OrbKernel_orbSshIdentityStep(JNIEnv *env, jclass clazz, jint isWorkerOrContainerTarget, jint bundleHasControlPlaneKey, jint parentDirIsSymlink, jint pubKeyIsEd25519WithoutPrivate, jint proxyJumpValid, jint codexCyberProgramValid, jint codexGoalBudgetExhausted) {
    return (jlong)orb_ssh_identity_step((uint8_t)isWorkerOrContainerTarget, (uint8_t)bundleHasControlPlaneKey, (uint8_t)parentDirIsSymlink, (uint8_t)pubKeyIsEd25519WithoutPrivate, (uint8_t)proxyJumpValid, (uint8_t)codexCyberProgramValid, (uint8_t)codexGoalBudgetExhausted);
}

JNIEXPORT jlong JNICALL
Java_sh_sandboxed_dashboard_orb_OrbKernel_orbAgentEventNormalizeStep(JNIEnv *env, jclass clazz, jint harnessKind, jint rawEventKind, jint isCompleted, jint hasNonEmptyText, jint sessionMatchesExpected, jint isDuplicateTurnOrTool, jint payloadBytes, jint maxPayloadBytes) {
    return (jlong)orb_agent_event_normalize_step((uint8_t)harnessKind, (uint8_t)rawEventKind, (uint8_t)isCompleted, (uint8_t)hasNonEmptyText, (uint32_t)sessionMatchesExpected, (uint32_t)isDuplicateTurnOrTool, (uint32_t)payloadBytes, (uint32_t)maxPayloadBytes);
}

JNIEXPORT jlong JNICALL
Java_sh_sandboxed_dashboard_orb_OrbKernel_orbTranscriptReduceStep(JNIEnv *env, jclass clazz, jlong lastAppliedSeq, jlong incomingSeq, jint thinkingOpen, jint normalizedAction, jint isReplayFromLog) {
    return (jlong)orb_transcript_reduce_step((uint64_t)lastAppliedSeq, (uint64_t)incomingSeq, (uint8_t)thinkingOpen, (uint8_t)normalizedAction, (uint8_t)isReplayFromLog);
}

JNIEXPORT jlong JNICALL
Java_sh_sandboxed_dashboard_orb_OrbKernel_orbCursorPageStep(JNIEnv *env, jclass clazz, jlong sinceSeq, jlong beforeSeq, jlong itemSeq, jint hasSinceCursor, jint hasBeforeCursor, jint isPartialResponse, jint existingCount) {
    return (jlong)orb_cursor_page_step((uint64_t)sinceSeq, (uint64_t)beforeSeq, (uint64_t)itemSeq, (uint32_t)hasSinceCursor, (uint32_t)hasBeforeCursor, (uint32_t)isPartialResponse, (uint32_t)existingCount);
}

JNIEXPORT jlong JNICALL
Java_sh_sandboxed_dashboard_orb_OrbKernel_orbSidebarMergeStep(JNIEnv *env, jclass clazz, jint existingIdOrd, jint incomingIdOrd, jlong existingUpdatedAtMs, jlong incomingUpdatedAtMs, jint incomingSupersededOrArchived, jint isPartialPage) {
    return (jlong)orb_sidebar_merge_step((uint32_t)existingIdOrd, (uint32_t)incomingIdOrd, (uint64_t)existingUpdatedAtMs, (uint64_t)incomingUpdatedAtMs, (uint8_t)incomingSupersededOrArchived, (uint8_t)isPartialPage);
}

JNIEXPORT jlong JNICALL
Java_sh_sandboxed_dashboard_orb_OrbKernel_orbScrollEpochStep(JNIEnv *env, jclass clazz, jint layoutEpoch, jint lastCorrectedEpoch, jint correctionsInEpoch, jint isPinnedToBottom, jint userIsDragging, jint targetScrollTopPx, jint currentScrollTopPx) {
    return (jlong)orb_scroll_epoch_step((uint32_t)layoutEpoch, (uint32_t)lastCorrectedEpoch, (uint8_t)correctionsInEpoch, (uint8_t)isPinnedToBottom, (uint8_t)userIsDragging, (uint32_t)targetScrollTopPx, (uint32_t)currentScrollTopPx);
}

JNIEXPORT jlong JNICALL
Java_sh_sandboxed_dashboard_orb_OrbKernel_orbClientParityStep(JNIEnv *env, jclass clazz, jint clientTarget, jint wireSchemaId, jint transcriptSeq, jint markdownBlocksCount, jint sendQueueDepth, jint scrollCorrectedInEpoch) {
    return (jlong)orb_client_parity_step((uint8_t)clientTarget, (uint32_t)wireSchemaId, (uint32_t)transcriptSeq, (uint32_t)markdownBlocksCount, (uint32_t)sendQueueDepth, (uint8_t)scrollCorrectedInEpoch);
}

JNIEXPORT jlong JNICALL
Java_sh_sandboxed_dashboard_orb_OrbKernel_orbWireApplyPatchStep(JNIEnv *env, jclass clazz, jlong currentRev, jlong incomingRev, jint currentHasVal, jint currentVal, jint presence, jint incomingVal) {
    return (jlong)orb_wire_apply_patch_step((uint64_t)currentRev, (uint64_t)incomingRev, (uint8_t)currentHasVal, (uint32_t)currentVal, (uint8_t)presence, (uint32_t)incomingVal);
}

JNIEXPORT jlong JNICALL
Java_sh_sandboxed_dashboard_orb_OrbKernel_orbWireMachineStep(JNIEnv *env, jclass clazz, jint schemaId, jlong stateRev, jlong eventSeq, jint effectKind, jint effectAdmitted, jint outCap, jint requiredOutBytes) {
    return (jlong)orb_wire_machine_step((uint32_t)schemaId, (uint64_t)stateRev, (uint64_t)eventSeq, (uint8_t)effectKind, (uint8_t)effectAdmitted, (uint32_t)outCap, (uint32_t)requiredOutBytes);
}

JNIEXPORT jlong JNICALL
Java_sh_sandboxed_dashboard_orb_OrbKernel_orbHierarchyMergeStep(JNIEnv *env, jclass clazz, jlong currentEpoch, jlong incomingEpoch, jlong archiveEpoch, jint curArchived, jint curSuperseded, jint isPartialPatch, jint parentPresence, jint curParentOrd, jint incParentOrd, jint incArchive, jint incUnarchive, jint incSupersede) {
    return (jlong)orb_hierarchy_merge_step((uint64_t)currentEpoch, (uint64_t)incomingEpoch, (uint64_t)archiveEpoch, (uint8_t)curArchived, (uint8_t)curSuperseded, (uint8_t)isPartialPatch, (uint8_t)parentPresence, (uint32_t)curParentOrd, (uint32_t)incParentOrd, (uint8_t)incArchive, (uint8_t)incUnarchive, (uint8_t)incSupersede);
}

JNIEXPORT jlong JNICALL
Java_sh_sandboxed_dashboard_orb_OrbKernel_orbTranscriptFoldStep(JNIEnv *env, jclass clazz, jlong lastAppliedSeq, jlong incomingSeq, jint entryCount, jint thinkingOpen, jint normalizedAction, jint isReplayFromLog) {
    return (jlong)orb_transcript_fold_step((uint64_t)lastAppliedSeq, (uint64_t)incomingSeq, (uint32_t)entryCount, (uint8_t)thinkingOpen, (uint8_t)normalizedAction, (uint8_t)isReplayFromLog);
}

JNIEXPORT jlong JNICALL
Java_sh_sandboxed_dashboard_orb_OrbKernel_orbOutboxCrashReconcileStep(JNIEnv *env, jclass clazz, jint durableQueued, jint durableAcked, jint volatileInFlight, jlong leaseBootEpoch, jlong nodeBootEpoch, jint volatileLeaseOwner, jint reqOwner) {
    return (jlong)orb_outbox_crash_reconcile_step((uint32_t)durableQueued, (uint32_t)durableAcked, (uint32_t)volatileInFlight, (uint64_t)leaseBootEpoch, (uint64_t)nodeBootEpoch, (uint32_t)volatileLeaseOwner, (uint32_t)reqOwner);
}

JNIEXPORT jlong JNICALL
Java_sh_sandboxed_dashboard_orb_OrbKernel_orbProviderAttemptStep(JNIEnv *env, jclass clazz, jint pinnedAccountId, jint candidateAccountId, jint attemptsUsed, jint retryBudget, jint firstByteCommitted, jint failureKind, jlong upstreamNowEpoch, jlong cooldownUntilEpoch, jlong upstreamDeadline, jint authValid) {
    return (jlong)orb_provider_attempt_step((uint32_t)pinnedAccountId, (uint32_t)candidateAccountId, (uint32_t)attemptsUsed, (uint32_t)retryBudget, (uint8_t)firstByteCommitted, (uint8_t)failureKind, (uint64_t)upstreamNowEpoch, (uint64_t)cooldownUntilEpoch, (uint64_t)upstreamDeadline, (uint8_t)authValid);
}

JNIEXPORT jint JNICALL
Java_sh_sandboxed_dashboard_orb_OrbKernel_orbAuthToctouExecuteStep(JNIEnv *env, jclass clazz, jint principalKind, jint bunkerState, jint observedTargetId, jint execTargetId, jlong observedLeaseEpoch, jlong liveLeaseEpoch, jlong nowTick, jlong expiryTick, jlong observedDigest, jlong execDigest) {
    return (jint)orb_auth_toctou_execute_step((uint8_t)principalKind, (uint8_t)bunkerState, (uint32_t)observedTargetId, (uint32_t)execTargetId, (uint64_t)observedLeaseEpoch, (uint64_t)liveLeaseEpoch, (uint64_t)nowTick, (uint64_t)expiryTick, (uint64_t)observedDigest, (uint64_t)execDigest);
}

JNIEXPORT jlong JNICALL
Java_sh_sandboxed_dashboard_orb_OrbKernel_orbResourceLedgerStep(JNIEnv *env, jclass clazz, jint opKind, jint reservedSlots, jint activeSlots, jint maxSlots, jlong spentCents, jlong costDeltaCents, jlong budgetCents, jlong nowTick, jlong ttlExpiryTick) {
    return (jlong)orb_resource_ledger_step((uint8_t)opKind, (uint32_t)reservedSlots, (uint32_t)activeSlots, (uint32_t)maxSlots, (uint64_t)spentCents, (uint64_t)costDeltaCents, (uint64_t)budgetCents, (uint64_t)nowTick, (uint64_t)ttlExpiryTick);
}

JNIEXPORT jlong JNICALL
Java_sh_sandboxed_dashboard_orb_OrbKernel_orbStreamBoundedCommitStep(JNIEnv *env, jclass clazz, jint prevLen, jint prevCommit, jint prevCheckpoint, jint newLen, jint rawCommit, jint maxOpenTailBytes) {
    return (jlong)orb_stream_bounded_commit_step((uint32_t)prevLen, (uint32_t)prevCommit, (uint32_t)prevCheckpoint, (uint32_t)newLen, (uint32_t)rawCommit, (uint32_t)maxOpenTailBytes);
}

JNIEXPORT jbyte JNICALL
Java_sh_sandboxed_dashboard_orb_OrbKernel_leansysSseFrameScan(JNIEnv *env, jclass clazz, jlong frameOff, jlong frameLen, jlong chunkLen, jint fieldKind, jint nextByte, jint lastByte) {
    return (jbyte)leansys_sse_frame_scan((uint64_t)frameOff, (uint64_t)frameLen, (uint64_t)chunkLen, (uint8_t)fieldKind, (uint8_t)nextByte, (uint8_t)lastByte);
}

JNIEXPORT jbyte JNICALL
Java_sh_sandboxed_dashboard_orb_OrbKernel_leansysGfmPipeScan(JNIEnv *env, jclass clazz, jlong rowOff, jlong rowLen, jlong bufLen, jint colCount, jint sepCols, jint unterminatedEscape) {
    return (jbyte)leansys_gfm_pipe_scan((uint64_t)rowOff, (uint64_t)rowLen, (uint64_t)bufLen, (uint32_t)colCount, (uint32_t)sepCols, (uint8_t)unterminatedEscape);
}

JNIEXPORT jbyte JNICALL
Java_sh_sandboxed_dashboard_orb_OrbKernel_leansysTagScan(JNIEnv *env, jclass clazz, jlong tagOff, jlong tagLen, jlong attrOff, jlong attrLen, jlong bufLen, jint tagKind) {
    return (jbyte)leansys_tag_scan((uint64_t)tagOff, (uint64_t)tagLen, (uint64_t)attrOff, (uint64_t)attrLen, (uint64_t)bufLen, (uint8_t)tagKind);
}

JNIEXPORT jlong JNICALL
Java_sh_sandboxed_dashboard_orb_OrbKernel_leansysTranscriptIndex(JNIEnv *env, jclass clazz, jlong turnOff, jlong turnLen, jlong bufLen, jlong prevDigest, jlong blockHash) {
    return (jlong)leansys_transcript_index((uint64_t)turnOff, (uint64_t)turnLen, (uint64_t)bufLen, (uint64_t)prevDigest, (uint64_t)blockHash);
}

JNIEXPORT jint JNICALL
Java_sh_sandboxed_dashboard_orb_OrbKernel_leansysVerifyIosJetsamBudget(JNIEnv *env, jclass clazz, jlong dirtyRssBytes, jlong allocBytes, jlong maxJetsamBytes, jlong pageAlignMask, jint isAppExtension) {
    return (jint)leansys_verify_ios_jetsam_budget((uint64_t)dirtyRssBytes, (uint64_t)allocBytes, (uint64_t)maxJetsamBytes, (uint64_t)pageAlignMask, (uint8_t)isAppExtension);
}

JNIEXPORT jint JNICALL
Java_sh_sandboxed_dashboard_orb_OrbKernel_leansysVerifyWorkerBudget(JNIEnv *env, jclass clazz, jlong activeWorkers, jlong maxWorkers, jlong microChunks, jlong totalLen, jint topologyKind) {
    return (jint)leansys_verify_worker_budget((uint64_t)activeWorkers, (uint64_t)maxWorkers, (uint64_t)microChunks, (uint64_t)totalLen, (uint8_t)topologyKind);
}

JNIEXPORT jint JNICALL
Java_sh_sandboxed_dashboard_orb_OrbKernel_leansysVerifyPageAlignedBuffer(JNIEnv *env, jclass clazz, jlong addr, jlong allocBytes, jlong capacityBytes, jlong dirtyRssBytes, jlong maxBudgetBytes, jlong pageAlignMask) {
    return (jint)leansys_verify_page_aligned_buffer((uint64_t)addr, (uint64_t)allocBytes, (uint64_t)capacityBytes, (uint64_t)dirtyRssBytes, (uint64_t)maxBudgetBytes, (uint64_t)pageAlignMask);
}

JNIEXPORT jint JNICALL
Java_sh_sandboxed_dashboard_orb_OrbKernel_leansysSelectIsa(JNIEnv *env, jclass clazz, jlong detectedHwCaps, jlong requiredMask, jint requestedVariantId, jint maxVariantId) {
    return (jint)leansys_select_isa((uint64_t)detectedHwCaps, (uint64_t)requiredMask, (uint8_t)requestedVariantId, (uint8_t)maxVariantId);
}

JNIEXPORT jint JNICALL
Java_sh_sandboxed_dashboard_orb_OrbKernel_leansysVerifyIsaSelection(JNIEnv *env, jclass clazz, jlong detectedHwCaps, jlong requiredMask, jint selectedVariantId, jint maxVariantId) {
    return (jint)leansys_verify_isa_selection((uint64_t)detectedHwCaps, (uint64_t)requiredMask, (uint8_t)selectedVariantId, (uint8_t)maxVariantId);
}

JNIEXPORT jint JNICALL
Java_sh_sandboxed_dashboard_orb_OrbKernel_leansysVerifyFdBounds(JNIEnv *env, jclass clazz, jlong rawWord, jint fdOut) {
    return (jint)leansys_verify_fd_bounds((uint64_t)rawWord, (uint32_t)fdOut);
}

JNIEXPORT jint JNICALL
Java_sh_sandboxed_dashboard_orb_OrbKernel_orbWireVerifySliceIo(JNIEnv *env, jclass clazz, jlong inPtr, jlong inLen, jlong outPtr, jlong outCap, jlong writtenLen, jint is32Bit) {
    return (jint)orb_wire_verify_slice_io((uint64_t)inPtr, (uint64_t)inLen, (uint64_t)outPtr, (uint64_t)outCap, (uint64_t)writtenLen, (uint8_t)is32Bit);
}

JNIEXPORT jint JNICALL
Java_sh_sandboxed_dashboard_orb_OrbKernel_orbWireEncodeSliceStep(JNIEnv *env, jclass clazz, jlong inArenaPtr, jlong outPtr, jlong outCap, jint schemaId, jint recordsCount, jint arenaLen, jint maxBudgetBytes, jint is32Bit) {
    return (jint)orb_wire_encode_slice_step((uint64_t)inArenaPtr, (uint64_t)outPtr, (uint64_t)outCap, (uint32_t)schemaId, (uint32_t)recordsCount, (uint32_t)arenaLen, (uint32_t)maxBudgetBytes, (uint8_t)is32Bit);
}

JNIEXPORT jint JNICALL
Java_sh_sandboxed_dashboard_orb_OrbKernel_orbWireDecodeSliceStep(JNIEnv *env, jclass clazz, jlong inPtr, jlong inLen, jint is32Bit, jint magic, jint abiVersion, jint schemaId, jint expectedSchemaId, jint totalLen, jint payloadLen, jint arenaOff, jint arenaLen, jint maxBudgetBytes) {
    return (jint)orb_wire_decode_slice_step((uint64_t)inPtr, (uint64_t)inLen, (uint8_t)is32Bit, (uint32_t)magic, (uint32_t)abiVersion, (uint32_t)schemaId, (uint32_t)expectedSchemaId, (uint32_t)totalLen, (uint32_t)payloadLen, (uint32_t)arenaOff, (uint32_t)arenaLen, (uint32_t)maxBudgetBytes);
}

JNIEXPORT jlong JNICALL
Java_sh_sandboxed_dashboard_orb_OrbKernel_orbScrollPolicyGap(JNIEnv *env, jclass clazz, jlong height, jlong client, jlong top) {
    return (jlong)orb_scroll_policy_gap((uint64_t)height, (uint64_t)client, (uint64_t)top);
}

JNIEXPORT jlong JNICALL
Java_sh_sandboxed_dashboard_orb_OrbKernel_orbScrollPolicyCorrect(JNIEnv *env, jclass clazz, jlong height, jlong client, jlong top, jlong anchorDoc, jlong y0) {
    return (jlong)orb_scroll_policy_correct((uint64_t)height, (uint64_t)client, (uint64_t)top, (uint64_t)anchorDoc, (uint64_t)y0);
}

JNIEXPORT jlong JNICALL
Java_sh_sandboxed_dashboard_orb_OrbKernel_orbScrollPolicyStep(JNIEnv *env, jclass clazz, jint opKind, jint pinned, jint intent, jint resized, jlong curTop, jlong height, jlong client, jlong arg) {
    return (jlong)orb_scroll_policy_step((uint8_t)opKind, (uint8_t)pinned, (uint8_t)intent, (uint8_t)resized, (uint64_t)curTop, (uint64_t)height, (uint64_t)client, (uint64_t)arg);
}

JNIEXPORT jlong JNICALL
Java_sh_sandboxed_dashboard_orb_OrbKernel_orbWireScrollSliceStep(JNIEnv *env, jclass clazz, jlong inPtr, jlong inLen, jlong outPtr, jlong outCap, jint is32Bit, jint opKind, jint pinned, jint intent, jint resized, jlong curTop, jlong height, jlong client, jlong arg) {
    return (jlong)orb_wire_scroll_slice_step((uint64_t)inPtr, (uint64_t)inLen, (uint64_t)outPtr, (uint64_t)outCap, (uint8_t)is32Bit, (uint8_t)opKind, (uint8_t)pinned, (uint8_t)intent, (uint8_t)resized, (uint64_t)curTop, (uint64_t)height, (uint64_t)client, (uint64_t)arg);
}

JNIEXPORT jlong JNICALL
Java_sh_sandboxed_dashboard_orb_OrbKernel_orbWireStreamSliceStep(JNIEnv *env, jclass clazz, jlong inPtr, jlong inLen, jlong outPtr, jlong outCap, jint is32Bit, jint prevLen, jint prevCommit, jint prevCheckpoint, jint newLen, jint rawCommit, jint maxOpenTailBytes) {
    return (jlong)orb_wire_stream_slice_step((uint64_t)inPtr, (uint64_t)inLen, (uint64_t)outPtr, (uint64_t)outCap, (uint8_t)is32Bit, (uint32_t)prevLen, (uint32_t)prevCommit, (uint32_t)prevCheckpoint, (uint32_t)newLen, (uint32_t)rawCommit, (uint32_t)maxOpenTailBytes);
}

JNIEXPORT jlong JNICALL
Java_sh_sandboxed_dashboard_orb_OrbKernel_orbWireTranscriptSliceStep(JNIEnv *env, jclass clazz, jlong inPtr, jlong inLen, jlong outPtr, jlong outCap, jint is32Bit, jlong lastAppliedSeq, jlong incomingSeq, jint entryCount, jint thinkingOpen, jint normalizedAction, jint isReplayFromLog) {
    return (jlong)orb_wire_transcript_slice_step((uint64_t)inPtr, (uint64_t)inLen, (uint64_t)outPtr, (uint64_t)outCap, (uint8_t)is32Bit, (uint64_t)lastAppliedSeq, (uint64_t)incomingSeq, (uint32_t)entryCount, (uint8_t)thinkingOpen, (uint8_t)normalizedAction, (uint8_t)isReplayFromLog);
}

JNIEXPORT jlong JNICALL
Java_sh_sandboxed_dashboard_orb_OrbKernel_orbPlacementMergeStep(JNIEnv *env, jclass clazz, jlong curRev, jlong incRev, jint pendingOpId, jint ackOpId, jint sourceKind, jint hasPlacement) {
    return (jlong)orb_placement_merge_step((uint64_t)curRev, (uint64_t)incRev, (uint32_t)pendingOpId, (uint32_t)ackOpId, (uint8_t)sourceKind, (uint8_t)hasPlacement);
}

JNIEXPORT jint JNICALL
Java_sh_sandboxed_dashboard_orb_OrbKernel_orbProxySseScanStep(JNIEnv *env, jclass clazz, jint lineKind, jint hasDoneToken, jint inThinkTag, jint nextStartsThink, jint nextEndsThink, jint hasNonEmptyContent) {
    return (jint)orb_proxy_sse_scan_step((uint8_t)lineKind, (uint8_t)hasDoneToken, (uint8_t)inThinkTag, (uint8_t)nextStartsThink, (uint8_t)nextEndsThink, (uint8_t)hasNonEmptyContent);
}

JNIEXPORT jlong JNICALL
Java_sh_sandboxed_dashboard_orb_OrbKernel_orbStreamRepetitionStep(JNIEnv *env, jclass clazz, jint cancelledOrExpired, jint collisionDetected, jint startPos, jint prevEnd, jint candidateLen, jint prevCount, jint requiredRepeats, jlong comparisons, jlong comparisonBudget) {
    return (jlong)orb_stream_repetition_step((uint8_t)cancelledOrExpired, (uint8_t)collisionDetected, (uint32_t)startPos, (uint32_t)prevEnd, (uint32_t)candidateLen, (uint32_t)prevCount, (uint32_t)requiredRepeats, (uint64_t)comparisons, (uint64_t)comparisonBudget);
}

JNIEXPORT jlong JNICALL
Java_sh_sandboxed_dashboard_orb_OrbKernel_orbHttpRateLimitClassifyStep(JNIEnv *env, jclass clazz, jint httpStatus, jint hasQuotaBodyHint, jint hasAuthFailureHint, jlong retryAfterSecs, jlong maxCooldownSecs) {
    return (jlong)orb_http_rate_limit_classify_step((uint32_t)httpStatus, (uint8_t)hasQuotaBodyHint, (uint8_t)hasAuthFailureHint, (uint64_t)retryAfterSecs, (uint64_t)maxCooldownSecs);
}

JNIEXPORT jbyte JNICALL
Java_sh_sandboxed_dashboard_orb_OrbKernel_orbFleetPlaceArgminStep(JNIEnv *env, jclass clazz, jint aQueued, jint aSpec, jint aSoftDisk, jint bQueued, jint bSpec, jint bSoftDisk, jint idLexLt, jint aLoad, jint aCap, jint aDiskGib, jint bLoad, jint bCap, jint bDiskGib, jlong aMemAvail, jlong bMemAvail) {
    return (jbyte)orb_fleet_place_argmin_step((uint8_t)aQueued, (uint8_t)aSpec, (uint8_t)aSoftDisk, (uint8_t)bQueued, (uint8_t)bSpec, (uint8_t)bSoftDisk, (uint8_t)idLexLt, (uint32_t)aLoad, (uint32_t)aCap, (uint32_t)aDiskGib, (uint32_t)bLoad, (uint32_t)bCap, (uint32_t)bDiskGib, (uint64_t)aMemAvail, (uint64_t)bMemAvail);
}

JNIEXPORT jlong JNICALL
Java_sh_sandboxed_dashboard_orb_OrbKernel_orbPoolPacerStep(JNIEnv *env, jclass clazz, jint mode, jlong prevDebtTokenMs, jlong elapsedMs, jlong rateTokensPerMin, jlong addedTokens, jlong maxDelayMs) {
    return (jlong)orb_pool_pacer_step((uint8_t)mode, (uint64_t)prevDebtTokenMs, (uint64_t)elapsedMs, (uint64_t)rateTokensPerMin, (uint64_t)addedTokens, (uint64_t)maxDelayMs);
}

JNIEXPORT jint JNICALL
Java_sh_sandboxed_dashboard_orb_OrbKernel_orbConfinementScanStep(JNIEnv *env, jclass clazz, jint hasNullByte, jint hasDotDotSegment, jint escapesRoot, jint hasUnsafeEnvKey, jint touchesSensitivePath, jint isSymlinkEscape, jint pathLen, jint maxPathLen) {
    return (jint)orb_confinement_scan_step((uint8_t)hasNullByte, (uint8_t)hasDotDotSegment, (uint8_t)escapesRoot, (uint8_t)hasUnsafeEnvKey, (uint8_t)touchesSensitivePath, (uint8_t)isSymlinkEscape, (uint32_t)pathLen, (uint32_t)maxPathLen);
}

JNIEXPORT jint JNICALL
Java_sh_sandboxed_dashboard_orb_OrbKernel_orbJobIdentityEq256Step(JNIEnv *env, jclass clazz, jlong a0, jlong a1, jlong a2, jlong a3, jlong b0, jlong b1, jlong b2, jlong b3, jint hasActiveMatch, jint hasTerminalReceipt) {
    return (jint)orb_job_identity_eq256_step((uint64_t)a0, (uint64_t)a1, (uint64_t)a2, (uint64_t)a3, (uint64_t)b0, (uint64_t)b1, (uint64_t)b2, (uint64_t)b3, (uint8_t)hasActiveMatch, (uint8_t)hasTerminalReceipt);
}

JNIEXPORT jint JNICALL
Java_sh_sandboxed_dashboard_orb_OrbKernel_orbValidationDagStep(JNIEnv *env, jclass clazz, jint totalDeps, jint passedDeps, jint failedDeps, jint alreadyClaimed, jint alreadyPassed, jint candidateExactMatch) {
    return (jint)orb_validation_dag_step((uint32_t)totalDeps, (uint32_t)passedDeps, (uint32_t)failedDeps, (uint8_t)alreadyClaimed, (uint8_t)alreadyPassed, (uint8_t)candidateExactMatch);
}

JNIEXPORT jlong JNICALL
Java_sh_sandboxed_dashboard_orb_OrbKernel_orbFts5LexerStep(JNIEnv *env, jclass clazz, jint state, jint charClass, jint tokenLen, jint maxTokens, jint emittedTokens) {
    return (jlong)orb_fts5_lexer_step((uint32_t)state, (uint32_t)charClass, (uint32_t)tokenLen, (uint32_t)maxTokens, (uint32_t)emittedTokens);
}

JNIEXPORT jlong JNICALL
Java_sh_sandboxed_dashboard_orb_OrbKernel_orbUtf8Utf16WindowStep(JNIEnv *env, jclass clazz, jint byteIdx, jint byteLen, jint leadByte, jint utf16Units, jint maxUtf16Units) {
    return (jlong)orb_utf8_utf16_window_step((uint32_t)byteIdx, (uint32_t)byteLen, (uint32_t)leadByte, (uint32_t)utf16Units, (uint32_t)maxUtf16Units);
}

JNIEXPORT jlong JNICALL
Java_sh_sandboxed_dashboard_orb_OrbKernel_orbEpochFenceStep(JNIEnv *env, jclass clazz, jlong durableOwnerEpoch, jlong liveOwnerEpoch, jlong durableRunGeneration, jlong liveRunGeneration, jlong durableBootEpoch, jlong liveBootEpoch, jint durableRevision, jint liveRevision, jlong writerOwnerEpoch) {
    return (jlong)orb_epoch_fence_step((uint64_t)durableOwnerEpoch, (uint64_t)liveOwnerEpoch, (uint64_t)durableRunGeneration, (uint64_t)liveRunGeneration, (uint64_t)durableBootEpoch, (uint64_t)liveBootEpoch, (uint32_t)durableRevision, (uint32_t)liveRevision, (uint64_t)writerOwnerEpoch);
}

JNIEXPORT jlong JNICALL
Java_sh_sandboxed_dashboard_orb_OrbKernel_orbEffectOutboxStep(JNIEnv *env, jclass clazz, jint phase, jint delivered, jint op, jint fenceMatches, jlong attemptEpoch, jlong nodeBootEpoch) {
    return (jlong)orb_effect_outbox_step((uint8_t)phase, (uint8_t)delivered, (uint8_t)op, (uint8_t)fenceMatches, (uint64_t)attemptEpoch, (uint64_t)nodeBootEpoch);
}

JNIEXPORT jlong JNICALL
Java_sh_sandboxed_dashboard_orb_OrbKernel_orbCrashBoundaryStep(JNIEnv *env, jclass clazz, jint durableQueued, jint durableAcked, jlong stateRevision, jint volatileInFlight, jlong leaseBootEpoch, jlong nodeBootEpoch, jint volatileLeaseOwner, jint reqOwner) {
    return (jlong)orb_crash_boundary_step((uint32_t)durableQueued, (uint32_t)durableAcked, (uint64_t)stateRevision, (uint32_t)volatileInFlight, (uint64_t)leaseBootEpoch, (uint64_t)nodeBootEpoch, (uint32_t)volatileLeaseOwner, (uint32_t)reqOwner);
}

JNIEXPORT jint JNICALL
Java_sh_sandboxed_dashboard_orb_OrbKernel_orbComposerDefaultStep(JNIEnv *env, jclass clazz, jint hasExplicitChoice, jint hasPinnedContext, jint hermesAvailable, jint hasNativeHarness) {
    return (jint)orb_composer_default_step((uint8_t)hasExplicitChoice, (uint8_t)hasPinnedContext, (uint8_t)hermesAvailable, (uint8_t)hasNativeHarness);
}

JNIEXPORT jint JNICALL
Java_sh_sandboxed_dashboard_orb_OrbKernel_orbCloudHandoffStep(JNIEnv *env, jclass clazz, jint sourceIsCloud, jint isSideQuestion, jint targetIsNative, jint hasHistoryTurns, jint targetPlacementValid) {
    return (jint)orb_cloud_handoff_step((uint8_t)sourceIsCloud, (uint8_t)isSideQuestion, (uint8_t)targetIsNative, (uint8_t)hasHistoryTurns, (uint8_t)targetPlacementValid);
}

JNIEXPORT jint JNICALL
Java_sh_sandboxed_dashboard_orb_OrbKernel_orbCodexGoalLaunchStep(JNIEnv *env, jclass clazz, jint isGoalRequest, jint hasNonEmptyObjective, jint hasImages, jint hasExplicitCyber, jint hasChatGptAuth, jint modelCompatible, jint accountSupportsProgram, jint resumedGoalActive, jint hasRetiredAlias) {
    return (jint)orb_codex_goal_launch_step((uint8_t)isGoalRequest, (uint8_t)hasNonEmptyObjective, (uint8_t)hasImages, (uint8_t)hasExplicitCyber, (uint8_t)hasChatGptAuth, (uint8_t)modelCompatible, (uint8_t)accountSupportsProgram, (uint8_t)resumedGoalActive, (uint8_t)hasRetiredAlias);
}

JNIEXPORT jbyte JNICALL
Java_sh_sandboxed_dashboard_orb_OrbKernel_orbCodexGoalPreactFilter(JNIEnv *env, jclass clazz, jint msgKind, jint isRequest, jint sameThread, jint hasTurnId, jint threadAlreadyActive, jint goalGetWasNull, jint snapshotMatchesGoalGet) {
    return (jbyte)orb_codex_goal_preact_filter((uint8_t)msgKind, (uint8_t)isRequest, (uint8_t)sameThread, (uint8_t)hasTurnId, (uint8_t)threadAlreadyActive, (uint8_t)goalGetWasNull, (uint8_t)snapshotMatchesGoalGet);
}

JNIEXPORT jlong JNICALL
Java_sh_sandboxed_dashboard_orb_OrbKernel_orbSkillSlashStep(JNIEnv *env, jclass clazz, jint harnessKind, jint isDelivered, jint alreadySelected, jint nameCharsValid, jint nameLen, jint maxNameLen, jint selectedCount, jint maxSelected) {
    return (jlong)orb_skill_slash_step((uint8_t)harnessKind, (uint8_t)isDelivered, (uint8_t)alreadySelected, (uint8_t)nameCharsValid, (uint32_t)nameLen, (uint32_t)maxNameLen, (uint32_t)selectedCount, (uint32_t)maxSelected);
}

JNIEXPORT jint JNICALL
Java_sh_sandboxed_dashboard_orb_OrbKernel_orbWorktreeDecisionStep(JNIEnv *env, jclass clazz, jint opKind, jint isOccupied, jint isGitRepo, jint branchCharsValid, jint targetPathExists, jint parentDirValid, jint slugLen, jint maxSlugLen, jint activeWorktrees, jint maxWorktrees) {
    return (jint)orb_worktree_decision_step((uint8_t)opKind, (uint8_t)isOccupied, (uint8_t)isGitRepo, (uint8_t)branchCharsValid, (uint8_t)targetPathExists, (uint8_t)parentDirValid, (uint32_t)slugLen, (uint32_t)maxSlugLen, (uint32_t)activeWorktrees, (uint32_t)maxWorktrees);
}

JNIEXPORT jlong JNICALL
Java_sh_sandboxed_dashboard_orb_OrbKernel_orbRepoDiffBudgetStep(JNIEnv *env, jclass clazz, jint isGitRepo, jint pathSafe, jint hasUntracked, jint modifiedCount, jint stagedCount, jint aheadCount, jint behindCount, jint diffBytes, jint maxFiles, jint maxBytes) {
    return (jlong)orb_repo_diff_budget_step((uint8_t)isGitRepo, (uint8_t)pathSafe, (uint8_t)hasUntracked, (uint32_t)modifiedCount, (uint32_t)stagedCount, (uint32_t)aheadCount, (uint32_t)behindCount, (uint32_t)diffBytes, (uint32_t)maxFiles, (uint32_t)maxBytes);
}

JNIEXPORT jlong JNICALL
Java_sh_sandboxed_dashboard_orb_OrbKernel_orbFollowupQueueStep(JNIEnv *env, jclass clazz, jint op, jint serverRev, jint incomingServerRev, jint expectedServerRev, jlong clientMsgId, jlong trackedMsgId, jlong deliveredMsgId, jlong postedAfterSeq, jlong turnSeq, jint optimisticSending, jint serverListed, jint contentMatched, jint alreadyDelivered) {
    return (jlong)orb_followup_queue_step((uint8_t)op, (uint32_t)serverRev, (uint32_t)incomingServerRev, (uint32_t)expectedServerRev, (uint64_t)clientMsgId, (uint64_t)trackedMsgId, (uint64_t)deliveredMsgId, (uint64_t)postedAfterSeq, (uint64_t)turnSeq, (uint8_t)optimisticSending, (uint8_t)serverListed, (uint8_t)contentMatched, (uint8_t)alreadyDelivered);
}

JNIEXPORT jlong JNICALL
Java_sh_sandboxed_dashboard_orb_OrbKernel_orbTransportEpochStep(JNIEnv *env, jclass clazz, jint mode, jint eventKind, jint everReady, jint stickyUnsupported, jint endpointClass, jint prevEndpointClass, jint hasSinceSeq, jint failureStreak, jint failThreshold, jint httpStatus, jint sinceSeq32, jlong nowMs, jlong cooldownUntilMs) {
    return (jlong)orb_transport_epoch_step((uint8_t)mode, (uint8_t)eventKind, (uint8_t)everReady, (uint8_t)stickyUnsupported, (uint8_t)endpointClass, (uint8_t)prevEndpointClass, (uint8_t)hasSinceSeq, (uint32_t)failureStreak, (uint32_t)failThreshold, (uint32_t)httpStatus, (uint32_t)sinceSeq32, (uint64_t)nowMs, (uint64_t)cooldownUntilMs);
}

JNIEXPORT jlong JNICALL
Java_sh_sandboxed_dashboard_orb_OrbKernel_orbStreamOpenTailCapStep(JNIEnv *env, jclass clazz, jint prevLen, jint prevCommit, jint prevCheckpoint, jint newLen, jint rawCommit, jint maxOpenTailBytes, jint openFenceActive) {
    return (jlong)orb_stream_open_tail_cap_step((uint32_t)prevLen, (uint32_t)prevCommit, (uint32_t)prevCheckpoint, (uint32_t)newLen, (uint32_t)rawCommit, (uint32_t)maxOpenTailBytes, (uint8_t)openFenceActive);
}

JNIEXPORT jlong JNICALL
Java_sh_sandboxed_dashboard_orb_OrbKernel_orbRttEwmaStep(JNIEnv *env, jclass clazz, jint srttMs, jint rttVarMs, jint sampleMs) {
    return (jlong)orb_rtt_ewma_step((uint32_t)srttMs, (uint32_t)rttVarMs, (uint32_t)sampleMs);
}

JNIEXPORT jlong JNICALL
Java_sh_sandboxed_dashboard_orb_OrbKernel_orbClientLinkBudgetStep(JNIEnv *env, jclass clazz, jint srttMs, jint rttVarMs, jint consecutiveFailures, jint isConstrained, jint p0InFlight) {
    return (jlong)orb_client_link_budget_step((uint32_t)srttMs, (uint32_t)rttVarMs, (uint32_t)consecutiveFailures, (uint8_t)isConstrained, (uint32_t)p0InFlight);
}

JNIEXPORT jint JNICALL
Java_sh_sandboxed_dashboard_orb_OrbKernel_orbMultiuserRbacStep(JNIEnv *env, jclass clazz, jint callerAuthed, jint callerDisabled, jint epochMatches, jint callerRole, jint opClass, jint isOwner, jint isSharedParticipant) {
    return (jint)orb_multiuser_rbac_step((uint8_t)callerAuthed, (uint8_t)callerDisabled, (uint8_t)epochMatches, (uint8_t)callerRole, (uint8_t)opClass, (uint8_t)isOwner, (uint8_t)isSharedParticipant);
}

JNIEXPORT jint JNICALL
Java_sh_sandboxed_dashboard_orb_OrbKernel_orbPlacementRoleAdmit(JNIEnv *env, jclass clazz, jint callerRole, jint targetKind, jint nodeAdminOnly, jint hasValidUnixUser) {
    return (jint)orb_placement_role_admit((uint8_t)callerRole, (uint8_t)targetKind, (uint8_t)nodeAdminOnly, (uint8_t)hasValidUnixUser);
}

JNIEXPORT jlong JNICALL
Java_sh_sandboxed_dashboard_orb_OrbKernel_orbUserSpendCapStep(JNIEnv *env, jclass clazz, jint globalCapActive, jint globalSpentCents, jint globalCapCents, jint userCapActive, jint userSpentCents, jint userCapCents, jint deltaCents) {
    return (jlong)orb_user_spend_cap_step((uint8_t)globalCapActive, (uint32_t)globalSpentCents, (uint32_t)globalCapCents, (uint8_t)userCapActive, (uint32_t)userSpentCents, (uint32_t)userCapCents, (uint32_t)deltaCents);
}

JNIEXPORT jint JNICALL
Java_sh_sandboxed_dashboard_orb_OrbKernel_orbPrivdUserExecStep(JNIEnv *env, jclass clazz, jint peerIsNodeUid, jint leaseVerified, jint nodeAdminOnly, jint callerRole, jint usernameValid, jint targetUid, jint targetGid, jint gidDisjointPriv, jint homeConfinedNoSymlink, jint elanRootOwned) {
    return (jint)orb_privd_user_exec_step((uint8_t)peerIsNodeUid, (uint8_t)leaseVerified, (uint8_t)nodeAdminOnly, (uint8_t)callerRole, (uint8_t)usernameValid, (uint32_t)targetUid, (uint32_t)targetGid, (uint8_t)gidDisjointPriv, (uint8_t)homeConfinedNoSymlink, (uint8_t)elanRootOwned);
}

JNIEXPORT jint JNICALL
Java_sh_sandboxed_dashboard_orb_OrbKernel_orbRecoverAnswerStep(JNIEnv *env, jclass clazz, jint version, jint sameScope, jint terminalKind, jint exhausted, jlong covered, jlong after, jlong through, jlong terminalSeq, jlong messageSeq, jlong revision, jlong rowSeq, jlong rowRevision) {
    return (jint)orb_recover_answer_step(((uint32_t)version > 255 ? 255 : (uint8_t)version), ((uint32_t)sameScope > 255 ? 255 : (uint8_t)sameScope), ((uint32_t)terminalKind > 255 ? 255 : (uint8_t)terminalKind), ((uint32_t)exhausted > 255 ? 255 : (uint8_t)exhausted), (uint64_t)covered, (uint64_t)after, (uint64_t)through, (uint64_t)terminalSeq, (uint64_t)messageSeq, (uint64_t)revision, (uint64_t)rowSeq, (uint64_t)rowRevision);
}

JNIEXPORT jint JNICALL
Java_sh_sandboxed_dashboard_orb_OrbKernel_orbSendReconcileStep(JNIEnv *env, jclass clazz, jint version, jint phase, jint evidence, jint validKey, jint sameKey, jint draftInScope, jlong revision, jlong draftRevision) {
    return (jint)orb_send_reconcile_step(((uint32_t)version > 255 ? 255 : (uint8_t)version), ((uint32_t)phase > 255 ? 255 : (uint8_t)phase), ((uint32_t)evidence > 255 ? 255 : (uint8_t)evidence), ((uint32_t)validKey > 255 ? 255 : (uint8_t)validKey), ((uint32_t)sameKey > 255 ? 255 : (uint8_t)sameKey), ((uint32_t)draftInScope > 255 ? 255 : (uint8_t)draftInScope), (uint64_t)revision, (uint64_t)draftRevision);
}

JNIEXPORT jlong JNICALL
Java_sh_sandboxed_dashboard_orb_OrbKernel_orbMeasureAnswerStep(JNIEnv *env, jclass clazz, jint version, jint pending, jint signal, jint flags, jlong deadlineMs, jlong first, jlong scope, jlong navigation, jlong eventScope, jlong eventNavigation, jlong elapsedUs, jlong checked, jlong rendered) {
    return (jlong)orb_measure_answer_step(((uint32_t)version > 255 ? 255 : (uint8_t)version), ((uint32_t)pending > 255 ? 255 : (uint8_t)pending), ((uint32_t)signal > 255 ? 255 : (uint8_t)signal), ((uint32_t)flags > 255 ? 255 : (uint8_t)flags), (uint64_t)deadlineMs, (uint64_t)first, (uint64_t)scope, (uint64_t)navigation, (uint64_t)eventScope, (uint64_t)eventNavigation, (uint64_t)elapsedUs, (uint64_t)checked, (uint64_t)rendered);
}

JNIEXPORT jlong JNICALL
Java_sh_sandboxed_dashboard_orb_OrbKernel_orbSnapshotAdmitted(JNIEnv *env, jclass clazz, jint generation, jint revision, jint updated) {
    return (jlong)orb_snapshot_admitted(((uint32_t)generation > 255 ? 255 : (uint8_t)generation), ((uint32_t)revision > 255 ? 255 : (uint8_t)revision), ((uint32_t)updated > 255 ? 255 : (uint8_t)updated));
}

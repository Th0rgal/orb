/-! ## Incremental Text Delta Folding & Replay-to-Live Watermark Spec

### Human Spec Card (`feat/core-incremental-delta-and-sync-framing`)
- **Repo / Base Commit**: `Th0rgal/orb` @ `4e5201d2f82d78359f56fc2ebd35c105c7d3be5a`
- **Covered Files**:
  - `lean/OrbCore/OrbCore/Store.lean`
    (`upsertMissionTextDelta`, `renderSyncWsEventJson`, `appendPreparedMissionEvent`)
  - `lean/OrbCore/OrbCore/RemoteDispatch.lean`
    (`upsertMissionTextDeltaAndBroadcast`, `codexGoalFinalText`,
     `ingestClaudeStreamLine`, `ingestRemoteHarnessLine`)
  - `lean/OrbCore/OrbCore/Control.lean`
    (`runSyncWebSocketSessionLoop` `delta_mode:"incremental"` and `lastDeliveredSeq` watermark)
- **Proved (`kernel-checked`, pure functional model)**:
  - `delta_fold_equiv_snapshot`: folding incremental `text_delta` chunks onto an
    initial prefix produces the exact cumulative snapshot stored in-place by
    `upsertMissionTextDelta`.
  - `delta_fold_append`: incremental folding is homomorphic over chunk-list
    concatenation (`xs ++ ys`), so reconnect replay from any snapshot prefix
    followed by live incremental deltas equals folding the full stream.
  - `deliverSyncEvent_monotone`: the per-subscription `lastDeliveredSeq` watermark
    never decreases on any live or queued delivery step.
  - `deliverSyncEvent_suppresses_stale`: any positive-`seq` event with
    `seq ≤ lastDeliveredSeq` is dropped without mutating state or emitting a duplicate.
  - `replayAndDrain_no_stale_positive`: after replay completes at `replayCursor`,
    no positive-`seq` event with `seq ≤ replayCursor` is ever emitted during
    queued-live draining or post-replay live delivery.
  - `replayAndDrain_positive_seqs_strictly_increasing`: all positive-`seq` events
    emitted after replay have strictly increasing sequence numbers (no duplicates
    across the replay-to-live handoff).
  - `unfocused_buffer_lossless` / `unfocused_buffer_exact_when_all_fresh`:
    filtering buffered events against a cursor keeps every `seq > cursor` and drops
    `seq ≤ cursor`.
- **Mutant-Refuted (`kernel-checked`)**:
  - `mutant_overwrite_delta_refuted`: overwriting with the latest chunk instead of
    appending violates `delta_fold_equiv_snapshot`.
  - `mutant_drop_last_delta_refuted`: dropping the final delta chunk violates
    `delta_fold_equiv_snapshot`.
  - `mutant_no_watermark_duplicates_stale_refuted`: omitting the post-replay
    `lastDeliveredSeq` check (the pre-F2 handoff bug) emits a duplicate incremental
    delta (`seq = 3`, `"lo"`) when an async listener callback arrives after
    `replaying := false`.
  - `mutant_off_by_one_unfocused_refuted`: using `cursor + 1 < ev.seq` drops the
    immediate next event (`seq = cursor + 1`).
- **Unchecked / Outside-Scope (runtime behavior verified by `TurnOutcomeTests.lean`)**:
  - SQLite WAL transactions, `BEGIN IMMEDIATE` / `ROLLBACK` error propagation,
    `created_at`/`timestamp` column parity, and `codex_item_id` upsert scoping (`A, B, A`).
  - `Std.Mutex` locking, async drainer task scheduling, TCP/RFC-6455 WebSocket framing,
    and multi-tenant RBAC checks (`/ack-read`, `/bootstrap`, `mission_presentation`).
  - These runtime boundaries are NOT proved by this pure model; they are covered by
    executable integration and regression tests in `OrbCore/TurnOutcomeTests.lean`.
- **Positive Trace**:
  - `["hel", "lo ", "world"]` folded from `""` equals `"hello world"`.
  - Replaying through `cursor = 3` then receiving a delayed live callback `⟨3, "lo"⟩`
    followed by `⟨4, " world"⟩` suppresses `⟨3, "lo"⟩`, delivers `[⟨4, " world"⟩]`,
    and advances `lastDeliveredSeq` to `4`.
-/

namespace OrbCore.Spec.SyncDelta

/-- Incremental client fold: appends each incoming `text_delta` chunk onto `acc`. -/
def foldTextDeltas (acc : String) (deltas : List String) : String :=
  deltas.foldl (fun s d => s ++ d) acc

/-- Cumulative in-place snapshot model: each upsert step records `acc ++ d` and
    replaces the open bubble row; the final snapshot after `deltas` is the last
    cumulative text written (or `acc` when `deltas` is empty). -/
def snapshotAfterDeltas (acc : String) : List String → String
  | [] => acc
  | d :: ds => snapshotAfterDeltas (acc ++ d) ds

/-- Core equivalence: incremental `delta_mode:"incremental"` client folding reproduces
    the exact same text as the in-place cumulative SQLite snapshot. -/
theorem delta_fold_equiv_snapshot (acc : String) (deltas : List String) :
    foldTextDeltas acc deltas = snapshotAfterDeltas acc deltas := by
  induction deltas generalizing acc with
  | nil => rfl
  | cons d ds ih =>
    simpa [foldTextDeltas, snapshotAfterDeltas] using ih (acc ++ d)

/-- Composition law for reconnects: folding `xs` into a snapshot and then streaming
    incremental `ys` equals folding `xs ++ ys` from the start. -/
theorem delta_fold_append (acc : String) (xs ys : List String) :
    foldTextDeltas (foldTextDeltas acc xs) ys = foldTextDeltas acc (xs ++ ys) := by
  simp [foldTextDeltas, List.foldl_append]

/-- Tagged stream event (`seq`, payload) for sync replay/live watermark models. -/
structure BufferedSyncEvent where
  seq     : Nat
  payload : String
  deriving DecidableEq, Repr

/-- Per-subscription watermark state after replay completes (`replaying = false`). -/
structure SyncWatermarkState where
  lastDeliveredSeq : Nat
  delivered        : List BufferedSyncEvent
  deriving DecidableEq, Repr

/-- Single delivery step under `subMu`:
    - `seq == 0` (ephemeral control/unsequenced event) is forwarded without changing watermark.
    - `seq > lastDeliveredSeq` is forwarded and advances `lastDeliveredSeq := seq`.
    - `0 < seq ≤ lastDeliveredSeq` is suppressed as an already-replayed/stale duplicate. -/
def deliverSyncEvent (st : SyncWatermarkState) (ev : BufferedSyncEvent) : SyncWatermarkState :=
  if ev.seq == 0 then
    { st with delivered := st.delivered ++ [ev] }
  else if st.lastDeliveredSeq < ev.seq then
    { lastDeliveredSeq := ev.seq, delivered := st.delivered ++ [ev] }
  else
    st

/-- Deliver a sequence of queued or post-replay live events through the advancing watermark. -/
def deliverSyncEvents (st : SyncWatermarkState) (evs : List BufferedSyncEvent) :
    SyncWatermarkState :=
  evs.foldl deliverSyncEvent st

/-- Full replay-to-live handoff model: replay establishes `replayCursor`, then queued live
    events are flushed, followed by post-replay live callbacks under the same watermark. -/
def replayAndDrain (replayCursor : Nat) (queuedLive postReplayLive : List BufferedSyncEvent) :
    SyncWatermarkState :=
  deliverSyncEvents { lastDeliveredSeq := replayCursor, delivered := [] }
    (queuedLive ++ postReplayLive)

/-- Monotonicity: a single delivery step never decreases `lastDeliveredSeq`. -/
theorem deliverSyncEvent_monotone (st : SyncWatermarkState) (ev : BufferedSyncEvent) :
    st.lastDeliveredSeq ≤ (deliverSyncEvent st ev).lastDeliveredSeq := by
  unfold deliverSyncEvent
  split
  · exact Nat.le_refl _
  · split
    · rename_i hlt
      exact Nat.le_of_lt hlt
    · exact Nat.le_refl _

/-- Stale suppression: any positive-`seq` event at or below `lastDeliveredSeq` is a no-op. -/
theorem deliverSyncEvent_suppresses_stale (st : SyncWatermarkState) (ev : BufferedSyncEvent)
    (hPos : 0 < ev.seq) (hStale : ev.seq ≤ st.lastDeliveredSeq) :
    deliverSyncEvent st ev = st := by
  have hNe : (ev.seq == 0) = false := by
    cases h : ev.seq with
    | zero => omega
    | succ _ => rfl
  have hNotLt : ¬ (st.lastDeliveredSeq < ev.seq) := by omega
  simp [deliverSyncEvent, hNe, hNotLt]

/-- Monotonicity across any list of events. -/
theorem deliverSyncEvents_monotone (st : SyncWatermarkState) (evs : List BufferedSyncEvent) :
    st.lastDeliveredSeq ≤ (deliverSyncEvents st evs).lastDeliveredSeq := by
  induction evs generalizing st with
  | nil => exact Nat.le_refl _
  | cons ev rest ih =>
    exact Nat.le_trans (deliverSyncEvent_monotone st ev) (ih (deliverSyncEvent st ev))

/-- Replay-to-live watermark never drops below `replayCursor`. -/
theorem replayAndDrain_watermark_monotone (replayCursor : Nat)
    (queuedLive postReplayLive : List BufferedSyncEvent) :
    replayCursor ≤ (replayAndDrain replayCursor queuedLive postReplayLive).lastDeliveredSeq :=
  deliverSyncEvents_monotone { lastDeliveredSeq := replayCursor, delivered := [] } _

/-- Helper: every newly appended positive-`seq` event is strictly above the starting watermark. -/
private theorem deliverSyncEvents_preserves_gt (k : Nat) (st : SyncWatermarkState)
    (evs : List BufferedSyncEvent)
    (hBound : k ≤ st.lastDeliveredSeq)
    (hPrev : ∀ ev ∈ st.delivered, 0 < ev.seq → k < ev.seq) :
    ∀ ev ∈ (deliverSyncEvents st evs).delivered, 0 < ev.seq → k < ev.seq := by
  induction evs generalizing st with
  | nil => exact hPrev
  | cons ev rest ih =>
    apply ih (deliverSyncEvent st ev)
    · exact Nat.le_trans hBound (deliverSyncEvent_monotone st ev)
    · intro x hx hPos
      unfold deliverSyncEvent at hx
      split at hx
      · rename_i hZero
        simp only [List.mem_append, List.mem_singleton] at hx
        cases hx with
        | inl hOld => exact hPrev x hOld hPos
        | inr hEq =>
          subst hEq
          have hSeqZero : x.seq = 0 := by simpa using hZero
          omega
      · split at hx
        · rename_i hLt
          simp only [List.mem_append, List.mem_singleton] at hx
          cases hx with
          | inl hOld => exact hPrev x hOld hPos
          | inr hEq =>
            subst hEq
            exact Nat.lt_of_le_of_lt hBound hLt
        · exact hPrev x hx hPos

/-- No stale positive-`seq` event (`seq ≤ replayCursor`) can ever be emitted during
    queued-live flush or post-replay live delivery. -/
theorem replayAndDrain_no_stale_positive (replayCursor : Nat)
    (queuedLive postReplayLive : List BufferedSyncEvent) :
    ∀ ev ∈ (replayAndDrain replayCursor queuedLive postReplayLive).delivered,
      0 < ev.seq → replayCursor < ev.seq :=
  deliverSyncEvents_preserves_gt replayCursor
    { lastDeliveredSeq := replayCursor, delivered := [] }
    (queuedLive ++ postReplayLive)
    (Nat.le_refl _)
    (by intro _ h; cases h)

/-- Helper: positive-`seq` entries extracted from delivered events are strictly increasing
    and bounded above by `lastDeliveredSeq`. -/
def positiveSeqs (evs : List BufferedSyncEvent) : List Nat :=
  evs.filterMap (fun ev => if ev.seq == 0 then none else some ev.seq)

private theorem positiveSeqs_append (xs ys : List BufferedSyncEvent) :
    positiveSeqs (xs ++ ys) = positiveSeqs xs ++ positiveSeqs ys := by
  simp [positiveSeqs, List.filterMap_append]

private theorem pairwise_lt_append_singleton {xs : List Nat} {a : Nat}
    (hPair : xs.Pairwise (· < ·)) (hAll : ∀ x ∈ xs, x < a) :
    (xs ++ [a]).Pairwise (· < ·) := by
  rw [List.pairwise_append]
  refine ⟨hPair, List.pairwise_singleton _ _, ?_⟩
  intro x hx y hy
  simp only [List.mem_singleton] at hy
  subst hy
  exact hAll x hx

private theorem deliverSyncEvents_strictly_increasing (st : SyncWatermarkState)
    (evs : List BufferedSyncEvent)
    (hPair : (positiveSeqs st.delivered).Pairwise (· < ·))
    (hLe : ∀ x ∈ positiveSeqs st.delivered, x ≤ st.lastDeliveredSeq) :
    (positiveSeqs (deliverSyncEvents st evs).delivered).Pairwise (· < ·) ∧
    (∀ x ∈ positiveSeqs (deliverSyncEvents st evs).delivered,
      x ≤ (deliverSyncEvents st evs).lastDeliveredSeq) := by
  induction evs generalizing st with
  | nil => exact ⟨hPair, hLe⟩
  | cons ev rest ih =>
    apply ih (deliverSyncEvent st ev)
    · unfold deliverSyncEvent
      by_cases hZero : ev.seq = 0
      · have hB : (ev.seq == 0) = true := by simp [hZero]
        simp only [hB, ↓reduceIte, positiveSeqs_append]
        have hSing : positiveSeqs [ev] = [] := by simp [positiveSeqs, hZero]
        rw [hSing, List.append_nil]
        exact hPair
      · have hB : (ev.seq == 0) = false := by simp [hZero]
        by_cases hLt : st.lastDeliveredSeq < ev.seq
        · simp only [hB, Bool.false_eq_true, ↓reduceIte, hLt, positiveSeqs_append]
          have hSing : positiveSeqs [ev] = [ev.seq] := by simp [positiveSeqs, hZero]
          rw [hSing]
          exact pairwise_lt_append_singleton hPair (fun x hx => Nat.lt_of_le_of_lt (hLe x hx) hLt)
        · simp only [hB, Bool.false_eq_true, ↓reduceIte, hLt]
          exact hPair
    · intro x hx
      unfold deliverSyncEvent at hx ⊢
      by_cases hZero : ev.seq = 0
      · have hB : (ev.seq == 0) = true := by simp [hZero]
        simp only [hB, ↓reduceIte, positiveSeqs_append] at hx ⊢
        have hSing : positiveSeqs [ev] = [] := by simp [positiveSeqs, hZero]
        rw [hSing, List.append_nil] at hx
        exact hLe x hx
      · have hB : (ev.seq == 0) = false := by simp [hZero]
        by_cases hLt : st.lastDeliveredSeq < ev.seq
        · simp only [hB, Bool.false_eq_true, ↓reduceIte, hLt, positiveSeqs_append] at hx ⊢
          have hSing : positiveSeqs [ev] = [ev.seq] := by simp [positiveSeqs, hZero]
          rw [hSing] at hx
          simp only [List.mem_append, List.mem_singleton] at hx
          cases hx with
          | inl hOld => exact Nat.le_of_lt (Nat.lt_of_le_of_lt (hLe x hOld) hLt)
          | inr hEq => omega
        · simp only [hB, Bool.false_eq_true, ↓reduceIte, hLt] at hx ⊢
          exact hLe x hx

/-- Duplicate-freedom across replay-to-live handoff: all delivered positive-`seq` events
    have strictly increasing sequence numbers. -/
theorem replayAndDrain_positive_seqs_strictly_increasing (replayCursor : Nat)
    (queuedLive postReplayLive : List BufferedSyncEvent) :
    (positiveSeqs (replayAndDrain replayCursor queuedLive postReplayLive).delivered).Pairwise (· < ·) :=
  (deliverSyncEvents_strictly_increasing
    { lastDeliveredSeq := replayCursor, delivered := [] }
    (queuedLive ++ postReplayLive)
    List.Pairwise.nil
    (by intro _ h; simp [positiveSeqs] at h)).1

/-- Flush buffered live events that arrived while unfocused/replaying against a
    snapshot already caught up to `cursor`: keep every event with `seq > cursor`
    in arrival order. -/
def flushUnfocusedBuffer (cursor : Nat) (buffered : List BufferedSyncEvent) :
    List BufferedSyncEvent :=
  buffered.filter (fun ev => decide (cursor < ev.seq))

/-- Membership losslessness: every buffered event strictly newer than `cursor`
    is present in the flushed output, and no stale event (`seq ≤ cursor`) leaks. -/
theorem unfocused_buffer_lossless (cursor : Nat) (buffered : List BufferedSyncEvent)
    (ev : BufferedSyncEvent) :
    ev ∈ flushUnfocusedBuffer cursor buffered ↔ (ev ∈ buffered ∧ cursor < ev.seq) := by
  simp [flushUnfocusedBuffer]

/-- Order-preserving losslessness: if every buffered event has `seq > cursor`,
    flushing returns the exact buffered sequence with zero drops or reorders. -/
theorem unfocused_buffer_exact_when_all_fresh (cursor : Nat) (buffered : List BufferedSyncEvent)
    (hFresh : ∀ ev ∈ buffered, cursor < ev.seq) :
    flushUnfocusedBuffer cursor buffered = buffered := by
  simp [flushUnfocusedBuffer]
  exact fun ev hv => hFresh ev hv

/-! ### Two-Sided Mutant Refutation Witnesses -/

/-- Mutant 1: buggy client overwrites buffer with only the latest delta chunk instead of appending. -/
def mutantOverwriteDelta (acc : String) (deltas : List String) : String :=
  deltas.foldl (fun _ d => d) acc

theorem mutant_overwrite_delta_refuted :
    ∃ acc deltas, mutantOverwriteDelta acc deltas ≠ snapshotAfterDeltas acc deltas := by
  refine ⟨"", ["hello ", "world"], ?_⟩
  decide

/-- Mutant 2: buggy client drops the final trailing delta chunk before settling. -/
def mutantDropLastDelta (acc : String) (deltas : List String) : String :=
  deltas.dropLast.foldl (fun s d => s ++ d) acc

theorem mutant_drop_last_delta_refuted :
    ∃ acc deltas, mutantDropLastDelta acc deltas ≠ snapshotAfterDeltas acc deltas := by
  refine ⟨"", ["hello ", "world"], ?_⟩
  decide

/-- Mutant 3 (pre-F2 handoff bug): filters `queuedLive` by `replayCursor`, but emits
    `postReplayLive` unconditionally without checking `lastDeliveredSeq`. -/
def mutantNoWatermarkPostReplay (replayCursor : Nat)
    (queuedLive postReplayLive : List BufferedSyncEvent) : List BufferedSyncEvent :=
  (deliverSyncEvents { lastDeliveredSeq := replayCursor, delivered := [] } queuedLive).delivered ++
    postReplayLive

theorem mutant_no_watermark_duplicates_stale_refuted :
    ∃ replayCursor queuedLive postReplayLive ev,
      ev ∈ mutantNoWatermarkPostReplay replayCursor queuedLive postReplayLive ∧
      0 < ev.seq ∧ ev.seq ≤ replayCursor := by
  refine ⟨3, [], [⟨3, "lo"⟩, ⟨4, " world"⟩], ⟨3, "lo"⟩, ?_⟩
  decide

/-- Mutant 4: off-by-one flusher (`cursor + 1 < ev.seq`) drops `seq == cursor + 1`. -/
def mutantOffByOneUnfocused (cursor : Nat) (buffered : List BufferedSyncEvent) :
    List BufferedSyncEvent :=
  buffered.filter (fun ev => decide (cursor + 1 < ev.seq))

theorem mutant_off_by_one_unfocused_refuted :
    ∃ cursor buffered ev,
      (ev ∈ buffered ∧ cursor < ev.seq) ∧ ev ∉ mutantOffByOneUnfocused cursor buffered := by
  refine ⟨1, [⟨2, "live"⟩, ⟨3, "next"⟩], ⟨2, "live"⟩, ?_⟩
  decide

/-- Positive witness trace covering incremental folding, watermark suppression, and unfocused flush. -/
example :
    foldTextDeltas "" ["hel", "lo ", "world"] = "hello world" ∧
    replayAndDrain 3 [] [⟨3, "lo"⟩, ⟨4, " world"⟩] =
      { lastDeliveredSeq := 4, delivered := [⟨4, " world"⟩] } ∧
    flushUnfocusedBuffer 1 [⟨1, "old"⟩, ⟨2, "b"⟩, ⟨3, "c"⟩] = [⟨2, "b"⟩, ⟨3, "c"⟩] := by
  decide

end OrbCore.Spec.SyncDelta

/-
  OrbClient.Spec: Two-Layer Non-Tautological Specifications (`0 import Lean`, `0 sorryAx`)
  for Client-Side `OrbWire` Projection, Stream Checkpoint, Mission Sync Cursor &
  Bounded Slice Frame Gates (`OrbClient`).

  Every scalar gate is proved equivalent (`MetaGateSpec`, `ProjectionStability`,
  `ConservedResource`) to an independent domain model over lexicographic cursor orderings
  and natural-number bundle budgets rather than mirroring the gate's boolean formula.
-/
namespace OrbClient.Spec

/-- Sound, complete, non-vacuous, tight decision gate combinator. -/
structure MetaGateSpec (Input : Type) (Safe : Input → Prop) where
  gate       : Input → Bool
  sound      : ∀ x, gate x = true → Safe x
  complete   : ∀ x, Safe x → gate x = true
  posWitness : Input
  negWitness : Input
  nonVacuous : gate posWitness = true
  tight      : gate negWitness = false

theorem MetaGateSpec.rejects_unsafe {Input : Type} {Safe : Input → Prop}
    (M : MetaGateSpec Input Safe) (x : Input) (h_unsafe : ¬ Safe x) :
    M.gate x = false := by
  cases h : M.gate x with
  | false => rfl
  | true => exact False.elim (h_unsafe (M.sound x h))

/-- Layer-I `ConservedResource` meta-specification: admitted assets stay within byte budget. -/
structure ConservedResource (Input : Type) where
  admit        : Input → Bool
  withinBudget : Input → Prop
  conserved    : ∀ x, admit x = true → withinBudget x

/-- Projection stability contract over admissible client inputs (`ProjectionStability`). -/
structure ProjectionStability (Input Out : Type) where
  project     : Input → Out
  validIn     : Input → Bool
  stable      : Input → Out → Bool
  preserves   : ∀ x, validIn x = true → stable x (project x) = true
  posWitness  : Input
  negWitness  : Input
  validPos    : validIn posWitness = true
  invalidNeg  : validIn negWitness = false

/-- Total bounded slice parser contract (`TotalSliceParserSpec`). -/
structure TotalSliceParserSpec (Out : Type) where
  maxCap     : Nat
  parse      : ByteArray → Option Out
  byteLen    : Out → Nat
  bounded    : ∀ raw out, parse raw = some out → byteLen out ≤ maxCap
  posRaw     : ByteArray
  negRaw     : ByteArray
  nonVacuous : (parse posRaw).isSome = true
  tight      : (parse negRaw).isNone = true

private theorem u8_eq_of_toNat (a : UInt8) (n : Nat) (hn : n < 256) (h : a.toNat = n) :
    a = UInt8.ofNat n := by
  apply UInt8.eq_of_toBitVec_eq
  apply BitVec.eq_of_toNat_eq
  have hm : (UInt8.ofNat n).toBitVec.toNat = n := by
    change n % 256 = n
    omega
  change a.toNat = _
  omega

private theorem u64_eq_of_toNat_eq (a b : UInt64) (h : a.toNat = b.toNat) : a = b :=
  UInt64.eq_of_toBitVec_eq (BitVec.eq_of_toNat_eq h)

private theorem bit_gate_eq_zero {c : Bool} (hf : ((if c then (1 : UInt8) else 0) == 1) = false) :
    (if c then (1 : UInt8) else 0) = 0 := by
  cases c <;> simp_all

/-! ### 1. Client Sync Cursor Monotonicity & Epoch Fence Gate -/

/-- Strict lexicographic ordering on `(epoch, seq)` pairs over `Nat`. -/
def LexStrictCursorLt (ep1 sq1 ep2 sq2 : Nat) : Prop :=
  ep1 < ep2 ∨ (ep1 = ep2 ∧ sq1 < sq2)

structure ClientSyncCursorCheck where
  epochs : UInt64 × UInt64
  seqs   : UInt64 × UInt64
  flags  : UInt8 × UInt8
  deriving Repr, DecidableEq

/-- Independent sync-cursor monotonicity specification:
    frame checksum/wire structure is valid (`frameValid = 1`), session auth is verified (`authOk = 1`),
    the incoming epoch is positive (`1 ≤ incomingEpoch`), and `(localEpoch, localSeq)` strictly
    precedes `(incomingEpoch, incomingSeq)` under `LexStrictCursorLt`. -/
def ClientSyncCursorDomainSafe (c : ClientSyncCursorCheck) : Prop :=
  c.flags.1.toNat = 1 ∧
  c.flags.2.toNat = 1 ∧
  1 ≤ c.epochs.2.toNat ∧
  LexStrictCursorLt c.epochs.1.toNat c.seqs.1.toNat c.epochs.2.toNat c.seqs.2.toNat

@[inline, export orb_client_verify_sync_cursor]
def verifyClientSyncCursor
    (localEpoch : UInt64)
    (incomingEpoch : UInt64)
    (localSeq : UInt64)
    (incomingSeq : UInt64)
    (frameValid : UInt8)
    (authOk : UInt8) : UInt8 :=
  if frameValid == 1 &&
     authOk == 1 &&
     incomingEpoch > 0 &&
     (localEpoch < incomingEpoch || (localEpoch == incomingEpoch && localSeq < incomingSeq)) then 1
  else 0

def clientSyncCursorMetaGate : MetaGateSpec ClientSyncCursorCheck ClientSyncCursorDomainSafe where
  gate c :=
    verifyClientSyncCursor
      c.epochs.1 c.epochs.2
      c.seqs.1 c.seqs.2
      c.flags.1 c.flags.2 == 1
  sound c h := by
    rcases c with ⟨⟨le, ie⟩, ⟨ls, isq⟩, ⟨fv, ao⟩⟩
    change (verifyClientSyncCursor le ie ls isq fv ao == 1) = true at h
    dsimp [ClientSyncCursorDomainSafe, LexStrictCursorLt]
    unfold verifyClientSyncCursor at h
    cases hc :
        (fv == 1 &&
         ao == 1 &&
         ie > 0 &&
         (le < ie || (le == ie && ls < isq)))
    · rw [hc] at h; contradiction
    · simp only [Bool.and_eq_true, Bool.or_eq_true, gt_iff_lt,
        decide_eq_true_eq, beq_iff_eq] at hc
      rcases hc with ⟨⟨⟨hfv, hao⟩, hie⟩, hlex⟩
      have hieN : 0 < ie.toNat := UInt64.lt_iff_toNat_lt.mp hie
      refine ⟨by subst hfv; rfl, by subst hao; rfl, by omega, ?_⟩
      rcases hlex with hlt | ⟨heq, hslt⟩
      · exact Or.inl (UInt64.lt_iff_toNat_lt.mp hlt)
      · exact Or.inr ⟨by subst heq; rfl, UInt64.lt_iff_toNat_lt.mp hslt⟩
  complete c h := by
    rcases c with ⟨⟨le, ie⟩, ⟨ls, isq⟩, ⟨fv, ao⟩⟩
    change (verifyClientSyncCursor le ie ls isq fv ao == 1) = true
    dsimp [ClientSyncCursorDomainSafe, LexStrictCursorLt] at h
    rcases h with ⟨hfv, hao, hie, hlex⟩
    unfold verifyClientSyncCursor
    have hfvB : (fv == 1) = true := by rw [beq_iff_eq]; exact u8_eq_of_toNat fv 1 (by omega) hfv
    have haoB : (ao == 1) = true := by rw [beq_iff_eq]; exact u8_eq_of_toNat ao 1 (by omega) hao
    have hieB : ie > 0 := by apply UInt64.lt_iff_toNat_lt.mpr; change 0 < ie.toNat; omega
    rcases hlex with hlt | ⟨heq, hslt⟩
    · have hltB : le < ie := UInt64.lt_iff_toNat_lt.mpr hlt
      simp [hfvB, haoB, hieB, hltB]
    · have heqB : (le == ie) = true := by rw [beq_iff_eq]; exact u64_eq_of_toNat_eq le ie heq
      have hsltB : ls < isq := UInt64.lt_iff_toNat_lt.mpr hslt
      simp [hfvB, haoB, hieB, heqB, hsltB]
  posWitness := { epochs := (3, 3), seqs := (41, 42), flags := (1, 1) }
  negWitness := { epochs := (3, 3), seqs := (42, 42), flags := (1, 1) }
  nonVacuous := by decide
  tight := by decide

theorem client_sync_cursor_irreflexive (ep sq : UInt64) (fv ao : UInt8) :
    verifyClientSyncCursor ep ep sq sq fv ao = 0 := by
  have hbad : ¬ ClientSyncCursorDomainSafe ⟨(ep, ep), (sq, sq), (fv, ao)⟩ := by
    rintro ⟨_, _, _, hlex⟩
    dsimp [LexStrictCursorLt] at hlex
    rcases hlex with hlt | ⟨_, hslt⟩ <;> omega
  have hf := clientSyncCursorMetaGate.rejects_unsafe ⟨(ep, ep), (sq, sq), (fv, ao)⟩ hbad
  unfold clientSyncCursorMetaGate at hf; dsimp at hf
  unfold verifyClientSyncCursor at hf ⊢
  exact bit_gate_eq_zero hf

/-! ### 2. Live/Replay Transcript Projection Invariance (`ProjectionStability`) -/

structure TranscriptProjInput where
  counts    : UInt32 × UInt32
  metaFlags : UInt8 × UInt8
  deriving Repr, DecidableEq

structure TranscriptProjOut where
  visibleEntries : UInt32
  thinkingActive : UInt8
  deriving Repr, DecidableEq

/-- Replay-invariant projection: `metaFlags.2` (`isReplayFromLog`) never alters visible state. -/
@[inline, export orb_client_project_transcript_counts]
def projectTranscript (inp : TranscriptProjInput) : TranscriptProjOut :=
  let total := inp.counts.1 + inp.counts.2
  let thinking : UInt8 := if inp.metaFlags.1 == 1 then 1 else 0
  { visibleEntries := total, thinkingActive := thinking }

def validTranscriptProjInput (inp : TranscriptProjInput) : Bool :=
  inp.counts.1 ≤ 65536 && inp.counts.2 ≤ 65536 && inp.metaFlags.1 ≤ 1 && inp.metaFlags.2 ≤ 1

def stableTranscriptProj (inp : TranscriptProjInput) (out : TranscriptProjOut) : Bool :=
  if inp.metaFlags.2 ≤ 1 then
    let flipped : TranscriptProjInput := { inp with metaFlags := (inp.metaFlags.1, 1 - inp.metaFlags.2) }
    out == projectTranscript flipped &&
      out.thinkingActive == inp.metaFlags.1 &&
      out.thinkingActive ≤ 1 &&
      out.visibleEntries.toNat == inp.counts.1.toNat + inp.counts.2.toNat
  else
    false

def transcriptProjectionStability : ProjectionStability TranscriptProjInput TranscriptProjOut where
  project := projectTranscript
  validIn := validTranscriptProjInput
  stable := stableTranscriptProj
  preserves x h := by
    rcases x with ⟨⟨c1, c2⟩, ⟨f1, f2⟩⟩
    unfold validTranscriptProjInput at h
    simp only [Bool.and_eq_true, decide_eq_true_eq] at h
    rcases h with ⟨⟨⟨hc1, hc2⟩, hf1⟩, hf2⟩
    have hc1N : c1.toNat ≤ 65536 := UInt32.le_iff_toNat_le.mp hc1
    have hc2N : c2.toNat ≤ 65536 := UInt32.le_iff_toNat_le.mp hc2
    have hf1N : f1.toNat ≤ 1 := UInt8.le_iff_toNat_le.mp hf1
    have hsum : (c1 + c2).toNat = c1.toNat + c2.toNat := by
      rw [UInt32.toNat_add, Nat.mod_eq_of_lt]
      omega
    have hf1_cases : f1 = 0 ∨ f1 = 1 := by
      rcases Nat.le_one_iff_eq_zero_or_eq_one.mp hf1N with hz | ho
      · exact Or.inl (u8_eq_of_toNat f1 0 (by omega) hz)
      · exact Or.inr (u8_eq_of_toNat f1 1 (by omega) ho)
    unfold stableTranscriptProj projectTranscript
    rcases hf1_cases with rfl | rfl <;> simp [hf2, hsum]
  posWitness := { counts := (12, 4), metaFlags := (1, 0) }
  negWitness := { counts := (90000, 4), metaFlags := (1, 0) }
  validPos := by decide
  invalidNeg := by decide

theorem transcript_projection_replay_invariant
    (inp : TranscriptProjInput) :
    projectTranscript { inp with metaFlags := (inp.metaFlags.1, 0) } =
      projectTranscript { inp with metaFlags := (inp.metaFlags.1, 1) } := by
  rfl

/-! ### 3. Eager Bundle Budget & Lazy Chunk Isolation Gate (`check-bundle.mjs` invariant) -/

structure BundleBudgetCheck where
  sizes : UInt64 × UInt64
  flags : UInt8 × UInt8
  deriving Repr, DecidableEq

/-- Independent `ConservedResource` bundle specification over `Nat` headroom:
    the app builds as a single entry (`singleAppEntry = 1`) with zero eager heavy vendor chunks
    (`hasEagerHeavyVendor = 0`), a strictly positive budget (`1 ≤ budgetBytes`), and a non-negative
    byte slack `slackBytes : Nat` satisfying `eagerBytes + slackBytes = budgetBytes`. -/
def BundleBudgetDomainSafe (b : BundleBudgetCheck) : Prop :=
  b.flags.1.toNat = 1 ∧
  b.flags.2.toNat = 0 ∧
  1 ≤ b.sizes.2.toNat ∧
  ∃ slackBytes : Nat, b.sizes.1.toNat + slackBytes = b.sizes.2.toNat

@[inline, export orb_client_verify_bundle_budget]
def verifyBundleBudget
    (eagerBytes : UInt64)
    (budgetBytes : UInt64)
    (singleAppEntry : UInt8)
    (hasEagerHeavyVendor : UInt8) : UInt8 :=
  if singleAppEntry == 1 &&
     hasEagerHeavyVendor == 0 &&
     budgetBytes > 0 &&
     eagerBytes ≤ budgetBytes then 1
  else 0

def bundleBudgetMetaGate : MetaGateSpec BundleBudgetCheck BundleBudgetDomainSafe where
  gate b :=
    verifyBundleBudget b.sizes.1 b.sizes.2 b.flags.1 b.flags.2 == 1
  sound b h := by
    rcases b with ⟨⟨eB, bB⟩, ⟨se, hv⟩⟩
    change (verifyBundleBudget eB bB se hv == 1) = true at h
    dsimp [BundleBudgetDomainSafe]
    unfold verifyBundleBudget at h
    cases hc : (se == 1 && hv == 0 && bB > 0 && eB ≤ bB)
    · rw [hc] at h; contradiction
    · simp only [Bool.and_eq_true, gt_iff_lt, decide_eq_true_eq, beq_iff_eq] at hc
      rcases hc with ⟨⟨⟨hse, hhv⟩, hbpos⟩, hle⟩
      have hbN : 0 < bB.toNat := UInt64.lt_iff_toNat_lt.mp hbpos
      have hleN : eB.toNat ≤ bB.toNat := UInt64.le_iff_toNat_le.mp hle
      refine ⟨by subst hse; rfl, by subst hhv; rfl, by omega, bB.toNat - eB.toNat, ?_⟩
      omega
  complete b h := by
    rcases b with ⟨⟨eB, bB⟩, ⟨se, hv⟩⟩
    change (verifyBundleBudget eB bB se hv == 1) = true
    dsimp [BundleBudgetDomainSafe] at h
    rcases h with ⟨hse, hhv, hbpos, slack, hslack⟩
    unfold verifyBundleBudget
    have hseB : (se == 1) = true := by rw [beq_iff_eq]; exact u8_eq_of_toNat se 1 (by omega) hse
    have hhvB : (hv == 0) = true := by rw [beq_iff_eq]; exact u8_eq_of_toNat hv 0 (by omega) hhv
    have hbB : bB > 0 := by apply UInt64.lt_iff_toNat_lt.mpr; change 0 < bB.toNat; omega
    have hleB : eB ≤ bB := by apply UInt64.le_iff_toNat_le.mpr; omega
    simp [hseB, hhvB, hbB, hleB]
  posWitness := { sizes := (980000, 1177600), flags := (1, 0) }
  negWitness := { sizes := (980000, 1177600), flags := (1, 1) }
  nonVacuous := by decide
  tight := by decide

def bundleBudgetConserved : ConservedResource BundleBudgetCheck where
  admit := bundleBudgetMetaGate.gate
  withinBudget b := b.sizes.1.toNat ≤ b.sizes.2.toNat
  conserved b h := by
    rcases bundleBudgetMetaGate.sound b h with ⟨_, _, _, slack, hslack⟩
    omega

theorem bundle_budget_rejects_overbudget (eB bB : UInt64) (se hv : UInt8)
    (h_over : bB.toNat < eB.toNat) :
    verifyBundleBudget eB bB se hv = 0 := by
  have hbad : ¬ BundleBudgetDomainSafe ⟨(eB, bB), (se, hv)⟩ := by
    rintro ⟨_, _, _, slack, hslack⟩
    dsimp at hslack
    omega
  have hf := bundleBudgetMetaGate.rejects_unsafe ⟨(eB, bB), (se, hv)⟩ hbad
  unfold bundleBudgetMetaGate at hf; dsimp at hf
  unfold verifyBundleBudget at hf ⊢
  exact bit_gate_eq_zero hf

/-! ### 4. Bounded `OrbWire` Client Patch Frame Parser (`TotalSliceParserSpec`, `<= 64 KiB`) -/

/-- Decoded `OrbWire` client patch envelope carrying both verified `schema` (`1..255`) and `payload` (`1..65535` bytes). -/
structure OrbClientPatchFrame where
  schema  : UInt16
  payload : ByteArray
  deriving DecidableEq

/-- Parse an 8-byte `OrbWire` client patch envelope:
    magic `"ORBP"` (`0x4F, 0x52, 0x42, 0x50`), 2-byte schema (`1..255`), 2-byte big-endian payload length (`1..65535`). -/
def parseOrbClientPatch (raw : ByteArray) : Option OrbClientPatchFrame :=
  if raw.size < 9 then none
  else if raw.get! 0 != 0x4F || raw.get! 1 != 0x52 || raw.get! 2 != 0x42 || raw.get! 3 != 0x50 then
    none
  else
    let schema := ((raw.get! 4).toUInt16 <<< 8) ||| (raw.get! 5).toUInt16
    let payLen := (((raw.get! 6).toNat) <<< 8) ||| (raw.get! 7).toNat
    if 1 ≤ schema && schema ≤ 255 && 1 ≤ payLen && payLen ≤ 65535 && 8 + payLen == raw.size then
      some { schema := schema, payload := raw.extract 8 (8 + payLen) }
    else
      none

def orbClientPatchParserSpec : TotalSliceParserSpec OrbClientPatchFrame where
  maxCap := 65535
  parse := parseOrbClientPatch
  byteLen f := f.payload.size
  bounded raw out h := by
    unfold parseOrbClientPatch at h
    split at h
    · contradiction
    · split at h
      · contradiction
      · dsimp at h
        split at h
        · rename_i h_cond
          simp only [Bool.and_eq_true, decide_eq_true_eq, beq_iff_eq] at h_cond
          rcases h_cond with ⟨⟨⟨⟨_, _⟩, _⟩, h_max⟩, h_len⟩
          injection h with h_eq
          subst h_eq
          simp [ByteArray.size_extract, h_len]
          omega
        · contradiction
  posRaw := ByteArray.mk #[0x4F, 0x52, 0x42, 0x50, 0x00, 0x01, 0x00, 0x02, 0x7B, 0x7D]
  negRaw := ByteArray.mk #[0x4F, 0x52, 0x42, 0x58, 0x00, 0x01, 0x00, 0x02, 0x7B, 0x7D]
  nonVacuous := by decide
  tight := by decide

theorem orb_client_patch_bounded
    (raw : ByteArray) (out : OrbClientPatchFrame)
    (h : parseOrbClientPatch raw = some out) :
    1 ≤ out.schema.toNat ∧ out.schema.toNat ≤ 255 ∧ 1 ≤ out.payload.size ∧ out.payload.size ≤ 65535 := by
  unfold parseOrbClientPatch at h
  split at h
  · contradiction
  · split at h
    · contradiction
    · dsimp at h
      split at h
      · rename_i h_cond
        simp only [Bool.and_eq_true, decide_eq_true_eq, beq_iff_eq] at h_cond
        rcases h_cond with ⟨⟨⟨⟨hs1, hs2⟩, hp1⟩, hp2⟩, h_len⟩
        have hs1N : 1 ≤ out.schema.toNat := by
          injection h with h_eq; subst h_eq; exact UInt16.le_iff_toNat_le.mp hs1
        have hs2N : out.schema.toNat ≤ 255 := by
          injection h with h_eq; subst h_eq; exact UInt16.le_iff_toNat_le.mp hs2
        injection h with h_eq
        subst h_eq
        refine ⟨hs1N, hs2N, ?_, ?_⟩ <;> (simp [ByteArray.size_extract, h_len]; omega)
      · contradiction

/-! ### 5. Category C6: Client Projection & Merge Contracts (Plain Idiomatic Lean 4) -/

/-! #### 5.1 Confirmed Title Monotonic Merge (`12abcab54` / `3f1bec668`) -/

/-- Merge an incoming title/timestamp pair into the current client title state.
    A stamped/confirmed title (`curUpdatedAt = some curTs`) is never overwritten by
    an unstamped (`none`) or strictly older (`incTs < curTs`) response. -/
def mergeConfirmedTitle
    (curTitle : String) (curUpdatedAt : Option Nat)
    (incomingTitle : String) (incomingUpdatedAt : Option Nat) : String × Option Nat :=
  match curUpdatedAt, incomingUpdatedAt with
  | some curTs, none => (curTitle, some curTs)
  | some curTs, some incTs =>
    if incTs < curTs then (curTitle, some curTs)
    else (incomingTitle, some incTs)
  | none, inc => (incomingTitle, inc)

/-- Observable contract for confirmed title merging over the four mutually exclusive
    `(curUpdatedAt, incomingUpdatedAt)` cases. -/
def ConfirmedTitleMergeContract
    (mergeFn : String → Option Nat → String → Option Nat → String × Option Nat) : Prop :=
  (∀ curTitle curTs incomingTitle,
    mergeFn curTitle (some curTs) incomingTitle none = (curTitle, some curTs)) ∧
  (∀ curTitle curTs incomingTitle incTs,
    incTs < curTs →
    mergeFn curTitle (some curTs) incomingTitle (some incTs) = (curTitle, some curTs)) ∧
  (∀ curTitle curTs incomingTitle incTs,
    curTs ≤ incTs →
    mergeFn curTitle (some curTs) incomingTitle (some incTs) = (incomingTitle, some incTs)) ∧
  (∀ curTitle incomingTitle incUpdatedAt,
    mergeFn curTitle none incomingTitle incUpdatedAt = (incomingTitle, incUpdatedAt))

theorem mergeConfirmedTitle_preserves_confirmed_against_unstamped_and_older
    (curTitle incomingTitle : String) (curTs : Nat) (incomingUpdatedAt : Option Nat)
    (hStale : match incomingUpdatedAt with
      | none => True
      | some incTs => incTs < curTs) :
    mergeConfirmedTitle curTitle (some curTs) incomingTitle incomingUpdatedAt =
      (curTitle, some curTs) := by
  cases incomingUpdatedAt with
  | none => rfl
  | some incTs =>
    dsimp at hStale
    simp [mergeConfirmedTitle, hStale]

theorem mergeConfirmedTitle_accepts_newer_or_equal_stamped
    (curTitle incomingTitle : String) (curTs incTs : Nat)
    (hFresh : curTs ≤ incTs) :
    mergeConfirmedTitle curTitle (some curTs) incomingTitle (some incTs) =
      (incomingTitle, some incTs) := by
  have hNotLt : ¬ incTs < curTs := Nat.not_lt.mpr hFresh
  simp [mergeConfirmedTitle, hNotLt]

theorem mergeConfirmedTitle_upgrades_unstamped
    (curTitle incomingTitle : String) (incUpdatedAt : Option Nat) :
    mergeConfirmedTitle curTitle none incomingTitle incUpdatedAt =
      (incomingTitle, incUpdatedAt) := by
  rfl

theorem mergeConfirmedTitle_satisfies_contract :
    ConfirmedTitleMergeContract mergeConfirmedTitle := by
  refine ⟨?_, ?_, ?_, ?_⟩
  · intro curTitle curTs incomingTitle
    exact mergeConfirmedTitle_preserves_confirmed_against_unstamped_and_older
      curTitle incomingTitle curTs none trivial
  · intro curTitle curTs incomingTitle incTs hOlder
    exact mergeConfirmedTitle_preserves_confirmed_against_unstamped_and_older
      curTitle incomingTitle curTs (some incTs) hOlder
  · intro curTitle curTs incomingTitle incTs hFresh
    exact mergeConfirmedTitle_accepts_newer_or_equal_stamped
      curTitle incomingTitle curTs incTs hFresh
  · intro curTitle incomingTitle incUpdatedAt
    exact mergeConfirmedTitle_upgrades_unstamped curTitle incomingTitle incUpdatedAt

theorem confirmedTitleContract_blocks_unstamped_overwrite
    (mergeFn : String → Option Nat → String → Option Nat → String × Option Nat)
    (hSpec : ConfirmedTitleMergeContract mergeFn)
    (curTitle incomingTitle : String) (curTs : Nat) :
    (mergeFn curTitle (some curTs) incomingTitle none).1 = curTitle := by
  rw [hSpec.1 curTitle curTs incomingTitle]

/-- Realistic mutant (`3f1bec668`): checks `incTs < curTs` when both timestamps are present,
    but falls through and overwrites a confirmed title when the incoming response is unstamped. -/
def mergeTitleUnstampedOverwriteMutant
    (curTitle : String) (curUpdatedAt : Option Nat)
    (incomingTitle : String) (incomingUpdatedAt : Option Nat) : String × Option Nat :=
  match curUpdatedAt, incomingUpdatedAt with
  | some curTs, some incTs =>
    if incTs < curTs then (curTitle, some curTs)
    else (incomingTitle, some incTs)
  | _, inc => (incomingTitle, inc)

theorem mergeTitleUnstampedOverwriteMutant_overwrites_confirmed :
    mergeTitleUnstampedOverwriteMutant "Final title" (some 1763452800000) "Draft title" none =
      ("Draft title", none) := by
  rfl

theorem mergeTitleUnstampedOverwriteMutant_not_contract :
    ¬ ConfirmedTitleMergeContract mergeTitleUnstampedOverwriteMutant := by
  intro hSpec
  have h := hSpec.1 "Final title" 1763452800000 "Draft title"
  have hMut : mergeTitleUnstampedOverwriteMutant "Final title" (some 1763452800000) "Draft title" none =
      ("Draft title", none) := rfl
  rw [hMut] at h
  have hSnd := congrArg Prod.snd h
  cases hSnd

/-! #### 5.2 Queued Messages vs. Active Transcript Deduplication (`#2269` / `#2231`) -/

/-- Filter queued follow-up IDs against IDs already visible in the active transcript,
    preserving order and returning only IDs strictly disjoint from `transcriptIds`. -/
def filterQueuedAgainstTranscript (queuedIds transcriptIds : List String) : List String :=
  queuedIds.filter (fun id => !transcriptIds.contains id)

/-- Observable contract for queue-vs-transcript deduplication: exact membership difference
    plus FIFO order and multiplicity preservation (`Sublist queuedIds`). -/
def QueuedTranscriptDisjointContract
    (filterFn : List String → List String → List String) : Prop :=
  (∀ queuedIds transcriptIds id,
    id ∈ filterFn queuedIds transcriptIds ↔ id ∈ queuedIds ∧ id ∉ transcriptIds) ∧
  (∀ queuedIds transcriptIds,
    (filterFn queuedIds transcriptIds).Sublist queuedIds)

theorem filterQueuedAgainstTranscript_mem_iff
    (queuedIds transcriptIds : List String) (id : String) :
    id ∈ filterQueuedAgainstTranscript queuedIds transcriptIds ↔
      id ∈ queuedIds ∧ id ∉ transcriptIds := by
  unfold filterQueuedAgainstTranscript
  rw [List.mem_filter]
  constructor
  · rintro ⟨hInQ, hNotInT⟩
    refine ⟨hInQ, ?_⟩
    intro hInT
    have hContains : transcriptIds.contains id = true :=
      List.contains_iff_exists_mem_beq.mpr ⟨id, hInT, beq_self_eq_true id⟩
    rw [hContains] at hNotInT
    cases hNotInT
  · rintro ⟨hInQ, hNotInT⟩
    refine ⟨hInQ, ?_⟩
    cases hContains : transcriptIds.contains id with
    | false => rfl
    | true =>
      rcases List.contains_iff_exists_mem_beq.mp hContains with ⟨y, hyMem, hyEq⟩
      have hEq : id = y := beq_iff_eq.mp hyEq
      subst hEq
      exact False.elim (hNotInT hyMem)

theorem filterQueuedAgainstTranscript_sublist
    (queuedIds transcriptIds : List String) :
    (filterQueuedAgainstTranscript queuedIds transcriptIds).Sublist queuedIds :=
  List.filter_sublist

theorem filterQueuedAgainstTranscript_disjoint
    (queuedIds transcriptIds : List String) (id : String)
    (hMem : id ∈ filterQueuedAgainstTranscript queuedIds transcriptIds) :
    id ∉ transcriptIds :=
  ((filterQueuedAgainstTranscript_mem_iff queuedIds transcriptIds id).mp hMem).2

theorem filterQueuedAgainstTranscript_satisfies_contract :
    QueuedTranscriptDisjointContract filterQueuedAgainstTranscript :=
  ⟨filterQueuedAgainstTranscript_mem_iff, filterQueuedAgainstTranscript_sublist⟩

theorem queuedTranscriptContract_blocks_duplicate
    (filterFn : List String → List String → List String)
    (hSpec : QueuedTranscriptDisjointContract filterFn)
    (queuedIds transcriptIds : List String) (id : String)
    (hInTranscript : id ∈ transcriptIds) :
    id ∉ filterFn queuedIds transcriptIds := by
  intro hInFiltered
  exact ((hSpec.1 queuedIds transcriptIds id).mp hInFiltered).2 hInTranscript

/-- Realistic mutant (`#2269`/`#2231`): inspects `transcriptIds` emptiness before filtering
    blank IDs, but forgets to subtract the delivered `transcriptIds` themselves, allowing an
    active transcript user turn to remain in the queue drawer. -/
def filterQueuedNoDedupeMutant (queuedIds transcriptIds : List String) : List String :=
  if transcriptIds.isEmpty then queuedIds else queuedIds.filter (fun id => id != "")

theorem filterQueuedNoDedupeMutant_duplicates_transcript_turn :
    "msg-delivered-1" ∈ filterQueuedNoDedupeMutant ["msg-delivered-1", "draft-next"] ["msg-delivered-1"] ∧
      "msg-delivered-1" ∈ ["msg-delivered-1"] := by
  decide

theorem filterQueuedNoDedupeMutant_not_contract :
    ¬ QueuedTranscriptDisjointContract filterQueuedNoDedupeMutant := by
  intro hSpec
  have hDup : "msg-delivered-1" ∈ filterQueuedNoDedupeMutant ["msg-delivered-1", "draft-next"] ["msg-delivered-1"] := by
    decide
  have hNotIn : "msg-delivered-1" ∉ (["msg-delivered-1"] : List String) :=
    ((hSpec.1 ["msg-delivered-1", "draft-next"] ["msg-delivered-1"] "msg-delivered-1").mp hDup).2
  exact hNotIn (by decide)

/-- Realistic mutant: subtracts transcript IDs accurately but reverses the surviving queue,
    violating FIFO order while keeping exact membership. -/
def filterQueuedReverseMutant (queuedIds transcriptIds : List String) : List String :=
  (filterQueuedAgainstTranscript queuedIds transcriptIds).reverse

theorem filterQueuedReverseMutant_reverses_order :
    filterQueuedReverseMutant ["q-1", "q-2"] [] = ["q-2", "q-1"] := by
  rfl

theorem filterQueuedReverseMutant_not_contract :
    ¬ QueuedTranscriptDisjointContract filterQueuedReverseMutant := by
  intro hSpec
  have hSub := hSpec.2 ["q-1", "q-2"] []
  change (["q-2", "q-1"] : List String).Sublist ["q-1", "q-2"] at hSub
  generalize hL : (["q-2", "q-1"] : List String) = l₁ at hSub
  generalize hR : (["q-1", "q-2"] : List String) = l₂ at hSub
  cases hSub with
  | slnil => cases hL
  | cons _ hTail =>
    injection hR with _ hR'
    subst hL
    subst hR'
    have hLen := hTail.length_le
    simp at hLen
  | cons_cons _ _ =>
    injection hL with h1 _
    injection hR with h2 _
    exact absurd (h1.trans h2.symm) (by decide)

/-- Realistic mutant: subtracts transcript IDs accurately but duplicates surviving entries,
    inflating multiplicity while keeping exact membership. -/
def filterQueuedDuplicateMutant (queuedIds transcriptIds : List String) : List String :=
  let kept := filterQueuedAgainstTranscript queuedIds transcriptIds
  kept ++ kept

theorem filterQueuedDuplicateMutant_inflates_multiplicity :
    filterQueuedDuplicateMutant ["q-1"] [] = ["q-1", "q-1"] := by
  rfl

theorem filterQueuedDuplicateMutant_not_contract :
    ¬ QueuedTranscriptDisjointContract filterQueuedDuplicateMutant := by
  intro hSpec
  have hSub := hSpec.2 ["q-1"] []
  change (["q-1", "q-1"] : List String).Sublist ["q-1"] at hSub
  have hLen := hSub.length_le
  simp at hLen

/-! #### 5.3 Transcript Block Settlement on Terminal / Stopped Missions (`#2212`) -/

inductive TranscriptBlockKind where
  | thinking
  | tool
  | text
  deriving Repr, DecidableEq

structure TranscriptBlock where
  id     : String
  kind   : TranscriptBlockKind
  isOpen : Bool
  deriving Repr, DecidableEq

/-- Terminal, stopped, interrupted, failed, completed, or archived lowercase Core mission
    statuses in which no live turn is executing and all transcript blocks must be settled closed. -/
def isTerminalOrStoppedStatus (missionStatus : String) : Bool :=
  match missionStatus with
  | "stopped"
  | "interrupted"
  | "cancelled"
  | "canceled"
  | "failed"
  | "not_feasible"
  | "error"
  | "errored"
  | "timed_out"
  | "completed"
  | "succeeded"
  | "acknowledged"
  | "archived" => true
  | _ => false

/-- Settle transcript blocks for the current mission status: on any terminal or stopped
    status every block has `isOpen = false`; on live/non-terminal statuses blocks are preserved. -/
def settleBlocksForStatus
    (missionStatus : String) (blocks : List TranscriptBlock) : List TranscriptBlock :=
  if isTerminalOrStoppedStatus missionStatus then
    blocks.map (fun b => { b with isOpen := false })
  else
    blocks

/-- Plain Lean 4 elementwise list relation (equivalent to `List.Forall₂`, defined directly
    to keep `OrbClient.Spec` dependency-free with `0 import Lean`). -/
inductive ListForall₂ {α β : Type} (R : α → β → Prop) : List α → List β → Prop where
  | nil : ListForall₂ R [] []
  | cons {a b l₁ l₂} : R a b → ListForall₂ R l₁ l₂ → ListForall₂ R (a :: l₁) (b :: l₂)

private theorem ListForall₂.length_eq {α β : Type} {R : α → β → Prop} {xs : List α} {ys : List β}
    (h : ListForall₂ R xs ys) : xs.length = ys.length := by
  induction h with
  | nil => rfl
  | cons _ _ ih => simp [ih]

private theorem ListForall₂.mem_right {α β : Type} {R : α → β → Prop} {xs : List α} {ys : List β}
    (h : ListForall₂ R xs ys) {y : β} (hy : y ∈ ys) :
    ∃ x, x ∈ xs ∧ R x y := by
  induction h with
  | nil => cases hy
  | cons hab _ ih =>
    cases hy with
    | head => exact ⟨_, List.Mem.head _, hab⟩
    | tail _ hy' =>
      rcases ih hy' with ⟨x, hx, hxy⟩
      exact ⟨x, List.Mem.tail _ hx, hxy⟩

/-- Observable contract for transcript block settlement:
    1. On any terminal/stopped status, every block is preserved elementwise (`id` and `kind`
       unchanged, in order) with `isOpen = false`.
    2. On non-terminal/live statuses, blocks are returned unchanged. -/
def SettleBlocksContract
    (settleFn : String → List TranscriptBlock → List TranscriptBlock) : Prop :=
  (∀ status blocks,
    isTerminalOrStoppedStatus status = true →
    ListForall₂ (fun b b' => b'.id = b.id ∧ b'.kind = b.kind ∧ b'.isOpen = false)
      blocks (settleFn status blocks)) ∧
  (∀ status blocks,
    isTerminalOrStoppedStatus status = false →
    settleFn status blocks = blocks)

theorem settleBlocksForStatus_forall₂_on_terminal
    (missionStatus : String) (blocks : List TranscriptBlock)
    (hTerm : isTerminalOrStoppedStatus missionStatus = true) :
    ListForall₂ (fun b b' => b'.id = b.id ∧ b'.kind = b.kind ∧ b'.isOpen = false) blocks
      (settleBlocksForStatus missionStatus blocks) := by
  simp only [settleBlocksForStatus, hTerm, ↓reduceIte]
  induction blocks with
  | nil => exact ListForall₂.nil
  | cons b bs ih => exact ListForall₂.cons ⟨rfl, rfl, rfl⟩ ih

theorem settleBlocksForStatus_closes_all_on_terminal
    (missionStatus : String) (blocks : List TranscriptBlock) (b : TranscriptBlock)
    (hTerm : isTerminalOrStoppedStatus missionStatus = true)
    (hMem : b ∈ settleBlocksForStatus missionStatus blocks) :
    b.isOpen = false := by
  simp only [settleBlocksForStatus, hTerm, ↓reduceIte, List.mem_map] at hMem
  rcases hMem with ⟨orig, _, rfl⟩
  rfl

theorem settleBlocksForStatus_preserves_non_terminal
    (missionStatus : String) (blocks : List TranscriptBlock)
    (hLive : isTerminalOrStoppedStatus missionStatus = false) :
    settleBlocksForStatus missionStatus blocks = blocks := by
  simp [settleBlocksForStatus, hLive]

theorem settleBlocksForStatus_satisfies_contract :
    SettleBlocksContract settleBlocksForStatus := by
  refine ⟨?_, ?_⟩
  · intro status blocks hTerm
    exact settleBlocksForStatus_forall₂_on_terminal status blocks hTerm
  · intro status blocks hLive
    exact settleBlocksForStatus_preserves_non_terminal status blocks hLive

theorem settleBlocksContract_preserves_length
    (settleFn : String → List TranscriptBlock → List TranscriptBlock)
    (hSpec : SettleBlocksContract settleFn)
    (status : String) (blocks : List TranscriptBlock) :
    (settleFn status blocks).length = blocks.length := by
  cases hTerm : isTerminalOrStoppedStatus status with
  | true =>
    exact (hSpec.1 status blocks hTerm).length_eq.symm
  | false =>
    rw [hSpec.2 status blocks hTerm]

theorem settleBlocksContract_blocks_open_on_stopped
    (settleFn : String → List TranscriptBlock → List TranscriptBlock)
    (hSpec : SettleBlocksContract settleFn)
    (status : String) (blocks : List TranscriptBlock) (b : TranscriptBlock)
    (hTerm : isTerminalOrStoppedStatus status = true)
    (hMem : b ∈ settleFn status blocks) :
    b.isOpen ≠ true := by
  have hForall := hSpec.1 status blocks hTerm
  rcases hForall.mem_right hMem with ⟨_, _, _, _, hClosed⟩
  rw [hClosed]
  decide

/-- Realistic mutant (`#2212`): closes tool and text blocks on terminal/stopped status
    but forgets to close open thinking blocks when a mission is stopped. -/
def settleBlocksLeavesThinkingOpenOnStoppedMutant
    (missionStatus : String) (blocks : List TranscriptBlock) : List TranscriptBlock :=
  if isTerminalOrStoppedStatus missionStatus then
    blocks.map (fun b =>
      match b.kind with
      | .thinking => b
      | .tool | .text => { b with isOpen := false })
  else
    blocks

theorem settleBlocksLeavesThinkingOpenOnStoppedMutant_leaves_thinking_open :
    ({ id := "think-1", kind := .thinking, isOpen := true } : TranscriptBlock) ∈
      settleBlocksLeavesThinkingOpenOnStoppedMutant "stopped"
        [{ id := "think-1", kind := .thinking, isOpen := true }] := by
  decide

theorem settleBlocksLeavesThinkingOpenOnStoppedMutant_not_contract :
    ¬ SettleBlocksContract settleBlocksLeavesThinkingOpenOnStoppedMutant := by
  intro hSpec
  have hTerm : isTerminalOrStoppedStatus "stopped" = true := by decide
  have hForall := hSpec.1 "stopped" [{ id := "think-1", kind := .thinking, isOpen := true }] hTerm
  change ListForall₂ _ _ ([{ id := "think-1", kind := .thinking, isOpen := true }] : List TranscriptBlock) at hForall
  cases hForall with
  | cons hHead _ =>
    cases hHead.2.2

/-- Realistic mutant: closes every block on terminal/stopped status while keeping list length,
    but wipes each block's `id` and `kind` into a generic closed placeholder. -/
def settleBlocksWipesMetadataMutant
    (missionStatus : String) (blocks : List TranscriptBlock) : List TranscriptBlock :=
  if isTerminalOrStoppedStatus missionStatus then
    blocks.map (fun _ => { id := "", kind := .text, isOpen := false })
  else
    blocks

theorem settleBlocksWipesMetadataMutant_wipes_identity :
    settleBlocksWipesMetadataMutant "stopped"
      [{ id := "think-1", kind := .thinking, isOpen := true }] =
      [{ id := "", kind := .text, isOpen := false }] := by
  rfl

theorem settleBlocksWipesMetadataMutant_not_contract :
    ¬ SettleBlocksContract settleBlocksWipesMetadataMutant := by
  intro hSpec
  have hTerm : isTerminalOrStoppedStatus "stopped" = true := by decide
  have hForall := hSpec.1 "stopped" [{ id := "think-1", kind := .thinking, isOpen := true }] hTerm
  change ListForall₂ _ _ ([{ id := "", kind := .text, isOpen := false }] : List TranscriptBlock) at hForall
  cases hForall with
  | cons hHead _ =>
    cases hHead.2.1

/-! #### 5.4 Core Session vs. Upstream Provider 401 Disconnect Policy (`efbee9bf4`) -/

inductive AuthErrorSource where
  | coreSession
  | upstreamProvider
  deriving Repr, DecidableEq

/-- Disconnect the Core session on HTTP 401 ONLY when the 401 came from Core session
    verification (`coreSession`) and Core confirmed the session expired. -/
def shouldDisconnectOn401
    (source : AuthErrorSource) (coreSessionConfirmedExpired : Bool) : Bool :=
  match source with
  | .coreSession => coreSessionConfirmedExpired
  | .upstreamProvider => false

/-- Observable contract for 401 disconnect decisions. -/
def DisconnectOn401Contract
    (policyFn : AuthErrorSource → Bool → Bool) : Prop :=
  ∀ source expired,
    policyFn source expired = true ↔ source = .coreSession ∧ expired = true

theorem upstream_provider_401_never_disconnects
    (coreSessionConfirmedExpired : Bool) :
    shouldDisconnectOn401 .upstreamProvider coreSessionConfirmedExpired = false := by
  rfl

theorem shouldDisconnectOn401_iff
    (source : AuthErrorSource) (coreSessionConfirmedExpired : Bool) :
    shouldDisconnectOn401 source coreSessionConfirmedExpired = true ↔
      source = .coreSession ∧ coreSessionConfirmedExpired = true := by
  cases source <;> cases coreSessionConfirmedExpired <;> simp [shouldDisconnectOn401]

theorem shouldDisconnectOn401_satisfies_contract :
    DisconnectOn401Contract shouldDisconnectOn401 :=
  shouldDisconnectOn401_iff

theorem disconnectOn401Contract_blocks_upstream_disconnect
    (policyFn : AuthErrorSource → Bool → Bool)
    (hSpec : DisconnectOn401Contract policyFn)
    (coreSessionConfirmedExpired : Bool) :
    policyFn .upstreamProvider coreSessionConfirmedExpired = false := by
  cases h : policyFn .upstreamProvider coreSessionConfirmedExpired with
  | false => rfl
  | true =>
    have hBad := (hSpec .upstreamProvider coreSessionConfirmedExpired).mp h
    cases hBad.1

/-- Realistic mutant (`efbee9bf4`): disconnects immediately whenever an upstream provider
    returns HTTP 401 without first confirming Core session expiry. -/
def disconnectOnUpstream401Mutant
    (source : AuthErrorSource) (coreSessionConfirmedExpired : Bool) : Bool :=
  match source with
  | .coreSession => coreSessionConfirmedExpired
  | .upstreamProvider => true

theorem disconnectOnUpstream401Mutant_disconnects_provider :
    disconnectOnUpstream401Mutant .upstreamProvider false = true := by
  rfl

theorem disconnectOnUpstream401Mutant_not_contract :
    ¬ DisconnectOn401Contract disconnectOnUpstream401Mutant := by
  intro hSpec
  have hBad := (hSpec .upstreamProvider false).mp disconnectOnUpstream401Mutant_disconnects_provider
  cases hBad.1

end OrbClient.Spec

/-
  OrbBin.Spec: Two-Layer Non-Tautological Specifications (`0 import Lean`, `0 sorryAx`)
  for Wave 1 Companion Binaries (`fido-agent-proxy`, `orb-privd`, `orb-sudo`, `lean-mesh`,
  `palomactl`, `sandboxed-mcp`, `workspace-mcp`, `desktop-mcp`, `automation-manager-mcp`).

  Every unboxed scalar gate is proved equivalent (`MetaGateSpec`, `ScopedAuthority`,
  `ConservedResource`) to an independent domain model over typed protocol ADTs and
  natural-number resource invariants rather than mirroring the gate's boolean formula.
-/
import OrbBin.AcpGoal

namespace OrbBin.Spec

open OrbBin.AcpGoal

/-- Universal 4-property Meta-Gate specification bundle (`sound`, `complete`,
    `posWitness`, `negWitness`, `nonVacuous`, `tight`). -/
structure MetaGateSpec (Input : Type) (Safe : Input → Prop) where
  gate       : Input → Bool
  sound      : ∀ x, gate x = true → Safe x
  complete   : ∀ x, Safe x → gate x = true
  posWitness : Input
  negWitness : Input
  nonVacuous : gate posWitness = true
  tight      : gate negWitness = false

theorem MetaGateSpec.rejects_unsafe {Input : Type} {Safe : Input → Prop}
    (M : MetaGateSpec Input Safe) (x : Input) (h_bad : ¬ Safe x) :
    M.gate x = false :=
  Bool.eq_false_iff.mpr (fun h_ok => h_bad (M.sound x h_ok))

/-- Layer-I `ScopedAuthority` meta-specification: admitted operations respect key/token scope. -/
structure ScopedAuthority (Input : Type) where
  admit      : Input → Bool
  scopeValid : Input → Prop
  sound      : ∀ x, admit x = true → scopeValid x

/-- Layer-I `ConservedResource` meta-specification: admitted frames respect byte & slot budgets. -/
structure ConservedResource (Input : Type) where
  admit        : Input → Bool
  withinBudget : Input → Prop
  conserved    : ∀ x, admit x = true → withinBudget x

/-- Total bounded wire-frame parser specification (`0` panics, bounded output). -/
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

private theorem bit_gate_eq_zero {c : Bool} (hf : ((if c then (1 : UInt8) else 0) == 1) = false) :
    (if c then (1 : UInt8) else 0) = 0 := by
  cases c <;> simp_all

/-! ### 1. SSH Agent Frame & FIDO SK Sign Gate (`fido-agent-proxy`) -/

/-- Draft-miller-ssh-agent §4.5 message classification (`13 = SSH_AGENTC_SIGN_REQUEST`). -/
inductive SshAgentAction where
  | signRequest
  | nonSignMessage (code : Nat)
  deriving Repr, DecidableEq

def SshAgentAction.classify (msgType : Nat) : SshAgentAction :=
  if msgType = 13 then .signRequest else .nonSignMessage msgType

def maxSshAgentPayloadBytes : Nat := 256 * 1024

structure SshSignCheck where
  frameLen     : UInt32
  msgType      : UInt8
  isSkKey      : UInt8
  fidoApproved : UInt8
  hasUpstream  : UInt8
  deriving Repr, DecidableEq

/-- Independent SSH agent FIDO policy domain model:
    payload size lies in `[1, 256 KiB]`, an upstream SSH agent socket is present,
    and whenever `SshAgentAction.classify` is `.signRequest` on an `sk-ssh-*` key (`isSkKey = 1`),
    explicit FIDO Touch approval (`fidoApproved = 1`) is present. -/
def SshSignDomainSafe (c : SshSignCheck) : Prop :=
  1 ≤ c.frameLen.toNat ∧
  c.frameLen.toNat ≤ maxSshAgentPayloadBytes ∧
  c.hasUpstream.toNat = 1 ∧
  (SshAgentAction.classify c.msgType.toNat = .signRequest →
    c.isSkKey.toNat = 1 →
    c.fidoApproved.toNat = 1)

@[inline, export orb_bin_verify_ssh_sign_forward]
def verifySshSignForward
    (frameLen : UInt32) (msgType isSkKey fidoApproved hasUpstream : UInt8) : UInt8 :=
  if 1 ≤ frameLen && frameLen ≤ 262144 &&
     hasUpstream == 1 &&
     (!(msgType == 13 && isSkKey == 1) || fidoApproved == 1) then 1 else 0

def sshSignMetaGate : MetaGateSpec SshSignCheck SshSignDomainSafe where
  gate c := verifySshSignForward c.frameLen c.msgType c.isSkKey c.fidoApproved c.hasUpstream == 1
  sound c h := by
    rcases c with ⟨fL, mT, isSk, fido, up⟩
    change (verifySshSignForward fL mT isSk fido up == 1) = true at h
    dsimp [SshSignDomainSafe]
    unfold verifySshSignForward at h
    have hc :
        (1 ≤ fL && fL ≤ 262144 &&
         up == 1 &&
         (!(mT == 13 && isSk == 1) || fido == 1)) = true := by
      cases hb :
          (1 ≤ fL && fL ≤ 262144 &&
           up == 1 &&
           (!(mT == 13 && isSk == 1) || fido == 1))
      · rw [hb] at h; contradiction
      · rfl
    simp only [Bool.and_eq_true, Bool.or_eq_true, Bool.not_eq_true',
      decide_eq_true_eq, beq_iff_eq] at hc
    rcases hc with ⟨⟨⟨hf1, hf2⟩, hup⟩, hpol⟩
    refine ⟨UInt32.le_iff_toNat_le.mp hf1, UInt32.le_iff_toNat_le.mp hf2, by subst hup; rfl, ?_⟩
    intro hAct hSk
    have hm13 : mT.toNat = 13 := by
      unfold SshAgentAction.classify at hAct
      split at hAct
      · assumption
      · contradiction
    have hmEq : mT = 13 := u8_eq_of_toNat mT 13 (by omega) hm13
    have hSkEq : isSk = 1 := u8_eq_of_toNat isSk 1 (by omega) hSk
    rcases hpol with hNot | hFido
    · simp [hmEq, hSkEq] at hNot
    · subst hFido; rfl
  complete c h := by
    rcases c with ⟨fL, mT, isSk, fido, up⟩
    change (verifySshSignForward fL mT isSk fido up == 1) = true
    dsimp [SshSignDomainSafe] at h
    rcases h with ⟨hf1, hf2, hup, hpol⟩
    unfold verifySshSignForward
    have hfGe : 1 ≤ fL := by apply UInt32.le_iff_toNat_le.mpr; change 1 ≤ fL.toNat; omega
    have hfLe : fL ≤ 262144 := by
      apply UInt32.le_iff_toNat_le.mpr; change fL.toNat ≤ 262144
      unfold maxSshAgentPayloadBytes at hf2; omega
    have hupEq : (up == 1) = true := by
      rw [beq_iff_eq]; exact u8_eq_of_toNat up 1 (by omega) hup
    cases hsk : (mT == 13 && isSk == 1)
    · simp [hfGe, hfLe, hupEq]
    · simp only [Bool.and_eq_true, beq_iff_eq] at hsk
      rcases hsk with ⟨hmEq, hSkEq⟩
      have hAct : SshAgentAction.classify mT.toNat = .signRequest := by
        subst hmEq; rfl
      have hFidoN : fido.toNat = 1 := hpol hAct (by subst hSkEq; rfl)
      have hFidoEq : (fido == 1) = true := by
        rw [beq_iff_eq]; exact u8_eq_of_toNat fido 1 (by omega) hFidoN
      simp [hfGe, hfLe, hupEq, hFidoEq]
  posWitness := { frameLen := 128, msgType := 13, isSkKey := 1, fidoApproved := 1, hasUpstream := 1 }
  negWitness := { frameLen := 128, msgType := 13, isSkKey := 1, fidoApproved := 0, hasUpstream := 1 }
  nonVacuous := by decide
  tight := by decide

def sshSignScopedAuthority : ScopedAuthority SshSignCheck where
  admit := sshSignMetaGate.gate
  scopeValid := SshSignDomainSafe
  sound := sshSignMetaGate.sound

theorem ssh_sign_rejects_unapproved_sk (frameLen : UInt32) (hasUpstream : UInt8) :
    verifySshSignForward frameLen 13 1 0 hasUpstream = 0 := by
  have hbad : ¬ SshSignDomainSafe ⟨frameLen, 13, 1, 0, hasUpstream⟩ := by
    rintro ⟨_, _, _, hpol⟩
    have hf := hpol rfl rfl
    contradiction
  have hf := sshSignMetaGate.rejects_unsafe ⟨frameLen, 13, 1, 0, hasUpstream⟩ hbad
  unfold sshSignMetaGate at hf; dsimp at hf
  unfold verifySshSignForward at hf ⊢
  exact bit_gate_eq_zero hf

/-- Parse a 4-byte big-endian SSH agent frame header + payload (`1 ≤ len ≤ 262144`). -/
def parseSshAgentFrame (raw : ByteArray) : Option ByteArray :=
  if raw.size < 5 then none
  else
    let b0 := (raw.get! 0).toUInt32
    let b1 := (raw.get! 1).toUInt32
    let b2 := (raw.get! 2).toUInt32
    let b3 := (raw.get! 3).toUInt32
    let frameLen := ((b0 <<< 24) ||| (b1 <<< 16) ||| (b2 <<< 8) ||| b3).toNat
    if 1 ≤ frameLen && frameLen ≤ 262144 && 4 + frameLen ≤ raw.size then
      let sub := raw.extract 4 (4 + frameLen)
      if sub.size ≤ 262144 then some sub else none
    else
      none

def sshAgentFrameParserSpec : TotalSliceParserSpec ByteArray where
  maxCap := 262144
  parse := parseSshAgentFrame
  byteLen := ByteArray.size
  bounded raw out h := by
    unfold parseSshAgentFrame at h
    dsimp only at h
    split at h
    · contradiction
    · split at h
      · split at h
        · rename_i hle
          injection h with heq
          subst heq
          exact hle
        · contradiction
      · contradiction
  posRaw := ByteArray.mk #[0, 0, 0, 1, 11]
  negRaw := ByteArray.mk #[0, 4, 0, 1, 11]
  nonVacuous := by decide
  tight := by decide

/-! ### 2. Scoped MCP Credential Persistence & Secret Delivery Gate (`sandboxed-mcp`) -/

inductive TokenNamespace where
  | ownerOrForeign
  | scopedMcp1
  deriving Repr, DecidableEq

def TokenNamespace.ofFlag (b : Nat) : TokenNamespace :=
  if b = 1 then .scopedMcp1 else .ownerOrForeign

structure McpSecretPersistenceCheck where
  hasMcp1Prefix  : UInt8
  dirIsPrivate   : UInt8
  dirNotSymlink  : UInt8
  fileModeIs0600 : UInt8
  safeEnvName    : UInt8
  deriving Repr, DecidableEq

/-- Independent filesystem & credential-scope domain specification:
    only `.scopedMcp1` tokens may be persisted, inside a private (`0700`) non-symlink
    directory, into an owner-only (`0600`) file with a validated POSIX environment identifier. -/
def McpSecretPersistenceDomainSafe (c : McpSecretPersistenceCheck) : Prop :=
  TokenNamespace.ofFlag c.hasMcp1Prefix.toNat = .scopedMcp1 ∧
  c.dirIsPrivate.toNat = 1 ∧
  c.dirNotSymlink.toNat = 1 ∧
  c.fileModeIs0600.toNat = 1 ∧
  c.safeEnvName.toNat = 1

@[inline, export orb_bin_verify_mcp_secret_persistence]
def verifyMcpSecretPersistence
    (hasMcp1Prefix dirIsPrivate dirNotSymlink fileModeIs0600 safeEnvName : UInt8) : UInt8 :=
  if hasMcp1Prefix == 1 && dirIsPrivate == 1 && dirNotSymlink == 1 &&
     fileModeIs0600 == 1 && safeEnvName == 1 then 1 else 0

def mcpSecretPersistenceMetaGate :
    MetaGateSpec McpSecretPersistenceCheck McpSecretPersistenceDomainSafe where
  gate c := verifyMcpSecretPersistence c.hasMcp1Prefix c.dirIsPrivate c.dirNotSymlink
              c.fileModeIs0600 c.safeEnvName == 1
  sound c h := by
    rcases c with ⟨p, dp, ns, fm, se⟩
    change (verifyMcpSecretPersistence p dp ns fm se == 1) = true at h
    dsimp [McpSecretPersistenceDomainSafe]
    unfold verifyMcpSecretPersistence at h
    cases hc : (p == 1 && dp == 1 && ns == 1 && fm == 1 && se == 1)
    · rw [hc] at h; contradiction
    · simp only [Bool.and_eq_true, beq_iff_eq] at hc
      rcases hc with ⟨⟨⟨⟨hp, hdp⟩, hns⟩, hfm⟩, hse⟩
      subst hp; subst hdp
      subst hns; subst hfm
      subst hse
      exact ⟨rfl, rfl, rfl, rfl, rfl⟩
  complete c h := by
    rcases c with ⟨p, dp, ns, fm, se⟩
    change (verifyMcpSecretPersistence p dp ns fm se == 1) = true
    dsimp [McpSecretPersistenceDomainSafe] at h
    rcases h with ⟨hp, hdp, hns, hfm, hse⟩
    have hpN : p.toNat = 1 := by
      unfold TokenNamespace.ofFlag at hp
      split at hp
      · assumption
      · contradiction
    have hpB : (p == 1) = true := by rw [beq_iff_eq]; exact u8_eq_of_toNat p 1 (by omega) hpN
    have hdpB : (dp == 1) = true := by rw [beq_iff_eq]; exact u8_eq_of_toNat dp 1 (by omega) hdp
    have hnsB : (ns == 1) = true := by rw [beq_iff_eq]; exact u8_eq_of_toNat ns 1 (by omega) hns
    have hfmB : (fm == 1) = true := by rw [beq_iff_eq]; exact u8_eq_of_toNat fm 1 (by omega) hfm
    have hseB : (se == 1) = true := by rw [beq_iff_eq]; exact u8_eq_of_toNat se 1 (by omega) hse
    unfold verifyMcpSecretPersistence
    simp [hpB, hdpB, hnsB, hfmB, hseB]
  posWitness := { hasMcp1Prefix := 1, dirIsPrivate := 1, dirNotSymlink := 1, fileModeIs0600 := 1, safeEnvName := 1 }
  negWitness := { hasMcp1Prefix := 0, dirIsPrivate := 1, dirNotSymlink := 1, fileModeIs0600 := 1, safeEnvName := 1 }
  nonVacuous := by decide
  tight := by decide

theorem mcp_secret_rejects_owner_token (dp ns fm se : UInt8) :
    verifyMcpSecretPersistence 0 dp ns fm se = 0 := by
  have hbad : ¬ McpSecretPersistenceDomainSafe ⟨0, dp, ns, fm, se⟩ := by
    rintro ⟨hp, _, _, _, _⟩
    contradiction
  have hf := mcpSecretPersistenceMetaGate.rejects_unsafe ⟨0, dp, ns, fm, se⟩ hbad
  unfold mcpSecretPersistenceMetaGate at hf; dsimp at hf
  unfold verifyMcpSecretPersistence at hf ⊢
  exact bit_gate_eq_zero hf

/-! ### 3. Bounded Stdio JSON-RPC 2.0 Frame Gate (`sandboxed-mcp` & companion MCP servers) -/

def maxStdioJsonRpcBytes : Nat := 1024 * 1024
def maxConcurrentJsonRpcSlots : Nat := 64

structure StdioJsonRpcFrameCheck where
  lineBytes    : UInt64
  nonEmptyTrim : UInt8
  inFlight     : UInt32
  maxInFlight  : UInt32
  deriving Repr, DecidableEq

/-- Independent `ConservedResource` domain specification over `Nat` byte & concurrency budgets:
    frame size is in `[1, 1 MiB]`, trimmed JSON payload is non-empty, configured concurrency cap
    is in `[1, 64]`, and admitting one more request (`inFlight + 1`) stays within `maxInFlight`. -/
def StdioJsonRpcDomainSafe (c : StdioJsonRpcFrameCheck) : Prop :=
  1 ≤ c.lineBytes.toNat ∧
  c.lineBytes.toNat ≤ maxStdioJsonRpcBytes ∧
  c.nonEmptyTrim.toNat = 1 ∧
  1 ≤ c.maxInFlight.toNat ∧
  c.maxInFlight.toNat ≤ maxConcurrentJsonRpcSlots ∧
  c.inFlight.toNat + 1 ≤ c.maxInFlight.toNat

@[inline, export orb_bin_verify_stdio_jsonrpc_frame]
def verifyStdioJsonRpcFrame
    (lineBytes : UInt64) (nonEmptyTrim : UInt8) (inFlight maxInFlight : UInt32) : UInt8 :=
  if 1 ≤ lineBytes && lineBytes ≤ 1048576 &&
     nonEmptyTrim == 1 &&
     1 ≤ maxInFlight && maxInFlight ≤ 64 &&
     inFlight < maxInFlight then 1 else 0

def stdioJsonRpcFrameMetaGate :
    MetaGateSpec StdioJsonRpcFrameCheck StdioJsonRpcDomainSafe where
  gate c := verifyStdioJsonRpcFrame c.lineBytes c.nonEmptyTrim c.inFlight c.maxInFlight == 1
  sound c h := by
    rcases c with ⟨lB, neT, inF, maxF⟩
    change (verifyStdioJsonRpcFrame lB neT inF maxF == 1) = true at h
    dsimp [StdioJsonRpcDomainSafe]
    unfold verifyStdioJsonRpcFrame at h
    cases hc :
        (1 ≤ lB && lB ≤ 1048576 &&
         neT == 1 &&
         1 ≤ maxF && maxF ≤ 64 &&
         inF < maxF)
    · rw [hc] at h; contradiction
    · simp only [Bool.and_eq_true, decide_eq_true_eq, beq_iff_eq] at hc
      rcases hc with ⟨⟨⟨⟨⟨hl1, hl2⟩, hne⟩, hm1⟩, hm2⟩, hlt⟩
      have hltN : inF.toNat < maxF.toNat := UInt32.lt_iff_toNat_lt.mp hlt
      refine ⟨UInt64.le_iff_toNat_le.mp hl1, UInt64.le_iff_toNat_le.mp hl2,
        by subst hne; rfl, UInt32.le_iff_toNat_le.mp hm1, UInt32.le_iff_toNat_le.mp hm2, ?_⟩
      omega
  complete c h := by
    rcases c with ⟨lB, neT, inF, maxF⟩
    change (verifyStdioJsonRpcFrame lB neT inF maxF == 1) = true
    dsimp [StdioJsonRpcDomainSafe] at h
    rcases h with ⟨hl1, hl2, hne, hm1, hm2, hslot⟩
    unfold verifyStdioJsonRpcFrame
    have hlGe : 1 ≤ lB := by apply UInt64.le_iff_toNat_le.mpr; change 1 ≤ lB.toNat; omega
    have hlLe : lB ≤ 1048576 := by
      apply UInt64.le_iff_toNat_le.mpr; change lB.toNat ≤ 1048576
      unfold maxStdioJsonRpcBytes at hl2; omega
    have hneEq : (neT == 1) = true := by
      rw [beq_iff_eq]; exact u8_eq_of_toNat neT 1 (by omega) hne
    have hmGe : 1 ≤ maxF := by apply UInt32.le_iff_toNat_le.mpr; change 1 ≤ maxF.toNat; omega
    have hmLe : maxF ≤ 64 := by
      apply UInt32.le_iff_toNat_le.mpr; change maxF.toNat ≤ 64
      unfold maxConcurrentJsonRpcSlots at hm2; omega
    have hLt : inF < maxF := by
      apply UInt32.lt_iff_toNat_lt.mpr; omega
    simp [hlGe, hlLe, hneEq, hmGe, hmLe, hLt]
  posWitness := { lineBytes := 256, nonEmptyTrim := 1, inFlight := 0, maxInFlight := 8 }
  negWitness := { lineBytes := 1048577, nonEmptyTrim := 1, inFlight := 0, maxInFlight := 8 }
  nonVacuous := by decide
  tight := by decide

def stdioJsonRpcConserved : ConservedResource StdioJsonRpcFrameCheck where
  admit := stdioJsonRpcFrameMetaGate.gate
  withinBudget c := c.lineBytes.toNat ≤ maxStdioJsonRpcBytes ∧ c.inFlight.toNat + 1 ≤ c.maxInFlight.toNat
  conserved c h := by
    rcases stdioJsonRpcFrameMetaGate.sound c h with ⟨_, hl2, _, _, _, hslot⟩
    exact ⟨hl2, hslot⟩

theorem stdio_jsonrpc_rejects_saturated_pool (lB : UInt64) (neT : UInt8) (cap : UInt32) :
    verifyStdioJsonRpcFrame lB neT cap cap = 0 := by
  have hbad : ¬ StdioJsonRpcDomainSafe ⟨lB, neT, cap, cap⟩ := by
    rintro ⟨_, _, _, _, _, hslot⟩
    change cap.toNat + 1 ≤ cap.toNat at hslot
    omega
  have hf := stdioJsonRpcFrameMetaGate.rejects_unsafe ⟨lB, neT, cap, cap⟩ hbad
  unfold stdioJsonRpcFrameMetaGate at hf; dsimp at hf
  unfold verifyStdioJsonRpcFrame at hf ⊢
  exact bit_gate_eq_zero hf

/-! ### 4. Control MCP Receipt Settlement vs Action Outcome (`SM-22`) -/

/-- Durable action outcome, distinct from whether `wait_actions` may wake. -/
inductive McpActionOutcomeKind where
  | pending
  | accepted
  | rejected
  | uncertainReconciliationRequired
  deriving Repr, DecidableEq

def McpActionOutcomeKind.toWire : McpActionOutcomeKind → String
  | .pending => "pending"
  | .accepted => "accepted"
  | .rejected => "rejected"
  | .uncertainReconciliationRequired => "reconciliation_required"

structure McpActionOutcomeCheck where
  receiptStatus    : UInt8
  acceptedTag      : UInt8
  stateTag         : UInt8
  transportDropped : UInt8
  hasResult        : UInt8
  deriving Repr, DecidableEq

/-- Receipt status independent of the packed gate: queued and running/dispatching are not yet settled. -/
def receiptIsOpen (status : Nat) : Bool :=
  status == 0 || status == 1

/-- `accepted:"unknown"`, `state:"reconciliation_required"`, or a dropped mutation transport. -/
def receiptNeedsReconcile (status accepted state drop : Nat) : Bool :=
  drop == 1 || accepted == 3 || state == 4 || status == 4

/-- Independent durable outcome. Success is only an explicit completed result without rejection or
    reconciliation; reconciliation is never success and is distinct from a rejected result. -/
def classifyMcpActionOutcome (c : McpActionOutcomeCheck) : McpActionOutcomeKind :=
  if receiptNeedsReconcile c.receiptStatus.toNat c.acceptedTag.toNat c.stateTag.toNat c.transportDropped.toNat then
    .uncertainReconciliationRequired
  else if receiptIsOpen c.receiptStatus.toNat then
    .pending
  else if c.receiptStatus.toNat == 2 && c.hasResult.toNat == 1 &&
          decide (c.acceptedTag.toNat ≤ 1) && c.stateTag.toNat != 3 then
    .accepted
  else
    .rejected

/-- A canonical observation whose durable outcome is `Accepted`: the wait may wake, a fresh retry
    is forbidden, and reconciliation evidence is absent. -/
def McpActionOutcomeDomainSafe (c : McpActionOutcomeCheck) : Prop :=
  c.receiptStatus.toNat ≤ 5 ∧ c.acceptedTag.toNat ≤ 3 ∧ c.stateTag.toNat ≤ 4 ∧
  c.transportDropped.toNat ≤ 1 ∧ c.hasResult.toNat ≤ 1 ∧
  classifyMcpActionOutcome c = .accepted

@[inline, export orb_bin_verify_mcp_action_outcome]
def verifyMcpActionOutcome
    (receiptStatus acceptedTag stateTag transportDropped hasResult : UInt8) : UInt32 :=
  let canonical : Bool :=
    receiptStatus ≤ 5 && acceptedTag ≤ 3 && stateTag ≤ 4 &&
    transportDropped ≤ 1 && hasResult ≤ 1
  let reconciliation : Bool :=
    transportDropped == 1 || acceptedTag == 3 || stateTag == 4 || receiptStatus == 4
  let pending : Bool := receiptStatus == 0 || receiptStatus == 1
  let acceptedOk : Bool :=
    receiptStatus == 2 && hasResult == 1 && acceptedTag ≤ 1 && stateTag != 3
  let outcome : UInt32 :=
    if !canonical then 2
    else if reconciliation then 3
    else if pending then 0
    else if acceptedOk then 1
    else 2
  let settled : UInt32 :=
    if canonical && (reconciliation || !pending) then 256 else 0
  let success : UInt32 := if outcome == 1 then 65536 else 0
  let freshRetry : UInt32 :=
    if canonical && outcome == 2 && transportDropped == 0 && acceptedTag != 3 then 16777216 else 0
  outcome ||| settled ||| success ||| freshRetry

private theorem u8_le_of_toNat_le (a b : UInt8) (h : a.toNat ≤ b.toNat) : a ≤ b :=
  UInt8.le_iff_toNat_le.mpr h

private def mcpWord (rs acc st drop res : UInt8) : UInt32 :=
  verifyMcpActionOutcome rs acc st drop res

private theorem mcpWord_noncanonical (rs acc st drop res : UInt8)
    (hc : (decide (rs ≤ 5) && decide (acc ≤ 3) && decide (st ≤ 4) &&
      decide (drop ≤ 1) && decide (res ≤ 1)) = false) :
    mcpWord rs acc st drop res = 2 := by
  unfold mcpWord verifyMcpActionOutcome
  simp [hc]

private theorem mcpWord_reconcile (rs acc st drop res : UInt8)
    (hc : (decide (rs ≤ 5) && decide (acc ≤ 3) && decide (st ≤ 4) &&
      decide (drop ≤ 1) && decide (res ≤ 1)) = true)
    (hrec : (drop == 1 || acc == 3 || st == 4 || rs == 4) = true) :
    mcpWord rs acc st drop res = 259 := by
  unfold mcpWord verifyMcpActionOutcome
  simp [hc, hrec]; decide

private theorem mcpWord_pending (rs acc st drop res : UInt8)
    (hc : (decide (rs ≤ 5) && decide (acc ≤ 3) && decide (st ≤ 4) &&
      decide (drop ≤ 1) && decide (res ≤ 1)) = true)
    (hrec : (drop == 1 || acc == 3 || st == 4 || rs == 4) = false)
    (hpend : (rs == 0 || rs == 1) = true) :
    mcpWord rs acc st drop res = 0 := by
  unfold mcpWord verifyMcpActionOutcome
  simp [hc, hrec, hpend]

private theorem mcpWord_rejected (rs acc st drop res : UInt8)
    (hc : (decide (rs ≤ 5) && decide (acc ≤ 3) && decide (st ≤ 4) &&
      decide (drop ≤ 1) && decide (res ≤ 1)) = true)
    (hrec : (drop == 1 || acc == 3 || st == 4 || rs == 4) = false)
    (hpend : (rs == 0 || rs == 1) = false)
    (hok : (rs == 2 && res == 1 && decide (acc ≤ 1) && st != 3) = false)
    (hd0 : (drop == 0 && acc != 3) = true) :
    mcpWord rs acc st drop res = 16777474 := by
  unfold mcpWord verifyMcpActionOutcome
  simp [hc, hrec, hpend, hok, hd0]; decide

private theorem mcpWord_rejected_no_retry (rs acc st drop res : UInt8)
    (hc : (decide (rs ≤ 5) && decide (acc ≤ 3) && decide (st ≤ 4) &&
      decide (drop ≤ 1) && decide (res ≤ 1)) = true)
    (hrec : (drop == 1 || acc == 3 || st == 4 || rs == 4) = false)
    (hpend : (rs == 0 || rs == 1) = false)
    (hok : (rs == 2 && res == 1 && decide (acc ≤ 1) && st != 3) = false)
    (hd0 : (drop == 0 && acc != 3) = false) :
    mcpWord rs acc st drop res = 258 := by
  unfold mcpWord verifyMcpActionOutcome
  simp [hc, hrec, hpend, hok, hd0]; decide

private theorem mcpWord_accepted (rs acc st drop res : UInt8)
    (hc : (decide (rs ≤ 5) && decide (acc ≤ 3) && decide (st ≤ 4) &&
      decide (drop ≤ 1) && decide (res ≤ 1)) = true)
    (hrec : (drop == 1 || acc == 3 || st == 4 || rs == 4) = false)
    (hpend : (rs == 0 || rs == 1) = false)
    (hok : (rs == 2 && res == 1 && decide (acc ≤ 1) && st != 3) = true) :
    mcpWord rs acc st drop res = 65793 := by
  unfold mcpWord verifyMcpActionOutcome
  simp [hc, hrec, hpend, hok]; decide

def mcpActionOutcomeMetaGate : MetaGateSpec McpActionOutcomeCheck McpActionOutcomeDomainSafe where
  gate c :=
    let w := mcpWord c.receiptStatus c.acceptedTag c.stateTag c.transportDropped c.hasResult
    (w &&& 255) == 1 && ((w >>> 8) &&& 1) == 1 && ((w >>> 16) &&& 1) == 1 && ((w >>> 24) &&& 1) == 0
  sound c h := by
    rcases c with ⟨rs, acc, st, drop, res⟩
    change ((mcpWord rs acc st drop res &&& 255) == 1 &&
      ((mcpWord rs acc st drop res >>> 8) &&& 1) == 1 &&
      ((mcpWord rs acc st drop res >>> 16) &&& 1) == 1 &&
      ((mcpWord rs acc st drop res >>> 24) &&& 1) == 0) = true at h
    dsimp [McpActionOutcomeDomainSafe]
    cases hc : (decide (rs ≤ 5) && decide (acc ≤ 3) && decide (st ≤ 4) && decide (drop ≤ 1) && decide (res ≤ 1))
    · rw [mcpWord_noncanonical rs acc st drop res hc] at h
      exact absurd h (by decide)
    · cases hrec : (drop == 1 || acc == 3 || st == 4 || rs == 4) with
      | true =>
        rw [mcpWord_reconcile rs acc st drop res hc hrec] at h
        exact absurd h (by decide)
      | false =>
        cases hpend : (rs == 0 || rs == 1) with
        | true =>
          rw [mcpWord_pending rs acc st drop res hc hrec hpend] at h
          exact absurd h (by decide)
        | false =>
          cases hok : (rs == 2 && res == 1 && decide (acc ≤ 1) && st != 3) with
          | false =>
            cases hd0 : (drop == 0 && acc != 3) with
            | false =>
              rw [mcpWord_rejected_no_retry rs acc st drop res hc hrec hpend hok hd0] at h
              exact absurd h (by decide)
            | true =>
              rw [mcpWord_rejected rs acc st drop res hc hrec hpend hok hd0] at h
              exact absurd h (by decide)
          | true =>
            rw [mcpWord_accepted rs acc st drop res hc hrec hpend hok] at h
            simp only [Bool.and_eq_true, decide_eq_true_eq] at hc
            rcases hc with ⟨⟨⟨⟨hrs, hacc⟩, hst⟩, hdrop⟩, hres⟩
            refine ⟨UInt8.le_iff_toNat_le.mp hrs, UInt8.le_iff_toNat_le.mp hacc,
              UInt8.le_iff_toNat_le.mp hst, UInt8.le_iff_toNat_le.mp hdrop,
              UInt8.le_iff_toNat_le.mp hres, ?_⟩
            simp only [Bool.or_eq_false_iff, beq_eq_false_iff_ne, ne_eq] at hrec hpend
            simp only [Bool.and_eq_true, beq_iff_eq, bne_iff_ne, decide_eq_true_eq] at hok
            rcases hrec with ⟨⟨⟨hdN, haN⟩, hsN⟩, _⟩
            rcases hpend with ⟨_, _⟩
            rcases hok with ⟨⟨⟨hr2, hres1⟩, hacc1⟩, hst3⟩
            unfold classifyMcpActionOutcome receiptNeedsReconcile receiptIsOpen
            subst hr2; subst hres1
            have hdNat : drop.toNat ≠ 1 := fun e => hdN (u8_eq_of_toNat drop 1 (by decide) e)
            have haNat : acc.toNat ≠ 3 := fun e => haN (u8_eq_of_toNat acc 3 (by decide) e)
            have hsNat : st.toNat ≠ 4 := fun e => hsN (u8_eq_of_toNat st 4 (by decide) e)
            have hst3Nat : st.toNat ≠ 3 := fun e => hst3 (u8_eq_of_toNat st 3 (by decide) e)
            have haccNat : acc.toNat ≤ 1 := UInt8.le_iff_toNat_le.mp hacc1
            simp [beq_iff_eq, bne_iff_ne, hdNat, haNat, hsNat, hst3Nat, haccNat]
  complete c h := by
    rcases c with ⟨rs, acc, st, drop, res⟩
    dsimp [McpActionOutcomeDomainSafe] at h
    rcases h with ⟨hrs, hacc, hst, hdrop, hres, hkind⟩
    change ((mcpWord rs acc st drop res &&& 255) == 1 &&
      ((mcpWord rs acc st drop res >>> 8) &&& 1) == 1 &&
      ((mcpWord rs acc st drop res >>> 16) &&& 1) == 1 &&
      ((mcpWord rs acc st drop res >>> 24) &&& 1) == 0) = true
    have hrsB : rs ≤ 5 := u8_le_of_toNat_le rs 5 (by change rs.toNat ≤ 5; omega)
    have haccB : acc ≤ 3 := u8_le_of_toNat_le acc 3 (by change acc.toNat ≤ 3; omega)
    have hstB : st ≤ 4 := u8_le_of_toNat_le st 4 (by change st.toNat ≤ 4; omega)
    have hdropB : drop ≤ 1 := u8_le_of_toNat_le drop 1 (by change drop.toNat ≤ 1; omega)
    have hresB : res ≤ 1 := u8_le_of_toNat_le res 1 (by change res.toNat ≤ 1; omega)
    have hc : (decide (rs ≤ 5) && decide (acc ≤ 3) && decide (st ≤ 4) && decide (drop ≤ 1) && decide (res ≤ 1)) = true := by
      simp [hrsB, haccB, hstB, hdropB, hresB]
    unfold classifyMcpActionOutcome receiptNeedsReconcile receiptIsOpen at hkind
    cases hrecN : (drop.toNat == 1 || acc.toNat == 3 || st.toNat == 4 || rs.toNat == 4)
    · rw [hrecN] at hkind; dsimp at hkind
      cases hpendN : (rs.toNat == 0 || rs.toNat == 1)
      · rw [hpendN] at hkind; dsimp at hkind
        cases hokN : (rs.toNat == 2 && res.toNat == 1 && decide (acc.toNat ≤ 1) && st.toNat != 3)
        · rw [hokN] at hkind; contradiction
        · simp only [Bool.or_eq_false_iff, beq_eq_false_iff_ne, ne_eq] at hrecN hpendN
          simp only [Bool.and_eq_true, beq_iff_eq, bne_iff_ne, decide_eq_true_eq] at hokN
          rcases hrecN with ⟨⟨⟨hdN, haN⟩, hsN⟩, hr4⟩
          rcases hpendN with ⟨hr0, hr1⟩
          rcases hokN with ⟨⟨⟨hr2, hres1⟩, hacc1⟩, hst3⟩
          have hrecB : (drop == 1 || acc == 3 || st == 4 || rs == 4) = false := by
            simp [beq_eq_false_iff_ne, ne_eq]
            exact ⟨⟨⟨fun e => hdN (congrArg UInt8.toNat e), fun e => haN (congrArg UInt8.toNat e)⟩,
              fun e => hsN (congrArg UInt8.toNat e)⟩, fun e => hr4 (congrArg UInt8.toNat e)⟩
          have hpendB : (rs == 0 || rs == 1) = false := by
            simp [beq_eq_false_iff_ne, ne_eq]
            exact ⟨fun e => hr0 (congrArg UInt8.toNat e), fun e => hr1 (congrArg UInt8.toNat e)⟩
          have hacc1B : acc ≤ 1 := u8_le_of_toNat_le acc 1 (by change acc.toNat ≤ 1; omega)
          have hokB : (rs == 2 && res == 1 && decide (acc ≤ 1) && st != 3) = true := by
            have hr2E : rs = 2 := u8_eq_of_toNat rs 2 (by decide) hr2
            have hres1E : res = 1 := u8_eq_of_toNat res 1 (by decide) hres1
            have hst3B : (st != 3) = true := bne_iff_ne.mpr (fun e => hst3 (congrArg UInt8.toNat e))
            simp [hr2E, hres1E, hacc1B, hst3B]
          rw [mcpWord_accepted rs acc st drop res hc hrecB hpendB hokB]
          decide
      · rw [hpendN] at hkind; contradiction
    · rw [hrecN] at hkind; contradiction
  posWitness := { receiptStatus := 2, acceptedTag := 1, stateTag := 2, transportDropped := 0, hasResult := 1 }
  negWitness := { receiptStatus := 2, acceptedTag := 3, stateTag := 4, transportDropped := 0, hasResult := 1 }
  nonVacuous := by decide
  tight := by decide

theorem mcp_outcome_reconciliation_not_accepted
    (rs acc st drop res : UInt8)
    (h : drop == 1 || acc == 3 || st == 4 || rs == 4) :
    (verifyMcpActionOutcome rs acc st drop res &&& 255) ≠ 1 := by
  change (mcpWord rs acc st drop res &&& 255) ≠ 1
  cases hc : (decide (rs ≤ 5) && decide (acc ≤ 3) && decide (st ≤ 4) && decide (drop ≤ 1) && decide (res ≤ 1))
  · rw [mcpWord_noncanonical rs acc st drop res hc]; decide
  · rw [mcpWord_reconcile rs acc st drop res hc h]; decide

/-! ### 5. Generation-Fenced External Stdio MCP Lifecycle (`SM-22`) -/

/-- External MCP child connection state. -/
inductive McpConnState where
  | disconnected
  | connecting
  | connected
  | errored
  deriving Repr, DecidableEq

def McpConnState.toNat : McpConnState → Nat
  | .disconnected => 0
  | .connecting => 1
  | .connected => 2
  | .errored => 3

structure McpStdioLifecycleCheck where
  connState   : UInt8
  activeGen   : UInt64
  eventGen    : UInt64
  toolsListOk : UInt8
  childExited : UInt8
  deriving Repr, DecidableEq

/-- Generation fence: an event older than the active generation, or from another generation, is ignored. -/
def stdioEventIgnored (active event : Nat) : Bool :=
  decide (event < active) || event != active

/-- Next connection after one lifecycle event. Stale generations keep the current state. A matching
    child exit leaves `Connecting`/`Connected`. A failed tools/list while `Connecting` becomes `Error`. -/
def stepMcpStdio (c : McpStdioLifecycleCheck) : McpConnState :=
  if stdioEventIgnored c.activeGen.toNat c.eventGen.toNat then
    match c.connState.toNat with
    | 1 => .connecting
    | 2 => .connected
    | 3 => .errored
    | _ => .disconnected
  else if c.childExited.toNat == 1 && (c.connState.toNat == 1 || c.connState.toNat == 2) then
    .disconnected
  else if c.connState.toNat == 1 && c.toolsListOk.toNat == 0 && c.childExited.toNat == 0 then
    .errored
  else
    match c.connState.toNat with
    | 1 => .connecting
    | 2 => .connected
    | 3 => .errored
    | _ => .disconnected

/-- The child must be reaped exactly when the active generation exits or its refresh handshake fails. -/
def stdioMustReap (c : McpStdioLifecycleCheck) : Bool :=
  !stdioEventIgnored c.activeGen.toNat c.eventGen.toNat &&
    ((c.childExited.toNat == 1 && (c.connState.toNat == 1 || c.connState.toNat == 2)) ||
      (c.connState.toNat == 1 && c.toolsListOk.toNat == 0 && c.childExited.toNat == 0))

/-- Canonical observations whose next state is not `Connected`: either the generation is stale, or
    the active generation has exited or failed its tools/list handshake and must be reaped. -/
def McpStdioLifecycleDomainSafe (c : McpStdioLifecycleCheck) : Prop :=
  c.connState.toNat ≤ 3 ∧ c.toolsListOk.toNat ≤ 1 ∧ c.childExited.toNat ≤ 1 ∧
  (stepMcpStdio c).toNat ≠ McpConnState.connected.toNat ∧
  (stdioMustReap c = true ∨ stdioEventIgnored c.activeGen.toNat c.eventGen.toNat = true)

@[inline, export orb_bin_verify_mcp_stdio_step]
def verifyMcpStdioLifecycleStep
    (connState : UInt8) (activeGen eventGen : UInt64) (toolsListOk childExited : UInt8) : UInt32 :=
  let canonical : Bool := connState ≤ 3 && toolsListOk ≤ 1 && childExited ≤ 1
  let current : Bool := eventGen == activeGen
  let stale : Bool := eventGen < activeGen
  let exitNow : Bool := current && childExited == 1 && (connState == 1 || connState == 2)
  let refreshFail : Bool := current && connState == 1 && toolsListOk == 0 && childExited == 0
  let nextState : UInt32 :=
    if !canonical then 3
    else if stale || !current then connState.toUInt32
    else if exitNow then 0
    else if refreshFail then 3
    else connState.toUInt32
  let reap : UInt32 := if canonical && (exitNow || refreshFail) then 256 else 0
  let ignore : UInt32 := if canonical && (stale || !current) then 65536 else 0
  nextState ||| reap ||| ignore

private def stdioWord (cs : UInt8) (ag eg : UInt64) (ok ex : UInt8) : UInt32 :=
  verifyMcpStdioLifecycleStep cs ag eg ok ex

private theorem stdioWord_noncanonical (cs : UInt8) (ag eg : UInt64) (ok ex : UInt8)
    (hc : (decide (cs ≤ 3) && decide (ok ≤ 1) && decide (ex ≤ 1)) = false) :
    stdioWord cs ag eg ok ex = 3 := by
  unfold stdioWord verifyMcpStdioLifecycleStep; simp [hc]

private def stdioOfNat : Nat → UInt8
  | 0 => 0 | 1 => 1 | 2 => 2 | 3 => 3 | _ => 0

private theorem stdio_ofNat_eq (cs : UInt8) (h : cs.toNat ≤ 3) : stdioOfNat cs.toNat = cs := by
  have hEq : cs = UInt8.ofNat cs.toNat := u8_eq_of_toNat cs cs.toNat cs.toNat_lt rfl
  cases hN : cs.toNat
  · rw [hN] at hEq; exact hEq.symm
  · rename_i n; cases n
    · rw [hN] at hEq; exact hEq.symm
    · rename_i n; cases n
      · rw [hN] at hEq; exact hEq.symm
      · rename_i n; cases n
        · rw [hN] at hEq; exact hEq.symm
        · omega

private theorem stdioWord_stale (cs : UInt8) (ag eg : UInt64) (ok ex : UInt8)
    (hcs : cs.toNat ≤ 3) (hok : ok.toNat ≤ 1) (hex : ex.toNat ≤ 1)
    (hstale : (eg == ag) = false) :
    stdioWord cs ag eg ok ex = cs.toUInt32 ||| 65536 := by
  have hc : (decide (cs ≤ 3) && decide (ok ≤ 1) && decide (ex ≤ 1)) = true := by
    simp [u8_le_of_toNat_le cs 3 (by change cs.toNat ≤ 3; exact hcs),
      u8_le_of_toNat_le ok 1 (by change ok.toNat ≤ 1; exact hok),
      u8_le_of_toNat_le ex 1 (by change ex.toNat ≤ 1; exact hex)]
  unfold stdioWord verifyMcpStdioLifecycleStep
  simp [hc, hstale]

private theorem stdioWord_current_table
    (cs : UInt8) (ag : UInt64) (ok ex : UInt8)
    (hcs : cs.toNat ≤ 3) (hok : ok.toNat ≤ 1) (hex : ex.toNat ≤ 1) :
    stdioWord cs ag ag ok ex =
      if ex == 1 && (cs == 1 || cs == 2) then 256
      else if cs == 1 && ok == 0 && ex == 0 then 259
      else cs.toUInt32 := by
  have hc : (decide (cs ≤ 3) && decide (ok ≤ 1) && decide (ex ≤ 1)) = true := by
    simp [u8_le_of_toNat_le cs 3 (by change cs.toNat ≤ 3; exact hcs),
      u8_le_of_toNat_le ok 1 (by change ok.toNat ≤ 1; exact hok),
      u8_le_of_toNat_le ex 1 (by change ex.toNat ≤ 1; exact hex)]
  have hlt : decide (ag < ag) = false := by
    simp [UInt64.lt_irrefl]
  unfold stdioWord verifyMcpStdioLifecycleStep
  simp only [hc, hlt, beq_self_eq_true, Bool.not_true, Bool.true_and, Bool.false_or]
  have hcsE := stdio_ofNat_eq cs hcs
  have hokE := stdio_ofNat_eq ok (by omega)
  have hexE := stdio_ofNat_eq ex (by omega)
  rcases (by omega : cs.toNat = 0 ∨ cs.toNat = 1 ∨ cs.toNat = 2 ∨ cs.toNat = 3) with h0 | h1 | h2 | h3 <;>
  rcases (by omega : ok.toNat = 0 ∨ ok.toNat = 1) with hk0 | hk1 <;>
  rcases (by omega : ex.toNat = 0 ∨ ex.toNat = 1) with hx0 | hx1
  all_goals
    (try rw [h0] at hcsE)
    (try rw [h1] at hcsE)
    (try rw [h2] at hcsE)
    (try rw [h3] at hcsE)
    (try rw [hk0] at hokE)
    (try rw [hk1] at hokE)
    (try rw [hx0] at hexE)
    (try rw [hx1] at hexE)
    subst hcsE hokE hexE
    decide

def mcpStdioLifecycleMetaGate : MetaGateSpec McpStdioLifecycleCheck McpStdioLifecycleDomainSafe where
  gate c :=
    let w := stdioWord c.connState c.activeGen c.eventGen c.toolsListOk c.childExited
    (w &&& 255) != 2 && (((w >>> 8) &&& 1) == 1 || ((w >>> 16) &&& 1) == 1)
  sound c h := by
    rcases c with ⟨cs, ag, eg, ok, ex⟩
    change ((stdioWord cs ag eg ok ex &&& 255) != 2 &&
      (((stdioWord cs ag eg ok ex >>> 8) &&& 1) == 1 ||
        ((stdioWord cs ag eg ok ex >>> 16) &&& 1) == 1)) = true at h
    dsimp [McpStdioLifecycleDomainSafe]
    cases hcanon : (decide (cs ≤ 3) && decide (ok ≤ 1) && decide (ex ≤ 1))
    · rw [stdioWord_noncanonical cs ag eg ok ex hcanon] at h
      exact absurd h (by decide)
    · simp only [Bool.and_eq_true, decide_eq_true_eq] at hcanon
      rcases hcanon with ⟨⟨hcsB, hokB⟩, hexB⟩
      have hcs : cs.toNat ≤ 3 := UInt8.le_iff_toNat_le.mp hcsB
      have hok : ok.toNat ≤ 1 := UInt8.le_iff_toNat_le.mp hokB
      have hex : ex.toNat ≤ 1 := UInt8.le_iff_toNat_le.mp hexB
      refine ⟨hcs, hok, hex, ?_⟩
      unfold stepMcpStdio stdioMustReap
      cases hcur : (eg == ag)
      · rw [stdioWord_stale cs ag eg ok ex hcs hok hex hcur] at h
        have hne : eg.toNat ≠ ag.toNat := fun e => beq_eq_false_iff_ne.mp hcur
          (UInt64.eq_of_toBitVec_eq (BitVec.eq_of_toNat_eq e))
        have hign : stdioEventIgnored ag.toNat eg.toNat = true := by
          unfold stdioEventIgnored
          exact Bool.or_eq_true_iff.mpr (Or.inr (bne_iff_ne.mpr hne))
        rw [hign]
        simp only [ite_true, or_true, and_true]
        have hcsE := stdio_ofNat_eq cs hcs
        rcases (by omega : cs.toNat = 0 ∨ cs.toNat = 1 ∨ cs.toNat = 2 ∨ cs.toNat = 3) with h0 | h1 | h2 | h3
        · rw [h0] at hcsE; subst hcsE; decide
        · rw [h1] at hcsE; subst hcsE; decide
        · rw [h2] at hcsE; subst hcsE; exact absurd h (by decide)
        · rw [h3] at hcsE; subst hcsE; decide
      · have heq : eg = ag := beq_iff_eq.mp hcur
        rw [heq, stdioWord_current_table cs ag ok ex hcs hok hex] at h
        rw [heq]
        have hign : stdioEventIgnored ag.toNat ag.toNat = false := by
          unfold stdioEventIgnored
          simp [Nat.lt_irrefl]
        rw [hign]
        simp only [Bool.not_false, Bool.true_and]
        have hcsE := stdio_ofNat_eq cs hcs
        have hokE := stdio_ofNat_eq ok (by omega)
        have hexE := stdio_ofNat_eq ex (by omega)
        revert h
        rcases (by omega : cs.toNat = 0 ∨ cs.toNat = 1 ∨ cs.toNat = 2 ∨ cs.toNat = 3) with h0 | h1 | h2 | h3 <;>
        rcases (by omega : ok.toNat = 0 ∨ ok.toNat = 1) with hk0 | hk1 <;>
        rcases (by omega : ex.toNat = 0 ∨ ex.toNat = 1) with hx0 | hx1
        all_goals
          (try rw [h0] at hcsE)
          (try rw [h1] at hcsE)
          (try rw [h2] at hcsE)
          (try rw [h3] at hcsE)
          (try rw [hk0] at hokE)
          (try rw [hk1] at hokE)
          (try rw [hx0] at hexE)
          (try rw [hx1] at hexE)
          subst hcsE hokE hexE
          decide
  complete c h := by
    rcases c with ⟨cs, ag, eg, ok, ex⟩
    dsimp [McpStdioLifecycleDomainSafe] at h
    rcases h with ⟨hcs, hok, hex, hrest⟩
    change ((stdioWord cs ag eg ok ex &&& 255) != 2 &&
      (((stdioWord cs ag eg ok ex >>> 8) &&& 1) == 1 ||
        ((stdioWord cs ag eg ok ex >>> 16) &&& 1) == 1)) = true
    unfold stepMcpStdio stdioMustReap at hrest
    cases hcur : (eg == ag)
    · rw [stdioWord_stale cs ag eg ok ex hcs hok hex hcur]
      have hne : eg.toNat ≠ ag.toNat := fun e => beq_eq_false_iff_ne.mp hcur
        (UInt64.eq_of_toBitVec_eq (BitVec.eq_of_toNat_eq e))
      have hign : stdioEventIgnored ag.toNat eg.toNat = true := by
        unfold stdioEventIgnored
        exact Bool.or_eq_true_iff.mpr (Or.inr (bne_iff_ne.mpr hne))
      rw [hign] at hrest
      simp only [ite_true, or_true, and_true] at hrest
      have hcsE := stdio_ofNat_eq cs hcs
      revert hrest
      rcases (by omega : cs.toNat = 0 ∨ cs.toNat = 1 ∨ cs.toNat = 2 ∨ cs.toNat = 3) with h0 | h1 | h2 | h3
      · rw [h0] at hcsE; subst hcsE; decide
      · rw [h1] at hcsE; subst hcsE; decide
      · rw [h2] at hcsE; subst hcsE; decide
      · rw [h3] at hcsE; subst hcsE; decide
    · have heq : eg = ag := beq_iff_eq.mp hcur
      rw [heq] at hrest
      have hign : stdioEventIgnored ag.toNat ag.toNat = false := by
        unfold stdioEventIgnored
        simp [Nat.lt_irrefl]
      rw [hign] at hrest
      simp only [Bool.not_false, Bool.true_and] at hrest
      rw [heq, stdioWord_current_table cs ag ok ex hcs hok hex]
      have hcsE := stdio_ofNat_eq cs hcs
      have hokE := stdio_ofNat_eq ok (by omega)
      have hexE := stdio_ofNat_eq ex (by omega)
      revert hrest
      rcases (by omega : cs.toNat = 0 ∨ cs.toNat = 1 ∨ cs.toNat = 2 ∨ cs.toNat = 3) with h0 | h1 | h2 | h3 <;>
      rcases (by omega : ok.toNat = 0 ∨ ok.toNat = 1) with hk0 | hk1 <;>
      rcases (by omega : ex.toNat = 0 ∨ ex.toNat = 1) with hx0 | hx1
      all_goals
        (try rw [h0] at hcsE)
        (try rw [h1] at hcsE)
        (try rw [h2] at hcsE)
        (try rw [h3] at hcsE)
        (try rw [hk0] at hokE)
        (try rw [hk1] at hokE)
        (try rw [hx0] at hexE)
        (try rw [hx1] at hexE)
        subst hcsE hokE hexE
        decide
  posWitness := { connState := 2, activeGen := 7, eventGen := 7, toolsListOk := 1, childExited := 1 }
  negWitness := { connState := 2, activeGen := 8, eventGen := 7, toolsListOk := 1, childExited := 0 }
  nonVacuous := by decide
  tight := by decide

/-! ### 6. Privilege Lease TOCTOU Execute Gate (`G-ORB-7`) -/

structure PrivdToctouCheck where
  principalKind : UInt8
  bunkerState   : UInt8
  targetLease   : UInt32 × UInt32 × UInt64 × UInt64
  ticks         : UInt64 × UInt64
  digests       : UInt64 × UInt64
  grantPresent  : UInt8
  allowExec     : UInt8
  deriving Repr, DecidableEq

/-- Independent observe→gate→execute model: the live target, lease epoch, and command digest still
    equal the observed evidence, the lease is unexpired outside bunker, and Core presented a
    nonempty grant with `allow_exec`. -/
def PrivdToctouDomainSafe (c : PrivdToctouCheck) : Prop :=
  1 ≤ c.principalKind.toNat ∧ c.principalKind.toNat ≤ 3 ∧
  c.bunkerState.toNat = 0 ∧
  c.targetLease.1.toNat ≠ 0 ∧ c.targetLease.1.toNat = c.targetLease.2.1.toNat ∧
  c.targetLease.2.2.1.toNat ≠ 0 ∧ c.targetLease.2.2.1.toNat = c.targetLease.2.2.2.toNat ∧
  c.ticks.1.toNat < c.ticks.2.toNat ∧
  c.digests.1.toNat ≠ 0 ∧ c.digests.1.toNat = c.digests.2.toNat ∧
  c.grantPresent.toNat = 1 ∧ c.allowExec.toNat = 1

@[inline, export orb_bin_verify_privd_toctou_step]
def verifyPrivdToctouStep
    (principalKind bunkerState : UInt8)
    (observedTargetId execTargetId : UInt32)
    (observedLeaseEpoch liveLeaseEpoch nowTick expiryTick observedDigest execDigest : UInt64)
    (grantPresent allowExec : UInt8) : UInt32 :=
  if bunkerState != 0 then 513
  else if !(principalKind ≥ 1 && principalKind ≤ 3) then 514
  else if !(nowTick < expiryTick) then 515
  else if !(observedLeaseEpoch != 0 && observedLeaseEpoch == liveLeaseEpoch) then 516
  else if !(observedTargetId != 0 && observedTargetId == execTargetId) then 517
  else if !(observedDigest != 0 && observedDigest == execDigest) then 518
  else if !(grantPresent == 1 && allowExec == 1) then 519
  else 257

def privdToctouMetaGate : MetaGateSpec PrivdToctouCheck PrivdToctouDomainSafe where
  gate c :=
    verifyPrivdToctouStep c.principalKind c.bunkerState c.targetLease.1 c.targetLease.2.1
      c.targetLease.2.2.1 c.targetLease.2.2.2 c.ticks.1 c.ticks.2 c.digests.1 c.digests.2
      c.grantPresent c.allowExec == 257
  sound c h := by
    rcases c with ⟨pk, bk, ⟨tgt, execT, obsL, liveL⟩, ⟨nowT, expT⟩, ⟨obsD, execD⟩, gp, ae⟩
    change (verifyPrivdToctouStep pk bk tgt execT obsL liveL nowT expT obsD execD gp ae == 257) = true at h
    dsimp [PrivdToctouDomainSafe]
    unfold verifyPrivdToctouStep at h
    cases hbk : (bk != 0)
    · cases hpk : (pk ≥ 1 && pk ≤ 3)
      · simp [hbk, hpk] at h
      · cases hexp : decide (nowT < expT)
        · simp [hbk, hpk, decide_eq_false_iff_not.mp hexp] at h
        · cases hlease : (obsL != 0 && obsL == liveL)
          · simp [hbk, hpk, decide_eq_true_eq.mp hexp, hlease] at h
          · cases htgt : (tgt != 0 && tgt == execT)
            · simp [hbk, hpk, decide_eq_true_eq.mp hexp, hlease, htgt] at h
            · cases hdig : (obsD != 0 && obsD == execD)
              · simp [hbk, hpk, decide_eq_true_eq.mp hexp, hlease, htgt, hdig] at h
              · cases hgrant : (gp == 1 && ae == 1)
                · simp [hbk, hpk, decide_eq_true_eq.mp hexp, hlease, htgt, hdig, hgrant] at h
                · simp only [bne_eq_false_iff_eq] at hbk
                  simp only [Bool.and_eq_true, decide_eq_true_eq, bne_iff_ne, beq_iff_eq] at hpk hlease htgt hdig hgrant
                  rcases hgrant with ⟨hgp1, hae1⟩
                  have hexpN : nowT.toNat < expT.toNat := UInt64.lt_iff_toNat_lt.mp (decide_eq_true_eq.mp hexp)
                  refine ⟨UInt8.le_iff_toNat_le.mp hpk.1, UInt8.le_iff_toNat_le.mp hpk.2,
                    by subst hbk; rfl,
                    fun e => htgt.1 (by apply UInt32.eq_of_toBitVec_eq; apply BitVec.eq_of_toNat_eq; exact e),
                    congrArg UInt32.toNat htgt.2,
                    fun e => hlease.1 (by apply UInt64.eq_of_toBitVec_eq; apply BitVec.eq_of_toNat_eq; exact e),
                    congrArg UInt64.toNat hlease.2,
                    hexpN,
                    fun e => hdig.1 (by apply UInt64.eq_of_toBitVec_eq; apply BitVec.eq_of_toNat_eq; exact e),
                    congrArg UInt64.toNat hdig.2,
                    by subst hgp1; rfl,
                    by subst hae1; rfl⟩
    · simp [hbk] at h
  complete c h := by
    rcases c with ⟨pk, bk, ⟨tgt, execT, obsL, liveL⟩, ⟨nowT, expT⟩, ⟨obsD, execD⟩, gp, ae⟩
    dsimp [PrivdToctouDomainSafe] at h
    rcases h with ⟨hpk1, hpk3, hbk, htgt0, htgteq, hlease0, hleaseeq, hexp, hdig0, hdigeq, hgp, hae⟩
    change (verifyPrivdToctouStep pk bk tgt execT obsL liveL nowT expT obsD execD gp ae == 257) = true
    have hbkB : (bk != 0) = false := bne_eq_false_iff_eq.mpr (u8_eq_of_toNat bk 0 (by omega) hbk)
    have hpk1B : 1 ≤ pk := u8_le_of_toNat_le 1 pk (by change 1 ≤ pk.toNat; omega)
    have hpk3B : pk ≤ 3 := u8_le_of_toNat_le pk 3 (by change pk.toNat ≤ 3; omega)
    have hpkB : (decide (pk ≥ 1) && decide (pk ≤ 3)) = true := by
      simp [hpk1B, hpk3B]
    have hexpB : nowT < expT := UInt64.lt_iff_toNat_lt.mpr hexp
    have hleaseB : (obsL != 0 && obsL == liveL) = true := by
      simp [bne_iff_ne, beq_iff_eq]
      exact ⟨fun e => hlease0 (congrArg UInt64.toNat e),
        by apply UInt64.eq_of_toBitVec_eq; apply BitVec.eq_of_toNat_eq; exact hleaseeq⟩
    have htgtB : (tgt != 0 && tgt == execT) = true := by
      simp [bne_iff_ne, beq_iff_eq]
      exact ⟨fun e => htgt0 (congrArg UInt32.toNat e),
        by apply UInt32.eq_of_toBitVec_eq; apply BitVec.eq_of_toNat_eq; exact htgteq⟩
    have hdigB : (obsD != 0 && obsD == execD) = true := by
      simp [bne_iff_ne, beq_iff_eq]
      exact ⟨fun e => hdig0 (congrArg UInt64.toNat e),
        by apply UInt64.eq_of_toBitVec_eq; apply BitVec.eq_of_toNat_eq; exact hdigeq⟩
    have hgrantB : (gp == 1 && ae == 1) = true := by
      simp [u8_eq_of_toNat gp 1 (by omega) hgp, u8_eq_of_toNat ae 1 (by omega) hae]
    unfold verifyPrivdToctouStep
    simp [hbkB, hpkB, hexpB, hleaseB, htgtB, hdigB, hgrantB]
  posWitness := {
    principalKind := 2, bunkerState := 0, targetLease := (9, 9, 4, 4), ticks := (10, 20),
    digests := (11, 11), grantPresent := 1, allowExec := 1 }
  negWitness := {
    principalKind := 2, bunkerState := 0, targetLease := (9, 9, 4, 4), ticks := (10, 20),
    digests := (11, 12), grantPresent := 1, allowExec := 1 }
  nonVacuous := by decide
  tight := by decide

def privdToctouScopedAuthority : ScopedAuthority PrivdToctouCheck where
  admit := privdToctouMetaGate.gate
  scopeValid c := c.grantPresent.toNat = 1 ∧ c.allowExec.toNat = 1 ∧ c.bunkerState.toNat = 0
  sound c h := by
    rcases privdToctouMetaGate.sound c h with ⟨_, _, hbk, _, _, _, _, _, _, _, hgp, hae⟩
    exact ⟨hgp, hae, hbk⟩

theorem privd_toctou_rejects_digest_swap (pk bk : UInt8) (t1 t2 : UInt32) (l1 l2 n e d g : UInt64) (gp ae : UInt8)
    (hswap : d ≠ g) :
    verifyPrivdToctouStep pk bk t1 t2 l1 l2 n e d g gp ae ≠ 257 := by
  have hbad : ¬ PrivdToctouDomainSafe
      ⟨pk, bk, (t1, t2, l1, l2), (n, e), (d, g), gp, ae⟩ := by
    intro hsafe
    rcases hsafe with ⟨_, _, _, _, _, _, _, _, _, hdigeq, _, _⟩
    apply hswap
    apply UInt64.eq_of_toBitVec_eq
    apply BitVec.eq_of_toNat_eq
    exact hdigeq
  have hf := privdToctouMetaGate.rejects_unsafe
    ⟨pk, bk, (t1, t2, l1, l2), (n, e), (d, g), gp, ae⟩ hbad
  unfold privdToctouMetaGate at hf
  simpa [beq_eq_false_iff_ne] using hf

/-! ### 7. OpenCode ACP Goal Continuation Loop & CLI Prompt Framing (`#2286`, `#1981`) -/

/-- `formatAcpGoalPrompt` always wraps the objective in `[Goal mode]`, so raw `/goal` is never
    sent on the ACP wire (`#2286`). -/
theorem acp_wire_prompt_never_raw_goal (obj : String) (round : Nat) :
    ¬ (formatAcpGoalPrompt obj round).startsWith "/goal" := by
  intro h
  rw [String.startsWith_string_iff] at h
  unfold formatAcpGoalPrompt at h
  split at h
  · rcases h with ⟨t, ht⟩
    have h0 := congrArg List.head? ht
    simp only [String.toList_append] at h0
    change some '/' = some '[' at h0
    contradiction
  · rcases h with ⟨t, ht⟩
    have h0 := congrArg List.head? ht
    simp only [String.toList_append] at h0
    change some '/' = some '[' at h0
    contradiction

/-- When not stopping/cancelled and a goal round ends with empty trimmed text and zero tool
    activity, `stepAcpGoalRound` fails closed instead of looping infinitely. -/
theorem acp_goal_fails_closed_on_empty
    (objective : String) (round maxRounds : Nat)
    (stopping : Bool) (stopReason roundText : String) (roundHadActivity : Bool)
    (hNotStopping : stopping = false)
    (hNotCancelled : stopReason ≠ "cancelled")
    (hEmpty : roundText.trimAscii.toString.isEmpty = true)
    (hNoActivity : roundHadActivity = false) :
    ∃ reason, stepAcpGoalRound objective round maxRounds stopping stopReason roundText roundHadActivity =
      .failClosed reason := by
  refine ⟨acpGoalEmptyOutputError, ?_⟩
  unfold stepAcpGoalRound
  have hsc : (stopping || stopReason == "cancelled") = false := by
    simp [hNotStopping, hNotCancelled]
  rw [hsc, hEmpty, hNoActivity]
  rfl

/-- Once `round + 1 ≥ maxRounds`, `stepAcpGoalRound` never emits `.continueNext`. -/
theorem acp_goal_terminates_at_budget
    (objective : String) (round maxRounds : Nat)
    (stopping : Bool) (stopReason roundText : String) (roundHadActivity : Bool)
    (hBudget : round + 1 ≥ maxRounds)
    (nextRound nextReqId : Nat) (nextPrompt : String) :
    stepAcpGoalRound objective round maxRounds stopping stopReason roundText roundHadActivity ≠
      .continueNext nextRound nextReqId nextPrompt := by
  unfold stepAcpGoalRound
  split
  · intro h; contradiction
  · split
    · intro h; contradiction
    · split
      · intro h; contradiction
      · intro h; contradiction

/-- When a goal round produces non-empty output (or activity) and contains the standalone completion
    marker outside code fences, `stepAcpGoalRound` returns `.finishOk`. -/
theorem acp_goal_stops_on_marker
    (objective : String) (round maxRounds : Nat)
    (stopping : Bool) (stopReason roundText : String) (roundHadActivity : Bool)
    (hNotEmpty : (roundText.trimAscii.toString.isEmpty && !roundHadActivity) = false)
    (hMarker : hasAcpGoalCompletionMarker roundText = true) :
    stepAcpGoalRound objective round maxRounds stopping stopReason roundText roundHadActivity = .finishOk := by
  unfold stepAcpGoalRound
  split
  · rfl
  · rw [hNotEmpty]; rfl

/-- User stop (`stopping = true`) or ACP cancellation (`stopReason = "cancelled"`) immediately
    finishes the goal loop cleanly. -/
theorem acp_goal_stops_on_stopping_or_cancelled
    (objective : String) (round maxRounds : Nat)
    (stopping : Bool) (stopReason roundText : String) (roundHadActivity : Bool)
    (hStop : stopping = true ∨ stopReason = "cancelled") :
    stepAcpGoalRound objective round maxRounds stopping stopReason roundText roundHadActivity = .finishOk := by
  unfold stepAcpGoalRound
  rcases hStop with hs | hc
  · simp [hs]
  · simp [hc]

/-- Reachable continuation step: active non-empty round without marker and strictly below `maxRounds`
    advances to `round + 1` with `reqId = 100 + (round + 1)` and formatted continuation prompt. -/
theorem acp_goal_continues_under_budget
    (objective : String) (round maxRounds : Nat)
    (stopping : Bool) (stopReason roundText : String) (roundHadActivity : Bool)
    (hNotStopping : stopping = false)
    (hNotCancelled : stopReason ≠ "cancelled")
    (hNotEmpty : (roundText.trimAscii.toString.isEmpty && !roundHadActivity) = false)
    (hNoMarker : hasAcpGoalCompletionMarker roundText = false)
    (hUnderBudget : round + 1 < maxRounds) :
    stepAcpGoalRound objective round maxRounds stopping stopReason roundText roundHadActivity =
      .continueNext (round + 1) (100 + (round + 1)) (formatAcpGoalPrompt objective (round + 1)) := by
  unfold stepAcpGoalRound
  have hsc : (stopping || stopReason == "cancelled") = false := by
    simp [hNotStopping, hNotCancelled]
  have hlt : ¬ (round + 1 ≥ maxRounds) := Nat.not_le.mpr hUnderBudget
  rw [hsc, hNotEmpty, hNoMarker]
  simp [hlt]

/-- Whenever `stepAcpGoalRound` continues, the round strictly increments under budget, the JSON-RPC
    request ID advances monotonically (`100 + nextRound`), and the wire prompt never starts with `/goal`. -/
theorem acp_goal_continue_prompt_never_raw_goal
    (objective : String) (round maxRounds : Nat)
    (stopping : Bool) (stopReason roundText : String) (roundHadActivity : Bool)
    (nextRound nextReqId : Nat) (nextPrompt : String)
    (hCont : stepAcpGoalRound objective round maxRounds stopping stopReason roundText roundHadActivity =
      .continueNext nextRound nextReqId nextPrompt) :
    nextRound = round + 1 ∧ nextReqId = 100 + nextRound ∧ nextRound < maxRounds ∧
    ¬ nextPrompt.startsWith "/goal" := by
  unfold stepAcpGoalRound at hCont
  split at hCont
  · contradiction
  · split at hCont
    · contradiction
    · split at hCont
      · contradiction
      · split at hCont
        · contradiction
        · rename_i hNotGe
          injection hCont with hNr hReq hNp
          subst hNr; subst hReq; subst hNp
          exact ⟨rfl, rfl, Nat.lt_of_not_ge hNotGe, acp_wire_prompt_never_raw_goal objective (round + 1)⟩

/-- `bindFlagPromptArg` never emits a bare unguarded `#[prompt]` argv slice, so flag-shaped prompts
    such as `-v`, `--help`, or `--model ...` cannot be parsed as standalone CLI options (`#1981`). -/
theorem bindFlagPromptArg_never_bare_prompt (flag prompt : String) :
    bindFlagPromptArg flag prompt ≠ #[prompt] := by
  unfold bindFlagPromptArg
  split
  · rename_i hEq
    intro hArr
    have hStr : flag ++ prompt = prompt := by
      have h0 := congrArg (fun a => a[0]?) hArr
      simpa using h0
    have hEx := String.endsWith_char_iff_exists_append.mp hEq
    rcases hEx with ⟨pre, hPre⟩
    have hLen := congrArg (fun s => s.toList.length) hStr
    rw [String.toList_append, List.length_append, hPre, String.toList_append, List.length_append] at hLen
    have hPos : (String.singleton '=').toList.length = 1 := by decide
    rw [hPos] at hLen
    omega
  · split
    · intro hArr
      have hSz := congrArg Array.size hArr
      simp at hSz
    · intro hArr
      have hSz := congrArg Array.size hArr
      simp at hSz

/-- Inline `=` binding (`"--print="`) attaches the prompt verbatim into a single flag token (`#1981`). -/
theorem bindFlagPromptArg_antigravity_inline (prompt : String) :
    bindFlagPromptArg "--print=" prompt = #["--print=" ++ prompt] := by
  unfold bindFlagPromptArg
  have hEq : ("--print=".endsWith '=') = true :=
    String.endsWith_char_iff_exists_append.mpr ⟨"--print", rfl⟩
  simp [hEq]

/-- Empty flag falls back to the POSIX `"--"` end-of-options separator before the prompt. -/
theorem bindFlagPromptArg_empty_uses_separator (prompt : String) :
    bindFlagPromptArg "" prompt = #["--", prompt] := by
  unfold bindFlagPromptArg
  have hEq : ("".endsWith '=') = false := by
    rw [String.endsWith_char_eq_false_iff_forall_append]
    intro s h
    have hlen := congrArg String.utf8ByteSize h
    simp only [String.utf8ByteSize_append] at hlen
    have h0 : "".utf8ByteSize = 0 := rfl
    have h1 : (String.singleton '=').utf8ByteSize = 1 := rfl
    omega
  simp [hEq]

/-- Non-empty flags without trailing `=` emit the typed two-element pair `#[flag, prompt]`. -/
theorem bindFlagPromptArg_flag_pair (flag prompt : String)
    (hNoEq : flag.endsWith '=' = false) (hNonEmpty : flag.isEmpty = false) :
    bindFlagPromptArg flag prompt = #[flag, prompt] := by
  unfold bindFlagPromptArg
  simp [hNoEq, hNonEmpty]

/-! #### `parseGoalPrompt?` Prefix Soundness & Round-0 Wire Selection (`#2286`) -/

private theorem list_dropWhile_append_of_all {α : Type} (p : α → Bool)
    (a b : List α) (ha : a.all p = true) (hb : b.head?.any p = false) :
    (a ++ b).dropWhile p = b := by
  induction a with
  | nil =>
    cases b with
    | nil => rfl
    | cons c cs =>
      simp only [List.head?_cons, Option.any_some] at hb
      simp [hb]
  | cons c as ih =>
    simp only [List.all_cons, Bool.and_eq_true] at ha
    simp only [List.cons_append, List.dropWhile, ha.1]
    exact ih ha.2

private theorem slice_toList_copy_dropWhile (s : String.Slice) (p : Char → Bool) :
    (s.dropWhile p).copy.toList = s.copy.toList.dropWhile p := by
  have hApp : (s.takeWhile p).copy.toList ++ (s.dropWhile p).copy.toList = s.copy.toList := by
    rw [← String.toList_append, String.Slice.takeWhile_append_dropWhile]
  have hAll : (s.takeWhile p).copy.toList.all p = true := by
    rw [← String.Slice.all_bool_eq]
    exact String.Slice.all_takeWhile
  have hHead : (s.dropWhile p).copy.toList.head?.any p = false := by
    rw [← String.Slice.startsWith_bool_eq_head?]
    exact String.Slice.startsWith_dropWhile
  rw [← hApp]
  exact (list_dropWhile_append_of_all p _ _ hAll hHead).symm

private theorem slice_toList_copy_dropEndWhile (s : String.Slice) (p : Char → Bool) :
    (s.dropEndWhile p).copy.toList = (s.copy.toList.reverse.dropWhile p).reverse := by
  have hApp : (s.takeEndWhile p).copy.toList.reverse ++ (s.dropEndWhile p).copy.toList.reverse =
      s.copy.toList.reverse := by
    rw [← List.reverse_append, ← String.toList_append, String.Slice.dropEndWhile_append_takeEndWhile]
  have hAll : (s.takeEndWhile p).copy.toList.reverse.all p = true := by
    rw [List.all_reverse, ← String.Slice.revAll_bool_eq]
    exact String.Slice.revAll_takeEndWhile
  have hHead : (s.dropEndWhile p).copy.toList.reverse.head?.any p = false := by
    rw [List.head?_reverse, ← String.Slice.endsWith_bool_eq_getLast?]
    exact String.Slice.endsWith_dropEndWhile
  have hRev := list_dropWhile_append_of_all p _ _ hAll hHead
  rw [hApp] at hRev
  rw [hRev, List.reverse_reverse]

private theorem string_toList_trimAscii (s : String) :
    s.trimAscii.toString.toList =
      ((s.toList.dropWhile Char.isWhitespace).reverse.dropWhile Char.isWhitespace).reverse := by
  change s.trimAscii.copy.toList = _
  unfold String.trimAscii String.Slice.trimAscii String.Slice.trimAsciiStart String.Slice.trimAsciiEnd
  rw [slice_toList_copy_dropEndWhile, slice_toList_copy_dropWhile]
  simp

private theorem list_dropWhile_append_of_head_false {α : Type} (p : α → Bool)
    (a : List α) (c : α) (b : List α) (hc : p c = false) :
    (a ++ c :: b).dropWhile p = a.dropWhile p ++ c :: b := by
  induction a with
  | nil => simp [List.dropWhile, hc]
  | cons x xs ih =>
    simp only [List.cons_append, List.dropWhile]
    cases hx : p x with
    | true => exact ih
    | false => rfl

private theorem list_dropWhile_reverse_comm {α : Type} (p : α → Bool) (l : List α) :
    ((l.dropWhile p).reverse.dropWhile p).reverse = (l.reverse.dropWhile p).reverse.dropWhile p := by
  induction l with
  | nil => simp
  | cons x xs ih =>
    cases hx : p x with
    | true =>
      simp only [List.dropWhile, hx, List.reverse_cons]
      cases hxs : xs.reverse.dropWhile p with
      | nil =>
        have hAll : xs.reverse.all p = true := by
          have h1 := List.takeWhile_append_dropWhile (p := p) (l := xs.reverse)
          rw [hxs, List.append_nil] at h1
          rw [← h1]
          exact List.all_takeWhile
        have hApp : (xs.reverse ++ [x]).dropWhile p = [] := by
          have hAll' : (xs.reverse ++ [x]).all p = true := by
            simp [List.all_append, hAll, hx]
          simpa using list_dropWhile_append_of_all p (xs.reverse ++ [x]) [] hAll' rfl
        rw [hApp]
        rw [hxs] at ih
        simpa using ih
      | cons c cs =>
        have hc : p c = false := by
          have := List.head?_dropWhile_not p xs.reverse
          rw [hxs] at this
          simpa using this
        have hDrop : (xs.reverse ++ [x]).dropWhile p = (c :: cs) ++ [x] := by
          have hSplit := List.takeWhile_append_dropWhile (p := p) (l := xs.reverse)
          rw [← hSplit, List.append_assoc, hxs]
          exact list_dropWhile_append_of_all p _ _ List.all_takeWhile (by simp [hc])
        rw [hDrop, List.reverse_append, List.reverse_singleton, List.singleton_append]
        simp only [List.dropWhile, hx]
        rw [hxs] at ih
        exact ih
    | false =>
      simp only [List.dropWhile, hx, List.reverse_cons]
      rw [list_dropWhile_append_of_head_false p xs.reverse x [] hx]
      simp [List.reverse_append, hx]

/-- Bare `"/goal"` parses to `some ""` (empty objective, rejected before spawning ACP). -/
theorem parseGoalPrompt?_bare : parseGoalPrompt? "/goal" = some "" := by
  unfold parseGoalPrompt?
  have hTrim : "/goal".trimAscii.toString = "/goal" := by
    apply String.toList_inj.mp
    rw [string_toList_trimAscii]
    decide
  rw [hTrim]
  rfl

/-- `"/goal " ++ obj` always parses to `some obj.trimAscii.toString` (including empty/whitespace `obj`). -/
theorem parseGoalPrompt?_with_space (obj : String) :
    parseGoalPrompt? ("/goal " ++ obj) = some obj.trimAscii.toString := by
  unfold parseGoalPrompt?
  have hTrimList :
      ("/goal " ++ obj).trimAscii.toString.toList =
        ((obj.toList.reverse ++ [' ', 'l', 'a', 'o', 'g', '/']).dropWhile Char.isWhitespace).reverse := by
    rw [string_toList_trimAscii, String.toList_append]
    have hSlash : Char.isWhitespace '/' = false := by decide
    change ((('/' :: 'g' :: 'o' :: 'a' :: 'l' :: ' ' :: obj.toList).dropWhile Char.isWhitespace).reverse.dropWhile
      Char.isWhitespace).reverse = _
    simp only [List.dropWhile, hSlash, List.reverse_cons, List.append_assoc, List.cons_append, List.nil_append]
  cases hRev : obj.toList.reverse.dropWhile Char.isWhitespace with
  | nil =>
    have hAllRev : obj.toList.reverse.all Char.isWhitespace = true := by
      have h1 := List.takeWhile_append_dropWhile (p := Char.isWhitespace) (l := obj.toList.reverse)
      rw [hRev, List.append_nil] at h1
      rw [← h1]
      exact List.all_takeWhile
    have hDrop :
        (obj.toList.reverse ++ [' ', 'l', 'a', 'o', 'g', '/']).dropWhile Char.isWhitespace =
          ['l', 'a', 'o', 'g', '/'] := by
      have hSplit : obj.toList.reverse ++ [' ', 'l', 'a', 'o', 'g', '/'] =
          (obj.toList.reverse ++ [' ']) ++ ['l', 'a', 'o', 'g', '/'] := by
        simp [List.append_assoc]
      rw [hSplit]
      apply list_dropWhile_append_of_all
      · simp [List.all_append, hAllRev]
      · decide
    have hTrimEq : ("/goal " ++ obj).trimAscii.toString = "/goal" := by
      apply String.toList_inj.mp
      rw [hTrimList, hDrop]
      decide
    have hObjTrim : obj.trimAscii.toString = "" := by
      apply String.toList_inj.mp
      rw [string_toList_trimAscii, list_dropWhile_reverse_comm, hRev]
      rfl
    rw [hTrimEq, hObjTrim]
    rfl
  | cons c cs =>
    have hc : Char.isWhitespace c = false := by
      have := List.head?_dropWhile_not Char.isWhitespace obj.toList.reverse
      rw [hRev] at this
      simpa using this
    have hDrop :
        (obj.toList.reverse ++ [' ', 'l', 'a', 'o', 'g', '/']).dropWhile Char.isWhitespace =
          (c :: cs) ++ [' ', 'l', 'a', 'o', 'g', '/'] := by
      have hSplit := List.takeWhile_append_dropWhile (p := Char.isWhitespace) (l := obj.toList.reverse)
      rw [← hSplit, List.append_assoc, hRev]
      exact list_dropWhile_append_of_all _ _ _ List.all_takeWhile (by simp [hc])
    have hTrimEqList :
        ("/goal " ++ obj).trimAscii.toString.toList =
          '/' :: 'g' :: 'o' :: 'a' :: 'l' :: ' ' :: (c :: cs).reverse := by
      rw [hTrimList, hDrop, List.reverse_append]
      rfl
    have hNeGoal : (("/goal " ++ obj).trimAscii.toString == "/goal") = false := by
      apply beq_eq_false_iff_ne.mpr
      intro hEq
      have hLen := congrArg (fun s => s.toList.length) hEq
      rw [hTrimEqList] at hLen
      simp at hLen
    have hStarts : ("/goal " ++ obj).trimAscii.toString.startsWith "/goal" = true := by
      rw [String.startsWith_string_iff]
      refine ⟨' ' :: (c :: cs).reverse, ?_⟩
      rw [hTrimEqList]
      rfl
    have hDrop5List : (("/goal " ++ obj).trimAscii.toString.drop 5).toString.toList =
        ' ' :: (c :: cs).reverse := by
      change (("/goal " ++ obj).trimAscii.toString.drop 5).copy.toList = _
      rw [String.toList_copy_drop, hTrimEqList]
      rfl
    have hHead : (("/goal " ++ obj).trimAscii.toString.drop 5).toString.toList.head? = some ' ' := by
      rw [hDrop5List]
      rfl
    have hFinal :
        (("/goal " ++ obj).trimAscii.toString.drop 5).toString.trimAscii.toString =
          obj.trimAscii.toString := by
      apply String.toList_inj.mp
      rw [string_toList_trimAscii, hDrop5List, string_toList_trimAscii]
      rw [list_dropWhile_reverse_comm Char.isWhitespace obj.toList, hRev]
      have hSp : Char.isWhitespace ' ' = true := by decide
      simp only [List.dropWhile, hSp]
      rw [list_dropWhile_reverse_comm]
      have hRevDrop : (c :: cs).reverse.reverse.dropWhile Char.isWhitespace = c :: cs := by
        simp [hc]
      rw [hRevDrop]
    simp only [hNeGoal, Bool.false_eq_true, ↓reduceIte, hStarts, hHead, hFinal]
    rfl

/-- `"/goals" ++ rest` is never treated as a `/goal` prompt (no prefix confusion). -/
theorem parseGoalPrompt?_rejects_goals (rest : String) :
    parseGoalPrompt? ("/goals" ++ rest) = none := by
  unfold parseGoalPrompt?
  have hTrimList :
      ("/goals" ++ rest).trimAscii.toString.toList =
        '/' :: 'g' :: 'o' :: 'a' :: 'l' :: 's' :: (rest.toList.reverse.dropWhile Char.isWhitespace).reverse := by
    rw [string_toList_trimAscii, String.toList_append]
    have hSlash : Char.isWhitespace '/' = false := by decide
    have hS : Char.isWhitespace 's' = false := by decide
    change ((('/' :: 'g' :: 'o' :: 'a' :: 'l' :: 's' :: rest.toList).dropWhile Char.isWhitespace).reverse.dropWhile
      Char.isWhitespace).reverse = _
    simp only [List.dropWhile, hSlash, List.reverse_cons, List.append_assoc, List.cons_append, List.nil_append]
    rw [list_dropWhile_append_of_head_false Char.isWhitespace rest.toList.reverse 's' ['l', 'a', 'o', 'g', '/'] hS]
    simp [List.reverse_append]
  have hNeGoal : (("/goals" ++ rest).trimAscii.toString == "/goal") = false := by
    apply beq_eq_false_iff_ne.mpr
    intro hEq
    have hLen := congrArg (fun s => s.toList.length) hEq
    rw [hTrimList] at hLen
    simp at hLen
  have hStarts : ("/goals" ++ rest).trimAscii.toString.startsWith "/goal" = true := by
    rw [String.startsWith_string_iff]
    refine ⟨'s' :: (rest.toList.reverse.dropWhile Char.isWhitespace).reverse, ?_⟩
    rw [hTrimList]
    rfl
  have hHead : (("/goals" ++ rest).trimAscii.toString.drop 5).toString.toList.head? = some 's' := by
    have hDrop5 : (("/goals" ++ rest).trimAscii.toString.drop 5).copy.toList =
        's' :: (rest.toList.reverse.dropWhile Char.isWhitespace).reverse := by
      rw [String.toList_copy_drop, hTrimList]
      rfl
    change (("/goals" ++ rest).trimAscii.toString.drop 5).copy.toList.head? = some 's'
    rw [hDrop5]
    rfl
  simp only [hNeGoal, Bool.false_eq_true, ↓reduceIte, hStarts, hHead]
  rfl

/-- Round-0 ACP wire prompt selection matching `startHarnessTurn` + `driveOpenCodeAcpTurn`:
    when `parseGoalPrompt? p` extracts a non-empty objective, the selected wire prompt never
    starts with `"/goal"`. -/
theorem acp_round0_wire_selection_never_raw_goal
    (p obj : String)
    (hParsed : parseGoalPrompt? p = some obj)
    (hNonEmpty : obj ≠ "") :
    ∃ wirePrompt,
      (match parseGoalPrompt? p with
        | some o => if o == "" then none else some (formatAcpGoalPrompt o 0)
        | none => some p) = some wirePrompt ∧
      ¬ wirePrompt.startsWith "/goal" := by
  rw [hParsed]
  have hNe : (obj == "") = false := beq_eq_false_iff_ne.mpr hNonEmpty
  simp only [hNe, Bool.false_eq_true, ↓reduceIte]
  exact ⟨formatAcpGoalPrompt obj 0, rfl, acp_wire_prompt_never_raw_goal obj 0⟩

/-- Corollary: any `"/goal " ++ obj` prompt with non-empty trimmed objective selects a round-0
    wire prompt that never starts with `"/goal"`. -/
theorem acp_round0_space_goal_never_raw_goal
    (obj : String)
    (hNonEmpty : obj.trimAscii.toString ≠ "") :
    ∃ wirePrompt,
      (match parseGoalPrompt? ("/goal " ++ obj) with
        | some o => if o == "" then none else some (formatAcpGoalPrompt o 0)
        | none => some ("/goal " ++ obj)) = some wirePrompt ∧
      ¬ wirePrompt.startsWith "/goal" :=
  acp_round0_wire_selection_never_raw_goal ("/goal " ++ obj) obj.trimAscii.toString
    (parseGoalPrompt?_with_space obj) hNonEmpty

/-! #### Two-Sided Regression Contracts & Buggy Mutant Refutations (`#2286`, `#1981`) -/

/-- Observable core contract for OpenCode ACP Goal formatting + round transitions.
    Clauses are logically independent: budget-overrun exclusion is derived as a corollary
    (`acp_goal_contract_forbids_budget_overrun`) from the continuation invariant (`nr = r + 1 ∧ nr < m`). -/
def AcpGoalContract
    (formatFn : String → Nat → String)
    (stepFn : String → Nat → Nat → Bool → String → String → Bool → AcpGoalDecision) : Prop :=
  (∀ obj round, ¬ (formatFn obj round).startsWith "/goal") ∧
  (∀ obj r m st sr txt act, (st = true ∨ sr = "cancelled") →
    stepFn obj r m st sr txt act = .finishOk) ∧
  (∀ obj r m sr txt, sr ≠ "cancelled" → txt.trimAscii.toString.isEmpty = true →
    ∃ reason, stepFn obj r m false sr txt false = .failClosed reason) ∧
  (∀ obj r m st sr txt act, (txt.trimAscii.toString.isEmpty && !act) = false →
    hasAcpGoalCompletionMarker txt = true →
    stepFn obj r m st sr txt act = .finishOk) ∧
  (∀ obj r m sr txt act, sr ≠ "cancelled" →
    (txt.trimAscii.toString.isEmpty && !act) = false →
    hasAcpGoalCompletionMarker txt = false →
    r + 1 < m →
    ∃ nr nreq np, stepFn obj r m false sr txt act = .continueNext nr nreq np ∧
      np = formatFn obj (r + 1)) ∧
  (∀ obj r m st sr txt act nr nreq np,
    stepFn obj r m st sr txt act = .continueNext nr nreq np →
    nr = r + 1 ∧ nreq = 100 + nr ∧ nr < m ∧ ¬ np.startsWith "/goal")

/-- The executable `OrbBin.AcpGoal` implementation satisfies `AcpGoalContract`. -/
theorem acp_goal_impl_satisfies_contract :
    AcpGoalContract formatAcpGoalPrompt stepAcpGoalRound := by
  refine ⟨?_, ?_, ?_, ?_, ?_, ?_⟩
  · exact acp_wire_prompt_never_raw_goal
  · intro obj r m st sr txt act hStop
    exact acp_goal_stops_on_stopping_or_cancelled obj r m st sr txt act hStop
  · intro obj r m sr txt hNotCan hEmpty
    exact acp_goal_fails_closed_on_empty obj r m false sr txt false rfl hNotCan hEmpty rfl
  · intro obj r m st sr txt act hNotEmpty hMarker
    exact acp_goal_stops_on_marker obj r m st sr txt act hNotEmpty hMarker
  · intro obj r m sr txt act hNotCan hNotEmpty hNoMarker hUnder
    refine ⟨r + 1, 100 + (r + 1), formatAcpGoalPrompt obj (r + 1), ?_, rfl⟩
    exact acp_goal_continues_under_budget obj r m false sr txt act rfl hNotCan hNotEmpty hNoMarker hUnder
  · intro obj r m st sr txt act nr nreq np hCont
    exact acp_goal_continue_prompt_never_raw_goal obj r m st sr txt act nr nreq np hCont

/-- Bug class 1 (`#2286`): forwarding raw `/goal` on the ACP wire triggers silent empty `end_turn`. -/
def AcpRawGoalWireBug (formatFn : String → Nat → String) : Prop :=
  ∃ obj round, (formatFn obj round).startsWith "/goal" = true

theorem acp_goal_contract_forbids_raw_goal
    (formatFn : String → Nat → String)
    (stepFn : String → Nat → Nat → Bool → String → String → Bool → AcpGoalDecision)
    (hSpec : AcpGoalContract formatFn stepFn) :
    ¬ AcpRawGoalWireBug formatFn := by
  rintro ⟨obj, round, hRaw⟩
  exact hSpec.1 obj round hRaw

/-- Meaningful mutant 1 (`#2286`): forwards raw `"/goal " ++ objective` on round 0. -/
def mutantFormatRawGoal (objective : String) (round : Nat) : String :=
  if round == 0 then "/goal " ++ objective else formatAcpGoalPrompt objective round

theorem mutant_raw_goal_hits_bug : AcpRawGoalWireBug mutantFormatRawGoal := by
  refine ⟨"Ship the fix", 0, ?_⟩
  rw [String.startsWith_string_iff]
  exact ⟨" Ship the fix".toList, rfl⟩

theorem mutant_raw_goal_rejected : ¬ AcpGoalContract mutantFormatRawGoal stepAcpGoalRound :=
  fun h => acp_goal_contract_forbids_raw_goal mutantFormatRawGoal stepAcpGoalRound h mutant_raw_goal_hits_bug

/-- Bug class 2: inverting or omitting the empty-output fail-closed check lets silent empty turns continue looping. -/
def AcpEmptyOutputLoopBug
    (stepFn : String → Nat → Nat → Bool → String → String → Bool → AcpGoalDecision) : Prop :=
  ∃ obj r m sr txt nr nreq np,
    sr ≠ "cancelled" ∧ txt.trimAscii.toString.isEmpty = true ∧
    stepFn obj r m false sr txt false = .continueNext nr nreq np

theorem acp_goal_contract_forbids_empty_loop
    (formatFn : String → Nat → String)
    (stepFn : String → Nat → Nat → Bool → String → String → Bool → AcpGoalDecision)
    (hSpec : AcpGoalContract formatFn stepFn) :
    ¬ AcpEmptyOutputLoopBug stepFn := by
  rintro ⟨obj, r, m, sr, txt, nr, nreq, np, hNotCan, hEmpty, hCont⟩
  rcases hSpec.2.2.1 obj r m sr txt hNotCan hEmpty with ⟨reason, hFail⟩
  rw [hFail] at hCont
  contradiction

/-- Meaningful mutant 2: inverts `!roundHadActivity` in the empty-output guard, letting zero-activity
    silent empty rounds continue looping. -/
def mutantStepOmitEmptyGuard
    (objective : String) (round maxRounds : Nat)
    (stopping : Bool) (stopReason roundText : String) (roundHadActivity : Bool) : AcpGoalDecision :=
  if stopping || stopReason == "cancelled" then
    .finishOk
  else if roundText.trimAscii.toString.isEmpty && roundHadActivity then
    .failClosed acpGoalEmptyOutputError
  else if hasAcpGoalCompletionMarker roundText then
    .finishOk
  else if round + 1 >= maxRounds then
    .finishOk
  else
    let nextRound := round + 1
    .continueNext nextRound (100 + nextRound) (formatAcpGoalPrompt objective nextRound)

theorem mutant_omit_empty_guard_hits_bug : AcpEmptyOutputLoopBug mutantStepOmitEmptyGuard := by
  refine ⟨"Ship the fix", 0, 5, "end_turn", "", 1, 101, formatAcpGoalPrompt "Ship the fix" 1, ?_, ?_, ?_⟩
  · decide
  · change "".trimAscii.copy.isEmpty = true
    rw [String.Slice.isEmpty_copy]
    unfold String.trimAscii String.Slice.trimAscii String.Slice.trimAsciiStart String.Slice.trimAsciiEnd
    have h1 : "".toSlice.dropWhile Char.isWhitespace = "".toSlice := by
      apply String.Slice.dropWhile_eq_self
      rw [String.Slice.startsWith_bool_eq_head?]
      rfl
    rw [h1]
    have h2 : "".toSlice.dropEndWhile Char.isWhitespace = "".toSlice := by
      apply String.Slice.dropEndWhile_eq_self
      rw [String.Slice.endsWith_bool_eq_getLast?]
      rfl
    rw [h2]
    rfl
  · have hNoMarker : hasAcpGoalCompletionMarker "" = false := rfl
    unfold mutantStepOmitEmptyGuard
    simp [hNoMarker]

theorem mutant_omit_empty_guard_rejected :
    ¬ AcpGoalContract formatAcpGoalPrompt mutantStepOmitEmptyGuard :=
  fun h => acp_goal_contract_forbids_empty_loop formatAcpGoalPrompt mutantStepOmitEmptyGuard h
    mutant_omit_empty_guard_hits_bug

/-- Bug class 3: omitting or miscalculating the `maxRounds` budget check allows budget-overrun continuations. -/
def AcpBudgetOverrunBug
    (stepFn : String → Nat → Nat → Bool → String → String → Bool → AcpGoalDecision) : Prop :=
  ∃ obj r m st sr txt act nr nreq np,
    r + 1 ≥ m ∧ stepFn obj r m st sr txt act = .continueNext nr nreq np

/-- Derived corollary: `AcpGoalContract` forbids budget-overrun continuations without needing a
    redundant budget clause (derived directly from `nr = r + 1 ∧ nr < m`). -/
theorem acp_goal_contract_forbids_budget_overrun
    (formatFn : String → Nat → String)
    (stepFn : String → Nat → Nat → Bool → String → String → Bool → AcpGoalDecision)
    (hSpec : AcpGoalContract formatFn stepFn) :
    ¬ AcpBudgetOverrunBug stepFn := by
  rintro ⟨obj, r, m, st, sr, txt, act, nr, nreq, np, hBudget, hCont⟩
  have ⟨hNr, _, hLt, _⟩ := hSpec.2.2.2.2.2 obj r m st sr txt act nr nreq np hCont
  omega

/-- Meaningful mutant 3: uses off-by-one `round > maxRounds` instead of `round + 1 >= maxRounds`,
    allowing continuations past the budget cap. -/
def mutantStepOmitBudgetCap
    (objective : String) (round maxRounds : Nat)
    (stopping : Bool) (stopReason roundText : String) (roundHadActivity : Bool) : AcpGoalDecision :=
  if stopping || stopReason == "cancelled" then
    .finishOk
  else if roundText.trimAscii.toString.isEmpty && !roundHadActivity then
    .failClosed acpGoalEmptyOutputError
  else if hasAcpGoalCompletionMarker roundText then
    .finishOk
  else if round > maxRounds then
    .finishOk
  else
    let nextRound := round + 1
    .continueNext nextRound (100 + nextRound) (formatAcpGoalPrompt objective nextRound)

theorem mutant_omit_budget_cap_hits_bug : AcpBudgetOverrunBug mutantStepOmitBudgetCap := by
  refine ⟨"Keep going", 1, 2, false, "end_turn", "Step 2.", false, 2, 102, formatAcpGoalPrompt "Keep going" 2, ?_, ?_⟩
  · decide
  · have hNonEmpty : "Step 2.".trimAscii.toString.isEmpty = false := by
      change "Step 2.".trimAscii.copy.isEmpty = false
      rw [String.Slice.isEmpty_copy]
      unfold String.trimAscii String.Slice.trimAscii String.Slice.trimAsciiStart String.Slice.trimAsciiEnd
      have h1 : "Step 2.".toSlice.dropWhile Char.isWhitespace = "Step 2.".toSlice := by
        apply String.Slice.dropWhile_eq_self
        rw [String.Slice.startsWith_bool_eq_head?]
        rfl
      rw [h1]
      have h2 : "Step 2.".toSlice.dropEndWhile Char.isWhitespace = "Step 2.".toSlice := by
        apply String.Slice.dropEndWhile_eq_self
        rw [String.Slice.endsWith_bool_eq_getLast?]
        rfl
      rw [h2]
      rfl
    have hNoMarker : hasAcpGoalCompletionMarker "Step 2." = false := rfl
    unfold mutantStepOmitBudgetCap
    rw [hNonEmpty, hNoMarker]
    rfl

theorem mutant_omit_budget_cap_rejected :
    ¬ AcpGoalContract formatAcpGoalPrompt mutantStepOmitBudgetCap :=
  fun h => acp_goal_contract_forbids_budget_overrun formatAcpGoalPrompt mutantStepOmitBudgetCap h
    mutant_omit_budget_cap_hits_bug

/-- Bug class 4: continuing with a stuck round counter (`nr ≠ r + 1`) prevents progress toward `maxRounds`. -/
def AcpStuckRoundBug
    (stepFn : String → Nat → Nat → Bool → String → String → Bool → AcpGoalDecision) : Prop :=
  ∃ obj r m st sr txt act nr nreq np,
    stepFn obj r m st sr txt act = .continueNext nr nreq np ∧ nr ≠ r + 1

theorem acp_goal_contract_forbids_stuck_round
    (formatFn : String → Nat → String)
    (stepFn : String → Nat → Nat → Bool → String → String → Bool → AcpGoalDecision)
    (hSpec : AcpGoalContract formatFn stepFn) :
    ¬ AcpStuckRoundBug stepFn := by
  rintro ⟨obj, r, m, st, sr, txt, act, nr, nreq, np, hCont, hNe⟩
  exact hNe (hSpec.2.2.2.2.2 obj r m st sr txt act nr nreq np hCont).1

/-- Meaningful mutant 4: resets `nextRound = 0` on continuation instead of incrementing `round + 1`. -/
def mutantStuckRound
    (objective : String) (round maxRounds : Nat)
    (stopping : Bool) (stopReason roundText : String) (roundHadActivity : Bool) : AcpGoalDecision :=
  if stopping || stopReason == "cancelled" then
    .finishOk
  else if roundText.trimAscii.toString.isEmpty && !roundHadActivity then
    .failClosed acpGoalEmptyOutputError
  else if hasAcpGoalCompletionMarker roundText then
    .finishOk
  else if round + 1 >= maxRounds then
    .finishOk
  else
    .continueNext 0 100 (formatAcpGoalPrompt objective (round + 1))

theorem mutant_stuck_round_hits_bug : AcpStuckRoundBug mutantStuckRound := by
  refine ⟨"Ship the fix", 0, 5, false, "end_turn", "", true, 0, 100, formatAcpGoalPrompt "Ship the fix" 1, ?_, ?_⟩
  · have hNoMarker : hasAcpGoalCompletionMarker "" = false := rfl
    unfold mutantStuckRound
    simp [hNoMarker]
  · decide

theorem mutant_stuck_round_rejected :
    ¬ AcpGoalContract formatAcpGoalPrompt mutantStuckRound :=
  fun h => acp_goal_contract_forbids_stuck_round formatAcpGoalPrompt mutantStuckRound h
    mutant_stuck_round_hits_bug

/-- Bug class 5: prematurely finishing an active under-budget round without a completion marker. -/
def AcpNeverContinueBug
    (formatFn : String → Nat → String)
    (stepFn : String → Nat → Nat → Bool → String → String → Bool → AcpGoalDecision) : Prop :=
  ∃ obj r m sr txt act,
    sr ≠ "cancelled" ∧
    (txt.trimAscii.toString.isEmpty && !act) = false ∧
    hasAcpGoalCompletionMarker txt = false ∧
    r + 1 < m ∧
    ∀ nr nreq np, stepFn obj r m false sr txt act = .continueNext nr nreq np →
      np ≠ formatFn obj (r + 1)

theorem acp_goal_contract_forbids_never_continue
    (formatFn : String → Nat → String)
    (stepFn : String → Nat → Nat → Bool → String → String → Bool → AcpGoalDecision)
    (hSpec : AcpGoalContract formatFn stepFn) :
    ¬ AcpNeverContinueBug formatFn stepFn := by
  rintro ⟨obj, r, m, sr, txt, act, hNotCan, hNotEmpty, hNoMarker, hUnder, hNoCont⟩
  rcases hSpec.2.2.2.2.1 obj r m sr txt act hNotCan hNotEmpty hNoMarker hUnder with ⟨nr, nreq, np, hCont, hPrompt⟩
  exact hNoCont nr nreq np hCont hPrompt

/-- Meaningful mutant 5: always returns `.finishOk`, never continuing multi-round goal sessions. -/
def mutantNeverContinue
    (objective : String) (round maxRounds : Nat)
    (stopping : Bool) (stopReason roundText : String) (roundHadActivity : Bool) : AcpGoalDecision :=
  if stopping || stopReason == "cancelled" then
    .finishOk
  else if roundText.trimAscii.toString.isEmpty && !roundHadActivity then
    .finishOk
  else if hasAcpGoalCompletionMarker roundText then
    .finishOk
  else if round + 1 >= maxRounds then
    .finishOk
  else if (formatAcpGoalPrompt objective (round + 1)).isEmpty then
    .finishOk
  else
    .finishOk

theorem mutant_never_continue_hits_bug : AcpNeverContinueBug formatAcpGoalPrompt mutantNeverContinue := by
  refine ⟨"Ship the fix", 0, 5, "end_turn", "", true, ?_, ?_, ?_, ?_, ?_⟩
  · decide
  · simp
  · rfl
  · decide
  · intro nr nreq np hCont
    unfold mutantNeverContinue hasAcpGoalCompletionMarker at hCont
    simp at hCont

theorem mutant_never_continue_rejected :
    ¬ AcpGoalContract formatAcpGoalPrompt mutantNeverContinue :=
  fun h => acp_goal_contract_forbids_never_continue formatAcpGoalPrompt mutantNeverContinue h
    mutant_never_continue_hits_bug

/-- Observable core contract for CLI prompt argument binding (`#1981`), cleanly partitioned into
    three mutually exclusive flag cases. Bare-prompt exclusion (`≠ #[prompt]`) is derived as a
    corollary (`prompt_bind_contract_never_bare_prompt`, `prompt_bind_contract_forbids_bare_flag_prompt`). -/
def PromptBindContract (bindFn : String → String → Array String) : Prop :=
  (∀ flag prompt, flag.endsWith '=' = true → bindFn flag prompt = #[flag ++ prompt]) ∧
  (∀ prompt, bindFn "" prompt = #["--", prompt]) ∧
  (∀ flag prompt, flag.endsWith '=' = false → flag ≠ "" → bindFn flag prompt = #[flag, prompt])

/-- `bindFlagPromptArg` satisfies `PromptBindContract`. -/
theorem bind_flag_prompt_satisfies_contract : PromptBindContract bindFlagPromptArg := by
  refine ⟨?_, bindFlagPromptArg_empty_uses_separator, ?_⟩
  · intro flag prompt hEq
    unfold bindFlagPromptArg
    simp [hEq]
  · intro flag prompt hNoEq hNe
    have hNonEmpty : flag.isEmpty = false := by
      cases h : flag.isEmpty with
      | false => rfl
      | true => exact absurd (String.isEmpty_iff.mp h) hNe
    exact bindFlagPromptArg_flag_pair flag prompt hNoEq hNonEmpty

/-- Derived corollary: any binding function satisfying `PromptBindContract` never emits a bare
    unguarded `#[prompt]` argv slice. -/
theorem prompt_bind_contract_never_bare_prompt
    (bindFn : String → String → Array String)
    (hSpec : PromptBindContract bindFn)
    (flag prompt : String) :
    bindFn flag prompt ≠ #[prompt] := by
  cases hEq : flag.endsWith '=' with
  | true =>
    rw [hSpec.1 flag prompt hEq]
    intro hArr
    have hStr : flag ++ prompt = prompt := by
      have h0 := congrArg (fun a => a[0]?) hArr
      simpa using h0
    have hEx := String.endsWith_char_iff_exists_append.mp hEq
    rcases hEx with ⟨pre, hPre⟩
    have hLen := congrArg (fun s => s.toList.length) hStr
    rw [String.toList_append, List.length_append, hPre, String.toList_append, List.length_append] at hLen
    have hPos : (String.singleton '=').toList.length = 1 := by decide
    rw [hPos] at hLen
    omega
  | false =>
    by_cases hEmpty : flag = ""
    · subst hEmpty
      rw [hSpec.2.1 prompt]
      intro hArr
      have hSz := congrArg Array.size hArr
      simp at hSz
    · rw [hSpec.2.2 flag prompt hEq hEmpty]
      intro hArr
      have hSz := congrArg Array.size hArr
      simp at hSz

/-- Bug class 6 (`#1981`): emitting a bare flag-shaped prompt (`-v`, `--model ...`) without a flag
    or `--` separator allows the downstream CLI parser to treat prompt text as options. -/
def FlagPromptBareTokenBug (bindFn : String → String → Array String) : Prop :=
  ∃ flag prompt, prompt.startsWith "-" = true ∧ bindFn flag prompt = #[prompt]

theorem prompt_bind_contract_forbids_bare_flag_prompt
    (bindFn : String → String → Array String)
    (hSpec : PromptBindContract bindFn) :
    ¬ FlagPromptBareTokenBug bindFn := by
  rintro ⟨flag, prompt, _, hBare⟩
  exact prompt_bind_contract_never_bare_prompt bindFn hSpec flag prompt hBare

/-- Meaningful mutant 6 (`#1981`): omits the `"--"` separator when `flag` is empty, passing `-v` bare. -/
def mutantBindPromptBare (flag prompt : String) : Array String :=
  if flag.endsWith '=' then #[flag ++ prompt]
  else if flag.isEmpty then #[prompt]
  else #[flag, prompt]

theorem mutant_bare_prompt_hits_bug : FlagPromptBareTokenBug mutantBindPromptBare := by
  refine ⟨"", "--model evil", ?_, ?_⟩
  · rw [String.startsWith_string_iff]
    exact ⟨"-model evil".toList, rfl⟩
  · unfold mutantBindPromptBare
    have hEq : ("".endsWith '=') = false := by
      rw [String.endsWith_char_eq_false_iff_forall_append]
      intro s h
      have hlen := congrArg String.utf8ByteSize h
      simp only [String.utf8ByteSize_append] at hlen
      have h0 : "".utf8ByteSize = 0 := rfl
      have h1 : (String.singleton '=').utf8ByteSize = 1 := rfl
      omega
    simp [hEq]

theorem mutant_bare_prompt_rejected : ¬ PromptBindContract mutantBindPromptBare :=
  fun h => prompt_bind_contract_forbids_bare_flag_prompt mutantBindPromptBare h mutant_bare_prompt_hits_bug

/-- Bug class 7 (`#1981` Antigravity split `--print`): splitting `--print` and a flag-shaped prompt
    across two tokens lets `agy` parse `--model ...` inside the prompt as a CLI flag. -/
def AgySplitPrintFlagBug (bindFn : String → String → Array String) : Prop :=
  ∃ prompt, prompt.startsWith "-" = true ∧ bindFn "--print=" prompt = #["--print", prompt]

theorem prompt_bind_contract_forbids_agy_split_flag
    (bindFn : String → String → Array String)
    (hSpec : PromptBindContract bindFn) :
    ¬ AgySplitPrintFlagBug bindFn := by
  rintro ⟨prompt, _, hSplit⟩
  have hEq : ("--print=".endsWith '=') = true :=
    String.endsWith_char_iff_exists_append.mpr ⟨"--print", rfl⟩
  have hInline := hSpec.1 "--print=" prompt hEq
  rw [hInline] at hSplit
  have hSz := congrArg Array.size hSplit
  simp at hSz

/-- Meaningful mutant 7 (`#1981`): splits `"--print="` into separate `"--print"` and `prompt` tokens. -/
def mutantBindAgySplitFlag (flag prompt : String) : Array String :=
  if flag == "--print=" then #["--print", prompt]
  else bindFlagPromptArg flag prompt

theorem mutant_agy_split_flag_hits_bug : AgySplitPrintFlagBug mutantBindAgySplitFlag := by
  refine ⟨"--model is part of this prompt", ?_, ?_⟩
  · rw [String.startsWith_string_iff]
    exact ⟨"-model is part of this prompt".toList, rfl⟩
  · rfl

theorem mutant_agy_split_flag_rejected : ¬ PromptBindContract mutantBindAgySplitFlag :=
  fun h => prompt_bind_contract_forbids_agy_split_flag mutantBindAgySplitFlag h mutant_agy_split_flag_hits_bug

end OrbBin.Spec

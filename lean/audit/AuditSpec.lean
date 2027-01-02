/-
  Axiom, anti-vacuity, 10-Meta-Spec, and adversarial self-test audit for `Orb.Kernel` / `Orb.Spec`
  (CI gate, not part of the `Orb` library).

  Run after `lake build` from `lean/`:
    LEAN_PATH=.lake/build/lib/lean lean audit/AuditSpec.lean

  Fails (error exit) when:
  - any declaration in `Orb.Kernel` or `Orb.Spec` depends on `sorryAx` or on an axiom
    other than `propext`, `Classical.choice`, `Quot.sound`;
  - either module declares its own `axiom`;
  - a `theorem` in `Orb.Spec` concludes `True`, assumes `False`, or concludes a syntactic
    reflexive equality (`lhs = rhs` or `(lhs == rhs) = true` with `lhs == rhs`);
  - any of the 10 Universal Meta-Specs (`StickyFence`, `ClockDiscipline`, `ScopedAuthority`,
    `ConservedResource`, `ProjectionStability`, `EffectSafety`, `EffectLiveness`, `CostBound`,
    `ReplayIdempotence`, `GrammarConfinement`) or `MetaStepSpec` is missing from `Orb.Spec`;
  - a kernel export lacks a specification reference. The send reconciliation,
    snapshot admission and measurement exports require their dedicated theorem statements. Other
    exports require a declaration in Orb.Spec or Orb.RecoverySpec;
  - the built-in adversarial self-test fails to reject any of the 4 synthetic vacuous/reflexive
    theorem shapes (`bad_true_concl`, `bad_false_hyp`, `bad_refl_eq`, `bad_refl_beq`).
-/
import Lean
import Orb.Spec
import Orb.RecoverySpec
import Orb.States
import Orb.LineageSpec
import Orb.SnapshotAdmissionSpec
import Orb.SendSpec
import Orb.AnswerMeasurementWireSpec
import Orb.MutantSuite
import Orb.StatefulMutantSuite
import Orb.Lifecycle
import Orb.LifecycleEffectFence
import Orb.LifecycleSpec
import Orb.LifecycleMutants
import Orb.HarnessCloud
import Orb.HarnessCloudSpec
import Orb.HarnessCloudMutants
import Orb.ManagedNode
import Orb.ManagedNodeSpec
import Orb.ManagedNodeMutants

open Lean Elab Command

private def allowedAxioms : List Name := [``propext, ``Classical.choice, ``Quot.sound]

private def requiredMetaSpecs : List Name := [
  `Orb.Spec.StickyFence,
  `Orb.Spec.ClockDiscipline,
  `Orb.Spec.ScopedAuthority,
  `Orb.Spec.ConservedResource,
  `Orb.Spec.ProjectionStability,
  `Orb.Spec.EffectSafety,
  `Orb.Spec.EffectLiveness,
  `Orb.Spec.CostBound,
  `Orb.Spec.ReplayIdempotence,
  `Orb.Spec.GrammarConfinement,
  `Orb.Spec.MetaStepSpec
]

private def moduleConsts (env : Environment) (mod : Name) : CommandElabM (Array Name) := do
  let some idx := env.getModuleIdx? mod | throwError "module {mod} not loaded"
  return env.header.moduleData[idx.toNat]!.constNames.filter fun n => !n.isInternalDetail

private partial def stripForall : Expr → List Expr × Expr
  | .forallE _ d b _ => let (hs, c) := stripForall b; (d :: hs, c)
  | e => ([], e)

/-- Structural anti-vacuity predicate on a theorem statement `ty`. Returns `some reason` if rejected. -/
private def checkTheoremVacuity (ty : Expr) : Option String :=
  let (hyps, concl) := stripForall ty
  if concl.isConstOf ``True then
    some "vacuous theorem (concludes True)"
  else if hyps.any (·.isConstOf ``False) then
    some "vacuous theorem (assumes False)"
  else
    match concl.eq? with
    | some (_, lhs, rhs) =>
      if lhs == rhs then
        some "reflexive equality conclusion (lhs = lhs)"
      else
        match lhs.app4? ``BEq.beq with
        | some (_, _, a, b) =>
          if a == b && rhs.isConstOf ``Bool.true then
            some "reflexive boolean equality conclusion ((x == x) = true)"
          else none
        | none => none
    | none => none

/-- Adversarial self-test: verifies `checkTheoremVacuity` rejects all 4 synthetic bad theorem types. -/
private def runAdversarialSelfTest : CommandElabM Unit := do
  let natTy := mkConst ``Nat
  let zeroE := mkConst ``Nat.zero
  let badTrue := mkForall `x BinderInfo.default natTy (mkConst ``True)
  let badFalse := mkForall `h BinderInfo.default (mkConst ``False) (mkApp3 (mkConst ``Eq [Level.one]) natTy zeroE zeroE)
  let badReflEq := mkForall `x BinderInfo.default natTy
    (mkApp3 (mkConst ``Eq [Level.one]) natTy (mkBVar 0) (mkBVar 0))
  let badReflBeq := mkForall `x BinderInfo.default natTy
    (mkApp3 (mkConst ``Eq [Level.one]) (mkConst ``Bool)
      (mkApp4 (mkConst ``BEq.beq [Level.zero]) natTy zeroE (mkBVar 0) (mkBVar 0))
      (mkConst ``Bool.true))
  if (checkTheoremVacuity badTrue).isNone then
    throwError "Adversarial self-test failed: badTrue was not rejected"
  if (checkTheoremVacuity badFalse).isNone then
    throwError "Adversarial self-test failed: badFalse was not rejected"
  if (checkTheoremVacuity badReflEq).isNone then
    throwError "Adversarial self-test failed: badReflEq was not rejected"
  if (checkTheoremVacuity badReflBeq).isNone then
    throwError "Adversarial self-test failed: badReflBeq was not rejected"

#eval show CommandElabM Unit from do
  runAdversarialSelfTest
  let env ← getEnv
  let kernel ← moduleConsts env `Orb.Kernel
  let snapshotSpec ← moduleConsts env `Orb.SnapshotAdmissionSpec
  let spec := (← moduleConsts env `Orb.Spec) ++ (← moduleConsts env `Orb.RecoverySpec) ++ snapshotSpec
  let send ← moduleConsts env `Orb.Send
  let measurement ← moduleConsts env `Orb.AnswerMeasurement
  let measurementSpec := (← moduleConsts env `Orb.AnswerMeasurementSpec) ++
    (← moduleConsts env `Orb.AnswerMeasurementWireSpec)
  let sendSpec ← moduleConsts env `Orb.SendSpec
  let states ← moduleConsts env `Orb.States
  let lineage ← moduleConsts env `Orb.Lineage
  let lineageSpec ← moduleConsts env `Orb.LineageSpec
  let mutants ← moduleConsts env `Orb.MutantSuite
  let statefulMutants ← moduleConsts env `Orb.StatefulMutantSuite
  let lifecycle ← moduleConsts env `Orb.Lifecycle
  let lifecycleEffectFence ← moduleConsts env `Orb.LifecycleEffectFence
  let lifecycleSpec ← moduleConsts env `Orb.LifecycleSpec
  let lifecycleMutants ← moduleConsts env `Orb.LifecycleMutants
  let harnessCloud ← moduleConsts env `Orb.HarnessCloud
  let harnessCloudSpec ← moduleConsts env `Orb.HarnessCloudSpec
  let harnessCloudMutants ← moduleConsts env `Orb.HarnessCloudMutants
  let managedNode ← moduleConsts env `Orb.ManagedNode
  let managedNodeSpec ← moduleConsts env `Orb.ManagedNodeSpec
  let managedNodeMutants ← moduleConsts env `Orb.ManagedNodeMutants
  let allMutants := mutants ++ statefulMutants ++ lifecycleMutants ++ harnessCloudMutants ++ managedNodeMutants
  let mut errors : Array String := #[]
  for req in requiredMetaSpecs do
    unless env.contains req do
      errors := errors.push s!"missing required Meta-Spec in Orb.Spec: {req}"
  for n in kernel ++ states ++ spec ++ send ++ measurement ++ sendSpec ++ measurementSpec ++ lineage ++ lineageSpec ++ lifecycle ++ lifecycleEffectFence ++ lifecycleSpec ++ harnessCloud ++ harnessCloudSpec ++ managedNode ++ managedNodeSpec ++ allMutants do
    let some ci := env.find? n | continue
    if ci matches .axiomInfo _ then
      errors := errors.push s!"{n}: declares an axiom"
    let axs ← liftCoreM <| collectAxioms n
    for a in axs do
      unless allowedAxioms.contains a do
        errors := errors.push s!"{n}: depends on {a}"
  let mut theorems : Nat := 0
  for n in states ++ spec ++ sendSpec ++ measurementSpec ++ lineageSpec ++ lifecycleSpec ++ harnessCloudSpec ++ managedNodeSpec ++ allMutants do
    let some (.thmInfo t) := env.find? n | continue
    theorems := theorems + 1
    if let some reason := checkTheoremVacuity t.type then
      errors := errors.push s!"{n}: {reason}"
  let mut mutantKills : Nat := 0
  for n in allMutants do
    if let some (.thmInfo t) := env.find? n then
      if t.type.isAppOf ``Ne then
        mutantKills := mutantKills + 1
  let mut exports : Nat := 0
  for n in kernel do
    let some sym := getExportNameFor? env n | continue
    exports := exports + 1
    if n == ``Orb.Kernel.sendReconcileStep || n == ``Orb.Kernel.measureAnswerStep ||
        n == ``Orb.Kernel.snapshotAdmitted then
      -- A helper call or incidental use in a proof body cannot certify the ABI.
      let (proof, declarations) := if n == ``Orb.Kernel.sendReconcileStep then
          (`Orb.Send.send_reconcile_clear_iff, sendSpec)
        else if n == ``Orb.Kernel.snapshotAdmitted then
          (`Orb.Kernel.SnapshotProof.admits_iff, snapshotSpec)
        else (`Orb.AnswerMeasurement.Wire.wire_refines, measurementSpec)
      let covered := declarations.contains proof && match env.find? proof with
        | some (.thmInfo t) => t.type.getUsedConstants.contains n
        | _ => false
      unless covered do
        errors := errors.push s!"{n} (export {sym}): missing direct theorem statement in {proof}"
    else
      let used := spec.any fun s => match env.find? s with
        | some ci => ci.type.getUsedConstants.contains n ||
            (ci.value?.map (·.getUsedConstants.contains n)).getD false
        | none => false
      unless used do
        errors := errors.push s!"{n} (export {sym}): not referenced by any Orb.Spec declaration"
  let mut metaStepSpecs : Nat := 0
  for n in spec do
    let some ci := env.find? n | continue
    if ci.type.isAppOf ``Orb.Spec.MetaStepSpec then
      metaStepSpecs := metaStepSpecs + 1
  if theorems == 0 || exports == 0 || metaStepSpecs < 15 || mutantKills < 36 ||
      statefulMutants.isEmpty || lifecycleMutants.isEmpty || harnessCloudMutants.isEmpty || managedNodeMutants.isEmpty then
    errors := errors.push s!"audit found {theorems} theorems / {exports} exports / {metaStepSpecs} MetaStepSpecs / {mutantKills} mutant kills; expected theorems > 0, exports > 0, metaStepSpecs >= 15, mutantKills >= 36"
  unless errors.isEmpty do
    throwError "Orb spec audit failed:\n{String.intercalate "\n" errors.toList}"
  logInfo m!"Orb spec audit OK: {kernel.size + states.size + spec.size + send.size + sendSpec.size + measurement.size + measurementSpec.size + lineage.size + lineageSpec.size + lifecycle.size + lifecycleEffectFence.size + lifecycleSpec.size + harnessCloud.size + harnessCloudSpec.size + managedNode.size + managedNodeSpec.size + allMutants.size} declarations, {theorems} theorems ({mutantKills} mutant kills), {exports} exports, {metaStepSpecs} MetaStepSpec instances, 10 Meta-Specs + adversarial self-test verified, axioms ⊆ {allowedAxioms}"
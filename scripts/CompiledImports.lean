import Lean.Environment

/- Read only freshly built Lake artifacts from the same job. Compacted regions
   require a matching Lean toolchain. Do not feed downloaded PR artifacts here. -/
def main (args : List String) : IO Unit := do
  for path in args do
    let (data, _) ← Lean.readModuleData path
    IO.println (Lean.toJson (data.imports.map fun i => i.module.toString)).compress

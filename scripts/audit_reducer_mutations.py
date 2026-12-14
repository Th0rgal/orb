"""Recompile executable Lean reducers and require specific existing witnesses to fail."""
import json
import os
import re
from pathlib import Path
import subprocess
import tempfile

LEAN = Path(__file__).resolve().parents[1] / "lean"
# Executable module, proof module, witness, exact replacement.
CASES = [
    ("Kernel", "RecoverySpec", "rejects_max_seen",
     "through > covered && after != covered", "through > covered && false"),
    ("Kernel", "SendSpec", "wire_preserves_replacement",
     "draftInScope == 1 && revision == draftRevision", "draftInScope == 1"),
    ("Kernel", "AnswerMeasurementWireSpec", "adjacent_token",
     "checked != 0 && checked == rendered then 4", "checked != 0 then 4"),
    ("Send", "SendSpec", "kill_content_match",
     "| .unkeyed => { phase }", "| .unkeyed => { phase := .accepted }"),
    ("Lineage", "LineageSpec", "as_of_source_revision",
     "s = source ∧ r ≤ ceiling", "s = source"),
]


def check(root, module, *, emit=False):
    path = f"Orb/{module}"
    cmd = ["lean", "-j1", "--json", path + ".lean"]
    if emit:
        cmd.extend(["-o", path + ".olean"])
    result = subprocess.run(cmd, cwd=root, env=dict(os.environ, LEAN_PATH=str(root)),
                            text=True, stdout=subprocess.PIPE, timeout=180)
    messages = [json.loads(line) for line in result.stdout.splitlines()]
    errors = [m for m in messages if m["severity"] == "error"]
    if result.returncode or errors:
        if emit or result.returncode != 1 or not errors:
            raise RuntimeError(result.stdout[-2000:] or f"Lean exited {result.returncode}")
    return errors


def audit(root):
    orb = root / "Orb"
    orb.mkdir()
    for name in ("AnswerMeasurement", "AnswerMeasurementSpec"):
        path = name + ".lean"
        (orb / path).write_bytes((LEAN / "Orb" / path).read_bytes())
        check(root, name, emit=True)
    for module, spec, *_ in CASES:
        for name in (module, spec):
            path = name + ".lean"
            (orb / path).write_bytes((LEAN / "Orb" / path).read_bytes())
    for module in dict.fromkeys(case[0] for case in CASES):
        check(root, module, emit=True)
    for spec in dict.fromkeys(case[1] for case in CASES):
        errors = check(root, spec)
        if errors:
            raise RuntimeError(f"Broken control {spec}: {errors[0]}")
        print(f"PASS control {spec}", flush=True)

    for module, spec, witness, old, new in CASES:
        path = orb / (module + ".lean")
        original = path.read_text()
        if original.count(old) != 1:
            raise ValueError(f"Mutation site changed for {witness}")
        path.write_text(original.replace(old, new))
        check(root, module, emit=True)
        errors = check(root, spec)
        proof = (orb / (spec + ".lean")).read_text()
        block = re.search(rf"^theorem {witness} :.*?(?=\n\n|\Z)", proof, re.M | re.S)
        if not block or block.group().count("by decide") != 1:
            raise ValueError(f"Witness changed: {witness}")
        line = proof.count("\n", 0, block.start() + block.group().index("by decide")) + 1
        hits = [e for e in errors if e["pos"]["line"] == line]
        if len(hits) != 1 or not (
            hits[0]["data"].startswith("Tactic `decide` proved that the proposition")
            and hits[0]["data"].strip().endswith("is false")
        ):
            raise RuntimeError(f"{witness} survived or failed unexpectedly: {hits or errors[:1]}")
        print(f"REJECTED {spec}:{line} {witness}: {hits[0]['data']}", flush=True)
        path.write_text(original)
        check(root, module, emit=True)


if __name__ == "__main__":
    with tempfile.TemporaryDirectory() as work:
        audit(Path(work))

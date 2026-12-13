"""Advisory audit only. Compare actual Lake imports to source predictions."""
import hashlib
import json
from pathlib import Path
import subprocess
import sys

import ci_native_shadow as shadow


def inspect_artifacts(files, desktop):
    artifacts = {}
    for path in files:
        name = shadow.module(path)
        if not name or (not desktop and path.startswith("lean/OrbDesktop/")):
            continue
        package = Path("lean") if name.startswith("Orb.") else Path(*path.split("/")[:2])
        artifact = package / ".lake/build/lib/lean" / (name.replace(".", "/") + ".olean")
        if artifact.is_file():
            if name in artifacts:
                raise ValueError(f"duplicate module {name}")
            artifacts[name] = artifact
    result = {}
    names = sorted(artifacts)
    # Bound mapped compacted regions and argv even on large builds.
    for i in range(0, len(names), 64):
        batch = names[i:i + 64]
        lines = subprocess.check_output(
            ["lean", "--run", "scripts/CompiledImports.lean", *(artifacts[n] for n in batch)],
            text=True).splitlines()
        for name, line in zip(batch, lines, strict=True):
            result[name] = sorted(set(json.loads(line)))
    return result


def audit(files, roots, imports, desktop):
    paths = {shadow.module(p): p for p in files if shadow.module(p)}
    issues = set()
    closures = {}
    for target, path in roots.items():
        if (target == shadow.DESKTOP) != desktop:
            continue
        pending, seen = [shadow.module(path)], set()
        while pending:
            name = pending.pop()
            if name in seen:
                continue
            seen.add(name)
            if name not in imports:
                issues.add(f"missing compiled module {name}")
                continue
            predicted = files[paths[name]][0]
            for dep in sorted(set(predicted) - set(imports[name])):
                if dep in paths:
                    issues.add(f"unconfirmed source import {name} -> {dep}")
            for dep in imports[name]:
                if dep in paths:
                    pending.append(dep)
                    if dep not in predicted:
                        issues.add(f"omitted import {name} -> {dep}")
                elif dep.partition(".")[0] not in shadow.EXTERNAL:
                    issues.add(f"unknown import {name} -> {dep}")
        closures[target] = sorted(seen)
    if not closures:
        issues.add("empty target inventory")
    return closures, sorted(issues)


def main(scope, destination):
    if scope not in ("desktop", "test"):
        raise ValueError(scope)
    version = subprocess.check_output(["lean", "--version"], text=True).strip()
    pin = Path("lean/lean-toolchain").read_text().strip().split(":v")[-1]
    if not version.startswith(f"Lean (version {pin},"):
        raise ValueError(f"expected Lean {pin}, got {version}")
    head = shadow.commit("HEAD")
    files = shadow.read_tree(head, {})
    _, roots, _ = shadow.build_graph(files)
    imports = inspect_artifacts(files, scope == "desktop")
    closures, issues = audit(files, roots, imports, scope == "desktop")
    evidence = dict(schema=1, scope=scope, commit=head,
                    tree=shadow.git("rev-parse", head + "^{tree}").decode().strip(),
                    planner=hashlib.sha256(Path(shadow.__file__).read_bytes()).hexdigest(),
                    toolchain=version,
                    imports=imports, closures=closures, issues=issues)
    Path(destination).write_text(json.dumps(evidence, sort_keys=True) + "\n")
    for issue in issues:
        print(issue, file=sys.stderr)
    return int(bool(issues))


if __name__ == "__main__":
    sys.exit(main(*sys.argv[1:]))

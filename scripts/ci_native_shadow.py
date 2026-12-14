"""Report native binary impact without changing GitHub job or release selection.

Run with --base <base commit> --head <synthetic merge commit>. Use --replay N
for the last N first-parent changes. Reads Git objects only. Never imports or
runs code from either snapshot. See docs/ci/native-shadow.md for limitations.
"""
import argparse
from collections import defaultdict
from functools import lru_cache
import io
import json
from pathlib import Path
import posixpath
import re
import subprocess
import tomllib

import ci_plan

ROOT = Path(__file__).resolve().parents[1]
DRIVER = "scripts/build_orb_bins.sh"
DOMAINS = "ci/domains.toml"
TESTS = {"orb-net-leaf-test", "orb-bin-test", "orb-node-test", "orb-core-test",
         "orb-spec-runner", "orb-airvpn-sidecar-test", "orb-locald-test", "orb-client-test"}
DESKTOP = "orb-desktop-native"
EXTERNAL = {"Std", "Lean", "LeanSys", "LeanUI", "Init"}


def git(*args, stdin=None):
    return subprocess.check_output(["git", *args], cwd=ROOT, input=stdin,
                                   stderr=subprocess.PIPE)


def commit(ref):
    return git("rev-parse", "--verify", "--end-of-options", ref + "^{commit}").decode().strip()


def module(path):
    if not path.startswith("lean/") or not path.endswith(".lean"):
        return None
    parts = path[5:-5].split("/")
    if len(parts) >= 2 and parts[0] == "Orb":
        return ".".join(parts)
    if len(parts) >= 2 and parts[:2] == ["OrbDesktop", "LeanUI"]:
        return ".".join(parts[1:])
    if len(parts) >= 2 and parts[0] == parts[1]:
        return ".".join(parts[1:])
    return None


def imports(text):
    # Only scan Lean's header. Strip nested comments even after "module"
    # or inside an import, without interpreting "--" in a block comment.
    depth = 0
    for raw in text.splitlines():
        pieces = []
        start = 0
        for match in re.finditer(r"/-|-/|-(?=-)", raw):
            if depth:
                if match[0] == "/-":
                    depth += 1
                elif match[0] == "-/":
                    depth -= 1
                    start = match.end()
            elif match[0] == "-":
                raw = raw[:match.start()]
                break
            elif match[0] == "/-":
                pieces.append(raw[start:match.start()])
                depth = 1
        if not depth:
            pieces.append(raw[start:])
        line = " ".join(pieces).strip()
        if not line or line in ("prelude", "module"):
            continue
        if re.match(r"(?:module|prelude)\b", line):
            raise ValueError("unsupported module header")
        if not re.match(r"(?:(?:public|meta|private)\s+)*import\b", line):
            if re.fullmatch(r"(?:public|meta|private)(?:\s+(?:public|meta|private))*", line):
                raise ValueError("split import modifier")
            return
        match = re.fullmatch(r"(?:(?:public|meta)\s+)*import\s+([A-Za-z0-9_.]+)", line)
        if not match:
            raise ValueError("unsupported import syntax")
        yield match[1]
    if depth:
        raise ValueError("unterminated header comment")


def dependencies(path, text):
    # Arbitrary compile-time IO may read files outside any native domain.
    # Refuse the graph for both snapshots until such inputs are modelled.
    if re.search(r"\b(?:run_io|run_cmd|elab|elab_rules)\b|(?m:^\s*#eval\b)", text):
        raise ValueError(f"unmodelled compile-time effects in {path}")
    return structural_edges(path, text)


def structural_edges(path, text):
    includes = re.findall(r'\binclude_(?:str|bytes)\s+"([^"\\]+)"', text)
    if len(includes) != len(re.findall(r"\binclude_(?:str|bytes)\b", re.sub(r"(?m)^\s*--.*$", "", text))):
        raise ValueError(f"unresolved embedded input in {path}")
    resolved = tuple(posixpath.normpath(posixpath.join(posixpath.dirname(path), x)) for x in includes)
    if any(x.startswith(("/", "../")) or x in (".", "..") for x in resolved):
        raise ValueError(f"embedded input outside tree in {path}")
    return tuple(imports(text)), resolved


def read_tree(rev, cache):
    return scan_tree(rev, cache, dependencies)


def scan_tree(rev, cache, parse):
    # Batch and memoize parsed headers by immutable blob across historical runs.
    entries, regular = {}, set()
    for entry in git("ls-tree", "-rz", rev).split(b"\0"):
        if not entry:
            continue
        metadata, raw_path = entry.split(b"\t", 1)
        mode, _, oid = metadata.split()
        path = raw_path.decode()
        if mode in (b"100644", b"100755"):
            regular.add(path)
        if path in (DRIVER, DOMAINS) or module(path) or path.endswith("/lakefile.lean"):
            if mode not in (b"100644", b"100755"):
                raise ValueError(f"unsupported input mode for {path}")
            entries[path] = oid
    pending = [(path, oid) for path, oid in entries.items() if (parse, path, oid) not in cache]
    if pending:
        stream = io.BytesIO(git("cat-file", "--batch", stdin=b"".join(oid + b"\n" for _, oid in pending)))
        for path, oid in pending:
            found, kind, size = stream.readline().split()
            if found != oid or kind != b"blob":
                raise ValueError(f"missing blob for {path}")
            text = stream.read(int(size)).decode()
            if stream.read(1) != b"\n":
                raise ValueError(f"bad blob for {path}")
            cache[parse, path, oid] = parse(path, text) if module(path) else text
    files = {path: cache[parse, path, oid] for path, oid in entries.items()}
    for path, data in files.items():
        if module(path) and not set(data[1]) <= regular:
            raise ValueError(f"embedded file missing from {path}")
    return files


def build_graph(files):
    """Map each source or embedded input to importers and Lake executable leaves."""
    block = re.search(r"(?ms)^ALL_BINS=\(\n(.*?)^\)", files[DRIVER])
    if not block:
        raise ValueError("unknown staging list")
    staged = {line.strip().strip('"') for line in block[1].splitlines()}
    if not staged or any(not re.fullmatch("[a-z0-9-]+", x) for x in staged):
        raise ValueError("unsupported staging list")
    tests = set(re.findall(r"\borb-[a-z-]+-test\b", files[DRIVER]))
    if tests | {"orb-client-test", "orb-spec-runner"} != TESTS:
        raise ValueError("unexpected test inventory")
    required = staged | TESTS | {DESKTOP}
    paths = {module(p): p for p in files if module(p)}
    reverse, roots = defaultdict(set), {}
    for path, data in files.items():
        if module(path):
            deps, includes = data
            for dep in deps:
                if dep in paths or dep.split(".")[0] not in EXTERNAL:
                    reverse[paths[dep]].add(path)
            for embedded in includes:
                reverse[embedded].add(path)
        elif path.endswith("/lakefile.lean"):
            for name, body in re.findall(r"(?ms)^lean_exe «([^»]+)» where\n(.*?)(?=^\S|\Z)", data):
                alias = re.search(r'(?m)^  exeName := "([^"]+)"$', body)
                target = alias[1] if alias else name
                if target in required:
                    root = re.search(r"(?m)^  root := `([A-Za-z0-9_.]+)$", body)
                    if not root or target in roots:
                        raise ValueError(f"missing or duplicate root for {target}")
                    roots[target] = paths[root[1]]
    if required != roots.keys():
        raise ValueError(f"missing binary roots {sorted(required - roots.keys())}")
    domains = tomllib.loads(files[DOMAINS])["domain"]
    if not domains or any(not d.get("paths") or not (d.get("full") or "jobs" in d) for d in domains):
        raise ValueError("invalid impact domains")
    return reverse, roots, domains


def consumers(reverse, roots, changes):
    pending, seen = list(changes), set()
    while pending:
        path = pending.pop()
        if path not in seen:
            seen.add(path)
            pending.extend(reverse.get(path, ()))
    return {name for name, path in roots.items() if path in seen}


# Execution and wire contracts are separate from compiled import edges.
# Changes to one participant may require its peers and their integration
# tests even when the peer's executable is byte-for-byte unchanged.
IPC_GROUPS = (
    ({"orb-locald", "sandboxed-mcp", DESKTOP}, {"orb-locald-test", "orb-bin-test"}),
    ({"orb-core", "sandboxed-node", "sandboxed-mcp"}, {"orb-core-test", "orb-node-test", "orb-bin-test"}),
    ({"orb-privd", "orb-sudo"}, {"orb-bin-test"}),
)


def assess(paths, before, after):
    """Union both closures. Refuse to narrow on any unmodelled native input."""
    affected, jobs, reasons = set(), set(), []
    for reverse, roots, domains in (before, after):
        affected.update(consumers(reverse, roots, paths))
        plan = ci_plan.plan(paths, domains)
        jobs.update(plan["jobs"])
        reasons.extend(plan["reasons"])
    if before[1] != after[1]:
        reasons.append("binary inventory changed")
    for path in paths:
        if path in (DRIVER, DOMAINS, "scripts/ci_native_shadow.py", "scripts/test_ci_native_shadow.py"):
            reasons.append(f"planner or driver changed: {path}")
        if path.startswith(("lean/Orb/", "shared/orb-spec/", "scripts/gen_orb_kernel",
                            "scripts/gen_kernel_bindings", "scripts/build_orb_kernel",
                            "android_dashboard/app/src/main/jni")):
            jobs.update({"wf:kernel-abi", "wf:android-apk", "orb-unit", "orb-browser"})
        # Only a module can rely on imports alone. An embedded fixture may
        # also be read at runtime by a different test, binary or build tool.
        if module(path):
            if not any(consumers(reverse, roots, [path]) for reverse, roots, _ in (before, after)):
                reasons.append(f"no executable closure for {path}")
        elif (path.startswith(("lean/", "shaders/")) or
                any("test" in ci_plan.plan([path], domains)["jobs"] for _, _, domains in (before, after))):
            reasons.append(f"unmodelled native input: {path}")
    # Expand the participants reached by actual imports, without claiming
    # every protocol of a peer also changed.
    direct = affected.copy()
    for participants, tests in IPC_GROUPS:
        if participants & direct:
            affected.update((participants | tests) & after[1].keys())
    if DESKTOP in affected:
        jobs.update({"orb-desktop-shell", "wf:leanui-parity"})
    if affected - {DESKTOP}:
        jobs.add("test")
    # Docker copies the staged binaries from lean-bins on warm runs.
    # It moves the bundled sidecar test out and executes it.
    if affected - TESTS - {DESKTOP} or "orb-airvpn-sidecar-test" in affected:
        jobs.add("docker")
    if reasons:
        return fallback(sorted(set(reasons)))
    return {"shadow_only": True, "fallback": False, "jobs": sorted(jobs),
            "affected": sorted(affected), "no_import_path": sorted(after[1].keys() - affected)}


def fallback(reasons):
    return {"shadow_only": True, "fallback": True, "jobs": "all", "affected": "all",
            "no_import_path": [], "reasons": reasons}


def compare(base, head, graph):
    try:
        base, head = commit(base), commit(head)
        if git("merge-base", base, head).decode().strip() != base:
            return fallback(["expected the base and its synthetic merge candidate"])
        paths = git("diff", "--no-renames", "--name-only", "-z", base, head).decode().split("\0")[:-1]
        return assess(paths, graph(base), graph(head))
    except (OSError, ValueError, KeyError, TypeError, subprocess.CalledProcessError) as error:
        return fallback([f"graph unavailable: {error}"])


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    source = parser.add_mutually_exclusive_group(required=True)
    source.add_argument("--base")
    source.add_argument("--replay", type=int)
    parser.add_argument("--head", default="HEAD")
    args = parser.parse_args()
    cache = {}

    @lru_cache(maxsize=2)
    def graph(rev):
        return build_graph(read_tree(rev, cache))

    if args.replay is None:
        print(json.dumps(compare(args.base, args.head, graph), indent=2))
    else:
        if args.replay <= 0:
            parser.error("--replay requires a positive count")
        commits = git("rev-list", "--first-parent", "-n", str(args.replay + 1), commit(args.head)).decode().split()
        for base, head in zip(commits[1:], commits):
            print(json.dumps({"base": base, "head": head, **compare(base, head, graph)}))


if __name__ == "__main__":
    main()

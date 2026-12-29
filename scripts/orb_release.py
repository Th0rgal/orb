#!/usr/bin/env python3
"""Build Orb's Lean binaries once: CI packages them, deploys and agents fetch them.

CI's Test job builds and tests the native binaries for the exact Git tree it
checked out. This script turns that build into two artifacts keyed by the tree
hash, so the same tree is never compiled again on agent-core or spark:

  orb-release-x86_64-<tree>   the binaries `orb-deploy` installs (tar + manifest)
  lean-cas-<tree>             the portable turbo-lean CAS (.olean/.ilean/.c)

Commands:

  check-x86-isa FILE                              check a staged Linux executable
  package  --out DIR [--tree T] [--commit C]      (CI) tar the built binaries
  pack-cas --out DIR [--tree T] [--commit C]      (CI) export the turbo-lean CAS
  fetch    --core-rev C --dest DIR                the binaries for commit C, see below
  fetch    --tree T --dest DIR                    download, verify, unpack one exact tree
  cache-pull [--rev REV]                          import the nearest ancestor's CAS pack

Trust: only artifacts uploaded by `.github/workflows/ci.yml` runs of this
repository from one of its own branches are accepted (fork PRs never are).
CI uploads them as the Test job's last steps, so they exist only when that
job's build and every test step passed. Pushing such a branch already requires write
access to the repository. The GitHub token is sent to api.github.com only,
never to the blob storage the download redirects to.

Tree, not commit: a squash merge onto an unchanged master has exactly the tree
the PR's merge ref was tested with, so its artifact serves the master commit.

A commit that changes no Lean input has no artifact of its own: CI skips the Test
job. `--core-rev` then takes the nearest ancestor's, by the same rule CI skipped it.
Exit 75 means "not published yet, or GitHub is unreachable: try again later". Any
other failure is real, and a bad artifact never falls back to an older one.
"""
from __future__ import annotations

import argparse
import hashlib
import http.client
import json
import os
import platform
import re
import shutil
import subprocess
import sys
import tarfile
import tempfile
import urllib.error
import urllib.parse
import urllib.request
import zipfile
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
REPO = os.environ.get("ORB_RELEASE_REPO", "Th0rgal/orb")
API = "https://api.github.com"
WORKFLOW_PATH = ".github/workflows/ci.yml"
SCHEMA = 1
MAX_ZIP_BYTES = 2 << 30
DEFAULT_TOKEN_FILES = (
    "/root/.config/sandboxed-sh/development-identity/current/github-token",
)

# Binaries `orb-deploy` needs, plus the test binaries so a deploy or an agent
# can re-run the suites against exactly what CI tested.
RELEASE_BINS = {
    "orb-core": "lean/OrbCore/.lake/build/bin/orb-core",
    "orb-core-test": "lean/OrbCore/.lake/build/bin/orb-core-test",
    "orb-spec-runner": "lean/OrbCore/.lake/build/bin/orb-spec-runner",
    "sandboxed-node": "lean/OrbNode/.lake/build/bin/sandboxed-node",
    "orb-node-test": "lean/OrbNode/.lake/build/bin/orb-node-test",
    "sandboxed-mcp": "lean/OrbBin/.lake/build/bin/sandboxed-mcp",
    "orb-privd": "lean/OrbBin/.lake/build/bin/orb-privd",
}
# Fleet workers only: Core itself runs on x86_64.
AARCH64_BINS = {name: RELEASE_BINS[name] for name in ("sandboxed-node", "orb-node-test", "sandboxed-mcp", "orb-privd")}
TAR_NAME = "release.tar"
PACK_NAME = "lean-cas.tlpack"
MANIFEST = "manifest.json"


class ReleaseError(Exception):
    """A published release that must not be installed, or a local failure."""


class NoRelease(ReleaseError):
    """CI has not published a usable release (yet). Worth asking again later."""


class Unreachable(Exception):
    """GitHub did not answer. Says nothing about whether a release exists."""


# EX_TEMPFAIL: nothing is wrong and nothing changed; the same command can succeed later.
EXIT_RETRY = 75


def sha256_file(path: Path) -> str:
    h = hashlib.sha256()
    with open(path, "rb") as f:
        for chunk in iter(lambda: f.read(1 << 20), b""):
            h.update(chunk)
    return h.hexdigest()


def machine_arch() -> str:
    m = platform.machine().lower()
    return {"amd64": "x86_64", "arm64": "aarch64"}.get(m, m)


def release_bins(arch: str) -> dict[str, str]:
    return AARCH64_BINS if arch == "aarch64" else RELEASE_BINS


def git(*args: str, cwd: Path = ROOT) -> str:
    return subprocess.check_output(["git", *args], cwd=cwd, text=True).strip()


def tree_of(rev: str, cwd: Path = ROOT) -> str:
    return git("rev-parse", f"{rev}^{{tree}}", cwd=cwd)


def release_name(tree: str, arch: str) -> str:
    return f"orb-release-{arch}-{tree}"


def cas_name(tree: str) -> str:
    return f"lean-cas-{tree}"


def toolchain_key(root: Path = ROOT) -> dict:
    lean = root / "lean"
    return {
        "lean_toolchain": (lean / "lean-toolchain").read_text().strip(),
        "turbo_lean_revision": (lean / "turbo-lean-revision").read_text().strip(),
    }


def run_metadata() -> dict:
    return {k: os.environ[v] for k, v in (
        ("run_id", "GITHUB_RUN_ID"), ("run_attempt", "GITHUB_RUN_ATTEMPT"),
        ("event", "GITHUB_EVENT_NAME"), ("ref", "GITHUB_REF")) if os.environ.get(v)}


def write_json(path: Path, doc: dict) -> None:
    path.write_text(json.dumps(doc, indent=2, sort_keys=True) + "\n")


# --------------------------------------------------------------------------- package

# In 64-bit mode, opcodes 0x62 (EVEX: AVX-512 / APX), 0xd5 (APX REX2), and
# 0xc4/0xc5 (3-byte/2-byte VEX: AVX/AVX2/BMI/FMA/AMX) are never baseline x86-64
# instructions, regardless of how objdump formats or omits textual prefixes.
_ENCODED_NON_BASELINE = re.compile(
    rb"(?:(?:26|2e|36|3e|64|65|66|67|f0|f2|f3)\s+)*(?:62|d5|c4|c5)\b"
)
# Match instruction fields only, never branch destinations or symbol names.
# Reject all VEX/EVEX vector, APX REX2/EGPR, and AVX-512 mask operations on the baseline path.
_FORBIDDEN = re.compile(
    rb"(?:(?:\{[^}]+\}|data16|addr32|lock|notrack|bnd|[cdefgs]s|rep\w*|rex\S*)\s+)*"
    rb"(?:v\w+|k\w+|tile\w+|ldtilecfg|sttilecfg|"
    rb"(?:andn|bextr|blsi|blsmsk|blsr|bzhi|mulx|pdep|pext|rorx|"
    rb"sarx|shlx|shrx|tzcnt|lzcnt|movbe|adcx|adox)[bwlq]?)\b"
)
_NON_BASELINE_OPERAND_OR_PREFIX = re.compile(
    rb"%zmm\d*\b|%r(?:1[6-9]|2\d|3[01])[dwb]?\b|\{(?:evex|rex2|vex\w*|nf|zu)\b"
)
# Only exempt named variants of libraries that select implementations at
# runtime. A suffix such as _avx2 on an ordinary application function is not
# dispatch evidence. Lean's static GMP uses its own CPU family names.
_DISPATCH = re.compile(
    rb"(?:__gmpn_\w+_(?:coreihwl|coreibwl|zen)|"
    rb"(?:__(?:mem|str|wmem|wcs|sin|cos|exp|log|pow|atan|ieee754)|"
    rb"(?:aes|sha|chacha|poly1305|gcm|openssl)_)[\w.]*_"
    rb"(?:avx\w*|fma\w*|bmi\w*|evex\w*|haswell|skylake)(?:_\w+)?)",
    re.IGNORECASE,
)
# These baseline Lean runtime routines use REP BSF for nonzero inputs.
# objdump calls that encoding TZCNT even when built without BMI1. No other
# instructions in these functions are exempt.
_REP_BSF = re.compile(
    rb"__gmpn_gcd_(?:11_bt2|22)$|_Z(?:L?\d+_?mi_(?:b?bitmap_|bchunk_|theap_area_visit_blocks)|"
    rb"NKSt3__17num_get.*__do_get_integral|NSt3__118__bitset_partition)"
)


def _baseline_bit_scan(symbol: bytes, raw: bytes) -> bool:
    # Lean 4.37.1 runtime/object.cpp guards countr_zero with n == 0.
    # Linux x64 tests ECX and selects RDX only for nonzero inputs,
    # where REP BSF and TZCNT agree. Flags are overwritten.
    if symbol == b"lean_int_trailing_zeros":
        return raw.split() == [b"f3", b"48", b"0f", b"bc", b"d1"]
    # The bundled CaDiCaL skips this scan when x ^ (x-1) <= x-1
    # (unsigned), which includes zero. A compare resets the flags.
    if symbol == b"_ZN7CaDiCaL6Solver26transition_to_steady_stateEv":
        return raw.split() == [b"f3", b"0f", b"bc", b"c8"]
    return bool(_REP_BSF.match(symbol))


def check_release_instructions(name: str, path: Path) -> None:
    """Stream disassembly with raw instruction bytes because orb-core-test alone is over 100 MiB."""
    cmd = ["objdump", "-d", "-w", str(path)]
    symbol = b""
    seen = False
    try:
        with tempfile.TemporaryFile() as errors, subprocess.Popen(
            cmd, env={**os.environ, "LC_ALL": "C"}, stdout=subprocess.PIPE, stderr=errors,
        ) as proc:
            for line in proc.stdout:
                if line.endswith(b">:\n"):
                    symbol = line.partition(b"<")[2][:-3]
                    continue
                parts = line.split(b"\t", 2)
                if len(parts) < 2 or not parts[0].endswith(b":"):
                    continue
                raw_bytes = parts[1].strip()
                if not raw_bytes:
                    continue
                instruction = parts[2].strip() if len(parts) > 2 else b""
                seen = True
                enc_hit = _ENCODED_NON_BASELINE.match(raw_bytes)
                hit = _FORBIDDEN.match(instruction)
                if not enc_hit and not hit and not _NON_BASELINE_OPERAND_OR_PREFIX.search(instruction):
                    continue
                if _DISPATCH.fullmatch(symbol):
                    continue
                if (
                    not enc_hit
                    and instruction.startswith(b"tzcnt")
                    and not _NON_BASELINE_OPERAND_OR_PREFIX.search(instruction)
                    and _baseline_bit_scan(symbol, raw_bytes)
                ):
                    continue
                detail = (symbol + b" " + line.strip()).decode(errors="replace")
                raise ReleaseError(f"{name} has a non-baseline x86 instruction: {detail}")
            if proc.wait() or errors.tell() or not seen:
                errors.seek(0)
                detail = errors.read(512).decode(errors="replace").strip()
                raise ReleaseError(f"cannot disassemble {name} with objdump: {detail or 'no instructions'}")
    except OSError as exc:
        raise ReleaseError(f"cannot disassemble {name} with objdump: {exc}") from exc


def check_release_isa(name: str, path: Path) -> None:
    """Check both declared loader requirements and actual machine code."""
    try:
        result = subprocess.run(
            ["readelf", "--file-header", "--notes", str(path)],
            env={**os.environ, "LC_ALL": "C"}, capture_output=True, text=True, errors="replace",
        )
    except OSError as exc:
        raise ReleaseError(f"cannot inspect {name} with GNU readelf: {exc}") from exc
    if result.returncode or result.stderr:
        raise ReleaseError(f"cannot inspect {name} with GNU readelf: {result.stderr.strip()}")
    lines = result.stdout.splitlines()
    if not any(line.strip().startswith("Machine:") and "X86-64" in line for line in lines):
        raise ReleaseError(f"expected an x86-64 ELF for {name}")
    # GNU readelf separates each property onto a line without --wide.
    # ISA used may include optional code selected by runtime CPU dispatch.
    for line in lines:
        _, marker, levels = line.partition("x86 ISA needed:")
        if marker and any(level.strip() not in {"x86-64-baseline", "x86-64-v2"} for level in levels.split(",")):
            raise ReleaseError(f"{name} requires {levels.strip()}, incompatible with Ivy Bridge. "
                               "Rebuild with an x86-64-v2 compatible toolchain and sysroot.")
    check_release_instructions(name, path)


def check_release_binary(name: str, path: Path, arch: str) -> None:
    if arch == "x86_64":
        check_release_isa(name, path)
        return
    if arch != "aarch64":
        raise ReleaseError(f"no binary check for {arch}")
    with open(path, "rb") as f:
        head = f.read(20)
    # 64-bit little-endian ELF, e_machine EM_AARCH64.
    if head[:6] != b"\x7fELF\x02\x01" or head[18:20] != b"\xb7\x00":
        raise ReleaseError(f"expected an {arch} ELF for {name}")


def package(out: Path, tree: str, commit: str, root: Path = ROOT,
            bins: dict[str, str] | None = None, arch: str | None = None) -> dict:
    arch = arch or machine_arch()
    bins = release_bins(arch) if bins is None else bins
    for name, rel in bins.items():
        src = root / rel
        if not src.is_file() or src.stat().st_size == 0:
            raise ReleaseError(f"missing built binary {rel}")
        check_release_binary(name, src, arch)
    out.mkdir(parents=True, exist_ok=True)
    digests = {}
    tar_path = out / TAR_NAME
    with tarfile.open(tar_path, "w") as tar:
        for name, rel in sorted(bins.items()):
            src = root / rel
            digests[name] = sha256_file(src)
            info = tar.gettarinfo(str(src), arcname=name)
            info.mode, info.uid, info.gid, info.uname, info.gname = 0o755, 0, 0, "", ""
            info.mtime = 0
            with open(src, "rb") as f:
                tar.addfile(info, f)
    manifest = {
        "schema": SCHEMA, "kind": "release", "tree": tree, "commit": commit, "arch": arch,
        "tar_sha256": sha256_file(tar_path), "binaries": digests,
        **toolchain_key(root), **run_metadata(),
    }
    write_json(out / MANIFEST, manifest)
    return manifest


def turbo_lean(root: Path = ROOT) -> str:
    return str(root / "scripts" / "turbo_lean.sh")


def supported_flags(sub: str, flags: list[str], root: Path = ROOT) -> list[str]:
    """turbo-lean differs across hosts (agent-core's lacks import's trust flags)."""
    res = subprocess.run([turbo_lean(root), sub, "--help"], capture_output=True, text=True)
    return [f for f in flags if f.split("=", 1)[0] in res.stdout]


def pack_cas(out: Path, tree: str, commit: str, cache_dir: str | None, root: Path = ROOT) -> dict:
    # The whole CAS: `--cone` refuses packages with dynamic Lake recipes (OrbCore's extern_lib).
    out.mkdir(parents=True, exist_ok=True)
    pack = out / PACK_NAME
    cmd = [turbo_lean(root), "export", "--portable-only", "--output", str(pack)]
    if cache_dir:
        cmd += ["--cache-dir", cache_dir]
    subprocess.run(cmd, check=True)
    manifest = {
        "schema": SCHEMA, "kind": "lean-cas", "tree": tree, "commit": commit,
        "pack_sha256": sha256_file(pack),
        **toolchain_key(root), **run_metadata(),
    }
    write_json(out / MANIFEST, manifest)
    return manifest


# --------------------------------------------------------------------------- GitHub

def read_token(token_file: str | None) -> str | None:
    for var in ("ORB_RELEASE_GITHUB_TOKEN", "GH_TOKEN", "GITHUB_TOKEN"):
        if os.environ.get(var):
            return os.environ[var].strip()
    for path in ([token_file] if token_file else []) + list(DEFAULT_TOKEN_FILES):
        try:
            value = Path(path).read_text().strip()
        except OSError:
            continue
        if value:
            return value
    return None


class _NoRedirect(urllib.request.HTTPRedirectHandler):
    def redirect_request(self, *args, **kwargs):  # noqa: D401 - urllib hook
        return None


NETWORK_ERRORS = (urllib.error.URLError, TimeoutError, ConnectionError, http.client.HTTPException)
# The job every required check feeds. Advisory jobs can fail without failing it.
GATE_JOB = "CI OK"


class GitHub:
    def __init__(self, token: str, repo: str = REPO, opener=None):
        self.token, self.repo = token, repo
        self.opener = opener or urllib.request.build_opener(_NoRedirect)

    def _request(self, url: str, auth: bool):
        headers = {"Accept": "application/vnd.github+json", "User-Agent": "orb-release",
                   "X-GitHub-Api-Version": "2022-11-28"}
        if auth:
            if urllib.parse.urlsplit(url).netloc != "api.github.com":
                raise ReleaseError(f"refusing to send the token to {url}")
            headers["Authorization"] = f"Bearer {self.token}"
        try:
            return self.opener.open(urllib.request.Request(url, headers=headers), timeout=60)
        except urllib.error.HTTPError as e:
            # 403 is a rate limit only when GitHub says so. Otherwise the token is wrong.
            limited = e.code == 403 and e.headers.get("X-RateLimit-Remaining") == "0"
            if e.code == 429 or e.code >= 500 or limited:
                raise Unreachable(f"GitHub answered {e.code}") from e
            raise
        except NETWORK_ERRORS as e:
            raise Unreachable(f"GitHub is unreachable: {e}") from e

    @staticmethod
    def _read(resp, size: int = -1) -> bytes:
        try:
            return resp.read(size)
        except NETWORK_ERRORS as e:
            raise Unreachable(f"GitHub stopped answering: {e}") from e

    def get_json(self, path: str) -> dict:
        with self._request(f"{API}{path}", auth=True) as resp:
            return json.loads(self._read(resp))

    def download(self, url: str, dest: Path, limit: int = MAX_ZIP_BYTES) -> None:
        """GitHub answers 302 to a signed blob URL. Follow it without the token."""
        try:
            resp = self._request(url, auth=True)
        except urllib.error.HTTPError as e:
            if e.code not in (301, 302, 303, 307, 308):
                raise
            location = e.headers.get("Location")
            if not location or urllib.parse.urlsplit(location).scheme != "https":
                raise ReleaseError("artifact redirect without an https Location")
            resp = self._request(location, auth=False)
        with resp, open(dest, "wb") as f:
            total = 0
            for chunk in iter(lambda: self._read(resp, 1 << 20), b""):
                total += len(chunk)
                if total > limit:
                    raise ReleaseError("artifact larger than the download limit")
                f.write(chunk)

    def trusted_run(self, run_id: int) -> dict | None:
        run = self.get_json(f"/repos/{self.repo}/actions/runs/{run_id}")
        head = (run.get("head_repository") or {}).get("full_name")
        if (run.get("path") == WORKFLOW_PATH and head == self.repo
                and (run.get("repository") or {}).get("full_name") == self.repo):
            return run
        return None

    def gate_passed(self, run: dict) -> bool:
        """The Test job uploads its binaries before the other required jobs finish."""
        if run.get("status") == "completed" and run.get("conclusion") == "success":
            return True
        for page in range(1, 4):
            jobs = self.get_json(f"/repos/{self.repo}/actions/runs/{run['id']}/jobs"
                                 f"?filter=latest&per_page=100&page={page}").get("jobs") or []
            for job in jobs:
                if job.get("name") == GATE_JOB:
                    return job.get("conclusion") == "success"
            if len(jobs) < 100:
                break
        return False

    def artifacts(self, name: str | None = None, pages: int = 1) -> list[dict]:
        out = []
        for page in range(1, pages + 1):
            query = {"per_page": "100", "page": str(page)}
            if name:
                query["name"] = name
            doc = self.get_json(f"/repos/{self.repo}/actions/artifacts?{urllib.parse.urlencode(query)}")
            batch = doc.get("artifacts") or []
            out += batch
            if len(batch) < 100:
                break
        return out


def usable(artifact: dict) -> bool:
    run = artifact.get("workflow_run") or {}
    return (not artifact.get("expired")
            and run.get("head_repository_id") is not None
            and run.get("head_repository_id") == run.get("repository_id"))


def newest_first(artifacts: list[dict]) -> list[dict]:
    return sorted((a for a in artifacts if usable(a)), key=lambda a: a.get("created_at", ""), reverse=True)


def unzip_members(zip_path: Path, allowed: set[str], dest: Path) -> None:
    with zipfile.ZipFile(zip_path) as z:
        names = set(z.namelist())
        if not names <= allowed or MANIFEST not in names:
            raise ReleaseError(f"unexpected artifact contents: {sorted(names)}")
        for name in names:
            with z.open(name) as src, open(dest / name, "wb") as out:
                shutil.copyfileobj(src, out)


def load_manifest(path: Path, kind: str, tree: str | None) -> dict:
    doc = json.loads(path.read_text())
    if doc.get("schema") != SCHEMA or doc.get("kind") != kind:
        raise ReleaseError(f"unexpected manifest {doc.get('schema')}/{doc.get('kind')}")
    if tree is not None and doc.get("tree") != tree:
        raise ReleaseError(f"manifest tree {doc.get('tree')} != {tree}")
    return doc


# --------------------------------------------------------------------------- fetch

def verify_and_unpack(work: Path, dest: Path, tree: str, arch: str) -> dict:
    manifest = load_manifest(work / MANIFEST, "release", tree)
    if manifest.get("arch") != arch:
        raise ReleaseError(f"release arch {manifest.get('arch')} != {arch}")
    if sha256_file(work / TAR_NAME) != manifest.get("tar_sha256"):
        raise ReleaseError("release.tar checksum mismatch")
    expected = manifest.get("binaries") or {}
    if set(expected) != set(release_bins(arch)):
        raise ReleaseError(f"release binaries {sorted(expected)} != {sorted(release_bins(arch))}")
    staging = Path(tempfile.mkdtemp(prefix=".fetch-", dir=dest.parent))
    try:
        with tarfile.open(work / TAR_NAME) as tar:
            for member in tar.getmembers():
                if member.name not in expected or not member.isfile():
                    raise ReleaseError(f"unexpected tar member {member.name!r}")
                src = tar.extractfile(member)
                target = staging / member.name
                with src, open(target, "wb") as out:
                    shutil.copyfileobj(src, out)
                target.chmod(0o755)
        for name, digest in expected.items():
            if sha256_file(staging / name) != digest:
                raise ReleaseError(f"{name} checksum mismatch")
            check_release_binary(name, staging / name, arch)
        shutil.copy2(work / MANIFEST, staging / MANIFEST)
        if dest.exists():
            shutil.rmtree(dest)
        staging.rename(dest)
    finally:
        shutil.rmtree(staging, ignore_errors=True)
    return manifest


def fetch(gh: GitHub, tree: str, dest: Path, arch: str, gated: bool = False) -> dict:
    """Install the release of one exact tree. `gated` also requires its run's CI OK."""
    name = release_name(tree, arch)
    candidates = newest_first(gh.artifacts(name))
    if not candidates:
        raise NoRelease(f"no artifact {name}")
    dest.parent.mkdir(mode=0o700, parents=True, exist_ok=True)
    errors, skipped = [], []
    for artifact in candidates[:3]:
        run_id = artifact["workflow_run"]["id"]
        run = gh.trusted_run(run_id)
        if run is None:
            skipped.append(f"run {run_id} is not this repository's {WORKFLOW_PATH}")
            continue
        if gated and not gh.gate_passed(run):
            skipped.append(f"run {run_id} has not passed {GATE_JOB}")
            continue
        with tempfile.TemporaryDirectory(dir=dest.parent) as tmp:
            work = Path(tmp)
            try:
                gh.download(artifact["archive_download_url"], work / "a.zip")
                unzip_members(work / "a.zip", {TAR_NAME, MANIFEST}, work)
                manifest = verify_and_unpack(work, dest, tree, arch)
            except (ReleaseError, zipfile.BadZipFile, tarfile.TarError, OSError) as e:
                errors.append(f"run {run_id}: {e}")
                continue
        manifest["source_run"] = run.get("html_url")
        return manifest
    if errors:
        raise ReleaseError("; ".join(errors + skipped))
    raise NoRelease("; ".join(skipped))


def same_core_inputs(rev: str, max_ancestors: int, root: Path = ROOT):
    """`rev`, then each first-parent ancestor CI would build the same Core binaries from.

    The rule is CI's own: the changes since that ancestor do not select the Test job, judged by
    `rev`'s ci/domains.toml. It stops at the first ancestor that differs.
    """
    sys.path.insert(0, str(Path(__file__).resolve().parent))
    import ci_plan  # here, because the build script runs this file without its siblings

    with tempfile.NamedTemporaryFile("w", suffix=".toml") as f:
        f.write(git("show", f"{rev}:ci/domains.toml", cwd=root))
        f.flush()
        domains = ci_plan.load_domains(f.name)
    commits = git("rev-list", "--first-parent", f"--max-count={max_ancestors}", rev, cwd=root).split()
    yield commits[0]
    for commit in commits[1:]:
        changed = subprocess.check_output(
            ["git", "diff", "--name-only", "--no-renames", "-z", commit, commits[0]], cwd=root)
        paths = [p for p in changed.decode("utf-8", "surrogateescape").split("\0") if p]
        if "test" in ci_plan.plan(paths, domains)["jobs"]:
            return
        yield commit


def fetch_core(gh: GitHub, rev: str, dest: Path, arch: str, max_ancestors: int = 200, root: Path = ROOT) -> dict:
    """The Core binaries for `rev`. A release that fails verification ends the search."""
    for commit in same_core_inputs(rev, max_ancestors, root):
        try:
            return fetch(gh, tree_of(commit, cwd=root), dest, arch, gated=True)
        except NoRelease as e:
            print(f"orb_release: {commit[:12]}: {e}", file=sys.stderr)
    raise NoRelease(f"CI has no tested {arch} build with the Core sources of {rev}")


# What the worker binaries are built from. Core and the desktop shell also live under lean/.
WORKER_INPUTS = ("lean/lean-toolchain", "lean/lakefile.lean", "lean/Orb", "lean/LeanMesh", "lean/OrbNetLeaf",
                 "lean/OrbBin", "lean/OrbNode", "shared")


def fetch_worker(gh: GitHub, rev: str, dest: Path, arch: str, max_ancestors: int = 20, root: Path = ROOT) -> dict:
    """The worker built for `rev`, or for the nearest ancestor with the same sources.

    CI skips the Lean jobs for a commit that touches neither, so its own tree has no artifact.
    """
    def inputs(commit: str) -> str:
        return git("ls-tree", commit, "--", *WORKER_INPUTS, cwd=root)

    commits = git("rev-list", "--first-parent", f"--max-count={max_ancestors}", rev, cwd=root).split()
    want, error = inputs(commits[0]), None
    for commit in commits:
        if inputs(commit) != want:
            break
        try:
            return fetch(gh, tree_of(commit, cwd=root), dest, arch)
        except ReleaseError as e:
            error = error or e
    raise error or ReleaseError(f"no {arch} worker for {rev}")


# --------------------------------------------------------------------------- cache-pull

def cache_pull(gh: GitHub, rev: str, max_ancestors: int, root: Path = ROOT,
               cache_dir: str | None = None, dry_run: bool = False) -> dict:
    want = toolchain_key(root)
    trees = []
    for commit in git("rev-list", "--first-parent", f"--max-count={max_ancestors}", rev, cwd=root).split():
        trees.append((commit, tree_of(commit, cwd=root)))
    by_tree: dict[str, dict] = {}
    for a in newest_first(gh.artifacts(pages=3)):
        if a.get("name", "").startswith("lean-cas-"):
            by_tree.setdefault(a["name"][len("lean-cas-"):], a)
    for distance, (commit, tree) in enumerate(trees):
        artifact = by_tree.get(tree)
        if not artifact or gh.trusted_run(artifact["workflow_run"]["id"]) is None:
            continue
        with tempfile.TemporaryDirectory() as tmp:
            work = Path(tmp)
            gh.download(artifact["archive_download_url"], work / "a.zip")
            unzip_members(work / "a.zip", {PACK_NAME, MANIFEST}, work)
            manifest = load_manifest(work / MANIFEST, "lean-cas", tree)
            if {k: manifest.get(k) for k in want} != want:
                continue  # another toolchain: its modules can never hit
            digest = sha256_file(work / PACK_NAME)
            if digest != manifest.get("pack_sha256"):
                raise ReleaseError("lean-cas pack checksum mismatch")
            # Our own SHA-256 check above is what authenticates the pack (same-repo CI run).
            opts = {"--expected-sha256": [digest], "--trust-domain": ["trusted"],
                    "--allow-unattested-trusted": [], "--no-daemon": []}
            cmd = [turbo_lean(root), "import"]
            for flag in supported_flags("import", list(opts), root):
                cmd += [flag, *opts[flag]]
            if cache_dir:
                cmd += ["--cache-dir", cache_dir]
            cmd.append(str(work / PACK_NAME))
            if not dry_run:
                subprocess.run(cmd, check=True, env={**os.environ, "TURBO_LEAN_NO_DAEMON": "1"})
        return {"commit": commit, "tree": tree, "distance": distance, "imported": not dry_run}
    raise ReleaseError(f"no lean-cas pack within {max_ancestors} first-parent commits of {rev}")


# --------------------------------------------------------------------------- CLI

def main(argv: list[str] | None = None) -> int:
    p = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    sub = p.add_subparsers(dest="cmd", required=True)
    sub.add_parser("check-x86-isa").add_argument("binary", type=Path)
    for cmd in ("package", "pack-cas"):
        s = sub.add_parser(cmd)
        s.add_argument("--out", required=True, type=Path)
        s.add_argument("--tree")
        s.add_argument("--commit")
        if cmd == "pack-cas":
            s.add_argument("--cache-dir", default=os.environ.get("TURBO_LEAN_HOME"))
    s = sub.add_parser("fetch")
    source = s.add_mutually_exclusive_group(required=True)
    source.add_argument("--tree")
    source.add_argument("--core-rev", help="commit to deploy; its build, or the nearest ancestor's with the same Core sources")
    source.add_argument("--worker-rev",help="commit whose worker sources match; may resolve to an ancestor's build")
    s.add_argument("--dest", required=True, type=Path)
    s.add_argument("--arch", default=machine_arch())
    s.add_argument("--token-file")
    s = sub.add_parser("cache-pull")
    s.add_argument("--rev", default="HEAD")
    s.add_argument("--max-ancestors", type=int, default=30)
    s.add_argument("--cache-dir", default=os.environ.get("TURBO_LEAN_HOME"))
    s.add_argument("--token-file")
    s.add_argument("--dry-run", action="store_true")
    args = p.parse_args(argv)

    try:
        if args.cmd == "check-x86-isa":
            check_release_isa(args.binary.name, args.binary)
            return 0
        if args.cmd in ("package", "pack-cas"):
            tree = args.tree or tree_of("HEAD")
            commit = args.commit or git("rev-parse", "HEAD")
            doc = (package(args.out, tree, commit) if args.cmd == "package"
                   else pack_cas(args.out, tree, commit, args.cache_dir))
            name = release_name(tree, doc.get("arch", machine_arch())) if args.cmd == "package" else cas_name(tree)
            print(json.dumps({"artifact": name, **doc}))
            gh_out = os.environ.get("GITHUB_OUTPUT")
            if gh_out:
                with open(gh_out, "a") as f:
                    f.write(f"artifact={name}\n")
            return 0
        token = read_token(args.token_file)
        if not token:
            print("orb_release: no GitHub token (GH_TOKEN or a token file)", file=sys.stderr)
            return 3
        gh = GitHub(token)
        if args.cmd == "fetch":
            doc = (fetch_worker(gh, args.worker_rev, args.dest, args.arch) if args.worker_rev
                   else fetch_core(gh, args.core_rev, args.dest, args.arch) if args.core_rev
                   else fetch(gh, args.tree, args.dest, args.arch))
        else:
            doc = cache_pull(gh, args.rev, args.max_ancestors, cache_dir=args.cache_dir, dry_run=args.dry_run)
        print(json.dumps(doc))
        return 0
    except (NoRelease, Unreachable) as e:
        print(f"orb_release: {e}", file=sys.stderr)
        return EXIT_RETRY
    except (ReleaseError, urllib.error.URLError, subprocess.CalledProcessError, OSError) as e:
        print(f"orb_release: {e}", file=sys.stderr)
        return 1


if __name__ == "__main__":
    sys.exit(main())

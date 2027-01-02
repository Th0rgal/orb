"""Replays real change shapes through scripts/ci_plan.py (stdlib unittest)."""
import ast
import fnmatch
import itertools
import io
import json
import os
import re
import runpy
import subprocess
import sys
import tempfile
import unittest
import zipfile
from unittest import mock
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent))
import ci_plan  # noqa: E402

ROOT = Path(__file__).resolve().parent.parent
DOMAINS = ci_plan.load_domains()


def jobs(paths, **kw):
    return set(ci_plan.plan(paths, DOMAINS, **kw)["jobs"])


def _push_block(workflow: Path) -> str:
    text = workflow.read_text()
    m = re.search(r"(?ms)^on:\s*\n(.*?)(?=^[a-zA-Z0-9_-]+:|\Z)", text)
    if not m:
        return ""
    pm = re.search(r"(?ms)^  push:\s*\n(.*?)(?=^  [a-zA-Z0-9_-]+:|\Z)", m.group(1))
    return pm.group(1) if pm else ""


def push_paths(workflow: Path) -> list[str]:
    block = _push_block(workflow)
    if "paths-ignore" in block:
        raise AssertionError(f"{workflow.name} push block still uses paths-ignore")
    m = re.search(r"(?ms)^\s+paths:\s*\n((?:\s+-\s*[^\n]+\n?)+)", block)
    if not m:
        return []
    return [
        re.sub(r"^\s*-\s*", "", line).strip().strip("'\"")
        for line in m.group(1).splitlines()
        if line.strip() and not line.strip().startswith("#")
    ]


def matches_push_paths(path: str, patterns: list[str]) -> bool:
    """Mirror GitHub's ordered paths: later matching pattern wins, `!` negates."""
    matched = False
    for pat in patterns:
        neg = pat.startswith("!")
        g = pat[1:] if neg else pat
        if g == "**":
            hit = True
        elif g.endswith("/**"):
            hit = path.startswith(g[:-2])
        else:
            hit = fnmatch.fnmatchcase(path, g)
        if hit:
            matched = not neg
    return matched


def workflow_runners(name: str) -> dict[str, str]:
    text = (ROOT / ".github/workflows" / name).read_text().split("\njobs:\n", 1)[1]
    blocks = re.split(r"(?m)^  ([a-z0-9-]+):\n", text)
    return {
        job: re.search(r"(?m)^    runs-on: (.+)$", body).group(1)
        for job, body in zip(blocks[1::2], blocks[2::2])
        if "    uses: ./.github/workflows/" not in body
    }


def runner_for(expression: str, context: dict) -> str:
    """Evaluate the string/boolean subset used by actual runs-on expressions.

    These operands have the same truthiness and short-circuit return values in
    Python and Actions. Reject syntax outside that subset instead of silently
    treating an untested workflow expression as supported.
    """
    if not expression.startswith("${{"):
        return expression
    source = expression[3:-2].strip()
    source = re.sub(r"\b(?:vars|github|inputs|env)\.[\w.]+",
                    lambda m: repr(context[m.group()]), source)
    source = source.replace("&&", " and ").replace("||", " or ")
    tree = ast.parse(source, mode="eval")
    allowed = (ast.Expression, ast.BoolOp, ast.And, ast.Or, ast.Compare,
               ast.Eq, ast.NotEq, ast.Constant, ast.Call, ast.Name, ast.Load)
    for node in ast.walk(tree):
        if not isinstance(node, allowed):
            raise AssertionError(f"unsupported runner syntax: {ast.dump(node)}")
        if isinstance(node, ast.Name) and node.id != "format":
            raise AssertionError(f"unsupported runner name: {node.id}")
    return eval(compile(tree, "<runs-on>", "eval"), {"__builtins__": {}},
                {"format": lambda pattern, *values: pattern.format(*values)})


def script_docs_inputs() -> dict[str, list[str]]:
    """docs/ files the scripts themselves read: {script: [rel paths]}.

    Derived from the source, so a new input cannot be forgotten silently.
    """
    out: dict[str, list[str]] = {}
    for script in sorted((ROOT / "scripts").glob("*.py")):
        if script.name == "test_ci_plan.py":
            continue
        refs = re.findall(r"""['"](docs/[A-Za-z0-9_./-]+)['"]""", script.read_text(encoding="utf-8"))
        if refs:
            out[script.name] = sorted(set(refs))
    return out


class RunnerSelectionTest(unittest.TestCase):
    # Original labels on origin/master: keep this inventory explicit so a new
    # Linux job or an accidental ubuntu-24.04 -> ubuntu-latest change fails.
    FALLBACKS = {
        "ci.yml": {
            "plan": "ubuntu-latest", "test": "ubuntu-24.04", "node-aarch64": "ubuntu-24.04-arm", "publish-module-cache": "ubuntu-latest",
            "fmt": "ubuntu-latest", "harness-contract": "ubuntu-24.04",
            "capability-matrix": "ubuntu-latest", "policy-lint": "ubuntu-24.04",
            "orb-build": "ubuntu-24.04", "orb-unit": "ubuntu-24.04", "orb-browser": "ubuntu-24.04",
            "orb-performance": "ubuntu-24.04", "orb-performance-advisory": "ubuntu-24.04", "orb-desktop-shell": "ubuntu-24.04",
            "docker": "ubuntu-24.04", "ci-ok": "ubuntu-latest",
        },
        "kernel-abi.yml": {"plan": "ubuntu-latest", "kernel-abi": "ubuntu-24.04"},
    }
    # Jobs that need Docker (a `container:` image or `docker build`/`run`) stay
    # on hosted runners: lean.ci guests have no Docker daemon. The desktop shell
    # builds release binaries against Ubuntu 24.04 system libraries.
    DOCKER_JOBS = {"ci.yml": {"orb-browser", "orb-performance", "orb-performance-advisory", "docker"}, "kernel-abi.yml": set()}
    # Short gates (plan, fmt, capability matrix) and the Node-only web jobs run
    # hosted too: on lean.ci they queued up to 104 min for a <1 min job and held
    # back every downstream job (docs/ci/latency.md).
    GATES = {"plan", "fmt", "capability-matrix", "orb-build", "orb-unit"}
    HOSTED_ONLY = {"ci.yml": DOCKER_JOBS["ci.yml"] | GATES | {"test", "node-aarch64", "orb-desktop-shell", "ci-ok"},
                   "kernel-abi.yml": {"plan"}}

    def test_native_cache_writers_and_readers_are_disjoint(self):
        action = (ROOT / ".github/actions/setup-turbo-lean/action.yml").read_text()

        def condition(step, expected_action):
            block = action.split(f"id: {step}\n      if: ", 1)[1]
            self.assertEqual(block.splitlines()[1].strip(), f"uses: {expected_action}")
            return block.splitlines()[0]

        write_if = condition("cc-cache", "actions/cache@v5")
        read_if = condition("cc-restore", "actions/cache/restore@v5")
        for repo, ref, event, job, cold, enabled in itertools.product(
            ("Th0rgal/orb", "someone/orb"),
            ("refs/heads/master", "refs/heads/topic", "refs/pull/42/merge", "refs/tags/master"),
            ("push", "pull_request", "pull_request_target", "workflow_dispatch", "schedule"),
            ("test", "kernel-abi", "orb-desktop-shell", "harness-contract"),
            ("", "0", "1"), ("", "/cache"),
        ):
            context = {"github.repository": repo, "github.ref": ref, "github.event_name": event,
                       "github.job": job, "env.ORB_COLD_PROJECT": cold, "env.CCACHE_DIR": enabled}
            writer = runner_for("${{ " + write_if + " }}", context)
            outcome = "success" if writer else "skipped"
            reader = runner_for("${{ " + read_if.replace(
                "steps.cc-cache.outcome", repr(outcome)) + " }}", context)
            allowed = bool(enabled) and cold != "1"
            publish = allowed and ref == "refs/heads/master" and (
                event == "push" or (repo == "Th0rgal/orb" and job == "test"
                                    and event in {"schedule", "workflow_dispatch"}))
            self.assertEqual((writer, reader), (publish, allowed and not publish), context)
        self.assertLess(action.index("id: cc-cache"), action.index("id: cc-restore"))

    def test_read_only_harness_prefers_core_objects_over_unrelated_jobs(self):
        action = (ROOT / ".github/actions/setup-turbo-lean/action.yml").read_text()
        restore = action.split("id: cc-restore\n", 1)[1].split("restore-keys: |\n", 1)[1]
        keys = list(itertools.takewhile(lambda line: line.startswith("          "), restore.splitlines()))
        self.assertEqual(len(keys), 3)
        own, optional, broad = [line.strip() for line in keys]
        writer = action.split("id: cc-cache\n", 1)[1].split("key: ", 1)[1].splitlines()[0]
        self.assertEqual(writer, own + "${{ github.sha }}")
        self.assertEqual(own, broad + "${{ github.job }}-")
        # Give each writer dimension a distinct value to detect swapped or missing guards.
        for i, expr in enumerate(re.findall(r"\$\{\{ (.*?) \}\}", broad)):
            broad = broad.replace("${{ " + expr + " }}", str(i))
            optional = optional.replace(expr, repr(str(i)))
        for job in ("harness-contract", "test", "kernel-abi", "parity", "orb-desktop-shell"):
            expected = broad + "test-" if job == "harness-contract" else ""
            self.assertEqual(runner_for(optional, {"github.job": job}), expected, job)

    def test_desktop_package_cache_only_publishes_warm_master_pushes(self):
        ci = (ROOT / ".github/workflows/ci.yml").read_text()
        job = ci.split("\n  orb-desktop-shell:")[1].split("\n  orb-macos-shell:")[0]
        steps = [step for step in job.split("\n      - ") if "path: ~/orb-desktop-debs" in step]
        self.assertEqual(len(steps), 2)
        read, write = steps
        self.assertIn("id: desktop-debs\n", read)
        self.assertTrue(read.startswith("uses: actions/cache/restore@v5"))
        self.assertTrue(write.startswith("uses: actions/cache/save@v5"))
        self.assertIn("key: ${{ steps.desktop-debs.outputs.cache-primary-key }}", write)
        install = './scripts/ci_harden_ubuntu_apt.sh -o Dir::Cache::archives="$HOME/orb-desktop-debs"'
        self.assertEqual(job.count(install), 1)
        self.assertLess(job.index(read), job.index(install))
        self.assertLess(job.index(install), job.index(write))
        for repo, ref, event, cold, selected, hit in itertools.product(
            ("Th0rgal/orb", "someone/orb"),
            ("refs/heads/master", "refs/heads/topic", "refs/pull/42/merge", "refs/tags/master"),
            ("push", "pull_request", "workflow_dispatch", "schedule"),
            ("0", "1"), ("true", "false"), ("true", "false", ""),
        ):
            ctx = {"github.repository": repo, "github.ref": ref, "github.event_name": event,
                   "env.ORB_COLD_PROJECT": cold}

            def enabled(step, outcome="skipped"):
                expr = step.split("if: ", 1)[1].splitlines()[0]
                expr = expr.replace("needs.plan.outputs.run_orb_desktop_shell", repr(selected))
                expr = expr.replace("steps.desktop-debs.outcome", repr(outcome))
                expr = expr.replace("steps.desktop-debs.outputs.cache-hit", repr(hit))
                return runner_for("${{ " + expr + " }}", ctx)

            warm = selected == "true" and cold == "0"
            publish = (warm and repo == "Th0rgal/orb" and ref == "refs/heads/master"
                       and event == "push" and hit != "true")
            self.assertEqual(enabled(read), warm, ctx)
            self.assertEqual(enabled(write, "success" if warm else "skipped"), publish, ctx)
            self.assertFalse(enabled(write, "failure"), ctx)

    def test_native_cache_timing_distinguishes_prefix_restores(self):
        action = (ROOT / ".github/actions/setup-turbo-lean/action.yml").read_text()
        timing = action.split("end ccache-restore", 1)[1].split('--cache "', 1)[1].split('"', 1)[0]
        for active in ("cc-cache", "cc-restore"):
            for hit, expected in (("true", "hit"), ("false", "partial"), ("", "miss")):
                # The combined action saves the matched key as private state.
                outputs = {f"steps.{active}.outputs.cache-hit": hit}
                if active == "cc-restore" and hit:
                    outputs["steps.cc-restore.outputs.cache-matched-key"] = "restored"
                expr = re.sub(r"steps\.cc-[a-z]+\.outputs\.[a-z-]+",
                              lambda m: repr(outputs.get(m.group(), "")), timing)
                self.assertEqual(runner_for(expr, {}), expected, (active, hit))

    def test_one_cold_nightly_per_week_and_manual_override(self):
        ci = (ROOT / ".github/workflows/ci.yml").read_text()
        schedules = re.findall(r"(?m)^    - cron: '([^']+)'", ci)
        mode = re.search(r"(?m)^  ORB_COLD_PROJECT: (.+)$", ci).group(1)
        docker = ci.split("\n  docker:\n", 1)[1].split("\n  ci-ok:\n", 1)[0]
        flags = {key: re.search(rf"(?m)^          {key}: (.+)$", docker).group(1)
                 for key in ("no-cache", "cache-from", "cache-to")}

        def verify(event, schedule, manual, cold):
            ctx = {"github.event_name": event, "github.event.schedule": schedule,
                   "inputs.cold_project": manual}
            value = runner_for(mode, ctx)
            self.assertEqual(value, "1" if cold else "0")

        days = []
        for schedule in schedules:
            minute, hour, dom, month, dow = schedule.split()
            self.assertEqual((minute, hour, dom, month), ("0", "3", "*", "*"))
            for day in (range(7) if dow == "*" else map(int, dow.split(","))):
                days.append(day)
                verify("schedule", schedule, False, day == 4)
        self.assertCountEqual(days, range(7))
        for event in ("push", "pull_request", "workflow_dispatch"):
            verify(event, "", False, False)
        verify("workflow_dispatch", "", True, True)
        for value, expected in (("1", [True, "", ""]), ("0", [False, "type=gha", "type=gha,mode=max"])):
            ctx = {"env.ORB_COLD_PROJECT": value}
            self.assertEqual([runner_for(expr, ctx) for expr in flags.values()], expected)

    def test_docker_jobs_are_hosted_only(self):
        for workflow, hosted in self.DOCKER_JOBS.items():
            text = (ROOT / ".github/workflows" / workflow).read_text().split("\njobs:\n", 1)[1]
            blocks = dict(zip(*[iter(re.split(r"(?m)^  ([a-z0-9-]+):\n", text)[1:])] * 2))
            for job, body in blocks.items():
                needs_docker = bool(re.search(r"(?m)^    container:|\bdocker (?:build|buildx|run)\b", body))
                with self.subTest(workflow=workflow, job=job):
                    self.assertEqual(needs_docker, job in hosted)

    def test_every_linux_job_preserves_fallback_and_trust_boundary(self):
        for workflow, fallbacks in self.FALLBACKS.items():
            runners = workflow_runners(workflow)
            extra = {"orb-macos-shell", "ci-ok"} if workflow == "ci.yml" else {"kernel-ok"}
            self.assertEqual(set(runners), set(fallbacks) | extra)
            if workflow == "ci.yml":
                self.assertEqual(runners["orb-macos-shell"], "macos-26")
            else:
                self.assertEqual(runners["kernel-ok"], "ubuntu-latest")
            for variable, repo, branch, event, manual, head in itertools.product(
                ("", "false", "true", "typo"),
                ("Th0rgal/orb", "someone/orb"),
                ("refs/heads/master", "refs/heads/feature", "refs/tags/v1", "refs/pull/1/merge"),
                ("push", "schedule", "workflow_dispatch", "pull_request", "pull_request_target"),
                (False, True),
                ("same", "fork"),
            ):
                head_repo = repo if head == "same" else "attacker/orb"
                context = {
                    "vars.ORB_LEAN_RUNNERS": variable, "github.repository": repo,
                    "github.ref": branch, "github.event.repository.default_branch": "master",
                    "github.event_name": event, "inputs.use_lean_runners": manual,
                    "github.event.pull_request.head.repo.full_name": head_repo,
                }
                # Default-branch pushes, schedules and opted-in dispatches, and pull
                # requests from a branch of this repository (never forks, never
                # pull_request_target).
                trusted = (branch == "refs/heads/master"
                           and event in {"push", "schedule", "workflow_dispatch"}
                           and (event != "workflow_dispatch" or manual))
                same_repo_pr = event == "pull_request" and head == "same"
                enabled = (variable == "true" and repo == "Th0rgal/orb"
                           and (trusted or same_repo_pr))
                for job, fallback in fallbacks.items():
                    # lean-auto labels let ctrl size each VM from job history within explicit
                    # ceilings. The module-cache publish keeps a label of its own: lean.ci
                    # authorizes cache writes by the job it booted a runner for.
                    lean_label = {
                        "publish-module-cache": "lean-auto-max2c-max6g-ubuntu-2604",
                        "harness-contract": "lean-auto-max2c-max14g-ubuntu-2604",
                        "policy-lint": "lean-auto-max2c-max7g-ubuntu-2604",
                    }.get(job, "lean-auto-max4c-max8g-ubuntu-2604")
                    routed = enabled and job not in self.HOSTED_ONLY[workflow]
                    if event == "pull_request" and job in {"policy-lint", "kernel-abi"}:
                        routed = False
                    expected = lean_label if routed else fallback
                    with self.subTest(workflow=workflow, job=job, **context):
                        self.assertEqual(runner_for(runners[job], context), expected)

    def test_default_branch_is_read_from_event(self):
        for workflow, fallbacks in self.FALLBACKS.items():
            runners = workflow_runners(workflow)
            for branch, enabled in (("main", True), ("master", False)):
                context = {
                    "vars.ORB_LEAN_RUNNERS": "true", "github.repository": "Th0rgal/orb",
                    "github.ref": f"refs/heads/{branch}",
                    "github.event.repository.default_branch": "main",
                    "github.event_name": "push", "inputs.use_lean_runners": False,
                    "github.event.pull_request.head.repo.full_name": "",
                }
                for job, fallback in fallbacks.items():
                    selected = runner_for(runners[job], context)
                    self.assertEqual(selected.startswith("lean-"),
                                     enabled and job not in self.HOSTED_ONLY[workflow])
                    if not enabled:
                        self.assertEqual(selected, fallback)

    def test_manual_opt_in_is_boolean_and_defaults_to_hosted(self):
        for workflow in self.FALLBACKS:
            text = (ROOT / ".github/workflows" / workflow).read_text()
            self.assertRegex(text, r"(?s)workflow_dispatch:\n    inputs:\n      use_lean_runners:\n"
                             r"        description: [^\n]+\n        type: boolean\n        default: false\n")
        ci = (ROOT / ".github/workflows/ci.yml").read_text()
        for condition in re.findall(r"(?m)^    if: (.+)$", ci):
            if "github.event_name == 'push'" in condition:
                self.assertIn("github.event_name == 'workflow_dispatch'", condition)

    def test_android_workflows_route_to_leanci_within_trust_boundary_and_bound_release_notes(self):
        for wf, jobs in (("android-debug.yml", ("build-debug-apk", "verify-release")),
                         ("android-lint.yml", ("lint",))):
            runners = workflow_runners(wf)
            self.assertEqual(set(runners), set(jobs))
            for job in jobs:
                for enabled, head, expected in (
                    ("true", "same", "lean-auto-max8c-max20g-ubuntu-2604"),
                    ("true", "fork", "ubuntu-latest"),
                    ("false", "same", "ubuntu-latest"),
                ):
                    ctx = {
                        "vars.ORB_LEAN_RUNNERS": enabled,
                        "github.repository": "Th0rgal/orb",
                        "github.ref": "refs/pull/1/merge",
                        "github.event.repository.default_branch": "master",
                        "github.event_name": "pull_request",
                        "inputs.use_lean_runners": False,
                        "github.event.pull_request.head.repo.full_name":
                            "Th0rgal/orb" if head == "same" else "attacker/orb",
                    }
                    self.assertEqual(runner_for(runners[job], ctx), expected)

        apk_runners = workflow_runners("android-apk.yml")
        self.assertEqual(apk_runners["plan"], "ubuntu-latest")
        self.assertEqual(apk_runners["publish-release"], "ubuntu-latest")
        for ref, ref_type, enabled, expected in (
            ("refs/tags/android-v1.109.0", "tag", "true", "lean-auto-max8c-max20g-ubuntu-2604"),
            ("refs/heads/master", "branch", "true", "lean-auto-max8c-max20g-ubuntu-2604"),
            ("refs/heads/feature", "branch", "true", "ubuntu-latest"),
            ("refs/tags/android-v1.109.0", "tag", "false", "ubuntu-latest"),
        ):
            ctx = {
                "vars.ORB_LEAN_RUNNERS": enabled,
                "github.repository": "Th0rgal/orb",
                "github.ref": ref,
                "github.ref_type": ref_type,
                "github.event.repository.default_branch": "master",
                "github.event_name": "push",
                "inputs.use_lean_runners": False,
            }
            self.assertEqual(runner_for(apk_runners["build-release-apk"], ctx), expected)

        apk_text = (ROOT / ".github/workflows/android-apk.yml").read_text()
        self.assertNotIn("--generate-notes", apk_text)
        self.assertIn("scripts/android_release_notes.py", apk_text)


class PlanTest(unittest.TestCase):
    def test_native_embedded_web_inputs_keep_both_consumers(self):
        for name in ("modelSuccessors", "projectHistoryRules", "voiceLanguages"):
            path = f"orb/src/{name}.json"
            self.assertTrue({"orb-unit", "orb-browser", "orb-desktop-shell",
                             "wf:leanui-parity"} <= jobs([path]), path)
        self.assertIn("test", jobs(["orb/src/modelSuccessors.json"]))
        rules_path = ROOT / "orb/src/modelSuccessors.json"
        digest = ci_plan.hashlib.sha256(rules_path.read_bytes()).hexdigest()[:16]
        lifecycle_lean = (ROOT / "lean/OrbCore/OrbCore/ModelLifecycle.lean").read_text()
        self.assertIn(f"-- modelSuccessors.json sha256: {digest}", lifecycle_lean)
        desktop = (ROOT / "lean/OrbDesktop/OrbDesktop/Core.lean").read_text()
        self.assertIn(f"-- modelSuccessors.json sha256: {digest}", desktop)
        rules = ci_plan.json.loads(rules_path.read_text())
        for provider, mapping in rules["modelSuccessors"].items():
            for src in mapping:
                seen, cur = {src}, src
                while cur in mapping:
                    cur = mapping[cur]
                    self.assertNotIn(cur, seen, f"cycle in modelSuccessors[{provider}] at {src}")
                    seen.add(cur)

    def test_docs_only_runs_only_fmt(self):
        self.assertEqual(jobs(["docs/ci/refactor-proposal.md", "README.md"]), {"fmt"})

    def test_orb_src_does_not_build_lean_or_mobile(self):
        got = jobs(["orb/src/Sidebar.tsx"])
        self.assertEqual(got, {"fmt", "orb-unit", "orb-browser"})

    def test_docs_android_and_desktop_ui_never_run_lean_test_or_parity(self):
        for p in ("README.md", "docs/ui/mobile.md", "docs-site/content/setup.mdx",
                  "android_dashboard/app/src/main/java/sh/sandboxed/dashboard/orb/OrbCore.kt",
                  "android_dashboard/gradle.properties",
                  "orb/src/App.tsx", "orb/src/mission/MissionView.tsx", "orb/src/styles.css"):
            got = jobs([p])
            self.assertNotIn("test", got, p)
            self.assertNotIn("wf:leanui-parity", got, p)

    def test_android_only_builds_only_the_apk(self):
        for p in ("android_dashboard/app/src/main/java/sh/sandboxed/dashboard/orb/OrbCore.kt",
                  "android_dashboard/gradle.properties",
                  "android_dashboard/TestsSupport/orb_fixture_server.py"):
            self.assertEqual(jobs([p]), {"fmt", "wf:android-apk"}, p)

    def test_offline_seed_can_be_detached_without_branches(self):
        script = Path(__file__).with_name("ensure_lean_sys.sh").resolve()
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            seed = root / "lean/.lake/packages/lean-sys"
            seed.mkdir(parents=True)
            def git(*args):
                return subprocess.check_output(["git", "-C", seed, *args], text=True).strip()
            git("init", "-q", "-b", "seed")
            (seed / "lakefile.lean").write_text("-- seed")
            git("add", "lakefile.lean")
            git("-c", "user.name=CI", "-c", "user.email=ci@example.test",
                "-c", "commit.gpgsign=false", "commit", "-qm", "seed")
            sha = git("rev-parse", "HEAD")
            git("checkout", "-q", "--detach")
            git("branch", "-D", "seed")
            pkg = root / "consumer"
            pkg.mkdir()
            (pkg / "lake-manifest.json").write_text(json.dumps(
                {"packages": [{"name": "lean-sys", "rev": sha}]}))
            subprocess.run(["bash", "-c", 'source "$1"; ensure_lean_sys_pkg "$2" "$3"',
                            "_", script, pkg, root], check=True,
                           env={**os.environ, "GIT_ALLOW_PROTOCOL": "file"})
            self.assertEqual((pkg / ".lake/packages/lean-sys/lakefile.lean").read_text(), "-- seed")

    def test_parity_runs_only_for_leanui_desktop_and_kernel(self):
        for p in ("lean/OrbDesktop/LeanUI/Style.lean", "lean/OrbDesktop/OrbDesktop/Main.lean",
                  "lean/Orb/Kernel.lean", "scripts/leanui_parity.py", "scripts/ensure_lean_sys.sh",
                  "lean/OrbDesktop/tests/test_wayland_u6_session.py",
                  "lean/OrbDesktop/tests/test_vulkan_fallback_and_parity.py",
                  "docs/ui/crops/sidebar.png", "docs/ui/leanui-parity.md"):
            self.assertIn("wf:leanui-parity", jobs([p]), p)
        for p in ("lean/OrbCore/OrbCore/Managed.lean", "lean/OrbNode/OrbNode/Main.lean",
                  "orb/src/App.tsx", "docs/ui/mobile.md",
                  "shared/orb-spec/fixtures/stream-commit.json", "scripts/check_state_inventory.py"):
            self.assertNotIn("wf:leanui-parity", jobs([p]), p)

    def test_nested_desktop_fixture_selects_parity_without_service_or_android(self):
        selected = jobs(["lean/OrbDesktop/tests/fixtures/sidebar.json"])
        self.assertIn("wf:leanui-parity", selected)
        self.assertFalse({"test", "wf:android-apk"} & selected)

    def test_apk_builds_only_for_android_and_the_fixtures_it_reads(self):
        for p in ("android_dashboard/app/build.gradle.kts",
                  "android_dashboard/app/src/main/jni/orb_kernel_jni.c",
                  "shared/orb-spec/fixtures/stream-commit.json",
                  "shared/orb-spec/mission-states.json"):
            self.assertIn("wf:android-apk", jobs([p]), p)
        for p in ("lean/Orb/Kernel.lean", "shared/orb-spec/cabi/orb_kernel.h",
                  "shared/orb-spec/kernel_abi.json", "shared/orb-spec/ABI.md",
                  "orb/src/App.tsx", "docs/ui/mobile.md"):
            self.assertNotIn("wf:android-apk", jobs([p]), p)

    def test_overlays_add_jobs_without_claiming(self):
        r = ci_plan.plan(["android_dashboard/README.md"], DOMAINS)
        self.assertEqual(r["domains"], {"android": ["android_dashboard/README.md"]})
        self.assertEqual(r["overlays"], {"android_apk": ["android_dashboard/README.md"]})
        self.assertFalse(r["full"])
        self.assertTrue(all(ci_plan.claim(p, DOMAINS) is None or not ci_plan.claim(p, DOMAINS).get("overlay")
                            for p in ("lean/Orb/Kernel.lean", "android_dashboard/x.kt")))

    def test_overlay_workflows_are_planned_and_push_filters_match(self):
        """PRs use the plan job; push filters equal the overlay on every tracked path."""
        tracked = subprocess.check_output(["git", "ls-files"], cwd=ROOT, text=True).split()
        for job in ("wf:leanui-parity", "wf:android-apk"):
            name = job[3:]
            workflow = ROOT / ".github/workflows" / f"{name}.yml"
            text = workflow.read_text()
            self.assertIn("scripts/ci_plan.py", text)
            self.assertIn("run_" + job.replace(":", "_").replace("-", "_"), text)
            self.assertNotIn("\n  pull_request:", text, f"{name} must not duplicate the CI plan")
            ci = (ROOT / ".github/workflows/ci.yml").read_text()
            pr = re.search(r"(?ms)^  pull_request:\s*\n(.*?)(?=^  [a-zA-Z0-9_-]+:|^\S)", ci).group(1)
            self.assertNotIn("paths", pr)
            self.assertIn("ready_for_review", pr)
            patterns = push_paths(workflow)
            self.assertIn(f".github/workflows/{name}.yml", patterns)
            for p in tracked:
                d = ci_plan.claim(p, DOMAINS)
                if d is None or d.get("full"):
                    continue
                self.assertEqual(matches_push_paths(p, patterns), job in jobs([p]),
                                 f"{name}.yml push paths and ci/domains.toml disagree on {p}")

    def test_mission_view_runs_performance(self):
        self.assertIn("orb-performance", jobs(["orb/src/mission/VirtualTurns.tsx"]))

    def test_kernel_change_reaches_every_client(self):
        got = jobs(["lean/Orb/Kernel.lean"])
        for j in ("test", "orb-browser", "wf:kernel-abi", "wf:leanui-parity"):
            self.assertIn(j, got)
        # Android ships the committed JNI kernel: a regenerated kernel changes
        # android_dashboard/ (jniLibs, OrbKernel.kt), which builds the APK.
        self.assertNotIn("wf:android-apk", got)

    def test_fixture_change_reaches_android(self):
        got = jobs(["shared/orb-spec/fixtures/stream-commit.json"])
        self.assertTrue({"wf:android-apk", "test", "orb-unit"} <= got)
        self.assertNotIn("orb-macos-shell", got)

    def test_lean_package_skips_web_and_kernel(self):
        got = jobs(["lean/OrbCore/OrbCore/Managed.lean"])
        self.assertIn("test", got)
        self.assertNotIn("docker", got)
        self.assertIn("wf:kernel-abi", got)  # package specs are audited there
        self.assertFalse({"orb-unit", "orb-browser", "orb-macos-shell"} & got)

    def test_nix_and_webview_host_stay_narrow(self):
        self.assertEqual(jobs(["nix/desktop.nix"]), {"fmt", "orb-desktop-shell"})
        self.assertEqual(jobs(["lean/OrbDesktop/webview-host/host_input.c"]), {"fmt", "orb-desktop-shell"})
        self.assertEqual(jobs(["Dockerfile"]), {"fmt", "docker"})

    def test_package_spec_runs_kernel_audit(self):
        for p in ("lean/OrbCore/OrbCore/Spec.lean", "lean/OrbClient/OrbClient/Reducers.lean"):
            self.assertIn("wf:kernel-abi", jobs([p]), p)

    def test_android_jni_runs_kernel_abi(self):
        for p in ("android_dashboard/app/src/main/jni/orb_kernel_jni.c",
                  "android_dashboard/app/src/main/jni/liborb_kernel.so.sha256"):
            self.assertTrue({"wf:kernel-abi", "wf:android-apk"} <= jobs([p]), p)
        self.assertNotIn("wf:kernel-abi", jobs(["android_dashboard/app/build.gradle.kts"]))

    def test_kernel_workflow_scripts_select_kernel_abi(self):
        wf = (ROOT / ".github/workflows/kernel-abi.yml").read_text()
        refs = set(re.findall(r"scripts/[A-Za-z0-9_./-]+\.(?:py|sh|lean|mjs)", wf))
        self.assertTrue(refs)
        for r in sorted(refs):
            d = ci_plan.claim(r, DOMAINS)
            self.assertTrue(d and (d.get("full") or "wf:kernel-abi" in d["jobs"]), r)

    def test_generated_bindings_select_kernel_abi(self):
        import gen_kernel_bindings as g
        for out in g.outputs(g.load_manifest()):
            rel = str(out.relative_to(g.ROOT))
            self.assertIn("wf:kernel-abi", jobs([rel]), rel)

    def test_performance_specs_and_virtualization_run_performance(self):
        for p in ("orb/tests/performance.browser.spec.ts",
                  "orb/tests/sidebar-performance.tsx",
                  "orb/src/VirtualTurns.tsx"):
            self.assertIn("orb-performance", jobs([p]), p)

    def test_desktop_dependency_inputs_select_browser_performance_and_nix(self):
        nix = (ROOT / ".github/workflows/nix.yml").read_text()
        for path in ("orb/package.json", "orb/pnpm-lock.yaml", "orb/pnpm-workspace.yaml"):
            self.assertTrue({"orb-unit", "orb-browser", "orb-performance"} <= set(jobs([path])), path)
            self.assertEqual(nix.count(f"      - '{path}'"), 2, path)

    def test_wakeup_mcp_runs_desktop_shell(self):
        for p in ("scripts/wakeup_mcp.py", "orb/tests/wakeup_mcp_test.py"):
            self.assertIn("orb-desktop-shell", jobs([p]), p)

    def test_macos_shell_only_on_macos_inputs(self):
        self.assertNotIn("orb-macos-shell", jobs(["lean/OrbDesktop/OrbDesktop/WpeShell.lean"]))
        self.assertIn("orb-macos-shell", jobs(["macos_shell/main.swift"]))

    def test_skill_markdown_is_not_docs(self):
        self.assertIn("policy-lint", jobs(["skills/foo/SKILL.md"]))

    def test_script_docs_inputs_trigger_push_and_select_running_jobs(self):
        by_script = script_docs_inputs()
        self.assertTrue(by_script)
        ci_patterns = push_paths(ROOT / ".github/workflows/ci.yml")
        kabi_wf = (ROOT / ".github/workflows/kernel-abi.yml").read_text(encoding="utf-8")
        kabi_patterns = push_paths(ROOT / ".github/workflows/kernel-abi.yml")
        self.assertEqual(ci_patterns[0], "**")
        self.assertEqual(kabi_patterns[0], "**")
        for script_name, doc_paths in sorted(by_script.items()):
            runs_in_kernel_abi = script_name in kabi_wf
            for doc in doc_paths:
                self.assertTrue((ROOT / doc).is_file(), f"{script_name}: missing {doc}")
                self.assertTrue(
                    matches_push_paths(doc, ci_patterns),
                    f"{doc} (read by {script_name}) is excluded by ci.yml push.paths",
                )
                planned = jobs([doc])
                self.assertIn(
                    "policy-lint",
                    planned,
                    f"{doc} (read by {script_name}) must run policy-lint",
                )
                if runs_in_kernel_abi:
                    self.assertTrue(
                        matches_push_paths(doc, kabi_patterns),
                        f"{doc} (read by {script_name}) is excluded by kernel-abi.yml push.paths",
                    )
                    self.assertIn(
                        "wf:kernel-abi",
                        planned,
                        f"{doc} (read by {script_name}) must run wf:kernel-abi",
                    )
        self.assertIn("policy-lint", jobs(["plan.md"]))

    def test_push_paths_only_exclude_always_only_files(self):
        tracked = subprocess.check_output(["git", "ls-files"], cwd=ROOT, text=True).split()
        always = set(ci_plan.ALWAYS)
        # Each workflow only owns its own jobs; other wf: entries have their own filters.
        owns = {"ci.yml": lambda j: not j.startswith("wf:"), "kernel-abi.yml": lambda j: j == "wf:kernel-abi"}
        for wf_name in ("ci.yml", "kernel-abi.yml"):
            patterns = push_paths(ROOT / ".github" / "workflows" / wf_name)
            self.assertTrue(patterns and patterns[0] == "**", wf_name)
            mismatched = []
            for p in tracked:
                if not matches_push_paths(p, patterns):
                    extra = sorted(j for j in jobs([p]) - always if owns[wf_name](j))
                    if extra:
                        mismatched.append((p, extra))
            self.assertEqual(
                mismatched,
                [],
                f"{wf_name} push paths filter excludes files with non-always jobs",
            )

    def test_ci_inputs_force_full(self):
        for p in (".github/workflows/ci.yml", "lean/lean-toolchain", "scripts/ci_native_time.sh",
                  "lean/turbo-lean-revision", "lean/turbo-lean-hash", "ci/domains.toml"):
            r = ci_plan.plan([p], DOMAINS)
            self.assertTrue(r["full"], p)
            self.assertEqual(r["skipped"], [], p)

    def test_demo_e2e_and_showcase_media_wiring(self):
        self.assertEqual(ci_plan.claim("orb/scripts/capture-showcase.mjs", DOMAINS)["name"], "orb_web")
        self.assertEqual(ci_plan.claim("scripts/run_demo_arm64_vm.py", DOMAINS)["name"], "policy")
        self.assertEqual(ci_plan.claim("scripts/test_run_demo_arm64_vm.py", DOMAINS)["name"], "policy")
        for wf_name in ("demo-e2e.yml", "showcase-media.yml"):
            rel = f".github/workflows/{wf_name}"
            self.assertEqual(ci_plan.claim(rel, DOMAINS)["name"], "ci")
            text = (ROOT / rel).read_text(encoding="utf-8")
            self.assertNotIn("\n  pull_request:", text, f"{wf_name} must remain non-blocking (no pull_request trigger)")

    def test_unknown_path_fails_closed(self):
        r = ci_plan.plan(["brand-new-dir/thing.bin"], DOMAINS)
        self.assertTrue(r["full"])
        self.assertEqual(r["unclaimed"], ["brand-new-dir/thing.bin"])

    def test_master_push_schedule_dispatch_force_full(self):
        for kw in ({"event": "push", "ref": "refs/heads/master"},
                   {"event": "schedule"}, {"event": "workflow_dispatch"}):
            self.assertTrue(ci_plan.plan(["README.md"], DOMAINS, **kw)["full"], kw)
        self.assertFalse(ci_plan.plan(["README.md"], DOMAINS, event="push",
                                      ref="refs/heads/feature")["full"])

    def test_missing_base_forces_full(self):
        self.assertIsNone(ci_plan.changed_paths(ci_plan.NULL_SHA, "HEAD"))
        self.assertIsNone(ci_plan.changed_paths(None, "HEAD"))

    def test_every_tracked_file_is_claimed(self):
        tracked = subprocess.check_output(["git", "ls-files"], cwd=ROOT, text=True).split()
        unclaimed = [p for p in tracked if ci_plan.claim(p, DOMAINS) is None]
        self.assertEqual(unclaimed, [], "add these paths to ci/domains.toml")

    def test_domain_jobs_exist_in_workflows(self):
        wf = ROOT / ".github" / "workflows"
        ci = (wf / "ci.yml").read_text()
        for j in ci_plan.all_jobs(DOMAINS):
            if j.startswith("wf:"):
                self.assertTrue((wf / f"{j[3:]}.yml").exists(), j)
            else:
                self.assertRegex(ci, rf"(?m)^  {re.escape(j)}:$", j)

    def test_superseded_builds_can_stop_without_skipping_the_required_gate(self):
        ci = (ROOT / ".github/workflows/ci.yml").read_text()
        conditions = dict(re.findall(r"(?m)^  ([a-z0-9-]+):\n(?:    .*\n)*?    if: (.+)$", ci))
        self.assertEqual(conditions["ci-ok"], "always()")
        for job in ("harness-contract", "docker"):
            key = job.replace("-", "_")
            self.assertEqual(conditions[job],
                f"always() && !cancelled() && (needs.plan.outputs.run_{key} == 'true') && "
                "(needs.plan.outputs.run_test != 'true' || needs.test.result == 'success')")

    def test_ci_jobs_are_gated_or_always(self):
        ci = (ROOT / ".github" / "workflows" / "ci.yml").read_text()
        ids = re.findall(r"(?m)^  ([a-z0-9-]+):$", ci.split("\njobs:\n", 1)[1])
        known = {j.removeprefix("wf:") for j in ci_plan.all_jobs(DOMAINS)}
        known.update({"plan", "ci-ok", "orb-build", "publish-module-cache", "orb-performance-advisory", "android-lint"})
        self.assertEqual(sorted(set(ids) - known), [], "ci.yml job missing from domains")

    def test_public_module_cache_publication_is_separate_from_pr_builds(self):
        ci = (ROOT / ".github/workflows/ci.yml").read_text()
        test = ci.split("\n  test:\n", 1)[1].split("\n  publish-module-cache:\n", 1)[0]
        publish = ci.split("\n  publish-module-cache:\n", 1)[1].split("\n  fmt:\n", 1)[0]
        self.assertNotIn("id-token: write", test)
        self.assertIn("env.ORB_COLD_PROJECT != '1'", test)
        self.assertIn('mktemp -d "$RUNNER_TEMP/orb-pr-cas-XXXXXX"', test)
        self.assertIn("--repo Th0rgal/orb --tag turbo-lean-cache --branch master", test)
        self.assertIn("needs: test", publish)
        self.assertIn("id-token: write", publish)
        self.assertIn("github.ref == 'refs/heads/master' && github.event_name != 'pull_request'", publish)
        self.assertIn("needs.test.outputs.module_cache_artifact", publish)

    def test_github_output(self):
        with tempfile.TemporaryDirectory() as d:
            paths, out = Path(d, "p.txt"), Path(d, "o.txt")
            paths.write_text("orb/src/App.tsx\n")
            subprocess.run([sys.executable, str(ROOT / "scripts/ci_plan.py"),
                            "--paths-file", str(paths), "--github-output", str(out)],
                           check=True, capture_output=True)
            kv = dict(l.split("=", 1) for l in out.read_text().splitlines())
        self.assertEqual(kv["full"], "false")
        self.assertEqual(kv["run_orb_unit"], "true")
        self.assertEqual(kv["run_test"], "false")
        self.assertEqual(kv["run_wf_kernel_abi"], "false")
        self.assertIn("orb-unit", json.loads(kv["jobs"]))

REPOSITORY = "Th0rgal/orb"
INPUTS = {"tree_hash": "a" * 40, "orb_build_hash": "b" * 64, "domain_hashes": {"orb_web": "c" * 64}, "desktop_build_hash": "f" * 64}


def receipt(workflow="ci", **overrides):
    return {"version": ci_plan.RECEIPT_VERSION, "workflow": workflow,
            "repository": REPOSITORY, "run_id": "10", "run_attempt": 1,
            "jobs": ["orb-unit", "orb-browser"], "unaffected": [],
            "dist_run_id": "10", **INPUTS, **overrides}


def archive_receipt(value, name="verified.json"):
    stream = io.BytesIO()
    with zipfile.ZipFile(stream, "w", compression=zipfile.ZIP_DEFLATED) as z:
        z.writestr(name, json.dumps(value))
    return stream.getvalue()


class TreeInputsTest(unittest.TestCase):
    def test_git_inputs_are_content_based_and_detect_names_modes_and_deletions(self):
        with tempfile.TemporaryDirectory() as directory:
            root = Path(directory)
            def git(*args):
                return subprocess.check_output(["git", *args], cwd=root, text=True).strip()
            git("init", "-q")
            git("config", "user.email", "ci-test@example.invalid")
            git("config", "user.name", "CI test")
            for path in ("orb/src/a.ts", "orb/native.symlink", "lean/OrbDesktop/a.lean", "docs/a.md", "ci/domains.toml", "unknown.input"):
                target = root / path
                target.parent.mkdir(parents=True, exist_ok=True)
                if path.endswith("symlink"):
                    target.symlink_to("src/a.ts")
                else:
                    target.write_text("initial\n")
            def commit():
                git("add", "-A")
                git("commit", "-qm", "snapshot")
                return ci_plan.tree_inputs(root=root)
            before = commit()
            self.assertEqual(before["tree_hash"], git("rev-parse", "HEAD^{tree}"))
            git("commit", "--allow-empty", "-qm", "different SHA, identical tree")
            self.assertEqual(before, ci_plan.tree_inputs(root=root))
            (root / "orb/src/a.ts").write_text("dirty\n")
            self.assertEqual(before, ci_plan.tree_inputs(root=root))
            changed = commit()
            self.assertNotEqual(before["orb_build_hash"], changed["orb_build_hash"])
            self.assertEqual(before["domain_hashes"]["desktop_native"], changed["domain_hashes"]["desktop_native"])
            (root / "docs/a.md").write_text("new docs\n")
            docs = commit()
            self.assertNotEqual(docs["tree_hash"], changed["tree_hash"])
            self.assertEqual(docs["orb_build_hash"], changed["orb_build_hash"])
            self.assertEqual(docs["desktop_build_hash"], changed["desktop_build_hash"])
            self.assertEqual(changed["desktop_build_hash"], before["desktop_build_hash"])
            (root / "orb/src/a.ts").rename(root / "orb/src/b.ts")
            renamed = commit()
            self.assertNotEqual(renamed["orb_build_hash"], docs["orb_build_hash"])
            (root / "orb/src/b.ts").chmod(0o755)
            mode = commit()
            self.assertNotEqual(mode["orb_build_hash"], renamed["orb_build_hash"])
            (root / "orb/src/b.ts").unlink()
            deleted = commit()
            self.assertNotEqual(deleted["orb_build_hash"], mode["orb_build_hash"])
            (root / "ci/domains.toml").write_text("different workflow inputs\n")
            self.assertNotEqual(commit()["orb_build_hash"], deleted["orb_build_hash"])

            timer = root / "scripts/ci_native_time.sh"
            timer.parent.mkdir()
            timer.write_text("first timer\n")
            old = commit()
            timer.write_text("new timer\n")
            new = commit()
            for key in ("orb_build_hash", "desktop_build_hash"):
                self.assertNotEqual(old[key], new[key], key)
            self.assertNotEqual(old["domain_hashes"]["ci"], new["domain_hashes"]["ci"])

    def test_native_only_domains_are_exact(self):
        for path in ("lean/OrbDesktop/OrbDesktop/Main.lean", "lean/OrbDesktop/LeanUI/Style.lean"):
            self.assertEqual(jobs([path]), {"fmt", "orb-desktop-shell", "wf:leanui-parity"}, path)
        self.assertEqual(jobs(["macos_shell/main.swift"]),
                         {"fmt", "orb-desktop-shell", "orb-macos-shell"})


class VerificationTest(unittest.TestCase):
    def apply(self, receipts, workflow="ci"):
        result = ci_plan.plan(["orb/src/App.tsx"], DOMAINS, event="push", ref="master")
        return ci_plan.reuse_verified(result, INPUTS, receipts, workflow, REPOSITORY)

    def test_same_tree_reuses_only_recorded_workflow_checks(self):
        result = self.apply([receipt(jobs=["orb-unit", "wf:kernel-abi", "fmt"])])
        self.assertEqual(result["reused"], ["orb-unit"])
        self.assertIn("fmt", result["jobs"])
        self.assertIn("wf:kernel-abi", result["jobs"])
        self.assertNotIn("orb-unit", result["jobs"])
        self.assertEqual(result["dist_run_id"], "10")

    def test_unrelated_checks_preserve_the_green_pr_impact_plan(self):
        result = self.apply([receipt(unaffected=["orb-performance", "docker"])])
        self.assertEqual(result["unaffected"], ["docker", "orb-performance"])
        self.assertNotIn("docker", result["jobs"])
        self.assertIn("test", result["jobs"])

    def test_other_tree_can_reuse_build_but_never_checks(self):
        result = self.apply([receipt(tree_hash="d" * 40)])
        self.assertEqual(result["reused"], [])
        self.assertEqual(result["dist_run_id"], "10")
        result = self.apply([receipt(tree_hash="d" * 40, orb_build_hash="e" * 64)])
        self.assertEqual(result["dist_run_id"], "")

    def test_native_binary_artifacts_follow_input_hash_without_reusing_checks(self):
        evidence = receipt(tree_hash="d" * 40, desktop_run_id="25")
        result = self.apply([evidence])
        self.assertEqual(result["desktop_run_id"], "25")
        self.assertEqual(result["reused"], [])
        self.assertEqual(self.apply([receipt(desktop_build_hash="0" * 64, desktop_run_id="25")])["desktop_run_id"], "")
        self.assertFalse(ci_plan.valid_receipt(receipt(desktop_run_id="not-a-run"), "ci", REPOSITORY))
        needs = {j: {"result": "success"} for j in result["jobs"]}
        needs["plan"] = {"result": "success"}
        promoted = ci_plan.verification_receipt(result, needs, "ci", REPOSITORY, 30, 1, True)
        self.assertEqual(promoted["desktop_run_id"], "30")
        needs["orb-desktop-shell"] = {"result": "skipped"}
        result["jobs"].remove("orb-desktop-shell")
        inherited = ci_plan.verification_receipt(result, needs, "ci", REPOSITORY, 30, 1, True)
        self.assertEqual(inherited["desktop_run_id"], "25")

    def test_corrupt_foreign_and_wrong_workflow_receipts_are_misses(self):
        for value in (None, [], {}, receipt(version=0), receipt(repository="fork/orb"),
                      receipt(workflow="kernel-abi"), receipt(jobs=[None]),
                      receipt(unaffected=[None]), receipt(unaffected={}), receipt(tree_hash=None)):
            with self.subTest(value=value):
                self.assertEqual(self.apply([value])["reused"], [])
                self.assertEqual(self.apply([value])["dist_run_id"], "")
        self.assertEqual(self.apply([receipt()], "kernel-abi")["reused"], [])
        self.assertEqual(self.apply([receipt("kernel-abi", jobs=["wf:kernel-abi"])],
                                    "kernel-abi")["reused"], ["wf:kernel-abi"])

    def test_inconsistent_input_evidence_is_a_full_miss(self):
        for changes in ({"run_attempt": True}, {"run_id": "0"}, {"run_id": "٠١"},
                        {"dist_run_id": "001"}, {"desktop_run_id": -1},
                        {"unaffected": ["orb-unit"]}, {"jobs": ["orb-unit", "orb-unit"]},
                        {"domain_hashes": None}, {"domain_hashes": {"orb_web": "e" * 64}},
                        {"desktop_build_hash": "e" * 64}, {"orb_build_hash": "e" * 64}):
            with self.subTest(changes=changes):
                self.assertEqual(self.apply([receipt(**changes)]), self.apply([]))

    def test_receipt_records_real_successes_and_unaffected_jobs_separately(self):
        result = {**ci_plan.plan(["orb/src/Sidebar.tsx"], DOMAINS), **INPUTS}
        needs = {j: {"result": "success"} for j in result["jobs"]}
        needs.update({"plan": {"result": "success"}, "orb-build": {"result": "success"},
                      "test": {"result": "skipped"}})
        evidence = ci_plan.verification_receipt(result, needs, "ci", REPOSITORY, 10, 1)
        self.assertEqual(evidence["jobs"], ["fmt", "orb-browser", "orb-unit"])
        self.assertIn("test", evidence["unaffected"])
        self.assertNotIn("orb-browser", evidence["unaffected"])
        self.assertEqual(evidence["dist_run_id"], "10")

    def test_skipped_required_job_or_failed_plan_cannot_be_certified(self):
        result = {**ci_plan.plan(["orb/src/Sidebar.tsx"], DOMAINS), **INPUTS}
        needs = {j: {"result": "success"} for j in [*result["jobs"], "plan"]}
        for failed in ("plan", "orb-browser"):
            with self.subTest(failed=failed), self.assertRaises(ValueError):
                ci_plan.verification_receipt(result, {**needs, failed: {"result": "skipped"}},
                                              "ci", REPOSITORY, 10, 1)

    def test_report_only_performance_failure_is_never_a_master_pass(self):
        result = {**ci_plan.plan(["orb/src/App.tsx"], DOMAINS), **INPUTS}
        needs = {j: {"result": "success"} for j in [*result["jobs"], "plan"]}
        for verified in (True, False):
            evidence = ci_plan.verification_receipt(result, needs, "ci", REPOSITORY, 10, 1, verified)
            self.assertEqual("orb-performance" in evidence["jobs"], verified)
            self.assertNotIn("orb-performance", evidence["unaffected"])
            self.assertEqual("orb-performance" in self.apply([evidence])["jobs"], not verified)

    def test_kernel_workflow_cannot_be_certified_by_ci(self):
        result = {**ci_plan.plan(["lean/Orb/Kernel.lean"], DOMAINS), **INPUTS}
        evidence = ci_plan.verification_receipt(
            result, {"plan": {"result": "success"}, "kernel-abi": {"result": "success"}},
            "kernel-abi", REPOSITORY, 10, 1)
        self.assertEqual(evidence["jobs"], ["wf:kernel-abi"])
        self.assertEqual(evidence["dist_run_id"], "")
        self.assertIn("wf:kernel-abi", self.apply([evidence])["jobs"])

    def test_green_pr_tree_completes_master_without_repeating_covered_work(self):
        result = {**ci_plan.plan(["orb/src/Sidebar.tsx"], DOMAINS), **INPUTS}
        needs = {j: {"result": "success"} for j in result["jobs"]}
        needs.update({"plan": {"result": "success"}, "orb-build": {"result": "success"}})
        evidence = ci_plan.verification_receipt(result, needs, "ci", REPOSITORY, 10, 1)
        master = self.apply([evidence])
        self.assertEqual(set(master["jobs"]) & ci_plan.workflow_jobs(DOMAINS, "ci"), {"fmt"})
        self.assertEqual(master["dist_run_id"], "10")
        kernel = ci_plan.verification_receipt(result, {"plan": {"result": "success"}},
                                               "kernel-abi", REPOSITORY, 11, 1)
        self.assertNotIn("wf:kernel-abi", self.apply([kernel], "kernel-abi")["jobs"])

    def test_reused_evidence_survives_master_cache_promotion(self):
        result = self.apply([receipt()])
        needs = {j: {"result": "success"} for j in result["jobs"] if not j.startswith("wf:")}
        needs["plan"] = {"result": "success"}
        evidence = ci_plan.verification_receipt(result, needs, "ci", REPOSITORY, 11, 1, True)
        self.assertTrue({"orb-unit", "orb-browser"} <= set(evidence["jobs"]))
        self.assertEqual(evidence["dist_run_id"], "10")


class ActionsApiTest(unittest.TestCase):
    @staticmethod
    def run_info(**changes):
        repo = {"full_name": REPOSITORY, "id": 9}
        return {"id": 10, "status": "completed", "conclusion": "success",
                "event": "pull_request", "run_attempt": 1, "head_sha": "not-the-merge-tree",
                "path": ".github/workflows/ci.yml", "repository": repo, "head_repository": repo,
                "head_commit": {"tree_id": INPUTS["tree_hash"]}, **changes}

    @staticmethod
    def artifact(payload, **changes):
        digest = ci_plan.hashlib.sha256(payload if isinstance(payload, bytes) else b"").hexdigest()
        return {"id": 20, "name": "ci-verification", "expired": False, "digest": "sha256:" + digest,
                "workflow_run": {"id": 10, "repository_id": 9, "head_repository_id": 9}, **changes}

    def runs(self, payload=None, runs=None, artifacts=None, **kw):
        raw = archive_receipt(receipt()) if payload is None else payload
        responses = {
            "actions/workflows/ci.yml/runs?status=success&per_page=20": {
                "workflow_runs": [self.run_info()] if runs is None else runs},
            "actions/runs/10/artifacts?per_page=100": {
                "artifacts": [self.artifact(raw)] if artifacts is None else artifacts},
            "actions/artifacts/20/zip": raw,
        }
        def get(path, binary=False):
            value = responses[path]
            if isinstance(value, Exception):
                raise value
            return value
        with mock.patch.dict(os.environ, {"GITHUB_RUN_ID": "999"}):
            return ci_plan.green_receipts(REPOSITORY, "secret", "ci", get=get, **kw)

    def test_successful_pr_receipt_uses_actual_merge_tree_and_attempt(self):
        self.assertEqual(self.runs()[0]["tree_hash"], INPUTS["tree_hash"])
        self.assertEqual(self.runs(payload=archive_receipt(receipt(run_attempt=2))), [])
        self.assertEqual(self.runs(payload=archive_receipt(receipt(run_id="other"))), [])
        self.assertEqual(self.runs(payload=archive_receipt(receipt(repository="fork/orb"))), [])

    def test_failed_pending_cancelled_manual_and_current_runs_are_ignored(self):
        base = self.run_info(event="push", head_branch="master")
        for changes in ({"status": "in_progress"}, {"conclusion": "failure"},
                        {"conclusion": "cancelled"}, {"event": "workflow_dispatch"}, {"id": 999}):
            self.assertEqual(self.runs(runs=[{**base, **changes}]), [])

    def test_absent_expired_oversized_and_bad_artifacts_are_misses(self):
        self.assertEqual(self.runs(artifacts=[]), [])
        self.assertEqual(self.runs(artifacts=[{"name": "ci-verification", "expired": True}]), [])
        self.assertEqual(self.runs(artifacts=[{"name": "unrelated"}]), [])
        for payload in (b"not a zip", archive_receipt(None),
                        archive_receipt(receipt(), "other.json"),
                        archive_receipt({"oversized": "x" * (1024 * 1024)}), OSError("API down")):
            self.assertEqual(self.runs(payload=payload), [])

    def test_isolate_producer_tree_digest_and_attempt(self):
        for changes in ({"head_repository": {"full_name": "fork/orb"}}, {"repository": None},
                        {"head_commit": {"tree_id": "d" * 40}}, {"path": ".github/workflows/other.yml"},
                        {"event": "push", "head_branch": "release/example"}, {"run_attempt": True}):
            with self.subTest(changes=changes):
                self.assertEqual(self.runs(runs=[self.run_info(**changes)]), [])
        raw = archive_receipt(receipt())
        artifact = self.artifact(raw)
        for changes in ({"digest": None}, {"digest": "sha256:" + "a" * 64},
                        {"workflow_run": {**artifact["workflow_run"], "id": 11}},
                        {"workflow_run": {**artifact["workflow_run"], "head_repository_id": 11}}):
            self.assertEqual(self.runs(payload=raw, artifacts=[{**artifact, **changes}]), [])
        self.assertEqual(self.runs(payload=raw, artifacts=[artifact, artifact]), [])
        self.assertEqual(self.runs(payload=archive_receipt(receipt(dist_run_id="11"))), [])
        self.assertEqual(self.runs(payload=archive_receipt(receipt(desktop_run_id="11"))), [])

    def test_cross_tree_build_requires_independent_git_inputs(self):
        other = "d" * 40
        raw = archive_receipt(receipt(tree_hash=other))
        kwargs = dict(runs=[self.run_info(head_commit={"tree_id": other})], inputs=INPUTS)
        with mock.patch.object(ci_plan, "tree_inputs", return_value={**INPUTS, "tree_hash": other}) as lookup:
            self.assertEqual(self.runs(payload=raw, **kwargs)[0]["dist_run_id"], "10")
            lookup.assert_called_once_with(other)
            lookup.return_value["orb_build_hash"] = "c" * 64
            self.assertEqual(self.runs(payload=raw, **kwargs), [])
            lookup.side_effect = subprocess.CalledProcessError(1, ["git"])
            self.assertEqual(self.runs(payload=raw, **kwargs), [])

    def test_kernel_sources_share_budget_and_isolate_errors(self):
        raw = archive_receipt(receipt("kernel-abi", jobs=["wf:kernel-abi"], dist_run_id=""))
        kernel = self.run_info(path=".github/workflows/kernel-abi.yml", event="push", head_branch="master")
        for reusable in (False, True):
            for broken in (False, True):
                calls = []
                def get(path, binary=False):
                    if path.startswith("actions/workflows/"):
                        is_ci = "ci.yml" in path
                        if is_ci == reusable:
                            return {"workflow_runs": [self.run_info() if is_ci else kernel]}
                        if broken:
                            raise OSError("one endpoint unavailable")
                        return {"workflow_runs": [dict(kernel if not is_ci else self.run_info(), id=i)
                                                  for i in range(11, 31)]}
                    if path.startswith("actions/runs/"):
                        calls.append(path)
                        return {"artifacts": [self.artifact(raw, name="kernel-abi-verification")]
                                if "/10/" in path else []}
                    return raw

                with self.subTest(reusable=reusable, broken=broken), mock.patch.object(
                        ci_plan.time, "monotonic", side_effect=lambda: 26 if len(calls) > 2 else 0):
                    result = ci_plan.green_receipts(REPOSITORY, "test", "kernel-abi", get=get)
                    self.assertEqual([r["run_id"] for r in result], ["10"])
                    self.assertIn("actions/runs/10/artifacts?per_page=100", calls[:2])

    def test_api_lookup_is_bounded(self):
        with mock.patch.object(ci_plan.time, "monotonic", side_effect=[0, 26]):
            self.assertEqual(self.runs(), [])

    def test_default_client_uses_scoped_actions_api(self):
        with mock.patch.object(ci_plan, "github_get", return_value={"workflow_runs": []}) as get:
            self.assertEqual(ci_plan.green_receipts(REPOSITORY, "token", "kernel-abi"), [])
        self.assertIn("kernel-abi.yml", get.call_args_list[0].args[2])
        self.assertIn("ci.yml/runs?event=pull_request", get.call_args_list[1].args[2])

    def test_http_request_limits_bytes_and_does_not_forward_token_on_redirect(self):
        response = mock.MagicMock()
        response.__enter__.return_value.read.return_value = b'{"ok":true}'
        opener = mock.Mock()
        opener.open.return_value = response
        with mock.patch.object(ci_plan.urllib.request, "build_opener", return_value=opener) as build:
            self.assertEqual(ci_plan.github_get(REPOSITORY, "secret", "actions/runs"), {"ok": True})
            req = opener.open.call_args.args[0]
            self.assertEqual(req.full_url, "https://api.github.com/repos/Th0rgal/orb/actions/runs")
            self.assertEqual(req.get_header("Authorization"), "Bearer secret")
            redirected = build.call_args.args[0].redirect_request(req, None, 302, "Found", {}, "https://blob.example.invalid/a")
            self.assertIsNone(redirected.get_header("Authorization"))
            self.assertEqual(ci_plan.github_get(REPOSITORY, "secret", "actions/runs", True), b'{"ok":true}')
            response.__enter__.return_value.read.return_value = b"x" * (1024 * 1024 + 1)
            with self.assertRaises(ValueError):
                ci_plan.github_get(REPOSITORY, "secret", "actions/runs")


class PlannerCliVerificationTest(unittest.TestCase):
    def invoke(self, *args, env=None):
        with mock.patch.dict(os.environ, {"GITHUB_REPOSITORY": REPOSITORY, "GITHUB_TOKEN": "", "ORB_COLD_PROJECT": "0"}), \
             mock.patch.dict(os.environ, env or {}), \
             mock.patch.object(ci_plan, "tree_inputs", return_value=INPUTS), \
             mock.patch("sys.stdout", new_callable=io.StringIO) as stdout:
            ci_plan.main(args)
            return json.loads(stdout.getvalue()) if stdout.getvalue() else None

    def test_cli_cache_receipt_and_api_reuse_with_outputs(self):
        with tempfile.TemporaryDirectory() as directory:
            cached, paths, output, summary = [Path(directory, n) for n in ("r.json", "p.txt", "o.txt", "s.md")]
            cached.write_text(json.dumps(receipt()))
            paths.write_text("orb/src/Sidebar.tsx\n")
            args = ["--paths-file", str(paths), "--event", "push", "--ref", "master", "--receipt", str(cached)]
            self.assertEqual(self.invoke(*args)["jobs"], ci_plan.all_jobs(DOMAINS))
            with mock.patch.object(ci_plan, "green_receipts", return_value=[]) as api:
                miss = self.invoke(*args, env={"GITHUB_TOKEN": "test"})
                self.assertEqual(api.call_args.kwargs["hint"], "10")
                self.assertEqual(miss["jobs"], ci_plan.all_jobs(DOMAINS))
                self.assertEqual(miss["dist_run_id"], "")
            with mock.patch.object(ci_plan, "green_receipts", return_value=[receipt()]):
                result = self.invoke(*args, "--github-output", str(output), "--summary", str(summary),
                                     env={"GITHUB_TOKEN": "test"})
            self.assertEqual(result["reused"], ["orb-browser", "orb-unit"])
            self.assertIn(INPUTS["tree_hash"], output.read_text())
            self.assertIn("Previously passed", summary.read_text())
            cached.write_text("invalid JSON")
            with mock.patch.object(ci_plan, "green_receipts", return_value=[receipt()]) as api:
                result = self.invoke("--paths-file", str(paths), "--event", "push", "--ref", "main",
                                     "--receipt", str(cached), env={"GITHUB_TOKEN": "test"})
                self.assertEqual(result["reused"], ["orb-browser", "orb-unit"])
                api.assert_called_once()

    def test_cold_push_reads_neither_cached_passes_nor_remote_evidence(self):
        with tempfile.TemporaryDirectory() as directory, mock.patch.object(ci_plan, "green_receipts") as api:
            path = Path(directory, "cached.json")
            path.write_text(json.dumps(receipt()))
            result = self.invoke("--event", "push", "--ref", "master", "--receipt", str(path),
                                 env={"GITHUB_TOKEN": "test", "ORB_COLD_PROJECT": "1"})
            self.assertEqual(result["jobs"], ci_plan.all_jobs(DOMAINS))
            api.assert_not_called()

    def test_cli_api_failure_missing_token_or_no_proof_runs_everything(self):
        with mock.patch.object(ci_plan, "green_receipts", side_effect=OSError("rate limited")), \
             mock.patch("sys.stderr", new_callable=io.StringIO) as stderr:
            result = self.invoke("--event", "push", "--ref", "master", env={"GITHUB_TOKEN": "test"})
            self.assertEqual(result["jobs"], ci_plan.all_jobs(DOMAINS))
            self.assertIn("unavailable", stderr.getvalue())
        with mock.patch.object(ci_plan, "green_receipts") as api:
            result = self.invoke("--event", "push", "--ref", "master", "--receipt", "/nonexistent/receipt")
            self.assertEqual(result["reused"], [])
            api.assert_not_called()

    def test_pr_schedule_dispatch_release_and_report_only_do_not_reuse(self):
        with mock.patch.object(ci_plan, "green_receipts") as api:
            for event, ref, extra in [("pull_request", "master", []), ("schedule", "master", []),
                                      ("workflow_dispatch", "main", []), ("push", "release/v1", []),
                                      ("push", "master", ["--report-only"])]:
                result = self.invoke("--event", event, "--ref", ref, *extra, env={"GITHUB_TOKEN": "test"})
                self.assertEqual(result["reused"], [])
            api.assert_not_called()

    def test_hash_only_and_receipt_writer(self):
        with tempfile.TemporaryDirectory() as directory:
            out, evidence = Path(directory, "out"), Path(directory, "receipt.json")
            self.assertEqual(self.invoke("--hashes-only", "--github-output", str(out)), INPUTS)
            self.assertEqual(self.invoke("--hashes-only"), INPUTS)
            self.assertIn("tree_hash=", out.read_text())
            result = {**ci_plan.plan(["README.md"], DOMAINS), **INPUTS}
            needs = {"plan": {"result": "success"}, "fmt": {"result": "success"}}
            self.invoke("--write-receipt", str(evidence), env={"CI_PLAN": json.dumps(result),
                        "CI_NEEDS": json.dumps(needs), "GITHUB_RUN_ID": "10", "GITHUB_RUN_ATTEMPT": "1",
                        "GITHUB_EVENT_NAME": "push", "GITHUB_SHA": subprocess.check_output(
                            ["git", "rev-parse", "HEAD"], cwd=ROOT, text=True).strip()})
            self.assertTrue(ci_plan.valid_receipt(json.loads(evidence.read_text()), "ci", REPOSITORY))

class MergeCandidateTest(unittest.TestCase):
    def setUp(self):
        self.sha = "1" * 40
        self.pr = {"draft": False, "base": {"sha": "2" * 40}, "head": {"sha": "3" * 40}}
        self.paths = [".github/workflows/ci.yml"]
        self.plan = {**ci_plan.plan(self.paths, DOMAINS), **INPUTS}
        self.needs = {j.removeprefix("wf:"): {"result": "success", "outputs": {"verified_sha": self.sha}}
                      for j in self.plan["jobs"] + ["plan", "orb-build"]}
        self.needs["android-apk"]["outputs"]["release_sha"] = self.sha
        self.needs["orb-browser"]["outputs"] = {f"shard_{i}": self.sha for i in ci_plan.BROWSER_SHARDS}
        self.needs["orb-performance"] = {"result": "skipped"}

    def verify(self, event="pull_request"):
        parents = "2" * 40 + " " + "3" * 40
        with mock.patch.object(ci_plan.subprocess, "check_output", side_effect=[self.sha, parents]), \
             mock.patch.object(ci_plan, "tree_inputs", return_value=INPUTS), \
             mock.patch.object(ci_plan, "changed_paths", return_value=self.paths):
            ci_plan.check_candidate(self.plan, self.needs, "ci", event, self.sha, DOMAINS, self.pr)
            return ci_plan.verification_receipt(self.plan, self.needs, "ci", REPOSITORY, 1, 1,
                                                event != "pull_request")

    def test_selected_job_missing_skipped_cancelled_or_failed(self):
        self.verify()
        for job in set(self.needs) - {"orb-performance"}:
            original = self.needs.pop(job)
            with self.subTest(job=job, state="missing"), self.assertRaises(ValueError):
                self.verify()
            for state in ("skipped", "cancelled", "failure"):
                self.needs[job] = {**original, "result": state}
                with self.subTest(job=job, state=state), self.assertRaises(ValueError):
                    self.verify()
            self.needs[job] = original

    def test_missing_or_stale_matrix_leg_and_callee_even_when_aggregate_passed(self):
        for job in ("orb-browser", "kernel-abi", "leanui-parity", "android-apk"):
            outputs = self.needs[job]["outputs"]
            for key in list(outputs):
                del outputs[key]
                with self.subTest(job=job, key=key), self.assertRaises(ValueError):
                    self.verify()
                outputs[key] = "4" * 40
                with self.subTest(job=job, key=key), self.assertRaises(ValueError):
                    self.verify()
                outputs[key] = self.sha

    def test_full_audits_require_all_overlays_and_performance(self):
        for event in ("schedule", "workflow_dispatch"):
            with self.subTest(event=event), mock.patch.dict(os.environ, PERFORMANCE_VERIFIED="true"):
                with self.assertRaisesRegex(ValueError, "performance"):
                    self.verify(event)
                with mock.patch.dict(self.needs, {"orb-performance": {"result": "success"}}):
                    self.verify(event)
                    for job in ("kernel-abi", "leanui-parity", "android-apk"):
                        with mock.patch.dict(self.needs[job], result="skipped"), self.assertRaises(ValueError):
                            self.verify(event)
                        with mock.patch.dict(self.needs[job]["outputs"], verified_sha="stale"), self.assertRaises(ValueError):
                            self.verify(event)
                    with mock.patch.dict(self.needs["android-apk"]["outputs"], release_sha=""), self.assertRaises(ValueError):
                        self.verify(event)
                    for invalid in ({"jobs": ["fmt"]}, {"reused": ["fmt"]}, {"unaffected": ["fmt"]}):
                        with mock.patch.dict(self.plan, invalid), self.assertRaises(ValueError):
                            self.verify(event)

    def test_draft_then_ready_and_stale_base_or_head(self):
        self.pr["draft"] = True
        with self.assertRaises(ValueError):
            self.verify()
        self.pr["draft"] = False
        self.verify()
        for ref in ("head", "base"):
            old = self.pr[ref]
            self.pr[ref] = {"sha": "6" * 40}
            with self.assertRaises(ValueError):
                self.verify()
            self.pr[ref] = old

    def test_late_draft_event_checks_live_pr_before_checkout_and_at_receipt(self):
        # Exercise the actual preflight shell with a fake gh, including jq and pipefail.
        ci = (ROOT / ".github/workflows/ci.yml").read_text()
        plan, rest = ci.split("\n  kernel-abi:\n", 1)
        self.assertNotIn("pull_request.draft", ci)
        workflows = ROOT / ".github/workflows"
        for called in ("kernel-abi", "leanui-parity", "android-debug"):
            self.assertNotIn("pull_request.draft", (workflows / f"{called}.yml").read_text())
        nix = (workflows / "nix.yml").read_text()
        self.assertNotIn("pull_request.draft", nix)
        self.assertIn("converted_to_draft", nix)
        self.assertEqual(nix.split("      - name: Confirm this event")[1].split("      - uses: actions/checkout")[0],
                         plan.split("      - name: Confirm this event")[1].split("      - uses: actions/checkout")[0])
        self.assertIn("needs: plan", rest.split("\n  fmt:\n")[1].split("    steps:")[0])
        self.assertIn("converted_to_draft", plan)
        probe = plan.split("      - uses: actions/checkout")[0].split("if: github.event_name == 'pull_request'")[1]
        script = probe.split("run: |\n")[1].replace("${{ github.event.number }}", "71")
        event = {**self.pr, "number": 71, "draft": True}
        ready = {**event, "state": "open", "draft": False}
        with tempfile.TemporaryDirectory() as tmp, mock.patch.dict(os.environ, {
                "GITHUB_REPOSITORY": REPOSITORY, "GITHUB_TOKEN": "fixture"}):
            path = Path(tmp, "event.json")
            path.write_text(json.dumps({"pull_request": event}))
            for changes in ({}, {"draft": True}, {"state": "closed"}, {"number": 72},
                            {"head": {"sha": "4" * 40}}, {"base": {"sha": "5" * 40}}):
                live = {**ready, **changes}
                probe = subprocess.run(
                    ["bash", "-c", 'gh() { cat; }\n' + script], input=json.dumps(live),
                    text=True, capture_output=True, env={**os.environ, "GITHUB_EVENT_PATH": str(path)})
                self.assertEqual(probe.returncode == 0, not changes, (changes, probe.stderr))
                with mock.patch.object(ci_plan, "github_get", return_value=live) as api:
                    if changes:
                        with self.assertRaises(ValueError):
                            ci_plan.ready_candidate(event)
                    else:
                        self.pr = ci_plan.ready_candidate(event)
                        self.verify()
                        self.needs["test"]["result"] = "skipped"
                        with self.assertRaises(ValueError):
                            self.verify()
                    api.assert_called_once_with(REPOSITORY, "fixture", "pulls/71")
            with mock.patch.object(ci_plan, "github_get", side_effect=TimeoutError):
                with self.assertRaises(TimeoutError):
                    ci_plan.ready_candidate(event)
        self.assertTrue(event["draft"])

    def test_mismatched_tree_narrowed_plan_and_injected_reuse(self):
        for overrides in ({"tree_hash": "9" * 40}, {"jobs": ["fmt"]}, {"reused": ["test"]},
                          {"unaffected": ["orb-unit"]}):
            with mock.patch.dict(self.plan, overrides), self.assertRaises(ValueError):
                self.verify()

    def test_advisory_failure_cannot_certify_master_performance(self):
        self.needs["orb-performance-advisory"] = {"result": "failure"}
        self.needs["android-lint"] = {"result": "failure"}
        evidence = self.verify()
        self.assertNotIn("orb-performance", evidence["jobs"] + evidence["unaffected"])
        with self.assertRaises(ValueError):
            self.verify("push")
        self.needs["orb-performance"] = {"result": "success"}
        with mock.patch.dict(os.environ, PERFORMANCE_VERIFIED="false"), self.assertRaises(ValueError):
            self.verify("push")
        with mock.patch.dict(os.environ, PERFORMANCE_VERIFIED="true"):
            self.assertIn("orb-performance", self.verify("push")["jobs"])

    def test_unselected_work_is_not_required(self):
        self.paths = ["README.md"]
        self.plan = {**ci_plan.plan(self.paths, DOMAINS), **INPUTS}
        self.needs = {"plan": {"result": "success"}, "fmt": {"result": "success"}}
        self.assertEqual(self.verify()["jobs"], ["fmt"])

    def test_android_release_is_required_in_parallel_and_lint_is_advisory(self):
        w = ROOT / ".github/workflows"
        checks = (w / "android-debug.yml").read_text()
        debug, release = checks.split("\n  verify-release:\n")
        self.assertIn("jobs.verify-release.outputs.verified_sha", debug)
        self.assertIn(":app:testDebugUnitTest", debug)
        self.assertIn(":app:assembleDebug", debug)
        self.assertIn(":app:assembleRelease", release)
        self.assertNotIn("needs:", release)
        self.assertNotIn("continue-on-error", checks)
        self.assertNotIn(":app:lintDebug", checks)
        advisory = (w / "android-lint.yml").read_text()
        self.assertIn(":app:lintDebug", advisory)
        self.assertIn("gradle-home-cache-excludes: caches/build-cache-1", advisory)
        self.assertNotIn("gradle-home-cache-excludes", checks)
        for caller in ["ci.yml", "android-apk.yml"]:
            body = (w / caller).read_text()
            lint = body.split("\n  android-lint:\n")[1].split("\n\n")[0]
            self.assertIn("android-lint.yml", lint)
            key = "run_wf_android_apk" if caller == "ci.yml" else "run"
            self.assertIn(f"needs.plan.outputs.{key} == 'true'", lint)

    def test_triage_does_not_merge_before_review(self):
        triage = (ROOT / ".github/workflows/triage.yml").read_text()
        self.assertIn("enable-auto-merge: false", triage)
        self.assertRegex(triage, r"uses: lfglabs-dev/turbo-lean/\.github/workflows/pr-triage\.yml@[0-9a-f]{40}\s")

    def test_ci_ok_depends_on_selected_workflows_and_every_shard(self):
        directory = ROOT / ".github/workflows"
        ci = (directory / "ci.yml").read_text()
        gate = ci.split("\n  ci-ok:\n", 1)[1]
        self.assertIn("if: always()\n", gate)
        needs = set(re.search(r"needs: \[(.*)\]", gate).group(1).split(", "))
        self.assertEqual(needs, {j.removeprefix("wf:") for j in ci_plan.all_jobs(DOMAINS)}
                         | {"plan", "orb-build"})
        for name in ("kernel-abi", "leanui-parity", "android-apk"):
            callee = name if name != "android-apk" else "android-debug"
            body = ci.split(f"\n  {name}:\n", 1)[1].split("\n\n", 1)[0]
            key = "run_wf_" + name.replace("-", "_")
            for event in ("pull_request", "schedule", "workflow_dispatch"):
                self.assertIn(f"github.event_name == '{event}'", body)
            self.assertIn(f"needs.plan.outputs.{key} == 'true'", body)
            self.assertIn(f"uses: ./.github/workflows/{callee}.yml", body)
            called = (directory / f"{callee}.yml").read_text()
            self.assertIn("workflow_call:", called)
            self.assertIn("verified_sha:", called)
            self.assertNotIn("group: ${{ github.workflow }}-", called)
            self.assertNotIn("contents: write", called)
        self.assertIn("shard: " + str(list(ci_plan.BROWSER_SHARDS)), ci)
        for i in ci_plan.BROWSER_SHARDS:
            self.assertIn(f"shard_{i}: ${{{{ steps.passed.outputs.shard_{i} }}}}", ci)
        self.assertIn('shard_${{ matrix.shard }}=$GITHUB_SHA', ci)


class PlannerCoverageTest(unittest.TestCase):
    def test_invalid_domain_requires_jobs(self):
        with tempfile.TemporaryDirectory() as directory:
            path = Path(directory, "domains.toml")
            path.write_text('[[domain]]\nname="broken"\npaths=["*"]\n')
            with self.assertRaisesRegex(ValueError, "needs `jobs`"):
                ci_plan.load_domains(path)
            path.write_text('[[domain]]\nname="o"\noverlay=true\nfull=true\npaths=["*"]\njobs=["x"]\n')
            with self.assertRaisesRegex(ValueError, "overlay domain"):
                ci_plan.load_domains(path)

    def test_diff_success_and_failure_are_conservative(self):
        with mock.patch.object(ci_plan.subprocess, "check_output", side_effect=["base\n", "a\0b\0"]):
            self.assertEqual(ci_plan.changed_paths("base", "head"), ["a", "b"])
        with mock.patch.object(ci_plan.subprocess, "check_output", side_effect=subprocess.CalledProcessError(1, "git")):
            self.assertIsNone(ci_plan.changed_paths("bad", "head"))

    def test_all_summary_modes_include_the_evidence_and_unknown_paths(self):
        result = ci_plan.plan(["README.md"], DOMAINS)
        self.assertIn("1 changed path", ci_plan.summary_markdown(result, False))
        result = {**ci_plan.plan(["unknown.bin"], DOMAINS), **INPUTS,
                  "unaffected": ["docker"], "reused": ["orb-unit"]}
        text = ci_plan.summary_markdown(result, True)
        self.assertIn("report only", text)
        self.assertIn("Previously certified unrelated", text)
        self.assertIn("unknown.bin", text)

    def test_cli_successful_diff_and_missing_repository_do_not_query_api(self):
        with mock.patch.object(ci_plan, "changed_paths", return_value=[]), \
             mock.patch.object(ci_plan, "green_receipts") as api, \
             mock.patch.dict(os.environ, {"GITHUB_REPOSITORY": "", "GITHUB_TOKEN": "token"}), \
             mock.patch("sys.stdout", new_callable=io.StringIO):
            ci_plan.main(["--event", "push", "--ref", "master"])
            api.assert_not_called()

    def test_schema_rejects_malformed_hashes_and_run_identifiers(self):
        for changes in ({"tree_hash": "x" * 40}, {"orb_build_hash": "short"},
                        {"run_id": "abc"}, {"run_attempt": 0}, {"run_attempt": None},
                        {"dist_run_id": "not-a-run"}):
            self.assertFalse(ci_plan.valid_receipt(receipt(**changes), "ci", REPOSITORY))

    def test_script_entry_point(self):
        with mock.patch.object(sys, "argv", ["ci_plan.py", "--hashes-only"]), \
             mock.patch("sys.stdout", new_callable=io.StringIO) as output:
            runpy.run_path(str(ROOT / "scripts/ci_plan.py"), run_name="__main__")
        self.assertIn("tree_hash", json.loads(output.getvalue()))

    def test_workflow_graph_preserves_browser_coverage_and_build_once(self):
        workflow = (ROOT / ".github/workflows/ci.yml").read_text()
        browser = workflow.split("  orb-browser:\n", 1)[1].split("  orb-performance:\n", 1)[0]
        build = workflow.split("  orb-build:\n", 1)[1].split("  orb-unit:\n", 1)[0]
        self.assertEqual(workflow.count("run: pnpm build"), 1)
        self.assertIn("run: pnpm build", build)
        unit = workflow.split("  orb-unit:\n", 1)[1].split("  orb-browser:\n", 1)[0]
        self.assertIn("    needs: plan\n", unit)
        self.assertNotIn("download-artifact", unit)
        self.assertIn("run: node --test scripts/check-bundle.test.mjs", unit)
        self.assertIn("run: pnpm test", unit)
        self.assertLess(build.index("run: pnpm build"), build.index("run: pnpm check:bundle"))
        self.assertLess(build.index("run: pnpm check:bundle"), build.index("actions/upload-artifact"))
        self.assertIn("needs: [plan, orb-build]", browser)
        self.assertIn("if: matrix.shard == 1", browser)
        self.assertIn("if: matrix.shard == 2", browser)
        self.assertEqual(browser.count("playwright.kernel.config.ts"), 2)
        self.assertNotIn("install --with-deps", browser)
        self.assertNotIn("ci_harden_ubuntu_apt", browser)
        pinned = json.loads((ROOT / "orb/package.json").read_text())["devDependencies"]["@playwright/test"]
        self.assertIn(f"mcr.microsoft.com/playwright:v{pinned}-noble", browser)
        self.assertIn("include-hidden-files: true", build)

    def test_setup_node_pnpm_cache_cannot_fail_path_validation(self):
        """setup-node's post step saves `pnpm store path` and fails path
        validation when it is absent, which is what happens whenever a
        node_modules cache hit skips the install (master run 43785309691, job
        133043694869). The store cache is keyed by the same lockfile as
        node_modules, so no ci job delegates it to setup-node; node modules
        stay cached explicitly."""
        workflow = (ROOT / ".github/workflows/ci.yml").read_text()
        self.assertIsNone(re.search(r"(?m)^\s+cache: pnpm$", workflow))
        jobs = re.split(r"(?m)^  ([a-z0-9-]+):\n", workflow)[1:]
        caching = [job for job, body in zip(jobs[::2], jobs[1::2])
                   if "path: orb/node_modules" in body]
        self.assertTrue(caching, "no job caches node_modules; the pattern moved")
        for job, body in zip(jobs[::2], jobs[1::2]):
            if "path: orb/node_modules" not in body:
                continue
            with self.subTest(job=job):
                self.assertIn("if: steps.modules.outputs.cache-hit != 'true'", body)
                self.assertIn("run: pnpm install --frozen-lockfile", body)

    def test_ubuntu_packages_use_one_source_and_stop_on_update_failure(self):
        script = (ROOT / "scripts/ci_harden_ubuntu_apt.sh").read_text()
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            source = root / "ubuntu.sources"
            # Exercise the actual shell entry point without touching host APT or DNS.
            script = script.replace("/etc/apt/sources.list.d/ubuntu.sources", str(source))
            stub = root / "sudo"
            stub.write_text("""#!/usr/bin/env bash
if [[ $1 == apt-get ]]; then
    echo "$*" >> "$CALLS"
    if [[ " $* " == *" update "* ]]; then exit "$UPDATE_STATUS"; fi
else
    cat >/dev/null
fi
""")
            stub.chmod(0o755)
            calls = root / "calls"
            for present, status in [(True, 100), (True, 0), (False, 0)]:
                with self.subTest(present=present, status=status):
                    if present:
                        source.write_text("Types: deb\\n")
                    else:
                        source.unlink(missing_ok=True)
                    calls.write_text("")
                    result = subprocess.run(
                        ["bash", "-c", script, "ci-apt", "wireguard-tools", "iproute2"],
                        stdin=subprocess.DEVNULL,
                        env=dict(os.environ, PATH=tmp + os.pathsep + os.environ["PATH"],
                                 CALLS=str(calls), UPDATE_STATUS=str(status)))
                    self.assertEqual(result.returncode, status)
                    commands = calls.read_text().splitlines()
                    self.assertEqual(len(commands), 1 if status else 2)
                    for command in commands:
                        self.assertEqual(f"Dir::Etc::sourcelist={source}" in command, present)
                        self.assertEqual("Dir::Etc::sourceparts=-" in command, present)
                    self.assertIn(" update --error-on=any", commands[0])
                    if not status:
                        self.assertIn("install -y --no-install-recommends wireguard-tools iproute2", commands[1])

    def test_apt_hardening_uses_https_for_ubuntu_archives(self):
        script = (ROOT / "scripts/ci_harden_ubuntu_apt.sh").read_text()
        self.assertIn('replace("http://archive.ubuntu.com", "https://archive.ubuntu.com")', script)
        self.assertIn('replace("http://security.ubuntu.com", "https://security.ubuntu.com")', script)

    def test_kernel_abi_bounds_native_compiler_memory_on_lean_ci(self):
        """kernel-abi builds all Lean packages with tests on boost-jit-* runners;
        keep it in the validated native object cache + flock serialization guard
        (matching `test`) so Lake's parallel clang fan-out cannot OOM (master run
        46119196420, job 140902870283), and scope LIBRARY_PATH for OrbNetLeaf
        strictly to compilation rather than leaking it to self-tests."""
        action = (ROOT / ".github/actions/setup-turbo-lean/action.yml").read_text()
        cache_step = action.split("- name: Configure validated native object cache", 1)[1].split(
            "- name: Restore native C compiler cache", 1
        )[0]
        self.assertIn("github.job == 'kernel-abi'", cache_step)
        self.assertIn('"$GITHUB_JOB" == kernel-abi', cache_step)
        self.assertIn('CCACHE_PREFIX=$RUNNER_TEMP/orb-cc/compile-one', cache_step)
        kabi_wf = (ROOT / ".github/workflows/kernel-abi.yml").read_text()
        self.assertIn(
            'LIBRARY_PATH="$(lean --print-prefix)/lib${LIBRARY_PATH:+:$LIBRARY_PATH}" "$GITHUB_WORKSPACE/scripts/turbo_lean.sh" build && ./.lake/build/bin/orb-net-leaf-test',
            kabi_wf,
        )


if __name__ == "__main__":
    unittest.main()

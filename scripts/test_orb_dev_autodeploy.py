"""Exercise real decisions/arguments without a network, systemd or deployments."""
import importlib.machinery
import importlib.util
import hashlib
import os
import shutil
import subprocess
from pathlib import Path
import unittest
from unittest.mock import patch

loader = importlib.machinery.SourceFileLoader("orb_dev_autodeploy", str(Path(__file__).parent / "ops/orb-dev-autodeploy"))
spec = importlib.util.spec_from_loader(loader.name, loader)
auto = importlib.util.module_from_spec(spec)
loader.exec_module(auto)
SHA = "a" * 40


class AutoDeployTests(unittest.TestCase):
    def setUp(self):
        self.addCleanup(patch.stopall)
        self.active = patch.object(auto.subprocess, "run", return_value=subprocess.CompletedProcess([], 3)).start()
        self.cmd = patch.object(auto, "command", side_effect=["https://github.com/Th0rgal/orb.git", "", SHA, ""]).start()
        self.health = patch.object(auto, "dev_build", return_value="b" * 40).start()

    def test_only_master_exact_commit_and_dev_only_reach_deployer(self):
        self.assertIn(SHA, auto.tick())
        self.assertEqual(self.cmd.call_args_list[-1].args, (auto.DEPLOY, "--detach", SHA, "--dev-only"))
        self.assertEqual(self.cmd.call_args_list[1].args, ("git", "fetch", "--quiet", "origin", "+refs/heads/master:refs/remotes/origin/master"))
        self.assertEqual(self.cmd.call_args_list[2].args, ("git", "rev-parse", "--verify", "refs/remotes/origin/master^{commit}"))

    def test_current_full_or_legacy_short_build_does_not_deploy(self):
        for live in [SHA, SHA[:9]]:
            with self.subTest(live=live):
                self.cmd.reset_mock(side_effect=True)
                self.cmd.side_effect = ["https://github.com/Th0rgal/orb.git", "", SHA]
                self.health.return_value = live
                self.assertEqual(auto.tick(), "dev is current")
                self.assertEqual(self.cmd.call_count, 3)

    def test_pending_manual_or_automatic_deploy_does_not_touch_build_tree(self):
        self.active.return_value.returncode = 0
        self.assertEqual(auto.tick(), "deployment already running")
        self.cmd.assert_not_called()
        self.health.assert_not_called()

    def test_unhealthy_dev_is_retried(self):
        self.health.return_value = ""
        self.assertIn("submitted", auto.tick())
        self.assertEqual(self.cmd.call_args_list[-1].args[-1], "--dev-only")

    def test_wrong_repository_malformed_sha_or_failed_fetch_never_deploy(self):
        for outputs in [["https://example.invalid/repo"],
                        ["https://github.com/Th0rgal/orb.git", "", "master; id"],
                        ["https://github.com/Th0rgal/orb.git", subprocess.CalledProcessError(1, ["git"])]]:
            with self.subTest(outputs=outputs):
                self.cmd.reset_mock(side_effect=True)
                self.cmd.side_effect = outputs
                with self.assertRaises((RuntimeError, subprocess.SubprocessError)):
                    auto.tick()
                self.assertFalse(any(call.args[0] == auto.DEPLOY for call in self.cmd.call_args_list))


class DeployGateTests(unittest.TestCase):
    def test_malformed_or_extra_arguments_fail_before_detach_or_host_effects(self):
        script = Path(__file__).parent / "ops/orb-deploy"
        for args in [[], ["--help"], ["master", "--prod"], [SHA, "--dev-only", "--prod"],
                     ["--detach", SHA, "--dev-only", "--prod"], ["master; id"]]:
            with self.subTest(args=args):
                result = subprocess.run(["bash", str(script), *args], capture_output=True, text=True)
                self.assertEqual(result.returncode, 64)
                self.assertIn("usage:", result.stderr)

    def test_detach_forwards_orb_deploy_knobs_to_the_transient_unit(self):
        # `--detach` re-execs through systemd-run, whose unit does not inherit this shell's
        # environment: ORB_DEPLOY_CANARY=warn must reach the unit, not silently become block.
        import tempfile
        script = Path(__file__).parent / "ops/orb-deploy"
        with tempfile.TemporaryDirectory() as directory:
            bin_dir = Path(directory)
            record = bin_dir / "systemd-run.args"
            (bin_dir / "systemd-run").write_text(f'#!/bin/sh\nprintf "%s\\n" "$@" > {record}\n')
            (bin_dir / "systemctl").write_text("#!/bin/sh\nexit 0\n")
            for stub in ("systemd-run", "systemctl"):
                (bin_dir / stub).chmod(0o755)
            env = {"PATH": f"{bin_dir}:{os.environ['PATH']}", "ORB_DEPLOY_CANARY": "warn",
                   "ORB_DEPLOY_BUILD": "1", "ORB_DEPLOY_LOCK_FD": "9", "UNRELATED": "x"}
            result = subprocess.run(["bash", str(script), "--detach", SHA, "--dev-only"],
                                    capture_output=True, text=True, env=env)
            self.assertEqual(result.returncode, 0, result.stderr)
            args = record.read_text().splitlines()
            self.assertIn("--setenv=ORB_DEPLOY_CANARY=warn", args)
            self.assertIn("--setenv=ORB_DEPLOY_BUILD=1", args)
            self.assertFalse(any("ORB_DEPLOY_LOCK_FD" in a or "UNRELATED" in a for a in args), args)
            self.assertEqual(args[-2:], [SHA, "--dev-only"])
            self.assertNotIn("--detach", args)

    def test_dev_only_resolves_a_branch_commit_missing_from_build_clone(self):
        import tempfile
        script = (Path(__file__).parent / "ops/orb-deploy").read_text()
        resolve = script[script.index('cd "$TREE"\ngit fetch'):script.index('git checkout --quiet --force')]
        with tempfile.TemporaryDirectory() as directory:
            root = Path(directory)
            upstream, build = root / "upstream", root / "build"

            def git(*args):
                return subprocess.check_output(["git", *args], cwd=root, text=True).strip()

            git("init", "-q", "-b", "master", upstream)
            def commit(subject):
                git("-C", upstream, "-c", "user.name=fixture", "-c", "user.email=fixture@example.invalid",
                    "-c", "commit.gpgsign=false", "commit", "-q", "--allow-empty", "-m", subject)
            commit("master")
            git("clone", "-q", "--single-branch", upstream.as_uri(), build)
            git("-C", upstream, "switch", "-qc", "candidate")
            commit("dev candidate")
            wanted = git("-C", upstream, "rev-parse", "HEAD")
            with self.assertRaises(subprocess.CalledProcessError):
                git("-C", build, "rev-parse", "--verify", "--quiet", wanted + "^{commit}")
            result = subprocess.run(["bash", "-ec", 'TREE=$1; REF=$2; DEV_ONLY=1\n' + resolve
                                     + 'printf %s "$SHA"', "test", str(build), wanted],
                                    capture_output=True, text=True)
            self.assertEqual(result.returncode, 0, result.stderr)
            self.assertEqual(result.stdout, wanted)

    def test_hourly_promotion_after_dev_qualification(self):
        import tempfile
        script = (Path(__file__).parent / "ops/orb-auto-deploy").read_text()
        gate = script[script.index("LOG=/var/log/orb-deploy.log"):script.index('echo "deploying $sha')].replace(
            "LOG=/var/log/orb-deploy.log", 'LOG=$1')
        dev = f"deploy {SHA} (dev only=1)"
        prod = f"deploy {SHA} (dev only=0)"
        qualified = f"dev healthy on {SHA}"
        promoted = f"prod healthy on {SHA} (backup file)"
        waiting = f"waiting for a CI build of {SHA}; nothing changed"
        for rows, should_submit in [
            ([], True), ([dev], False), ([dev, qualified, "done (dev only)"], True),
            ([dev, "dev healthy on " + "b" * 40], False),
            ([prod, qualified], False), ([prod, dev, qualified], False),
            ([prod, promoted, prod], False), ([prod, promoted], True),
            # Waiting for CI is not an attempt, and does not excuse an earlier failed one.
            ([waiting, waiting], True), ([prod, waiting], False), ([waiting, prod], False),
        ]:
            with self.subTest(rows=rows), tempfile.TemporaryDirectory() as directory:
                log = Path(directory) / "deploy.log"
                log.write_text("".join(f"[2026-11-21T09:00:00Z] {row}\n" for row in rows))
                result = subprocess.run(["bash", "-ec", 'unset ORB_ROADMAP_MASTER; sha=$2\n' +
                                         gate + 'echo submit', "test", str(log), SHA],
                                        capture_output=True, text=True, check=True)
                self.assertEqual(result.stdout.strip() == "submit", should_submit)

    def test_hourly_run_records_how_long_production_has_been_behind(self):
        import json
        import tempfile
        new, newer, other = "b" * 40, "c" * 40, "d" * 40

        def hourly(root, live, green, compare="ahead", github=True):
            """The whole script against a fake GitHub and Core. Returns what it asked orb-deploy."""
            script = (Path(__file__).parent / "ops/orb-auto-deploy").read_text()
            script = script.replace("/usr/local/sbin/orb-deploy", str(root / "orb-deploy")).replace(
                "/var/log/orb-deploy.log", str(root / "deploy.log"))
            runs = {"workflow_runs": [{"status": "completed", "conclusion": "success", "head_sha": green}]}
            stubs = {
                "systemctl": "exit 1",
                "orb-deploy": f'echo "$@" >> {root}/asked',
                "curl": f"cat >> {root}/headers\n" + (
                    f"""case "$*" in
  *workflows/ci.yml/runs*) echo '{json.dumps(runs) if github else "<html>"}' ;;
  *compare*) echo '{json.dumps({"status": compare})}' ;;
  *3000*) echo '{json.dumps({"build": live})}' ;;
esac"""),
            }
            for name, body in stubs.items():
                (root / name).write_text(f"#!/bin/sh\n{body}\n")
                (root / name).chmod(0o755)
            (root / "token").write_text("sekret\n")
            (root / "asked").unlink(missing_ok=True)
            env = {**os.environ, "PATH": f"{root}:{os.environ['PATH']}", "ORB_RELEASE_TOKEN_FILE": str(root / "token"),
                   "ORB_DEPLOY_LAG_FILE": str(root / "state/lag.json")}
            env.pop("ORB_ROADMAP_MASTER", None)
            result = subprocess.run(["bash", "-c", script], env=env, capture_output=True, text=True, stdin=subprocess.DEVNULL)
            self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
            self.assertNotIn("sekret", result.stdout + result.stderr)
            return (root / "asked").read_text().split() if (root / "asked").exists() else []

        with tempfile.TemporaryDirectory() as directory:
            root = Path(directory)
            lag_file = root / "state/lag.json"

            def lag():
                return json.loads(lag_file.read_text())

            self.assertEqual(hourly(root, SHA, new), ["--detach", new])
            self.assertIn("Authorization: Bearer sekret", (root / "headers").read_text())
            first = lag()
            self.assertEqual((first["prod"], first["green"], first["behind_since"]), (SHA, new, first["checked"]))
            lag_file.write_text(json.dumps({**first, "checked": 5, "behind_since": 5}))
            hourly(root, SHA, newer)
            self.assertEqual(lag()["behind_since"], 5, "another merge does not reset the clock")
            self.assertEqual(hourly(root, SHA, newer, github=False), [])
            hourly(root, SHA, newer, compare="diverged")
            self.assertEqual(lag()["behind_since"], 5, "an unanswered question changes nothing")
            hourly(root, other, newer)
            self.assertGreater(lag()["behind_since"], 5, "a deploy that got through restarts it")
            self.assertEqual(hourly(root, newer, newer), [])
            self.assertIsNone(lag()["behind_since"])

    def test_health_gate_requires_exact_build_not_only_healthy_status(self):
        import os
        import tempfile
        script = (Path(__file__).parent / "ops/orb-deploy").read_text()
        function = script[script.index("healthy() {"):script.index("\nset_build()")]
        # Exercise the actual shell health gate, with a fake curl and no delay.
        with tempfile.TemporaryDirectory() as directory:
            root = Path(directory)
            for name, body in {"curl": '#!/bin/sh\nprintf "%s" "$SYNTHETIC_HEALTH"\n',
                               "sleep": "#!/bin/sh\nexit 0\n"}.items():
                path = root / name
                path.write_text(body)
                path.chmod(0o755)
            env = {**os.environ, "PATH": directory + os.pathsep + os.environ["PATH"]}
            for health, expected in [('{"status":"ok","build":"' + SHA + '"}', 0),
                                     ('{"status":"ok","build":"old"}', 1),
                                     ('{"status":"ok"}', 1), ('not json', 1),
                                     ('{"status":"failed","build":"' + SHA + '"}', 1)]:
                with self.subTest(health=health):
                    result = subprocess.run(["bash", "-c", function + '\nhealthy 3002 1 "$1"', "test", SHA],
                                            env={**env, "SYNTHETIC_HEALTH": health}, capture_output=True)
                    self.assertEqual(result.returncode, expected)

    def test_missing_node_binary_fails_before_install_or_systemctl(self):
        import tempfile
        with tempfile.TemporaryDirectory() as temp:
            result = self._run_staged_deploy(Path(temp), include_node_binary=False)
            self.assertNotEqual(result.returncode, 0)
            self.assertIn("required built binary missing or empty", result.stdout)
            self.assertNotIn("+ install ", result.stderr)
            self.assertNotIn("+ systemctl ", result.stderr)

    def test_empty_node_binary_fails_before_install_or_systemctl(self):
        import tempfile
        with tempfile.TemporaryDirectory() as temp:
            result = self._run_staged_deploy(Path(temp), node_binary_content="")
            self.assertNotEqual(result.returncode, 0)
            self.assertIn("required built binary missing or empty", result.stdout)
            self.assertNotIn("+ install ", result.stderr)
            self.assertNotIn("+ systemctl ", result.stderr)

    def test_plain_deploy_installs_node_and_logs_full_matching_hash(self):
        import re
        import tempfile
        with tempfile.TemporaryDirectory() as temp:
            root = Path(temp)
            content = "node-build-for-r25\n"
            self._seed_existing_targets(root)
            result = self._run_staged_deploy(root, node_binary_content=content)
            self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
            expected_hash = hashlib.sha256(content.encode()).hexdigest()
            self.assertEqual((root / "usr/local/lib/orb/guest/sandboxed-node").read_text(), content)
            match = re.search(r"sandboxed-node guest sha256 served=([0-9a-f]+) built=([0-9a-f]+) commit=", result.stdout)
            self.assertIsNotNone(match, result.stdout)
            self.assertEqual(match.groups(), (expected_hash, expected_hash))

    def test_plain_deploy_does_not_change_fleet_node_binary(self):
        import tempfile
        with tempfile.TemporaryDirectory() as temp:
            root = Path(temp)
            self._seed_existing_targets(root)
            old = (root / "usr/local/bin/sandboxed-node").read_text()
            result = self._run_staged_deploy(root, dev_only=False)
            self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
            self.assertEqual((root / "usr/local/bin/sandboxed-node").read_text(), old)

    def test_dev_only_does_not_change_guest_node_binary(self):
        import tempfile
        with tempfile.TemporaryDirectory() as temp:
            root = Path(temp)
            self._seed_existing_targets(root)
            guest = root / "usr/local/lib/orb/guest/sandboxed-node"
            guest.parent.mkdir(parents=True, exist_ok=True)
            guest.write_text("old-guest\n")
            result = self._run_staged_deploy(root, dev_only=True)
            self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
            self.assertEqual(guest.read_text(), "old-guest\n")
            self.assertEqual((root / "usr/local/lib/orb/orb-node-provision.sh").read_text(), "old-provision\n")

    def test_bootstrap_readers_keep_compatible_pair_through_promotion(self):
        import tempfile
        for rollout in (False, True):
            with self.subTest(rollout=rollout), tempfile.TemporaryDirectory() as temp:
                root = Path(temp)
                self._seed_existing_targets(root)
                lib = root / "usr/local/lib/orb"
                guest = lib / "guest/sandboxed-node"
                guest.parent.mkdir(exist_ok=True)
                guest.write_text("old-guest\n")
                result = self._run_staged_deploy(root, rollout_nodes=rollout)
                self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
                # Guests can request a script at any time and fetch the binary later.
                # Old scripts also work with the new node. The reverse fails at --codex-probe.
                self.assertEqual((root / "bootstrap-reads").read_text().splitlines(), [
                    "orb-core-dev old-provision old-guest",
                    "orb-core old-provision new-sandboxed-node",
                ])
                self.assertEqual((lib / "orb-node-provision.sh").read_text(), "new-provision\n")
                self.assertEqual(guest.read_text(), "new-sandboxed-node\n")

    def test_failed_fleet_upgrade_never_exposes_new_provisioner(self):
        import tempfile
        with tempfile.TemporaryDirectory() as temp:
            root = Path(temp)
            self._seed_existing_targets(root)
            (root / "usr/local/bin/orb-core-dev").write_text("old-dev\n")
            lib = root / "usr/local/lib/orb"
            guest = lib / "guest/sandboxed-node"
            guest.parent.mkdir(exist_ok=True)
            guest.write_text("old-guest\n")
            program = f"""from pathlib import Path
lib = Path({str(lib)!r})
(lib / 'during-rollout').write_bytes((lib / 'orb-node-provision.sh').read_bytes())
raise SystemExit(45)
"""
            result = self._run_staged_deploy(root, rollout_nodes=True, rollout_program=program)
            self.assertEqual(result.returncode, 45, result.stdout + result.stderr)
            self.assertFalse((lib / "orb-node-provision.sh.new").exists())
            self.assertEqual((lib / "during-rollout").read_text(), "old-provision\n")
            self.assertEqual((lib / "orb-node-provision.sh").read_text(), "old-provision\n")
            self.assertEqual(guest.read_text(), "old-guest\n")

    def test_failed_provisioner_publish_rolls_back_first_install_and_upgrade(self):
        import tempfile
        for rollout in (False, True):
            for existing in (False, True):
                with self.subTest(rollout=rollout, existing=existing), tempfile.TemporaryDirectory() as temp:
                    root = Path(temp)
                    self._seed_existing_targets(root)
                    (root / "usr/local/bin/orb-core-dev").write_text("old-dev\n")
                    lib = root / "usr/local/lib/orb"
                    script = lib / "orb-node-provision.sh"
                    guest = lib / "guest/sandboxed-node"
                    if existing:
                        guest.parent.mkdir(exist_ok=True)
                        guest.write_text("old-guest\n")
                    else:
                        script.unlink()
                    result = self._run_staged_deploy(root, rollout_nodes=rollout, fail_publish=True)
                    self.assertEqual(result.returncode, 46, result.stdout + result.stderr)
                    self.assertEqual((root / "orb-core.running").read_text(), "old-orb-core\n")
                    self.assertFalse((lib / "orb-node-provision.sh.new").exists())
                    if rollout:
                        self.assertIn("verify remote node versions", result.stdout + result.stderr)
                    if existing:
                        self.assertEqual(script.read_text(), "old-provision\n")
                        self.assertEqual(guest.read_text(), "old-guest\n")
                    else:
                        self.assertFalse(script.exists())
                        self.assertFalse(guest.exists())

    def test_prod_unhealthy_restores_previous_guest_node_binary(self):
        import tempfile
        with tempfile.TemporaryDirectory() as temp:
            root = Path(temp)
            self._seed_existing_targets(root)
            guest = root / "usr/local/lib/orb/guest/sandboxed-node"
            guest.parent.mkdir(parents=True, exist_ok=True)
            guest.write_text("old-guest\n")
            result = self._run_staged_deploy(root, prod_ok=False)
            self.assertNotEqual(result.returncode, 0)
            self.assertEqual(guest.read_text(), "old-guest\n")

    def test_plain_post_install_failure_restores_core_and_guest_state(self):
        import tempfile
        with tempfile.TemporaryDirectory() as temp:
            root = Path(temp)
            self._seed_existing_targets(root)
            guest = root / "usr/local/lib/orb/guest/sandboxed-node"
            guest.parent.mkdir(parents=True, exist_ok=True)
            guest.write_text("old-guest\n")
            result = self._run_staged_deploy(root, fail_command="restart sandboxed-sh-prod")
            self.assertNotEqual(result.returncode, 0, result.stdout + result.stderr)
            self.assertEqual((root / "usr/local/bin/orb-core").read_text(), "old-orb-core\n")
            self.assertEqual(guest.read_text(), "old-guest\n")
            self.assertEqual((root / "usr/local/lib/orb/orb-node-provision.sh").read_text(), "old-provision\n")

    def test_plain_rollback_failure_is_propagated(self):
        import tempfile
        with tempfile.TemporaryDirectory() as temp:
            root = Path(temp)
            self._seed_existing_targets(root)
            guest = root / "usr/local/lib/orb/guest/sandboxed-node"
            guest.parent.mkdir(parents=True, exist_ok=True)
            guest.write_text("old-guest\n")
            result = self._run_staged_deploy(
                root, fail_command="restart sandboxed-sh-prod", fail_restore=True
            )
            self.assertEqual(result.returncode, 1, result.stdout + result.stderr)
            self.assertIn("ROLLBACK FAILED", result.stdout)

    def _run_staged_deploy(
        self,
        root: Path,
        dev_ok: bool = True,
        prod_ok: bool = True,
        dev_only: bool = False,
        rollout_nodes: bool = False,
        fail_command: str = "",
        fail_restore: bool = False,
        fail_publish: bool = False,
        script_text=None,
        rollout_program=None,
        node_binary_content="new-sandboxed-node\n",
        include_node_binary=True,
        ci_release=False,
        ci_archs=("x86_64", "aarch64"),
        ci_exit=None,
        fail_install="",
        unset_home=False,
    ):
        # `ci_release` publishes a CI build and `ci_exit` makes its lookup fail with that code.
        # Otherwise the operator asked for a build on this host.
        import os
        script = script_text or (Path(__file__).parent / "ops/orb-deploy").read_text()
        for prefix in ("/usr/local", "/etc/systemd", "/run/lock"):
            script = script.replace(prefix, str(root) + prefix)
        fake_script = root / "orb-deploy-test"
        fake_script.write_text(script)
        fake_script.chmod(0o755)

        tree = root / "tree"
        (tree / "lean/OrbCore/.lake/build/bin").mkdir(parents=True, exist_ok=True)
        (tree / "lean/OrbNode/.lake/build/bin").mkdir(parents=True, exist_ok=True)
        (tree / "lean/OrbBin/.lake/build/bin").mkdir(parents=True, exist_ok=True)
        (tree / "catalog/snapshots").mkdir(parents=True, exist_ok=True)
        (tree / "scripts/ops").mkdir(parents=True, exist_ok=True)
        (root / "usr/local/bin").mkdir(parents=True, exist_ok=True)
        (root / "usr/local/lib/orb/guest").mkdir(parents=True, exist_ok=True)
        (tree / "catalog/providers.json").write_text("{}\n")
        (tree / "scripts/rolling_upgrade_nodes.py").write_text(
            rollout_program or "import sys, json\nprint(json.dumps({'rollout_argv': sys.argv[1:]}))\n"
        )
        release_names = ["orb-core", "orb-core-test", "orb-spec-runner", "sandboxed-node",
                         "orb-node-test", "sandboxed-mcp", "orb-privd"]
        (tree / "scripts/orb_release.py").write_text(
            "import json, os, sys\n"
            f"if sys.argv[1] != 'fetch' or not {ci_release!r}:\n"
            f"    sys.exit({ci_exit or 1})\n"
            "arch = sys.argv[sys.argv.index('--arch') + 1] if '--arch' in sys.argv else 'x86_64'\n"
            f"if arch not in {ci_archs!r}:\n"
            "    sys.exit(1)\n"
            "dest = sys.argv[sys.argv.index('--dest') + 1]\n"
            "os.makedirs(dest, exist_ok=True)\n"
            f"for name in {release_names!r}:\n"
            "    path = os.path.join(dest, name)\n"
            "    with open(path, 'w') as f:\n"
            "        f.write('#!/bin/sh\\necho ci-' + name + '-' + arch + '\\n')\n"
            "    os.chmod(path, 0o755)\n"
            "print(json.dumps({'commit': 'c' * 40, 'source_run': 'https://example.invalid/run'}))\n"
        )
        lake_log = root / "lake-invocations.log"
        build_bins_stub = tree / "scripts/build_orb_bins.sh"
        # Like build_orb_bins.sh, the stub needs HOME under `set -u` (systemd-run sets none).
        build_bins_stub.write_text(f'#!/bin/sh\nset -u\n: "$HOME"\necho "$PWD:$*:HOME=$HOME" >> "{lake_log}"\necho built\n')
        build_bins_stub.chmod(0o755)
        for rel, content in {
            "lean/OrbCore/.lake/build/bin/orb-core": "new-orb-core\n",
            "lean/OrbCore/.lake/build/bin/orb-core-test": "#!/bin/sh\necho ok\n",
            "lean/OrbNode/.lake/build/bin/sandboxed-node": node_binary_content,
            "lean/OrbNode/.lake/build/bin/orb-node-test": "#!/bin/sh\necho ok\n",
            "lean/OrbBin/.lake/build/bin/sandboxed-mcp": "new-sandboxed-mcp\n",
            "lean/OrbBin/.lake/build/bin/orb-privd": "new-orb-privd\n",
            "scripts/orb-node-provision.sh": "new-provision\n",
            "scripts/ops/orb-monitor": "new-orb-monitor\n",
            "scripts/ops/orb-sidecar-guard": "new-orb-sidecar-guard\n",
            "scripts/ops/orb-dev-autodeploy": "new-orb-dev-autodeploy\n",
            "scripts/ops/orb-deploy-canary": "new-orb-deploy-canary\n",
            "scripts/ops/devapi": "new-devapi\n",
            "scripts/ops/orb-env": "new-orb-env\n",
            "scripts/ops/orb-deploy": "new-orb-deploy\n",
            "scripts/ops/orb-auto-deploy": "new-orb-auto-deploy\n",
            "scripts/ops/env-migration.json": '{"new": true}\n',
        }.items():
            if rel.endswith("/sandboxed-node") and not include_node_binary:
                continue
            target = tree / rel
            target.write_text(content)
            if "test" in rel:
                target.chmod(0o755)

        bin_dir = root / "fake-bin"
        bin_dir.mkdir(exist_ok=True)
        (root / "run/lock").mkdir(parents=True, exist_ok=True)
        lake_log = root / "lake-invocations.log"
        dev_health = f'{{"status":"ok","build":"{SHA}"}}' if dev_ok else '{"status":"failed"}'
        prod_health = f'{{"status":"ok","build":"{SHA}"}}' if prod_ok else '{"status":"failed"}'
        stubs = {
            "pgrep": "#!/bin/sh\nexit 1\n",
            "git": f'#!/bin/sh\nif [ "$1" = "rev-parse" ]; then echo "{SHA}"; fi\nexit 0\n',
            "lake": f'#!/bin/sh\necho "$PWD:$*" >> "{lake_log}"\necho built\n',
            "systemctl": "#!/bin/sh\nexit 0\n",
            "sleep": "#!/bin/sh\nexit 0\n",
            "ldd": "#!/bin/sh\nexit 0\n",
            "date": '#!/bin/sh\necho "20261115T120000Z"\n',
            "curl": (
                "#!/bin/sh\n"
                'case "$*" in\n'
                f'  *127.0.0.1:3002*) printf "%s" \'{dev_health}\' ;;\n'
                f'  *127.0.0.1:3000*) printf "%s" \'{prod_health}\' ;;\n'
                "  *) exit 1 ;;\n"
                "esac\n"
            ),
        }
        if fail_publish:
            # Inject a failure immediately after the final rename. Rollback
            # commands must still run normally and remove first-install files.
            stubs["mv"] = (
                "#!/bin/sh\n"
                f'{shutil.which("mv")} "$@" || exit $?\n'
                'case "$1" in */orb-node-provision.sh.new) exit 46 ;; esac\n'
            )
        if fail_restore:
            real_cp = shutil.which("cp") or "/bin/cp"
            stubs["cp"] = (
                "#!/bin/sh\n"
                "case \"$3\" in\n"
                "  *.restoring) exit 73 ;;\n"
                f"  *) exec {real_cp} \"$@\" ;;\n"
                "esac\n"
            )
        for name, body in stubs.items():
            p = bin_dir / name
            p.write_text(body)
            p.chmod(0o755)

        # Fail once, then allow rollback commands to run. Record the binary
        # selected by each service restart, rather than just its invocation.
        systemctl = bin_dir / "systemctl"
        systemctl.write_text(
            '#!/usr/bin/env bash\n'
            f'root={str(root)!r}\n'
            'if [[ "$*" == "restart sandboxed-sh-dev" ]]; then bin=orb-core-dev; '
            'elif [[ "$*" == "restart sandboxed-sh-prod" ]]; then bin=orb-core; else exit 0; fi\n'
            'lib="$root/usr/local/lib/orb"\n'
            'if [[ -f "$lib/guest/sandboxed-node" && -f "$lib/orb-node-provision.sh" ]]; then\n'
            '  echo "$bin $(<"$lib/orb-node-provision.sh") $(<"$lib/guest/sandboxed-node")" >> "$root/bootstrap-reads"\n'
            'fi\n'
            'if [[ "$*" == "$FAIL_COMMAND" && ! -f "$root/failed" ]]; then '
            'touch "$root/failed"; echo stopped > "$root/$bin.running"; exit 42; fi\n'
            'cp "$root/usr/local/bin/$bin" "$root/$bin.running"\n'
        )
        systemctl.chmod(0o755)

        env = {
            **os.environ,
            "ORB_DEPLOY_TREE": str(tree),
            "ORB_DEPLOY_LOG": str(root / "deploy.log"),
            "ORB_DEPLOY_CANARY": "skip",
            "ORB_DEPLOY_FAULT_ENV": str(root / "fault-upstream.env"),
            "ORB_DEPLOY_SKIP_AARCH64": "1",
            "ORB_DEPLOY_RELEASES": str(root / "releases"),
            "PATH": str(bin_dir) + os.pathsep + os.environ["PATH"],
            "FAIL_COMMAND": fail_command,
        }
        env.pop("ORB_DEPLOY_BUILD", None)
        if not ci_release and ci_exit is None:
            env["ORB_DEPLOY_BUILD"] = "1"
        if fail_install:
            real_install = shutil.which("install") or "/usr/bin/install"
            stub = bin_dir / "install"
            stub.write_text(f'#!/bin/sh\nfor last in "$@"; do :; done\ncase "$last" in {fail_install}) exit 47 ;; esac\n'
                            f'exec {real_install} "$@"\n')
            stub.chmod(0o755)
        if unset_home:
            env.pop("HOME", None)
        if dev_only:
            args = [SHA, "--dev-only"]
        elif rollout_nodes:
            args = [SHA, "--rollout-nodes"]
        else:
            args = [SHA]
        return subprocess.run(["bash", "-x", str(fake_script), *args], env=env, capture_output=True, text=True)

    def test_rollout_inherits_real_lock_without_self_contention(self):
        import tempfile
        with tempfile.TemporaryDirectory() as temp:
            root = Path(temp)
            self._seed_existing_targets(root)
            module = str(Path(__file__).parent.resolve())
            program = f'''import os, sys
sys.path.insert(0, {module!r})
import rolling_upgrade_nodes as r
from unittest.mock import patch
class Api:
    def list_nodes(self): return []
class Ops:
    def recover_remote(self, node): return {{'healthy': False}}
with patch.object(r, 'discover_local_core_auth', return_value=('http://fake', 'fake')), patch.object(r, 'HttpCoreApi', return_value=Api()), patch.object(r, 'SshNodeOps', return_value=Ops()):
    sys.exit(r.main(['--recover-node', 'fake', '--lock-file', {str(root / 'run/lock/orb-deploy.lock')!r}]))
'''
            result = self._run_staged_deploy(root, rollout_nodes=True, rollout_program=program)
            self.assertEqual(result.returncode, 0, result.stdout + result.stderr)

    def test_ci_release_is_installed_without_building_or_self_testing(self):
        import tempfile
        with tempfile.TemporaryDirectory() as temp:
            root = Path(temp)
            self._seed_existing_targets(root)
            result = self._run_staged_deploy(root, ci_release=True)
            self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
            self.assertFalse((root / "lake-invocations.log").exists(), "CI release must not trigger a build")
            self.assertNotIn("self-test", (root / "deploy.log").read_text())
            for installed in ("usr/local/bin/orb-core", "usr/local/bin/orb-core-dev",
                              "usr/local/lib/orb/guest/sandboxed-node"):
                self.assertIn("echo ci-", (root / installed).read_text(), installed)
            # Each deploy installs the tree's orb-deploy for the next run.
            self.assertEqual((root / "usr/local/sbin/orb-deploy").read_text(), "new-orb-deploy\n")

    def test_a_requested_local_build_is_self_tested(self):
        import tempfile
        with tempfile.TemporaryDirectory() as temp:
            root = Path(temp)
            self._seed_existing_targets(root)
            result = self._run_staged_deploy(root)
            self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
            self.assertTrue((root / "lake-invocations.log").exists())
            self.assertIn("self-test", (root / "deploy.log").read_text())
            self.assertEqual((root / "usr/local/bin/orb-core").read_text(), "new-orb-core\n")

    def test_without_a_ci_build_nothing_changes_and_only_a_bad_one_is_a_failed_attempt(self):
        import tempfile
        for ci_exit, code, attempted in ((75, 75, False), (1, 1, True), (3, 1, True)):
            with self.subTest(ci_exit=ci_exit), tempfile.TemporaryDirectory() as temp:
                root = Path(temp)
                targets = self._seed_existing_targets(root)
                result = self._run_staged_deploy(root, ci_exit=ci_exit)
                self.assertEqual(result.returncode, code, result.stdout + result.stderr)
                self.assertFalse((root / "lake-invocations.log").exists(), "it must never compile unasked")
                for rel, (content, _) in targets.items():
                    self.assertEqual((root / rel).read_text(), content, rel)
                self.assertEqual(list(root.glob("*.running")), [], "no service was restarted")
                log = (root / "deploy.log").read_text()
                self.assertEqual(f"] deploy {SHA} (dev only=0)" in log, attempted, log)
                self.assertEqual("waiting for a CI build" in log, not attempted, log)

    def test_a_failed_install_never_starts_the_old_binary_as_the_new_build(self):
        import tempfile
        with tempfile.TemporaryDirectory() as temp:
            root = Path(temp)
            self._seed_existing_targets(root)
            result = self._run_staged_deploy(root, ci_release=True, fail_install="*/usr/local/bin/orb-core.new")
            self.assertNotEqual(result.returncode, 0)
            self.assertNotIn("prod healthy on", (root / "deploy.log").read_text())
            conf = (root / "etc/systemd/system/sandboxed-sh-prod.service.d/30-build.conf").read_text()
            self.assertNotIn(f"ORB_BUILD_SHA={SHA}", conf)

    def test_only_production_replaces_the_hourly_scheduler(self):
        import tempfile
        for dev_only, prod_ok, expected in ((True, True, "old\n"), (False, True, "new-orb-auto-deploy\n"),
                                            (False, False, "old\n")):
            with self.subTest(dev_only=dev_only, prod_ok=prod_ok), tempfile.TemporaryDirectory() as temp:
                root = Path(temp)
                self._seed_existing_targets(root)
                scheduler = root / "usr/local/sbin/orb-auto-deploy"
                scheduler.write_text("old\n")
                self._run_staged_deploy(root, ci_release=True, dev_only=dev_only, prod_ok=prod_ok)
                self.assertEqual(scheduler.read_text(), expected)

    def test_local_build_runs_without_home_as_under_systemd_run(self):
        import tempfile
        with tempfile.TemporaryDirectory() as temp:
            root = Path(temp)
            self._seed_existing_targets(root)
            result = self._run_staged_deploy(root, unset_home=True)
            self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
            self.assertIn("HOME=/root", (root / "lake-invocations.log").read_text())
            self.assertNotIn("cache-pull", result.stderr)

    def test_deploy_offers_the_aarch64_worker_only_once_prod_is_healthy(self):
        import tempfile
        both, x86 = ("x86_64", "aarch64"), ("x86_64",)
        for ci_archs, prod_ok in ((both, True), (both, False), (x86, True)):
            with self.subTest(ci_archs=ci_archs, prod_ok=prod_ok), tempfile.TemporaryDirectory() as temp:
                root = Path(temp)
                self._seed_existing_targets(root)
                served = root / "usr/local/lib/orb/guest/aarch64/sandboxed-node"
                served.parent.mkdir(parents=True)
                served.write_text("november\n")
                result = self._run_staged_deploy(root, ci_release=True, ci_archs=ci_archs, prod_ok=prod_ok)
                output = result.stdout + result.stderr
                self.assertEqual(result.returncode == 0, prod_ok, output)
                if ci_archs == both and prod_ok:
                    self.assertIn("ci-sandboxed-node-aarch64", served.read_text())
                    self.assertIn("ci-orb-privd-aarch64", (served.parent / "orb-privd").read_text())
                    self.assertIn("aarch64 worker sha256=", output)
                else:
                    self.assertEqual(served.read_text(), "november\n")
                if ci_archs == x86:
                    self.assertIn("WARNING: no aarch64 worker for this tree", output)

    def test_plain_deploy_executed_commands_match_master(self):
        import tempfile
        import re
        baseline = subprocess.run(["git", "show", "HEAD^:scripts/ops/orb-deploy"], capture_output=True, text=True)
        if baseline.returncode:
            self.skipTest("parity requires HEAD^; run in a full checkout")
        # Every script but the hourly scheduler, which used to be hand-installed.
        without_scheduler = [re.sub(r"\n\[\[ \$DEV_ONLY == 1 \]\] \|\| OPS_TARGETS\+=.*", "", script) for script in (
            baseline.stdout, (Path(__file__).parent / "ops/orb-deploy").read_text())]
        traces = []
        for version in without_scheduler:
            with tempfile.TemporaryDirectory() as temp:
                root = Path(temp)
                self._seed_existing_targets(root)
                result = self._run_staged_deploy(root, script_text=version)
                self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
                # Only actual external commands; shell flag parsing and tests
                # differ because the PR adds opt-in modes.
                commands = []
                # orb-deploy redirects stderr to stdout through tee after locking.
                for line in result.stderr.splitlines() + result.stdout.splitlines():
                    if not line.startswith("+"):
                        continue
                    line = re.sub(r'^\++ ', '', line).replace(temp, '<ROOT>')
                    if re.match(r'^(git |lake |install |cp |mv |rm |systemctl |curl |python3 |flock |mkdir |ls |tail |xargs |sha256sum )', line):
                        # Added by build-once: the CI release probe and a private self-test HOME.
                        if re.search(r"orb_release\.py|orb-selftest-home|git rev-parse \S+\^\{tree\}", line):
                            continue
                        # Added by the deploy canaries: dev's fault-upstream key file.
                        if "fault-upstream" in line:
                            continue
                        commands.append(line)
                # Bash traces the members of each cleanup pipeline in
                # arbitrary order. Normalize only within the same three
                # commands, keeping the order of the cleanup targets.
                i = 0
                while i < len(commands):
                    pair = sorted(commands[i:i + 2])
                    triple = sorted(commands[i:i + 3])
                    if (len(pair) == 2 and pair[0].startswith("curl -fsS -m 3 ")
                            and pair[1].startswith("python3 -c ")):
                        commands[i:i + 2] = pair
                        i += 2
                    elif (len(triple) == 3 and triple[0].startswith("ls -1")
                          and triple[1] == "tail -n +6" and triple[2].startswith("xargs -r rm ")):
                        commands[i:i + 3] = triple
                        i += 3
                    else:
                        i += 1
                self.assertIn("systemctl restart sandboxed-sh-dev", commands)
                health = "curl -fsS -m 3 http://127.0.0.1:3000/api/health"
                self.assertIn(health, commands)
                # The only intended reordering moves this exact pair past
                # production health. Bind both arguments and their adjacency.
                dst = "<ROOT>/usr/local/lib/orb/orb-node-provision.sh"
                publish = [f"install -m 644 <ROOT>/tree/scripts/orb-node-provision.sh {dst}.new",
                           f"mv {dst}.new {dst}"]
                pos = commands.index(publish[0])
                self.assertEqual(commands[pos:pos + 2], publish)
                if version is without_scheduler[1]:
                    self.assertGreater(pos, max(j for j, c in enumerate(commands) if c == health))
                del commands[pos:pos + 2]
                traces.append(commands)
        baseline_trace, current_trace = traces
        self.assertEqual(
            [line.replace("/bin/orb-node", "/bin/sandboxed-node") for line in baseline_trace
             if "required built binary" not in line],
            [line for line in current_trace
             if "required built binary" not in line and "sandboxed-node sha256" not in line],
        )

    def _seed_existing_targets(self, root: Path):
        targets = {
            "usr/local/bin/orb-core": ("old-orb-core\n", 0o755),
            "usr/local/bin/sandboxed-node": ("old-orb-node\n", 0o755),
            "usr/local/bin/sandboxed-mcp": ("old-sandboxed-mcp\n", 0o755),
            "usr/local/sbin/orb-privd": ("old-orb-privd\n", 0o755),
            "usr/local/lib/orb/orb-node-provision.sh": ("old-provision\n", 0o644),
            "usr/local/sbin/orb-monitor": ("old-orb-monitor\n", 0o755),
            "usr/local/sbin/orb-sidecar-guard": ("old-orb-sidecar-guard\n", 0o755),
            "usr/local/sbin/orb-dev-autodeploy": ("old-orb-dev-autodeploy\n", 0o755),
            "usr/local/sbin/orb-deploy-canary": ("old-orb-deploy-canary\n", 0o755),
            "usr/local/sbin/devapi": ("old-devapi\n", 0o700),
            "usr/local/libexec/orb-env": ("old-orb-env\n", 0o755),
            "usr/local/libexec/env-migration.json": ('{"old": true}\n', 0o644),
        }
        for rel, (content, mode) in targets.items():
            p = root / rel
            p.parent.mkdir(parents=True, exist_ok=True)
            p.write_text(content)
            p.chmod(mode)
        return targets

    def test_rollout_failure_restores_selected_release_and_running_services(self):
        import tempfile
        for failure in ("restart sandboxed-sh-dev", "restart sandboxed-sh-prod"):
            for directory_pointer in (False, True):
                with self.subTest(failure=failure, directory=directory_pointer), tempfile.TemporaryDirectory() as temp:
                    root = Path(temp)
                    targets = self._seed_existing_targets(root)
                    (root / "usr/local/bin/orb-core-dev").write_text("old-dev\n")
                    base = root / f"usr/local/share/orb/releases/{SHA}"
                    old = base / ("bin" if directory_pointer else "bin.old")
                    old.mkdir(parents=True)
                    (old / "sandboxed-node").write_text("old-release\n")
                    if not directory_pointer:
                        (base / "bin").symlink_to("bin.old")
                    result = self._run_staged_deploy(root, rollout_nodes=True, fail_command=failure)
                    self.assertNotEqual(result.returncode, 0, result.stdout + result.stderr)
                    self.assertEqual((base / "bin/sandboxed-node").read_text(), "old-release\n")
                    self.assertEqual((root / "orb-core-dev.running").read_text(), "old-dev\n")
                    if failure.endswith("prod"):
                        self.assertEqual((root / "orb-core.running").read_text(), "old-orb-core\n")
                    for rel, (content, _) in targets.items():
                        self.assertEqual((root / rel).read_text(), content, rel)

    def test_deploy_stages_ops_scripts_with_modes_backups_and_pruning(self):
        import os
        import stat
        import tempfile
        with tempfile.TemporaryDirectory() as directory:
            root = Path(directory)
            targets = self._seed_existing_targets(root)
            for rel in targets:
                p = root / rel
                for idx in range(6):
                    b = Path(f"{p}.pre-deploy-20261110T00000{idx}Z")
                    b.write_text(f"old-{idx}\n")
                    ts = 1_700_000_000 + idx * 60
                    os.utime(b, (ts, ts))

            res = self._run_staged_deploy(root, dev_ok=True, prod_ok=True)
            self.assertEqual(res.returncode, 0, res.stdout + res.stderr)

            expected = {
                "usr/local/lib/orb/guest/sandboxed-node": ("new-sandboxed-node\n", None, 0o755),
                "usr/local/lib/orb/orb-node-provision.sh": ("new-provision\n", "old-provision\n", 0o644),
                "usr/local/sbin/orb-monitor": ("new-orb-monitor\n", "old-orb-monitor\n", 0o755),
                "usr/local/sbin/orb-sidecar-guard": ("new-orb-sidecar-guard\n", "old-orb-sidecar-guard\n", 0o755),
                "usr/local/sbin/orb-dev-autodeploy": ("new-orb-dev-autodeploy\n", "old-orb-dev-autodeploy\n", 0o755),
                "usr/local/sbin/orb-deploy-canary": ("new-orb-deploy-canary\n", "old-orb-deploy-canary\n", 0o755),
                "usr/local/sbin/devapi": ("new-devapi\n", "old-devapi\n", 0o755),
                "usr/local/libexec/orb-env": ("new-orb-env\n", "old-orb-env\n", 0o755),
                "usr/local/libexec/env-migration.json": ('{"new": true}\n', '{"old": true}\n', 0o644),
            }
            for rel, (new_text, old_text, mode) in expected.items():
                staged = root / rel
                self.assertEqual(staged.read_text(), new_text)
                self.assertEqual(stat.S_IMODE(staged.stat().st_mode), mode)
                backup = Path(f"{staged}.pre-deploy-20261115T120000Z")
                if old_text is not None:
                    self.assertTrue(backup.is_file(), f"missing backup {backup}")
                    self.assertEqual(backup.read_text(), old_text)
                else:
                    self.assertFalse(backup.exists(), f"unexpected backup {backup}")
                backups = list(staged.parent.glob(f"{staged.name}.pre-deploy-*"))
                expected_backup_count = 5 if old_text is not None else 0
                self.assertEqual(len(backups), expected_backup_count,
                                 f"expected {expected_backup_count} pruned backups for {rel}, got {backups}")

    def test_plain_deploy_does_not_build_or_stage_node_rollout_artifacts_while_rollout_nodes_does(self):
        import tempfile
        with tempfile.TemporaryDirectory() as directory:
            root = Path(directory)
            self._seed_existing_targets(root)
            res = self._run_staged_deploy(root, dev_ok=True, prod_ok=True, rollout_nodes=False)
            self.assertEqual(res.returncode, 0, res.stdout + res.stderr)
            lake_invocations = (root / "lake-invocations.log").read_text()
            self.assertNotIn("--only sandboxed-mcp", lake_invocations)
            self.assertNotIn("--only orb-privd", lake_invocations)
            self.assertEqual((root / "usr/local/bin/sandboxed-mcp").read_text(), "old-sandboxed-mcp\n")
            self.assertEqual((root / "usr/local/sbin/orb-privd").read_text(), "old-orb-privd\n")
            rel_bin = root / f"usr/local/share/orb/releases/{SHA}/bin"
            self.assertFalse(rel_bin.exists())

        with tempfile.TemporaryDirectory() as directory:
            root = Path(directory)
            self._seed_existing_targets(root)
            res = self._run_staged_deploy(root, dev_ok=True, prod_ok=True, rollout_nodes=True)
            self.assertEqual(res.returncode, 0, res.stdout + res.stderr)
            lake_invocations = (root / "lake-invocations.log").read_text()
            self.assertIn("--only sandboxed-mcp", lake_invocations)
            self.assertIn("--only orb-privd", lake_invocations)
            self.assertEqual((root / "usr/local/bin/sandboxed-mcp").read_text(), "new-sandboxed-mcp\n")
            self.assertEqual((root / "usr/local/sbin/orb-privd").read_text(), "new-orb-privd\n")
            rel_bin = root / f"usr/local/share/orb/releases/{SHA}/bin"
            self.assertEqual((rel_bin / "sandboxed-node").read_text(), "new-sandboxed-node\n")
            self.assertEqual((rel_bin / "sandboxed-mcp").read_text(), "new-sandboxed-mcp\n")
            self.assertEqual((rel_bin / "orb-privd").read_text(), "new-orb-privd\n")

    def test_deploy_nodes_status_and_dry_run_invoke_rolling_upgrade_controller(self):
        import os
        import tempfile
        with tempfile.TemporaryDirectory() as directory:
            root = Path(directory)
            script = (Path(__file__).parent / "ops/orb-deploy").read_text()
            for prefix in ("/usr/local", "/etc/systemd", "/run/lock"):
                script = script.replace(prefix, str(root) + prefix)
            fake_script = root / "orb-deploy-test"
            fake_script.write_text(script)
            fake_script.chmod(0o755)

            tree = root / "tree"
            (tree / "scripts").mkdir(parents=True, exist_ok=True)
            (tree / "scripts/rolling_upgrade_nodes.py").write_text(
                "import sys, json\nprint(json.dumps({'argv': sys.argv[1:]}))\n"
            )
            rel_bin = root / f"usr/local/share/orb/releases/{SHA}/bin"
            rel_bin.mkdir(parents=True, exist_ok=True)
            for name in ("sandboxed-node", "sandboxed-mcp", "orb-privd"):
                (rel_bin / name).write_text(f"bin-{name}\n")

            env = {
                **os.environ,
                "ORB_DEPLOY_TREE": str(tree),
                "ORB_DEPLOY_BUILD": "1",  # no CI fixture here
                "ORB_DEPLOY_LOG": str(root / "deploy.log"),
                "ORB_DEPLOY_CANARY": "skip",
                "ORB_DEPLOY_FAULT_ENV": str(root / "fault-upstream.env"),
            }
            for flag, expected_mode in [("--nodes-status", "--status"), ("--nodes-dry-run", "--dry-run")]:
                res = subprocess.run(
                    ["bash", str(fake_script), SHA, flag],
                    env=env,
                    capture_output=True,
                    text=True,
                    check=True,
                )
                import json
                payload = json.loads(res.stdout.strip())
                self.assertIn(expected_mode, payload["argv"])
                self.assertIn("--expected-build-sha", payload["argv"])
                self.assertIn(SHA, payload["argv"])
                self.assertIn("--stage-from-dir", payload["argv"])
                self.assertIn(str(rel_bin), payload["argv"])

    def test_deploy_rolls_back_staged_ops_scripts_on_dev_or_prod_health_failure(self):
        import tempfile
        for dev_ok, prod_ok in [(False, True), (True, False)]:
            with self.subTest(dev_ok=dev_ok, prod_ok=prod_ok), tempfile.TemporaryDirectory() as directory:
                root = Path(directory)
                targets = self._seed_existing_targets(root)
                res = self._run_staged_deploy(root, dev_ok=dev_ok, prod_ok=prod_ok)
                self.assertEqual(res.returncode, 1)
                for rel, (old_text, _) in targets.items():
                    self.assertEqual((root / rel).read_text(), old_text, f"{rel} was not rolled back")

    def test_deploy_mid_install_failure_rolls_back_via_exit_trap_and_stages_release_dir_atomically(self):
        import os
        import tempfile
        with tempfile.TemporaryDirectory() as directory:
            root = Path(directory)
            targets = self._seed_existing_targets(root)
            script = (Path(__file__).parent / "ops/orb-deploy").read_text()
            for prefix in ("/usr/local", "/etc/systemd", "/run/lock"):
                script = script.replace(prefix, str(root) + prefix)
            fake_script = root / "orb-deploy-test"
            fake_script.write_text(script)
            fake_script.chmod(0o755)

            tree = root / "tree"
            (tree / "lean/OrbCore/.lake/build/bin").mkdir(parents=True, exist_ok=True)
            (tree / "lean/OrbNode/.lake/build/bin").mkdir(parents=True, exist_ok=True)
            (tree / "lean/OrbBin/.lake/build/bin").mkdir(parents=True, exist_ok=True)
            (tree / "catalog/snapshots").mkdir(parents=True, exist_ok=True)
            (tree / "scripts/ops").mkdir(parents=True, exist_ok=True)
            (tree / "catalog/providers.json").write_text("{}\n")
            lake_log = root / "lake-invocations.log"
            build_bins_stub = tree / "scripts/build_orb_bins.sh"
            build_bins_stub.write_text(f'#!/bin/sh\necho "$PWD:$*" >> "{lake_log}"\necho built\n')
            build_bins_stub.chmod(0o755)
            for rel, content in {
                "lean/OrbCore/.lake/build/bin/orb-core": "new-orb-core\n",
                "lean/OrbCore/.lake/build/bin/orb-core-test": "#!/bin/sh\necho ok\n",
                "lean/OrbNode/.lake/build/bin/sandboxed-node": "new-sandboxed-node\n",
                "lean/OrbNode/.lake/build/bin/orb-node-test": "#!/bin/sh\necho ok\n",
                "lean/OrbBin/.lake/build/bin/sandboxed-mcp": "new-sandboxed-mcp\n",
                "lean/OrbBin/.lake/build/bin/orb-privd": "new-orb-privd\n",
                "scripts/orb-node-provision.sh": "new-provision\n",
                "scripts/ops/orb-monitor": "new-orb-monitor\n",
                # Omit orb-sidecar-guard source so `install` fails mid-way after
                # sandboxed-node, sandboxed-mcp, orb-privd, and orb-monitor
                # have already been replaced.
                "scripts/ops/orb-dev-autodeploy": "new-orb-dev-autodeploy\n",
                "scripts/ops/orb-deploy-canary": "new-orb-deploy-canary\n",
                "scripts/ops/devapi": "new-devapi\n",
                "scripts/ops/orb-env": "new-orb-env\n",
            "scripts/ops/orb-deploy": "new-orb-deploy\n",
            "scripts/ops/orb-auto-deploy": "new-orb-auto-deploy\n",
                "scripts/ops/env-migration.json": '{"new": true}\n',
            }.items():
                target = tree / rel
                target.write_text(content)
                if "test" in rel:
                    target.chmod(0o755)

            bin_dir = root / "fake-bin"
            bin_dir.mkdir(exist_ok=True)
            (root / "run/lock").mkdir(parents=True, exist_ok=True)
            stubs = {
                "pgrep": "#!/bin/sh\nexit 1\n",
                "git": f'#!/bin/sh\nif [ "$1" = "rev-parse" ]; then echo "{SHA}"; fi\nexit 0\n',
                "lake": "#!/bin/sh\necho built\n",
                "systemctl": "#!/bin/sh\nexit 0\n",
                "sleep": "#!/bin/sh\nexit 0\n",
                "date": '#!/bin/sh\necho "20261115T120000Z"\n',
                "curl": f'#!/bin/sh\nprintf "%s" \'{{"status":"ok","build":"{SHA}"}}\'\n',
            }
            for name, body in stubs.items():
                p = bin_dir / name
                p.write_text(body)
                p.chmod(0o755)

            env = {
                **os.environ,
                "ORB_DEPLOY_TREE": str(tree),
                "ORB_DEPLOY_BUILD": "1",  # no CI fixture here
                "ORB_DEPLOY_LOG": str(root / "deploy.log"),
                "ORB_DEPLOY_CANARY": "skip",
                "ORB_DEPLOY_FAULT_ENV": str(root / "fault-upstream.env"),
                "PATH": str(bin_dir) + os.pathsep + os.environ["PATH"],
            }
            res = subprocess.run(
                ["bash", str(fake_script), SHA, "--rollout-nodes"],
                env=env,
                capture_output=True,
                text=True,
            )
            self.assertNotEqual(res.returncode, 0)
            for rel, (old_text, _) in targets.items():
                if rel == "usr/local/bin/orb-core":
                    continue
                self.assertEqual((root / rel).read_text(), old_text, f"{rel} was left partially updated after mid-install failure")
            self.assertEqual((root / "usr/local/bin/orb-core").read_text(), "old-orb-core\n")

    def test_release_bin_dir_survives_kill_between_staging_and_switch(self):
        import os
        import tempfile
        with tempfile.TemporaryDirectory() as directory:
            root = Path(directory)
            self._seed_existing_targets(root)
            rel_base = root / f"usr/local/share/orb/releases/{SHA}"
            prev_target = rel_base / "bin.20261114T000000Z-1"
            prev_target.mkdir(parents=True, exist_ok=True)
            for name in ("sandboxed-node", "sandboxed-mcp", "orb-privd"):
                (prev_target / name).write_text(f"prev-{name}\n")
            rel_bin = rel_base / "bin"
            rel_bin.symlink_to("bin.20261114T000000Z-1")

            script = (Path(__file__).parent / "ops/orb-deploy").read_text()
            for prefix in ("/usr/local", "/etc/systemd", "/run/lock"):
                script = script.replace(prefix, str(root) + prefix)
            fake_script = root / "orb-deploy-test"
            fake_script.write_text(script)
            fake_script.chmod(0o755)

            tree = root / "tree"
            (tree / "lean/OrbCore/.lake/build/bin").mkdir(parents=True, exist_ok=True)
            (tree / "lean/OrbNode/.lake/build/bin").mkdir(parents=True, exist_ok=True)
            (tree / "lean/OrbBin/.lake/build/bin").mkdir(parents=True, exist_ok=True)
            (tree / "catalog/snapshots").mkdir(parents=True, exist_ok=True)
            (tree / "scripts/ops").mkdir(parents=True, exist_ok=True)
            (tree / "catalog/providers.json").write_text("{}\n")
            lake_log = root / "lake-invocations.log"
            build_bins_stub = tree / "scripts/build_orb_bins.sh"
            build_bins_stub.write_text(f'#!/bin/sh\necho "$PWD:$*" >> "{lake_log}"\necho built\n')
            build_bins_stub.chmod(0o755)
            for rel, content in {
                "lean/OrbCore/.lake/build/bin/orb-core": "new-orb-core\n",
                "lean/OrbCore/.lake/build/bin/orb-core-test": "#!/bin/sh\necho ok\n",
                "lean/OrbNode/.lake/build/bin/sandboxed-node": "new-sandboxed-node\n",
                "lean/OrbNode/.lake/build/bin/orb-node-test": "#!/bin/sh\necho ok\n",
                "lean/OrbBin/.lake/build/bin/sandboxed-mcp": "new-sandboxed-mcp\n",
                "lean/OrbBin/.lake/build/bin/orb-privd": "new-orb-privd\n",
                "scripts/orb-node-provision.sh": "new-provision\n",
                "scripts/ops/orb-monitor": "new-orb-monitor\n",
                "scripts/ops/orb-sidecar-guard": "new-orb-sidecar-guard\n",
                "scripts/ops/orb-dev-autodeploy": "new-orb-dev-autodeploy\n",
                "scripts/ops/orb-deploy-canary": "new-orb-deploy-canary\n",
                "scripts/ops/devapi": "new-devapi\n",
                "scripts/ops/orb-env": "new-orb-env\n",
            "scripts/ops/orb-deploy": "new-orb-deploy\n",
            "scripts/ops/orb-auto-deploy": "new-orb-auto-deploy\n",
                "scripts/ops/env-migration.json": '{"new": true}\n',
            }.items():
                target = tree / rel
                target.write_text(content)
                if "test" in rel:
                    target.chmod(0o755)

            bin_dir = root / "fake-bin"
            bin_dir.mkdir(exist_ok=True)
            (root / "run/lock").mkdir(parents=True, exist_ok=True)
            # Simulate process death right before `ln -sfn` / `mv -T` switches the release pointer
            stubs = {
                "pgrep": "#!/bin/sh\nexit 1\n",
                "git": f'#!/bin/sh\nif [ "$1" = "rev-parse" ]; then echo "{SHA}"; fi\nexit 0\n',
                "lake": "#!/bin/sh\necho built\n",
                "systemctl": "#!/bin/sh\nexit 0\n",
                "sleep": "#!/bin/sh\nexit 0\n",
                "date": '#!/bin/sh\necho "20261115T120000Z"\n',
                "ln": '#!/bin/sh\nkill -9 $PPID\nexit 1\n',
            }
            for name, body in stubs.items():
                p = bin_dir / name
                p.write_text(body)
                p.chmod(0o755)

            env = {
                **os.environ,
                "ORB_DEPLOY_TREE": str(tree),
                "ORB_DEPLOY_BUILD": "1",  # no CI fixture here
                "ORB_DEPLOY_LOG": str(root / "deploy.log"),
                "ORB_DEPLOY_CANARY": "skip",
                "ORB_DEPLOY_FAULT_ENV": str(root / "fault-upstream.env"),
                "PATH": str(bin_dir) + os.pathsep + os.environ["PATH"],
            }
            res = subprocess.run(
                ["bash", str(fake_script), SHA, "--rollout-nodes"],
                env=env,
                capture_output=True,
                text=True,
            )
            self.assertNotEqual(res.returncode, 0)
            self.assertTrue(rel_bin.is_dir())
            self.assertEqual((rel_bin / "sandboxed-node").read_text(), "prev-sandboxed-node\n")
            self.assertEqual((rel_bin / "sandboxed-mcp").read_text(), "prev-sandboxed-mcp\n")
            self.assertEqual((rel_bin / "orb-privd").read_text(), "prev-orb-privd\n")

    def test_plain_deploy_exact_master_parity_on_stale_catalog_new(self):
        import os
        import tempfile
        with tempfile.TemporaryDirectory() as directory:
            root = Path(directory)
            targets = self._seed_existing_targets(root)
            # Pre-seed a non-empty stale $CATALOG.new directory: on master, `cp -a $TREE/catalog $CATALOG.new`
            # copies into the existing directory, causing `mv $CATALOG.new $CATALOG` or subsequent behavior
            # to match master's exact plain path (never running `rm -rf $CATALOG.new` or installing the
            # rollout EXIT trap when `ROLLOUT_NODES == 0`).
            stale_cat_new = root / f"usr/local/share/orb/releases/{SHA}/catalog.new/catalog"
            stale_cat_new.mkdir(parents=True, exist_ok=True)
            (stale_cat_new / "marker").write_text("busy\n")

            script = (Path(__file__).parent / "ops/orb-deploy").read_text()
            for prefix in ("/usr/local", "/etc/systemd", "/run/lock"):
                script = script.replace(prefix, str(root) + prefix)
            fake_script = root / "orb-deploy-test"
            fake_script.write_text(script)
            fake_script.chmod(0o755)

            tree = root / "tree"
            (tree / "lean/OrbCore/.lake/build/bin").mkdir(parents=True, exist_ok=True)
            (tree / "lean/OrbNode/.lake/build/bin").mkdir(parents=True, exist_ok=True)
            (tree / "catalog/snapshots").mkdir(parents=True, exist_ok=True)
            (tree / "scripts/ops").mkdir(parents=True, exist_ok=True)
            (tree / "catalog/providers.json").write_text("{}\n")
            lake_log = root / "lake-invocations.log"
            build_bins_stub = tree / "scripts/build_orb_bins.sh"
            build_bins_stub.write_text(f'#!/bin/sh\necho "$PWD:$*" >> "{lake_log}"\necho built\n')
            build_bins_stub.chmod(0o755)
            for rel, content in {
                "lean/OrbCore/.lake/build/bin/orb-core": "new-orb-core\n",
                "lean/OrbCore/.lake/build/bin/orb-core-test": "#!/bin/sh\necho ok\n",
                "lean/OrbNode/.lake/build/bin/sandboxed-node": "new-sandboxed-node\n",
                "lean/OrbNode/.lake/build/bin/orb-node-test": "#!/bin/sh\necho ok\n",
                "scripts/orb-node-provision.sh": "new-provision\n",
                "scripts/ops/orb-monitor": "new-orb-monitor\n",
                "scripts/ops/orb-sidecar-guard": "new-orb-sidecar-guard\n",
                "scripts/ops/orb-dev-autodeploy": "new-orb-dev-autodeploy\n",
                "scripts/ops/orb-deploy-canary": "new-orb-deploy-canary\n",
                "scripts/ops/devapi": "new-devapi\n",
                "scripts/ops/orb-env": "new-orb-env\n",
            "scripts/ops/orb-deploy": "new-orb-deploy\n",
            "scripts/ops/orb-auto-deploy": "new-orb-auto-deploy\n",
                "scripts/ops/env-migration.json": '{"new": true}\n',
            }.items():
                target = tree / rel
                target.write_text(content)
                if "test" in rel:
                    target.chmod(0o755)

            bin_dir = root / "fake-bin"
            bin_dir.mkdir(exist_ok=True)
            (root / "run/lock").mkdir(parents=True, exist_ok=True)
            stubs = {
                "pgrep": "#!/bin/sh\nexit 1\n",
                "git": f'#!/bin/sh\nif [ "$1" = "rev-parse" ]; then echo "{SHA}"; fi\nexit 0\n',
                "lake": "#!/bin/sh\necho built\n",
                "systemctl": '#!/bin/sh\nif [ "$1" = "restart" ] && [ "$2" = "sandboxed-sh-dev" ]; then exit 1; fi\nexit 0\n',
                "sleep": "#!/bin/sh\nexit 0\n",
                "date": '#!/bin/sh\necho "20261115T120000Z"\n',
                "curl": f'#!/bin/sh\nprintf "%s" \'{{"status":"ok","build":"{SHA}"}}\'\n',
            }
            for name, body in stubs.items():
                p = bin_dir / name
                p.write_text(body)
                p.chmod(0o755)

            env = {
                **os.environ,
                "ORB_DEPLOY_TREE": str(tree),
                "ORB_DEPLOY_BUILD": "1",  # no CI fixture here
                "ORB_DEPLOY_LOG": str(root / "deploy.log"),
                "ORB_DEPLOY_CANARY": "skip",
                "ORB_DEPLOY_FAULT_ENV": str(root / "fault-upstream.env"),
                "PATH": str(bin_dir) + os.pathsep + os.environ["PATH"],
            }
            res = subprocess.run(
                ["bash", str(fake_script), SHA],
                env=env,
                capture_output=True,
                text=True,
            )
            self.assertNotEqual(res.returncode, 0)
            # Stale $CATALOG.new was NOT rm -rf'd before cp -a on the plain path:
            self.assertTrue((root / f"usr/local/share/orb/releases/{SHA}/catalog/catalog/marker").is_file())
            # Plain-path EXIT rollback restores staged files after the failed dev restart.
            self.assertEqual((root / "usr/local/lib/orb/orb-node-provision.sh").read_text(), "old-provision\n")
            self.assertEqual((root / "usr/local/bin/sandboxed-mcp").read_text(), targets["usr/local/bin/sandboxed-mcp"][0])
            self.assertEqual((root / "usr/local/sbin/orb-privd").read_text(), targets["usr/local/sbin/orb-privd"][0])
            self.assertFalse((root / f"usr/local/share/orb/releases/{SHA}/bin").exists())

    def test_rollout_builds_and_stages_aarch64_release_and_handles_builder_failure(self):
        import json
        import os
        import tempfile

        def _fake_aarch64_elf(label: bytes) -> bytes:
            hdr = bytearray(20)
            hdr[0:4] = b"\x7fELF"
            hdr[4] = 2
            hdr[5] = 1
            hdr[18:20] = (183).to_bytes(2, "little")
            return bytes(hdr) + label

        with tempfile.TemporaryDirectory() as directory:
            root = Path(directory)
            self._seed_existing_targets(root)
            arm_src = root / "remote-arm-out"
            arm_src.mkdir()
            expected_hashes = {}
            for comp in ("sandboxed-node", "sandboxed-mcp", "orb-privd"):
                data = _fake_aarch64_elf(f"arm-{comp}".encode())
                (arm_src / comp).write_bytes(data)
                expected_hashes[comp] = hashlib.sha256(data).hexdigest()

            argv_log = root / "rollout-argv.json"
            rollout_prog = f"import json, sys\nopen({str(argv_log)!r}, 'w').write(json.dumps(sys.argv[1:]))\n"
            # Run once with fake ssh returning the built aarch64 manifest and tar stream.
            fake_ssh = root / "fake-bin/ssh"
            fake_ssh.parent.mkdir(parents=True, exist_ok=True)
            manifest_lines = "\n".join(f"SHA256:{c}:{h}" for c, h in expected_hashes.items())
            fake_ssh.write_text(
                "#!/usr/bin/env bash\n"
                "set -euo pipefail\n"
                'if [[ "$*" == *"tar -C"* ]]; then\n'
                f'  exec tar -C {str(arm_src)!r} -cf - sandboxed-node sandboxed-mcp orb-privd\n'
                "fi\n"
                "cat >/dev/null\n"
                f"cat <<'EOF'\n{manifest_lines}\nEOF\n"
            )
            fake_ssh.chmod(0o755)

            orig_env_val = os.environ.get("ORB_DEPLOY_SKIP_AARCH64")
            try:
                # Patch _run_staged_deploy env by invoking the generated script directly via a wrapper test
                script = (Path(__file__).parent / "ops/orb-deploy").read_text()
                for prefix in ("/usr/local", "/etc/systemd", "/run/lock"):
                    script = script.replace(prefix, str(root) + prefix)
                fake_script = root / "orb-deploy-test"
                fake_script.write_text(script)
                fake_script.chmod(0o755)

                # Seed tree + stubs via _run_staged_deploy(rollout_nodes=False) then re-run with rollout_nodes
                res_prep = self._run_staged_deploy(root, rollout_nodes=False, rollout_program=rollout_prog)
                self.assertEqual(res_prep.returncode, 0, res_prep.stdout + res_prep.stderr)

                env = {
                    **os.environ,
                    "ORB_DEPLOY_TREE": str(root / "tree"),
                    "ORB_DEPLOY_BUILD": "1",  # no CI fixture here
                    "ORB_DEPLOY_LOG": str(root / "deploy-arm.log"),
                    "ORB_DEPLOY_CANARY": "skip",
                    "ORB_DEPLOY_FAULT_ENV": str(root / "fault-upstream.env"),
                    "ORB_DEPLOY_SKIP_AARCH64": "0",
                    "ORB_DEPLOY_AARCH64_HOST": "fake-spark",
                    "ORB_DEPLOY_SSH_CONFIG": str(root / "nonexistent-ssh-cfg"),
                    "PATH": str(root / "fake-bin") + os.pathsep + os.environ["PATH"],
                    "FAIL_COMMAND": "",
                }
                res = subprocess.run(["bash", str(fake_script), SHA, "--rollout-nodes"], env=env, capture_output=True, text=True)
                self.assertEqual(res.returncode, 0, res.stdout + res.stderr)
                arm_rel = root / f"usr/local/share/orb/releases/{SHA}/bin-aarch64"
                self.assertTrue(arm_rel.is_dir())
                for comp, exp_h in expected_hashes.items():
                    self.assertEqual(hashlib.sha256((arm_rel / comp).read_bytes()).hexdigest(), exp_h)
                passed_argv = json.loads(argv_log.read_text())
                self.assertIn("--stage-from-arch-dir", passed_argv)
                self.assertIn(f"aarch64={arm_rel}", passed_argv)

                # Verify --nodes-status forwards the staged aarch64 dir as well.
                res_status = subprocess.run(["bash", str(fake_script), SHA, "--nodes-status"], env=env, capture_output=True, text=True)
                self.assertEqual(res_status.returncode, 0, res_status.stdout + res_status.stderr)
                status_argv = json.loads(argv_log.read_text())
                self.assertIn("--status", status_argv)
                self.assertIn("--stage-from-arch-dir", status_argv)
                self.assertIn(f"aarch64={arm_rel}", status_argv)

                # Now simulate an unavailable aarch64 builder: rollout must still succeed for x86_64.
                fake_ssh.write_text("#!/usr/bin/env bash\necho 'low RAM' >&2\nexit 12\n")
                fake_ssh.chmod(0o755)
                argv_log.unlink()
                res_fallback = subprocess.run(["bash", str(fake_script), SHA, "--rollout-nodes"], env=env, capture_output=True, text=True)
                self.assertEqual(res_fallback.returncode, 0, res_fallback.stdout + res_fallback.stderr)
                fallback_argv = json.loads(argv_log.read_text())
                self.assertNotIn("--stage-from-arch-dir", fallback_argv)

                # When ORB_DEPLOY_REQUIRE_AARCH64=1, builder failure must fail closed.
                env_req = {**env, "ORB_DEPLOY_REQUIRE_AARCH64": "1"}
                res_req = subprocess.run(["bash", str(fake_script), SHA, "--rollout-nodes"], env=env_req, capture_output=True, text=True)
                self.assertNotEqual(res_req.returncode, 0)
            finally:
                if orig_env_val is not None:
                    os.environ["ORB_DEPLOY_SKIP_AARCH64"] = orig_env_val


if __name__ == "__main__":
    unittest.main()

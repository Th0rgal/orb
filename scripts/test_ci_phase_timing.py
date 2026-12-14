#!/usr/bin/env python3
"""Tests for scripts/ci_phase_timing.py on log lines copied from CI Test jobs."""

import json
import os
import subprocess
import sys
import tempfile
import unittest
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent))
import ci_phase_timing as t  # noqa: E402

SCRIPT = Path(__file__).resolve().parent / "ci_phase_timing.py"

# Excerpt of job 148212665077 (master, 9 Dec 2026), Lake output shortened.
BUILD_LOG = """\
2026-12-09T10:09:09.9871282Z [turbo-lean] BUILT TARGET CONE lean (29 modules: 0 reused, 29 cached, 0 compiled in 2772 ms)
2026-12-09T10:09:21.2000000Z [turbo-lean][profile] module_builder: cfg=0ms dag=26ms scheduler=11698ms total=11727ms (dag_nodes=11 unique_ext=11 compiled=6 cached=5)
2026-12-09T10:09:21.2821239Z [turbo-lean] BUILT & CACHED OrbNetLeaf (124 artifacts, interface_hash=ddce0e1a43bf.., 8143 ms)
2026-12-09T10:09:25.8975457Z WARNING: turbo-lean build failed in OrbBin (exit 1); falling back to raw lake build
2026-12-09T10:10:01.0000000Z ✔ [101/195] Built OrbBin.AcpGoal (12s)
2026-12-09T10:10:02.0000000Z ✔ [102/195] Built OrbBin.AcpGoal:c.o (3s)
2026-12-09T10:10:30.3795824Z Build completed successfully (195 jobs).
"""

JOB_LOG = """\
2026-12-09T10:13:25.9000000Z ##[start-action display=Install pinned Lean 4.36.0 toolchain and bubblewrap sandbox;id=__self.__run]
2026-12-09T10:13:37.0000000Z ##[end-action id=__self.__run;outcome=success;conclusion=success;duration_ms=11100]
2026-12-09T10:16:19.4888574Z ##[start-action display=Restore Lean CAS and Lake artifacts (pull requests and read-only events);id=__self.__actions_cache_4]
2026-12-09T10:16:19.5709351Z Cache hit for restore-key: lean-build-Linux-X64-eab6
2026-12-09T10:16:20.4576353Z Cache Size: ~324 MB (339782551 B)
2026-12-09T10:16:21.4443982Z ##[end-action id=__self.__actions_cache_4;outcome=success;conclusion=success;duration_ms=2314]
2026-12-09T10:16:21.4445540Z ##[start-action display=Restore and save Lean CAS and Lake artifacts;id=__self.__actions_cache_5]
2026-12-09T10:16:21.4464399Z ##[end-action id=__self.__actions_cache_5;outcome=skipped;conclusion=skipped;duration_ms=0]
2026-12-09T10:40:00.0000000Z ##[start-action display=Restore and save Lean CAS and Lake artifacts;id=__cd229626-ff90-43e8-bd4f-efb68eb1e24a.__actions_cache_5]
2026-12-09T10:40:21.0000000Z ##[end-action id=__cd229626-ff90-43e8-bd4f-efb68eb1e24a.__actions_cache_5;outcome=success;conclusion=success;duration_ms=21800]
""" + BUILD_LOG


class ParseBuild(unittest.TestCase):
    def test_turbo_lean_cones_native_packages_and_lake_fallbacks(self):
        pkgs = {p["package"]: p for p in t.parse_build(BUILD_LOG.splitlines())}
        self.assertEqual(pkgs["lean"], {"package": "lean", "engine": "turbo-lean", "total": 29, "cas": 29, "local": 0, "compiled": 0})
        self.assertEqual((pkgs["OrbNetLeaf"]["cas"], pkgs["OrbNetLeaf"]["compiled"]), (5, 6))
        self.assertEqual(pkgs["OrbBin"]["engine"], "lake fallback")
        self.assertEqual((pkgs["OrbBin"]["total"], pkgs["OrbBin"]["local"], pkgs["OrbBin"]["compiled"]), (195, 193, 2))
        self.assertEqual(pkgs["OrbBin"]["cas"], 0)


class InJob(unittest.TestCase):
    def run_cli(self, *args, env):
        subprocess.run([sys.executable, str(SCRIPT), *args], env=env, check=True, capture_output=True)

    def test_nested_build_timings(self):
        def row(name, seconds):
            return dict(phase=name, seconds=seconds, bytes=None, cache=None)

        rows = [row("cas-pull", 3), row("package-Core", 10), row("suite-Node", 4)]
        partial = t.phase_table(rows)
        self.assertIn("| `package-Core` | 10.0 |", partial)
        self.assertIn("| `suite-Node` | 4.0 |", partial)
        self.assertNotIn("**total**", partial)
        for build in (14, 11):  # Serial and overlapping suite.
            with self.subTest(build=build):
                table = t.phase_table(rows + [row("build", build)])
                self.assertIn(f"| **total** | **{build + 3:.1f}** |", table)
        self.assertIn("| **total** | **3.0** |", t.phase_table(rows[:1]))

    def test_phases_summary_and_consumer_report(self):
        with tempfile.TemporaryDirectory() as tmp:
            summary = Path(tmp) / "summary.md"
            env = {**os.environ, "RUNNER_TEMP": tmp, "GITHUB_STEP_SUMMARY": str(summary),
                   "GITHUB_JOB": "test", "TURBO_LEAN_HOME": str(Path(tmp) / "cas")}
            (Path(tmp) / "blob").write_bytes(b"x" * 10)
            self.run_cli("begin", "lean-cas-restore", env=env)
            self.run_cli("end", "lean-cas-restore", "--cache", "true", "--bytes-path", str(Path(tmp) / "blob"), env=env)
            self.run_cli("summary", env=env)
            self.run_cli("summary", env=env)  # nothing new: no second table
            rows = [json.loads(l) for l in (Path(tmp) / "orb-ci-timing/phases.jsonl").read_text().splitlines()]
            self.assertEqual(len(rows), 1)
            self.assertEqual((rows[0]["job"], rows[0]["phase"], rows[0]["bytes"], rows[0]["cache"]),
                             ("test", "lean-cas-restore", 10, "hit"))
            self.assertEqual(summary.read_text().count("| Phase |"), 1)

            self.run_cli("mark-fresh", env=env)  # empty TURBO_LEAN_HOME: attribution is exact
            log = Path(tmp) / "build.log"
            log.write_text(BUILD_LOG)
            pull = Path(tmp) / "pull.json"
            pull.write_text(json.dumps({"status": "ok", "cas": {"selected_modules": 29, "downloaded_blobs": 87}}))
            self.run_cli("consumer", "--build-log", str(log), "--pull-json", str(pull), env=env)
            text = summary.read_text()
            self.assertIn("every `cached` module was served by cas.lean.ci", text)
            self.assertIn("| OrbBin | — | lake fallback | 195 | 0 | 193 | 2 |", text)

            pull.write_text(json.dumps({"status": "failed", "error": "HTTP 404"}))
            self.run_cli("consumer", "--build-log", str(log), "--pull-json", str(pull), env=env)
            self.assertIn("the cas.lean.ci pull failed (HTTP 404)", summary.read_text())

    def test_end_without_begin_and_bad_input_never_fail(self):
        with tempfile.TemporaryDirectory() as tmp:
            env = {**os.environ, "RUNNER_TEMP": tmp}
            self.run_cli("end", "never-started", env=env)
            self.run_cli("consumer", "--build-log", str(Path(tmp) / "missing.log"), env=env)


class FromLog(unittest.TestCase):
    def test_setup_steps_partial_hits_and_post_step_saves(self):
        with tempfile.TemporaryDirectory() as tmp:
            log = Path(tmp) / "job.log"
            log.write_text(JOB_LOG)
            out = subprocess.run([sys.executable, str(SCRIPT), "from-log", str(log), "--json"],
                                 check=True, capture_output=True, text=True).stdout
            rows = json.loads(out.strip().splitlines()[-1])
            self.assertEqual([(r["phase"], r["seconds"], r["cache"]) for r in rows], [
                ("lean-toolchain", 11.1, None),
                ("lean-cas-restore", 2.314, "partial"),
                ("lean-cas-save", 21.8, None),
            ])
            self.assertEqual(rows[1]["bytes"], 339782551)


class NativeTimer(unittest.TestCase):
    def invoke(self, temp, output, status=0):
        timer = Path(__file__).with_name("ci_native_time.sh")
        args = ["-DPRIVATE=abc", "-o", output, "path with spaces"]
        result = subprocess.run(
            [timer, sys.executable, "-c",
             "import json,sys; print(json.dumps(sys.argv[1:])); sys.exit(" + str(status) + ")", *args],
            env=dict(os.environ, RUNNER_TEMP=temp), text=True, capture_output=True)
        self.assertEqual(result.returncode, status)
        self.assertEqual(json.loads(result.stdout), args)
        self.assertEqual(result.stderr, "")

    def test_only_lake_output_labels_are_reported(self):
        with tempfile.TemporaryDirectory() as temp:
            directory = Path(temp, "orb-ci-timing")
            directory.mkdir()
            self.invoke(temp, "/private/checkout/.lake/build/ir/OrbCore/Control.c.o.export", 19)
            self.invoke(temp, ".lake/build/bin/orb-core")
            self.invoke(temp, ".lake/build/ir/unsafe\nname.c.o")
            self.invoke(temp, "/private/other.o")
            rows = list(map(json.loads, (directory / "native.jsonl").read_text().splitlines()))
            self.assertEqual([(r["output"], r["status"]) for r in rows],
                             [("ir/OrbCore/Control.c.o.export", 19), ("bin/orb-core", 0)])
            for row in rows:
                self.assertEqual(set(row), {"output", "status", "start_us", "duration_us"})
                self.assertGreater(row["duration_us"], 0)

    def test_missing_log_directory_does_not_change_exit_status(self):
        with tempfile.TemporaryDirectory() as temp:
            for status in (0, 27):
                self.invoke(temp, ".lake/build/ir/OrbCore/Control.c.o", status)


if __name__ == "__main__":
    unittest.main()

"""Small graph fixtures and representative live repository edges."""
from pathlib import Path
import sys
import unittest
from unittest import mock

sys.path.insert(0, str(Path(__file__).resolve().parent))
import ci_native_shadow as shadow  # noqa: E402
from test_ci_plan import matches_push_paths, push_paths  # noqa: E402


class ShadowTest(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        # Test static edges even when an effect forces full execution.
        # The production checked reader is exercised independently below.
        cls.tree = shadow.scan_tree("HEAD", {}, shadow.structural_edges)
        cls.graph = shadow.build_graph(cls.tree)

    def plan(self, *paths):
        result = shadow.assess(paths, self.graph, self.graph)
        self.assertTrue(result["shadow_only"])
        return result

    def test_delayed_draft_cannot_cancel_ready_prediction(self):
        # A synchronized draft and ready_for_review can share a head SHA.
        # The skipped draft must never acquire the ready run's concurrency slot.
        workflow = (shadow.ROOT / ".github/workflows/native-impact.yml").read_text()
        concurrency = workflow.split("\nconcurrency:\n", 1)[1].split("\njobs:", 1)[0]
        self.assertIn("ready_for_review", workflow.split("permissions:", 1)[0])
        self.assertIn("if: github.event_name != 'pull_request' || !github.event.pull_request.draft", workflow)
        group, = (line.strip() for line in concurrency.splitlines() if line.strip().startswith("group:"))
        self.assertIn("${{ github.event.pull_request.number || github.run_id }}", group)
        self.assertIn("${{ github.event.pull_request.draft && 'draft' || 'ready' }}", group)

    def test_import_syntax_and_nested_comments(self):
        text = "/- /- nested -/ import Wrong -/\nmodule\npublic import A.B\nimport C -- D\ndef x := 1\nimport fake"
        self.assertEqual(list(shadow.imports(text)), ["A.B", "C"])
        for bad in ("import A B", "/- never closed", "import «quoted»"):
            with self.subTest(bad=bad), self.assertRaises(ValueError):
                list(shadow.imports(bad))

    def test_commented_module_and_prelude_do_not_end_header(self):
        text = ("module /- a /- nested -/ -- comment\n-/\n"
                "prelude /- block --/ -- end\n"
                "public /- comment -/ import A.B /- trailing -/\n"
                "import C.D\n")
        self.assertEqual(list(shadow.imports(text)), ["A.B", "C.D"])
        for bad in ("module /- unclosed", "prelude ???\nimport Lost", "public\nimport A"):
            with self.subTest(bad=bad), self.assertRaises(ValueError):
                list(shadow.imports(bad))

    def test_embedded_paths_and_compile_time_reads(self):
        path = "lean/Orb/Unknown.lean"
        _, includes = shadow.dependencies(path, 'def a := include_str "../../orb/a"\ndef b := include_bytes "bin"')
        self.assertEqual(includes, ("orb/a", "lean/Orb/bin"))
        for body in ('include_str "/absolute"', 'include_bytes "../../../outside"',
                     'def x := run_io IO.FS.readFile "README.md"',
                     'elab "input" : term => do pure (← IO.FS.readFile "README.md")',
                     'run_cmd IO.FS.readFile "fixture"', '#eval IO.FS.readFile "fixture"'):
            with self.subTest(body=body), self.assertRaises(ValueError):
                shadow.dependencies(path, body)

    def test_effects_fall_back_without_losing_structural_checks(self):
        path = "lean/OrbDesktop/LeanUI/Runtime.lean"
        self.assertEqual(shadow.module(path), "LeanUI.Runtime")
        asset = "lean/OrbDesktop/LeanUI/icon.bin"
        for effect in ('-- run_io', '/- elab_rules -/', 'def x := "elab"', 'run_cmd IO.println 1'):
            text = ('def icon := include_bytes "icon.bin"\n' + effect).encode()
            def snapshot(*args, **kwargs):
                if args[0] == "ls-tree":
                    return f"100644 blob x\t{path}\x00100644 blob y\t{asset}\x00".encode()
                if args[0] == "cat-file":
                    return f"x blob {len(text)}\n".encode() + text + b"\n"
                return b"base" if args[0] == "merge-base" else b""
            with self.subTest(effect=effect), mock.patch.object(shadow, "git", snapshot), mock.patch.object(
                    shadow, "commit", side_effect=lambda ref: ref):
                cache = {}
                files = shadow.scan_tree("HEAD", cache, shadow.structural_edges)
                graph = shadow.build_graph({**self.tree, **files})
                self.assertIn(shadow.DESKTOP, shadow.consumers(*graph[:2], [asset]))
                result = shadow.compare("base", "HEAD", lambda rev: shadow.read_tree(rev, cache))
                self.assertTrue(result["fallback"])
                self.assertIn("unmodelled compile-time effects", result["reasons"][0])

    def test_every_embedded_input_has_consumer_checks_on_push_and_pr(self):
        workflows = shadow.ROOT / ".github/workflows"
        filters = {name: push_paths(workflows / (name + ".yml"))
                   for name in ("ci", "leanui-parity", "kernel-abi")}
        reverse, roots, domains = self.graph
        embedded = {file for path, data in self.tree.items() if shadow.module(path) for file in data[1]}
        self.assertTrue(embedded)
        for file in embedded:
            with self.subTest(file=file):
                reached = shadow.consumers(reverse, roots, [file])
                self.assertTrue(reached, file)
                required = set()
                if shadow.DESKTOP in reached:
                    required.update({"orb-desktop-shell", "wf:leanui-parity"})
                if reached - {shadow.DESKTOP}:
                    required.update({"test", "wf:kernel-abi"})
                planned = set(shadow.ci_plan.plan([file], domains)["jobs"])
                self.assertFalse(required - planned, file)
                for job in required:
                    name = job[3:] if job.startswith("wf:") else "ci"
                    self.assertTrue(matches_push_paths(file, filters[name]), (file, name))

    def test_unknown_module_and_unrecognized_input_fail_closed(self):
        with self.assertRaises(KeyError):
            shadow.build_graph({**self.tree, "lean/Orb/Unknown.lean": (["Missing.Dep"], [])})
        with self.assertRaises(ValueError):
            shadow.dependencies("lean/Orb/Unknown.lean", "def body := include_str (path)")
        with self.assertRaises(ValueError):
            shadow.build_graph({**self.tree, shadow.DRIVER: "unknown format"})
        with mock.patch.object(shadow, "commit", side_effect=ValueError("unavailable")):
            self.assertTrue(shadow.compare("missing", "HEAD", None)["fallback"])

    def test_deleted_renamed_and_new_importers(self):
        old = "lean/OrbBin/OrbBin/Old.lean"
        new = "lean/OrbBin/OrbBin/New.lean"
        roots = {"old": "A", "new": "B", "other": "C"}
        before = ({old: {"Helper"}, "Helper": {"A"}}, roots, self.graph[2])
        after = ({new: {"B"}}, roots, self.graph[2])
        self.assertEqual(shadow.assess([old], before, after)["affected"], ["old"])
        self.assertEqual(shadow.assess([new], before, after)["affected"], ["new"])
        self.assertEqual(shadow.assess([old, new], before, after)["affected"], ["new", "old"])

    def test_no_narrowing_on_unmodelled_inputs(self):
        for path in ("lean/OrbNode/lakefile.lean", "lean/OrbBin/lean-toolchain",
                     "lean/OrbNode/c/spawn_ready.h", "shared/orb-spec/kernel_abi.json",
                     "shared/orb-spec/fixtures/new.json", "scripts/ci_native_shadow.py",
                     ".github/workflows/ci.yml", "unclaimed-source.x"):
            with self.subTest(path=path):
                result = self.plan(path)
                self.assertTrue(result["fallback"])
                self.assertEqual(result["affected"], "all")
                self.assertEqual(result["no_import_path"], [])

    def test_aliases_and_test_only_module(self):
        node = "lean/OrbNode/OrbNode/CliMain.lean"
        self.assertEqual(shadow.consumers(*self.graph[:2], [node]), {"sandboxed-node"})
        self.assertEqual(self.plan(node)["affected"], ["orb-bin-test", "orb-core", "orb-core-test",
                                                      "orb-node-test", "sandboxed-mcp", "sandboxed-node"])
        self.assertEqual(self.plan("lean/OrbBin/OrbBin/Exe/Mesh.lean")["affected"], ["lean-mesh"])
        self.assertEqual(self.plan("lean/OrbCore/OrbCore/ProxyRoutingTests.lean")["affected"], ["orb-core-test"])

    def test_embedded_sql_and_web_assets_reach_native_consumers(self):
        sql = "lean/OrbCore/OrbCore/current_bubble.sql"
        self.assertTrue({"orb-core", "orb-core-test"} <= shadow.consumers(*self.graph[:2], [sql]))
        self.assertIn("wf:leanui-parity", shadow.ci_plan.plan([sql], self.graph[2])["jobs"])
        self.assertTrue(self.plan(sql)["fallback"])
        successors = "orb/src/modelSuccessors.json"
        self.assertTrue({"orb-core", "orb-core-test", "orb-desktop-native"}
                        <= shadow.consumers(*self.graph[:2], [successors]))
        self.assertTrue({"test", "orb-unit", "orb-desktop-shell", "wf:leanui-parity"}
                        <= set(shadow.ci_plan.plan([successors], self.graph[2])["jobs"]))
        self.assertTrue(self.plan(successors)["fallback"])
        for name in ("projectHistoryRules", "voiceLanguages"):
            with self.subTest(name=name):
                result = self.plan(f"orb/src/{name}.json")
                self.assertIn("orb-desktop-native", result["affected"])
                self.assertTrue({"orb-unit", "orb-desktop-shell", "wf:leanui-parity"} <= set(result["jobs"]))

    def test_embedded_reverse_edge_cannot_suppress_runtime_fallback(self):
        fixture = "scripts/test_airvpn_sidecar.py"
        graph = ({fixture: {"X"}}, {"one": "X", "other": "Y"}, self.graph[2])
        for before, after in ((graph, self.graph), (self.graph, graph), (graph, graph)):
            result = shadow.assess([fixture], before, after)
            self.assertEqual(result["affected"], "all")
            self.assertIn(f"unmodelled native input: {fixture}", result["reasons"])

    def test_exec_and_ipc_peers_are_not_classified_as_unrelated(self):
        for source in ("orb-locald", "sandboxed-mcp"):
            result = self.plan(self.graph[1][source])
            for peer in ("orb-locald", "sandboxed-mcp", "orb-locald-test", "orb-bin-test", shadow.DESKTOP):
                self.assertIn(peer, result["affected"])
                self.assertNotIn(peer, result["no_import_path"])
            self.assertTrue({"test", "orb-desktop-shell", "wf:leanui-parity"} <= set(result["jobs"]))

    def test_docker_stage_and_runtime_consumers(self):
        # The warm Docker job copies the entire lean-bins artifact into /out,
        # except the sidecar test which it runs in an isolated namespace.
        staged = set(self.graph[1]) - shadow.TESTS - {shadow.DESKTOP}
        for name in sorted(staged | {"orb-airvpn-sidecar-test"}):
            with self.subTest(target=name):
                result = self.plan(self.graph[1][name])
                self.assertFalse(result["fallback"])
                self.assertIn("docker", result["jobs"])
        # Desktop reaches staged locald through IPC despite not being staged itself.
        desktop = self.plan(self.graph[1][shadow.DESKTOP])
        self.assertIn("orb-locald", desktop["affected"])
        self.assertIn("docker", desktop["jobs"])
        # Regression from the usage attribution batch. Test-only changes
        # and ordinary editor work need no Docker consumer.
        self.assertIn("docker", self.plan("lean/OrbCore/OrbCore/Store.lean")["jobs"])
        self.assertNotIn("docker", self.plan("lean/OrbCore/OrbCore/ProxyRoutingTests.lean")["jobs"])
        self.assertNotIn("docker", self.plan("orb/src/missionSnapshot.ts")["jobs"])

    def test_shared_kernel_keeps_cross_language_consumers(self):
        result = self.plan("lean/Orb/Kernel.lean")
        self.assertTrue({"orb-core", "orb-locald", "sandboxed-node", "orb-desktop-native"}
                        <= set(result["affected"]))
        self.assertTrue({"wf:kernel-abi", "wf:leanui-parity", "wf:android-apk", "orb-browser"}
                        <= set(result["jobs"]))
        self.assertEqual(self.plan("README.md")["affected"], [])


if __name__ == "__main__":
    unittest.main()

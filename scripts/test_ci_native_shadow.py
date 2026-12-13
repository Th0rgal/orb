"""Small graph fixtures and representative live repository edges."""
from pathlib import Path
import sys
import unittest
from unittest import mock

sys.path.insert(0, str(Path(__file__).resolve().parent))
import ci_native_shadow as shadow  # noqa: E402


class ShadowTest(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        cls.tree = shadow.read_tree("HEAD", {})
        cls.graph = shadow.build_graph(cls.tree)

    def plan(self, *paths):
        result = shadow.assess(paths, self.graph, self.graph)
        self.assertTrue(result["shadow_only"])
        return result

    def test_import_syntax_and_nested_comments(self):
        text = "/- /- nested -/ import Wrong -/\nmodule\npublic import A.B\nimport C -- D\ndef x := 1\nimport fake"
        self.assertEqual(list(shadow.imports(text)), ["A.B", "C"])
        for bad in ("import A B", "/- never closed", "import «quoted»"):
            with self.subTest(bad=bad), self.assertRaises(ValueError):
                list(shadow.imports(bad))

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
        self.assertEqual(self.plan("lean/OrbNode/OrbNode/CliMain.lean")["affected"], ["sandboxed-node"])
        self.assertEqual(self.plan("lean/OrbBin/OrbBin/Exe/Mesh.lean")["affected"], ["lean-mesh"])
        self.assertEqual(self.plan("lean/OrbCore/OrbCore/ProxyRoutingTests.lean")["affected"], ["orb-core-test"])

    def test_embedded_sql_and_web_assets_reach_native_consumers(self):
        core = self.plan("lean/OrbCore/OrbCore/current_bubble.sql")
        self.assertTrue({"orb-core", "orb-core-test"} <= set(core["affected"]))
        self.assertIn("wf:leanui-parity", core["jobs"])
        for name in ("modelSuccessors", "projectHistoryRules", "voiceLanguages"):
            with self.subTest(name=name):
                result = self.plan(f"orb/src/{name}.json")
                self.assertIn("orb-desktop-native", result["affected"])
                self.assertTrue({"orb-unit", "orb-desktop-shell", "wf:leanui-parity"} <= set(result["jobs"]))

    def test_shared_kernel_keeps_cross_language_consumers(self):
        result = self.plan("lean/Orb/Kernel.lean")
        self.assertTrue({"orb-core", "orb-locald", "sandboxed-node", "orb-desktop-native"}
                        <= set(result["affected"]))
        self.assertTrue({"wf:kernel-abi", "wf:leanui-parity", "wf:android-apk", "orb-browser"}
                        <= set(result["jobs"]))
        self.assertEqual(self.plan("README.md")["affected"], [])


if __name__ == "__main__":
    unittest.main()

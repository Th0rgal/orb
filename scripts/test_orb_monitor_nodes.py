"""orb-monitor reports workers that stay on an outdated build."""
import importlib.machinery
import importlib.util
import json
from pathlib import Path
import re
import tempfile
import unittest
from unittest.mock import patch

ROOT = Path(__file__).resolve().parents[1]
loader = importlib.machinery.SourceFileLoader("orb_monitor_nodes", str(ROOT / "scripts/ops/orb-monitor"))
spec = importlib.util.spec_from_loader(loader.name, loader)
monitor = importlib.util.module_from_spec(spec)
loader.exec_module(monitor)


class OutdatedNodesTest(unittest.TestCase):
    def check(self, nodes, previous, now=1_000_000):
        with tempfile.TemporaryDirectory() as tmp:
            path = Path(tmp) / "beats.json"
            path.write_text(json.dumps(nodes))
            problems, info = {}, {}
            with patch.object(monitor, "NODE_HEARTBEATS", str(path)), patch.object(monitor, "NOW", now):
                monitor.check_outdated_nodes(problems, info, previous)
            return problems, info.get("outdated_nodes")

    def test_reports_only_a_lasting_lag(self):
        seen = {"last_seen": "1970-01-12T13:40:00Z"}  # 600 s before `now`
        nodes = {"new": {"feature_level": monitor.NODE_FEATURE_LEVEL, **seen}, "old": seen,
                 "just-now": {"feature_level": 0, **seen}, "switched-off": {"last_seen": "1970-01-11T00:00:00Z"}, "never": {}}
        lag = {"old": 1_000_000 - 3 * 86400, "switched-off": 1}
        problems, seen = self.check(nodes, {"outdated_nodes": lag})
        self.assertEqual(problems, {"node-outdated:old": "node old has run an outdated worker for 3 day(s)"})
        self.assertEqual(seen, {"old": 1_000_000 - 3 * 86400, "just-now": 1_000_000})

    def test_an_updated_node_clears(self):
        problems, seen = self.check({"old": {"feature_level": 1}}, {"outdated_nodes": {"old": 1}})
        self.assertEqual((problems, seen), ({}, {}))

    def test_core_writes_the_fields_this_check_reads(self):
        cached = re.search(r"def cachedKeys : Array String :=\n(.*?)\]", (ROOT / "lean/OrbCore/OrbCore/NodeLiveness.lean").read_text(), re.S)[1]
        self.assertIn('"feature_level"', cached)
        self.assertIn('"last_seen"', cached)

    def test_level_matches_the_node(self):
        lean = (ROOT / "lean/OrbNode/OrbNode/Spec.lean").read_text()
        self.assertEqual(int(re.search(r"def nodeFeatureLevel : Nat := (\d+)", lean)[1]), monitor.NODE_FEATURE_LEVEL)


if __name__ == "__main__":
    unittest.main()

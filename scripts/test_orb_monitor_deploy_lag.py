"""orb-monitor says when production stays behind a green master."""
import importlib.machinery
import importlib.util
import json
from pathlib import Path
import tempfile
import unittest
from unittest.mock import patch

ROOT = Path(__file__).resolve().parents[1]
loader = importlib.machinery.SourceFileLoader("orb_monitor_lag", str(ROOT / "scripts/ops/orb-monitor"))
spec = importlib.util.spec_from_loader(loader.name, loader)
monitor = importlib.util.module_from_spec(spec)
loader.exec_module(monitor)
NOW, DAY = 10_000_000, 24 * 60 * 60


class DeployLagTest(unittest.TestCase):
    def problems(self, lag, previous=None, timer=True):
        with tempfile.TemporaryDirectory() as tmp:
            path = Path(tmp) / "lag.json"
            if lag is not None:
                path.write_text(json.dumps(lag))
            found, self.info = {}, {}
            with patch.object(monitor, "DEPLOY_LAG", str(path)), patch.object(monitor, "NOW", NOW), \
                    patch.object(monitor, "AUTO_DEPLOY_TIMER", tmp if timer else tmp + "/none"):
                monitor.check_deploy_lag(found, self.info, previous or {})
            return sorted(found)

    def test_a_scheduler_that_never_reported_is_noticed_too(self):
        self.assertEqual(self.problems(None), [])
        self.assertEqual(self.info, {"deploy_lag_missing_since": NOW})
        self.assertEqual(self.problems(None, {"deploy_lag_missing_since": NOW - DAY - 60}), ["deploy:unchecked"])
        self.assertEqual(self.info, {"deploy_lag_missing_since": NOW - DAY - 60}, "the clock is kept")
        self.assertEqual(self.problems([], {"deploy_lag_missing_since": NOW - DAY - 60}), ["deploy:unchecked"])
        self.assertEqual(self.problems(None, {"deploy_lag_missing_since": 1}, timer=False), [])

    def test_reports_a_day_behind_or_a_day_without_an_answer(self):
        fresh = {"checked": NOW - 60, "prod": "a" * 40, "green": "b" * 40}
        self.assertEqual(self.problems({**fresh, "behind_since": None}), [])
        self.assertEqual(self.problems({**fresh, "behind_since": NOW - DAY + 60}), [])
        self.assertEqual(self.problems({**fresh, "behind_since": NOW - DAY - 60}), ["deploy:behind"])
        self.assertEqual(self.problems({**fresh, "checked": NOW - DAY - 60, "behind_since": None}), ["deploy:unchecked"])
        self.assertEqual(self.problems({}), ["deploy:unchecked"])

    def test_the_check_runs(self):
        source = (ROOT / "scripts/ops/orb-monitor").read_text()
        self.assertIn("check_deploy_lag,", source[source.index("for check in ("):])


if __name__ == "__main__":
    unittest.main()

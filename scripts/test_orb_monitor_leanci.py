import runpy
import unittest
from pathlib import Path
from unittest.mock import patch


class MonitorLeanciQueueTest(unittest.TestCase):
    def setUp(self):
        self.fn = runpy.run_path(str(Path(__file__).parent / "ops/orb-monitor"))["check_leanci_queue"]

    def run_with(self, stats):
        problems = {}
        with patch.dict(self.fn.__globals__, leanci_queue_stats=lambda: stats):
            self.fn(problems)
        return problems

    def test_skipped_without_token(self):
        self.assertEqual(self.run_with(None), {})

    def test_quiet_when_oldest_is_short(self):
        self.assertEqual(self.run_with({"total": {"queued_now": 3, "oldest_queued_age_secs": 120}}), {})

    def test_reports_oldest_pool_and_refusals(self):
        problems = self.run_with({
            "total": {"queued_now": 4, "oldest_queued_age_secs": 1260,
                      "top_refusals": [{"pool": "ovh", "reason": "no_engine_capacity", "jobs": 4},
                                       {"pool": "boat", "reason": "boat_vcpu_cap", "jobs": 2}]},
            "pools": [{"pool": "other", "oldest_queued_age_secs": 1260}, {"pool": "ovh", "oldest_queued_age_secs": 10}],
        })
        self.assertEqual(problems["leanci:queue"],
                         "lean.ci: 4 job(s) queued, oldest 21 min in other; refusals: ovh/no_engine_capacity (4), boat/boat_vcpu_cap (2)")


if __name__ == "__main__":
    unittest.main()

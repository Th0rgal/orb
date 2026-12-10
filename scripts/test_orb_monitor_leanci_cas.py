"""orb-monitor alerts when the lean.ci CAS tier-1 volume is above 80%."""
import importlib.machinery
import importlib.util
import io
import json
import unittest
from pathlib import Path
from unittest.mock import patch

loader = importlib.machinery.SourceFileLoader(
    "orb_monitor_leanci_cas", str(Path(__file__).parent / "ops/orb-monitor")
)
spec = importlib.util.spec_from_loader(loader.name, loader)
monitor = importlib.util.module_from_spec(spec)
loader.exec_module(monitor)


class Response(io.BytesIO):
    def __enter__(self):
        return self

    def __exit__(self, *exc):
        return False


def health(**tier1):
    return Response(json.dumps({"ok": True, "tier1": tier1}).encode())


class LeanciCasDiskTest(unittest.TestCase):
    def run_check(self, response):
        problems = {}
        with patch.object(monitor.urllib.request, "urlopen", return_value=response):
            monitor.check_leanci_cas_disk(problems)
        return problems

    def test_alerts_above_eighty_percent(self):
        gib = 1 << 30
        problems = self.run_check(health(
            fs_total_bytes=200 * gib, fs_avail_bytes=20 * gib, fs_used_pct=90.0,
            blobs_bytes=150 * gib, blobs_cap_bytes=120 * gib))
        self.assertIn("leanci:cas-disk", problems)
        self.assertIn("90% full", problems["leanci:cas-disk"])
        self.assertIn("20 GiB free of 200 GiB", problems["leanci:cas-disk"])

    def test_quiet_below_the_threshold_or_without_a_report(self):
        gib = 1 << 30
        self.assertEqual(self.run_check(health(
            fs_total_bytes=200 * gib, fs_avail_bytes=150 * gib, fs_used_pct=25.0)), {})
        self.assertEqual(self.run_check(Response(b'{"ok": true}')), {})


if __name__ == "__main__":
    unittest.main()

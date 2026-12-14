"""orb-monitor detects runaway user-0.slice SSH processes and sustained /api/health latency."""
import importlib.machinery
import importlib.util
import io
from pathlib import Path
import tempfile
import unittest
from unittest.mock import patch

loader = importlib.machinery.SourceFileLoader(
    "orb_monitor_runaway", str(Path(__file__).parent / "ops/orb-monitor")
)
spec = importlib.util.spec_from_loader(loader.name, loader)
monitor = importlib.util.module_from_spec(spec)
loader.exec_module(monitor)


class MonitorRunawayAndLatencyTest(unittest.TestCase):
    def setUp(self):
        self.tmp = tempfile.TemporaryDirectory()
        self.addCleanup(self.tmp.cleanup)
        self.proc = Path(self.tmp.name)
        (self.proc / "uptime").write_text("100000.00 350000.00\n")

    def write_proc(self, pid, comm, cgroup, *, state="R", ppid=1, utime_ticks=120000, stime_ticks=6000, start_ticks=10000):
        d = self.proc / str(pid)
        d.mkdir(parents=True, exist_ok=True)
        (d / "cgroup").write_text(cgroup)
        # Fields after (comm): [0]=state [1]=ppid ... [11]=utime [12]=stime ... [19]=starttime
        fields = [
            state, str(ppid), "1", "1", "0", "-1", "4194304",
            "0", "0", "0", "0",
            str(utime_ticks), str(stime_ticks),
            "0", "0", "20", "0", "1", "0",
            str(start_ticks), "0", "0",
        ]
        (d / "stat").write_text(f"{pid} ({comm}) " + " ".join(fields) + "\n")
        (d / "cmdline").write_text("python3\x00--secret=NEVER-ECHO-THIS\x00")

    def test_flags_orphaned_runaway_in_user_0_session_without_echoing_cmdline(self):
        # Orphaned python3 spinning in user-0.slice/session-7924.scope (21 CPU min, ~1650 wall min)
        self.write_proc(
            2609001, "python3",
            "0::/user.slice/user-0.slice/session-7924.scope\n",
            ppid=1, utime_ticks=120000, stime_ticks=6000, start_ticks=100000,
        )
        # Healthy heavy orb-core in system.slice must never be flagged
        self.write_proc(
            1997508, "orb-core",
            "0::/system.slice/sandboxed-sh-prod.service\n",
            ppid=1, utime_ticks=900000, stime_ticks=50000, start_ticks=100000,
        )
        # Short-lived interactive SSH command below CPU threshold must not be flagged
        self.write_proc(
            3001, "python3",
            "0::/user.slice/user-0.slice/session-9001.scope\n",
            ppid=2999, utime_ticks=500, stime_ticks=100, start_ticks=100000,
        )
        # Zombie process must not be flagged
        self.write_proc(
            3002, "python3",
            "0::/user.slice/user-0.slice/session-9002.scope\n",
            state="Z", ppid=1, utime_ticks=200000, stime_ticks=10000, start_ticks=100000,
        )

        problems = {}
        with patch.object(monitor, "PROC_ROOT", str(self.proc)), \
             patch.object(monitor.os, "sysconf", return_value=100):
            monitor.check_runaway_processes(problems)

        self.assertEqual(list(problems.keys()), ["runaway:2609001"])
        msg = problems["runaway:2609001"]
        self.assertIn("python3 (PID 2609001 in session-7924.scope) (orphaned, PPID=1)", msg)
        self.assertIn("21 CPU min", msg)
        self.assertNotIn("NEVER-ECHO-THIS", msg)

    def test_sustained_slow_health_alerts_on_second_consecutive_run(self):
        clock = iter([10.0, 11.4, 20.0, 20.05, 30.0, 31.2, 40.0, 40.04])

        def fake_urlopen(url, timeout=5):
            return io.BytesIO(b'{"status":"ok","build":"abc123"}')

        with patch.object(monitor.time, "monotonic", side_effect=lambda: next(clock)), \
             patch("urllib.request.urlopen", fake_urlopen):
            p1, info1 = {}, {}
            monitor.check_health(p1, info1, previous_info={})
            self.assertEqual(p1, {})
            self.assertEqual(info1["health_ms:prod"], 1400)
            self.assertEqual(info1["health_ms:dev"], 50)

            p2, info2 = {}, {}
            monitor.check_health(p2, info2, previous_info=info1)
            self.assertIn("health:prod-slow", p2)
            self.assertNotIn("health:dev-slow", p2)
            self.assertIn("1200 ms, previous 1400 ms", p2["health:prod-slow"])


if __name__ == "__main__":
    unittest.main()

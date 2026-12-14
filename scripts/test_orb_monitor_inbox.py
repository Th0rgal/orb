"""Inbox reports are notifications and carry no local execution receipt."""
import contextlib
import io
import json
from pathlib import Path
import runpy
import unittest
from unittest.mock import patch
from urllib.error import HTTPError


class MonitorInboxTest(unittest.TestCase):
    def post(self, fail_at=None):
        send = runpy.run_path(str(Path(__file__).parent / "ops/orb-monitor"))["post_inbox"]
        calls = []

        def respond(request, timeout):
            self.assertEqual(request.method, "POST")
            calls.append((request.full_url, json.loads(request.data)))
            if len(calls) == fail_at:
                raise HTTPError(request.full_url, 409, "mission_running", {}, None)
            return io.BytesIO(b'{"ok":true}')

        with patch.dict(send.__globals__, ENV={"ORB_MONITOR_INBOX_MISSION": "monitor"}.get,
                        core_token=lambda: "fixture"), patch("urllib.request.urlopen", respond), \
                contextlib.redirect_stderr(io.StringIO()):
            return send("report"), calls

    def test_idle_mission_gets_transcript_and_inbox_status(self):
        base = "http://127.0.0.1:3000/api/control/missions/monitor/"
        self.assertEqual(self.post(), (True, [
            (base + "client-transcript", {"role": "assistant", "content": "report"}),
            (base + "status", {"status": "awaiting_user"}),
        ]))

    def test_live_mission_refusal_never_falls_back_to_settlement(self):
        ok, calls = self.post(fail_at=2)
        self.assertFalse(ok)
        self.assertEqual(["client-transcript", "status"], [url.split("/")[-1] for url, _ in calls])

    def test_failed_transcript_does_not_change_status(self):
        ok, calls = self.post(fail_at=1)
        self.assertFalse(ok)
        self.assertEqual(1, len(calls))


if __name__ == "__main__":
    unittest.main()

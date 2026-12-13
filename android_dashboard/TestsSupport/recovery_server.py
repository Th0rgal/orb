"""Loopback-only /open fixture using the existing Android Core test server."""
from argparse import ArgumentParser
from http.server import ThreadingHTTPServer
import json
from pathlib import Path
from urllib.parse import parse_qs, urlparse

import orb_fixture_server as fixture

MID = "replay-emulator"
PATH = f"/api/control/missions/{MID}/open"
CASES = Path(__file__).resolve().parents[2] / "shared/orb-spec/fixtures/answer-recovery.json"
MISSION = dict(id=MID, title="Recovery check", project="orb-test", backend="codex",
               status="completed", run_generation=5, tags=[], history=[],
               created_at=fixture.iso(100), updated_at=fixture.iso(101))
ROWS = [
    dict(id=n, sequence=n, event_id=f"fixture-{n}", mission_id=MID, timestamp=fixture.iso(100 + n),
         event_type=kind, content=text, metadata=metadata)
    for n, kind, text, metadata in (
        (84, "user_message", "Show the saved result", {}),
        (93, "assistant_message", "ORBREPLAYANSWER", dict(answer_generation="5", answer_job="j")),
        (94, "mission_status_changed", "", dict(status="completed")),
    )
]


def bundle(query, legacy):
    since = int(query.get("since_seq", ["0"])[0])
    rows = [r for r in ROWS if r["sequence"] > since]
    end = rows[-1]["sequence"] if rows else None
    page = dict(protocol=1, mission=MISSION, events=rows, queue=[], spine=[], has_more=False,
                spine_has_more=False, reset=since > 94, max_seq=94, next_cursor=end, page_max_seq=end)
    if not legacy and query.get("recovery") == ["1"] and since <= 94:
        page["recovery"] = dict(version=1, mission=MID, job="j", projection="events",
                                epoch="9007199254740993", generation="5", after=str(since),
                                through=str(end or since), terminal="94", message="93", outcome="text")
    return page


class Handler(fixture.Handler):
    def do_GET(self):
        url = urlparse(self.path)
        if url.path == PATH:
            query = parse_qs(url.query)
            key = "shadow_open" if query.get("recovery") == ["1"] else "legacy_open"
            fixture.COUNTS[key] = fixture.COUNTS.get(key, 0) + 1
            return self.send(bundle(query, self.server.legacy))
        if url.path == "/__kernel":
            return self.send(json.loads(CASES.read_text()))
        return super().do_GET()


if __name__ == "__main__":
    parser = ArgumentParser()
    parser.add_argument("--legacy", action="store_true")
    args = parser.parse_args()
    fixture.QUEUE.clear()
    fixture.SCHEDULE.clear()
    fixture.MISSIONS.clear()
    fixture.MISSIONS[MID] = MISSION
    fixture.QUEUE_EVENTS[MID] = ROWS
    with ThreadingHTTPServer(("127.0.0.1", 18766), Handler) as server:
        server.legacy = args.legacy
        server.serve_forever()

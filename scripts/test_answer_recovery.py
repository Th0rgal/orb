"""Contract tests for the terminal reference included in an authorized /open."""
import json
from pathlib import Path
import sqlite3
import unittest

QUERY = (Path(__file__).resolve().parents[1] / "lean/OrbCore/OrbCore/answer_recovery.sql").read_text()


class AnswerRecovery(unittest.TestCase):
    def setUp(self):
        self.db = sqlite3.connect(":memory:")
        self.addCleanup(self.db.close)
        self.db.executescript("""
            CREATE TABLE missions(id TEXT PRIMARY KEY, run_generation INTEGER, state_revision INTEGER,
                                  owner_epoch INTEGER, placement_job_id TEXT, status TEXT);
            CREATE TABLE mission_events(id INTEGER PRIMARY KEY, mission_id TEXT, seq INTEGER,
                                        event_type TEXT, payload TEXT);
            INSERT INTO missions VALUES ('m',9007199254740993,12,8,'j','completed');
        """)
        self.metadata = dict(answer_generation="9007199254740993", answer_job="j",
                             answer_sequence="93", answer_outcome="text")
        self.write(94, self.metadata)

    def write(self, seq, metadata, mid="m"):
        payload = json.dumps(dict(status="completed", content="never return this", metadata=metadata))
        self.db.execute("INSERT INTO mission_events VALUES(NULL,?,?,'mission_status_changed',?)",
                        (mid, seq, payload))

    def read(self):
        row = self.db.execute(QUERY, ("m", "9007199254740993", "12", "84", "80")).fetchone()
        return json.loads(row[0]) if row else None

    def test_terminal_beyond_page_does_not_certify_coverage_or_body(self):
        self.write(95, self.metadata, "other")
        self.assertEqual(self.read(), dict(version=1, mission="m", projection="events",
                         epoch="8", generation="9007199254740993", job="j", through="84",
                         after="80", terminal="94", outcome="text", message="93"))

    def test_revision_and_generation_must_match_detail(self):
        for column in ("state_revision", "run_generation", "owner_epoch"):
            with self.subTest(column=column):
                self.db.execute("SAVEPOINT change")
                self.db.execute(f"UPDATE missions SET {column}=0")
                self.assertIsNone(self.read())
                self.db.execute("ROLLBACK TO change")
                self.db.execute("RELEASE change")

    def test_newest_status_shadows_older_answer_even_when_unusable(self):
        for seq, meta in enumerate(({}, dict(self.metadata, answer_job="other"),
                                    dict(self.metadata, answer_generation="1")), 95):
            self.write(seq, meta)
            self.assertIsNone(self.read())
        self.db.execute("INSERT INTO mission_events VALUES(NULL,'m',100,'mission_status_changed','{')")
        self.assertIsNone(self.read())

    def test_explicit_no_output(self):
        self.write(95, dict(answer_generation=self.metadata["answer_generation"],
                            answer_job="j", answer_outcome="no_output"))
        self.assertIsNone(self.read()["message"])
        self.assertEqual(self.read()["outcome"], "no_output")


if __name__ == "__main__":
    unittest.main()

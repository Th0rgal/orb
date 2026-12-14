"""Check CI cache trimming and replay public CAS responses against the workflow."""
from copy import deepcopy
import json
import os
from pathlib import Path
import shlex
import sqlite3
import subprocess
import tempfile
import textwrap
import unittest

ROOT = Path(__file__).resolve().parents[1]
TREE = "be99622064c4aca9c9cc5e296adccc7307e8a4ce"
INDEX = "https://cas.lean.ci/v1/cas/repos/Th0rgal/orb/refs/master/latest.json"


class Trim(unittest.TestCase):
    def test_keep_live_worktrees_and_limit_unlinked_cache(self):
        workflow = (ROOT / ".github/workflows/ci.yml").read_text()
        commands = [shlex.split(line) for line in workflow.splitlines()
                    if line.lstrip().startswith("turbo-lean gc ")]
        # clap treats a bare -1 as an option. Omitting it enables age-based pruning.
        self.assertEqual(commands, [["turbo-lean", "gc", "--no-daemon",
                                     "--max-reclaimable-bytes", str(1 << 30),
                                     "--prune-worktrees-older-than-secs=-1"]])


# Reduced reports from job 151302170026. A push can reuse most blobs remotely.
PUSH = dict(status="pushed", transport="cas", tree=TREE, exported_actions=482, exported_blobs=1131,
            cas=dict(modules=482, blobs=1131, uploaded_blobs=59, reused_blobs=1072, already_published=False))
PULL = dict(status="pulled", source="cas", tree=TREE, imported_actions=482, imported_blobs=1131,
            verified_manifest_entries=0,
            cas=dict(manifest_modules=482, selected_modules=482, needed_blobs=1131,
                     downloaded_blobs=1131, reused_local_blobs=0))


class Readback(unittest.TestCase):
    def replay(self, replies, *, push=PUSH, pull=PULL, status=0, compare=False, change=None):
        workflow = (ROOT / ".github/workflows/ci.yml").read_text()
        script = workflow.split('cat "$stage/push.json"\n', 1)[1].split("\n\n  fmt:", 1)[0]
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            (root / "push.json").write_text(json.dumps(push) if isinstance(push, dict) else push)
            for i, reply in enumerate(replies):
                (root / str(i)).write_text(reply)
            if compare:
                (root / "scope.json").write_text(json.dumps({"actions": ["A", "B"]}))
                for directory, domain in (("publish", "trusted"), ("pull", "untrusted")):
                    (root / directory).mkdir()
                    with sqlite3.connect(root / directory / "state.db") as db:
                        db.executescript("""
                            CREATE TABLE actions(action_key,toolchain_githash,kind,status,trust_domain,duration_ms);
                            CREATE TABLE action_outputs(action_key,rel_path,blob_hash);
                            CREATE TABLE blobs(blob_hash,kind,size_bytes,trust_domain);
                        """)
                        for key in ("A", "B"):
                            db.execute("INSERT INTO actions VALUES (?, 'tool', 'module_unit', 'completed', ?, ?)",
                                       (key, domain, 20 if directory == "publish" else 10))
                            db.execute("INSERT INTO action_outputs VALUES (?, ?, ?)",
                                       (key, f".lake/build/lib/lean/{key}.olean", key.lower() * 64))
                            db.execute("INSERT INTO blobs VALUES (?, 'olean', 123, ?)", (key.lower() * 64, domain))
                        if directory == "pull" and change:
                            db.execute(change)
            client = root / "client"
            client.write_text("""#!/usr/bin/env bash
set -eu
echo pull >> calls
[[ "$*" == *"cache pull "*"--trust-domain untrusted" ]]
[[ -z ${ACTIONS_ID_TOKEN_REQUEST_TOKEN+x} && -z ${ACTIONS_ID_TOKEN_REQUEST_URL+x} ]]
[[ "$TURBO_LEAN_HOME" == "$RUNNER_TEMP"/orb-readback-* && -d "$TURBO_LEAN_HOME" ]]
if [[ -d pull ]]; then cp pull/state.db "$TURBO_LEAN_HOME/"; fi
echo "$REPORT"
exit "$STATUS"
""")
            client.chmod(0o700)
            shell = """
set -euo pipefail
stage=$PWD
args=(--branch master)
export TURBO_LEAN_HOME=publish
git() { echo "$HEAD_TREE"; }
sleep() { echo "$1" >> delays; }
curl() {
  [[ "${!#}" == "$INDEX" ]] || exit 1
  echo poll >> polls
  cat "$(( $(wc -l < polls) - 1 ))"
}
"""
            env = dict(PATH=os.environ["PATH"], HEAD_TREE=TREE, INDEX=INDEX,
                       RUNNER_TEMP=tmp, GITHUB_WORKSPACE=str(ROOT), CACHE_CLIENT=str(client), STATUS=str(status),
                       ACTIONS_ID_TOKEN_REQUEST_TOKEN="fixture", ACTIONS_ID_TOKEN_REQUEST_URL="fixture",
                       REPORT=json.dumps(pull) if isinstance(pull, dict) else pull)
            result = subprocess.run(["bash", "-c", shell + textwrap.dedent(script)],
                                    cwd=tmp, env=env, capture_output=True, text=True, timeout=5)
            self.assertEqual((root / "calls").read_text().splitlines(), ["pull"])
            self.assertEqual(len((root / "polls").read_text().splitlines()), len(replies))
            delays = root / "delays"
            self.assertEqual(delays.read_text().splitlines() if delays.exists() else [],
                             ["5", "15", "30", "45"][:len(replies) - 1])
            return result.returncode

    stale = json.dumps({"entries": [{"tree": TREE[:12]}]})
    current = json.dumps({"entries": [{"tree": "other"}, {"tree": TREE}]})

    def test_wait_for_full_tree(self):
        self.assertEqual(self.replay([self.stale, "invalid", self.current]), 0)

    def test_timeout_still_requires_client(self):
        self.assertEqual(self.replay([self.stale] * 5), 0)
        self.assertNotEqual(self.replay([self.stale] * 5, pull=dict(PULL, tree="other")), 0)

    def test_index_cannot_authorize_or_retry_a_bad_pull(self):
        for changes in (dict(status=1), dict(pull=dict(PULL, source="release")),
                        dict(push=dict(PUSH, transport="release")), dict(pull=dict(PULL, status="miss")),
                        dict(push=dict(PUSH, status="failed")), dict(push=dict(PUSH, tree=TREE[:12])),
                        dict(pull=dict(PULL, tree="other")), dict(push=dict(PUSH, tree="other"), pull=dict(PULL, tree="other"))):
            with self.subTest(changes=changes):
                self.assertNotEqual(self.replay([self.current], **changes), 0)

    def test_conflict_without_store_evidence_fails_even_with_matching_counts(self):
        conflict = dict(PUSH, cas=dict(PUSH["cas"], already_published=True))
        self.assertNotEqual(self.replay([self.current], push=conflict), 0)

    def test_conflict_requires_equivalent_action_outputs(self):
        push = dict(PUSH, exported_actions=2, exported_blobs=2,
                    cas=dict(modules=2, blobs=2, already_published=True))
        pull = dict(PULL, imported_actions=2, imported_blobs=2,
                    cas=dict(manifest_modules=2, selected_modules=2, needed_blobs=2,
                             downloaded_blobs=2, reused_local_blobs=0))

        def check(change=None, report=pull):
            return self.replay([self.current], push=push, pull=report, compare=True, change=change)

        self.assertEqual(check(), 0)
        self.assertNotEqual(check(report=dict(pull, imported_actions=1)), 0)
        for change in (
            "UPDATE action_outputs SET blob_hash=(SELECT b.blob_hash FROM blobs b "
            "WHERE b.blob_hash != action_outputs.blob_hash)",
            "UPDATE action_outputs SET action_key=CASE action_key WHEN 'A' THEN 'B' ELSE 'A' END",
            "UPDATE action_outputs SET rel_path='other.olean'",
            "UPDATE actions SET toolchain_githash='other'",
            "UPDATE blobs SET size_bytes=124",
            "UPDATE blobs SET trust_domain='trusted'",
            "DELETE FROM action_outputs WHERE action_key='A'",
        ):
            with self.subTest(change=change):
                self.assertNotEqual(check(change), 0)

    def test_conflict_flag_is_required_and_boolean(self):
        for flag in (None, 0, "false", "true"):
            push = dict(PUSH, cas=dict(PUSH["cas"], already_published=flag))
            self.assertNotEqual(self.replay([self.current], push=push), 0)

    def test_require_complete_clean_pull(self):
        for report, template, fields in (
            ("push", PUSH, ["exported_actions", "exported_blobs", "cas.modules", "cas.blobs"]),
            ("pull", PULL, ["imported_actions", "imported_blobs", "cas.manifest_modules", "cas.selected_modules",
                            "cas.needed_blobs", "cas.downloaded_blobs", "cas.reused_local_blobs"]),
        ):
            for field in fields:
                for value in (1, 0, "0", "1", None):
                    with self.subTest(report=report, field=field, value=value):
                        changed = deepcopy(template)
                        target = changed["cas"] if "." in field else changed
                        name = field.split(".")[-1]
                        if value == target[name]:
                            continue
                        if value is None:
                            del target[name]
                        else:
                            target[name] = value
                        self.assertNotEqual(self.replay([self.current], **{report: changed}), 0)

    def test_smaller_consistent_manifest_cannot_pass_as_the_published_one(self):
        partial = dict(PULL, imported_actions=481, imported_blobs=1129,
                       cas=dict(PULL["cas"], manifest_modules=481, selected_modules=481,
                                needed_blobs=1129, downloaded_blobs=1129))
        self.assertNotEqual(self.replay([self.current], pull=partial), 0)

    def test_even_matching_counts_must_be_positive_integers(self):
        for n in (0, -1, 1.5, "1", True, None):
            with self.subTest(n=n):
                push = dict(PUSH, exported_blobs=n, cas=dict(PUSH["cas"], blobs=n))
                pull = dict(PULL, imported_blobs=n, cas=dict(PULL["cas"], needed_blobs=n, downloaded_blobs=n))
                self.assertNotEqual(self.replay([self.current], push=push, pull=pull), 0)

    def test_require_one_complete_report_per_side(self):
        for side, report in (("push", PUSH), ("pull", PULL)):
            for contents in ("", "{", "null", "[]", "{}\n" + json.dumps(report)):
                with self.subTest(side=side, contents=contents):
                    self.assertNotEqual(self.replay([self.current], **{side: contents}), 0)


if __name__ == "__main__":
    unittest.main()

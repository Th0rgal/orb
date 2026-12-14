"""Check CI cache trimming and replay public CAS responses against the workflow."""
from copy import deepcopy
import json
import os
from pathlib import Path
import shlex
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
    def replay(self, replies, *, push=PUSH, pull=PULL, status=0):
        workflow = (ROOT / ".github/workflows/ci.yml").read_text()
        script = workflow.split('cat "$stage/push.json"\n', 1)[1].split("\n\n  fmt:", 1)[0]
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            (root / "push.json").write_text(json.dumps(push) if isinstance(push, dict) else push)
            for i, reply in enumerate(replies):
                (root / str(i)).write_text(reply)
            client = root / "client"
            client.write_text("""#!/usr/bin/env bash
set -eu
echo pull >> calls
[[ "$*" == *"cache pull "*"--trust-domain untrusted" ]]
[[ -z ${ACTIONS_ID_TOKEN_REQUEST_TOKEN+x} && -z ${ACTIONS_ID_TOKEN_REQUEST_URL+x} ]]
[[ "$TURBO_LEAN_HOME" == "$RUNNER_TEMP"/orb-readback-* && -d "$TURBO_LEAN_HOME" ]]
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
                       RUNNER_TEMP=tmp, CACHE_CLIENT=str(client), STATUS=str(status),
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

    def test_different_immutable_manifest_with_matching_counts(self):
        conflict = dict(PUSH, cas=dict(PUSH["cas"], already_published=True))
        self.assertNotEqual(self.replay([self.current], push=conflict), 0)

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

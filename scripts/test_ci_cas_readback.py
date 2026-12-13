"""Check CI cache trimming and replay public CAS responses against the workflow."""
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


class Readback(unittest.TestCase):
    def replay(self, replies, *, source="cas", tree=TREE, blobs=1, status=0):
        workflow = (ROOT / ".github/workflows/ci.yml").read_text()
        script = workflow.split('cat "$stage/push.json"\n', 1)[1].split("\n\n  fmt:", 1)[0]
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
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
                       REPORT=json.dumps(dict(source=source, tree=tree, cas=dict(downloaded_blobs=blobs))))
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
        self.assertNotEqual(self.replay([self.stale] * 5, tree="other"), 0)

    def test_index_cannot_authorize_or_retry_a_bad_pull(self):
        for changes in (dict(status=1), dict(source="release"), dict(tree="other"), dict(blobs=0), dict(blobs="1")):
            with self.subTest(changes=changes):
                self.assertNotEqual(self.replay([self.current], **changes), 0)


if __name__ == "__main__":
    unittest.main()

"""One Core instance never reads another instance's settings.

Prod and dev Core run on the same host. Each gets its environment from the files its own
systemd unit loads (`/etc/orb/environments/core.env` plus `prod.env` or `dev.env`). On 30 Nov
2026 dev read prod's legacy `/etc/open_agent/open_agent.env` and `cloud-agents-prod.env` through
a file fallback and sent node turns to prod's router. Core's Lean sources must not name any
instance's env file again; the runtime check lives in `StreamableMcpTests.lean`.
"""

import pathlib
import re
import unittest

ROOT = pathlib.Path(__file__).resolve().parent.parent
CORE_SOURCES = ["lean/OrbCore", "lean/OrbBin"]
# A string literal naming an instance's env file (comments may name them; tests may probe them).
INSTANCE_ENV_FILE = re.compile(
    r'"[^"]*(/etc/open_agent/|cloud-agents-(prod|dev)\.env|cli-proxy-management\.env|'
    r'/etc/orb/environments/|hermes-assistant\.env|/var/lib/hermes-assistant/)[^"]*"'
)


class InstanceEnvIsolation(unittest.TestCase):
    def test_core_names_no_instance_env_file(self):
        hits = []
        for base in CORE_SOURCES:
            for path in sorted((ROOT / base).rglob("*.lean")):
                if ".lake" in path.parts or path.stem.endswith(("Tests", "SelfTest")):
                    continue
                for n, line in enumerate(path.read_text(encoding="utf-8").splitlines(), 1):
                    if INSTANCE_ENV_FILE.search(line):
                        hits.append(f"{path.relative_to(ROOT)}:{n}: {line.strip()}")
        self.assertEqual(hits, [], "Core reads an instance env file; use the process environment")


if __name__ == "__main__":
    unittest.main()

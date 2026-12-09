"""Offline regression for switching and verifying the LeanUI package pin."""

import json
from pathlib import Path
import tempfile
import unittest
from unittest.mock import patch

from scripts import ensure_lean_ui as package


class LeanUiPackageTests(unittest.TestCase):
    def test_only_clean_pinned_checkout_is_reused(self):
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            seed = root / "lean-ui"
            seed.mkdir()
            package.git(seed, "init", "--quiet")
            (seed / "lean").mkdir()
            revisions = []
            for label in ("first", "second"):
                (seed / "lean/lakefile.lean").write_text(label)
                package.git(seed, "add", "lean/lakefile.lean")
                package.git(seed, "-c", "user.email=t@example.org", "-c", "user.name=Test",
                            "-c", "commit.gpgsign=false", "commit", "--quiet", "-m", label)
                revisions.append(package.git(seed, "rev-parse", "HEAD").stdout.strip())

            orb = root / "orb"
            orb.mkdir()
            package.git(orb, "init", "--quiet")
            manifest = orb / "lake-manifest.json"
            cache = orb / ".lake/packages/lean-ui"
            with patch.object(package, "ROOT", orb):
                for revision in revisions:
                    manifest.write_text(json.dumps({"packages": [
                        {"type": "git", "name": "«lean-ui»", "rev": revision}
                    ]}))
                    package.materialize(orb)
                    self.assertEqual(package.git(cache, "rev-parse", "HEAD").stdout.strip(), revision)

                (cache / "lean/lakefile.lean").write_text("local edits")
                with self.assertRaisesRegex(SystemExit, "Local changes"):
                    package.materialize(orb)
                self.assertEqual((cache / "lean/lakefile.lean").read_text(), "local edits")
                (cache / ".git").rename(root / "metadata")
                with self.assertRaisesRegex(SystemExit, "Cannot verify"):
                    package.materialize(orb)

                manifest.write_text(json.dumps({"packages": [{"type": "path", "name": "«lean-ui»"}]}))
                package.materialize(orb)
                self.assertEqual((cache / "lean/lakefile.lean").read_text(), "local edits")

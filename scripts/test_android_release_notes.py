"""Android release notes stay well under GitHub's 125,000-character HTTP 422 limit."""
from pathlib import Path
import tempfile
import unittest

import android_release_notes as arn


class AndroidReleaseNotesTest(unittest.TestCase):
    def test_reads_gradle_properties_and_bounds_huge_changelog(self):
        with tempfile.TemporaryDirectory() as tmp:
            props = Path(tmp) / "gradle.properties"
            props.write_text("orbVersionCode=124\norbVersionName=1.108.3\n", encoding="utf-8")
            self.assertEqual(arn.read_gradle_version(props), ("1.108.3", "124"))

        huge_commits = [f"deadbeef{i:04d} {'x' * 900}" for i in range(400)]
        notes = arn.build_release_notes(
            tag="android-v1.108.3",
            repo="Th0rgal/orb",
            sha="4bb48b5036225680470c8be71ec5a89a08a45f03",
            version_name="1.108.3",
            version_code="124",
            prev_tag="android-v1.21.1",
            android_commits=huge_commits,
        )
        self.assertLessEqual(len(notes), arn.MAX_RELEASE_NOTES_CHARS)
        self.assertLess(len(notes), 125_000)
        self.assertIn("https://github.com/Th0rgal/orb/compare/android-v1.21.1...android-v1.108.3", notes)
        self.assertIn("1.108.3", notes)


if __name__ == "__main__":
    unittest.main()

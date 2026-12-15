#!/usr/bin/env python3
"""Generate bounded GitHub Release notes for Android APK releases.

GitHub's Releases API rejects bodies over 125,000 characters (HTTP 422), which
broke `--generate-notes` when many commits accumulated between Android tags.
"""
from __future__ import annotations

import argparse
from pathlib import Path
import subprocess

MAX_RELEASE_NOTES_CHARS = 90_000
MAX_COMMIT_LINES = 150


def read_gradle_version(gradle_props: Path) -> tuple[str, str]:
    version_name = ""
    version_code = ""
    for raw in gradle_props.read_text(encoding="utf-8").splitlines():
        line = raw.strip()
        if line.startswith("orbVersionName="):
            version_name = line.split("=", 1)[1].strip()
        elif line.startswith("orbVersionCode="):
            version_code = line.split("=", 1)[1].strip()
    return version_name, version_code


def previous_android_tag(current_tag: str, git_dir: Path) -> str:
    proc = subprocess.run(
        ["git", "-C", str(git_dir), "tag", "--list", "android-v*", "--sort=-creatordate"],
        capture_output=True,
        text=True,
        check=False,
    )
    for raw in proc.stdout.splitlines():
        cand = raw.strip()
        if cand and cand != current_tag:
            return cand
    return ""


def build_release_notes(
    *,
    tag: str,
    repo: str,
    sha: str,
    version_name: str,
    version_code: str,
    prev_tag: str,
    android_commits: list[str],
    max_chars: int = MAX_RELEASE_NOTES_CHARS,
) -> str:
    header = [f"## Orb Android `{tag}`", ""]
    meta = []
    if version_name:
        meta.append(f"- **Version:** `{version_name}`" + (f" (`versionCode {version_code}`)" if version_code else ""))
    if sha:
        meta.append(f"- **Commit:** `{sha[:12]}`")
    if prev_tag and repo:
        meta.append(f"- **Full Changelog:** https://github.com/{repo}/compare/{prev_tag}...{tag}")
    if meta:
        header.extend(meta)
        header.append("")

    shown = android_commits[:MAX_COMMIT_LINES]
    body_lines = list(header)
    if shown:
        body_lines.append("### Android & Shared Kernel Changes")
        body_lines.append("")
        for entry in shown:
            body_lines.append(f"- {entry}")
        if len(android_commits) > len(shown):
            body_lines.append(f"- …and {len(android_commits) - len(shown)} earlier commit(s).")
        body_lines.append("")

    text = "\n".join(body_lines).strip() + "\n"
    if len(text) <= max_chars:
        return text
    suffix = "\n\n_(Release notes truncated to stay within GitHub's size limit.)_\n"
    return text[: max(0, max_chars - len(suffix))].rstrip() + suffix


def collect_android_commits(git_dir: Path, prev_tag: str, head_ref: str = "HEAD") -> list[str]:
    rev_range = f"{prev_tag}..{head_ref}" if prev_tag else f"-n{MAX_COMMIT_LINES}"
    cmd = ["git", "-C", str(git_dir), "log", "--oneline", "--no-merges"]
    if prev_tag:
        cmd.append(rev_range)
    else:
        cmd.extend(["-n", str(MAX_COMMIT_LINES)])
    cmd.extend(["--", "android_dashboard", "shared/orb-spec"])
    proc = subprocess.run(cmd, capture_output=True, text=True, check=False)
    return [line.strip() for line in proc.stdout.splitlines() if line.strip()]


def main() -> int:
    ap = argparse.ArgumentParser(description=__doc__)
    ap.add_argument("--tag", required=True)
    ap.add_argument("--repo", default="Th0rgal/orb")
    ap.add_argument("--sha", default="")
    ap.add_argument("--repo-root", default=".")
    ap.add_argument("--output", required=True)
    args = ap.parse_args()

    root = Path(args.repo_root).resolve()
    props = root / "android_dashboard" / "gradle.properties"
    version_name, version_code = read_gradle_version(props) if props.exists() else ("", "")
    prev_tag = previous_android_tag(args.tag, root)
    commits = collect_android_commits(root, prev_tag)
    notes = build_release_notes(
        tag=args.tag,
        repo=args.repo,
        sha=args.sha,
        version_name=version_name,
        version_code=version_code,
        prev_tag=prev_tag,
        android_commits=commits,
    )
    Path(args.output).write_text(notes, encoding="utf-8")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())

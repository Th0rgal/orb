#!/usr/bin/env python3
"""Provision an Attack Compute ARM64 sandbox to run Orb Demo E2E & media capture.

Stdlib-only Python 3 CLI. Supports `--dry-run` for local/CI verification without
network access or secrets, and always deletes provisioned sandboxes in a
`finally:` block.
"""

from __future__ import annotations

import argparse
import base64
import json
import os
import shlex
import sys
import time
import urllib.error
import urllib.parse
import urllib.request
from dataclasses import dataclass
from pathlib import Path
from typing import Any, Callable, Mapping

DEFAULT_API_BASE = "https://app.attackcompute.ai/api/v1/sandboxes"
API_KEY_ENV = "ATTACKCOMPUTER_API_KEY"
API_BASE_ENV = "ATTACKCOMPUTE_API_BASE"
DEFAULT_REPO_URL = "https://github.com/Th0rgal/orb.git"
DEFAULT_ARTIFACTS = (
    "orb-desktop.webp",
    "orb-providers.webp",
    "orb-setup.webp",
    "orb-showcase.mp4",
)
REMOTE_ARTIFACT_DIR = "/tmp/orb-demo-artifacts"


@dataclass(frozen=True)
class RunConfig:
    api_base: str = DEFAULT_API_BASE
    preset: str = "showcase"
    mode: str = "auto"  # "auto" | "wayland" | "playwright"
    repo_url: str = DEFAULT_REPO_URL
    git_ref: str = "master"
    out_dir: Path = Path("artifacts/arm64-demo")
    vcpus: int = 4
    memory_mb: int = 8192
    ttl_seconds: int = 1800
    image: str = "omarchnix-arm64"
    skip_video: bool = False
    dry_run: bool = False
    poll_interval_s: float = 3.0
    ready_timeout_s: float = 300.0


def validate_env(env: Mapping[str, str], *, dry_run: bool) -> str | None:
    """Validate required environment variables without leaking secret values."""
    if dry_run:
        return None
    raw = env.get(API_KEY_ENV, "")
    api_key = raw.strip() if isinstance(raw, str) else ""
    if not api_key:
        raise ValueError(
            f"Missing required environment variable {API_KEY_ENV}. "
            "Export a valid Attack Compute API key or pass --dry-run."
        )
    return api_key


def resolve_api_base(cli_value: str | None, env: Mapping[str, str]) -> str:
    base = (cli_value or env.get(API_BASE_ENV) or DEFAULT_API_BASE).strip()
    parsed = urllib.parse.urlparse(base)
    if parsed.scheme not in {"http", "https"} or not parsed.netloc:
        raise ValueError(f"Invalid Attack Compute API base URL: {base!r}")
    return base.rstrip("/")


def build_create_payload(cfg: RunConfig) -> dict[str, Any]:
    """Construct the Attack Compute ARM64 sandbox creation payload."""
    if cfg.vcpus <= 0:
        raise ValueError("vcpus must be positive")
    if cfg.memory_mb < 1024:
        raise ValueError("memory_mb must be at least 1024")
    if cfg.ttl_seconds < 60:
        raise ValueError("ttl_seconds must be at least 60")
    if cfg.mode not in {"auto", "wayland", "playwright"}:
        raise ValueError(f"Unsupported mode: {cfg.mode!r}")

    return {
        "name": f"orb-demo-{cfg.preset}-arm64",
        "arch": "arm64",
        "image": cfg.image,
        "vcpus": cfg.vcpus,
        "memory_mb": cfg.memory_mb,
        "ttl_seconds": cfg.ttl_seconds,
        "metadata": {
            "purpose": "orb-demo-e2e-and-showcase-media",
            "preset": cfg.preset,
            "mode": cfg.mode,
            "git_ref": cfg.git_ref,
        },
    }


def expected_artifacts(cfg: RunConfig) -> list[str]:
    if cfg.skip_video:
        return [name for name in DEFAULT_ARTIFACTS if not name.endswith(".mp4")]
    return list(DEFAULT_ARTIFACTS)


def build_bootstrap_script(cfg: RunConfig) -> str:
    """Build the shell script executed inside the ARM64 sandbox."""
    repo_url = shlex.quote(cfg.repo_url)
    git_ref = shlex.quote(cfg.git_ref)
    preset = shlex.quote(cfg.preset)
    mode = shlex.quote(cfg.mode)
    art_dir = shlex.quote(REMOTE_ARTIFACT_DIR)
    skip_video_flag = " --skip-video" if cfg.skip_video else ""

    return f"""set -euo pipefail
mkdir -p {art_dir}
rm -rf /tmp/orb-src
git clone --depth 1 --branch {git_ref} {repo_url} /tmp/orb-src
cd /tmp/orb-src

export XDG_RUNTIME_DIR="${{XDG_RUNTIME_DIR:-/tmp/xdg-runtime}}"
mkdir -p "$XDG_RUNTIME_DIR"
chmod 700 "$XDG_RUNTIME_DIR"
export WLR_BACKENDS=headless
export WLR_LIBINPUT_NO_DEVICES=1
export LIBGL_ALWAYS_SOFTWARE=1

MODE={mode}
if [[ "$MODE" == "wayland" || ( "$MODE" == "auto" && -x "$(command -v orb-desktop || true)" ) ]]; then
  echo "[arm64-vm] Launching headless Wayland/Omarchnix capture for orb-desktop --demo={cfg.preset}"
  if command -v cage >/dev/null 2>&1; then
    cage -s -- orb-desktop --demo={preset} --capture-dir={art_dir}
  elif command -v weston >/dev/null 2>&1; then
    weston --backend=headless-backend.so --width=1440 --height=900 --socket=wayland-orb &
    WESTON_PID=$!
    trap 'kill "$WESTON_PID" 2>/dev/null || true' EXIT
    WAYLAND_DISPLAY=wayland-orb orb-desktop --demo={preset} --capture-dir={art_dir}
  else
    echo "[arm64-vm] No headless Wayland compositor found; falling back to WPE/Playwright capture"
    MODE="playwright"
  fi
fi

if [[ "$MODE" == "playwright" || "$MODE" == "auto" ]]; then
  echo "[arm64-vm] Running deterministic Demo E2E and Playwright media capture"
  pnpm --dir orb install --frozen-lockfile
  pnpm --dir orb exec playwright install --with-deps chromium
  pnpm --dir orb test:demo
  pnpm --dir orb build
  node orb/scripts/capture-showcase.mjs --out-dir {art_dir} --no-sync-docs{skip_video_flag}
fi

ls -la {art_dir}
"""


class AttackComputeClient:
    """Minimal stdlib HTTP client for Attack Compute sandboxes API."""

    def __init__(
        self,
        api_base: str,
        api_key: str,
        *,
        opener: Callable[..., Any] | None = None,
        timeout_s: float = 60.0,
    ) -> None:
        self.api_base = api_base.rstrip("/")
        self.api_key = api_key
        self._opener = opener or urllib.request.urlopen
        self.timeout_s = timeout_s

    def _headers(self, *, content_type: str | None = "application/json") -> dict[str, str]:
        headers = {
            "Authorization": f"Bearer {self.api_key}",
            "Accept": "application/json",
            "User-Agent": "orb-demo-arm64-runner/1.0",
        }
        if content_type:
            headers["Content-Type"] = content_type
        return headers

    def _request_json(
        self,
        method: str,
        url: str,
        payload: dict[str, Any] | None = None,
        *,
        timeout_s: float | None = None,
    ) -> dict[str, Any]:
        data = json.dumps(payload).encode("utf-8") if payload is not None else None
        req = urllib.request.Request(
            url,
            data=data,
            headers=self._headers(content_type="application/json" if data is not None else None),
            method=method,
        )
        with self._opener(req, timeout=timeout_s or self.timeout_s) as resp:
            raw = resp.read()
        if not raw:
            return {}
        return json.loads(raw.decode("utf-8"))

    def create_sandbox(self, payload: dict[str, Any]) -> dict[str, Any]:
        return self._request_json("POST", self.api_base, payload)

    def get_sandbox(self, sandbox_id: str) -> dict[str, Any]:
        return self._request_json("GET", f"{self.api_base}/{urllib.parse.quote(sandbox_id, safe='')}")

    def exec_command(
        self,
        sandbox_id: str,
        command: str,
        *,
        timeout_seconds: int = 900,
    ) -> dict[str, Any]:
        url = f"{self.api_base}/{urllib.parse.quote(sandbox_id, safe='')}/exec"
        return self._request_json(
            "POST",
            url,
            {"command": ["bash", "-lc", command], "timeout_seconds": timeout_seconds},
            timeout_s=float(timeout_seconds) + 30.0,
        )

    def harvest_file(self, sandbox_id: str, remote_path: str) -> bytes:
        qs = urllib.parse.urlencode({"path": remote_path})
        url = f"{self.api_base}/{urllib.parse.quote(sandbox_id, safe='')}/files?{qs}"
        req = urllib.request.Request(
            url,
            headers={
                "Authorization": f"Bearer {self.api_key}",
                "Accept": "application/octet-stream, application/json",
                "User-Agent": "orb-demo-arm64-runner/1.0",
            },
            method="GET",
        )
        with self._opener(req, timeout=self.timeout_s) as resp:
            raw = resp.read()
            ctype = resp.headers.get("Content-Type", "") if hasattr(resp, "headers") and resp.headers else ""
        if "application/json" in ctype:
            parsed = json.loads(raw.decode("utf-8"))
            if "content_base64" in parsed:
                return base64.b64decode(parsed["content_base64"])
            if "content" in parsed and isinstance(parsed["content"], str):
                return parsed["content"].encode("utf-8")
        return raw

    def delete_sandbox(self, sandbox_id: str) -> None:
        url = f"{self.api_base}/{urllib.parse.quote(sandbox_id, safe='')}"
        self._request_json("DELETE", url)


def wait_for_sandbox_ready(
    client: AttackComputeClient,
    sandbox_id: str,
    *,
    timeout_s: float = 300.0,
    poll_interval_s: float = 3.0,
    sleep_fn: Callable[[float], None] = time.sleep,
    clock_fn: Callable[[], float] = time.monotonic,
) -> dict[str, Any]:
    deadline = clock_fn() + timeout_s
    while True:
        info = client.get_sandbox(sandbox_id)
        status = str(info.get("status", "")).lower()
        if status in {"running", "ready"}:
            return info
        if status in {"failed", "error", "terminated", "deleted"}:
            raise RuntimeError(f"Sandbox {sandbox_id} entered terminal status {status!r}")
        if clock_fn() >= deadline:
            raise TimeoutError(f"Timed out waiting for sandbox {sandbox_id} (last status: {status!r})")
        sleep_fn(poll_interval_s)


def run_arm64_demo(
    cfg: RunConfig,
    *,
    env: Mapping[str, str] | None = None,
    client: AttackComputeClient | None = None,
    sleep_fn: Callable[[float], None] = time.sleep,
) -> dict[str, Any]:
    """Execute or dry-run the ARM64 Attack Compute demo workflow."""
    env_map = os.environ if env is None else env
    api_key = validate_env(env_map, dry_run=cfg.dry_run)
    payload = build_create_payload(cfg)
    bootstrap_script = build_bootstrap_script(cfg)
    artifacts = expected_artifacts(cfg)

    if cfg.dry_run:
        return {
            "dry_run": True,
            "endpoint": cfg.api_base,
            "create_payload": payload,
            "bootstrap_script": bootstrap_script,
            "remote_artifact_dir": REMOTE_ARTIFACT_DIR,
            "expected_artifacts": artifacts,
            "out_dir": str(cfg.out_dir),
            "cleanup_method": "DELETE",
        }

    assert api_key is not None
    active_client = client or AttackComputeClient(cfg.api_base, api_key)
    created = active_client.create_sandbox(payload)
    sandbox_id = str(created.get("id") or created.get("sandbox_id") or "").strip()
    if not sandbox_id:
        raise RuntimeError(f"Attack Compute create_sandbox response missing sandbox id: {created!r}")

    harvested: list[str] = []
    try:
        wait_for_sandbox_ready(
            active_client,
            sandbox_id,
            timeout_s=cfg.ready_timeout_s,
            poll_interval_s=cfg.poll_interval_s,
            sleep_fn=sleep_fn,
        )

        exec_result = active_client.exec_command(sandbox_id, bootstrap_script)
        exit_code = int(exec_result.get("exit_code", 0))
        if exit_code != 0:
            stderr = str(exec_result.get("stderr", "")).strip()
            raise RuntimeError(
                f"ARM64 sandbox command failed with exit code {exit_code}"
                + (f": {stderr}" if stderr else "")
            )

        cfg.out_dir.mkdir(parents=True, exist_ok=True)
        for name in artifacts:
            remote_path = f"{REMOTE_ARTIFACT_DIR}/{name}"
            blob = active_client.harvest_file(sandbox_id, remote_path)
            if not blob:
                raise RuntimeError(f"Harvested empty artifact from sandbox: {remote_path}")
            dest = cfg.out_dir / name
            dest.write_bytes(blob)
            harvested.append(str(dest))
    finally:
        active_client.delete_sandbox(sandbox_id)

    return {
        "dry_run": False,
        "sandbox_id": sandbox_id,
        "deleted": True,
        "harvested": harvested,
    }


def build_arg_parser() -> argparse.ArgumentParser:
    parser = argparse.ArgumentParser(
        description="Provision an Attack Compute ARM64 sandbox for Orb Demo E2E and showcase media capture."
    )
    parser.add_argument("--api-base", default=None, help=f"Attack Compute sandboxes API URL (default: {DEFAULT_API_BASE})")
    parser.add_argument("--preset", default="showcase", help="Demo preset to capture (default: showcase)")
    parser.add_argument("--mode", choices=("auto", "wayland", "playwright"), default="auto", help="Capture backend mode")
    parser.add_argument("--repo-url", default=DEFAULT_REPO_URL, help="Git repository URL to clone inside the sandbox")
    parser.add_argument("--git-ref", default="master", help="Git branch/ref to test (default: master)")
    parser.add_argument("--out-dir", type=Path, default=Path("artifacts/arm64-demo"), help="Local directory for harvested artifacts")
    parser.add_argument("--vcpus", type=int, default=4, help="ARM64 sandbox vCPU count (default: 4)")
    parser.add_argument("--memory-mb", type=int, default=8192, help="ARM64 sandbox RAM in MiB (default: 8192)")
    parser.add_argument("--ttl-seconds", type=int, default=1800, help="Sandbox safety TTL in seconds (default: 1800)")
    parser.add_argument("--image", default="omarchnix-arm64", help="Sandbox image name (default: omarchnix-arm64)")
    parser.add_argument("--skip-video", action="store_true", help="Skip showcase video recording and harvest")
    parser.add_argument("--dry-run", action="store_true", help="Print request payload and commands without calling the API")
    return parser


def main(argv: list[str] | None = None, *, env: Mapping[str, str] | None = None) -> int:
    parser = build_arg_parser()
    args = parser.parse_args(argv)
    env_map = os.environ if env is None else env

    try:
        api_base = resolve_api_base(args.api_base, env_map)
        cfg = RunConfig(
            api_base=api_base,
            preset=args.preset,
            mode=args.mode,
            repo_url=args.repo_url,
            git_ref=args.git_ref,
            out_dir=args.out_dir,
            vcpus=args.vcpus,
            memory_mb=args.memory_mb,
            ttl_seconds=args.ttl_seconds,
            image=args.image,
            skip_video=args.skip_video,
            dry_run=args.dry_run,
        )
        result = run_arm64_demo(cfg, env=env_map)
    except Exception as exc:
        print(f"error: {exc}", file=sys.stderr)
        return 1

    print(json.dumps(result, indent=2, sort_keys=True))
    return 0


if __name__ == "__main__":
    raise SystemExit(main())

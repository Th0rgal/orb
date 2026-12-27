"""Unit tests for scripts/run_demo_arm64_vm.py (stdlib unittest, no network/secrets)."""

from __future__ import annotations

import base64
import io
import json
import sys
import tempfile
import unittest
from contextlib import redirect_stderr, redirect_stdout
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent))
import run_demo_arm64_vm as runner  # noqa: E402


class FakeResponse:
    def __init__(self, body: bytes, content_type: str = "application/json") -> None:
        self._body = body
        self.headers = {"Content-Type": content_type}

    def read(self) -> bytes:
        return self._body

    def __enter__(self) -> "FakeResponse":
        return self

    def __exit__(self, *_args: object) -> None:
        return None


class RunDemoArm64VmTests(unittest.TestCase):
    def test_dry_run_requires_no_secrets_and_no_network(self) -> None:
        stdout = io.StringIO()
        stderr = io.StringIO()
        with redirect_stdout(stdout), redirect_stderr(stderr):
            rc = runner.main(["--dry-run", "--preset", "showcase", "--skip-video"], env={})
        self.assertEqual(rc, 0, stderr.getvalue())
        plan = json.loads(stdout.getvalue())
        self.assertTrue(plan["dry_run"])
        self.assertEqual(plan["endpoint"], runner.DEFAULT_API_BASE)
        self.assertEqual(plan["create_payload"]["arch"], "arm64")
        self.assertEqual(plan["create_payload"]["metadata"]["preset"], "showcase")
        self.assertEqual(plan["cleanup_method"], "DELETE")
        self.assertNotIn("orb-showcase.mp4", plan["expected_artifacts"])
        self.assertIn("--skip-video", plan["bootstrap_script"])

    def test_env_validation_fails_without_api_key(self) -> None:
        with self.assertRaises(ValueError) as ctx:
            runner.validate_env({}, dry_run=False)
        self.assertIn(runner.API_KEY_ENV, str(ctx.exception))

        with self.assertRaises(ValueError):
            runner.validate_env({runner.API_KEY_ENV: "   "}, dry_run=False)

        stdout = io.StringIO()
        stderr = io.StringIO()
        with redirect_stdout(stdout), redirect_stderr(stderr):
            rc = runner.main([], env={})
        self.assertEqual(rc, 1)
        self.assertIn(runner.API_KEY_ENV, stderr.getvalue())

    def test_request_payload_construction_and_validation(self) -> None:
        cfg = runner.RunConfig(
            preset="stress",
            mode="wayland",
            git_ref="ci/test-branch",
            vcpus=8,
            memory_mb=16384,
            ttl_seconds=2400,
            image="omarchnix-arm64-next",
        )
        payload = runner.build_create_payload(cfg)
        self.assertEqual(payload["name"], "orb-demo-stress-arm64")
        self.assertEqual(payload["arch"], "arm64")
        self.assertEqual(payload["image"], "omarchnix-arm64-next")
        self.assertEqual(payload["vcpus"], 8)
        self.assertEqual(payload["memory_mb"], 16384)
        self.assertEqual(payload["ttl_seconds"], 2400)
        self.assertEqual(
            payload["metadata"],
            {
                "purpose": "orb-demo-e2e-and-showcase-media",
                "preset": "stress",
                "mode": "wayland",
                "git_ref": "ci/test-branch",
            },
        )

        with self.assertRaises(ValueError):
            runner.build_create_payload(runner.RunConfig(vcpus=0))
        with self.assertRaises(ValueError):
            runner.build_create_payload(runner.RunConfig(memory_mb=512))
        with self.assertRaises(ValueError):
            runner.build_create_payload(runner.RunConfig(ttl_seconds=10))

    def test_cleanup_on_exec_failure_always_deletes_sandbox(self) -> None:
        calls: list[tuple[str, str]] = []

        def fake_opener(req, timeout=60.0):  # noqa: ANN001, ARG001
            calls.append((req.get_method(), req.full_url))
            if req.get_method() == "POST" and req.full_url.endswith("/sandboxes"):
                self.assertEqual(req.headers.get("Authorization"), "Bearer test-token")
                return FakeResponse(json.dumps({"id": "sbx-fail-123"}).encode("utf-8"))
            if req.get_method() == "GET" and req.full_url.endswith("/sandboxes/sbx-fail-123"):
                return FakeResponse(json.dumps({"id": "sbx-fail-123", "status": "running"}).encode("utf-8"))
            if req.get_method() == "POST" and req.full_url.endswith("/sandboxes/sbx-fail-123/exec"):
                return FakeResponse(
                    json.dumps({"exit_code": 2, "stderr": "playwright failed"}).encode("utf-8")
                )
            if req.get_method() == "DELETE" and req.full_url.endswith("/sandboxes/sbx-fail-123"):
                return FakeResponse(b"")
            raise AssertionError(f"Unexpected request: {req.get_method()} {req.full_url}")

        with tempfile.TemporaryDirectory() as tmp:
            cfg = runner.RunConfig(out_dir=Path(tmp), poll_interval_s=0.0)
            client = runner.AttackComputeClient(cfg.api_base, "test-token", opener=fake_opener)
            with self.assertRaises(RuntimeError) as ctx:
                runner.run_arm64_demo(
                    cfg,
                    env={runner.API_KEY_ENV: "test-token"},
                    client=client,
                    sleep_fn=lambda _s: None,
                )
            self.assertIn("exit code 2", str(ctx.exception))

        self.assertEqual(
            calls,
            [
                ("POST", runner.DEFAULT_API_BASE),
                ("GET", f"{runner.DEFAULT_API_BASE}/sbx-fail-123"),
                ("POST", f"{runner.DEFAULT_API_BASE}/sbx-fail-123/exec"),
                ("DELETE", f"{runner.DEFAULT_API_BASE}/sbx-fail-123"),
            ],
        )

    def test_cleanup_on_harvest_exception_always_deletes_sandbox(self) -> None:
        deleted: list[str] = []

        def fake_opener(req, timeout=60.0):  # noqa: ANN001, ARG001
            if req.get_method() == "POST" and req.full_url.endswith("/sandboxes"):
                return FakeResponse(json.dumps({"id": "sbx-harvest-99"}).encode("utf-8"))
            if req.get_method() == "GET" and req.full_url.endswith("/sandboxes/sbx-harvest-99"):
                return FakeResponse(json.dumps({"id": "sbx-harvest-99", "status": "ready"}).encode("utf-8"))
            if req.get_method() == "POST" and req.full_url.endswith("/sandboxes/sbx-harvest-99/exec"):
                return FakeResponse(json.dumps({"exit_code": 0}).encode("utf-8"))
            if req.get_method() == "GET" and "/files?" in req.full_url:
                raise RuntimeError("simulated harvest disconnect")
            if req.get_method() == "DELETE" and req.full_url.endswith("/sandboxes/sbx-harvest-99"):
                deleted.append("sbx-harvest-99")
                return FakeResponse(b"")
            raise AssertionError(f"Unexpected request: {req.get_method()} {req.full_url}")

        with tempfile.TemporaryDirectory() as tmp:
            cfg = runner.RunConfig(out_dir=Path(tmp), poll_interval_s=0.0)
            client = runner.AttackComputeClient(cfg.api_base, "test-token", opener=fake_opener)
            with self.assertRaises(RuntimeError):
                runner.run_arm64_demo(
                    cfg,
                    env={runner.API_KEY_ENV: "test-token"},
                    client=client,
                    sleep_fn=lambda _s: None,
                )

        self.assertEqual(deleted, ["sbx-harvest-99"])

    def test_happy_path_harvests_artifacts_and_deletes_sandbox(self) -> None:
        poll_count = 0

        def fake_opener(req, timeout=60.0):  # noqa: ANN001, ARG001
            nonlocal poll_count
            if req.get_method() == "POST" and req.full_url.endswith("/sandboxes"):
                return FakeResponse(json.dumps({"id": "sbx-ok-1"}).encode("utf-8"))
            if req.get_method() == "GET" and req.full_url.endswith("/sandboxes/sbx-ok-1"):
                poll_count += 1
                status = "provisioning" if poll_count == 1 else "running"
                return FakeResponse(json.dumps({"id": "sbx-ok-1", "status": status}).encode("utf-8"))
            if req.get_method() == "POST" and req.full_url.endswith("/sandboxes/sbx-ok-1/exec"):
                return FakeResponse(json.dumps({"exit_code": 0}).encode("utf-8"))
            if req.get_method() == "GET" and "/files?" in req.full_url:
                payload = {"content_base64": base64.b64encode(b"FAKE-MEDIA-BYTES").decode("ascii")}
                return FakeResponse(json.dumps(payload).encode("utf-8"), content_type="application/json")
            if req.get_method() == "DELETE" and req.full_url.endswith("/sandboxes/sbx-ok-1"):
                return FakeResponse(b"")
            raise AssertionError(f"Unexpected request: {req.get_method()} {req.full_url}")

        with tempfile.TemporaryDirectory() as tmp:
            out_dir = Path(tmp) / "out"
            cfg = runner.RunConfig(out_dir=out_dir, skip_video=True, poll_interval_s=0.0)
            client = runner.AttackComputeClient(cfg.api_base, "test-token", opener=fake_opener)
            result = runner.run_arm64_demo(
                cfg,
                env={runner.API_KEY_ENV: "test-token"},
                client=client,
                sleep_fn=lambda _s: None,
            )

            self.assertTrue(result["deleted"])
            self.assertEqual(result["sandbox_id"], "sbx-ok-1")
            self.assertEqual(len(result["harvested"]), 3)
            for name in ("orb-desktop.webp", "orb-providers.webp", "orb-setup.webp"):
                self.assertEqual((out_dir / name).read_bytes(), b"FAKE-MEDIA-BYTES")


if __name__ == "__main__":
    unittest.main()

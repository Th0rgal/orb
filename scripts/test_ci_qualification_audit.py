import contextlib
from datetime import datetime, timedelta, timezone
import io
import json
import os
from pathlib import Path
import tempfile
import unittest
from unittest.mock import patch
import zipfile

if __package__:
    from . import ci_qualification_audit as audit
else:
    import ci_qualification_audit as audit


class Qualification(unittest.TestCase):
    def setUp(self):
        tmp = tempfile.TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        self.root = Path(tmp.name)
        self.cold, self.warm = self.root / "cold", self.root / "warm"
        self.receipt = dict(version=audit.ci_plan.RECEIPT_VERSION, workflow="ci", repository="Th0rgal/orb",
                            run_attempt=1, jobs=["orb-desktop-shell", "orb-unit"], unaffected=[],
                            tree_hash="a" * 40, desktop_build_hash="b" * 64, orb_build_hash="c" * 64,
                            domain_hashes={"desktop_native": "d" * 64})
        self.info = dict(toolchain_hash="e" * 40, target="Linux-X64-ubuntu24")
        for index, directory in enumerate((self.cold, self.warm)):
            bins = directory / "bin"
            bins.mkdir(parents=True)
            for name in audit.cache.BINS:
                (bins / name).write_bytes(name.encode())
                (bins / name).chmod(0o755)
            receipt = dict(self.receipt, run_id=str(index + 1), desktop_run_id=str(index + 1))
            if index:
                receipt["jobs"].reverse()
            (directory / "verified.json").write_text(json.dumps(receipt))
            (directory / "qualification.json").write_text(json.dumps(dict(self.info, mode=directory.name)))

    def test_compare_receipts_and_actual_outputs(self):
        self.assertEqual(audit.compare(self.cold, self.warm)["tree_hash"], self.receipt["tree_hash"])
        for name, changes in [
            ("verified", [{"run_id": "1", "desktop_run_id": "1"}, {"desktop_run_id": "1"},
                          {"jobs": []}, {"jobs": ["orb-unit"]}, {"tree_hash": "1" * 40},
                          {"domain_hashes": {}}, {"desktop_build_hash": "9" * 64}, {"orb_build_hash": None}]),
            ("qualification", [{"mode": "cold"}, {"toolchain_hash": "f" * 40}, {"target": "Linux-ARM64-ubuntu24"}]),
        ]:
            path = self.warm / f"{name}.json"
            original = json.loads(path.read_text())
            for change in changes:
                with self.subTest(change=change), self.assertRaises(ValueError):
                    path.write_text(json.dumps(original | change))
                    audit.compare(self.cold, self.warm)
            path.write_text(json.dumps(original))
        binary = self.warm / "bin" / audit.cache.BINS[-1]
        binary.write_bytes(b"changed")
        with self.assertRaisesRegex(ValueError, "outputs"):
            audit.compare(self.cold, self.warm)
        binary.unlink()
        with self.assertRaisesRegex(ValueError, "inventory"):
            audit.compare(self.cold, self.warm)

    def test_corruption_and_trust_matrix(self):
        expected = audit.compare(self.cold, self.warm)
        cache = audit.cache
        stage = self.root / "packed"
        cache.pack(stage, self.cold / "bin", expected["desktop_build_hash"], self.info["target"])
        contents = {p.name: p.read_bytes() for p in stage.iterdir()}
        identity = {k: expected[k] for k in ("tree_hash", "toolchain_hash")}
        contents["identity.json"] = json.dumps(identity)
        archive = self.root / "cache.zip"
        dest = self.root / "target"
        dest.mkdir()

        def restore(producer="master", consumer="master"):
            return audit.restore_candidate(archive, dest, expected, producer=producer, consumer=consumer)

        for fault in ("truncated", "tree_hash", "toolchain_hash", "target", "missing", "damaged",
                      "self-consistent replacement", "pr", "valid"):
            with self.subTest(fault=fault):
                files = contents.copy()
                if fault in identity:
                    files["identity.json"] = json.dumps(identity | {fault: "0" * 40})
                if fault == "target":
                    files[cache.MANIFEST] = json.dumps(expected["outputs"] | {"target": "Linux-ARM64-ubuntu24"})
                if fault == "missing":
                    del files[cache.BINS[-1]]
                if fault in ("damaged", "self-consistent replacement"):
                    files[cache.BINS[-1]] = b"x" * len(files[cache.BINS[-1]])
                    if fault == "self-consistent replacement":
                        (stage / cache.BINS[-1]).write_bytes(files[cache.BINS[-1]])
                        files[cache.MANIFEST] = json.dumps(cache.metadata(
                            stage, expected["desktop_build_hash"], self.info["target"]))
                with zipfile.ZipFile(archive, "w", zipfile.ZIP_DEFLATED) as out:
                    for name, data in files.items():
                        out.writestr(name, data)
                if fault == "truncated":
                    archive.write_bytes(archive.read_bytes()[:-12])
                producer = "pr" if fault == "pr" else "master"
                with contextlib.redirect_stdout(io.StringIO()) as out:
                    audit.main(["probe", str(self.cold), str(archive), "--producer", producer, "--consumer", "master"])
                self.assertEqual(json.loads(out.getvalue()),
                                 {"usable": fault == "valid", "cold_build_required": fault != "valid"})
                for name in cache.BINS:
                    (dest / name).write_bytes(b"previous")
                if fault == "valid":
                    self.assertTrue(restore())
                    self.assertEqual(cache.metadata(dest, expected["desktop_build_hash"], self.info["target"]),
                                     expected["outputs"])
                    continue
                for _ in range(2):
                    self.assertFalse(restore(producer))
                    self.assertEqual({p.name: p.read_bytes() for p in dest.iterdir()},
                                     {name: b"previous" for name in cache.BINS})
                if fault == "pr":
                    self.assertTrue(restore("pr", "pr"))


class Economics(unittest.TestCase):
    def test_opt_in_before_open(self):
        for value in ("", "0", "true", "yes", " 1"):
            with patch.dict(os.environ, ORB_CI_OPT_IN_ECONOMICS=value), patch.object(Path, "read_text") as read:
                with contextlib.redirect_stdout(io.StringIO()) as output:
                    audit.main(["economics", "absent.json"])
                read.assert_not_called()
                self.assertEqual(output.getvalue(), "")

    def test_runner_distributions_waste_and_missing_rates(self):
        base = datetime(2026, 12, 1, tzinfo=timezone.utc)

        def job(i):
            return dict(labels=["self-hosted", "lean-8vcpu"], name="private", runner_name="private",
                        created_at=base.isoformat(), started_at=(base + timedelta(seconds=i)).isoformat(),
                        completed_at=(base + timedelta(seconds=3*i)).isoformat(),
                        conclusion="cancelled" if i == 100 else "success", usd_per_hour=1.8)

        jobs = [job(i) for i in range(1, 101)]
        jobs[0]["cache_hit"], jobs[1]["cache_hit"] = True, False
        jobs.extend([job(1) | {"runner_class": "hosted", "usd_per_hour": None},
                     job(1) | {"started_at": None}, job(1) | {"conclusion": "skipped"}])
        with tempfile.TemporaryDirectory() as tmp:
            snapshot = Path(tmp) / "jobs.json"
            snapshot.write_text(json.dumps({"jobs": jobs}))
            for value, flags in [("1", []), ("0", ["--enable-diagnostics"])]:
                with patch.dict(os.environ, ORB_CI_OPT_IN_ECONOMICS=value), contextlib.redirect_stdout(io.StringIO()) as out:
                    audit.main(["economics", *flags, str(snapshot)])
                self.assertNotIn("private", out.getvalue())
                result = json.loads(out.getvalue())
                self.assertIsNone(result["hosted"]["estimated_compute_usd"])
                self.assertIsNone(result["hosted"]["cache_hit_rate"])
                self.assertEqual(result["lean-8vcpu,self-hosted"], {
                    "jobs": 100, "queue_seconds": {"p50": 50, "p95": 95, "p99": 99},
                    "execution_seconds": {"p50": 100, "p95": 190, "p99": 198},
                    "runner_minutes": 10100 / 60, "estimated_compute_usd": 5.05,
                    "cache_samples": 2, "cache_hit_rate": 0.5, "cancelled_waste_seconds": 200,
                })


if __name__ == "__main__":
    unittest.main()

"""Run the production staging function in a private prefix, without enrollment."""
import hashlib
import io
import os
from pathlib import Path
import subprocess
import tarfile
import tempfile
import unittest

ROOT = Path(__file__).resolve().parents[1]
SCRIPT = (ROOT / 'scripts/orb-node-provision.sh').read_text()


class CodexProvision(unittest.TestCase):
    def test_pins_and_image(self):
        manifest = (ROOT / "lean/OrbCore/OrbCore/NodeRelease.lean").read_text()
        pins = dict(line.split("=", 1) for line in SCRIPT.splitlines() if line.startswith("CODEX_"))
        self.assertIn(pins["CODEX_URL"].replace("$CODEX_VERSION", pins["CODEX_VERSION"]), manifest)
        self.assertIn(pins["CODEX_SHA256"], manifest)
        recipe = ROOT / "deploy/managed-images/orb-node-base.recipe.sh"
        self.assertIn('orb-node-provision.sh" --activate-codex', recipe.read_text())
        for script in (recipe, ROOT / "scripts/orb-node-provision.sh"):
            subprocess.run(["bash", "-n", script], check=True)

    def setUp(self):
        tmp = tempfile.TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        self.opt = Path(tmp.name)
        self.bin = self.opt / 'orb/bin'
        self.bin.mkdir(parents=True)
        self.launcher = self.bin / 'codex'
        self.launcher.write_text('old launcher')
        self.archive = self.opt / 'pinned.tgz'
        binary = b'#!/bin/sh\necho candidate\n'
        host = b'#!/bin/sh\nexit 0\n'
        self.exe_hash = hashlib.sha256(binary).hexdigest()
        self.host_hash = hashlib.sha256(host).hexdigest()
        self.digest = self.exe_hash + '-' + self.host_hash
        self.generation = self.opt / 'orb/codex' / self.digest
        with tarfile.open(self.archive, 'w:gz') as tar:
            info = tarfile.TarInfo('package/vendor/x86_64-unknown-linux-musl/bin/codex')
            info.mode = 0o755
            info.size = len(binary)
            tar.addfile(info, io.BytesIO(binary))
            helper = tarfile.TarInfo(info.name + '-code-mode-host')
            helper.mode = 0o755
            helper.size = len(host)
            tar.addfile(helper, io.BytesIO(host))
        self.pin = hashlib.sha256(self.archive.read_bytes()).hexdigest()

    def stage(self, mode, response, success=True, prefix=None):
        node = (self.bin if prefix is None else self.opt) / 'sandboxed-node'
        node.write_text('#!/bin/sh\n[ "$1 $2" = "--version --codex-probe" ] && '
                        '[ -x "$3/bin/codex" ] || exit 3\necho ' + response + '\n')
        node.chmod(0o755)
        helper = SCRIPT[SCRIPT.index('verify_sha256()'):SCRIPT.index('\nesac') + len('\nesac')]
        helper = helper.replace('/opt/orb/', '"$OPT"/orb/').replace('PATH=/usr/bin:/bin', 'PATH="$PATH"')
        if prefix is not None:
            # Exercise the early switches before enrollment with the probe
            # fixture outside the initially empty /opt.
            helper = helper.replace('"$bin/sandboxed-node"', '"$FIXTURE/sandboxed-node"')
        run = subprocess.run(['bash', '-eu', '-o', 'pipefail', '-c',
                              'as_node() { "$@"; }\ncurl() { cp "$FIXTURE/pinned.tgz" "${!#}"; }\n'
                              + helper, 'fixture', f'--{mode}-codex'],
                             env={'PATH': os.environ['PATH'], 'CODEX_URL': 'fixture',
                                  'OPT': str(prefix or self.opt), 'FIXTURE': str(self.opt),
                                  'CODEX_EXE_SHA256': self.exe_hash,
                                  'CODEX_HOST_SHA256': self.host_hash,
                                  'CODEX_SHA256': self.pin}, capture_output=True, timeout=10)
        self.assertEqual(run.returncode == 0, success, run.stderr)

    def test_early_modes_create_only_missing_parents(self):
        for mode in ('stage', 'activate'):
            with self.subTest(mode=mode), tempfile.TemporaryDirectory() as tmp:
                prefix = Path(tmp)
                self.stage(mode, 'orb-codex-probe-v2 ' + self.digest, prefix=prefix)
                root = prefix / 'orb'
                self.assertTrue((root / 'codex' / self.digest / '.orb-probe').is_file())
                self.assertEqual((root / 'bin/codex').exists(), mode == 'activate')
                for directory in (root, root / 'bin'):
                    self.assertEqual(directory.stat().st_mode & 0o777, 0o755)
                    directory.chmod(0o751)
                self.stage(mode, 'orb-codex-probe-v2 ' + self.digest, prefix=prefix)
                for directory in (root, root / 'bin'):
                    self.assertEqual(directory.stat().st_mode & 0o777, 0o751)

    def test_failed_first_stage_never_marks_unmanaged_path(self):
        self.launcher.unlink()
        self.stage('stage', 'failed', False)
        self.assertFalse((self.opt / 'orb/codex').exists())
        self.stage('stage', 'orb-codex-probe-v2 ' + self.digest)
        self.assertTrue((self.generation / '.orb-probe').is_file())
        self.assertFalse(self.launcher.exists())

    def test_probe_and_activation(self):
        good = 'orb-codex-probe-v2 ' + self.digest
        for rejected in ('sandboxed-node 1.3.0', 'orb-codex-probe-v1 ' + self.exe_hash, 'orb-codex-probe-v2 wrong'):
            self.stage('activate', rejected, False)
            self.assertEqual(self.launcher.read_text(), 'old launcher')
            self.assertFalse((self.generation / '.orb-probe').exists())
        self.stage('stage', good)
        self.assertEqual(self.launcher.read_text(), 'old launcher')
        self.assertEqual((self.generation / '.orb-probe').read_text().strip(), good)
        self.archive.unlink()  # activation rechecks the approved candidate offline
        for _ in range(2):
            self.stage('activate', good)
            self.assertEqual((self.bin / 'codex.prev').read_text(), 'old launcher')
            self.assertEqual(subprocess.check_output([self.launcher]), b'candidate\n')
        before = self.launcher.read_bytes()
        (self.generation / 'bin/codex').write_bytes(b'changed')
        self.stage('activate', good, False)
        self.assertEqual(self.launcher.read_bytes(), before)
        self.assertEqual((self.bin / 'codex.prev').read_text(), 'old launcher')

    def test_same_version_helper_repair(self):
        good = 'orb-codex-probe-v2 ' + self.digest
        self.stage('activate', good)
        host = self.generation / 'bin/codex-code-mode-host'
        for damage in (None, b'broken'):
            if damage is None:
                host.unlink()
            else:
                host.write_bytes(damage)
            self.stage('stage', 'failed', False)
            self.assertEqual(host.read_bytes() if host.exists() else None, damage)
            self.stage('stage', good)
            self.assertEqual(hashlib.sha256(host.read_bytes()).hexdigest(), self.host_hash)
            self.assertEqual((self.bin / 'codex.prev').read_text(), 'old launcher')

    def test_bad_archive_never_promoted(self):
        self.archive.write_bytes(b'changed')
        self.stage('activate', 'orb-codex-probe-v2 ' + self.digest, False)
        self.assertFalse(self.generation.exists())
        self.assertEqual(self.launcher.read_text(), 'old launcher')


if __name__ == '__main__':
    unittest.main()

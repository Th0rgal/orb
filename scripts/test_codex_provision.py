"""Run the production staging function in a private prefix, without enrollment."""
import hashlib
import io
import os
import shutil
from pathlib import Path
import subprocess
import tarfile
import tempfile
import unittest

ROOT = Path(__file__).resolve().parents[1]
SCRIPT = (ROOT / 'scripts/orb-node-provision.sh').read_text()


class CodexProvision(unittest.TestCase):
    def test_bootstrap_sigill_preserves_live_node(self):
        live = self.bin / "sandboxed-node"
        live.write_text("working")
        candidate = self.bin / "candidate"
        candidate.write_text('#!/bin/sh\n[ "$1" = --version ] || exit 1\nexit 132\n')
        candidate.chmod(0o755)
        stage = SCRIPT[SCRIPT.index('chmod 0755 "$node_tmp"'):SCRIPT.index("install -d -m 1777")]
        stage = stage.replace("/opt", str(self.opt))
        result = subprocess.run(["bash", "-ec", 'as_node() { "$@"; }; setpriv() { :; }; node_tmp=$1\n' + stage,
                                 "test", candidate], capture_output=True, text=True)
        self.assertEqual(result.returncode, 132, result.stderr)
        self.assertEqual(live.read_text(), "working")

    def test_missing_privilege_tools_blocks_promotion_and_removes_candidate(self):
        live = self.bin / "sandboxed-node"
        live.write_text("working")
        tools = self.opt / "tools"
        tools.mkdir()
        for cmd in ("mktemp", "chmod", "wc", "sha256sum", "cut", "mv", "rm"):
            (tools / cmd).symlink_to(shutil.which(cmd))
        start = SCRIPT.index("node_tmp=$(mktemp")
        setup = SCRIPT[start:SCRIPT.index("curl --fail", start)]
        stage = SCRIPT[SCRIPT.index('chmod 0755 "$node_tmp"'):SCRIPT.index("install -d -m 1777")]
        result = subprocess.run(["/bin/bash", "-ec", (setup + stage).replace("/opt", str(self.opt))],
                                env={"PATH": str(tools)}, capture_output=True, text=True)
        self.assertNotEqual(result.returncode, 0)
        self.assertIn("setpriv or runuser is required", result.stderr)
        self.assertFalse(list(self.bin.glob(".sandboxed-node.*")))
        self.assertEqual(live.read_text(), "working")

    def test_pins_and_image(self):
        manifest = (ROOT / "lean/OrbCore/OrbCore/NodeRelease.lean").read_text()
        pins = dict(line.split("=", 1) for line in SCRIPT.splitlines() if line.startswith("CODEX_"))
        self.assertIn(pins["CODEX_URL"].replace("$CODEX_VERSION", pins["CODEX_VERSION"]), manifest)
        self.assertIn(pins["CODEX_SHA256"], manifest)
        arm = SCRIPT[SCRIPT.index("if [[ $host_arch == aarch64 ]]"):SCRIPT.index("verify_sha256()")]
        arm = dict(line.strip().split("=", 1) for line in arm.splitlines() if line.startswith("  CODEX_"))
        self.assertEqual(arm.keys(), pins.keys() - {"CODEX_VERSION"})
        self.assertIn(arm["CODEX_URL"].replace("$CODEX_VERSION", pins["CODEX_VERSION"]), manifest)
        self.assertIn(arm["CODEX_SHA256"], manifest)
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
        self.bin.parent.chmod(0o755)
        self.bin.chmod(0o755)
        self.launcher = self.bin / 'codex'
        self.launcher.write_text('old launcher')
        self.launcher.chmod(0o644)
        self.archive = self.opt / 'pinned.tgz'
        self.pack('x86_64')

    def pack(self, arch):
        self.arch = arch
        binary = b'#!/bin/sh\necho candidate\n'
        host = b'#!/bin/sh\nexit 0\n'
        self.exe_hash = hashlib.sha256(binary).hexdigest()
        self.host_hash = hashlib.sha256(host).hexdigest()
        self.digest = self.exe_hash + '-' + self.host_hash
        self.generation = self.opt / 'orb/codex' / self.digest
        with tarfile.open(self.archive, 'w:gz') as tar:
            info = tarfile.TarInfo(f'package/vendor/{arch}-unknown-linux-musl/bin/codex')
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

    def static(self, *args, reply=None, success=True, fallback=False, node_uid=998, guest=False):
        # Stop exactly at the enrollment boundary. A fall-through is a separate
        # test failure, even for requests expected to fail.
        node = self.opt / 'usr/local/bin/sandboxed-node'
        node.parent.mkdir(parents=True, exist_ok=True)
        if not node.exists():
            node.write_text('#!/bin/sh\n[ "$1 $2" = "--version --codex-probe" ] && '
                            '[ -x "$3/bin/codex" ] || exit 3\necho ' +
                            (reply or 'orb-codex-probe-v2 ' + self.digest) + '\n')
            node.chmod(0o755)
        prefix, boundary, _ = SCRIPT.partition('[[ -r /home/user/.orb/enroll.env ]]')
        self.assertTrue(boundary)
        prefix = prefix.replace('/opt', str(self.opt)).replace('/usr/local/bin/sandboxed-node', str(node))
        prefix = prefix.replace('PATH=/usr/bin:/bin', 'PATH="$PATH"')
        prefix = prefix.replace('verify_sha256() {', f"""
CODEX_SHA256={self.pin}
CODEX_EXE_SHA256={self.exe_hash}
CODEX_HOST_SHA256={self.host_hash}
verify_sha256() {{""")
        fake = r"""
id() { if [[ $* == -u ]]; then echo 0; elif [[ $* == '-u sandboxed-node' ]]; then echo "$NODE_UID"; else return 1; fi; }
uname() { echo "$ARCH"; }
flock() {
  command flock "$@"
  if [[ -f $FIXTURE/swap ]]; then
    ln -s "$FIXTURE/other" "$FIXTURE/orb/bin/codex.prev"
  fi
}
curl() { printf '%s\n' "$@" >"$FIXTURE/curl-args"; cp "$FIXTURE/pinned.tgz" "${!#}"; }
setpriv() {
  [[ "$1 $2 $3" == '--reuid=sandboxed-node --regid=sandboxed-node --init-groups' ]] || return 11
  shift 3
  "$@"
}
"""
        if fallback:
            fake += r"""
command() { [[ "$*" != "-v setpriv" ]] && builtin command "$@"; }
runuser() {
  [[ "$1 $2 $3 $4 $5" == '-u sandboxed-node -g sandboxed-node --' ]] || return 11
  shift 5
  "$@"
}
"""
        result = subprocess.run(['bash', '-c', fake + prefix + '\nexit 91', 'fixture', *args],
                                env={'PATH': os.environ['PATH'], 'FIXTURE': str(self.opt),
                                     'NODE_UID': str(node_uid), 'ARCH': self.arch},
                                capture_output=True, timeout=10)
        if guest:
            self.assertEqual(result.returncode, 91, 'guest URL + machine ID rejected')
            return
        self.assertNotEqual(result.returncode, 91, 'reached guest enrollment')
        if not args or len(args) > 1:
            self.assertIn(b'expected an explicit Codex mode', result.stderr)
        self.assertEqual(result.returncode == 0, success, result.stderr)

    def test_static_modes_use_fleet_probe_without_enrollment(self):
        self.static('--stage-static-codex', reply='unsupported', success=False)
        self.assertFalse(self.generation.exists())
        self.assertEqual(self.launcher.read_text(), 'old launcher')
        (self.opt / 'usr/local/bin/sandboxed-node').unlink()
        self.static('--stage-static-codex')
        self.assertEqual((self.generation / '.orb-probe').read_text(), 'orb-codex-probe-v2 ' + self.digest + '\n')
        self.assertEqual(self.launcher.read_text(), 'old launcher')
        self.archive.unlink()
        self.static('--activate-static-codex')
        self.static('--activate-static-codex')  # idempotent, retain previous
        self.assertEqual((self.bin / 'codex.prev').read_text(), 'old launcher')
        self.assertEqual(subprocess.check_output([self.launcher]), b'candidate\n')

    def test_static_modes_select_host_architecture(self):
        for arch, package in (('x86_64', 'linux-x64'), ('aarch64', 'linux-arm64')):
            with self.subTest(arch=arch):
                shutil.rmtree(self.opt / 'orb/codex', ignore_errors=True)
                self.launcher.write_text('old launcher')
                self.pack(arch)
                self.static('--stage-static-codex')
                self.assertIn(package + '.tgz', (self.opt / 'curl-args').read_text())
                self.assertEqual(self.launcher.read_text(), 'old launcher')
                self.static('--activate-static-codex')
                self.assertEqual(subprocess.check_output([self.launcher]), b'candidate\n')

    def test_static_rejects_other_architecture_archive(self):
        self.pack('x86_64')
        self.arch = 'aarch64'
        self.static('--stage-static-codex', success=False)
        self.assertFalse(self.generation.exists())
        self.arch = 'riscv64'
        self.static('--stage-static-codex', success=False)
        self.assertFalse(self.generation.exists())

    def test_static_first_install_without_setpriv(self):
        self.launcher.unlink()
        self.bin.rmdir()
        self.bin.parent.rmdir()
        self.static('--activate-static-codex', fallback=True)
        self.assertEqual(subprocess.check_output([self.launcher]), b'candidate\n')
        self.assertFalse((self.bin / 'codex.prev').exists())

    def test_static_invalid_modes_do_not_reach_enrollment(self):
        self.static('https://core', 'machine-1', guest=True)
        self.static('--stage-static-codex', node_uid=0, success=False)
        for args in ((), ('--stage-static',), ('--stage-static-codex', 'extra'),
                     ('--activate-static-codex', 'extra'), ('https://core',)):
            with self.subTest(args=args):
                self.static(*args, success=False)
        self.assertFalse(self.generation.exists())

    def test_static_rechecks_under_lock(self):
        # Simulate the previous writer changing the backup while we waited.
        (self.opt / 'swap').touch()
        self.static('--activate-static-codex', success=False)
        self.assertTrue((self.bin / 'codex.prev').is_symlink())
        self.assertEqual(self.launcher.read_text(), 'old launcher')
        self.assertFalse(self.generation.exists())

    def test_static_checks_receipt_and_parent(self):
        self.opt.chmod(0o777)
        self.static('--stage-static-codex', success=False)
        self.assertFalse(self.generation.exists())
        self.opt.chmod(0o700)
        self.static('--stage-static-codex')
        receipt = self.generation / '.orb-probe'
        receipt.unlink()
        receipt.symlink_to(self.opt / 'other')
        self.static('--activate-static-codex', success=False)
        self.assertTrue(receipt.is_symlink())
        self.assertEqual(self.launcher.read_text(), 'old launcher')

    def test_static_rejects_redirected_install(self):
        elsewhere = self.opt / 'other'
        elsewhere.mkdir()
        for component in ('codex.install.lock', 'codex'):
            link = self.opt / 'orb' / component
            link.symlink_to(elsewhere / 'target')
            self.static('--activate-static-codex', success=False)
            self.assertFalse(list(elsewhere.iterdir()))
            link.unlink()
        self.bin.chmod(0o777)
        self.static('--activate-static-codex', success=False)
        self.assertFalse(self.generation.exists())
        self.assertEqual(self.launcher.read_text(), 'old launcher')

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

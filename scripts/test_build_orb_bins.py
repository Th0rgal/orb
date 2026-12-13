#!/usr/bin/env python3
"""Isolated command-level tests: no Lean downloads or compilations."""
import json
import os
from pathlib import Path
import shutil
import subprocess
import sys
import tempfile
import time
import unittest

SCRIPT = Path(__file__).with_name("build_orb_bins.sh")


class BuildOrbBinsTests(unittest.TestCase):
    def setUp(self):
        self.tmp = tempfile.TemporaryDirectory()
        self.addCleanup(self.tmp.cleanup)
        self.root = Path(self.tmp.name)
        (self.root / "scripts").mkdir()
        shutil.copy2(SCRIPT, self.root / "scripts/build_orb_bins.sh")
        shutil.copy2(SCRIPT.with_name("turbo_lean.sh"), self.root / "scripts/turbo_lean.sh")
        for pkg in ("OrbBin", "OrbNode", "OrbCore", "OrbLocald", "OrbClient", "OrbNetLeaf", "OrbDesktop"):
            (self.root / "lean" / pkg).mkdir(parents=True)
        self.bin = self.root / "bin"
        self.bin.mkdir()
        self.env = {"PATH": f"{self.bin}:/usr/bin:/bin", "HOME": str(self.root / "home"),
                    "FIXTURE_ROOT": str(self.root), "MOCK_ARCH": "x86_64",
                    "MOCK_ELF_ARCH": "62", "ORB_SKIP_TURBO_LEAN": "1",
                    "ORB_ALLOW_RAW_LAKE_FALLBACK": "1"}
        self.write("uname", '#!/bin/sh\ncase "$1" in -m) echo "$MOCK_ARCH";; *) echo Linux;; esac\n')
        self.write("nm", "#!/bin/sh\nexit 0\n")
        self.write("lake", '''#!/usr/bin/python3
import os, pathlib, shutil, struct, sys
root = pathlib.Path(os.environ['FIXTURE_ROOT'])
with (root / 'build.log').open('a') as log:
    log.write(str(pathlib.Path.cwd().name) + ' ' + ' '.join(sys.argv[1:]) + '\\n')
for target in sys.argv[2:]:
    if target == '--': break
    name = {'lean-mesh-cli': 'lean-mesh', 'orb-node': 'sandboxed-node'}.get(target, target)
    out = pathlib.Path('.lake/build/bin') / name
    out.parent.mkdir(parents=True, exist_ok=True)
    if os.environ.get('MOCK_REAL_EXE'):
        out.unlink(missing_ok=True)  # copy2 can preserve a read-only executable mode.
        if name == 'orb-spec-runner' and os.environ.get('FAIL_SUITE'):
            out.write_text('#!/bin/sh\\n[ "$1" = --fixtures ] && [ "$2" = "$FIXTURE_ROOT/shared/orb-spec/fixtures" ] || exit 99\\nexit 43\\n')
        elif pathlib.Path('/bin/true').is_file():
            shutil.copy2('/bin/true', out)
        elif name == 'orb-privd':
            shutil.copy2(os.environ['MOCK_REAL_EXE'], out)
        else:
            out.write_text('#!/bin/sh\\nexit 0\\n')
    else:
        data = bytearray(64)
        data[:6] = b'\\x7fELF\\x02\\x01'
        struct.pack_into('<H', data, 18, int(os.environ['MOCK_ELF_ARCH']))
        out.write_bytes(data)
    out.chmod(0o755)
''')

    def write(self, name, body):
        path = self.bin / name
        path.write_text(body)
        path.chmod(0o755)

    def run_build(self, *args, success=True):
        result = subprocess.run(["bash", str(self.root / "scripts/build_orb_bins.sh"), *args],
                                env=self.env, text=True, capture_output=True)
        if success:
            self.assertEqual(result.returncode, 0, result.stderr)
        else:
            self.assertNotEqual(result.returncode, 0, result.stderr)
        return result

    def log(self):
        return (self.root / "build.log").read_text()

    def test_default_native_and_only_and_repeated_outputs(self):
        self.run_build('--only', 'sandboxed-mcp', '--only', 'orb-privd',
                       '--out-dir', str(self.root / 'one'), '--out-dir', str(self.root / 'two'))
        for directory in ('one', 'two'):
            staged = sorted(p for p in (self.root / directory).iterdir())
            self.assertEqual([p.name for p in staged], ['orb-privd', 'sandboxed-mcp'])
            for path in staged:
                self.assertTrue(os.access(path, os.X_OK), f"{path} must be executable")
        self.assertIn('OrbBin build sandboxed-mcp orb-privd', self.log())

    def test_native_aarch64(self):
        self.env.update(MOCK_ARCH='aarch64', MOCK_ELF_ARCH='183')
        self.run_build('--target-arch', 'aarch64', '--only', 'orb-privd')
        self.assertTrue((self.root / 'target/release/orb-privd').exists())

    def test_environment_and_alias(self):
        self.env.update(MOCK_ARCH='arm64', MOCK_ELF_ARCH='183', ORB_TARGET_ARCH='aarch64')
        self.run_build('--only', 'sandboxed-mcp')

    def test_cli_overrides_environment(self):
        self.env['ORB_TARGET_ARCH'] = 'aarch64'
        self.run_build('--target-arch', 'amd64', '--only', 'orb-privd')

    def test_cross_requests_fail_before_build_or_output(self):
        for host, target in [('x86_64', 'aarch64'), ('aarch64', 'x86_64')]:
            with self.subTest(host=host):
                self.env['MOCK_ARCH'] = host
                result = self.run_build('--target-arch', target, success=False)
                self.assertIn('cross compilation is unsupported', result.stderr)
                self.assertFalse((self.root / 'build.log').exists())
                self.assertFalse((self.root / 'target').exists())

    def test_invalid_and_missing_arch(self):
        for args in [('--target-arch',), ('--target-arch', '--only'),
                     ('--target-arch', 'riscv64'), ('--target-arch', '')]:
            with self.subTest(args=args):
                self.run_build(*args, success=False)
        self.env['ORB_TARGET_ARCH'] = 'bogus'
        self.run_build(success=False)
        self.assertFalse((self.root / 'build.log').exists())

    def test_foreign_cached_artifact_rejected(self):
        self.env['MOCK_ELF_ARCH'] = '183'
        result = self.run_build('--only', 'sandboxed-mcp', success=False)
        self.assertIn('refusing to stage', result.stderr)
        self.assertFalse((self.root / 'target/debug/sandboxed-mcp').exists())

    def test_non_elf_rejected(self):
        self.write('lake', '''#!/bin/sh
mkdir -p .lake/build/bin
printf '#!/bin/sh\\n' > .lake/build/bin/orb-privd
chmod +x .lake/build/bin/orb-privd
''')
        self.assertIn('refusing to stage', self.run_build('--only', 'orb-privd', success=False).stderr)

    def test_phase_completion_requires_success(self):
        shutil.copy2(SCRIPT.with_name("ci_phase_timing.py"), self.root / "scripts")
        self.env.update(ORB_NATIVE_TIMINGS="1", RUNNER_TEMP=str(self.root))
        self.run_build("--only", "orb-privd")
        log = self.root / "orb-ci-timing/phases.jsonl"
        self.assertEqual([json.loads(line)["phase"] for line in log.read_text().splitlines()], ["package-OrbBin"])
        self.write("lake", "#!/bin/sh\nexit 42\n")
        result = self.run_build("--only", "orb-privd", success=False)
        self.assertEqual(result.returncode, 42)
        self.assertEqual(len(log.read_text().splitlines()), 1)

    def test_package_routing_and_alias(self):
        self.run_build('--only', 'sandboxed-sh', '--only', 'sandboxed-node',
                       '--only', 'orb-locald', '--only', 'lean-mesh')
        self.assertIn('OrbCore build orb-core', self.log())
        self.assertIn('OrbNode build orb-node', self.log())
        self.assertIn('OrbLocald build orb-locald', self.log())
        self.assertIn('OrbBin build lean-mesh-cli', self.log())
        self.assertEqual(os.readlink(self.root / 'target/debug/sandboxed-sh'), 'orb-core')

    def test_no_telemetry_and_turbo(self):
        self.env['ORB_SKIP_TURBO_LEAN'] = '0'
        self.write('turbo-lean', '''#!/bin/sh
if [ "$1" = --help ]; then
  printf '%s\\n' '--no-telemetry' '--no-daemon' '--no-auto-worktree-link'
  exit 0
fi
printf '%s\\n' "$*" >> "$FIXTURE_ROOT/turbo.log"
while [ "$1" != build ]; do shift; done
exec lake "$@"
''')
        self.run_build('--no-telemetry', '--only', 'orb-privd')
        self.assertIn('--no-telemetry', (self.root / 'turbo.log').read_text())

    @unittest.skipUnless(os.uname().sysname == 'Linux' and os.uname().machine in ('x86_64', 'aarch64'),
                         'fixture executes a host Linux ELF')
    def test_with_tests(self):
        shutil.copy2(SCRIPT.with_name("ci_phase_timing.py"), self.root / "scripts")
        self.env.update(MOCK_REAL_EXE=sys.executable, MOCK_ARCH=os.uname().machine,
                        ORB_NATIVE_TIMINGS="1", RUNNER_TEMP=str(self.root))
        self.run_build('--with-tests', '--only', 'orb-privd')
        for pkg in ('OrbNetLeaf', 'OrbBin', 'OrbNode', 'OrbClient', 'OrbCore', 'OrbLocald'):
            self.assertIn(pkg + ' build', self.log())
        rows = (self.root / "orb-ci-timing/phases.jsonl").read_text().splitlines()
        phases = [json.loads(line)["phase"] for line in rows]
        self.assertCountEqual([p for p in phases if p.startswith("suite-")],
                              ["suite-" + name for name in ("orb-net-leaf-test", "orb-bin-test", "orb-node-test",
                               "orb-client-test", "orb-core-test", "orb-spec-runner", "orb-locald-test")])

        self.env["FAIL_SUITE"] = "1"
        result = self.run_build("--with-tests", "--only", "orb-privd", success=False)
        self.assertEqual(result.returncode, 43)
        all_rows = (self.root / "orb-ci-timing/phases.jsonl").read_text().splitlines()
        self.assertEqual(json.loads(all_rows[-1])["phase"], "suite-orb-core-test")

    def test_ensure_lean_aarch64_bootstrap(self):
        shutil.copy2(self.bin / 'lake', self.bin / 'lake.seed')
        (self.bin / 'lake').unlink()
        self.env.update(MOCK_ARCH='aarch64', MOCK_ELF_ARCH='183')
        self.write('curl', '''#!/bin/sh
printf '%s\\n' "$*" >> "$FIXTURE_ROOT/download.log"
while [ "$1" != -o ]; do shift; done
touch "$2"
''')
        self.write('sha256sum', '#!/bin/sh\ncat > "$FIXTURE_ROOT/checksum.log"\n')
        self.write('tar', '''#!/bin/sh
while [ "$1" != -C ]; do shift; done
mkdir -p "$2/bin"
cp "$FIXTURE_ROOT/bin/lake.seed" "$2/bin/lake"
''')
        self.run_build('--ensure-lean', '--target-arch', 'aarch64', '--only', 'orb-privd')
        self.assertIn('lean-4.36.0-linux_aarch64.tar.zst', (self.root / 'download.log').read_text())
        self.assertIn('35471998152191ef809418ce5bf61f8fc5f209e5e3be05b48bdc4949fdb3e726',
                      (self.root / 'checksum.log').read_text())

    def test_missing_lean_without_bootstrap(self):
        (self.bin / 'lake').unlink()
        self.assertIn('lake\' not found', self.run_build('--only', 'orb-privd', success=False).stderr)


ROOT = Path(__file__).resolve().parent.parent
OPTIONAL = ['--no-telemetry', '--no-daemon', '--no-auto-worktree-link']
FAKE = r'''#!/usr/bin/env python3
import json, os, pathlib, struct, sys
name = pathlib.Path(sys.argv[0]).name
args = sys.argv[1:]
optional = ['--no-telemetry', '--no-daemon', '--no-auto-worktree-link']
supported = json.loads(os.environ['FAKE_SUPPORTED'])
with open(os.environ['FAKE_LOG'], 'a') as f:
    f.write(json.dumps(dict(tool=name, args=args, package=pathlib.Path.cwd().name,
        telemetry=os.environ.get('TURBO_LEAN_TELEMETRY'), native=os.environ.get('LEAN_NATIVE_TELEMETRY'))) + '\n')
if args == ['--help']:
    print('Usage: turbo-lean [OPTIONS] <COMMAND>\n' + '\n'.join(supported))
    sys.exit(0)
if name == 'turbo-lean':
    for arg in args:
        if arg in optional and arg not in supported:
            print("error: unexpected argument '" + arg + "' found", file=sys.stderr)
            sys.exit(2)
    if os.environ.get('FAKE_FAIL') == pathlib.Path.cwd().name:
        print(os.environ.get("FAKE_DIAGNOSTIC", ""), file=sys.stderr)
        sys.exit(42)
if name == 'lake' and os.environ.get('FAKE_REJECT_STALE') and pathlib.Path('.lake/build/stale').exists():
    sys.exit(43)
if 'build' not in args:
    sys.exit(0)
args = args[args.index('build') + 1:]
if '--' in args:
    args = args[:args.index('--')]
if not args:
    args = ['orb-client-test']
for target in args:
    target = {'lean-mesh-cli': 'lean-mesh', 'orb-node': 'sandboxed-node'}.get(target, target)
    binary = pathlib.Path('.lake/build/bin') / target
    binary.parent.mkdir(parents=True, exist_ok=True)
    if target.endswith('-test') or target == 'orb-spec-runner':
        binary.write_text('#!/bin/sh\nexit 0\n')
    else:
        data = bytearray(64)
        data[:6] = b'\x7fELF\x02\x01'
        struct.pack_into('<H', data, 18, 62 if os.uname().machine in ('x86_64', 'amd64') else 183)
        binary.write_bytes(data)
    binary.chmod(0o755)
'''


class TurboLeanCompatibilityTests(unittest.TestCase):
    def setUp(self):
        self.temp = tempfile.TemporaryDirectory()
        self.addCleanup(self.temp.cleanup)
        self.root = Path(self.temp.name)
        (self.root / 'scripts').mkdir()
        for name in ('build_orb_bins.sh', 'turbo_lean.sh'):
            shutil.copy2(ROOT / 'scripts' / name, self.root / 'scripts' / name)
        for name in ('OrbNetLeaf', 'OrbBin', 'OrbNode', 'OrbClient', 'OrbCore', 'OrbLocald', 'OrbDesktop'):
            (self.root / 'lean' / name).mkdir(parents=True)
        self.bin = self.root / 'bin'
        self.bin.mkdir()
        for name in ('turbo-lean', 'lake'):
            path = self.bin / name
            path.write_text(FAKE)
            path.chmod(0o755)
        nm_path = self.bin / 'nm'
        nm_path.write_text('#!/bin/sh\nexit 0\n')
        nm_path.chmod(0o755)
        self.log = self.root / 'calls.jsonl'
        self.env = dict(os.environ, HOME=str(self.root), LEAN_BIN_DIR=str(self.bin),
                        PATH=f'{self.bin}:/usr/bin:/bin', FAKE_LOG=str(self.log),
                        FAKE_SUPPORTED=json.dumps(OPTIONAL), TURBO_LEAN_NO_DAEMON='1',
                        TURBO_LEAN_NO_AUTO_WORKTREE_LINK='1')
        for name in ('ORB_SKIP_TURBO_LEAN', 'ORB_ALLOW_RAW_LAKE_FALLBACK', 'TURBO_LEAN_CLI', 'LEAN_CC', 'NIX_CC'):
            self.env.pop(name, None)

    def build(self, *args, **env):
        return subprocess.run(['bash', str(self.root / 'scripts/build_orb_bins.sh'),
                               '--out-dir', str(self.root / 'out'), *args],
                              env={**self.env, **env}, text=True, capture_output=True)

    def calls(self):
        return [json.loads(line) for line in self.log.read_text().splitlines()]

    def overlap_fixture(self, mode):
        self.env.update(ORB_CI_OVERLAP_NODE="1", RUNNER_NAME="boost-jit-fixture",
                        RUNNER_TEMP=str(self.root), ORB_TURBO_LEAN_JOBS="6",
                        ORB_TURBO_LEAN_MAX_MB="12288", PAIR_MODE=mode)
        # Keep the capacity probe and timing deterministic on small runners.
        for command, body in (("nproc", "echo 8"), ("awk", "exit 0")):
            path = self.bin / command
            path.write_text("#!/bin/sh\n" + body + "\n")
            path.chmod(0o755)
        for command in ("turbo-lean", "lake"):
            with (self.bin / command).open("a") as out:
                out.write("""
if pathlib.Path.cwd().name == "OrbNode":
    test = pathlib.Path(".lake/build/bin/orb-node-test")
    test.write_text("#!/usr/bin/env python3\\nimport os,runpy\\nrunpy.run_path(os.environ['RUNNER_TEMP']+'/peer.py',run_name='node')\\n")
if pathlib.Path.cwd().name == "OrbCore":
    import runpy
    runpy.run_path(os.environ['RUNNER_TEMP']+'/peer.py',run_name='core')
""")
        (self.root / "peer.py").write_text("""
import os, pathlib, time
root = pathlib.Path(os.environ['RUNNER_TEMP'])
mode = os.environ['PAIR_MODE']
peer = 'node' if __name__ == 'core' else 'core'
with (root / __name__).open('x') as out:
    print(os.getpid(), file=out)
if mode == 'serial':
    assert (root / 'core').exists() and (__name__ == 'node' or not (root / 'node').exists())
else:
    for _ in range(300):
        if (root / peer).exists(): break
        time.sleep(0.01)
    else: raise SystemExit(90)
    if mode == 'late':
        if __name__ == 'core':
            time.sleep(0.25)
            raise SystemExit(44)
    elif mode == __name__: raise SystemExit(41 if mode == 'node' else 42)
    elif mode != 'success':
        import signal
        signal.signal(signal.SIGTERM, signal.SIG_IGN)
        time.sleep(8)
        (root / 'leak').touch()
""")

    def test_overlap_once(self):
        self.overlap_fixture("success")
        result = self.build('--with-tests', '--only', 'orb-privd')
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertTrue((self.root / 'node').exists())
        self.assertEqual(len([c for c in self.calls() if c['package'] == 'OrbCore' and 'build' in c['args']]), 1)
        self.assertFalse(list(self.root.glob("node-suite.*")))

    def test_serial_without_spare_capacity(self):
        self.overlap_fixture("serial")
        (self.bin / "nproc").write_text("#!/bin/sh\necho 6\n")
        result = self.build('--with-tests', '--only', 'orb-privd')
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertTrue((self.root / 'node').exists())

    def test_serial_without_memory_headroom(self):
        self.overlap_fixture("serial")
        (self.bin / "awk").write_text("#!/bin/sh\nexit 1\n")
        result = self.build('--with-tests', '--only', 'orb-privd')
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertTrue((self.root / 'node').exists())

    def test_overlap_node_failure(self):
        self.overlap_fixture("node")
        result = self.build('--with-tests', '--only', 'orb-privd')
        self.assertEqual(result.returncode, 41, result.stderr)
        self.assertFalse((self.root / 'leak').exists())
        self.assertFalse(list(self.root.glob("node-suite.*")))

    def test_overlap_core_failure(self):
        self.overlap_fixture("core")
        result = self.build('--with-tests', '--only', 'orb-privd', ORB_SKIP_TURBO_LEAN='1',
                            ORB_ALLOW_RAW_LAKE_FALLBACK='1')
        self.assertEqual(result.returncode, 42, result.stderr)
        self.assertFalse((self.root / 'leak').exists())
        self.assertFalse(list(self.root.glob("node-suite.*")))

    def test_overlap_failure_after_node_success(self):
        self.overlap_fixture("late")
        result = self.build('--with-tests', '--only', 'orb-privd', ORB_SKIP_TURBO_LEAN='1',
                            ORB_ALLOW_RAW_LAKE_FALLBACK='1')
        self.assertEqual(result.returncode, 44, result.stderr)
        self.assertFalse(list(self.root.glob("node-suite.*")))

    def test_overlap_cancel_both_groups(self):
        self.overlap_fixture("cancel")
        with subprocess.Popen(["bash", str(self.root / "scripts/build_orb_bins.sh"),
                               "--with-tests", "--only", "orb-privd"], env=self.env,
                              stdout=subprocess.PIPE, stderr=subprocess.PIPE) as build:
            for _ in range(500):
                if all((self.root / name).exists() for name in ("node", "core")) or build.poll() is not None:
                    break
                time.sleep(0.01)
            build.terminate()
            _, err = build.communicate(timeout=5)
            self.assertEqual(build.returncode, 143, err)
        for name in ("node", "core"):
            self.assertTrue((self.root / name).exists())
        self.assertFalse((self.root / "leak").exists())
        self.assertFalse(list(self.root.glob("node-suite.*")))

    def test_old_new_and_partial_cli_build_all_packages_without_raw_lake(self):
        for supported in ([], OPTIONAL, ['--no-telemetry']):
            with self.subTest(supported=supported):
                self.log.unlink(missing_ok=True)
                result = self.build('--with-tests', '--only', 'orb-desktop-native',
                                    FAKE_SUPPORTED=json.dumps(supported))
                self.assertEqual(result.returncode, 0, result.stderr)
                calls = self.calls()
                self.assertFalse(any(c['tool'] == 'lake' for c in calls), calls)
                builds = [c for c in calls if 'build' in c['args']]
                self.assertEqual({c['package'] for c in builds},
                                 {'OrbNetLeaf', 'OrbBin', 'OrbNode', 'OrbClient', 'OrbCore', 'OrbLocald', 'OrbDesktop'})
                self.assertTrue((self.root / 'out/orb-desktop-native').is_file())
                for call in calls:
                    self.assertEqual(call['telemetry'], 'off')
                    self.assertEqual(call['native'], 'off')
                for call in builds:
                    self.assertEqual([f for f in OPTIONAL if f in call['args']], supported)

    def test_turbo_failure_falls_back_and_preserves_warning_as_error_and_telemetry(self):
        self._enable_lakefiles()
        for package, target in (('lean', 'Orb'), ('OrbBin', 'sandboxed-mcp')):
            with self.subTest(package=package):
                self.log.unlink(missing_ok=True)
                result = self.build('--only', 'sandboxed-mcp', FAKE_FAIL=package)
                self.assertEqual(result.returncode, 0, result.stderr)
                self.assertIn(f'turbo-lean build failed in {package} (exit 42)', result.stderr)
                raw = [c for c in self.calls() if c['tool'] == 'lake']
                self.assertEqual(len(raw), 1)
                self.assertEqual(raw[0]['package'], package)
                self.assertEqual(raw[0]['args'], ['build', target, '--', '-DwarningAsError=true'])
                self.assertEqual((raw[0]['telemetry'], raw[0]['native']), ('off', 'off'))

    def test_stale_specialization_rebuilds_only_affected_ci_package(self):
        diagnostic = "McpGateway.c: undefined reference to `lp_orb_x2dnode_Array_filterMapM___at___00OrbNode_FileBrowser_executeFileBrowser_spec__5'"
        stale = self.root / 'lean/OrbBin/.lake/build/stale'
        peer = self.root / 'lean/OrbNode/.lake/build/stale'
        for path in (stale, peer):
            path.parent.mkdir(parents=True, exist_ok=True)
            path.touch()
        for ci, message in [('false', diagnostic), ('true', 'undefined reference to missing_user_function')]:
            result = self.build('--only', 'sandboxed-mcp', GITHUB_ACTIONS=ci, FAKE_FAIL='OrbBin',
                                FAKE_DIAGNOSTIC=message, FAKE_REJECT_STALE='1')
            self.assertNotEqual(result.returncode, 0)
            self.assertTrue(stale.exists())
        self.log.unlink(missing_ok=True)
        result = self.build('--only', 'sandboxed-mcp', GITHUB_ACTIONS='true', FAKE_FAIL='OrbBin',
                            FAKE_DIAGNOSTIC=diagnostic, FAKE_REJECT_STALE='1')
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertTrue(peer.exists())
        self.assertFalse(stale.exists())
        self.assertEqual(len([c for c in self.calls() if c['tool'] == 'lake']), 1)

    def test_skip_does_not_silently_bypass_installed_turbo(self):
        result = self.build('--only', 'sandboxed-mcp', ORB_SKIP_TURBO_LEAN='1')
        self.assertNotEqual(result.returncode, 0)
        self.assertIn('ORB_SKIP_TURBO_LEAN=1', result.stderr)
        self.assertIn('ORB_ALLOW_RAW_LAKE_FALLBACK=1', result.stderr)
        self.assertFalse(self.log.exists())
        allowed = self.build('--only', 'sandboxed-mcp', ORB_SKIP_TURBO_LEAN='1', ORB_ALLOW_RAW_LAKE_FALLBACK='1')
        self.assertEqual(allowed.returncode, 0, allowed.stderr)
        self.assertIn('WARNING:', allowed.stderr)
        self.assertIn('ORB_SKIP_TURBO_LEAN=1', allowed.stderr)
        self.assertEqual(len([c for c in self.calls() if c['tool'] == 'lake']), 1)

    def test_missing_turbo_lean_requires_explicit_raw_lake_fallback(self):
        (self.bin / 'turbo-lean').unlink()
        with self.subTest(fallback='unset'):
            result = self.build('--only', 'sandboxed-mcp')
            self.assertNotEqual(result.returncode, 0)
            self.assertIn('turbo-lean', result.stderr)
            self.assertIn('ORB_ALLOW_RAW_LAKE_FALLBACK=1', result.stderr)
            self.assertFalse(self.log.exists())
        with self.subTest(fallback='allowed'):
            result = self.build('--only', 'sandboxed-mcp', ORB_ALLOW_RAW_LAKE_FALLBACK='1')
            self.assertEqual(result.returncode, 0, result.stderr)
            self.assertIn('WARNING:', result.stderr)
            self.assertIn('turbo-lean', result.stderr)
            raw = [c for c in self.calls() if c['tool'] == 'lake']
            self.assertEqual(len(raw), 1)
            self.assertIn('-DwarningAsError=true', raw[0]['args'])

    def test_dockerfile_and_managed_image_build_pinned_turbo_lean_without_raw_fallback(self):
        dockerfile = (ROOT / 'Dockerfile').read_text()
        source_stage = dockerfile.split('FROM ubuntu:24.04 AS lean-prebuilt', 1)[0]
        self.assertIn('SHELL ["/bin/bash", "-o", "pipefail", "-c"]', source_stage)
        self.assertIn('lean/turbo-lean-revision', source_stage)
        self.assertIn('https://github.com/Th0rgal/turbo-lean.git', source_stage)
        self.assertIn('https://static.rust-lang.org/rustup/archive/1.28.2/${RUSTUP_TARGET}/rustup-init', source_stage)
        self.assertIn('20a06e644b0d9bd2fbdbfd52d42540bdde820ea7df86e92e533c073da0cdd43c', source_stage)
        self.assertIn('--default-toolchain 1.93.0', source_stage)
        self.assertIn('cargo build --release --locked', source_stage)
        self.assertIn('turbo-lean --version', source_stage)
        self.assertNotIn('ORB_ALLOW_RAW_LAKE_FALLBACK', source_stage)
        self.assertNotIn('ORB_SKIP_TURBO_LEAN', source_stage)

        has_bash_shell = False
        for instruction in source_stage.replace('\\\n', ' ').splitlines():
            stripped = instruction.strip()
            if stripped.startswith('SHELL ') and '/bin/bash' in stripped:
                has_bash_shell = True
            elif stripped.startswith('RUN '):
                if ('pipefail' in stripped or '[[' in stripped) and not has_bash_shell:
                    self.fail(f'Dockerfile source stage RUN uses pipefail or [[ before a bash SHELL directive: {stripped}')

        managed = (ROOT / 'scripts' / 'managed_image.py').read_text()
        build_script = managed.split('BUILD_SCRIPT = r\'\'\'', 1)[1].split('\'\'\'', 1)[0]
        self.assertIn('lean/turbo-lean-revision', build_script)
        self.assertIn('https://github.com/Th0rgal/turbo-lean.git', build_script)
        self.assertIn('https://static.rust-lang.org/rustup/archive/1.28.2/x86_64-unknown-linux-gnu/rustup-init', build_script)
        self.assertIn('20a06e644b0d9bd2fbdbfd52d42540bdde820ea7df86e92e533c073da0cdd43c', build_script)
        self.assertIn('--default-toolchain 1.93.0', build_script)
        self.assertIn('cargo build --release --locked', build_script)
        self.assertIn('turbo-lean --version', build_script)
        self.assertNotIn('ORB_ALLOW_RAW_LAKE_FALLBACK', build_script)
        self.assertNotIn('ORB_SKIP_TURBO_LEAN', build_script)

        for label, snippet in (('Dockerfile', source_stage), ('managed_image.py', build_script)):
            normalized = snippet.replace('\\\n', ' ')
            for line in normalized.splitlines():
                if 'apt-get' in line and 'install' in line:
                    tokens = set(line.split())
                    self.assertNotIn('cargo', tokens, f'{label} must not install unversioned apt cargo')
                    self.assertNotIn('rustc', tokens, f'{label} must not install unversioned apt rustc')

    def _enable_lakefiles(self):
        (self.root / 'lean' / 'LeanMesh').mkdir(parents=True, exist_ok=True)
        for rel in ('lean/lakefile.lean', 'lean/LeanMesh/lakefile.lean',
                    'lean/OrbNetLeaf/lakefile.lean', 'lean/OrbBin/lakefile.lean',
                    'lean/OrbNode/lakefile.lean', 'lean/OrbCore/lakefile.lean',
                    'lean/OrbLocald/lakefile.lean', 'lean/OrbDesktop/lakefile.lean'):
            (self.root / rel).write_text('-- stub\n')

    def test_upstream_path_deps_built_in_topological_order_and_manifests_cleared(self):
        self._enable_lakefiles()
        # Seed dummy workspace-scoped manifests that must be removed after upstream builds.
        for manifest in (
            self.root / 'lean/.lake/build/.turbo_verified_sources.json',
            self.root / 'lean/LeanMesh/.lake/build/.turbo_verified_sources.json',
            self.root / 'lean/OrbNetLeaf/.lake/build/.turbo_verified_sources.json',
            self.root / 'lean/OrbNetLeaf/.lake/packages/lean-sys/.lake/build/.turbo_verified_sources.json',
            self.root / 'lean/OrbBin/.lake/build/.turbo_verified_sources.json',
            self.root / 'lean/OrbNode/.lake/build/.turbo_verified_sources.json',
        ):
            manifest.parent.mkdir(parents=True, exist_ok=True)
            manifest.write_text('{}\n')

        result = self.build('--only', 'orb-core')
        self.assertEqual(result.returncode, 0, result.stderr)
        builds = [
            (c['package'], c['args'][c['args'].index('build') + 1:])
            for c in self.calls()
            if c['tool'] == 'turbo-lean' and 'build' in c['args']
        ]
        self.assertEqual(builds, [
            ('lean', ['Orb']),
            ('LeanMesh', ['LeanMesh']),
            ('OrbNetLeaf', ['LeanSys', 'OrbNetLeaf']),
            ('OrbBin', ['OrbBin']),
            ('OrbNode', ['OrbNode']),
            ('OrbCore', ['orb-core']),
        ])
        for rel in (
            'lean/.lake/build/.turbo_verified_sources.json',
            'lean/LeanMesh/.lake/build/.turbo_verified_sources.json',
            'lean/OrbNetLeaf/.lake/build/.turbo_verified_sources.json',
            'lean/OrbNetLeaf/.lake/packages/lean-sys/.lake/build/.turbo_verified_sources.json',
            'lean/OrbBin/.lake/build/.turbo_verified_sources.json',
            'lean/OrbNode/.lake/build/.turbo_verified_sources.json',
        ):
            self.assertFalse((self.root / rel).exists(), f'{rel} should be cleared for downstream adoption')

    def test_desktop_only_prebuilds_orb_spec_without_unrelated_deps(self):
        self._enable_lakefiles()
        result = self.build('--only', 'orb-desktop-native')
        self.assertEqual(result.returncode, 0, result.stderr)
        builds = [
            (c['package'], c['args'][c['args'].index('build') + 1:])
            for c in self.calls()
            if c['tool'] == 'turbo-lean' and 'build' in c['args']
        ]
        self.assertEqual(builds, [
            ('lean', ['Orb']),
            ('OrbDesktop', ['orb-desktop-native']),
        ])

    def test_nix_layer_env_controls_package_libs_and_upstream_skip(self):
        self._enable_lakefiles()
        base = self.build('--only', 'sandboxed-mcp', ORB_BUILD_PACKAGE_LIBS='1')
        self.assertEqual(base.returncode, 0, base.stderr)
        base_builds = [
            (c['package'], c['args'][c['args'].index('build') + 1:])
            for c in self.calls()
            if c['tool'] == 'turbo-lean' and 'build' in c['args']
        ]
        self.assertEqual(base_builds, [
            ('lean', ['Orb']),
            ('LeanMesh', ['LeanMesh']),
            ('OrbNetLeaf', ['LeanSys', 'OrbNetLeaf']),
            ('OrbBin', ['OrbBin', 'sandboxed-mcp']),
        ])

        self.log.unlink(missing_ok=True)
        node = self.build('--only', 'sandboxed-node', ORB_BUILD_PACKAGE_LIBS='1', ORB_SKIP_UPSTREAM_DEP_BUILDS='1')
        self.assertEqual(node.returncode, 0, node.stderr)
        node_builds = [
            (c['package'], c['args'][c['args'].index('build') + 1:])
            for c in self.calls()
            if c['tool'] == 'turbo-lean' and 'build' in c['args']
        ]
        self.assertEqual(node_builds, [
            ('OrbNode', ['OrbNode', 'orb-node']),
        ])



if __name__ == '__main__':
    unittest.main()

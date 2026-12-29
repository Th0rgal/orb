import importlib.util
import io
from pathlib import Path
import tarfile
import tempfile
import unittest
from unittest.mock import patch

spec = importlib.util.spec_from_file_location('updater', Path(__file__).with_name('update-node-harnesses.py'))
updater = importlib.util.module_from_spec(spec)
spec.loader.exec_module(updater)

class UpdateSafety(unittest.TestCase):
    def test_agy_promotes_only_a_runnable_update(self):
        for broken in (True, False):
            with self.subTest(broken=broken), tempfile.TemporaryDirectory() as directory:
                live = Path(directory) / 'agy'
                previous = live.with_name('agy.previous')
                previous.write_bytes(b'older')
                candidate = b'broken' if broken else b'#!/bin/sh\necho 1.6.3\n'
                live.write_text(
                    '#!/bin/sh\nif [ "$1" = --version ]; then echo 1.6.2; exit; fi\n'
                    'cat > "$0.new" <<EOF\n' + candidate.decode() + '\nEOF\n'
                    'chmod +x "$0.new" && mv "$0.new" "$0"\n')
                live.chmod(0o755)
                original = live.read_bytes()
                with patch.object(updater, 'AGY', live):
                    if broken:
                        with self.assertRaises(OSError):
                            updater.update_agy()
                        self.assertEqual(live.read_bytes(), original)
                        self.assertEqual(previous.read_bytes(), b'older')
                    else:
                        self.assertEqual(updater.update_agy()['version'], '1.6.3')
                        self.assertEqual(previous.read_bytes(), original)
                        self.assertEqual(live.read_bytes(), candidate + b'\n')

    def test_version_requires_component(self):
        with patch('sys.argv', ['updater', '--version', '1.2.3']):
            with self.assertRaises(SystemExit) as error: updater.main()
        self.assertEqual(error.exception.code, 2)

    def test_explicit_version_is_pinned(self):
        with tempfile.TemporaryDirectory() as directory, patch.object(updater, 'ROOT', Path(directory)), patch.object(updater.os, 'geteuid', return_value=0), patch.object(updater, 'resolve', side_effect=AssertionError('must not resolve latest')), patch.object(updater, 'reconcile', return_value={'version': '1.2.3'}) as reconcile, patch('sys.argv', ['updater', '--only', 'codex', '--version', '1.2.3']):
            # give_tree_to captures the production ROOT as a default argument.
            with patch.object(updater, 'give_tree_to'):
                updater.main()
            reconcile.assert_called_once_with('codex', '1.2.3', 'sandboxed-node')

    def test_version_rejects_paths_and_options(self):
        for version in ['../file', '--help', '1.2.3;id', 'latest']:
            with self.assertRaises(ValueError): updater.stable(version)

    def test_archive_symlink_is_rejected(self):
        blob = io.BytesIO()
        with tarfile.open(fileobj=blob, mode='w:gz') as archive:
            entry = tarfile.TarInfo('opencode'); entry.type = tarfile.SYMTYPE; entry.linkname = '/etc/passwd'; archive.addfile(entry)
        with tempfile.TemporaryDirectory() as directory:
            output = Path(directory) / 'binary'
            with self.assertRaises(ValueError): updater.extract_member(blob.getvalue(), 'opencode', output)
            self.assertFalse(output.exists())

    def test_npm_corruption_fails_integrity(self):
        with patch.object(updater, 'metadata', return_value={'dist': {'tarball': 'https://registry.npmjs.org/test', 'integrity': 'sha512-invalid'}}), patch.object(updater, 'fetch', return_value=b'corrupt'):
            with self.assertRaisesRegex(ValueError, 'integrity'): updater.npm_blob('test', '1.0.0')

    def test_contract_rejects_missing_resume(self):
        with patch.object(updater, 'run_probe', side_effect=['1.0.0', '--format --model']):
            with self.assertRaisesRegex(ValueError, 'contract'): updater.probe('/unused', 'opencode', '1.0.0', 'sandboxed-node')

    def test_incomplete_process_inventory_preserves_versions(self):
        with tempfile.TemporaryDirectory() as directory:
            root = Path(directory)
            for version in ['1.0.0','1.0.1','1.0.2']: (root/version).mkdir()
            with patch.object(updater.os, 'readlink', side_effect=PermissionError('not readable')):
                updater.prune_versions(root, root/'1.0.2')
            self.assertTrue((root/'1.0.0').exists())

    def test_vibe_resolves_pinned_release_and_checks_acp_contract(self):
        self.assertEqual(updater.resolve('vibe', {}), '2.19.1')
        self.assertEqual(updater.resolve('vibe', {'vibe': '2.20.0'}), '2.20.0')
        with patch.object(updater, 'run_probe', side_effect=['vibe-acp 2.19.1', 'Run Mistral Vibe in ACP mode']):
            self.assertEqual(updater.probe('/usr/local/bin/vibe-acp', 'vibe', '2.19.1', 'sandboxed-node'), 'vibe-acp 2.19.1')
        with patch.object(updater, 'run_probe', side_effect=['vibe-acp 2.19.1', 'legacy cli']):
            with self.assertRaisesRegex(ValueError, 'contract'):
                updater.probe('/usr/local/bin/vibe-acp', 'vibe', '2.19.1', 'sandboxed-node')

    def test_pi_resolves_latest_or_pinned_release_and_checks_rpc_contract(self):
        with patch.object(updater, 'metadata', return_value={'tag_name': 'v1.7.0'}):
            self.assertEqual(updater.resolve('pi', {}), '1.7.0')
        self.assertEqual(updater.resolve('pi', {'pi': '1.7.0'}), '1.7.0')
        with patch.object(updater, 'run_probe', side_effect=['1.7.0', '--mode <mode> --session <path> --extension <path> --model <pattern>']):
            self.assertEqual(updater.probe('/usr/local/bin/pi', 'pi', '1.7.0', 'sandboxed-node'), '1.7.0')
        with patch.object(updater, 'run_probe', side_effect=['1.7.0', '--model only']):
            with self.assertRaisesRegex(ValueError, 'contract'):
                updater.probe('/usr/local/bin/pi', 'pi', '1.7.0', 'sandboxed-node')

    def test_pi_digest_mismatch_and_symlink_archive_are_rejected(self):
        fake_release = {
            'tag_name': 'v1.7.0',
            'assets': [{
                'name': 'pi-linux-x64.tar.gz',
                'browser_download_url': 'https://github.com/earendil-works/pi/releases/download/v1.7.0/pi-linux-x64.tar.gz',
                'digest': 'sha256:0000',
            }],
        }
        with tempfile.TemporaryDirectory() as directory, \
             patch.object(updater, 'ROOT', Path(directory)), \
             patch.object(updater.platform, 'machine', return_value='x86_64'), \
             patch.object(updater, 'metadata', return_value=fake_release), \
             patch.object(updater, 'fetch', return_value=b'tampered'):
            with self.assertRaisesRegex(ValueError, 'digest mismatch'):
                updater.reconcile_pi('1.7.0', 'sandboxed-node')
        blob = io.BytesIO()
        with tarfile.open(fileobj=blob, mode='w:gz') as archive:
            entry = tarfile.TarInfo('pi/evil'); entry.type = tarfile.SYMTYPE; entry.linkname = '/etc/passwd'; archive.addfile(entry)
        with tempfile.TemporaryDirectory() as directory:
            with self.assertRaisesRegex(ValueError, 'Unexpected archive member'):
                updater.extract_strip_archive(blob.getvalue(), Path(directory))

    def test_uv_digest_mismatch_is_rejected(self):
        fake_release = {
            'tag_name': '0.13.6',
            'assets': [{
                'name': 'uv-x86_64-unknown-linux-gnu.tar.gz',
                'browser_download_url': 'https://github.com/astral-sh/uv/releases/download/0.13.6/uv-x86_64-unknown-linux-gnu.tar.gz',
                'digest': 'sha256:0000',
            }],
        }
        with patch.object(updater.Path, 'is_file', return_value=False), \
             patch.object(updater.platform, 'machine', return_value='x86_64'), \
             patch.object(updater, 'metadata', return_value=fake_release), \
             patch.object(updater, 'fetch', return_value=b'tampered'):
            with self.assertRaisesRegex(ValueError, 'digest mismatch'):
                updater.ensure_uv()


class TreeOwnership(unittest.TestCase):
    """A root run (orb-privd `update_harness`) hands /opt/sandboxed-tools back to the node user,
    whose AutoUpdate installs later bundles there (uruk, 1 Dec 2026)."""

    def test_tree_goes_back_to_the_node_user(self):
        import getpass, os, tempfile
        me = getpass.getuser()
        with tempfile.TemporaryDirectory() as td:
            root = Path(td) / 'sandboxed-tools'
            (root / 'claude' / '2.1.322').mkdir(parents=True)
            (root / 'claude' / '2.1.322' / 'claude').write_text('bin')
            self.assertTrue(updater.give_tree_to(me, root=root))
            uid = os.getuid()
            self.assertTrue(all(os.lstat(p).st_uid == uid for p in [root, *root.rglob('*')]))
            self.assertFalse(updater.give_tree_to('no-such-user-orb-test', root=root))
            self.assertFalse(updater.give_tree_to(me, root=Path(td) / 'missing'))

if __name__ == '__main__': unittest.main()


def test_agy_update_skips_when_not_installed(tmp_path, monkeypatch):
    monkeypatch.setattr(updater, 'AGY', tmp_path / 'agy')
    assert updater.update_agy() == {'skipped': 'not installed'}

#!/usr/bin/env python3
"""Offline dependency and attribution regression tests; no signing/keychain access."""
import hashlib
import importlib.util
import io
from pathlib import Path
import os
import shutil
import subprocess
import tarfile
import tempfile
import unittest

ROOT = Path(__file__).resolve().parents[1]


class DependencyTests(unittest.TestCase):
    def setUp(self):
        self.temp = tempfile.TemporaryDirectory()
        self.addCleanup(self.temp.cleanup)
        self.root = Path(self.temp.name)

    def module(self):
        script = ROOT / 'scripts/prepare-sparkle.py'
        self.assertTrue(script.exists(), 'Sparkle dependency preparer is not implemented')
        spec = importlib.util.spec_from_file_location('prepare_sparkle', script)
        module = importlib.util.module_from_spec(spec)
        spec.loader.exec_module(module)
        return module

    def archive(self, extra=(), missing=None):
        archive = self.root / 'fixture.tar.xz'
        files = {
            'LICENSE': (b'upstream license', 0o644),
            'Sparkle.framework/Versions/B/Sparkle': (b'framework binary', 0o755),
            'Sparkle.framework/Versions/B/Autoupdate': (b'installer', 0o755),
            'Sparkle.framework/Versions/B/Headers/Sparkle.h': (b'header', 0o644),
            'Sparkle.framework/Versions/B/Modules/module.modulemap': (b'module', 0o644),
            'Sparkle.framework/Versions/B/Resources/Info.plist': (b'plist', 0o644),
            **{f'bin/{tool}': (b'#!/bin/sh\nexit 0\n', 0o755)
               for tool in ('generate_keys', 'sign_update', 'generate_appcast', 'BinaryDelta')},
        }
        links = {'Sparkle.framework/Versions/Current': 'B',
                 **{f'Sparkle.framework/{name}': f'Versions/Current/{name}'
                    for name in ('Sparkle', 'Headers', 'Modules', 'Resources', 'Autoupdate')}}
        with tarfile.open(archive, 'w:xz') as tar:
            for name, (data, mode) in files.items():
                if name == missing:
                    continue
                info = tarfile.TarInfo(name)
                info.size, info.mode = len(data), mode
                tar.addfile(info, io.BytesIO(data))
            for name, target in links.items():
                info = tarfile.TarInfo(name)
                info.type, info.linkname = tarfile.SYMTYPE, target
                tar.addfile(info)
            for info, data in extra:
                tar.addfile(info, io.BytesIO(data) if data else None)
        return archive, hashlib.sha256(archive.read_bytes()).hexdigest()

    def prepare(self, archive, checksum):
        return self.module().prepare(archive, self.root / 'cache', checksum)

    def test_preserves_symlinks_modes_and_accepts_verified_cache(self):
        archive, checksum = self.archive()
        cache = self.prepare(archive, checksum)
        self.assertTrue((cache / 'Sparkle.framework/Sparkle').is_symlink())
        self.assertEqual((cache / 'Sparkle.framework/Sparkle').read_bytes(), b'framework binary')
        self.assertTrue(os.access(cache / 'bin/sign_update', os.X_OK))
        self.assertEqual(self.prepare(archive, checksum), cache)

    def test_rejects_checksum_before_extraction(self):
        archive, _ = self.archive()
        with self.assertRaisesRegex(ValueError, 'SHA-256'):
            self.prepare(archive, '0' * 64)
        self.assertFalse((self.root / 'cache').exists())

    def test_rejects_corrupt_cache_binary(self):
        archive, checksum = self.archive()
        cache = self.prepare(archive, checksum)
        (cache / 'bin/sign_update').write_bytes(b'corrupt')
        with self.assertRaisesRegex(ValueError, 'cache'):
            self.prepare(archive, checksum)

    def test_rejects_cache_with_missing_tool_or_lost_execute_mode(self):
        for damage in ('delete', 'chmod'):
            with self.subTest(damage=damage):
                archive, checksum = self.archive()
                cache = self.prepare(archive, checksum)
                tool = cache / 'bin/sign_update'
                tool.unlink() if damage == 'delete' else tool.chmod(0o644)
                with self.assertRaisesRegex(ValueError, 'cache'):
                    self.prepare(archive, checksum)
                shutil.rmtree(cache)

    def test_rejects_incomplete_archive(self):
        archive, checksum = self.archive(missing='bin/sign_update')
        with self.assertRaisesRegex(ValueError, 'required'):
            self.prepare(archive, checksum)
        self.assertFalse((self.root / 'cache').exists())

    def test_rejects_path_traversal_and_absolute_members(self):
        for name in ('../escaped', '/tmp/sparkle-escaped', 'Sparkle.framework/../../escaped'):
            with self.subTest(name=name):
                info = tarfile.TarInfo(name)
                info.size = 1
                archive, checksum = self.archive([(info, b'x')])
                with self.assertRaisesRegex(ValueError, 'Unsafe'):
                    self.prepare(archive, checksum)
                self.assertFalse((self.root / 'cache').exists())

    def test_rejects_symlink_escape_and_symlink_parent(self):
        for target in ('../../outside', '/tmp/outside'):
            with self.subTest(target=target):
                info = tarfile.TarInfo('bin/escape')
                info.type, info.linkname = tarfile.SYMTYPE, target
                archive, checksum = self.archive([(info, None)])
                with self.assertRaisesRegex(ValueError, 'Unsafe'):
                    self.prepare(archive, checksum)
        link = tarfile.TarInfo('bin/link')
        link.type, link.linkname = tarfile.SYMTYPE, '../Sparkle.framework'
        child = tarfile.TarInfo('bin/link/overwrite')
        child.size = 1
        archive, checksum = self.archive([(link, None), (child, b'x')])
        with self.assertRaisesRegex(ValueError, 'Unsafe'):
            self.prepare(archive, checksum)

    def test_rejects_symlink_chain_escape(self):
        parent = tarfile.TarInfo('Sparkle.framework/link')
        parent.type, parent.linkname = tarfile.SYMTYPE, '../bin'
        link = tarfile.TarInfo('bin/escape')
        link.type, link.linkname = tarfile.SYMTYPE, '../Sparkle.framework/link/../../outside'
        archive, checksum = self.archive([(parent, None), (link, None)])
        with self.assertRaisesRegex(ValueError, 'Unsafe'):
            self.prepare(archive, checksum)
        self.assertFalse((self.root / 'cache').exists())

    def test_rejects_special_and_duplicate_members(self):
        for kind in ('fifo', 'duplicate'):
            with self.subTest(kind=kind):
                info = tarfile.TarInfo('bin/pipe' if kind == 'fifo' else 'LICENSE')
                info.type = tarfile.FIFOTYPE if kind == 'fifo' else tarfile.REGTYPE
                archive, checksum = self.archive([(info, None)])
                with self.assertRaisesRegex(ValueError, 'Unsafe'):
                    self.prepare(archive, checksum)

    def test_rejects_symlink_tampering_and_unexpected_cache_files(self):
        for damage in ('link', 'extra'):
            with self.subTest(damage=damage):
                archive, checksum = self.archive()
                cache = self.prepare(archive, checksum)
                if damage == 'link':
                    link = cache / 'Sparkle.framework/Sparkle'
                    link.unlink()
                    link.symlink_to('/tmp/outside')
                else:
                    (cache / 'bin/extra').write_text('unexpected executable')
                with self.assertRaisesRegex(ValueError, 'cache'):
                    self.prepare(archive, checksum)
                shutil.rmtree(cache)

    def test_shell_helper_contract(self):
        helper = ROOT / 'scripts/sparkle-flags.sh'
        self.assertTrue(helper.exists(), 'Sparkle flags helper is not implemented')
        archive, checksum = self.archive()
        # A temporary project uses the genuine helper with a local preparer adapter.
        scripts = self.root / 'project/scripts'
        scripts.mkdir(parents=True)
        shutil.copy2(helper, scripts / helper.name)
        cache = self.prepare(archive, checksum)
        (scripts / 'prepare-sparkle.py').write_text(f'print({str(cache)!r})\n')
        result = subprocess.run(['bash', '-c', 'source "$1"; prepare_sparkle; '
                                 'printf "%s\\n" "$SPARKLE_ROOT" "${SPARKLE_FLAGS[@]}"',
                                 'bash', str(scripts / helper.name)], text=True, capture_output=True)
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertEqual(result.stdout.splitlines(), [str(cache), '-F', str(cache), '-framework',
                         'Sparkle', '-Xlinker', '-rpath', '-Xlinker', '@executable_path/../Frameworks'])

    def test_notices_retain_parser_and_sparkle_attribution(self):
        project = self.root / 'project'
        scripts = project / 'scripts'
        scripts.mkdir(parents=True)
        shutil.copy2(ROOT / 'scripts/prepare-notices.py', scripts)
        vendor = project / 'Vendor'
        parser = vendor / 'tree-sitter'
        parser.mkdir(parents=True)
        (vendor / 'grammars').mkdir()
        (parser / 'SOURCE.json').write_text('{"repository":"https://parser.example", "tag":"v1"}')
        (parser / 'LICENSE').write_text('parser license')
        shutil.copytree(ROOT / 'Vendor/Sparkle', vendor / 'Sparkle') if (ROOT / 'Vendor/Sparkle').exists() else None
        subprocess.run(['python3', str(scripts / 'prepare-notices.py')], check=True, capture_output=True)
        destination = project / 'MacPad/Resources/ThirdPartyNotices'
        notice = (destination / 'NOTICE.md').read_text()
        self.assertIn('tree-sitter', notice)
        self.assertIn('Sparkle', notice)
        self.assertEqual((destination / 'tree-sitter-LICENSE.txt').read_text(), 'parser license')
        self.assertEqual((destination / 'Sparkle-LICENSE.txt').read_bytes(),
                         (ROOT / 'Vendor/Sparkle/LICENSE').read_bytes())


if __name__ == '__main__':
    unittest.main()

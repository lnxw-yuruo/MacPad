#!/usr/bin/env python3
"""Validate generated release settings and packaging with isolated tool fixtures."""
import hashlib
import os
from pathlib import Path
import plistlib
import shutil
import subprocess
import tempfile
import unittest
import xml.etree.ElementTree as ET

ROOT = Path(__file__).resolve().parents[1]

class ReleaseTests(unittest.TestCase):
    def test_generated_mas_configurations(self):
        with tempfile.TemporaryDirectory() as temporary:
            root = Path(temporary)
            (root / 'scripts').mkdir()
            (root / 'MacPad.xcodeproj/xcshareddata/xcschemes').mkdir(parents=True)
            shutil.copy(ROOT / 'scripts/generate-project.py', root / 'scripts')
            subprocess.run(['python3', root / 'scripts/generate-project.py'], check=True, capture_output=True)
            project = (root / 'MacPad.xcodeproj/project.pbxproj').read_text()
            for name in ['project', 'MacPad', 'MacPadTests', 'MacPadUITests']:
                identifier = hashlib.sha1((name + 'MAS').encode()).hexdigest()[:24].upper()
                self.assertIn(identifier + ' = {isa = XCBuildConfiguration; name = MAS;', project)
            self.assertIn('CODE_SIGN_ENTITLEMENTS = "MacPad/MacPad.entitlements"', project)
            self.assertIn('MACPAD_APP_STORE', project)
            self.assertIn('CODE_SIGN_STYLE = "Automatic"', project)
            self.assertIn('ENABLE_APP_SANDBOX = "YES"', project)
            self.assertNotIn('MACPAD_TRIAL_PRODUCT_ID', project)
            self.assertNotIn('MACPAD_LIFETIME_PRODUCT_ID', project)
            self.assertFalse((root / 'MacPad.xcodeproj/xcshareddata/xcschemes/MacPad-StoreKitTests.xcscheme').exists())
            scheme = ET.parse(root / 'MacPad.xcodeproj/xcshareddata/xcschemes/MacPad-MAS.xcscheme').getroot()
            self.assertEqual(scheme.find('ArchiveAction').get('buildConfiguration'), 'MAS')
            self.assertEqual(scheme.find('LaunchAction').get('buildConfiguration'), 'MAS')

    def test_distribution_configurations_generate_crash_symbols(self):
        with tempfile.TemporaryDirectory() as temporary:
            root = Path(temporary)
            (root / 'scripts').mkdir()
            (root / 'MacPad.xcodeproj/xcshareddata/xcschemes').mkdir(parents=True)
            shutil.copy(ROOT / 'scripts/generate-project.py', root / 'scripts')
            subprocess.run(['python3', root / 'scripts/generate-project.py'], check=True, capture_output=True)
            project = (root / 'MacPad.xcodeproj/project.pbxproj').read_text()
            for mode in ['Release', 'MAS']:
                identifier = hashlib.sha1(('MacPad' + mode).encode()).hexdigest()[:24].upper()
                configuration = next(line for line in project.splitlines() if line.startswith(identifier + ' ='))
                self.assertIn('DEBUG_INFORMATION_FORMAT = "dwarf-with-dsym";', configuration)

    def test_checked_in_project_packages_all_app_sources_and_privacy_manifest(self):
        project = (ROOT / 'MacPad.xcodeproj/project.pbxproj').read_text()
        for source in (ROOT / 'MacPad').rglob('*.swift'):
            self.assertIn(f'path = "{source.relative_to(ROOT)}"', project)
        self.assertIn('MacPad/Resources/PrivacyInfo.xcprivacy', project)
        manifest = plistlib.loads((ROOT / 'MacPad/Resources/PrivacyInfo.xcprivacy').read_bytes())
        self.assertFalse(manifest['NSPrivacyTracking'])
        self.assertEqual(manifest['NSPrivacyCollectedDataTypes'], [])
        reasons = {entry['NSPrivacyAccessedAPIType']: set(entry['NSPrivacyAccessedAPITypeReasons'])
                   for entry in manifest['NSPrivacyAccessedAPITypes']}
        self.assertEqual(reasons, {
            'NSPrivacyAccessedAPICategoryFileTimestamp': {'C617.1', '3B52.1'},
            'NSPrivacyAccessedAPICategorySystemBootTime': {'35F9.1'},
            'NSPrivacyAccessedAPICategoryUserDefaults': {'CA92.1'},
        })

    def test_store_metadata(self):
        info = plistlib.loads((ROOT / 'MacPad/Resources/Info.plist').read_bytes())
        self.assertEqual(info['LSApplicationCategoryType'], 'public.app-category.developer-tools')
        self.assertEqual(info['CFBundleIdentifier'], '$(PRODUCT_BUNDLE_IDENTIFIER)')
        self.assertEqual(info['MacPadPrivacyPolicyURL'], '$(MACPAD_PRIVACY_POLICY_URL)')
        self.assertNotIn('MacPadTrialProductID', info)
        self.assertNotIn('MacPadLifetimeProductID', info)
        entitlements = plistlib.loads((ROOT / 'MacPad/MacPad.entitlements').read_bytes())
        for key in ['com.apple.security.app-sandbox', 'com.apple.security.files.user-selected.read-write', 'com.apple.security.files.bookmarks.app-scope']:
            self.assertIs(entitlements[key], True)

    def test_build_replaces_bundle_only_after_success(self):
        with tempfile.TemporaryDirectory() as temporary:
            root = Path(temporary)
            for directory in ['scripts', 'bin', 'MacPad/Resources/en.lproj', 'MacPad/Resources/ThirdPartyNotices', 'dist/MacPad.app/Contents/Resources']:
                (root / directory).mkdir(parents=True, exist_ok=True)
            shutil.copy(ROOT / 'scripts/build.sh', root / 'scripts')
            shutil.copy(ROOT / 'MacPad/Resources/Info.plist', root / 'MacPad/Resources')
            shutil.copy(ROOT / 'MacPad/Resources/PrivacyInfo.xcprivacy', root / 'MacPad/Resources')
            (root / 'MacPad/Dummy.swift').write_text('// fixture')
            (root / 'scripts/syntax-flags.sh').write_text('SYNTAX_FLAGS=()\nprepare_syntax() { :; }\n')
            (root / 'scripts/prepare-notices.py').write_text('# fixture')
            stale = root / 'dist/MacPad.app/Contents/Resources/removed.lproj'
            stale.write_text('must not survive a new bundle')
            fixtures = {
                'xcrun': '#!/bin/bash\nset -eu\nwhile [ "$1" != -o ]; do shift; done\nprintf new-binary > "$2"\n',
                'ditto': '#!/bin/bash\ncp -R "$1" "$2"\n',
                'codesign': '#!/bin/bash\nexit "${FIXTURE_SIGN_EXIT:-0}"\n'
            }
            for name, contents in fixtures.items():
                path = root / 'bin' / name
                path.write_text(contents)
                path.chmod(0o755)
            env = dict(os.environ, PATH=str(root / 'bin') + ':' + os.environ['PATH'], MACPAD_TARGET='arm64-apple-macosx13.0')
            result = subprocess.run(['bash', root / 'scripts/build.sh'], env=env, capture_output=True, text=True)
            self.assertEqual(result.returncode, 0, result.stderr)
            self.assertFalse(stale.exists(), 'deleted resources must not survive rebuild')
            bundle = root / 'dist/MacPad.app'
            info = plistlib.loads((bundle / 'Contents/Info.plist').read_bytes())
            self.assertTrue((bundle / 'Contents/Resources/PrivacyInfo.xcprivacy').is_file())
            self.assertNotIn('MacPadTrialProductID', info)
            self.assertNotIn('MacPadLifetimeProductID', info)
            self.assertEqual(info['MacPadDistributionChannel'], 'development')
            self.assertEqual(info['MacPadPrivacyPolicyURL'], '')
            self.assertEqual(info['CFBundleIdentifier'], 'local.macpad.editor')
            marker = bundle / 'preserve-after-failure'
            marker.write_text('previous successful artifact')
            result = subprocess.run(['bash', root / 'scripts/build.sh'], env=dict(env, FIXTURE_SIGN_EXIT='1'), capture_output=True, text=True)
            self.assertNotEqual(result.returncode, 0)
            self.assertTrue(marker.exists(), 'failed signing must preserve previous bundle')
            self.assertFalse(list((root / '.build').glob('build.*')), 'temporary staging cleaned')

    def test_package_rebuilds_and_uses_clean_staging(self):
        with tempfile.TemporaryDirectory() as temporary:
            root = Path(temporary)
            (root / 'scripts').mkdir()
            (root / 'bin').mkdir()
            (root / 'dist/MacPad.app').mkdir(parents=True)
            (root / 'dist/MacPad.app/version').write_text('old')
            (root / '.build/dmg').mkdir(parents=True)
            (root / '.build/dmg/stale').write_text('must never ship')
            shutil.copy(ROOT / 'scripts/package.sh', root / 'scripts')
            (root / 'scripts/build.sh').write_text('set -eu\nprintf fresh > dist/MacPad.app/version\nprintf built > build-called\n')
            fixtures = {
                'ditto': '#!/bin/bash\ncp -R "$1" "$2"\n',
                'hdiutil': '#!/bin/bash\nset -eu\nwhile [ "$1" != -srcfolder ]; do shift; done\nstaging="$2"\ntest "$(cat "$staging/MacPad.app/version")" = fresh\ntest ! -e "$staging/stale"\ntest -L "$staging/Applications"\nprintf verified > package-verified\n'
            }
            for name, contents in fixtures.items():
                path = root / 'bin' / name
                path.write_text(contents)
                path.chmod(0o755)
            env = dict(os.environ, PATH=str(root / 'bin') + ':' + os.environ['PATH'])
            result = subprocess.run(['bash', root / 'scripts/package.sh'], env=env, capture_output=True, text=True)
            self.assertEqual(result.returncode, 0, result.stderr)
            self.assertTrue((root / 'build-called').exists(), 'existing app must not bypass build')
            self.assertTrue((root / 'package-verified').exists())

if __name__ == '__main__':
    unittest.main()

#!/usr/bin/env python3
"""Synthetic bundle rejection checks; native inspection commands use deterministic fixtures."""
import json
import os
from pathlib import Path
import plistlib
import shutil
import subprocess
import tempfile
import unittest

VERIFIER = Path(__file__).with_name('verify-mas.py')


class ArtifactTests(unittest.TestCase):
    def setUp(self):
        self.tmp = tempfile.TemporaryDirectory()
        self.addCleanup(self.tmp.cleanup)
        self.root = Path(self.tmp.name)
        (self.root / 'scripts').mkdir()
        self.script = self.root / 'scripts/verify-mas.py'
        shutil.copyfile(VERIFIER, self.script)
        self.app = self.root / 'MacPad.app'
        self.contents = self.app / 'Contents'
        self.resources = self.contents / 'Resources'
        self.resources.mkdir(parents=True)
        (self.contents / 'MacOS').mkdir()
        (self.contents / 'MacOS/MacPad').write_bytes(bytes.fromhex('cffaedfe') + b'fixture')
        self.info = dict(CFBundleExecutable='MacPad', CFBundleIdentifier='org.macpad.release',
                         CFBundleIconFile='AppIcon', LSMinimumSystemVersion='13.0',
                         CFBundleLocalizations=['en', 'zh-Hans', 'ja', 'de'], MacPadDistributionChannel='app-store',
                         MacPadPrivacyPolicyURL='https://macpad.org/privacy')
        for locale in ['en', 'zh-Hans', 'ja', 'de']:
            d = self.resources / (locale + '.lproj')
            d.mkdir()
            (d / 'Localizable.strings').write_text('"key" = "value";')
        (self.resources / 'AppIcon.icns').write_bytes(b'icnsfixture')
        (self.resources / 'PrivacyInfo.xcprivacy').write_bytes(plistlib.dumps(dict(NSPrivacyTracking=False, NSPrivacyCollectedDataTypes=[])))
        shutil.copytree(VERIFIER.parent.parent / 'MacPad/Resources/ThirdPartyNotices', self.resources / 'ThirdPartyNotices')
        self.facts = dict(archs='x86_64 arm64', symbols='_main', loads='cmd LC_BUILD_VERSION\n platform 1\n minos 13.0\n' * 2,
                          libraries='/usr/lib/libSystem.B.dylib', authority='Apple Distribution: Release Owner (A1B2C3D4E5)',
                          package_leaf='3rd Party Mac Developer Installer: Release Owner (A1B2C3D4E5)',
                          package_status='signed by a certificate trusted by Mac OS X',
                          package_root_sha256='B0B1730ECBC7FF4505142C49F1295E6EDA6BCAED7E2C68C5BE91B5A11001F024', team='A1B2C3D4E5', identifier='org.macpad.release',
                          entitlements={'com.apple.application-identifier': 'A1B2C3D4E5.org.macpad.release',
                                        'com.apple.developer.team-identifier': 'A1B2C3D4E5',
                                        'com.apple.security.app-sandbox': True,
                                        'com.apple.security.files.user-selected.read-write': True,
                                        'com.apple.security.files.bookmarks.app-scope': True})
        self.bin = self.root / 'bin'
        self.bin.mkdir()
        tool = self.bin / 'fixture-tool'
        tool.write_text('''#!/usr/bin/env python3
import json,os,pathlib,plistlib,sys
f=json.loads(pathlib.Path(os.environ['MAS_TEST_FACTS']).read_text()); name=pathlib.Path(sys.argv[0]).name
if name=='lipo': print(f['archs'])
elif name=='nm': print(f['symbols'])
elif name=='otool': print(f.get('hidden_libraries', f['libraries']) if '-L' in sys.argv and sys.argv[-1].endswith('/hidden') else (f['libraries'] if '-L' in sys.argv else f['loads']))
elif name=='codesign':
 if '--test-requirement' in sys.argv:
  policy=sys.argv[sys.argv.index('--test-requirement')+1]
  pathlib.Path(os.environ['MAS_TEST_FACTS']).with_name('policy-argument.txt').write_text(policy)
  assert policy.startswith('='), 'codesign treats a requirement without = as a file path'
  assert 'anchor apple generic' in policy and 'certificate leaf[subject.OU]' in policy and 'certificate leaf[subject.CN]' in policy
  sys.exit(f.get('policy_status',0))
 elif '--verify' in sys.argv: sys.exit(f.get('signature_status',0))
 elif '--entitlements' in sys.argv: sys.stdout.buffer.write(plistlib.dumps(f['entitlements']))
 else: print('Identifier='+f['identifier']+'\\nTeamIdentifier='+f['team']+'\\nAuthority='+f['authority']+'\\nAuthority=Apple Worldwide Developer Relations Certification Authority\\nAuthority=Apple Root CA',file=sys.stderr)
''')
        tool.chmod(0o755)
        for name in ['lipo', 'nm', 'otool', 'codesign']:
            (self.bin / name).symlink_to(tool)

    def verify(self, signed=False, distribution=False, archive=False, isolate=False):
        (self.contents / 'Info.plist').write_bytes(plistlib.dumps(self.info))
        facts = self.root / 'facts.json'
        facts.write_text(json.dumps(self.facts))
        path = self.app
        flag = '--app'
        if archive:
            path = self.root / 'Release.xcarchive'
            target = path / 'Products/Applications/MacPad.app'
            target.parent.mkdir(parents=True, exist_ok=True)
            shutil.copytree(self.app, target, dirs_exist_ok=True)
            flag = '--archive'
        args = ['python3', str(self.script), flag, str(path)]
        if isolate:
            target = self.root / '.build/mas-validation/Build/Products/MAS/MacPad.app'
            target.parent.mkdir(parents=True)
            shutil.copytree(self.app, target)
            args = ['python3', str(self.script)]
        if signed:
            args += ['--signed', '--bundle-id', 'org.macpad.release', '--team-id', 'A1B2C3D4E5',
                     '--privacy-policy-url', 'https://macpad.org/privacy']
        if distribution:
            args += ['--distribution']
        return subprocess.run(args, env={**os.environ, 'PATH': str(self.bin)+os.pathsep+os.environ['PATH'], 'MAS_TEST_FACTS': str(facts)}, text=True, capture_output=True)

    def reject(self, fragment, **kwargs):
        result = self.verify(**kwargs)
        self.assertNotEqual(result.returncode, 0, result.stdout)
        self.assertIn(fragment.lower(), (result.stdout + result.stderr).lower())

    def test_unsigned_explicit_app_is_read_only(self):
        result = self.verify()
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertTrue(self.app.exists())
        self.assertIn('signature not verified', result.stdout.lower())

    def test_no_arguments_preserve_isolated_unsigned_artifact(self):
        result = self.verify(isolate=True)
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertFalse((self.root / '.build/mas-validation/Build/Products/MAS/MacPad.app').exists())
        self.assertEqual(len(list((self.root / '.build').glob('mas-artifact.*/MacPad-MAS.package'))), 1)
        self.assertIn('signature not verified', result.stdout)

    def test_reject_nested_test_environment_metadata(self):
        self.info['LSEnvironment'] = {'MACPAD_TEST_MODE': '1'}
        self.reject('metadata')

    def test_reject_nested_plist_test_environment(self):
        (self.resources / 'BuildMetadata.plist').write_bytes(plistlib.dumps({'LSEnvironment': {'MACPAD_TEST_ROOT': '/tmp/test'}}))
        self.reject('metadata')

    def test_reject_missing_native_library_license(self):
        (self.resources / 'ThirdPartyNotices/tree-sitter-LICENSE.txt').unlink()
        self.reject('notices')

    def test_signed_archive_and_distribution(self):
        for options in [dict(signed=True, archive=True), dict(signed=True, distribution=True)]:
            result = self.verify(**options)
            self.assertEqual(result.returncode, 0, result.stderr)

    def test_reject_missing_architecture(self):
        self.facts['archs'] = 'arm64'
        self.reject('architecture')

    def test_ignore_linker_and_source_versions(self):
        self.facts['loads'] = ('cmd LC_BUILD_VERSION\n minos 13.0\n tool 3\n version 27106.1\n'
                               'cmd LC_SOURCE_VERSION\n version 0.0\n') * 2
        result = self.verify()
        self.assertEqual(result.returncode, 0, result.stderr)

    def test_reject_deployment_target(self):
        self.facts['loads'] = 'cmd LC_BUILD_VERSION\n minos 14.0\n'
        self.reject('minimum macos')

    def test_reject_missing_resource(self):
        (self.resources / 'ja.lproj/Localizable.strings').unlink()
        self.reject('ja')

    def test_reject_direct_and_test_metadata(self):
        for key in ['MacPadLicenseServer', 'MacPadTrialProductID', 'MacPadLifetimeProductID', 'SUFeedURL', 'MACPAD_TEST_ROOT', 'MacPadQAStoreKitFixture']:
            with self.subTest(key=key):
                self.info[key] = 'test'
                self.reject('metadata')
                del self.info[key]

    def test_reject_forbidden_files_anywhere(self):
        for name in ['Nested/Test.storekit', 'Nested/StoreKitTest.framework/binary', 'Nested/Sparkle.framework/binary']:
            with self.subTest(name=name):
                p = self.contents / name
                p.parent.mkdir(parents=True, exist_ok=True)
                p.write_bytes(b'fixture')
                self.reject('forbidden')
                shutil.rmtree(self.contents / 'Nested')

    def test_reject_forbidden_binary_load_and_symbols(self):
        for field, value, message in [('libraries', '/Frameworks/Sparkle.framework/Sparkle', 'forbidden'),
                                      ('libraries', '@rpath/libtree-sitter.dylib', 'static'),
                                      ('loads', 'cmd LC_LOAD_DYLIB\n name StoreKitTest.framework/StoreKitTest', 'forbidden'),
                                      ('symbols', '_DirectLicenseService', 'license')]:
            with self.subTest(field=field):
                old = self.facts[field]
                self.facts[field] = value
                self.reject(message)
                self.facts[field] = old

    def test_reject_nested_binary(self):
        p = self.contents / 'Resources/hidden'
        p.write_bytes(bytes.fromhex('cffaedfe') + b'fixture')
        self.facts['hidden_libraries'] = '/Frameworks/StoreKitTest.framework/StoreKitTest'
        self.reject('forbidden')

    def test_signed_reject_identity_and_permissions(self):
        for key, value, message in [('team', 'Z9Z9Z9Z9Z9', 'team'), ('identifier', 'org.other.app', 'identifier'), ('signature_status', 1, 'codesign')]:
            with self.subTest(key=key):
                old = self.facts.get(key)
                self.facts[key] = value
                self.reject(message, signed=True)
                if old is None: del self.facts[key]
                else: self.facts[key] = old
        for key in list(self.facts['entitlements']):
            with self.subTest(entitlement=key):
                old = self.facts['entitlements'][key]
                self.facts['entitlements'][key] = False
                self.reject('entitlement', signed=True)
                self.facts['entitlements'][key] = old

    def test_distribution_reject_debug_and_archive_preserves_signing_semantics(self):
        self.facts['entitlements']['com.apple.security.get-task-allow'] = True
        self.reject('get-task-allow', signed=True, distribution=True)
        self.assertEqual(self.verify(signed=True, archive=True).returncode, 0)

    def build(self, action, package=False, signing=None):
        shutil.rmtree(self.root / '.build', ignore_errors=True)
        (self.root / 'xcode-calls.jsonl').unlink(missing_ok=True)
        (self.contents / 'Info.plist').write_bytes(plistlib.dumps(self.info))
        facts = self.root / 'facts.json'
        facts.write_text(json.dumps(self.facts))
        if action in ('export', 'package'):
            target = self.root / '.build/MacPad-MAS.xcarchive/Products/Applications/MacPad.app'
            target.parent.mkdir(parents=True)
            shutil.copytree(self.app, target)
        shutil.copyfile(VERIFIER.with_name('build-mas.sh'), self.root / 'scripts/build-mas.sh')
        for name, source in {
            'node': '#!/bin/sh\nexit 0\n',
            'xcodebuild': """#!/usr/bin/env python3
import json,os,pathlib,shutil,sys
args=sys.argv
with open(os.environ['MAS_TEST_XCODE_CALLS'],'a') as log: log.write(json.dumps(args)+'\\n')
if '-exportArchive' in args:
 out=pathlib.Path(args[args.index('-exportPath')+1]); out.mkdir(parents=True,exist_ok=True)
 if os.environ['MAS_TEST_PACKAGE']=='1': (out/'MacPad.pkg').write_bytes(b'fixture')
 else: shutil.copytree(os.environ['MAS_TEST_APP'],out/'MacPad.app')
else:
 out=pathlib.Path(args[args.index('-archivePath')+1])/'Products/Applications/MacPad.app'
 out.parent.mkdir(parents=True,exist_ok=True); shutil.copytree(os.environ['MAS_TEST_APP'],out)
""",
            'productbuild': """#!/usr/bin/env python3
import json,os,pathlib,sys
with open(os.environ['MAS_TEST_PRODUCTBUILD_CALLS'],'a') as log: log.write(json.dumps(sys.argv)+'\\n')
pathlib.Path(sys.argv[-1]).write_bytes(b'fixture installer')
""",
            'pkgutil': """#!/usr/bin/env python3
import os,pathlib,shutil,sys
f=__import__('json').loads(pathlib.Path(os.environ['MAS_TEST_FACTS']).read_text())
if '--check-signature' in sys.argv:
 print('Package \"MacPad.pkg\":\\n   Status: '+f['package_status']+'\\n   Certificate Chain:\\n    1. '+f['package_leaf']+'\\n    2. Apple Worldwide Developer Relations Certification Authority\\n    3. Apple Root CA\\n       SHA256 Fingerprint:\\n         '+f['package_root_sha256'])
 sys.exit(f.get('package_signature_status',0))
out=pathlib.Path(sys.argv[-1])/'Payload/MacPad.app'
out.parent.mkdir(parents=True); shutil.copytree(os.environ['MAS_TEST_APP'],out)
""",
        }.items():
            p = self.bin / name
            p.write_text(source)
            p.chmod(0o755)
        clean_env = {key: value for key, value in os.environ.items() if not key.startswith('MACPAD_MAS_')}
        env = {**clean_env, 'PATH': str(self.bin)+os.pathsep+os.environ['PATH'],
               'MAS_TEST_XCODE_CALLS': str(self.root / 'xcode-calls.jsonl'),
               'MAS_TEST_PRODUCTBUILD_CALLS': str(self.root / 'productbuild-calls.jsonl'),
               'MAS_TEST_FACTS': str(facts), 'MAS_TEST_APP': str(self.app), 'MAS_TEST_PACKAGE': str(int(package)),
               'MACPAD_BUNDLE_ID': 'org.macpad.release', 'DEVELOPMENT_TEAM': 'A1B2C3D4E5',
               'MACPAD_PRIVACY_POLICY_URL': 'https://macpad.org/privacy'}
        env.update(signing or {})
        return subprocess.run(['bash', str(self.root / 'scripts/build-mas.sh'), action], env=env, text=True, capture_output=True)

    def test_partial_manual_signing_rejected_before_xcodebuild(self):
        for key in ['MACPAD_MAS_SIGNING_IDENTITY', 'MACPAD_MAS_PROVISIONING_PROFILE']:
            for action in ['archive', 'export']:
                with self.subTest(key=key, action=action):
                    result = self.build(action, signing={key: 'Explicit signing value'})
                    self.assertNotEqual(result.returncode, 0, result.stdout)
                    self.assertIn('both', result.stderr)
                    self.assertFalse((self.root / 'xcode-calls.jsonl').exists())

    def test_manual_archive_passes_exact_existing_identity_and_profile(self):
        signing = {'MACPAD_MAS_SIGNING_IDENTITY': 'Apple Distribution: Release Owner (A1B2C3D4E5)',
                   'MACPAD_MAS_PROVISIONING_PROFILE': 'MacPad Mac App Store 2026'}
        result = self.build('archive', signing=signing)
        self.assertEqual(result.returncode, 0, result.stderr)
        args = json.loads((self.root / 'xcode-calls.jsonl').read_text())
        for argument in ['CODE_SIGN_STYLE=Manual', 'CODE_SIGN_IDENTITY='+signing['MACPAD_MAS_SIGNING_IDENTITY'],
                         'PROVISIONING_PROFILE_SPECIFIER='+signing['MACPAD_MAS_PROVISIONING_PROFILE']]:
            self.assertIn(argument, args)
        self.assertNotIn('-allowProvisioningUpdates', args)

    def test_manual_export_selects_app_profile_and_optional_installer(self):
        signing = {'MACPAD_MAS_SIGNING_IDENTITY': 'Apple Distribution: Release Owner (A1B2C3D4E5)',
                   'MACPAD_MAS_PROVISIONING_PROFILE': 'MacPad Mac App Store 2026',
                   'MACPAD_MAS_INSTALLER_IDENTITY': '3rd Party Mac Developer Installer: Release Owner (A1B2C3D4E5)'}
        result = self.build('export', package=True, signing=signing)
        self.assertEqual(result.returncode, 0, result.stderr)
        options = plistlib.loads((self.root / '.build/ExportOptions-MAS.plist').read_bytes())
        self.assertEqual(options['signingStyle'], 'manual')
        self.assertEqual(options['signingCertificate'], signing['MACPAD_MAS_SIGNING_IDENTITY'])
        self.assertEqual(options['provisioningProfiles'], {'org.macpad.release': signing['MACPAD_MAS_PROVISIONING_PROFILE']})
        self.assertEqual(options['installerSigningCertificate'], signing['MACPAD_MAS_INSTALLER_IDENTITY'])
        self.assertNotIn('-allowProvisioningUpdates', (self.root / 'xcode-calls.jsonl').read_text())

    def test_automatic_signing_default_preserved(self):
        result = self.build('export')
        self.assertEqual(result.returncode, 0, result.stderr)
        options = plistlib.loads((self.root / '.build/ExportOptions-MAS.plist').read_bytes())
        self.assertEqual(options['signingStyle'], 'automatic')
        for key in ['signingCertificate', 'provisioningProfiles', 'installerSigningCertificate']:
            self.assertNotIn(key, options)

    def test_build_archive_checks_actual_signature(self):
        self.facts['signature_status'] = 1
        result = self.build('archive')
        self.assertNotEqual(result.returncode, 0)
        self.assertIn('codesign', result.stderr)

    def test_export_checks_final_distribution_entitlements(self):
        self.facts['entitlements']['com.apple.security.get-task-allow'] = True
        result = self.build('export')
        self.assertNotEqual(result.returncode, 0)
        self.assertIn('get-task-allow', result.stderr)

    def test_export_expands_and_verifies_actual_package(self):
        result = self.build('export', package=True)
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertIn('distribution signature verified', result.stdout)

    def test_signed_reject_stale_expected_production_metadata(self):
        original = self.info['MacPadPrivacyPolicyURL']
        self.info['MacPadPrivacyPolicyURL'] = 'https://macpad.org/old-privacy'
        self.reject('MacPadPrivacyPolicyURL', signed=True)
        self.info['MacPadPrivacyPolicyURL'] = original

    def test_build_archive_rejects_stale_production_config(self):
        self.info['MacPadPrivacyPolicyURL'] = 'https://macpad.org/previous-privacy'
        result = self.build('archive')
        self.assertNotEqual(result.returncode, 0, result.stdout)
        self.assertIn('MacPadPrivacyPolicyURL', result.stderr)

    def test_export_rejects_stale_archive_privacy_config(self):
        self.info['MacPadPrivacyPolicyURL'] = 'https://macpad.org/old-privacy'
        result = self.build('export')
        self.assertNotEqual(result.returncode, 0, result.stdout)
        self.assertIn('MacPadPrivacyPolicyURL', result.stderr)

    def test_distribution_passes_literal_requirement_source(self):
        result = self.verify(signed=True, distribution=True)
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertEqual((self.root / 'policy-argument.txt').read_text(),
                         '=anchor apple generic and certificate leaf[subject.OU] = "A1B2C3D4E5" '
                         'and certificate leaf[subject.CN] = "Apple Distribution: Release Owner (A1B2C3D4E5)"')

    def test_distribution_rejects_failed_apple_certificate_policy(self):
        self.facts['policy_status'] = 1
        self.reject('test-requirement', signed=True, distribution=True)

    def test_distribution_accepts_legacy_mac_app_authority(self):
        self.facts['authority'] = '3rd Party Mac Developer Application: Release Owner (A1B2C3D4E5)'
        result = self.verify(signed=True, distribution=True)
        self.assertEqual(result.returncode, 0, result.stderr)

    def test_distribution_rejects_wrong_app_signing_role(self):
        for authority in ['Apple Development: Release Owner (A1B2C3D4E5)',
                          'Developer ID Application: Release Owner (A1B2C3D4E5)']:
            with self.subTest(authority=authority):
                self.facts['authority'] = authority
                self.reject('MAS distribution authority', signed=True, distribution=True)
                self.assertEqual(self.verify(signed=True, archive=True).returncode, 0)

    def test_export_rejects_unsigned_or_wrong_installer(self):
        for facts in [dict(package_signature_status=1),
                      dict(package_status='no signature'),
                      dict(package_leaf='Developer ID Installer: Release Owner (A1B2C3D4E5)'),
                      dict(package_leaf='3rd Party Mac Developer Installer: Other Owner (Z9Z9Z9Z9Z9)')]:
            with self.subTest(facts=facts):
                original = self.facts.copy()
                self.facts.update(facts)
                result = self.build('export', package=True)
                self.assertNotEqual(result.returncode, 0, result.stdout)
                self.assertIn('installer', result.stderr.lower())
                self.assertEqual(list((self.root / '.build').glob('mas-export.*/expanded.*')), [])
                self.facts = original
                shutil.rmtree(self.root / '.build')

    def test_accept_observed_apple_mas_installer_status(self):
        self.facts['package_status'] = 'signed by a developer certificate issued by Apple (Development)'
        result = self.build('export', package=True)
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertIn('PASS MAS installer signature', result.stdout)

    def test_reject_untrusted_expired_or_non_apple_root_installer(self):
        for facts in [dict(package_status='signed by an untrusted certificate'),
                      dict(package_status='signed by a certificate that has since expired'),
                      dict(package_root_sha256='00' * 32)]:
            with self.subTest(facts=facts):
                original = self.facts.copy()
                self.facts.update(facts)
                result = self.build('export', package=True)
                self.assertNotEqual(result.returncode, 0, result.stdout)
                self.assertIn('installer', result.stderr.lower())
                self.assertEqual(list((self.root / '.build').glob('mas-export.*/expanded.*')), [])
                self.facts = original

    def test_package_requires_explicit_existing_installer_identity(self):
        result = self.build('package')
        self.assertNotEqual(result.returncode, 0)
        self.assertIn('MACPAD_MAS_INSTALLER_IDENTITY', result.stderr)
        self.assertFalse((self.root / 'productbuild-calls.jsonl').exists())

    def test_package_uses_productbuild_then_validates_installer_and_payload(self):
        identity = '3rd Party Mac Developer Installer: Release Owner (A1B2C3D4E5)'
        result = self.build('package', signing={'MACPAD_MAS_INSTALLER_IDENTITY': identity})
        self.assertEqual(result.returncode, 0, result.stderr)
        args = json.loads((self.root / 'productbuild-calls.jsonl').read_text())
        self.assertEqual(args[1:6], ['--sign', identity, '--component',
                         '.build/MacPad-MAS.xcarchive/Products/Applications/MacPad.app', '/Applications'])
        self.assertTrue(args[-1].endswith('/MacPad.pkg'))
        self.assertIn('PASS MAS installer signature', result.stdout)
        self.assertIn('distribution signature verified', result.stdout)
        self.assertEqual(len(list((self.root / '.build').glob('mas-package.*/expanded.*/package/Payload/MacPad.app'))), 1)
        self.assertFalse((self.root / 'xcode-calls.jsonl').exists())

    def test_package_rejects_development_archive_before_productbuild(self):
        self.facts['authority'] = 'Apple Development: Release Owner (A1B2C3D4E5)'
        result = self.build('package', signing={'MACPAD_MAS_INSTALLER_IDENTITY': 'Existing installer'})
        self.assertNotEqual(result.returncode, 0)
        self.assertIn('MAS distribution authority', result.stderr)
        self.assertFalse((self.root / 'productbuild-calls.jsonl').exists())

    def test_reject_missing_german_resource(self):
        (self.resources / 'de.lproj/Localizable.strings').unlink()
        self.reject('Missing localization resource: de')

    def test_reject_missing_german_metadata(self):
        self.info['CFBundleLocalizations'].remove('de')
        self.reject('Missing localization metadata: de')

    def test_signed_reject_placeholders(self):
        self.info['MacPadPrivacyPolicyURL'] = 'https://example.com/privacy'
        self.reject('placeholder', signed=True)


if __name__ == '__main__':
    unittest.main()

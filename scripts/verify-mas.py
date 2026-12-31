#!/usr/bin/env python3
"""Inspect a MAS app without launching it. No arguments isolates the unsigned build.

--signed checks an archive's signature and sandbox identity. Add --distribution
only for a final exported app: archive signing may legitimately allow debugging.
An unsigned check is structural evidence only, never signing or StoreKit evidence.
"""
import argparse
import os
from pathlib import Path
import plistlib
import re
import subprocess
import sys
import tempfile
from urllib.parse import urlparse


class ValidationError(Exception):
    pass


def require(condition, message):
    if not condition:
        raise ValidationError(message)


def command(*args):
    result = subprocess.run(args, capture_output=True, env={**os.environ, 'LC_ALL': 'C', 'LANG': 'C'})
    require(result.returncode == 0, f"{' '.join(map(str, args))} failed: {result.stderr.decode(errors='replace').strip()}")
    return result.stdout.decode(errors='replace'), result.stderr.decode(errors='replace')


def plist(path):
    try:
        value = plistlib.loads(path.read_bytes())
    except (OSError, ValueError, plistlib.InvalidFileException) as error:
        raise ValidationError(f'Cannot read plist {path}: {error}') from error
    require(isinstance(value, dict), f'Expected plist dictionary: {path}')
    return value


def placeholder(value):
    return not isinstance(value, str) or not value.strip() or bool(re.search(
        r'example|placeholder|your[_ .-]|\$\(|\$\{|<|>|^local\.|^test\.|^com\.apple\.', value, re.I))


def validate_installer(package, team_id):
    """pkgutil(1) reports signature trust and the ordered certificate chain."""
    try:
        stdout, stderr = command('pkgutil', '--check-signature', str(package))
    except ValidationError as error:
        raise ValidationError(f'Installer signature verification failed: {error}') from error
    details = stdout + stderr
    statuses = ('signed by a certificate trusted by Mac OS X', 'signed by a certificate trusted by macOS',
                'signed by a developer certificate issued by Apple (Development)')
    status = re.search(r'^[ \t]*Status:[ \t]*(.+)$', details, re.M)
    require(status is not None and status.group(1).strip() in statuses, 'Installer has an invalid/untrusted/expired signature status')
    leaf = re.search(r'^\s*1\.\s+(.+?)\s*$', details, re.M)
    require(leaf is not None and re.fullmatch(
        r'(?:3rd Party Mac Developer Installer|Mac Installer Distribution): .+ \(' + re.escape(team_id) + r'\)', leaf.group(1)),
        'Installer must be signed by a MAS installer identity matching the expected team')
    chain = list(re.finditer(r'(?m)^[ \t]*(\d+)\.[ \t]+([^\n]+)', details))
    require(len(chain) == 3 and chain[1].group(2).strip().startswith('Apple Worldwide Developer Relations')
            and chain[-1].group(2).strip() == 'Apple Root CA',
            'Installer certificate chain must include Apple WWDR and Apple Root CA')
    # MAS submission certificates may report Apple's (Development) status even
    # with the proper Mac Developer Installer role. Pin the actual root rather
    # than relying on certificate display names or Gatekeeper status wording.
    root_details = details[chain[-1].end():]
    fingerprint = root_details.partition('SHA256 Fingerprint:')[2]
    root_hex = ''
    for line in fingerprint.splitlines():
        if not line.strip():
            continue
        if not re.fullmatch(r'[0-9a-fA-F: \t]+', line):
            break
        root_hex += re.sub(r'[^0-9a-fA-F]', '', line)
    require(root_hex.upper() == 'B0B1730ECBC7FF4505142C49F1295E6EDA6BCAED7E2C68C5BE91B5A11001F024',
            'Installer certificate root SHA-256 is not the expected Apple Root CA')
    print(f'PASS MAS installer signature: {package} — {leaf.group(1)} (MAS submission; not Gatekeeper distribution)')


def validate(app, *, signed=False, bundle_id=None, team_id=None, distribution=False, privacy_policy_url=None):
    require(app.is_dir(), f'App does not exist: {app}')
    contents = app / 'Contents'
    info = plist(contents / 'Info.plist')
    require(info.get('MacPadDistributionChannel') == 'app-store', 'Invalid distribution channel metadata')
    def inspect_metadata(value):
        if isinstance(value, dict):
            for key, item in value.items():
                require(not re.search(r'license|sparkle|^SU|test|fixture|(^|[_-])QA|MacPadQA|update|productid|storekit', key, re.I),
                        f'Forbidden direct-channel/paid/test metadata: {key}')
                inspect_metadata(item)
        elif isinstance(value, list):
            for item in value:
                inspect_metadata(item)
        elif isinstance(value, str):
            require(not re.search(r'MACPAD_(?:TEST|QA)|\.storekit|StoreKitTest', value, re.I),
                    'Forbidden test environment/fixture metadata value')
    inspect_metadata(info)
    require(str(info.get('LSMinimumSystemVersion')) in ('13.0', '13.0.0'), 'Info.plist minimum macOS must be 13.0')
    executable = info.get('CFBundleExecutable', '')
    require(isinstance(executable, str) and executable and Path(executable).name == executable, 'Invalid executable metadata')
    binary = contents / 'MacOS' / executable
    require(binary.is_file(), f'Missing executable: {binary}')
    resources = contents / 'Resources'
    privacy = plist(resources / 'PrivacyInfo.xcprivacy')
    require('NSPrivacyTracking' in privacy and 'NSPrivacyCollectedDataTypes' in privacy, 'Incomplete privacy manifest')
    for language in ('en', 'zh-Hans', 'ja', 'de'):
        require(language in info.get('CFBundleLocalizations', []), f'Missing localization metadata: {language}')
        strings = resources / f'{language}.lproj/Localizable.strings'
        require(strings.is_file() and strings.stat().st_size > 0, f'Missing localization resource: {language}')
    icon_name = info.get('CFBundleIconFile', '')
    require(isinstance(icon_name, str) and icon_name and Path(icon_name).name == icon_name, 'Missing icon metadata')
    icon = resources / (icon_name if icon_name.endswith('.icns') else icon_name + '.icns')
    require(icon.is_file() and icon.read_bytes().startswith(b'icns'), f'Missing/invalid icon: {icon}')
    notices = resources / 'ThirdPartyNotices'
    notice_names = ['NOTICE.md', 'SOURCE_NOTICE.md', 'tree-sitter-LICENSE.txt',
                    'tree-sitter-lib-src-unicode-LICENSE.txt', 'vscode-theme-LICENSE.txt', 'vscode-theme-SOURCE.md']
    notice_names += [language + '-LICENSE.txt' for language in
                     ('bash', 'css', 'go', 'html', 'java', 'javascript', 'json', 'markdown',
                      'properties', 'python', 'sql', 'swift', 'typescript', 'xml', 'yaml')]
    for name in notice_names:
        require((notices / name).is_file() and (notices / name).stat().st_size > 0,
                f'Missing third-party notices: {name}')
    archs, _ = command('lipo', '-archs', str(binary))
    require(set(archs.split()) == {'arm64', 'x86_64'}, f'Expected universal arm64/x86_64 architecture; got {archs.strip()}')
    # Inspect every Mach-O by magic, regardless of file name/location/extension.
    magics = {bytes.fromhex(x) for x in ('feedface', 'cefaedfe', 'feedfacf', 'cffaedfe', 'cafebabe', 'bebafeca', 'cafebabf', 'bfbafeca')}
    binaries = []
    for path in sorted(contents.rglob('*')):
        relative = path.relative_to(contents)
        # Sparkle text notices are retained; framework/binary/runtime assets are forbidden.
        require(not any(p.lower().endswith('.storekit') or 'storekittest' in p.lower() or
                        ('sparkle' in p.lower() and p.lower() not in ('sparkle-license.txt', 'sparkle-notice.md'))
                        for p in relative.parts), f'Forbidden bundled asset: {relative}')
        if path.is_symlink():
            require(path.resolve().is_relative_to(app.resolve()), f'Bundle symlink escapes app: {relative}')
        if path.is_file():
            if path.suffix.lower() in ('.plist', '.xcent', '.entitlements'):
                inspect_metadata(plist(path))
            with path.open('rb') as stream:
                if stream.read(4) in magics:
                    binaries.append(path)
    require(binary in binaries, f'Executable is not Mach-O: {binary}')
    for mach in binaries:
        libraries, _ = command('otool', '-L', str(mach))
        loads, _ = command('otool', '-l', str(mach))
        require(not re.search(r'StoreKitTest|Sparkle', libraries + loads, re.I), f'Forbidden binary dependency/load command: {mach}')
        require(not re.search(r'(?:tree[-_]?sitter|macpadnative).*\.(?:dylib|framework)', libraries, re.I),
                f'Native parser library must be statically linked: {mach}')
        symbols, _ = command('nm', '-j', str(mach))
        require(not re.search(r'DirectLicense|LicenseServer|LicensePublicKey|EntitlementManager|PurchaseView', symbols), f'Paid/license symbols in {mach}')
        if mach == binary:
            versions = []
            for block in re.split(r'(?m)^\s*cmd ', loads)[1:]:
                if block.startswith(('LC_BUILD_VERSION', 'LC_VERSION_MIN_MACOSX')):
                    match = re.search(r'^\s*(?:minos|version)\s+(\d+\.\d+(?:\.\d+)?)\s*$', block, re.M)
                    if match:
                        versions.append(match.group(1))
            require(len(versions) >= 2 and all(v in ('13.0', '13.0.0') for v in versions),
                    f'Binary minimum macOS must be 13.0 in both slices: {mach} ({versions})')
    if signed:
        require(not placeholder(bundle_id) and re.fullmatch(r'[A-Za-z0-9-]+(?:\.[A-Za-z0-9-]+)+', bundle_id), 'Expected actual bundle identifier, not a placeholder')
        require(team_id is not None and re.fullmatch(r'[A-Z0-9]{10}', team_id) and len(set(team_id)) > 1,
                'Expected actual 10-character Apple team ID, not a placeholder')
        require(info.get('CFBundleIdentifier') == bundle_id, 'Bundle identifier does not match expected actual identifier')
        expected_config = {'MacPadPrivacyPolicyURL': privacy_policy_url}
        for key, expected in expected_config.items():
            require(not placeholder(expected) and not placeholder(info.get(key)), f'Missing/placeholder production metadata: {key}')
            require(info.get(key) == expected, f'Production metadata differs from expected configuration: {key}')
        require(urlparse(info['MacPadPrivacyPolicyURL']).scheme == 'https' and urlparse(info['MacPadPrivacyPolicyURL']).hostname,
                'Privacy policy must have an actual HTTPS URL')
        command('codesign', '--verify', '--deep', '--strict', '--verbose=2', str(app))
        stdout, stderr = command('codesign', '-dv', '--verbose=4', str(app))
        details = stdout + stderr
        require(re.search(r'^Identifier=' + re.escape(bundle_id) + r'$', details, re.M), 'Signed identifier mismatch')
        require(re.search(r'^TeamIdentifier=' + re.escape(team_id) + r'$', details, re.M), 'Signed team mismatch')
        if distribution:
            authorities = re.findall(r'^Authority=(.+)$', details, re.M)
            require(authorities and re.fullmatch(
                r'(?:Apple Distribution|3rd Party Mac Developer Application): .+ \(' + re.escape(team_id) + r'\)', authorities[0]),
                'Final app requires a MAS distribution authority matching the expected team')
            # codesign(1) -R evaluates an external requirement during verification.
            # Bind the displayed leaf role to its actual trusted Apple certificate.
            leaf_cn = authorities[0].replace('\\', '\\\\').replace('"', '\\"')
            # A leading '=' selects literal source; otherwise codesign reads a file.
            policy = (f'=anchor apple generic and certificate leaf[subject.OU] = "{team_id}" '
                      f'and certificate leaf[subject.CN] = "{leaf_cn}"')
            command('codesign', '--verify', '--strict', '--test-requirement', policy, str(app))
        stdout, _ = command('codesign', '-d', '--entitlements', ':-', str(app))
        try:
            entitlements = plistlib.loads(stdout.encode())
        except (ValueError, plistlib.InvalidFileException) as error:
            raise ValidationError(f'Cannot read signed entitlements: {error}') from error
        for key in ('com.apple.security.app-sandbox', 'com.apple.security.files.user-selected.read-write', 'com.apple.security.files.bookmarks.app-scope'):
            require(entitlements.get(key) is True, f'Missing signed entitlement: {key}')
        require(entitlements.get('com.apple.application-identifier', entitlements.get('application-identifier')) == f'{team_id}.{bundle_id}',
                'Signed application-identifier entitlement mismatch')
        require(entitlements.get('com.apple.developer.team-identifier') == team_id, 'Signed team entitlement mismatch')
        if distribution:
            require(not entitlements.get('com.apple.security.get-task-allow') and not entitlements.get('get-task-allow'),
                    'Distribution must not enable get-task-allow')


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    source = parser.add_mutually_exclusive_group()
    source.add_argument('--app', type=Path, help='Existing app/package path (never moved)')
    source.add_argument('--archive', type=Path, help='xcarchive containing one Products/Applications/*.app')
    parser.add_argument('--signed', action='store_true', help='Verify actual signature, identity and sandbox entitlements')
    parser.add_argument('--bundle-id')
    parser.add_argument('--team-id')
    parser.add_argument('--privacy-policy-url')
    parser.add_argument('--distribution', action='store_true', help='Final exported app: require Apple MAS distribution signing and reject debugging entitlements')
    args = parser.parse_args()
    require(not args.distribution or (args.signed and args.app), '--distribution requires --signed and an explicit exported --app')
    require(not (args.bundle_id or args.team_id or args.privacy_policy_url) or args.signed, 'Expected production configuration arguments require --signed')
    require(not args.signed or (args.bundle_id and args.team_id and (args.app or args.archive)), '--signed requires explicit app/archive, --bundle-id and --team-id')
    root = Path(__file__).resolve().parents[1]
    app = args.app
    if args.archive:
        apps = list((args.archive / 'Products/Applications').glob('*.app'))
        require(len(apps) == 1, f'Expected one archived app in {args.archive}; found {len(apps)}')
        app = apps[0]
    isolate = app is None
    if isolate:
        app = root / '.build/mas-validation/Build/Products/MAS/MacPad.app'
    validate(app, signed=args.signed, bundle_id=args.bundle_id, team_id=args.team_id, distribution=args.distribution,
             privacy_policy_url=args.privacy_policy_url)
    if isolate:
        out = Path(tempfile.mkdtemp(prefix='mas-artifact.', dir=root / '.build')) / 'MacPad-MAS.package'
        app.rename(out)
        app = out
    mode = ('distribution signature verified' if args.distribution else 'archive/development signature verified; distribution not verified') if args.signed else 'signature not verified (unsigned structural check)'
    print(f'PASS MAS artifact: {app} — {mode}')


if __name__ == '__main__':
    try:
        main()
    except (ValidationError, OSError) as error:
        print(f'FAIL MAS artifact: {error}', file=sys.stderr)
        sys.exit(1)

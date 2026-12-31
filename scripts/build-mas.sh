#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
verify_packaged_output() {
  python3 - "$1" "$MACPAD_BUNDLE_ID" "$DEVELOPMENT_TEAM" "$MACPAD_PRIVACY_POLICY_URL" <<'PYEXPORT'
from pathlib import Path
import runpy, subprocess, sys, tempfile
export = Path(sys.argv[1])
apps = list(export.glob('*.app'))
packages = list(export.glob('*.pkg'))
if len(apps) + len(packages) != 1:
    sys.exit(f'Expected exactly one exported app or installer package in {export}')
if packages:
    # Authenticate the installer before extracting its actual application payload.
    runpy.run_path('scripts/verify-mas.py')['validate_installer'](packages[0], sys.argv[3])
    expanded = Path(tempfile.mkdtemp(prefix='expanded.', dir=export)) / 'package'
    subprocess.run(['pkgutil', '--expand-full', str(packages[0]), str(expanded)], check=True)
    apps = list(expanded.rglob('*.app'))
    if len(apps) != 1:
        sys.exit(f'Expected exactly one app in exported installer {packages[0]}; found {len(apps)}')
subprocess.run(['python3', 'scripts/verify-mas.py', '--app', str(apps[0]), '--signed',
                '--distribution', '--bundle-id', sys.argv[2], '--team-id', sys.argv[3],
                '--privacy-policy-url', sys.argv[4]], check=True)
print(f'Export evidence preserved at {export}')
PYEXPORT
}

action="${1:-build}"
case "$action" in
  build)
    xcodebuild -project MacPad.xcodeproj -scheme MacPad-MAS -configuration MAS -derivedDataPath .build/mas-validation CODE_SIGNING_ALLOWED=NO CODE_SIGNING_REQUIRED=NO build
    python3 scripts/verify-mas.py
    ;;
  archive|export|package)
    if { [ -n "${MACPAD_MAS_SIGNING_IDENTITY:-}" ] && [ -z "${MACPAD_MAS_PROVISIONING_PROFILE:-}" ]; } ||
       { [ -z "${MACPAD_MAS_SIGNING_IDENTITY:-}" ] && [ -n "${MACPAD_MAS_PROVISIONING_PROFILE:-}" ]; }; then
      printf 'Manual signing requires both MACPAD_MAS_SIGNING_IDENTITY and MACPAD_MAS_PROVISIONING_PROFILE.\n' >&2
      exit 1
    fi
    if [ "$action" = package ] && [ -z "${MACPAD_MAS_INSTALLER_IDENTITY:-}" ]; then
      printf 'The package action requires an existing MACPAD_MAS_INSTALLER_IDENTITY.\n' >&2
      exit 1
    fi
    : "${MACPAD_BUNDLE_ID:?MACPAD_BUNDLE_ID is required}" "${DEVELOPMENT_TEAM:?DEVELOPMENT_TEAM is required}" "${MACPAD_PRIVACY_POLICY_URL:?MACPAD_PRIVACY_POLICY_URL is required}"
    settings=("PRODUCT_BUNDLE_IDENTIFIER=$MACPAD_BUNDLE_ID" "DEVELOPMENT_TEAM=$DEVELOPMENT_TEAM" "MACPAD_PRIVACY_POLICY_URL=$MACPAD_PRIVACY_POLICY_URL")
    if [ -n "${MACPAD_MAS_SIGNING_IDENTITY:-}" ]; then
      settings+=("CODE_SIGN_STYLE=Manual" "CODE_SIGN_IDENTITY=$MACPAD_MAS_SIGNING_IDENTITY" "PROVISIONING_PROFILE_SPECIFIER=$MACPAD_MAS_PROVISIONING_PROFILE")
    fi
    if [ "$action" = archive ]; then
      xcodebuild -project MacPad.xcodeproj -scheme MacPad-MAS -configuration MAS -archivePath .build/MacPad-MAS.xcarchive "${settings[@]}" archive
      python3 scripts/verify-mas.py --archive .build/MacPad-MAS.xcarchive --signed --bundle-id "$MACPAD_BUNDLE_ID" --team-id "$DEVELOPMENT_TEAM" --privacy-policy-url "$MACPAD_PRIVACY_POLICY_URL"
    elif [ "$action" = export ]; then
      python3 scripts/verify-mas.py --archive .build/MacPad-MAS.xcarchive --signed --bundle-id "$MACPAD_BUNDLE_ID" --team-id "$DEVELOPMENT_TEAM" --privacy-policy-url "$MACPAD_PRIVACY_POLICY_URL"
      mkdir -p .build
      python3 - <<'PY'
import os,plistlib
from pathlib import Path
options = {'method': 'app-store-connect', 'destination': 'export', 'signingStyle': 'automatic',
           'teamID': os.environ['DEVELOPMENT_TEAM'], 'uploadSymbols': True}
identity = os.environ.get('MACPAD_MAS_SIGNING_IDENTITY')
if identity:
    options.update(signingStyle='manual', signingCertificate=identity,
                   provisioningProfiles={os.environ['MACPAD_BUNDLE_ID']: os.environ['MACPAD_MAS_PROVISIONING_PROFILE']})
installer = os.environ.get('MACPAD_MAS_INSTALLER_IDENTITY')
if installer:
    options['installerSigningCertificate'] = installer
Path('.build/ExportOptions-MAS.plist').write_bytes(plistlib.dumps(options))
PY
      # A fresh export directory prevents accidentally validating an older export.
      export_path="$(mktemp -d .build/mas-export.XXXXXXXX)"
      xcodebuild -exportArchive -archivePath .build/MacPad-MAS.xcarchive -exportPath "$export_path" -exportOptionsPlist .build/ExportOptions-MAS.plist
      verify_packaged_output "$export_path"
    else
      # Explicit Apple productbuild workflow; never a fallback from export errors.
      app_path=.build/MacPad-MAS.xcarchive/Products/Applications/MacPad.app
      python3 scripts/verify-mas.py --app "$app_path" --signed --distribution --bundle-id "$MACPAD_BUNDLE_ID" --team-id "$DEVELOPMENT_TEAM" --privacy-policy-url "$MACPAD_PRIVACY_POLICY_URL"
      mkdir -p .build
      package_path="$(mktemp -d .build/mas-package.XXXXXXXX)"
      productbuild --sign "$MACPAD_MAS_INSTALLER_IDENTITY" --component "$app_path" /Applications "$package_path/MacPad.pkg"
      verify_packaged_output "$package_path"
    fi
    ;;
  *) printf 'Usage: bash scripts/build-mas.sh build | archive | export | package\n' >&2; exit 1;;
esac

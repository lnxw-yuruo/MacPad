#!/bin/bash
# Private loopback updater harness. Never publishes or touches an installed app.
set -euo pipefail
cd "$(dirname "$0")/.."
root="$PWD"
command="${1:-build}"
if [ "$command" != build ]; then
 stage="${2:?Usage: build-update-qa.sh sign|notarize|staple stage}"
 stage="$(cd "$stage" && pwd)"
 python3 - "$stage" <<'PY'
import plistlib,sys
from pathlib import Path
stage=Path(sys.argv[1]); roots=[]
for version in (1,2):
 p=stage/str(version)/'MacPad Update QA.package/Contents/Info.plist'
 info=plistlib.loads(p.read_bytes())
 assert info['CFBundleIdentifier']=='local.macpad.updates.qa' and info['MacPadUpdateQA'] is True
 assert info['MacPadDistributionChannel']=='update-qa'
 roots.append(info['MacPadTestRoot'])
assert roots[0]==roots[1]
PY
 for version in 1 2; do
  package="$stage/$version/MacPad Update QA.package"
  app="$stage/$version/MacPad Update QA.app"
  zip="$stage/MacPad-update-qa-$version.zip"
  if [ "$command" = notarize ]; then
   : "${NOTARY_PROFILE:?}" "${NOTARY_KEYCHAIN:?}"
   xcrun notarytool submit "$zip" --keychain-profile "$NOTARY_PROFILE" --keychain "$NOTARY_KEYCHAIN" --wait --output-format json > "$stage/notary-$version.json"
   python3 - "$stage/notary-$version.json" <<'PY'
import json,sys
assert json.load(open(sys.argv[1]))['status']=='Accepted','QA notarization was not accepted'
PY
  elif [ "$command" = sign ] || [ "$command" = staple ]; then
   mv "$package" "$app"
   trap 'if [ -d "$app" ]; then mv "$app" "$package"; fi' EXIT
   if [ "$command" = sign ]; then bash scripts/sign-update-bundle.sh "$app"; else xcrun stapler staple "$app"; xcrun stapler validate "$app"; fi
   ditto -c -k --sequesterRsrc --keepParent "$app" "$zip.new"
   mv "$zip.new" "$zip"
   mv "$app" "$package"
   trap - EXIT
  else printf 'Unknown subcommand\n' >&2; exit 1
  fi
 done
 printf '%s\n' "$stage"
 exit
fi
: "${QA_DATA_ROOT:?Explicit QA_DATA_ROOT required}"
: "${QA_FEED_URL:?Explicit QA_FEED_URL required}"
QA_PUBLIC_KEY_FILE="${QA_PUBLIC_KEY_FILE:-$root/.build/update-qa/test-only-public-key}"
export QA_DATA_ROOT QA_FEED_URL QA_PUBLIC_KEY_FILE
# Check all isolation inputs before invoking any compiler or dependency tooling.
python3 - <<'PY'
import os,base64
from pathlib import Path
from urllib.parse import urlsplit
root=Path(os.environ['QA_DATA_ROOT'])
assert root.is_absolute() and root.name.startswith('MacPad-update-qa-') and root.resolve()==root,'Invalid QA_DATA_ROOT'
u=urlsplit(os.environ['QA_FEED_URL'])
assert '?' not in os.environ['QA_FEED_URL'] and '#' not in os.environ['QA_FEED_URL'] and u.scheme=='http' and u.hostname=='127.0.0.1' and u.port and 0<u.port<65536 and not u.username and not u.password and not u.query and not u.fragment and u.path=='/updates/appcast.xml','Invalid QA_FEED_URL'
key=Path(os.environ['QA_PUBLIC_KEY_FILE']).read_text().strip()
assert len(base64.b64decode(key,validate=True))==32 and base64.b64encode(base64.b64decode(key)).decode()==key,'Invalid QA public key'
PY
mkdir -p .build/update-qa
stage="$(mktemp -d "$root/.build/update-qa/stage.XXXXXX")"
cleanup() {
 for version in 1 2; do
  if [ -d "$stage/$version/MacPad Update QA.app" ]; then mv "$stage/$version/MacPad Update QA.app" "$stage/$version/MacPad Update QA.package"; fi
 done
}
trap cleanup EXIT
source scripts/sparkle-flags.sh
prepare_sparkle
source scripts/syntax-flags.sh
python3 scripts/prepare-notices.py
sources=()
while IFS= read -r file; do sources+=("$file"); done < <(find MacPad -name '*.swift' -type f | sort)
for arch in arm64 x86_64; do
 prepare_syntax "$arch"
 xcrun swiftc -swift-version 5 -O -D MACPAD_UPDATE_QA "${SYNTAX_FLAGS[@]}" "${SPARKLE_FLAGS[@]}" -target "$arch-apple-macosx13.0" -module-cache-path .build/module-cache -module-name MacPad -parse-as-library "${sources[@]}" -o "$stage/MacPad-$arch"
done
xcrun lipo -create "$stage/MacPad-arm64" "$stage/MacPad-x86_64" -output "$stage/MacPad-universal"
for version in 1 2; do
 app="$stage/$version/MacPad Update QA.app"
 mkdir -p "$app/Contents/MacOS" "$app/Contents/Frameworks"
 cp "$stage/MacPad-universal" "$app/Contents/MacOS/MacPad"
 ditto MacPad/Resources "$app/Contents/Resources"
 ditto "$SPARKLE_ROOT/Sparkle.framework" "$app/Contents/Frameworks/Sparkle.framework"
 mv "$app/Contents/Resources/Info.plist" "$app/Contents/Info.plist"
 python3 - "$app/Contents/Info.plist" "$version" <<'PY'
import os,plistlib,sys
from pathlib import Path
p=Path(sys.argv[1]); version=sys.argv[2];info=plistlib.loads(p.read_bytes())
info.update(CFBundleIdentifier='local.macpad.updates.qa',CFBundleName='MacPad Update QA',CFBundleDisplayName='MacPad Update QA',CFBundleVersion=version,CFBundleShortVersionString='0.0.'+version,MacPadDistributionChannel='update-qa',MacPadUpdateQA=True,MacPadTestRoot=os.environ['QA_DATA_ROOT'],MacPadPrivacyPolicyURL='',SUFeedURL=os.environ['QA_FEED_URL'],SUPublicEDKey=Path(os.environ['QA_PUBLIC_KEY_FILE']).read_text().strip(),SUEnableAutomaticChecks=True,SUScheduledCheckInterval=86400,SUAutomaticallyUpdate=False,SUAllowsAutomaticUpdates=False,SUEnableSystemProfiling=False,SUVerifyUpdateBeforeExtraction=True,SURequireSignedFeed=True,SUSignedFeedFailureExpirationInterval=0,NSAppTransportSecurity={'NSAllowsLocalNetworking':True,'NSExceptionDomains':{'127.0.0.1':{'NSExceptionAllowsInsecureHTTPLoads':True,'NSIncludesSubdomains':False}}})
p.write_bytes(plistlib.dumps(info))
PY
 # Build is deliberately unsigned. Explicit sign/notarize/staple commands follow.
 ditto -c -k --sequesterRsrc --keepParent "$app" "$stage/MacPad-update-qa-$version.zip"
done
printf '%s\n' "$stage"

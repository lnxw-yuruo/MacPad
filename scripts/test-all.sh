#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
for test in distribution update-qa access-gate compact-join compact-join-editor updates json-diagnostics json-diagnostics-editor structural-formatting save-io save-lifecycle save-layout tabular-editing comparison-colors comparison-overview file-open open-ownership search-budget search-lifecycle large-file-requests comparison comparison-model comparison-layout comparison-editing file-access shortcuts core session session-failure editor regex-navigation lifecycle layout tab-bar find-panel-layout open-origin theme region-theme color-panel region-layout menu-localization highlight highlight-scroll selection-highlight selection-colors directory-search workspace-search workspace-tree workspace-state workspace-layout workspace-session file-management mapped; do
 bash "scripts/test-$test.sh"
done
python3 scripts/test-localizations.py
python3 scripts/test-release.py
python3 scripts/test-mas-artifact.py
python3 scripts/generate-project.py
plutil -lint MacPad.xcodeproj/project.pbxproj MacPad/Resources/Info.plist
for language in MacPad/Resources/*.lproj; do plutil -lint "$language/Localizable.strings"; done

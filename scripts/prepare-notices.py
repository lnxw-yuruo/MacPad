#!/usr/bin/env python3
"""Package attribution files for the native parser, grammars and Sparkle."""
from pathlib import Path
import json
import shutil

root = Path(__file__).resolve().parents[1]
vendor = root / 'Vendor'
destination = root / 'MacPad/Resources/ThirdPartyNotices'
destination.mkdir(parents=True, exist_ok=True)
components = [vendor / 'tree-sitter', *sorted((vendor / 'grammars').iterdir())]
if (vendor / 'Sparkle').is_dir():
    components.append(vendor / 'Sparkle')
lines = ['# Third-party dependencies', '', 'These components retain their individual upstream licenses.', '']
for component in components:
    if not component.is_dir():
        continue
    metadata_file = component / ('SOURCES.json' if component.name == 'Sparkle' else 'SOURCE.json')
    metadata = json.loads(metadata_file.read_text())
    name = component.name
    version = metadata.get('tag', metadata.get('version', ''))
    lines.extend([f'## {name}', '', f"{metadata['repository']} @ {version}", ''])
    licenses = sorted(path for path in component.rglob('*') if path.is_file() and (path.name.upper().startswith('LICENSE') or path.name.upper().startswith('COPYING')))
    if not licenses:
        raise SystemExit(f'Missing upstream license for {component}')
    for license_file in licenses:
        target = name + '-' + str(license_file.relative_to(component)).replace('/', '-') + '.txt'
        shutil.copy2(license_file, destination / target)
        lines.append(f'- {target}')
    if (component / 'NOTICE.md').exists():
        target = name + '-NOTICE.md'
        shutil.copy2(component / 'NOTICE.md', destination / target)
        lines.append(f'- {target}')
    lines.append('')
(destination / 'NOTICE.md').write_text('\n'.join(lines))
if (vendor / 'NOTICE.md').exists():
    shutil.copy2(vendor / 'NOTICE.md', destination / 'SOURCE_NOTICE.md')
print(f'Prepared notices for {len(components)} third-party components')

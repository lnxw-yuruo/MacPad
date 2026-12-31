#!/usr/bin/env python3
"""Embed vendored highlight queries and enumerate C compilation units, offline."""
import json
import pathlib
import sys

root = pathlib.Path(__file__).resolve().parent.parent
out = pathlib.Path(sys.argv[1])
base = root / 'Vendor' / 'grammars'
languages = {
    'java': ('java', 'src', 'java'),
    'javascript': ('javascript', 'src', 'javascript'),
    'typescript': ('typescript', 'typescript/src', 'typescript'),
    'python': ('python', 'src', 'python'),
    'json': ('json', 'src', 'json'),
    'html': ('html', 'src', 'html'),
    'css': ('css', 'src', 'css'),
    'yaml': ('yaml', 'src', 'yaml'),
    'shell': ('bash', 'src', 'bash'),
    'go': ('go', 'src', 'go'),
    'swift': ('swift', 'src', 'swift'),
    'xml': ('xml', 'xml/src', 'xml'),
    'properties': ('properties', 'src', 'properties'),
    'sql': ('sql', 'src', 'sql'),
    'markdown': ('markdown', 'tree-sitter-markdown/src', 'markdown'),
    'markdown_inline': ('markdown', 'tree-sitter-markdown-inline/src', 'markdown_inline'),
}
header = ['/* Generated from pinned vendored sources. */', '#include <tree_sitter/api.h>', '#include <string.h>']
sources = ['Vendor/tree-sitter/lib/src/lib.c', 'Vendor/MacPadSyntax/MacPadSyntax.c']
for name, (directory, source_dir, symbol) in languages.items():
    grammar = base / directory
    src = grammar / source_dir
    if not (src / 'parser.c').exists():
        raise SystemExit(f'Missing vendored {name} parser at {src}')
    sources.append(str((src / 'parser.c').relative_to(root)))
    sources.extend(str(p.relative_to(root)) for p in src.glob('scanner.c'))
    query_path = grammar / 'queries/highlights.scm'
    if not query_path.exists():
        query_path = src.parent / 'queries/highlights.scm'
    query = query_path.read_text()
    if name == 'typescript':
        query = (base / 'javascript/queries/highlights.scm').read_text() + '\n' + query
    header.append(f'extern const TSLanguage *tree_sitter_{symbol}(void);')
    header.append(f'static const char mp_query_{name}[] = ' + json.dumps(query).replace('?', r'\?') + ';')
header.append('static bool mp_language(const char *name, const TSLanguage **language, const char **query) {')
for name, (_, _, symbol) in languages.items():
    header.append(f'if (!strcmp(name, "{name}")) {{ *language = tree_sitter_{symbol}(); *query = mp_query_{name}; return true; }}')
header.extend(['return false;', '}'])
(out / 'SyntaxLanguages.h').write_text('\n'.join(header) + '\n')
(out / 'sources.txt').write_text('\n'.join(sources) + '\n')

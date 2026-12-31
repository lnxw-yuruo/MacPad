# Third-party syntax components

MacPad statically links the Tree-sitter C runtime and the vendored language grammars. Each component directory retains its upstream LICENSE and SOURCE.json with repository, pinned version or revision, and downloaded archive SHA-256. The combined manifest is SOURCES.json. Upstream copyright and license notices apply to the corresponding source files and compiled components.

The runtime is Tree-sitter v0.25.6. Grammars cover Java, JavaScript, TypeScript, Python, SQL, JSON, XML, HTML, CSS, YAML, Markdown with its inline grammar, Bash for Shell, Properties, Go and Swift. Their MIT licenses are retained alongside the sources. Query files retain their upstream attribution comments.

MacPad's query additions and source pruning are recorded in SOURCES.json. Build-time Python embeds query text into C and enumerates compilation units. Installed MacPad uses native parsing with no external parser process or network access.

Parsed categories describe syntax roles. Identifier spelling heuristics in upstream queries require no project index. The JavaScript standalone `require` builtin heuristic is omitted because this backend does not evaluate lexical-scope locals queries. Parsing is capped at 2 MiB of UTF-8 source per editor. Larger documents retain normal editing and use plain foreground text.

# Visual Studio Code theme colors

MacPad's syntax palette adapts Microsoft Visual Studio Code Dark+ and Light+ token colors to its Tree-sitter syntax roles. Theme values were retrieved from Microsoft/vscode at revision `eb50e1bf17fc87a192079dda6ab5d2b6523ee68c` on 2026-11-17. The upstream MIT license is included as `vscode-theme-LICENSE.txt`.

The following pinned files provide the token palette and inherited editor colors.

- [Dark+](https://github.com/microsoft/vscode/blob/eb50e1bf17fc87a192079dda6ab5d2b6523ee68c/extensions/theme-defaults/themes/dark_plus.json)
- [Dark base](https://github.com/microsoft/vscode/blob/eb50e1bf17fc87a192079dda6ab5d2b6523ee68c/extensions/theme-defaults/themes/dark_vs.json)
- [Light+](https://github.com/microsoft/vscode/blob/eb50e1bf17fc87a192079dda6ab5d2b6523ee68c/extensions/theme-defaults/themes/light_plus.json)
- [Light base](https://github.com/microsoft/vscode/blob/eb50e1bf17fc87a192079dda6ab5d2b6523ee68c/extensions/theme-defaults/themes/light_vs.json)
- [Selection defaults](https://github.com/microsoft/vscode/blob/eb50e1bf17fc87a192079dda6ab5d2b6523ee68c/src/vs/platform/theme/common/colors/editorColors.ts)
- [Line number and current line defaults](https://github.com/microsoft/vscode/blob/eb50e1bf17fc87a192079dda6ab5d2b6523ee68c/src/vs/editor/common/core/editorColorRegistry.ts)

MacPad maps parsed declarations, references, properties, parameters, strings, literals, comments, operators, markup, and escapes to these colors. Capture mappings include separate control-flow keywords, markup tags and attributes, JSON keys, and CSS properties/selectors/values. Language context distinguishes Java annotations from markup attributes. Links inherit editor foreground, matching upstream markup underline scopes without a foreground override. MacPad's combined emphasis role uses upstream italic foreground. Tree-sitter captures determine the available distinctions. Syntax roles approximate the upstream TextMate scopes and language-server semantic tokens.

The editor background, foreground, selection, gutter text, and current-line border use upstream values. Current-line fill remains transparent as in the upstream defaults. Theme colors are opaque sRGB values, with AppKit selecting the light or dark palette for the editor's effective appearance.

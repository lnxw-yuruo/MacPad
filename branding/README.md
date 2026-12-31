# MacPad Brand Assets

MacPad's application icon features a warm ivory sheet of paper and a turquoise pencil on a deep navy rounded-square tile (without embedded text). Marketing and repository header lockups pair the icon with vector-outlined `MacPad` wordmarks for light and dark backgrounds.

| File | Purpose |
|---|---|
| `app-icon-master.png` | Original approved transparent master artwork (`1254×1254`), preserved unmodified |
| `app-icon-1024.png` | Deterministically scaled `1024×1024` transparent PNG exported from the master |
| `AppIcon.iconset/` | Standard 10-representation macOS iconset PNGs |
| `../MacPad/Resources/AppIcon.icns` | Compiled macOS `.icns` bundle resource consumed by the app |
| `macpad-lockup-light.svg` | Dark-navy `MacPad` vector path wordmark + embedded icon for light backgrounds |
| `macpad-lockup-dark.svg` | Warm-white `MacPad` vector path wordmark + embedded icon for dark backgrounds |
| `macpad-lockup-light@2x.png`, `macpad-lockup-dark@2x.png` | Transparent PNG lockups for README headers and previews |
| `legacy/AppIcon-before-pencil.icns` | Archived earlier icon asset (not packaged into the app bundle) |

> Wordmarks in the SVG lockups are converted to vector outlines so viewers do not need any specific font installed; the icon portion inside the SVG lockup is an embedded raster PNG.

## Regenerating & Verifying Brand Assets

Run from the repository root:

```sh
swift -module-cache-path .build/brand-module-cache scripts/make-icon.swift branding/AppIcon.iconset
iconutil -c icns branding/AppIcon.iconset -o MacPad/Resources/AppIcon.icns
cp branding/AppIcon.iconset/icon_512x512@2x.png branding/app-icon-1024.png
swift -module-cache-path .build/brand-module-cache scripts/make-brand.swift
swift -module-cache-path .build/brand-module-cache MacPadTests/BrandAssetSmoke.swift
swift -module-cache-path .build/brand-module-cache scripts/check-brand.swift
```

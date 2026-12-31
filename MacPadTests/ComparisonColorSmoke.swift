import AppKit

@main struct ComparisonColorSmoke {
    @MainActor static func main() {
        func distance(_ a: NSColor, _ b: NSColor) -> CGFloat {
            let a = a.usingColorSpace(.sRGB)!, b = b.usingColorSpace(.sRGB)!
            return max(abs(a.redComponent - b.redComponent), abs(a.greenComponent - b.greenComponent), abs(a.blueComponent - b.blueComponent))
        }
        for hex in ["#000000", "#1E1E1E", "#FFFFFF", "#DDF4EE", "#123456", "#707070", "#CCAA88"] {
            let region = RegionPalette(theme: RegionTheme(backgroundHex: hex), region: .editor, fallback: NSAppearance(named: .aqua)!)
            let palette = ComparisonDifferencePalette(background: region.background, foreground: region.foreground)
            precondition(palette.rowColor(for: .equal, side: .left).alphaComponent == 0)
            precondition(palette.rowColor(for: .added, side: .left).alphaComponent == 0)
            precondition(palette.rowColor(for: .deleted, side: .right).alphaComponent == 0)
            for side in FileComparisonSide.allCases {
                let row = palette.rowColor(for: .changed, side: side)
                let inline = palette.inlineColor(for: side)
                precondition(row.alphaComponent == 1 && inline.alphaComponent == 1, "resolved backgrounds must not accumulate tinted overlays")
                precondition(distance(row, region.background) <= 0.30, "whole-row tint must stay restrained on custom backgrounds")
                precondition(RegionPalette.contrast(region.foreground, row) >= 4.5 - 0.0001)
                precondition(RegionPalette.contrast(region.foreground, inline) >= 4.5 - 0.0001)
                precondition(row == palette.rowColor(for: side == .left ? .deleted : .added, side: side))
            }
        }
        for (background, foreground) in [(NSColor.black, NSColor.white), (NSColor.white, NSColor.black)] {
            let palette = ComparisonDifferencePalette(background: background, foreground: foreground)
            let removed = palette.rowColor(for: .changed, side: .left).usingColorSpace(.sRGB)!
            let inserted = palette.rowColor(for: .changed, side: .right).usingColorSpace(.sRGB)!
            precondition(removed.redComponent > removed.greenComponent && removed.redComponent > removed.blueComponent, "left-side modifications use a red tint")
            precondition(inserted.greenComponent > inserted.redComponent && inserted.greenComponent > inserted.blueComponent, "right-side modifications use a green tint")
            for side in FileComparisonSide.allCases {
                precondition(distance(palette.inlineColor(for: side), background) > distance(palette.rowColor(for: .changed, side: side), background),
                             "changed characters must be stronger than the subtle whole-row tint")
            }
        }
        let customTheme = ComparisonDifferenceTheme(removedRowHex: "#FFD6D9", insertedRowHex: "#C8F0D4",
                                                     removedInlineHex: "#E85D68", insertedInlineHex: "#3FAE68")
        let customPalette = ComparisonDifferencePalette(background: .white, foreground: .black, custom: customTheme)
        precondition(customPalette.rowColor(for: .changed, side: .left).redComponent >
                     customPalette.rowColor(for: .changed, side: .left).greenComponent,
                     "custom left row color must be used")
        precondition(customPalette.rowColor(for: .changed, side: .right).greenComponent >
                     customPalette.rowColor(for: .changed, side: .right).redComponent,
                     "custom right row color must be used")
        precondition(RegionPalette.contrast(.black, customPalette.rowColor(for: .changed, side: .left)) >= 4.5)
        precondition(RegionPalette.contrast(.black, customPalette.rowColor(for: .changed, side: .right)) >= 4.5)
        precondition(RegionPalette.contrast(.black, customPalette.inlineColor(for: .left)) >= 4.5)
        precondition(RegionPalette.contrast(.black, customPalette.inlineColor(for: .right)) >= 4.5)
        print("PASS side-specific diff colors, dark/light/custom backgrounds, restrained rows, stronger inline spans and readable text")
    }
}

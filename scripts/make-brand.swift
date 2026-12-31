import AppKit
import CoreText

// Embed the exact icon; outline the shaped wordmark to remove font dependencies.
let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
let directory = root.appendingPathComponent("branding")
let iconData = try Data(contentsOf: directory.appendingPathComponent("app-icon-1024.png"))
let image = NSImage(data: iconData)!
let font = NSFont.systemFont(ofSize: 112, weight: .semibold)
let title = NSAttributedString(string: "MacPad", attributes: [.font: font, .kern: -3])
let line = CTLineCreateWithAttributedString(title)
let width = Int(ceil(256 + CTLineGetTypographicBounds(line, nil, nil, nil) + 40))
let height = 256
var paths: [String] = []
func n(_ v: CGFloat) -> String { String(format: "%.3f", locale: Locale(identifier: "en_US_POSIX"), Double(v)) }
for run in CTLineGetGlyphRuns(line) as! [CTRun] {
    let count = CTRunGetGlyphCount(run)
    var glyphs = [CGGlyph](repeating: 0, count: count)
    var positions = [CGPoint](repeating: .zero, count: count)
    CTRunGetGlyphs(run, CFRange(location: 0, length: 0), &glyphs)
    CTRunGetPositions(run, CFRange(location: 0, length: 0), &positions)
    let runFont = (CTRunGetAttributes(run) as NSDictionary)[kCTFontAttributeName] as! CTFont
    for index in 0..<count {
        guard let path = CTFontCreatePathForGlyph(runFont, glyphs[index], nil) else { continue }
        var d = ""
        func point(_ p: CGPoint) -> String { "\(n(p.x + positions[index].x)) \(n(p.y + positions[index].y))" }
        path.applyWithBlock { pointer in
            let e = pointer.pointee
            switch e.type {
            case .moveToPoint: d += "M\(point(e.points[0])) "
            case .addLineToPoint: d += "L\(point(e.points[0])) "
            case .addQuadCurveToPoint: d += "Q\(point(e.points[0])) \(point(e.points[1])) "
            case .addCurveToPoint: d += "C\(point(e.points[0])) \(point(e.points[1])) \(point(e.points[2])) "
            case .closeSubpath: d += "Z "
            @unknown default: break
            }
        }
        paths.append("<path d=\"\(d)\"/>")
    }
}
for (variant, hex) in [("light", "#213C5C"), ("dark", "#F5F4EE")] {
    let svg = """
    <svg xmlns="http://www.w3.org/2000/svg" width="\(width)" height="\(height)" viewBox="0 0 \(width) \(height)" role="img" aria-label="MacPad">
      <image x="28" y="28" width="200" height="200" href="data:image/png;base64,\(iconData.base64EncodedString())"/>
      <g fill="\(hex)" transform="translate(256 164) scale(1 -1)">\(paths.joined())</g>
    </svg>
    """
    try Data(svg.utf8).write(to: directory.appendingPathComponent("macpad-lockup-\(variant).svg"))
    let context = CGContext(data: nil, width: width * 2, height: height * 2, bitsPerComponent: 8,
        bytesPerRow: width * 2 * 4, space: CGColorSpace(name: CGColorSpace.sRGB)!,
        bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
    context.clear(CGRect(x: 0, y: 0, width: width * 2, height: height * 2))
    context.scaleBy(x: 2, y: 2)
    NSGraphicsContext.saveGraphicsState()
    let graphics = NSGraphicsContext(cgContext: context, flipped: false)
    NSGraphicsContext.current = graphics
    graphics.imageInterpolation = .high
    image.draw(in: NSRect(x: 28, y: 28, width: 200, height: 200))
    let rgb = variant == "light" ? [33, 60, 92] : [245, 244, 238]
    let components = rgb.map { CGFloat($0) / 255 } + [CGFloat(1)]
    let color = CGColor(colorSpace: CGColorSpace(name: CGColorSpace.sRGB)!, components: components)!
    let colored = CTLineCreateWithAttributedString(NSAttributedString(string: "MacPad", attributes: [
        .font: font, .kern: -3, NSAttributedString.Key(kCTForegroundColorAttributeName as String): color]))
    graphics.cgContext.textPosition = CGPoint(x: 256, y: 92)
    CTLineDraw(colored, graphics.cgContext)
    NSGraphicsContext.restoreGraphicsState()
    let bitmap = NSBitmapImageRep(cgImage: context.makeImage()!)
    bitmap.size = NSSize(width: width, height: height)
    try bitmap.representation(using: .png, properties: [:])!.write(to: directory.appendingPathComponent("macpad-lockup-\(variant)@2x.png"))
}
print("Generated outlined SVG and 2x PNG lockups for light/dark backgrounds")

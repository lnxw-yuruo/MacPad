import AppKit

// The approved artwork is the only source; never redraw a different icon.
guard CommandLine.arguments.count == 2 || CommandLine.arguments.count == 3 else {
    fputs("Usage: swift scripts/make-icon.swift OUTPUT.iconset [MASTER.png]\n", stderr)
    exit(1)
}
let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
let source = CommandLine.arguments.count == 3 ? URL(fileURLWithPath: CommandLine.arguments[2]) : root.appendingPathComponent("branding/app-icon-master.png")
guard let image = NSImage(contentsOf: source),
      let original = image.cgImage(forProposedRect: nil, context: nil, hints: nil),
      original.width == original.height, original.width >= 16 else {
    fputs("Master must be a readable square image of at least 16 pixels.\n", stderr)
    exit(1)
}
let target = URL(fileURLWithPath: CommandLine.arguments[1])
try FileManager.default.createDirectory(at: target, withIntermediateDirectories: true)
let names = [16: ["icon_16x16"], 32: ["icon_16x16@2x", "icon_32x32"],
    64: ["icon_32x32@2x"], 128: ["icon_128x128"],
    256: ["icon_128x128@2x", "icon_256x256"],
    512: ["icon_256x256@2x", "icon_512x512"], 1024: ["icon_512x512@2x"]]
for size in names.keys.sorted() {
    let context = CGContext(data: nil, width: size, height: size, bitsPerComponent: 8,
        bytesPerRow: size * 4, space: CGColorSpace(name: CGColorSpace.sRGB)!,
        bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
    let bounds = CGRect(x: 0, y: 0, width: size, height: size)
    context.clear(bounds)
    context.interpolationQuality = .high
    context.draw(original, in: bounds)
    let data = NSBitmapImageRep(cgImage: context.makeImage()!).representation(using: .png, properties: [:])!
    for name in names[size]! { try data.write(to: target.appendingPathComponent(name + ".png"), options: .atomic) }
}

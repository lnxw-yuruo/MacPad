import AppKit

let root = URL(fileURLWithPath: FileManager.default.currentDirectoryPath)
let temporary = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
try FileManager.default.createDirectory(at: temporary, withIntermediateDirectories: true)
defer { try? FileManager.default.removeItem(at: temporary) }
let fixture = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: 64, pixelsHigh: 64,
    bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
    colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
let red = NSColor(deviceRed: 1, green: 0, blue: 0, alpha: 1)
for y in 0..<64 { for x in 0..<64 { fixture.setColor(red, atX: x, y: y) } }
let source = temporary.appendingPathComponent("red.png")
try fixture.representation(using: .png, properties: [:])!.write(to: source)
let expected = NSBitmapImageRep(data: try Data(contentsOf: source))!.colorAt(x: 32, y: 32)!.usingColorSpace(.sRGB)!
let output = temporary.appendingPathComponent("Test.iconset")
let process = Process()
process.executableURL = URL(fileURLWithPath: "/usr/bin/xcrun")
process.arguments = ["swift", "-module-cache-path", root.appendingPathComponent(".build/brand-module-cache").path,
    root.appendingPathComponent("scripts/make-icon.swift").path, output.path, source.path]
try process.run()
process.waitUntilExit()
precondition(process.terminationStatus == 0, "icon generation must succeed")
let names = ["icon_16x16": 16, "icon_16x16@2x": 32, "icon_32x32": 32,
    "icon_32x32@2x": 64, "icon_128x128": 128, "icon_128x128@2x": 256,
    "icon_256x256": 256, "icon_256x256@2x": 512, "icon_512x512": 512,
    "icon_512x512@2x": 1024]
for (name, size) in names {
    let bitmap = NSBitmapImageRep(data: try Data(contentsOf: output.appendingPathComponent(name + ".png")))!
    precondition(bitmap.pixelsWide == size && bitmap.pixelsHigh == size)
    let color = bitmap.colorAt(x: size / 2, y: size / 2)!.usingColorSpace(.sRGB)!
    precondition(abs(color.redComponent - expected.redComponent) < 0.015 &&
        abs(color.greenComponent - expected.greenComponent) < 0.015 &&
        abs(color.blueComponent - expected.blueComponent) < 0.015,
        "generated icons must use the supplied artwork, not the old hard-coded drawing")
}
print("PASS: supplied artwork preserved across all 10 macOS icon representations")

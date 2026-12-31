import AppKit

@MainActor
enum WindowGeometry {
    static func initialContentSize(in visibleFrame: NSRect) -> NSSize {
        NSSize(width: visibleFrame.width * 0.86, height: visibleFrame.height * 0.84)
    }
    static func minimumContentSize(in visibleFrame: NSRect) -> NSSize {
        NSSize(width: min(440, visibleFrame.width * 0.75), height: min(280, visibleFrame.height * 0.6))
    }
    static func fittedFrame(_ frame: NSRect, in visibleFrame: NSRect) -> NSRect {
        let width = min(frame.width, visibleFrame.width)
        let height = min(frame.height, visibleFrame.height)
        return NSRect(x: min(max(frame.minX, visibleFrame.minX), visibleFrame.maxX - width),
                      y: min(max(frame.minY, visibleFrame.minY), visibleFrame.maxY - height),
                      width: width, height: height)
    }
    static func fit(_ window: NSWindow) {
        guard !window.styleMask.contains(.fullScreen), let screen = window.screen ?? NSScreen.main else { return }
        window.contentMinSize = minimumContentSize(in: screen.visibleFrame)
        let fitted = fittedFrame(window.frame, in: screen.visibleFrame)
        if fitted != window.frame { window.setFrame(fitted, display: true) }
    }
}

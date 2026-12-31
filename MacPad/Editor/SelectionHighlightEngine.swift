import AppKit

/// Small documents are matched in full. Larger documents use the viewport with
/// query-length margins. Scrolling refreshes matches at viewport boundaries.
@MainActor final class SelectionHighlightEngine {
    private final class Cache: NSObject {
        weak var storage: NSTextStorage?
        var revision: UInt64 = 0
        var paintedRevision: UInt64?
        var paletteSignature: String?
        var query: String?
        var viewport = NSRange(location: 0, length: 0)

        init(storage: NSTextStorage) {
            self.storage = storage
            super.init()
            NotificationCenter.default.addObserver(self, selector: #selector(edited(_:)), name: NSTextStorage.didProcessEditingNotification, object: storage)
        }

        @objc private func edited(_ notification: Notification) {
            guard storage?.editedMask.contains(.editedCharacters) == true else { return }
            revision &+= 1
        }

        deinit { NotificationCenter.default.removeObserver(self) }
    }

    private let caches = NSMapTable<NSTextView, Cache>(keyOptions: .weakMemory, valueOptions: .strongMemory)
    private let maximumViewportLength = 100_000

    func highlight(_ view: NSTextView) {
        guard !view.hasMarkedText(), let storage = view.textStorage,
              let layout = view.layoutManager, let container = view.textContainer else { return }
        let selection = view.selectedRange()
        let length = storage.length
        guard selection.length > 0,
              selection.location <= length, selection.length <= length - selection.location else {
            clear(view)
            return
        }
        let cache: Cache
        if let existing = caches.object(forKey: view), existing.storage === storage { cache = existing }
        else {
            cache = Cache(storage: storage)
            caches.setObject(cache, forKey: view)
        }
        // NSMutableString provides UTF-16 indexing without counting or copying
        // the complete document on each selection update. It is read on main.
        let source: NSString = storage.mutableString
        let query = source.substring(with: selection)
        var viewport = NSRange(location: 0, length: length)
        if length > maximumViewportLength {
            let origin = view.textContainerOrigin
            let rect = view.visibleRect.offsetBy(dx: -origin.x, dy: -origin.y)
            let glyphs = layout.glyphRange(forBoundingRect: rect, in: container)
            let characters = layout.characterRange(forGlyphRange: glyphs, actualGlyphRange: nil)
            viewport = NSIntersectionRange(characters, viewport)
            viewport.length = min(viewport.length, maximumViewportLength)
        }
        let paletteSignature = view.regionPalette?.paletteSignature ?? view.effectiveAppearance.name.rawValue
        guard cache.paletteSignature != paletteSignature || cache.query != query || cache.paintedRevision != cache.revision || cache.viewport != viewport else { return }
        layout.removeTemporaryAttribute(.backgroundColor, forCharacterRange: NSRange(location: 0, length: length))
        cache.paletteSignature = paletteSignature
        cache.query = query
        cache.paintedRevision = cache.revision
        cache.viewport = viewport
        guard viewport.length > 0 else { return }
        let start = max(0, viewport.location - selection.length)
        let end = min(length, NSMaxRange(viewport) + selection.length)
        var search = NSRange(location: start, length: end - start)
        let color = view.regionPalette?.matchingBackground ?? RegionPalette(theme: RegionTheme(), region: .editor, fallback: view.effectiveAppearance).matchingBackground
        while search.length >= selection.length {
            let match = source.range(of: query, options: .literal, range: search)
            guard match.location != NSNotFound else { break }
            let visibleMatch = NSIntersectionRange(match, viewport)
            if visibleMatch.length > 0 {
                layout.addTemporaryAttribute(.backgroundColor, value: color, forCharacterRange: visibleMatch)
            }
            let next = NSMaxRange(match)
            search = NSRange(location: next, length: end - next)
        }
    }

    func clear(_ view: NSTextView) {
        guard let cache = caches.object(forKey: view), cache.query != nil else { return }
        view.layoutManager?.removeTemporaryAttribute(.backgroundColor,
            forCharacterRange: NSRange(location: 0, length: view.textStorage?.length ?? 0))
        cache.query = nil
        cache.paintedRevision = nil
    }
}

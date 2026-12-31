import AppKit

/// A balanced interval tree keeps viewport queries proportional to intersecting tokens.
/// Original capture order is restored so nested captures retain parser precedence.
private struct HighlightTokenIndex {
    private struct Entry {
        let token: SyntaxToken
        let order: Int
    }
    private let entries: [Entry]
    private var maximumEnds: [Int]

    init(_ tokens: [SyntaxToken]) {
        entries = tokens.enumerated().map { Entry(token: $0.element, order: $0.offset) }
            .sorted { $0.token.range.location == $1.token.range.location ? $0.order < $1.order : $0.token.range.location < $1.token.range.location }
        maximumEnds = Array(repeating: 0, count: entries.count)
        if !entries.isEmpty { _ = build(0, entries.count) }
    }

    private mutating func build(_ lower: Int, _ upper: Int) -> Int {
        guard lower < upper else { return 0 }
        let middle = (lower + upper) / 2
        let end = max(NSMaxRange(entries[middle].token.range), max(build(lower, middle), build(middle + 1, upper)))
        maximumEnds[middle] = end
        return end
    }

    func tokens(intersecting range: NSRange) -> [SyntaxToken] {
        var matches: [Entry] = []
        func visit(_ lower: Int, _ upper: Int) {
            guard lower < upper else { return }
            let middle = (lower + upper) / 2
            guard maximumEnds[middle] > range.location else { return }
            visit(lower, middle)
            let entry = entries[middle]
            guard entry.token.range.location < NSMaxRange(range) else { return }
            if NSMaxRange(entry.token.range) > range.location { matches.append(entry) }
            visit(middle + 1, upper)
        }
        visit(0, entries.count)
        return matches.sorted { $0.order < $1.order }.map(\.token)
    }
}

/// Parsing and indexing run serially off the UI thread; scrolling only paints cached intervals.
@MainActor final class SyntaxHighlightEngine {
    @MainActor private final class Cache {
        let parser = SyntaxParser()
        let queue = DispatchQueue(label: "MacPad.syntax", qos: .userInitiated)
        weak var storage: NSTextStorage?
        var observer: NSObjectProtocol?
        var revision = 0
        var generation = 0
        var language = ""
        var index: HighlightTokenIndex?
        var parsedRevision: Int?
        var requestedRevision: Int?
        var pending: DispatchWorkItem?
        var needsClear = true
        var paintedRange = NSRange(location: 0, length: 0)
        var appearance: String?

        deinit {
            pending?.cancel()
            if let observer { NotificationCenter.default.removeObserver(observer) }
        }
    }

    private let caches = NSMapTable<NSTextView, Cache>(keyOptions: .weakMemory, valueOptions: .strongMemory)
    private let maximumBytes = 2 * 1024 * 1024

    private func cache(for textView: NSTextView) -> Cache {
        if let cache = caches.object(forKey: textView), cache.storage === textView.textStorage { return cache }
        caches.object(forKey: textView)?.pending?.cancel()
        let cache = Cache()
        cache.storage = textView.textStorage
        cache.observer = NotificationCenter.default.addObserver(forName: NSTextStorage.didProcessEditingNotification,
                                                                object: textView.textStorage, queue: nil) { [weak cache] notification in
            MainActor.assumeIsolated {
                guard let storage = notification.object as? NSTextStorage,
                      storage.editedMask.contains(.editedCharacters), let cache else { return }
                // TextKit edits and this cache are confined to the main thread. Attribute-only
                // changes (including font/theme changes) must not invalidate the parsed source.
                cache.revision += 1
                cache.generation += 1
                cache.pending?.cancel()
                cache.pending = nil
                cache.requestedRevision = nil
                cache.parsedRevision = nil
                cache.index = nil
                cache.needsClear = true
                cache.paintedRange.length = 0
            }
        }
        caches.setObject(cache, forKey: textView)
        return cache
    }

    func highlight(_ textView: NSTextView, language: String) {
        guard !textView.hasMarkedText(), textView.layoutManager != nil else { return }
        let cache = cache(for: textView)
        let name = language.lowercased()
        if cache.language != name {
            cache.generation += 1
            cache.pending?.cancel()
            cache.pending = nil
            cache.requestedRevision = nil
            cache.parsedRevision = nil
            cache.index = nil
            cache.language = name
            cache.needsClear = true
            cache.paintedRange.length = 0
        }
        clearInvalidatedAttributes(cache, in: textView)
        guard SyntaxParser.supportedLanguages.contains(name) else { return }
        if cache.parsedRevision == cache.revision {
            // Explicit highlight calls also handle theme changes.
            cache.paintedRange.length = 0
            paint(cache, in: textView)
            return
        }
        guard cache.requestedRevision != cache.revision else { return }
        let source = textView.string
        guard source.utf8.count <= maximumBytes else { return }
        cache.generation += 1
        let generation = cache.generation
        let revision = cache.revision
        cache.requestedRevision = revision
        let parser = cache.parser
        let work = DispatchWorkItem { [weak self, weak textView, weak cache] in
            // Parser is used only on its serial queue. The mutable cache is touched only
            // by the completion on main; stale results are rejected by revision/generation.
            let index = HighlightTokenIndex(parser.tokens(source: source, language: name))
            DispatchQueue.main.async { [weak self, weak textView, weak cache] in
                guard let self, let textView, let cache,
                      self.caches.object(forKey: textView) === cache,
                      cache.storage === textView.textStorage,
                      cache.generation == generation, cache.revision == revision,
                      cache.language == name else { return }
                cache.pending = nil
                cache.requestedRevision = nil
                guard !textView.hasMarkedText() else { return }
                cache.index = index
                cache.parsedRevision = revision
                cache.paintedRange.length = 0
                self.paint(cache, in: textView)
            }
        }
        cache.pending = work
        cache.queue.async(execute: work)
    }

    /// Called directly on bounds changes, without the source-edit debounce or a source comparison.
    func viewportDidChange(_ textView: NSTextView) {
        guard !textView.hasMarkedText(), let cache = caches.object(forKey: textView),
              cache.storage === textView.textStorage else { return }
        clearInvalidatedAttributes(cache, in: textView)
        guard cache.parsedRevision == cache.revision else { return }
        paint(cache, in: textView)
    }

    private func clearInvalidatedAttributes(_ cache: Cache, in textView: NSTextView) {
        guard cache.needsClear else { return }
        textView.layoutManager?.removeTemporaryAttribute(.foregroundColor,
            forCharacterRange: NSRange(location: 0, length: textView.textStorage?.length ?? 0))
        cache.needsClear = false
    }

    private func paint(_ cache: Cache, in textView: NSTextView) {
        guard let index = cache.index, let layout = textView.layoutManager,
              let container = textView.textContainer, let storage = textView.textStorage,
              storage.length > 0 else { return }
        let origin = textView.textContainerOrigin
        let rect = textView.visibleRect.offsetBy(dx: -origin.x, dy: -origin.y)
        let glyphs = layout.glyphRange(forBoundingRect: rect, in: container)
        let visible = NSIntersectionRange(layout.characterRange(forGlyphRange: glyphs, actualGlyphRange: nil),
                                          NSRange(location: 0, length: storage.length))
        guard visible.length > 0 else { return }
        let palette = textView.regionPalette
        let appearance = palette?.paletteSignature ?? textView.effectiveAppearance.bestMatch(from: [.aqua, .darkAqua])?.rawValue
        if cache.appearance != appearance {
            layout.removeTemporaryAttribute(.foregroundColor, forCharacterRange: NSRange(location: 0, length: storage.length))
        }
        if cache.appearance == appearance, NSIntersectionRange(cache.paintedRange, visible) == visible { return }
        // Prepaint nearby viewports without forcing TextKit to lay out offscreen paragraphs.
        // The padding cap bounds speculative work for very large visible ranges.
        let padding = min(visible.length * 2, 8192)
        let start = max(0, visible.location - padding)
        let end = min(storage.length, NSMaxRange(visible) + padding)
        let range = NSRange(location: start, length: end - start)
        layout.removeTemporaryAttribute(.foregroundColor, forCharacterRange: range)
        for token in index.tokens(intersecting: range) {
            let clipped = NSIntersectionRange(range, token.range)
            guard clipped.length > 0 else { continue }
            layout.addTemporaryAttribute(.foregroundColor,
                                         value: palette?.syntaxColor(for: token.role) ?? SyntaxTheme.color(for: token.role, appearance: textView.effectiveAppearance),
                                         forCharacterRange: clipped)
        }
        cache.paintedRange = range
        cache.appearance = appearance
    }
}

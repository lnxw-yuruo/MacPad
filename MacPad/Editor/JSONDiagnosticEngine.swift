import AppKit

/// A worker only owns its immutable input and cancellation flag, never an editor/document.
private final class JSONDiagnosticCancellation: @unchecked Sendable {
    private let lock = NSLock()
    private var value = false
    func cancel() { lock.lock(); value = true; lock.unlock() }
    var isCancelled: Bool { lock.lock(); defer { lock.unlock() }; return value }
}

@MainActor
final class JSONDiagnosticEngine {
    private weak var surface: EditorSurface?
    private var revision: UInt64 = 0
    private var running: JSONDiagnosticCancellation?
    private var pending: (revision: UInt64, source: String)?
    private var debounce: DispatchWorkItem?
    private var ready = false
    private let queue = DispatchQueue(label: "MacPad.JSONDiagnostics", qos: .userInitiated)

    init(surface: EditorSurface) { self.surface = surface }
    deinit { running?.cancel(); debounce?.cancel() }

    func invalidate(composing: Bool = false) {
        revision &+= 1
        running?.cancel()
        debounce?.cancel()
        pending = nil
        ready = false
        guard let surface else { return }
        let document = surface.document
        let length = surface.textView.textStorage?.length ?? 0
        surface.textView.layoutManager?.removeTemporaryAttribute(.spellingState, forCharacterRange: NSRange(location: 0, length: length))
        guard document.language == "JSON" else { document.jsonDiagnosticState = .inactive; return }
        guard !document.isLargeFile else { document.jsonDiagnosticState = .result(.skipped(.largeFile)); return }
        document.jsonDiagnosticState = .checking
        guard !composing, !surface.textView.hasMarkedText(), document.externalCompositionOwner == nil else { return }
        pending = (revision, document.text)
        let work = DispatchWorkItem { [weak self] in
            guard let self else { return }
            self.ready = true
            self.startLatest()
        }
        debounce = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.25, execute: work)
    }

    private func startLatest() {
        guard running == nil, ready, let request = pending else { return }
        pending = nil
        ready = false
        let token = JSONDiagnosticCancellation()
        running = token
        queue.async { [weak self] in
            let result = JSONSyntaxValidator.validate(request.source, cancelled: { token.isCancelled })
            DispatchQueue.main.async { [weak self] in
                guard let self else { return }
                self.running = nil
                if !token.isCancelled, self.revision == request.revision, let surface = self.surface,
                   surface.document.surface === surface, surface.document.language == "JSON", !surface.document.isLargeFile,
                   !surface.textView.hasMarkedText(), surface.document.externalCompositionOwner == nil {
                    surface.document.jsonDiagnosticState = .result(result)
                    if case .invalid(let diagnostic) = result, surface.textView.string.utf8.elementsEqual(request.source.utf8) {
                        self.mark(diagnostic, in: surface.textView)
                    }
                }
                self.startLatest()
            }
        }
    }

    private func mark(_ diagnostic: JSONDiagnostic, in view: NSTextView) {
        let source = view.string as NSString
        let range = diagnostic.displayRange
        guard range.length > 0, NSMaxRange(range) <= source.length else { return }
        view.layoutManager?.addTemporaryAttribute(.spellingState, value: 1, forCharacterRange: range)
    }
}

extension JSONDiagnosticReason {
    var localizationKey: String {
        switch self {
        case .unescapedControl: return "字符串内有未转义的换行或控制字符"
        case .invalidEscape: return "无效的 JSON 转义"
        case .invalidUnicodeEscape: return "Unicode 转义需要四位十六进制数字"
        case .unterminatedString: return "字符串未结束"
        case .expectedValue: return "需要 JSON 值"
        case .expectedKey: return "需要双引号字段名或右花括号"
        case .expectedColon: return "字段名后缺少冒号"
        case .expectedCommaOrEnd: return "缺少逗号或闭括号"
        case .trailingComma: return "JSON 不允许末尾逗号"
        case .trailingContent: return "JSON 值后有多余内容"
        case .invalidNumber: return "无效的 JSON 数字"
        }
    }
}
extension JSONValidationPause {
    var localizationKey: String {
        switch self {
        case .size: return "文档超过 8 MiB"
        case .depth: return "嵌套超过 512 层"
        case .time: return "校验超过时间限制"
        case .largeFile: return "大文件模式"
        }
    }
}

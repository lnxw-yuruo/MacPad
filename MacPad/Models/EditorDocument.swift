import AppKit
import Combine

@MainActor
final class EditorDocument: ObservableObject, Identifiable {
    @Published var jsonDiagnosticState: JSONDiagnosticState = .inactive
    let id: UUID
    enum Change { case text(String), metadata }
    var onChange: ((EditorDocument, Change) -> Void)?
    @Published var isLargeFile = false { didSet { if isLargeFile != oldValue { surface?.jsonDiagnosticsChanged(); surface?.tabular.refresh() } } }
    var largeLine: UInt64 = 1 { didSet { onChange?(self, .metadata) } }
    @Published var text: String { didSet { if !text.utf8.elementsEqual(oldValue.utf8) { surface?.jsonDiagnosticsChanged(); onChange?(self, .text(oldValue)) } } }
    @Published var url: URL? { didSet { diskStateRevision &+= 1 } }
    @Published var savedText: String?
    @Published var encoding: TextEncoding { didSet { onChange?(self, .metadata) } }
    @Published var lineEnding: LineEnding { didSet { onChange?(self, .metadata) } }
    @Published var hasBOM: Bool { didSet { onChange?(self, .metadata) } }
    @Published var selection: NSRange { didSet { if selection != oldValue { onChange?(self, .metadata) } } }
    @Published var language: String { didSet { if language != oldValue { surface?.jsonDiagnosticsChanged() }; onChange?(self, .metadata) } }
    @Published var tableAlignment = false { didSet { if tableAlignment != oldValue { surface?.tabular.refresh(); onChange?(self, .metadata) } } }
    var scrollY: Double = 0 { didSet { if scrollY != oldValue { onChange?(self, .metadata) } } }
    var scrollX: Double = 0 { didSet { if scrollX != oldValue { onChange?(self, .metadata) } } }
    var canEdit: () -> Bool = { true }
    var fileAccessLease: FileAccessLease?
    private(set) var diskStateRevision: UInt64 = 0
    var diskData: Data? { didSet { diskStateRevision &+= 1 } }
    var savedEncoding: TextEncoding
    var savedLineEnding: LineEnding
    var savedBOM: Bool
    var externalCompositionOwner: UUID?
    var finishExternalComposition: (() -> Void)?
    var surface: EditorSurface?
    let untitledName: String

    init(id: UUID = UUID(), text: String = "", url: URL? = nil, savedText: String? = nil,
         encoding: TextEncoding = .utf8, lineEnding: LineEnding = .lf, hasBOM: Bool = false,
         selection: NSRange = NSRange(location: 0, length: 0), name: String = "new 1") {
        self.id = id
        self.text = text
        self.url = url
        self.savedText = savedText
        self.encoding = encoding
        self.lineEnding = lineEnding
        self.hasBOM = hasBOM
        let location = max(0, min(selection.location, (text as NSString).length))
        self.selection = NSRange(location: location, length: max(0, min(selection.length, (text as NSString).length - location)))
        self.untitledName = name
        self.savedEncoding = encoding
        self.savedLineEnding = lineEnding
        self.savedBOM = hasBOM
        let mapping = ["js": "JavaScript", "ts": "TypeScript", "py": "Python", "yml": "YAML", "md": "Markdown", "sh": "Shell", "htm": "HTML"]
        let ext = url?.pathExtension.lowercased() ?? ""
        self.language = mapping[ext] ?? ["java": "Java", "sql": "SQL", "json": "JSON", "xml": "XML", "yaml": "YAML", "html": "HTML", "css": "CSS", "properties": "Properties", "go": "Go", "swift": "Swift"][ext] ?? "Plain Text"
    }

    var title: String { url?.lastPathComponent ?? untitledName }
    var isDirty: Bool {
        !text.utf8.elementsEqual((savedText ?? "").utf8) || encoding != savedEncoding || lineEnding != savedLineEnding || hasBOM != savedBOM
    }
    var lineAndColumn: (Int, Int) {
        let source = text as NSString
        let location = max(0, min(selection.location, source.length))
        let line: Int
        if let starts = surface?.ruler.starts {
            var lower = 0
            var upper = starts.count
            while lower < upper {
                let middle = (lower + upper) / 2
                if starts[middle] <= location { lower = middle + 1 } else { upper = middle }
            }
            line = max(1, lower)
        } else {
            line = source.substring(to: location).reduce(1) { $1 == "\n" ? $0 + 1 : $0 }
        }
        let start = source.lineRange(for: NSRange(location: location, length: 0)).location
        return (line, source.substring(with: NSRange(location: start, length: location - start)).count + 1)
    }

    func snapshot() -> DocumentSnapshot {
        let location = max(0, min(selection.location, (text as NSString).length))
        let length = max(0, min(selection.length, (text as NSString).length - location))
        let offset = scrollY.isFinite ? max(0, scrollY) : 0
        return DocumentSnapshot(id: id, url: url, text: text, savedText: savedText, encoding: encoding,
                         lineEnding: lineEnding, hasBOM: hasBOM, selectionLocation: location,
                         selectionLength: length, scrollOffset: offset, savedEncoding: savedEncoding, savedLineEnding: savedLineEnding, savedBOM: savedBOM, name: untitledName, language: language, isLargeFile: isLargeFile, largeLine: largeLine, scrollOffsetX: scrollX.isFinite ? max(0, scrollX) : 0, tableAlignment: tableAlignment)
    }
}

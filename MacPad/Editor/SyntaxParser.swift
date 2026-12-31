import Foundation
import MacPadSyntax

/// A parser and its incremental tree belong to one serial background worker.
final class SyntaxParser {
    private var native: OpaquePointer?
    private var language = ""
    private(set) var lastError: String?

    deinit { if let native { mp_syntax_delete(native) } }

    static let supportedLanguages: Set<String> = [
        "java", "javascript", "typescript", "python", "sql", "json", "xml", "html",
        "css", "yaml", "markdown", "shell", "properties", "go", "swift"
    ]

    func tokens(source: String, language: String) -> [SyntaxToken] {
        lastError = nil
        let name = language.lowercased()
        guard Self.supportedLanguages.contains(name) else { return [] }
        if self.language != name || native == nil {
            if let native { mp_syntax_delete(native) }
            native = mp_syntax_new(name, { operation, text, count, argument in
                guard let operation, let text, let argument else { return false }
                let op = String(cString: operation)
                let value = String(decoding: UnsafeBufferPointer(start: UnsafeRawPointer(text).assumingMemoryBound(to: UInt8.self), count: Int(count)), as: UTF8.self)
                let pattern = String(cString: argument)
                if op.contains("match?") {
                    let matches = value.range(of: pattern, options: .regularExpression) != nil
                    return op.hasPrefix("not-") ? !matches : matches
                }
                if op.contains("eq?") || op.contains("any-of?") {
                    let matches = value == pattern
                    return op.hasPrefix("not-") ? !matches : matches
                }
                return false
            })
            self.language = name
        }
        guard let native else {
            lastError = String(cString: mp_syntax_error())
            return []
        }
        let bytes = Array(source.utf8)
        let success = bytes.withUnsafeBytes { buffer in
            mp_syntax_parse(native, buffer.baseAddress?.assumingMemoryBound(to: CChar.self), UInt32(bytes.count))
        }
        guard success else { lastError = "Native parser failed"; return [] }
        // Tree-sitter offsets are UTF-8 bytes. TextKit ranges count UTF-16 units.
        var offsets = [Int](repeating: 0, count: bytes.count + 1)
        var byteOffset = 0
        var utf16Offset = 0
        for scalar in source.unicodeScalars {
            offsets[byteOffset] = utf16Offset
            byteOffset += scalar.utf8.count
            utf16Offset += scalar.utf16.count
            offsets[byteOffset] = utf16Offset
        }
        var result: [SyntaxToken] = []
        result.reserveCapacity(Int(mp_syntax_count(native)))
        for index in 0..<mp_syntax_count(native) {
            var start: UInt32 = 0
            var end: UInt32 = 0
            guard let capture = mp_syntax_capture(native, index, &start, &end),
                  let role = SyntaxRole(capture: String(cString: capture), language: name),
                  start < end, Int(end) <= bytes.count else { continue }
            result.append(SyntaxToken(range: NSRange(location: offsets[Int(start)], length: offsets[Int(end)] - offsets[Int(start)]), role: role))
        }
        return result.sorted {
            // Annotation captures cover only their syntactic name, including qualified names.
            if ($0.role == .annotation) != ($1.role == .annotation) { return $1.role == .annotation }
            // Nested captures refine an enclosing string or Markdown span.
            if $0.range.length != $1.range.length { return $0.range.length > $1.range.length }
            if $0.role.priority != $1.role.priority { return $0.role.priority < $1.role.priority }
            return $0.range.location < $1.range.location
        }
    }
}

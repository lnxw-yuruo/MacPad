import Foundation

enum JSONDiagnosticReason: String { case unescapedControl, invalidEscape, invalidUnicodeEscape, unterminatedString, expectedValue, expectedKey, expectedColon, expectedCommaOrEnd, trailingComma, trailingContent, invalidNumber }
struct JSONDiagnostic: Equatable {
    let reason: JSONDiagnosticReason
    let range: NSRange
    let displayRange: NSRange
    let line: Int
    let column: Int
}
enum JSONValidationPause: String { case size, depth, time, largeFile }
enum JSONValidationResult: Equatable { case valid, invalid(JSONDiagnostic), skipped(JSONValidationPause), cancelled }
enum JSONDiagnosticState: Equatable { case inactive, checking, result(JSONValidationResult) }
enum JSONSyntaxValidator {
    static func validate(_ source: String, maxBytes: Int = 8 * 1024 * 1024, maxDepth: Int = 512,
                         timeBudget: TimeInterval = 2, cancelled: () -> Bool = { false }) -> JSONValidationResult {
        let deadline = ProcessInfo.processInfo.systemUptime + timeBudget
        func interruption() -> JSONValidationResult? {
            if cancelled() { return .cancelled }
            if ProcessInfo.processInfo.systemUptime > deadline { return .skipped(.time) }
            return nil
        }
        if let stopped = interruption() { return stopped }
        // Copy incrementally so cancellation and the size bound also cover input conversion.
        var units: [UInt16] = []
        var bytes = 0
        var converted = 0
        var lastVisible = NSRange(location: 0, length: 0)
        for scalar in source.unicodeScalars {
            bytes += scalar.utf8.count
            if bytes > maxBytes { return .skipped(.size) }
            if !CharacterSet.whitespacesAndNewlines.contains(scalar) {
                lastVisible = NSRange(location: units.count, length: scalar.utf16.count)
            }
            units.append(contentsOf: scalar.utf16)
            converted += 1
            if converted & 1023 == 0, let stopped = interruption() { return stopped }
        }
        let n = units.count
        var i = 0
        func error(_ reason: JSONDiagnosticReason, at offset: Int, display: NSRange? = nil) -> JSONValidationResult {
            var line = 1, column = 1, position = 0, mapped = 0
            // Swift Characters give visible columns; CRLF is one Character and one line.
            for character in source {
                if position >= offset { break }
                if mapped & 255 == 0, let stopped = interruption() { return stopped }
                mapped += 1
                let count = character.utf16.count
                if position + count > offset { break }
                if character == "\r\n" || character == "\r" || character == "\n" { line += 1; column = 1 }
                else { column += 1 }
                position += count
            }
            if let stopped = interruption() { return stopped }
            var width = offset < n ? 1 : 0
            if offset < n, (0xd800...0xdbff).contains(units[offset]), offset + 1 < n { width = 2 }
            let range = NSRange(location: offset, length: width)
            return .invalid(JSONDiagnostic(reason: reason, range: range, displayRange: display ?? (offset == n ? lastVisible : range), line: line, column: column))
        }
        func digit(_ at: Int) -> Bool { at < n && (48...57).contains(units[at]) }
        func string() -> JSONValidationResult? {
            let start = i
            i += 1
            var scanned = 0
            while i < n {
                if scanned & 1023 == 0, let stopped = interruption() { return stopped }
                scanned += 1
                let c = units[i]
                if c == 34 { i += 1; return nil }
                if c < 32 {
                    return error(.unescapedControl, at: i, display: NSRange(location: start, length: max(1, i - start)))
                }
                if c == 92 {
                    i += 1
                    guard i < n else { return error(.unterminatedString, at: n) }
                    if units[i] == 117 {
                        for _ in 0..<4 {
                            i += 1
                            guard i < n, (48...57).contains(units[i]) || (65...70).contains(units[i]) || (97...102).contains(units[i]) else {
                                return error(.invalidUnicodeEscape, at: i)
                            }
                        }
                    } else if ![UInt16(34), 92, 47, 98, 102, 110, 114, 116].contains(units[i]) {
                        return error(.invalidEscape, at: i)
                    }
                }
                i += 1
            }
            return error(.unterminatedString, at: n)
        }
        enum Frame { case objectKey(Bool), colon, value, objectEnd, arrayValue(Bool), arrayEnd }
        var stack: [Frame] = [.value]
        var depth = 0
        while let frame = stack.popLast() {
            if let stopped = interruption() { return stopped }
            // Whitespace scanning is bounded and cancellable too.
            while i < n && [UInt16(32), 9, 10, 13].contains(units[i]) {
                i += 1
                if i & 1023 == 0, let stopped = interruption() { return stopped }
            }
            switch frame {
            case .objectKey(let afterComma):
                if i < n, units[i] == 125 {
                    if afterComma { return error(.trailingComma, at: i) }
                    i += 1; depth -= 1
                } else {
                    guard i < n, units[i] == 34 else { return error(.expectedKey, at: i) }
                    if let failure = string() { return failure }
                    stack.append(.objectEnd); stack.append(.value); stack.append(.colon)
                }
            case .colon:
                guard i < n, units[i] == 58 else { return error(.expectedColon, at: i) }
                i += 1
            case .objectEnd:
                guard i < n else { return error(.expectedCommaOrEnd, at: i) }
                if units[i] == 125 { i += 1; depth -= 1 }
                else if units[i] == 44 { i += 1; stack.append(.objectKey(true)) }
                else { return error(.expectedCommaOrEnd, at: i) }
            case .arrayValue(let afterComma):
                if i < n, units[i] == 93 {
                    if afterComma { return error(.trailingComma, at: i) }
                    i += 1; depth -= 1
                } else { stack.append(.arrayEnd); stack.append(.value) }
            case .arrayEnd:
                guard i < n else { return error(.expectedCommaOrEnd, at: i) }
                if units[i] == 93 { i += 1; depth -= 1 }
                else if units[i] == 44 { i += 1; stack.append(.arrayValue(true)) }
                else { return error(.expectedCommaOrEnd, at: i) }
            case .value:
                guard i < n else { return error(.expectedValue, at: i) }
                let c = units[i]
                if c == 123 || c == 91 {
                    depth += 1
                    if depth > maxDepth { return .skipped(.depth) }
                    i += 1; stack.append(c == 123 ? .objectKey(false) : .arrayValue(false))
                } else if c == 34 {
                    if let failure = string() { return failure }
                } else if c == 116 || c == 102 || c == 110 {
                    let literal: [UInt16] = Array((c == 116 ? "true" : c == 102 ? "false" : "null").utf16)
                    for expected in literal {
                        guard i < n, units[i] == expected else { return error(.expectedValue, at: i) }
                        i += 1
                    }
                } else if c == 45 || digit(i) {
                    if c == 45 { i += 1 }
                    guard digit(i) else { return error(.invalidNumber, at: i) }
                    if units[i] == 48 { i += 1; if digit(i) { return error(.invalidNumber, at: i) } }
                    else {
                        while digit(i) {
                            i += 1
                            if i & 1023 == 0, let stopped = interruption() { return stopped }
                        }
                    }
                    if i < n, units[i] == 46 {
                        i += 1
                        guard digit(i) else { return error(.invalidNumber, at: i) }
                        while digit(i) {
                            i += 1
                            if i & 1023 == 0, let stopped = interruption() { return stopped }
                        }
                    }
                    if i < n, units[i] == 101 || units[i] == 69 {
                        i += 1
                        if i < n, units[i] == 43 || units[i] == 45 { i += 1 }
                        guard digit(i) else { return error(.invalidNumber, at: i) }
                        while digit(i) {
                            i += 1
                            if i & 1023 == 0, let stopped = interruption() { return stopped }
                        }
                    }
                } else { return error(.expectedValue, at: i) }
            }
        }
        while i < n && [UInt16(32), 9, 10, 13].contains(units[i]) {
            i += 1
            if i & 1023 == 0, let stopped = interruption() { return stopped }
        }
        if let stopped = interruption() { return stopped }
        return i == n ? .valid : error(.trailingContent, at: i)
    }
}

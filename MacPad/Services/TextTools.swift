import Foundation

enum LineOperation: String, CaseIterable, Identifiable {
    case duplicate, delete, moveUp, moveDown, join, compactJoin, sortAscending, removeDuplicates
    case removeBlank, trimLeading, trimTrailing, uppercase, lowercase, indent, unindent
    var id: String { rawValue }
    var displayName: String {
        switch self {
        case .duplicate: return "Duplicate Lines"
        case .delete: return "Delete Lines"
        case .moveUp: return "Move Lines Up"
        case .moveDown: return "Move Lines Down"
        case .join: return "Join Lines"
        case .compactJoin: return "Compact Join (Remove Whitespace)"
        case .sortAscending: return "Sort Lines"
        case .removeDuplicates: return "Remove Duplicate Lines"
        case .removeBlank: return "Remove Blank Lines"
        case .trimLeading: return "Trim Leading Whitespace"
        case .trimTrailing: return "Trim Trailing Whitespace"
        case .uppercase: return "Uppercase"
        case .lowercase: return "Lowercase"
        case .indent: return "Indent"
        case .unindent: return "Unindent"
        }
    }
}
struct TextEditResult {
    let text: String
    let selection: NSRange
}

struct CompactJoinEdit {
    let range: NSRange
    let replacement: String
    let selection: NSRange
}

enum TextTools {
    /// Removes literal whitespace, including whitespace inside quoted strings.
    /// Bounds are UTF-16 scalar boundaries; CRLF and combining sequences are not expanded.
    static func compactJoinEdit(in text: String, selection: NSRange) -> CompactJoinEdit {
        let source = text as NSString
        var start = min(max(0, selection.location), source.length)
        var end = start + min(max(0, selection.length), source.length - start)
        func splitsSurrogate(_ offset: Int) -> Bool {
            offset > 0 && offset < source.length
                && (0xD800...0xDBFF).contains(source.character(at: offset - 1))
                && (0xDC00...0xDFFF).contains(source.character(at: offset))
        }
        if splitsSurrogate(start) { start -= 1 }
        let hasSelection = selection.length > 0
        if hasSelection && splitsSurrogate(end) { end += 1 }
        let caret = start
        let range = hasSelection ? NSRange(location: start, length: end - start)
            : NSRange(location: 0, length: source.length)
        let fragment = source.substring(with: range)
        var replacement = ""
        replacement.reserveCapacity(fragment.utf8.count)
        var offset = range.location
        var mappedCaret = 0
        for scalar in fragment.unicodeScalars {
            let width = scalar.value > 0xFFFF ? 2 : 1
            switch scalar.value {
            case 0x0009...0x000D, 0x0020, 0x0085, 0x00A0, 0x1680,
                 0x2000...0x200A, 0x2028, 0x2029, 0x202F, 0x205F, 0x3000,
                 0x200B, 0xFEFF:
                break
            default:
                replacement.unicodeScalars.append(scalar)
                if offset < caret { mappedCaret += width }
            }
            offset += width
        }
        let resultSelection = hasSelection
            ? NSRange(location: range.location, length: replacement.utf16.count)
            : NSRange(location: mappedCaret, length: 0)
        return CompactJoinEdit(range: range, replacement: replacement, selection: resultSelection)
    }

    static func apply(_ operation: LineOperation, to text: String, selection: NSRange, tabWidth: Int = 4) -> TextEditResult {
        let source = text as NSString
        if operation == .compactJoin {
            let edit = compactJoinEdit(in: text, selection: selection)
            return TextEditResult(text: source.replacingCharacters(in: edit.range, with: edit.replacement), selection: edit.selection)
        }
        let location = min(max(0, selection.location), source.length)
        let length = min(max(0, selection.length), source.length - location)
        // The last selected UTF-16 unit determines the final included line.
        let firstLine = source.lineRange(for: NSRange(location: location, length: 0))
        let lastLine = source.lineRange(for: NSRange(location: location + max(0, length - 1), length: 0))
        var range = NSUnionRange(firstLine, lastLine)
        if operation == .join {
            if length == 0 {
                // A trailing line break does not create another actual line to join.
                guard NSMaxRange(range) < source.length else { return TextEditResult(text: text, selection: selection) }
                range = NSUnionRange(range, source.lineRange(for: NSRange(location: NSMaxRange(range), length: 0)))
            }
            var contents: [String] = []
            var finalEnding = ""
            var cursor = range.location
            while cursor < NSMaxRange(range) {
                var start = 0, end = 0, contentsEnd = 0
                source.getLineStart(&start, end: &end, contentsEnd: &contentsEnd, for: NSRange(location: cursor, length: 0))
                contents.append(source.substring(with: NSRange(location: start, length: contentsEnd - start)))
                finalEnding = source.substring(with: NSRange(location: contentsEnd, length: end - contentsEnd))
                cursor = end
            }
            guard contents.count > 1 else { return TextEditResult(text: text, selection: selection) }
            return replacing(source, range: range, with: contents.joined(separator: " ") + finalEnding)
        }
        let original = source.substring(with: range)
        let ending = LineEnding.detect(in: original).separator
        let normalized = LineEnding.lf.normalize(original)
        let trailing = normalized.hasSuffix("\n")
        var lines = normalized.components(separatedBy: "\n")
        if trailing { lines.removeLast() }
        let indentation = String(repeating: " ", count: max(1, tabWidth))
        switch operation {
        case .duplicate: lines += lines
        case .delete: lines = []
        case .sortAscending: lines.sort()
        case .removeDuplicates:
            var seen = Set<String>()
            lines = lines.filter { seen.insert($0).inserted }
        case .removeBlank: lines = lines.filter { !$0.trimmingCharacters(in: .whitespaces).isEmpty }
        case .trimLeading: lines = lines.map { String($0.drop(while: { $0 == " " || $0 == "\t" })) }
        case .trimTrailing: lines = lines.map { String($0.reversed().drop(while: { $0 == " " || $0 == "\t" }).reversed()) }
        case .uppercase: lines = lines.map { $0.uppercased() }
        case .lowercase: lines = lines.map { $0.lowercased() }
        case .indent: lines = lines.map { indentation + $0 }
        case .unindent:
            lines = lines.map { line in
                if line.hasPrefix("\t") { return String(line.dropFirst()) }
                return String(line.dropFirst(line.prefix(max(1, tabWidth)).prefix(while: { $0 == " " }).count))
            }
        case .join, .compactJoin: break // Handled before the other line transformations.
        case .moveUp:
            guard range.location > 0 else { return TextEditResult(text: text, selection: selection) }
            let previousRange = source.lineRange(for: NSRange(location: range.location - 1, length: 0))
            let previous = source.substring(with: previousRange)
            range = NSUnionRange(previousRange, range)
            let moved = trailing ? original + previous : original + ending + String(previous.dropLast(ending.count))
            return replacing(source, range: range, with: moved)
        case .moveDown:
            guard NSMaxRange(range) < source.length else { return TextEditResult(text: text, selection: selection) }
            let nextRange = source.lineRange(for: NSRange(location: NSMaxRange(range), length: 0))
            let next = source.substring(with: nextRange)
            range = NSUnionRange(range, nextRange)
            let nextHasEnding = next.hasSuffix("\n") || next.hasSuffix("\r")
            let moved = nextHasEnding ? next + original : next + ending + String(original.dropLast(ending.count))
            return replacing(source, range: range, with: moved)
        }
        var replacement = lines.joined(separator: ending)
        if trailing && !lines.isEmpty { replacement += ending }
        return replacing(source, range: range, with: replacement)
    }
    private static func replacing(_ source: NSString, range: NSRange, with replacement: String) -> TextEditResult {
        TextEditResult(text: source.replacingCharacters(in: range, with: replacement), selection: NSRange(location: range.location, length: (replacement as NSString).length))
    }
    static func formatJSON(_ text: String, pretty: Bool = true) throws -> String {
        let value = try JSONSerialization.jsonObject(with: Data(text.utf8), options: [.fragmentsAllowed])
        let options: JSONSerialization.WritingOptions = pretty ? [.prettyPrinted, .sortedKeys, .fragmentsAllowed] : [.sortedKeys, .fragmentsAllowed]
        return String(decoding: try JSONSerialization.data(withJSONObject: value, options: options), as: UTF8.self)
    }
    // Rectangles use display columns. Tabs are expanded and partially selected wide
    // graphemes are replaced with spaces so no Unicode scalar is split.
    static func rectangle(in text: String, lines selectedLines: ClosedRange<Int>, columns: Range<Int>, replacement: String, tabWidth: Int = 4) -> String {
        let ending = LineEnding.detect(in: text)
        var lines = LineEnding.lf.normalize(text).components(separatedBy: "\n")
        let start = max(0, columns.lowerBound)
        let end = max(start, columns.upperBound)
        for index in lines.indices where selectedLines.contains(index) {
            var prefix = ""
            var suffix = ""
            var column = 0
            for character in lines[index] {
                let width = character == "\t" ? max(1, tabWidth) - column % max(1, tabWidth) : displayWidth(character)
                let nextColumn = column + width
                if nextColumn <= start { prefix += character == "\t" ? String(repeating: " ", count: width) : String(character) }
                else if column >= end { suffix += character == "\t" ? String(repeating: " ", count: width) : String(character) }
                else {
                    if column < start { prefix += String(repeating: " ", count: start - column) }
                    if nextColumn > end { suffix += String(repeating: " ", count: nextColumn - end) }
                }
                column = nextColumn
            }
            if column < start { prefix += String(repeating: " ", count: start - column) }
            lines[index] = prefix + replacement + suffix
        }
        return lines.joined(separator: ending.separator)
    }
    static func displayWidth(_ character: Character) -> Int {
        if character.unicodeScalars.contains(where: { $0.properties.isEmojiPresentation }) { return 2 }
        guard let scalar = character.unicodeScalars.first else { return 0 }
        let value = scalar.value
        let wide = (0x1100...0x115F).contains(value) || (0x2329...0x232A).contains(value)
            || (0x2E80...0xA4CF).contains(value) || (0xAC00...0xD7A3).contains(value)
            || (0xF900...0xFAFF).contains(value) || (0xFE10...0xFE19).contains(value)
            || (0xFE30...0xFE6F).contains(value) || (0xFF01...0xFF60).contains(value)
            || (0xFFE0...0xFFE6).contains(value) || (0x20000...0x3FFFD).contains(value)
        return wide ? 2 : 1
    }
}

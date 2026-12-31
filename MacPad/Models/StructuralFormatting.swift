import Foundation

enum StructuralFormattingError: LocalizedError {
    case unsupportedLanguage
    case invalidSyntax
    case emptySelection

    var errorDescription: String? {
        switch self {
        case .unsupportedLanguage: return "当前语言暂不支持安全格式化。"
        case .invalidSyntax: return "代码结构不完整，无法安全格式化。"
        case .emptySelection: return "请选择需要格式化的内容。"
        }
    }
}

enum StructuralFormatter {
    static let supportedLanguages: Set<String> = [
        "java", "javascript", "typescript", "python", "sql", "json", "xml", "html",
        "css", "yaml", "markdown", "shell", "properties", "go", "swift"
    ]

    static func format(_ text: String, language: String, tabWidth: Int = 4) throws -> String {
        let name = language.lowercased()
        guard supportedLanguages.contains(name) else { throw StructuralFormattingError.unsupportedLanguage }
        guard !text.isEmpty else { throw StructuralFormattingError.emptySelection }
        if name == "json" { return try TextTools.formatJSON(text) }
        if ["python", "yaml", "markdown", "properties", "shell"].contains(name) {
            return normalizeIndentation(text, tabWidth: tabWidth, language: name)
        }
        return braceIndentation(text, tabWidth: tabWidth)
    }

    private static func normalizeIndentation(_ text: String, tabWidth: Int, language: String) -> String {
        let ending = LineEnding.detect(in: text).separator
        let lines = LineEnding.lf.normalize(text).components(separatedBy: "\n")
        let width = max(1, tabWidth)
        return lines.map { line in
            let leading = line.prefix { $0 == " " || $0 == "\t" }
            let columns = leading.reduce(0) { partial, character in
                partial + (character == "\t" ? width : 1)
            }
            let spaces = String(repeating: " ", count: columns)
            return spaces + line.drop(while: { $0 == " " || $0 == "\t" }).trimmingCharacters(in: .whitespaces)
        }.joined(separator: ending)
    }

    private static func braceIndentation(_ text: String, tabWidth: Int) -> String {
        let ending = LineEnding.detect(in: text).separator
        let lines = LineEnding.lf.normalize(text).components(separatedBy: "\n")
        var depth = 0
        var result: [String] = []
        for raw in lines {
            let line = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            if line.isEmpty { result.append(""); continue }
            let closes = leadingClosers(in: line)
            depth = max(0, depth - closes)
            result.append(String(repeating: " ", count: depth * max(1, tabWidth)) + line)
            depth += netOpeners(in: line)
        }
        return result.joined(separator: ending)
    }

    private static func leadingClosers(in line: String) -> Int {
        line.prefix { $0 == "}" || $0 == "]" || $0 == ")" }.count
    }

    private static func netOpeners(in line: String) -> Int {
        var depth = 0
        var quote: Character?
        var escaped = false
        for character in line {
            if let current = quote {
                if escaped { escaped = false }
                else if character == "\\" { escaped = true }
                else if character == current { quote = nil }
                continue
            }
            if character == "\"" || character == "'" { quote = character; continue }
            if character == "{" || character == "[" || character == "(" { depth += 1 }
            if character == "}" || character == "]" || character == ")" { depth -= 1 }
        }
        return depth
    }

}


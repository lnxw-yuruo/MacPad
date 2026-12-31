import Foundation

enum TextEncoding: String, Codable, CaseIterable, Identifiable, Sendable {
    case utf8, utf8BOM, utf16LE, utf16BE, gb18030, latin1
    var id: String { rawValue }
    var displayName: String {
        switch self {
        case .utf8: return "UTF-8"
        case .utf8BOM: return "UTF-8 BOM"
        case .utf16LE: return "UTF-16 LE"
        case .utf16BE: return "UTF-16 BE"
        case .gb18030: return "GB18030"
        case .latin1: return "ISO-8859-1"
        }
    }
}

enum LineEnding: String, Codable, CaseIterable, Identifiable, Sendable {
    case lf, crlf, cr
    var id: String { rawValue }
    var displayName: String { rawValue.uppercased() }
    var separator: String {
        switch self {
        case .lf: return "\n"
        case .crlf: return "\r\n"
        case .cr: return "\r"
        }
    }
    static func detect(in text: String) -> Self {
        let bytes = Array(text.utf8)
        var counts: [Self: Int] = [:]
        var index = 0
        while index < bytes.count {
            if bytes[index] == 13 {
                if index + 1 < bytes.count && bytes[index + 1] == 10 {
                    counts[.crlf, default: 0] += 1
                    index += 1
                } else { counts[.cr, default: 0] += 1 }
            } else if bytes[index] == 10 { counts[.lf, default: 0] += 1 }
            index += 1
        }
        return allCases.max { counts[$0, default: 0] < counts[$1, default: 0] } ?? .lf
    }
    func normalize(_ text: String) -> String {
        text.replacingOccurrences(of: "\r\n", with: "\n")
            .replacingOccurrences(of: "\r", with: "\n")
            .replacingOccurrences(of: "\n", with: separator)
    }
}

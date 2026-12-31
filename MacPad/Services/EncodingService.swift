import Foundation
import CoreFoundation

struct DecodedText {
    let text: String
    let encoding: TextEncoding
    let lineEnding: LineEnding
    let hasBOM: Bool
    let isEncodingGuess: Bool
}

enum EncodingError: LocalizedError {
    case ambiguous, invalid(TextEncoding), unrepresentable(TextEncoding)
    var errorDescription: String? {
        switch self {
        case .ambiguous: return "Encoding could not be determined. Reopen with an explicit encoding."
        case .invalid(let encoding): return "Invalid \(encoding.displayName) data. Choose another encoding."
        case .unrepresentable(let encoding): return "Some characters cannot be saved losslessly as \(encoding.displayName)."
        }
    }
}

enum EncodingService {
    private static func foundationEncoding(_ encoding: TextEncoding) -> String.Encoding {
        switch encoding {
        case .utf8, .utf8BOM: return .utf8
        case .utf16LE: return .utf16LittleEndian
        case .utf16BE: return .utf16BigEndian
        case .latin1: return .isoLatin1
        case .gb18030:
            return String.Encoding(rawValue: CFStringConvertEncodingToNSStringEncoding(CFStringEncoding(CFStringEncodings.GB_18030_2000.rawValue)))
        }
    }
    private static func marker(_ encoding: TextEncoding) -> Data {
        switch encoding {
        case .utf8, .utf8BOM: return Data([0xEF, 0xBB, 0xBF])
        case .utf16LE: return Data([0xFF, 0xFE])
        case .utf16BE: return Data([0xFE, 0xFF])
        default: return Data()
        }
    }
    static func decode(_ data: Data, encoding requested: TextEncoding? = nil) throws -> DecodedText {
        let detected: TextEncoding?
        if data.starts(with: marker(.utf8)) { detected = .utf8BOM }
        else if data.starts(with: marker(.utf16LE)) { detected = .utf16LE }
        else if data.starts(with: marker(.utf16BE)) { detected = .utf16BE }
        else { detected = nil }
        let encoding: TextEncoding
        if let requested { encoding = requested }
        else if let detected { encoding = detected }
        else if String(data: data, encoding: .utf8) != nil { encoding = .utf8 }
        else { throw EncodingError.ambiguous }
        let prefix = marker(encoding)
        let hasBOM = !prefix.isEmpty && data.starts(with: prefix)
        let body = hasBOM ? Data(data.dropFirst(prefix.count)) : data
        guard let text = String(data: body, encoding: foundationEncoding(encoding)),
              let roundtrip = text.data(using: foundationEncoding(encoding), allowLossyConversion: false), roundtrip == body else {
            throw EncodingError.invalid(encoding)
        }
        return DecodedText(text: text, encoding: encoding, lineEnding: LineEnding.detect(in: text), hasBOM: hasBOM, isEncodingGuess: requested == nil && detected == nil)
    }
    static func encode(_ text: String, encoding: TextEncoding, hasBOM: Bool = false) throws -> Data {
        guard let body = text.data(using: foundationEncoding(encoding), allowLossyConversion: false),
              String(data: body, encoding: foundationEncoding(encoding)) == text else { throw EncodingError.unrepresentable(encoding) }
        var result = Data()
        if hasBOM || encoding == .utf8BOM { result.append(marker(encoding)) }
        result.append(body)
        return result
    }
}

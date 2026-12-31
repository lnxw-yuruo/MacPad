import Foundation

enum FileService {
    static func read(_ url: URL, encoding: TextEncoding? = nil) throws -> DecodedText {
        try EncodingService.decode(Data(contentsOf: url), encoding: encoding)
    }
    static func save(_ text: String, to url: URL, encoding: TextEncoding, hasBOM: Bool = false) throws {
        let data = try EncodingService.encode(text, encoding: encoding, hasBOM: hasBOM)
        try data.write(to: url, options: .atomic)
    }
}

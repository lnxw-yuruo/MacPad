import Foundation

/// Ordinary documents have a hard read bound even when the file grows between
/// metadata lookup and reading. These functions run in BackgroundWork.
enum FileOpenService {
    static let maximumBytes = 8 * 1024 * 1024
    enum Contents: @unchecked Sendable {
        case text(DecodedText, Data)
        case large
    }
    static func load(_ url: URL, encoding: TextEncoding? = nil,
                     read: (URL, Int) throws -> Data = boundedRead) throws -> Contents {
        try Task.checkCancellation()
        let values = try url.resourceValues(forKeys: [.fileSizeKey, .isRegularFileKey])
        guard values.isRegularFile == true else { throw CocoaError(.fileReadUnsupportedScheme) }
        if (values.fileSize ?? 0) > maximumBytes { return .large }
        let data = try read(url, maximumBytes + 1)
        try Task.checkCancellation()
        guard data.count <= maximumBytes else { return .large }
        let decoded = try EncodingService.decode(data, encoding: encoding)
        try Task.checkCancellation()
        return .text(decoded, data)
    }
    private static func boundedRead(_ url: URL, maximum: Int) throws -> Data {
        let handle = try FileHandle(forReadingFrom: url)
        defer { try? handle.close() }
        try Task.checkCancellation()
        return try handle.read(upToCount: maximum) ?? Data()
    }
}

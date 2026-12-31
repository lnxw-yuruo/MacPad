import Foundation
import CryptoKit

struct FileSaveRequest: Sendable {
    let url: URL
    let text: String
    let encoding: TextEncoding
    let lineEnding: LineEnding
    let hasBOM: Bool
    let baseline: Data?
    let checkConflict: Bool
}

struct FileSavePlan: Sendable {
    let request: FileSaveRequest
    let data: Data
    let requiresConfirmation: Bool
    fileprivate let version: FileSaveService.Version
    fileprivate let digestLimit: UInt64
}

/// File reads, encoding, version checks and atomic writes belong on a worker executor.
enum FileSaveService {
    struct Version: Equatable, Sendable {
        var exists = false
        var size: UInt64 = 0
        var inode: UInt64 = 0
        var device: UInt64 = 0
        var modified = Date.distantPast
        var created = Date.distantPast
        var digest: Data?
    }
    static func hasChanged(_ url: URL, baseline: Data?) throws -> Bool {
        guard let baseline else { return true }
        let version = try capture(url, digestLimit: UInt64(baseline.count), baselineSize: UInt64(baseline.count))
        return !version.exists || version.size != UInt64(baseline.count) || version.digest != Data(SHA256.hash(data: baseline))
    }
    static func prepare(_ request: FileSaveRequest, beforeIO: () -> Void = {}) throws -> FileSavePlan {
        try Task.checkCancellation()
        beforeIO()
        try Task.checkCancellation()
        let digestLimit = UInt64(max(8 * 1024 * 1024, request.baseline?.count ?? 0))
        let version = try capture(request.url, digestLimit: digestLimit, baselineSize: request.baseline.map { UInt64($0.count) })
        let changed = request.checkConflict && (request.baseline == nil ? version.exists : (!version.exists || version.size != UInt64(request.baseline!.count) || version.digest != Data(SHA256.hash(data: request.baseline!))))
        let normalized = request.lineEnding.normalize(request.text)
        let data = try EncodingService.encode(normalized, encoding: request.encoding, hasBOM: request.hasBOM)
        try Task.checkCancellation()
        return FileSavePlan(request: request, data: data, requiresConfirmation: changed, version: version, digestLimit: digestLimit)
    }
    static func commit(_ plan: FileSavePlan, confirmed: Bool = false, beforeIO: () -> Void = {}) throws {
        guard !plan.requiresConfirmation || confirmed else { throw CocoaError(.userCancelled) }
        try Task.checkCancellation()
        beforeIO()
        try Task.checkCancellation()
        let now = try capture(plan.request.url, digestLimit: plan.digestLimit, baselineSize: plan.request.baseline.map { UInt64($0.count) })
        guard now == plan.version else {
            throw CocoaError(.fileWriteFileExists, userInfo: [NSLocalizedDescriptionKey: "文件在保存准备后发生变化，请重新保存并确认。"])
        }
        try Task.checkCancellation()
        try plan.data.write(to: plan.request.url, options: .atomic)
    }
    private static func attributes(_ url: URL) throws -> Version {
        do {
            let values = try FileManager.default.attributesOfItem(atPath: url.path)
            guard values[.type] as? FileAttributeType == .typeRegular else { throw CocoaError(.fileWriteNoPermission) }
            return Version(exists: true, size: (values[.size] as? NSNumber)?.uint64Value ?? 0,
                           inode: (values[.systemFileNumber] as? NSNumber)?.uint64Value ?? 0,
                           device: (values[.systemNumber] as? NSNumber)?.uint64Value ?? 0,
                           modified: values[.modificationDate] as? Date ?? .distantPast,
                           created: values[.creationDate] as? Date ?? .distantPast, digest: nil)
        } catch {
            let e = error as NSError
            if (e.domain == NSCocoaErrorDomain && e.code == NSFileReadNoSuchFileError) || (e.domain == NSPOSIXErrorDomain && e.code == 2) { return Version() }
            throw error
        }
    }
    private static func capture(_ url: URL, digestLimit: UInt64, baselineSize: UInt64?) throws -> Version {
        var version = try attributes(url)
        guard version.exists else { return version }
        // A grown file is already a conflict. Never load an unbounded external file just to warn about it.
        if version.size <= digestLimit && (baselineSize == nil || version.size == baselineSize) {
            let handle = try FileHandle(forReadingFrom: url)
            defer { try? handle.close() }
            var hash = SHA256()
            var count: UInt64 = 0
            while true {
                try Task.checkCancellation()
                let maximum = min(UInt64(64 * 1024), version.size + 1 - count)
                let chunk = try handle.read(upToCount: Int(maximum)) ?? Data()
                if chunk.isEmpty { break }
                count += UInt64(chunk.count)
                guard count <= version.size else { throw CocoaError(.fileWriteFileExists) }
                hash.update(data: chunk)
            }
            guard count == version.size else { throw CocoaError(.fileWriteFileExists) }
            version.digest = Data(hash.finalize())
        }
        var after = try attributes(url)
        after.digest = version.digest
        guard after == version else { throw CocoaError(.fileWriteFileExists) }
        return version
    }
}

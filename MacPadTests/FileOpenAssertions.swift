import Foundation

@main struct FileOpenAssertions {
    static func main() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("macpad-open-test-\(UUID())")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let file = root.appendingPathComponent("small.txt")
        try Data("hello\r\nworld".utf8).write(to: file)
        let normal = try FileOpenService.load(file)
        guard case .text(let text, let data) = normal else { fatalError("small file mode") }
        precondition(text.text == "hello\r\nworld" && data.count == 12)
        let grown = try FileOpenService.load(file, read: { _, maximum in
            precondition(maximum == 8 * 1024 * 1024 + 1, "read must be bounded even after size preflight")
            return Data(repeating: 65, count: maximum)
        })
        guard case .large = grown else { fatalError("growth after metadata must enter large mode") }
        let job = Task {
            withUnsafeCurrentTask { $0?.cancel() }
            do { _ = try FileOpenService.load(file); fatalError("cancelled load must not read") }
            catch is CancellationError { }
        }
        try await job.value
        print("PASS file open bounded read, metadata growth, cancellation")
    }
}

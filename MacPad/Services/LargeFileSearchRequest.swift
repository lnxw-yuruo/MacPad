import Foundation
import Combine

/// Owns one viewer's search. Identity checks also reject callbacks already queued before cancellation.
@MainActor
final class LargeFileSearchRequest: ObservableObject {
    enum Result: Sendable {
        case match(Range<UInt64>, UInt64)
        case missing
        case count(UInt64)
    }
    @Published var query = "" { didSet { if query != oldValue { invalidate() } } }
    @Published private(set) var searching = false
    @Published private(set) var progress = 0.0
    @Published private(set) var feedback = ""
    private(set) var offset: UInt64 = 0
    private(set) var requestID = UUID()
    private var task: Task<Void, Never>?

    func isCurrent(_ id: UUID) -> Bool { requestID == id }

    func invalidate() {
        requestID = UUID()
        task?.cancel()
        task = nil
        searching = false
        progress = 0
        feedback = ""
        offset = 0
    }

    func start(_ operation: @escaping @Sendable (@escaping @Sendable (Double) -> Void) throws -> Result,
               onResult: @escaping (Result) -> Void) {
        guard !query.isEmpty, !searching else { return }
        requestID = UUID()
        let request = requestID
        searching = true
        progress = 0
        feedback = ""
        task = Task {
            let worker = Task.detached(priority: .userInitiated) {
                try Task.checkCancellation()
                return try operation { value in
                    Task { @MainActor in
                        guard self.isCurrent(request), self.searching else { return }
                        self.progress = value
                    }
                }
            }
            do {
                let result = try await withTaskCancellationHandler(operation: { try await worker.value }, onCancel: { worker.cancel() })
                try Task.checkCancellation()
                guard isCurrent(request) else { return }
                switch result {
                case .match(let range, _): offset = range.upperBound
                case .missing: offset = 0
                case .count(let count): feedback = LF("共 %llu 处精确匹配。", count)
                }
                onResult(result)
            } catch {
                guard isCurrent(request) else { return }
                feedback = error is CancellationError ? L("搜索已取消。") : L(error.localizedDescription)
            }
            guard isCurrent(request) else { return }
            searching = false
            task = nil
        }
    }
}

import Foundation
import Darwin

@main struct SaveIOAssertions {
    @MainActor static func main() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("macpad-save-io-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let file = root.appendingPathComponent("draft.txt")
        let baseline = Data("old".utf8)
        try baseline.write(to: file)
        let request = FileSaveRequest(url: file, text: "中文\nnext", encoding: .utf8, lineEnding: .crlf, hasBOM: true, baseline: baseline, checkConflict: true)
        let plan = try await BackgroundWork.perform { try FileSaveService.prepare(request) }
        precondition(!plan.requiresConfirmation)
        try await BackgroundWork.perform { try FileSaveService.commit(plan) }
        let saved = try Data(contentsOf: file)
        precondition(saved == Data([0xef, 0xbb, 0xbf]) + Data("中文\r\nnext".utf8))
        try baseline.write(to: file)
        let handle = try FileHandle(forWritingTo: file)
        try handle.truncate(atOffset: 2 * 1024 * 1024 * 1024)
        try handle.close()
        let grownPlan = try await BackgroundWork.perform { try FileSaveService.prepare(request) }
        precondition(grownPlan.requiresConfirmation, "externally grown multi-GiB file must be checked without reading it in full")
        var denied = false
        do { try await BackgroundWork.perform { try FileSaveService.commit(grownPlan) } } catch { denied = true }
        precondition(denied)
        try Data("changed again".utf8).write(to: file)
        var stale = false
        do { try await BackgroundWork.perform { try FileSaveService.commit(grownPlan, confirmed: true) } } catch { stale = true }
        let changedData = try Data(contentsOf: file)
        precondition(stale && changedData == Data("changed again".utf8), "approval must not overwrite a file changed after preview")
        try FileManager.default.removeItem(at: file)
        let deletedPlan = try await BackgroundWork.perform { try FileSaveService.prepare(request) }
        precondition(deletedPlan.requiresConfirmation, "external deletion requires explicit consent before recreating source")
        let newRequest = FileSaveRequest(url: root.appendingPathComponent("new.txt"), text: "hello", encoding: .utf8, lineEnding: .lf, hasBOM: false, baseline: nil, checkConflict: false)
        var heartbeat = false
        Task { @MainActor in try? await Task.sleep(nanoseconds: 50_000_000); heartbeat = true }
        let slowPlan = try await BackgroundWork.perform { try FileSaveService.prepare(newRequest, beforeIO: { precondition(!Thread.isMainThread); usleep(600_000) }) }
        precondition(heartbeat, "slow save preparation must leave main actor responsive")
        try await BackgroundWork.perform { try FileSaveService.commit(slowPlan, beforeIO: { precondition(!Thread.isMainThread); usleep(100_000) }) }
        let newText = try String(contentsOf: newRequest.url, encoding: .utf8)
        precondition(newText == "hello")
        print("PASS async save I/O, BOM/CRLF, external 2GiB growth, conflict consent, stale target protection and slow-I/O main heartbeat")
    }
}

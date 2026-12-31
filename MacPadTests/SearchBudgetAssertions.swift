import Foundation

@main struct SearchBudgetAssertions {
    static func main() throws {
        var now = 10.0
        let budget = SearchService.RegexBudget(duration: 2, now: { now })
        precondition(!budget.expired)
        now = 12
        precondition(budget.expired, "monotonic deadline boundary")
        let input = String(repeating: "a", count: 20_000) + "!"
        let start = ProcessInfo.processInfo.systemUptime
        do {
            _ = try SearchService.count(in: input, options: SearchOptions(query: "^(a+)+$", regularExpression: true))
            fatalError("Pathological regex must exceed its work budget")
        } catch is CancellationError { fatalError("Budget exhaustion is distinct from user cancellation") }
        catch { precondition(ProcessInfo.processInfo.systemUptime - start < 4, "Regex must release owned worker promptly") }
        let replacement = try SearchService.replaceAll(in: "abc abc", options: SearchOptions(query: "abc", replacement: "x"))
        precondition(replacement.text == "x x" && replacement.count == 2)
        print("PASS pathological regex budget and normal replacement")
    }
}

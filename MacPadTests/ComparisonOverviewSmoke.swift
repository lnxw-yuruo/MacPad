import AppKit

@main struct ComparisonOverviewSmoke {
    static func main() {
        let lines = (0..<100).map { "line \($0)" }
        let left = lines.joined(separator: "\n")
        var rightLines = lines
        rightLines[10] = "changed 10"
        rightLines.insert("added 30", at: 30)
        rightLines[70] = "changed 70"
        let result = try! FileComparisonService.compare(left: left, right: rightLines.joined(separator: "\n"))
        let markers = ComparisonOverviewLayout.markers(result: result, height: 1000)
        precondition(markers.count == 3)
        precondition(markers.map(\.hunk) == [0, 1, 2])
        precondition(markers[0].rowStart < markers[1].rowStart && markers[1].rowStart < markers[2].rowStart)
        precondition(markers.allSatisfy { $0.rowCount > 0 })
        precondition(ComparisonOverviewLayout.markers(result: result, height: 2_500).count == markers.count,
                     "overview marker layout scales with the wider overview region")
        precondition(ComparisonOverviewView.preferredWidth == 45, "overview width is expanded for easier targeting")
        print("Comparison overview smoke passed")
    }
}

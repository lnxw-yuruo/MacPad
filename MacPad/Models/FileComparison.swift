import Foundation

enum FileComparisonSide: String, CaseIterable, Sendable { case left, right }
enum FileComparisonDirection: Sendable { case leftToRight, rightToLeft }
enum ComparisonRowKind: Sendable { case equal, added, deleted, changed }

struct ComparisonLine: Sendable {
    let text: String
    let range: NSRange
    let contentRange: NSRange
}
struct ComparisonRow: Sendable {
    let leftLine: Int?
    let rightLine: Int?
    let kind: ComparisonRowKind
    let hunkIndex: Int?
    let leftHighlights: [NSRange]
    let rightHighlights: [NSRange]
}
struct ComparisonHunk: Sendable {
    let leftRange: NSRange
    let rightRange: NSRange
    let leftLines: Range<Int>
    let rightLines: Range<Int>
    let rows: Range<Int>
}
struct FileComparisonResult: Sendable {
    let leftText: String
    let rightText: String
    let leftLines: [ComparisonLine]
    let rightLines: [ComparisonLine]
    let rows: [ComparisonRow]
    let hunks: [ComparisonHunk]
    let isCoarse: Bool
}
struct ComparisonEdit: Sendable {
    let range: NSRange
    let replacement: String
}
enum FileComparisonError: LocalizedError, Sendable {
    case inputTooLarge, tooManyLines, tooManyRows, staleResult, invalidHunk
    var errorDescription: String? {
        switch self {
        case .inputTooLarge: return "File comparison supports up to 8 MiB per side."
        case .tooManyLines: return "File comparison supports up to 200,000 lines per side."
        case .tooManyRows: return "File comparison supports up to 400,000 aligned rows."
        case .staleResult: return "The documents changed. Refresh the comparison before applying a block."
        case .invalidHunk: return "The selected comparison block no longer exists."
        }
    }
}

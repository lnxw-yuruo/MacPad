import Foundation

/// Bounded, cancellable comparison of ordinary editor documents. All exposed ranges are UTF-16.
enum FileComparisonService {
    private static let maximumBytes = 8 * 1024 * 1024
    private static let maximumLines = 200_000
    private static let maximumRows = 400_000
    private struct LineKey: Hashable {
        let bytes: Data
        let terminated: Bool
    }
    private struct Tokenized {
        let lines: [ComparisonLine]
        let keys: [LineKey]
        let length: Int
    }
    private enum Step { case equal, delete, insert }

    static func compare(left: String, right: String) throws -> FileComparisonResult {
        try Task.checkCancellation()
        guard left.utf8.count <= maximumBytes, right.utf8.count <= maximumBytes else {
            throw FileComparisonError.inputTooLarge
        }
        let lhs = try tokenize(left), rhs = try tokenize(right)
        var coarse = false
        var budget = WorkBudget(remaining: 8_000_000)
        let steps = try lineSteps(lhs.keys[...], rhs.keys[...], budget: &budget, coarse: &coarse)
        var rows: [ComparisonRow] = [], hunks: [ComparisonHunk] = []
        var pairingBudget = WorkBudget(remaining: 200_000)
        var inlineBudget = WorkBudget(remaining: 2_000_000)
        var l = 0, r = 0, cursor = 0
        while cursor < steps.count {
            if cursor % 1024 == 0 { try Task.checkCancellation() }
            if case .equal = steps[cursor] {
                rows.append(ComparisonRow(leftLine: l, rightLine: r, kind: .equal, hunkIndex: nil, leftHighlights: [], rightHighlights: []))
                l += 1; r += 1; cursor += 1
            } else {
                let leftStart = l, rightStart = r, rowStart = rows.count
                while cursor < steps.count {
                    if case .equal = steps[cursor] { break }
                    if case .delete = steps[cursor] { l += 1 } else { r += 1 }
                    cursor += 1
                    if cursor % 1024 == 0 { try Task.checkCancellation() }
                }
                let pairs = try pairChangedLines(lhs.lines, rhs.lines, left: leftStart..<l, right: rightStart..<r, budget: &pairingBudget)
                for (li, ri) in pairs {
                    try Task.checkCancellation()
                    let highlights: ([NSRange], [NSRange])
                    if let li, let ri { highlights = try inlineHighlights(lhs.lines[li].text, rhs.lines[ri].text, budget: &inlineBudget) }
                    else { highlights = ([], []) }
                    rows.append(ComparisonRow(leftLine: li, rightLine: ri, kind: li == nil ? .added : ri == nil ? .deleted : .changed,
                                              hunkIndex: hunks.count, leftHighlights: highlights.0, rightHighlights: highlights.1))
                }
                hunks.append(ComparisonHunk(leftRange: rawRange(leftStart..<l, in: lhs), rightRange: rawRange(rightStart..<r, in: rhs),
                                            leftLines: leftStart..<l, rightLines: rightStart..<r, rows: rowStart..<rows.count))
            }
            guard rows.count <= maximumRows else { throw FileComparisonError.tooManyRows }
        }
        try Task.checkCancellation()
        return FileComparisonResult(leftText: left, rightText: right, leftLines: lhs.lines, rightLines: rhs.lines, rows: rows, hunks: hunks, isCoarse: coarse)
    }

    static func edit(result: FileComparisonResult, hunk: Int, direction: FileComparisonDirection, currentLeft: String, currentRight: String) throws -> ComparisonEdit {
        try Task.checkCancellation()
        guard currentLeft.utf8.elementsEqual(result.leftText.utf8), currentRight.utf8.elementsEqual(result.rightText.utf8) else {
            throw FileComparisonError.staleResult
        }
        guard result.hunks.indices.contains(hunk) else { throw FileComparisonError.invalidHunk }
        let block = result.hunks[hunk]
        let source = direction == .leftToRight ? result.leftText : result.rightText
        let sourceRange = direction == .leftToRight ? block.leftRange : block.rightRange
        let targetRange = direction == .leftToRight ? block.rightRange : block.leftRange
        let snippet = (source as NSString).substring(with: sourceRange)
            .replacingOccurrences(of: "\r\n", with: "\n").replacingOccurrences(of: "\r", with: "\n")
        return ComparisonEdit(range: targetRange, replacement: snippet)
    }

    private static func tokenize(_ text: String) throws -> Tokenized {
        let units = Array(text.utf16)
        let ns = text as NSString
        var lines: [ComparisonLine] = [], keys: [LineKey] = []
        var start = 0, index = 0
        func append(end: Int, contentEnd: Int) throws {
            guard lines.count < maximumLines else { throw FileComparisonError.tooManyLines }
            let contentRange = NSRange(location: start, length: contentEnd - start)
            let body = ns.substring(with: contentRange)
            lines.append(ComparisonLine(text: body, range: NSRange(location: start, length: end - start), contentRange: contentRange))
            keys.append(LineKey(bytes: Data(body.utf8), terminated: end > contentEnd))
        }
        while index < units.count {
            if index % 4096 == 0 { try Task.checkCancellation() }
            if units[index] == 10 || units[index] == 13 {
                let contentEnd = index
                if units[index] == 13, index + 1 < units.count, units[index + 1] == 10 { index += 1 }
                index += 1
                try append(end: index, contentEnd: contentEnd)
                start = index
            } else { index += 1 }
        }
        if start < units.count { try append(end: units.count, contentEnd: units.count) }
        try Task.checkCancellation()
        return Tokenized(lines: lines, keys: keys, length: units.count)
    }

    private static func rawRange(_ range: Range<Int>, in input: Tokenized) -> NSRange {
        let start = range.lowerBound < input.lines.count ? input.lines[range.lowerBound].range.location : input.length
        let end = range.isEmpty ? start : NSMaxRange(input.lines[range.upperBound - 1].range)
        return NSRange(location: start, length: end - start)
    }

    /// Within a changed block, choose similar lines in order instead of zipping
    /// by offset. This separates an insertion from its adjacent modified line.
    private static func pairChangedLines(_ lhs: [ComparisonLine], _ rhs: [ComparisonLine],
                                         left: Range<Int>, right: Range<Int>, budget: inout WorkBudget) throws -> [(Int?, Int?)] {
        if left.count == 1 && right.count == 1 { return [(left.lowerBound, right.lowerBound)] }
        let cells = (left.count + 1) * (right.count + 1)
        guard !left.isEmpty, !right.isEmpty, cells <= 40_000, budget.spend(cells) else {
            return (0..<max(left.count, right.count)).map { offset in
                (offset < left.count ? left.lowerBound + offset : nil, offset < right.count ? right.lowerBound + offset : nil)
            }
        }
        func features(_ text: String) -> Set<UInt16> {
            let bytes = Array(text.utf8.drop(while: { $0 == 32 || $0 == 9 }).prefix(512))
            guard !bytes.isEmpty else { return [] }
            if bytes.count == 1 { return [UInt16(bytes[0])] }
            return Set(zip(bytes, bytes.dropFirst()).map { UInt16($0) << 8 | UInt16($1) })
        }
        let leftFeatures = left.map { features(lhs[$0].text) }, rightFeatures = right.map { features(rhs[$0].text) }
        let width = right.count + 1
        var costs = [Double](repeating: 0, count: cells)
        var moves = [UInt8](repeating: 0, count: cells)
        for l in 1...left.count { costs[l * width] = Double(l); moves[l * width] = 1 }
        for r in 1...right.count { costs[r] = Double(r); moves[r] = 2 }
        for l in 1...left.count {
            try Task.checkCancellation()
            for r in 1...right.count {
                let a = leftFeatures[l - 1], b = rightFeatures[r - 1]
                let similarity = a.isEmpty && b.isEmpty ? 1 : Double(2 * a.intersection(b).count) / Double(max(1, a.count + b.count))
                let substitution = similarity >= 0.35 ? 2 * (1 - similarity) : 2.1
                let index = l * width + r
                let paired = costs[index - width - 1] + substitution
                let deleted = costs[index - width] + 1
                let inserted = costs[index - 1] + 1
                if paired <= deleted && paired <= inserted { costs[index] = paired }
                else if deleted <= inserted { costs[index] = deleted; moves[index] = 1 }
                else { costs[index] = inserted; moves[index] = 2 }
            }
        }
        var pairs: [(Int?, Int?)] = []
        var l = left.count, r = right.count
        while l > 0 || r > 0 {
            switch moves[l * width + r] {
            case 1: l -= 1; pairs.append((left.lowerBound + l, nil))
            case 2: r -= 1; pairs.append((nil, right.lowerBound + r))
            default: l -= 1; r -= 1; pairs.append((left.lowerBound + l, right.lowerBound + r))
            }
        }
        return pairs.reversed()
    }

    private struct WorkBudget {
        var remaining: Int
        mutating func spend(_ count: Int = 1) -> Bool {
            remaining = max(0, remaining - count)
            return remaining > 0
        }
    }

    /// Retain bounded Myers alignment, then rescue common islands when its trace
    /// limit is exceeded. Work limits cover the complete comparison and its gaps.
    private static func lineSteps(_ left: ArraySlice<LineKey>, _ right: ArraySlice<LineKey>,
                                  budget: inout WorkBudget, coarse: inout Bool, depth: Int = 0) throws -> [Step] {
        try Task.checkCancellation()
        var prefix = 0
        while prefix < min(left.count, right.count), left[left.startIndex + prefix] == right[right.startIndex + prefix] {
            if prefix % 1024 == 0 { try Task.checkCancellation() }
            prefix += 1
        }
        var suffix = 0
        while suffix < min(left.count, right.count) - prefix,
              left[left.endIndex - 1 - suffix] == right[right.endIndex - 1 - suffix] {
            if suffix % 1024 == 0 { try Task.checkCancellation() }
            suffix += 1
        }
        let lhs = left.dropFirst(prefix).dropLast(suffix)
        let rhs = right.dropFirst(prefix).dropLast(suffix)
        var result = Array(repeating: Step.equal, count: prefix)
        if lhs.isEmpty { result += Array(repeating: .insert, count: rhs.count) }
        else if rhs.isEmpty { result += Array(repeating: .delete, count: lhs.count) }
        else if let precise = try search(Array(lhs), Array(rhs), budget: &budget) {
            // Preserve exact shortest-path alignment while it fits the original trace bound.
            result += precise
        } else {
            let anchors = depth < 64 && budget.remaining > 0 ? try commonAnchors(lhs, rhs, budget: &budget) : []
            if !anchors.isEmpty {
                var l = lhs.startIndex, r = rhs.startIndex
                for (li, ri) in anchors {
                    result += try lineSteps(lhs[l..<li], rhs[r..<ri], budget: &budget, coarse: &coarse, depth: depth + 1)
                    result.append(.equal)
                    l = li + 1
                    r = ri + 1
                }
                result += try lineSteps(lhs[l..<lhs.endIndex], rhs[r..<rhs.endIndex], budget: &budget, coarse: &coarse, depth: depth + 1)
            } else {
                coarse = true
                result += Array(repeating: .delete, count: lhs.count)
                result += Array(repeating: .insert, count: rhs.count)
            }
        }
        result += Array(repeating: .equal, count: suffix)
        return result
    }

    /// Unique shared lines form stable anchors. Low-frequency shared lines also
    /// handle repeated JSON delimiters when no unique anchor exists in a gap.
    private static func commonAnchors(_ left: ArraySlice<LineKey>, _ right: ArraySlice<LineKey>,
                                      budget: inout WorkBudget) throws -> [(Int, Int)] {
        var leftPositions: [LineKey: [Int]] = [:], rightPositions: [LineKey: [Int]] = [:]
        for index in left.indices {
            if index % 1024 == 0 { try Task.checkCancellation() }
            guard budget.spend() else { return [] }
            if leftPositions[left[index], default: []].count < 9 { leftPositions[left[index], default: []].append(index) }
        }
        for index in right.indices {
            if index % 1024 == 0 { try Task.checkCancellation() }
            guard budget.spend() else { return [] }
            if rightPositions[right[index], default: []].count < 9 { rightPositions[right[index], default: []].append(index) }
        }
        let hasUnique = leftPositions.contains { key, positions in positions.count == 1 && rightPositions[key]?.count == 1 }
        var pairs: [(Int, Int)] = [], previous: [Int] = [], tails: [Int] = []
        for li in left.indices {
            if li % 1024 == 0 { try Task.checkCancellation() }
            guard let matches = rightPositions[left[li]], let positions = leftPositions[left[li]],
                  positions.count <= (hasUnique ? 1 : 8), matches.count <= (hasUnique ? 1 : 8) else { continue }
            // Descending right indices prevent one left line appearing twice in the subsequence.
            for ri in matches.reversed() {
                guard budget.spend() else { return [] }
                var low = 0, high = tails.count
                while low < high {
                    let middle = (low + high) / 2
                    if pairs[tails[middle]].1 < ri { low = middle + 1 } else { high = middle }
                }
                previous.append(low > 0 ? tails[low - 1] : -1)
                pairs.append((li, ri))
                if low == tails.count { tails.append(pairs.count - 1) } else { tails[low] = pairs.count - 1 }
            }
        }
        var anchors: [(Int, Int)] = []
        var index = tails.last ?? -1
        while index >= 0 { anchors.append(pairs[index]); index = previous[index] }
        return anchors.reversed()
    }

    /// Myers' shortest edit path. Limit cumulative trace cells and search work, rather than allocating N×M.
    private static func search<Key: Equatable>(_ left: [Key], _ right: [Key], budget: inout WorkBudget, maximumTraceCells: Int = 250_000) throws -> [Step]? {
        if left.isEmpty { return Array(repeating: .insert, count: right.count) }
        if right.isEmpty { return Array(repeating: .delete, count: left.count) }
        var frontier = [1: 0], trace: [[Int: Int]] = []
        var cells = 0, work = 0
        for distance in 0...(left.count + right.count) {
            try Task.checkCancellation()
            cells += frontier.count
            guard cells <= maximumTraceCells else { return nil }
            trace.append(frontier)
            for diagonal in stride(from: -distance, through: distance, by: 2) {
                work += 1
                if work % 1024 == 0 { try Task.checkCancellation() }
                guard budget.spend() else { return nil }
                var x: Int
                if diagonal == -distance || (diagonal != distance && frontier[diagonal - 1, default: -1] < frontier[diagonal + 1, default: -1]) {
                    x = frontier[diagonal + 1, default: 0]
                } else { x = frontier[diagonal - 1, default: 0] + 1 }
                var y = x - diagonal
                while x < left.count, y < right.count, left[x] == right[y] {
                    x += 1; y += 1; work += 1
                    if work % 1024 == 0 { try Task.checkCancellation() }
                    guard budget.spend() else { return nil }
                }
                frontier[diagonal] = x
                if x == left.count && y == right.count {
                    return try backtrack(trace, distance: distance, leftCount: x, rightCount: y)
                }
            }
        }
        return nil
    }

    private static func backtrack(_ trace: [[Int: Int]], distance: Int, leftCount: Int, rightCount: Int) throws -> [Step] {
        var x = leftCount, y = rightCount, reversed: [Step] = []
        for d in stride(from: distance, through: 0, by: -1) {
            try Task.checkCancellation()
            let frontier = trace[d], k = x - y
            let previousK = k == -d || (k != d && frontier[k - 1, default: -1] < frontier[k + 1, default: -1]) ? k + 1 : k - 1
            let previousX = frontier[previousK, default: 0], previousY = previousX - previousK
            while x > previousX, y > previousY { reversed.append(.equal); x -= 1; y -= 1 }
            if d > 0 {
                if x == previousX { reversed.append(.insert); y -= 1 }
                else { reversed.append(.delete); x -= 1 }
            }
        }
        return reversed.reversed()
    }

    /// Diff composed characters so separate edits never color an unchanged middle field.
    private static func inlineHighlights(_ left: String, _ right: String, budget: inout WorkBudget) throws -> ([NSRange], [NSRange]) {
        try Task.checkCancellation()
        if left.utf8.elementsEqual(right.utf8) { return ([], []) }
        guard left.utf8.count <= 32_768, right.utf8.count <= 32_768 else {
            return ([NSRange(location: 0, length: left.utf16.count)], [NSRange(location: 0, length: right.utf16.count)])
        }
        let lhs = left.map { Data(String($0).utf8) }, rhs = right.map { Data(String($0).utf8) }
        let leftWidths = left.map { String($0).utf16.count }, rightWidths = right.map { String($0).utf16.count }
        var prefix = 0, suffix = 0
        while prefix < min(lhs.count, rhs.count), lhs[prefix] == rhs[prefix] { prefix += 1 }
        while suffix < min(lhs.count, rhs.count) - prefix, lhs[lhs.count - 1 - suffix] == rhs[rhs.count - 1 - suffix] { suffix += 1 }
        let leftMiddle = prefix..<(lhs.count - suffix), rightMiddle = prefix..<(rhs.count - suffix)
        var lineBudget = WorkBudget(remaining: min(budget.remaining, 65_536))
        let available = lineBudget.remaining
        let precise = try search(Array(lhs[leftMiddle]), Array(rhs[rightMiddle]), budget: &lineBudget, maximumTraceCells: 8_192)
        _ = budget.spend(available - lineBudget.remaining)
        let steps = precise ?? (Array(repeating: .delete, count: leftMiddle.count) + Array(repeating: .insert, count: rightMiddle.count))
        var leftOffset = leftWidths.prefix(prefix).reduce(0, +), rightOffset = rightWidths.prefix(prefix).reduce(0, +)
        var l = prefix, r = prefix, cursor = 0
        var leftRanges: [NSRange] = [], rightRanges: [NSRange] = []
        while cursor < steps.count {
            if cursor % 256 == 0 { try Task.checkCancellation() }
            if case .equal = steps[cursor] {
                leftOffset += leftWidths[l]; rightOffset += rightWidths[r]
                l += 1; r += 1; cursor += 1
            } else {
                let leftStart = leftOffset, rightStart = rightOffset
                while cursor < steps.count {
                    if case .equal = steps[cursor] { break }
                    if case .delete = steps[cursor] { leftOffset += leftWidths[l]; l += 1 }
                    else { rightOffset += rightWidths[r]; r += 1 }
                    cursor += 1
                }
                if leftOffset > leftStart { leftRanges.append(NSRange(location: leftStart, length: leftOffset - leftStart)) }
                if rightOffset > rightStart { rightRanges.append(NSRange(location: rightStart, length: rightOffset - rightStart)) }
            }
        }
        return (leftRanges, rightRanges)
    }
}

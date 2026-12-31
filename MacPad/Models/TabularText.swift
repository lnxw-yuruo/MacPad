import Foundation

/// Bounded, lossless TSV operations. Fields are never trimmed or numerically interpreted.
enum TabularText {
    static let sourceLimit = 1_048_576, clipboardLimit = 524_288, outputLimit = 2_097_152
    enum Failure: Error { case budget, quotedSeparator, selectionOverflow, invalidSelection }
    struct Row { var cells: [String]; var ending: String; var range: NSRange }
    struct Edit { var range: NSRange; var replacement: String }

    static func rows(_ text: String, limit: Int) throws -> [Row] {
        let s = text as NSString
        guard s.length <= limit else { throw Failure.budget }
        var result: [Row] = [], fields: [String] = []
        var start = 0, fieldStart = 0, i = 0, quoted = false, cells = 0
        while i < s.length {
            let c = s.character(at: i)
            if c == 34 {
                if i == fieldStart { quoted = true }
                else if quoted {
                    if i + 1 < s.length && s.character(at: i + 1) == 34 { i += 2; continue }
                    quoted = false
                }
            }
            if c == 9 || c == 10 || c == 13 {
                if quoted { throw Failure.quotedSeparator }
                fields.append(s.substring(with: NSRange(location: fieldStart, length: i-fieldStart)))
                guard fields.count <= 128 else { throw Failure.budget }
                if c == 9 { fieldStart = i + 1; i += 1; continue }
                let end = i + ((c == 13 && i + 1 < s.length && s.character(at: i+1) == 10) ? 2 : 1)
                cells += fields.count
                guard result.count < 10_000, cells <= 200_000 else { throw Failure.budget }
                result.append(Row(cells: fields, ending: s.substring(with: NSRange(location: i, length: end-i)), range: NSRange(location: start, length: end-start)))
                fields = []; start = end; fieldStart = end; i = end; continue
            }
            i += 1
        }
        fields.append(s.substring(from: fieldStart))
        if start != s.length || result.isEmpty { cells += fields.count }
        guard fields.count <= 128, (result.count < 10_000 || start == s.length), cells <= 200_000 else { throw Failure.budget }
        result.append(Row(cells: fields, ending: "", range: NSRange(location: start, length: s.length-start)))
        return result
    }
    static func simpleTable(_ text: String) -> Bool {
        guard var r = try? rows(text, limit: clipboardLimit) else { return false }
        if r.count > 1 && r.last?.range.length == 0 { r.removeLast() }
        return r.count > 1 && (r.first?.cells.count ?? 0) > 1 && r.allSatisfy { $0.cells.count == r[0].cells.count }
    }
    static func append(source: String, selection: NSRange, clipboard: String) throws -> Edit {
        let r = try rows(source, limit: sourceLimit)
        var incoming = try rows(clipboard, limit: clipboardLimit)
        if incoming.count > 1 && incoming.last?.range.length == 0 { incoming.removeLast() }
        let length = source.utf16.count
        guard selection.location >= 0, selection.location <= length, selection.length >= 0, selection.length <= length-selection.location else { throw Failure.invalidSelection }
        var first = r.lastIndex { $0.range.location <= selection.location } ?? 0
        if selection.length == 0, first == r.count-1, r[first].range.length == 0, first > 0, r[first-1].cells != [""] { first -= 1 }
        var low = first, high = first
        if selection.length > 0 {
            let end = NSMaxRange(selection)-1
            high = r.lastIndex { $0.range.location <= end } ?? first
            guard incoming.count <= high-low+1 else { throw Failure.selectionOverflow }
        } else if r[first].cells != [""] {
            while low > 0 && r[low-1].cells != [""] { low -= 1 }
            while high+1 < r.count && r[high+1].cells != [""] { high += 1 }
        }
        // Selected lines still append at the enclosing block's original right edge.
        var blockLow = low, blockHigh = high
        while blockLow > 0 && r[blockLow-1].cells != [""] { blockLow -= 1 }
        while blockHigh+1 < r.count && r[blockHigh+1].cells != [""] { blockHigh += 1 }
        let originalColumns = r[blockLow...blockHigh].map { $0.cells.count }.max() ?? 1
        let newColumns = incoming.map { $0.cells.count }.max() ?? 1
        let count = max(high-low+1, incoming.count)
        guard count <= 10_000, originalColumns+newColumns <= 128, count*(originalColumns+newColumns) <= 200_000 else { throw Failure.budget }
        let newline = r[low...high].first(where: { !$0.ending.isEmpty })?.ending ?? r.first(where: { !$0.ending.isEmpty })?.ending ?? "\n"
        let editRange = NSRange(location: r[low].range.location, length: NSMaxRange(r[high].range)-r[low].range.location)
        var size = 0
        // Compute expansion before allocating any padded output.
        for index in 0..<count {
            let old = index <= high-low ? r[low+index].cells : []
            let new = index < incoming.count ? incoming[index].cells : []
            let ending = index < count-1 ? (index <= high-low && !r[low+index].ending.isEmpty ? r[low+index].ending : newline) : r[high].ending
            size += old.reduce(0) { $0+$1.utf16.count } + new.reduce(0) { $0+$1.utf16.count } + originalColumns+newColumns-1 + ending.utf16.count
            guard length-editRange.length+size <= outputLimit else { throw Failure.budget }
        }
        var output = ""; output.reserveCapacity(size)
        for index in 0..<count {
            var old = index <= high-low ? r[low+index].cells : []
            var new = index < incoming.count ? incoming[index].cells : []
            old += Array(repeating: "", count: originalColumns-old.count)
            new += Array(repeating: "", count: newColumns-new.count)
            output += (old+new).joined(separator: "\t")
            output += index < count-1 ? (index <= high-low && !r[low+index].ending.isEmpty ? r[low+index].ending : newline) : r[high].ending
        }
        return Edit(range: editRange, replacement: output)
    }
}

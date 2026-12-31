import AppKit

@main struct RegexNavigationSmoke {
    @MainActor static func settle() async throws {
        try await Task.sleep(nanoseconds: 250_000_000)
    }

    @MainActor static func main() async throws {
        let base = MacPadEnvironment.testRoot!
        let scenario = CommandLine.arguments.dropFirst().first ?? "all"
        if scenario == "all" || scenario == "replace-all" {
            let state = AppState(sessionDirectory: base.appendingPathComponent("replace-all"))
            let document = state.active!
            let lines = (1...8).map { String($0 * 111) }
            document.text = lines.joined(separator: "\n")
            let editor = state.surface(for: document)
            editor.textView.undoManager?.removeAllActions()
            state.search = SearchOptions(query: "^", replacement: "\"", regularExpression: true, wrapAround: false)
            state.replace(all: true)
            try await settle()
            precondition(document.text == lines.map { "\"" + $0 }.joined(separator: "\n"), "Replace All prefixes eight lines through AppState")
            precondition(state.searchFeedback == LF("替换 %ld 处", 8), "Replace All reports eight replacements")
            editor.textView.undoManager?.undo()
            precondition(document.text == lines.joined(separator: "\n"), "one Undo restores all eight lines")
        }
        if scenario == "all" || scenario == "all-open" {
            let state = AppState(sessionDirectory: base.appendingPathComponent("all-open"))
            let first = state.active!
            first.text = "a\nb"
            state.newDocument()
            let second = state.active!
            second.text = "c\nd"
            state.showFind = true
            for (query, firstOffset, secondOffset) in [("^", 0, 2), ("$", 1, 3)] {
                state.selectedID = first.id
                state.surface(for: first).select(NSRange(location: 0, length: 0))
                state.search = SearchOptions(query: query, regularExpression: true, wrapAround: false)
                for (document, offset) in [(first, firstOffset), (first, secondOffset), (second, firstOffset), (second, secondOffset), (second, secondOffset)] {
                    state.findAllOpen()
                    try await settle()
                    precondition(state.active?.id == document.id && state.surface(for: document).textView.selectedRange() == NSRange(location: offset, length: 0), "all-open Next advances zero-width matches and stops without wrapping")
                }
                for (document, offset) in [(second, firstOffset), (first, secondOffset), (first, firstOffset), (first, firstOffset)] {
                    state.findAllOpen(backwards: true)
                    try await settle()
                    precondition(state.active?.id == document.id && state.surface(for: document).textView.selectedRange() == NSRange(location: offset, length: 0), "all-open Previous crosses documents and stops without wrapping")
                }
                state.find()
                try await settle()
                precondition(state.surface(for: first).textView.selectedRange().location == secondOffset, "current-document Next shares all-open zero-width progress")
                state.findAllOpen()
                try await settle()
                precondition(state.active?.id == second.id && state.surface(for: second).textView.selectedRange().location == firstOffset, "all-open Next shares current-document zero-width progress")
                state.search.caseSensitive = true
                state.find()
                try await settle()
                precondition(state.surface(for: second).textView.selectedRange().location == firstOffset, "changed search options reset zero-width progress")
                let editor = state.surface(for: second)
                editor.replace(NSRange(location: 0, length: (second.text as NSString).length), with: query == "^" ? "e\nf" : "g\nh")
                editor.select(NSRange(location: firstOffset, length: 0))
                state.find()
                try await settle()
                precondition(editor.textView.selectedRange().location == firstOffset, "text edits reset zero-width progress")
            }
        }
        if scenario == "all" || scenario == "replace" {
            let state = AppState(sessionDirectory: base.appendingPathComponent("replace"))
            let document = state.active!
            document.text = "a\nb"
            let editor = state.surface(for: document)
            state.search = SearchOptions(query: "$", replacement: "!", regularExpression: true, wrapAround: false)
            state.find()
            try await settle()
            precondition(editor.textView.selectedRange().location == 1)
            state.replace(all: false)
            try await settle()
            precondition(document.text == "a!\nb" && editor.textView.selectedRange().location == 4, "single dollar replacement advances to the next line")
            state.replace(all: false)
            try await settle()
            precondition(document.text == "a!\nb!" && editor.textView.selectedRange().location == 5, "single dollar replacement reaches the last line")
            editor.textView.undoManager?.removeAllActions()
            state.replace(all: false)
            try await settle()
            precondition(document.text == "a!\nb!" && editor.textView.undoManager?.canUndo == false, "no-wrap exhausted zero-width replacement does not edit or add Undo")
        }
        if scenario == "all" || scenario == "empty-replace" {
            let state = AppState(sessionDirectory: base.appendingPathComponent("empty-replace"))
            let document = state.active!
            document.text = "a\nb"
            let editor = state.surface(for: document)
            state.search = SearchOptions(query: "^", replacement: "", regularExpression: true, wrapAround: false)
            state.find()
            try await settle()
            state.replace(all: false)
            try await settle()
            precondition(document.text == "a\nb" && editor.textView.selectedRange().location == 2, "empty zero-width replacement advances without a text change")
            state.replace(all: false)
            try await settle()
            editor.textView.undoManager?.removeAllActions()
            state.replace(all: false)
            try await settle()
            precondition(document.text == "a\nb" && editor.textView.undoManager?.canUndo == false, "empty terminal replacement remains exhausted")
        }
        print("PASS regex navigation \(scenario)")
    }
}

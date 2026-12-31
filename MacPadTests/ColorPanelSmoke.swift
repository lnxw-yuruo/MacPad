import AppKit
import SwiftUI
import Combine
import Darwin

@main struct ColorPanelSmoke {
    @MainActor static func main() throws {
        let app = NSApplication.shared
        app.setActivationPolicy(.accessory)
        let state = AppState()
        let document = state.active!
        document.text = "let value = 1\nlet other = value\n"
        for index in 1...5 {
            state.newDocument()
            state.active!.text = "fixture tab \(index)\n"
        }
        state.selectedID = document.id
        let surface = state.surface(for: document)
        let main = NSWindow(contentRect: NSRect(x: 50, y: 50, width: 800, height: 500), styleMask: [.titled, .closable], backing: .buffered, defer: false)
        main.isReleasedWhenClosed = false
        main.contentView = NSHostingView(rootView: MainWindowView(state: state, settings: state.settings))
        main.makeKeyAndOrderFront(nil)
        func settle(_ seconds: Double = 0.15) {
            let deadline = Date().addingTimeInterval(seconds)
            while Date() < deadline { RunLoop.main.run(until: Date().addingTimeInterval(0.005)) }
        }
        settle()
        let settingsHost = NSHostingView(rootView: SettingsView(settings: state.settings))
        let settingsWindow = NSWindow(contentRect: NSRect(x: 100, y: 100, width: 480, height: 650), styleMask: [.titled, .closable], backing: .buffered, defer: false)
        settingsWindow.isReleasedWhenClosed = false
        settingsWindow.contentView = settingsHost
        settingsWindow.makeKeyAndOrderFront(nil)
        settle()
        func wells(_ view: NSView) -> [NSColorWell] {
            (view as? NSColorWell).map { [$0] } ?? view.subviews.flatMap(wells)
        }
        let colorWells = wells(settingsHost)
        precondition(colorWells.count == 9, "settings exposes three region wells, four comparison diff wells and two text highlight wells")
        let editorWell = colorWells[2]
        let panel = NSColorPanel.shared
        var changes = 0
        let observation = state.settings.$theme.dropFirst().sink { _ in
            changes += 1
            precondition(changes < 80, "background picker and editor must not feed colors back in an unbounded loop")
        }
        print("PHASE real background color well activated"); fflush(stdout)
        editorWell.activate(true)
        defer { editorWell.deactivate(); panel.orderOut(nil); settingsWindow.close(); main.close() }
        for hex in ["#DDF4EE", "#123456", "#FFFFFF", "#222222", "#8AAABB"] {
            panel.color = RegionPalette.color(hex: hex)!
            settle()
            precondition(state.settings.theme.editor.backgroundHex == hex, "native picker must commit the chosen background")
            // TextKit updates its typing attributes when the editor regains focus or selection changes.
            main.makeKeyAndOrderFront(nil)
            main.makeFirstResponder(surface.textView)
            surface.textView.setSelectedRange(NSRange(location: 4, length: 5))
            surface.apply(state.settings)
            surface.refreshAppearance()
            settle()
            precondition(state.settings.theme.editor.backgroundHex == hex, "editor foreground updates must not replace the background picker value")
            precondition(RegionPalette.hex(panel.color) == hex, "editor font attributes must not rewrite the active color panel")
            precondition(RegionPalette.hex(surface.textView.backgroundColor) == hex)
            precondition(document.text == "let value = 1\nlet other = value\n" && !surface.textView.undoManager!.canUndo)
        }
        // Repeated native notifications for the same chosen color are a no-op.
        let sameColor = panel.color
        let beforeDuplicate = changes
        for _ in 0..<8 { panel.color = sameColor; settle(0.01) }
        precondition(changes == beforeDuplicate, "identical native color notifications do not rewrite saved theme")
        state.settings.fontSize = 17
        surface.apply(state.settings)
        settle()
        precondition(surface.textView.font?.pointSize == 17, "app font settings remain functional without system font-panel coordination")
        precondition(RegionPalette.hex(panel.color) == "#8AAABB")
        let snapshots = state.documents.map { ($0.id, $0.text) }
        for target in state.documents {
            state.selectedID = target.id
            settle(0.05)
            let targetSurface = state.surface(for: target)
            main.makeFirstResponder(targetSurface.textView)
            targetSurface.apply(state.settings)
            targetSurface.refreshAppearance()
            settle(0.02)
            precondition(RegionPalette.hex(panel.color) == "#8AAABB", "switching tabs does not seize the background panel")
        }
        precondition(snapshots.allSatisfy { id, text in state.documents.first(where: { $0.id == id })?.text == text })
        let model = FileComparisonModel(state: state, settings: state.settings)
        model.leftID = document.id
        model.rightID = state.documents[1].id
        let limit = Date().addingTimeInterval(5)
        while (model.isComputing || model.result == nil) && Date() < limit { settle(0.02) }
        precondition(model.result != nil)
        let split = ComparisonSplitView(model: model)
        let compareWindow = NSWindow(contentRect: NSRect(x: 100, y: 100, width: 900, height: 500), styleMask: [.titled, .closable], backing: .buffered, defer: false)
        compareWindow.isReleasedWhenClosed = false
        compareWindow.contentView = split
        compareWindow.makeKeyAndOrderFront(nil)
        split.layoutSubtreeIfNeeded()
        for (index, rows) in [split.leftRows, split.rightRows].enumerated() {
            let chosen = index == 0 ? "#112233" : "#EAF5EE"
            panel.color = RegionPalette.color(hex: chosen)!
            settle()
            split.update()
            compareWindow.makeFirstResponder(rows)
            rows.setSelectedRange(NSRange(location: 0, length: 1))
            rows.synchronize()
            settle()
            precondition(state.settings.theme.editor.backgroundHex == chosen && RegionPalette.hex(panel.color) == chosen, "comparison foreground updates cannot rewrite the background panel")
        }
        model.stop()
        compareWindow.close()
        editorWell.deactivate()
        var highlightChanges = 0
        let highlightObservation = state.settings.$textHighlightTheme.dropFirst().sink { _ in
            highlightChanges += 1
            precondition(highlightChanges < 80, "highlight panel must settle without reentrant publications")
        }
        for (index, role) in TextHighlightColorRole.allCases.enumerated() {
            let well = colorWells[7 + index]
            well.activate(true)
            for chosen in ["#FFEE88", "#DDAAFF", "#357A61"] {
                panel.color = RegionPalette.color(hex: chosen)!
                settle()
                precondition(state.settings.textHighlightTheme.hex(for: role) == chosen)
                main.makeKeyAndOrderFront(nil)
                main.makeFirstResponder(surface.textView)
                surface.textView.setSelectedRange(NSRange(location: 4, length: 5))
                surface.apply(state.settings)
                surface.refreshAppearance()
                settle()
                precondition(state.settings.textHighlightTheme.hex(for: role) == chosen && RegionPalette.hex(panel.color) == chosen)
                precondition(document.text == "let value = 1\nlet other = value\n" && !surface.textView.undoManager!.canUndo)
            }
            let beforeDuplicate = highlightChanges
            for _ in 0..<8 { panel.color = RegionPalette.color(hex: "#357A61")!; settle(0.01) }
            precondition(highlightChanges == beforeDuplicate, "identical highlight colors do not publish")
            well.deactivate()
        }
        let settledHighlights = highlightChanges
        settle(0.3)
        precondition(highlightChanges == settledHighlights)
        withExtendedLifetime(highlightObservation) {}
        let settledChanges = changes
        settle(0.3)
        precondition(changes == settledChanges, "native panel must settle without further theme publications")
        withExtendedLifetime(observation) {}
        precondition(state.prepareTermination())
        print("PASS real background color panel, light/dark color changes, six tabs, comparison panes, font settings, duplicate no-op, foreground isolation and settled updates")
    }
}

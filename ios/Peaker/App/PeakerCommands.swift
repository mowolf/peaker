import SwiftUI

/// Keyboard shortcuts, listed in the menu bar (Mac, iPad) and on an iPad while ⌘ is held.
struct PeakerCommands: Commands {
    let model: AppModel

    /// A sheet is open, which has its own controls.
    private var isBusy: Bool {
        model.showSettings || model.showDownloads || model.showSearch || model.selectedPeak != nil
            || model.selectedHut != nil || model.imports.pending != nil
    }

    /// The book can go to another page: not while an entry is being edited (it may have a sheet open).
    private var canOpenInBook: Bool {
        if case .editor = model.bookPath.last { return false }
        return !isBusy
    }

    private var isOnMap: Bool { model.screen == .map && !isBusy }

    var body: some Commands {
        CommandGroup(replacing: .appSettings) {
            Button("Settings") {
                model.hidesInterface = false  // it opens from the peak book
                model.showSettings = true
            }
            .keyboardShortcut(",")
            .disabled(isBusy)
        }
        CommandGroup(replacing: .newItem) {
            Button("New Entry") {
                showBook()
                model.wantsNewEntry = true
            }
            .keyboardShortcut("n")
            .disabled(!canOpenInBook)
        }
        // Replaces "Find" too, which has the same shortcut.
        CommandGroup(replacing: .textEditing) {
            Button("Search", action: search)
                .keyboardShortcut("f")
                .disabled(!canOpenInBook)
        }
        CommandGroup(after: .sidebar) {
            Button("Zoom In") { model.zoom(by: 1.5) }.keyboardShortcut("+").disabled(isBusy)
            Button("Zoom Out") { model.zoom(by: 1 / 1.5) }.keyboardShortcut("-").disabled(isBusy)
            Divider()
            Button("Flat map") { model.tiltMap(flat: true) }.keyboardShortcut("2").disabled(!isOnMap)
            Button("3D view") { model.tiltMap(flat: false) }.keyboardShortcut("3").disabled(!isOnMap)
            Button("North up") { model.turnMapNorth() }.keyboardShortcut("0").disabled(!isOnMap)
            Button("My position") { model.showMyPosition() }.keyboardShortcut("l").disabled(!isOnMap)
            Divider()
            if model.screen == .map {
                Button("Peak finder") { model.screen = .finder }
                    .keyboardShortcut("f", modifiers: [.command, .shift])
                    .disabled(isBusy || model.isPickingViewpoint)
            } else {
                Button("Back to the map") { model.openMap() }
                    .keyboardShortcut("f", modifiers: [.command, .shift])
                    .disabled(isBusy)
            }
            if model.hidesInterface {
                Button("Show interface") { model.hidesInterface = false }
                    .keyboardShortcut("h", modifiers: [.command, .shift])
            } else {
                Button("Hide interface") { model.hidesInterface = true }
                    .keyboardShortcut("h", modifiers: [.command, .shift])
                    .disabled(isBusy)
            }
        }
    }

    private func showBook() {
        model.hidesInterface = false
        model.screen = .map
    }

    private func search() {
        model.hidesInterface = false
        if model.screen == .finder {
            model.showSearch = true
        } else {
            model.openBookSearch()
        }
    }
}

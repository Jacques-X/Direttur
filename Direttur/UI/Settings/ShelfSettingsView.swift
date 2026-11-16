import SwiftUI
import AppKit
import XToolsKit

struct ShelfSettingsView: View {

    @EnvironmentObject var prefs: PreferencesStore
    @ObservedObject private var store = ShelfStore.shared

    var body: some View {
        SettingsPage(title: "Shelf",
                     subtitle: "A tray at the top of the screen for files, links, text and images on their way somewhere else.",
                     symbol: "tray.full", tint: .pink,
                     enabled: binding(\.enabled)) {
            Form {
                openSection
                terminalSection
                convertSection
                textSection
                displaysSection
                itemsSection
            }
            .formStyle(.grouped)
        }
    }

    // MARK: - Sections

    private var openSection: some View {
        Section("Open the Shelf") {
            Toggle("When I drag something toward the top of the screen", isOn: binding(\.dragTrigger))
            Toggle("When I click the notch", isOn: binding(\.clickTrigger))
            Hint("A display without a notch gets a small tab at the top centre instead. Click it, or drag onto it.")
            Toggle("When I rest the pointer on the notch", isOn: binding(\.hoverTrigger))
            if prefs.config.shelf.hoverTrigger {
                Stepper("Wait \(prefs.config.shelf.hoverDelayMs) ms first",
                        value: binding(\.hoverDelayMs), in: 100...2000, step: 100)
            }
            ShortcutsLink(text: "Open or close it with a shortcut: set one in Input › Shortcuts (Add › Toggle the shelf).", filter: .other)
            Hint("The shortcut needs at least one modifier key. Pausing Direttur also pauses the shelf's triggers; what is already on the shelf stays.")
        }
    }

    private var convertSection: some View {
        Section("Drag to Convert") {
            Toggle("Show the convert ring while I drag files", isOn: Binding(
                get: { prefs.config.convert.enabled },
                set: { prefs.config.convert.enabled = $0; prefs.persist() }
            ))
            Picker("Press this key during the drag", selection: Binding(
                get: { prefs.config.convert.modifier },
                set: { prefs.config.convert.modifier = $0; prefs.persist() }
            )) {
                Text("Shift").tag("shift")
                Text("Control").tag("control")
            }
            .disabled(!prefs.config.convert.enabled)
            Toggle("Put converted and merged files on the shelf", isOn: Binding(
                get: { prefs.config.convert.addResultsToShelf },
                set: { prefs.config.convert.addResultsToShelf = $0; prefs.persist() }
            ))
            Hint("While dragging files, press the key: a ring of formats appears around the pointer. Drop on one and the converted copy is saved next to the original. Press the key again for actions: Merge (two or more PDFs and images), Copy Text, Compress, Metadata, Crop, Add Background, Redact, Annotate and Edit. Everything happens on this Mac.")
        }
    }

    private var textSection: some View {
        Section("Reading Text") {
            Toggle("Keep line breaks", isOn: Binding(
                get: { prefs.config.convert.ocrKeepLineBreaks },
                set: { prefs.config.convert.ocrKeepLineBreaks = $0; prefs.persist() }
            ))
            TextField("Languages", text: Binding(
                get: { prefs.config.convert.ocrLanguages.joined(separator: ", ") },
                set: { text in
                    prefs.config.convert.ocrLanguages = text
                        .split(separator: ",")
                        .map { $0.trimmingCharacters(in: .whitespaces) }
                        .filter { !$0.isEmpty }
                    prefs.persist()
                }
            ), prompt: Text("Automatic"))
            Hint("Grab Text (in the menu bar, or bind it in Input › Shortcuts) lets you select part of the screen and copies the text in it, or the contents of a QR code or barcode. Copy Text does the same for image and PDF files. Languages are codes such as en-US, it-IT; leave empty to detect them. Reading the screen needs the Screen Recording permission.")
        }
    }

    @ViewBuilder
    private var terminalSection: some View {
        Section("Terminal") {
            Toggle("Show a Terminal tab next to Files", isOn: binding(\.terminalEnabled))
            Hint("A shell in the tray. It keeps running while the shelf is closed, so you come back to the same session. It stays open while you type; click anywhere outside it to close the shelf. Dragging something to the notch always opens Files. Drop files on the open terminal to type their paths; drop a folder to cd into it.")
        }
        Section("Terminal Bookmarks") {
            ForEach($prefs.config.shelf.terminalBookmarks) { $bookmark in
                HStack {
                    TextField("Name", text: $bookmark.name, onCommit: { prefs.persist() })
                        .frame(maxWidth: 160)
                    Text((bookmark.path as NSString).abbreviatingWithTildeInPath)
                        .font(.caption).foregroundStyle(.secondary)
                        .lineLimit(1).truncationMode(.head)
                    Spacer()
                    Button(role: .destructive) {
                        prefs.config.shelf.terminalBookmarks.removeAll { $0.id == bookmark.id }
                        prefs.persist()
                    } label: { Image(systemName: "minus.circle") }
                    .buttonStyle(.borderless)
                    .help("Remove this bookmark")
                }
            }
            Button("Add Folder…") {
                let panel = NSOpenPanel()
                panel.canChooseDirectories = true
                panel.canChooseFiles = false
                panel.allowsMultipleSelection = true
                guard panel.runModal() == .OK else { return }
                for url in panel.urls { ShelfController.current?.addBookmark(path: url.path) }
            }
            Hint("The bar above the terminal. Click a folder to cd there; click the bookmark button on the bar to save the folder the terminal is in. Right-click a folder on the bar to remove it. Nothing happens while a program is running in the terminal.")
        }
        Section("Clipboard and Screenshots") {
            Toggle("Show a Clipboard tab with what I copied", isOn: binding(\.clipboardHistory))
            if prefs.config.shelf.clipboardHistory {
                Stepper("Keep the last \(prefs.config.shelf.clipboardHistoryLimit) copies",
                        value: binding(\.clipboardHistoryLimit), in: 10...200, step: 10)
            }
            Hint("Kept in memory only and gone when Direttur quits. Passwords that password managers mark as private are never recorded. Click an entry to copy it again, or drag it into any app.")
            Toggle("Put new screenshots on the shelf", isOn: binding(\.screenshotsToShelf))
            Hint("A screenshot lands on the shelf as soon as macOS saves it (after its floating thumbnail goes away, unless you turn that off in the Screenshot app's Options). Screenshots copied to the clipboard show up in the Clipboard tab.")
        }
    }

    private var displaysSection: some View {
        Section("Displays") {
            ForEach(StripDisplays.connected) { display in
                Toggle(display.name, isOn: Binding(
                    get: { !prefs.config.shelf.disabledDisplays.contains(display.id) },
                    set: { enabled in
                        prefs.config.shelf.disabledDisplays.removeAll { $0 == display.id }
                        if !enabled { prefs.config.shelf.disabledDisplays.append(display.id) }
                        prefs.persist()
                    }
                ))
            }
            Hint("The tray opens on the display your pointer is on.")
        }
    }

    private var itemsSection: some View {
        Section("Items") {
            Picker("Keep items", selection: binding(\.retention)) {
                ForEach(ShelfRetention.allCases, id: \.self) { retention in
                    Text(retention.displayName).tag(retention)
                }
            }
            Toggle("Take an item off the shelf after I drag it out", isOn: binding(\.removeAfterDragOut))
            Hint("Best effort: an item leaves the shelf when you let go of it somewhere outside the tray.")
            Toggle("Keep a small tab with the item count while the shelf has items", isOn: binding(\.showCountBadge))
            HStack {
                Text(store.items.isEmpty ? "The shelf is empty."
                     : store.items.count == 1 ? "1 item on the shelf." : "\(store.items.count) items on the shelf.")
                    .foregroundStyle(.secondary)
                Spacer()
                Button("Clear Shelf…") {
                    if let controller = ShelfController.current { controller.clearAll() } else { store.removeAll() }
                }
                .disabled(store.items.isEmpty)
            }
            Hint("Files and folders stay where they are; the shelf only remembers where they are, and follows them if they move. Text, links and images dragged from a browser are saved on the shelf itself, in Application Support/Direttur/Shelf.")
        }
    }

    // MARK: - Helpers

    /// A binding into the shelf config that saves on every change.
    private func binding<T>(_ keyPath: WritableKeyPath<ShelfConfig, T>) -> Binding<T> {
        Binding(
            get: { prefs.config.shelf[keyPath: keyPath] },
            set: {
                prefs.config.shelf[keyPath: keyPath] = $0
                prefs.persist()
            }
        )
    }
}

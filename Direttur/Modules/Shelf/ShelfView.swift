import SwiftTerm
import SwiftUI
import UniformTypeIdentifiers

/// The shelf: a black tab hanging from the top of the screen that opens into a tray of items.
///
/// Motion: the black shape is the only thing that changes size. Opening, closing, switching tabs and
/// items arriving all spring the shape out from (or back into) the notch, and everything inside is clipped
/// to it, so content is revealed by the growing shape instead of jumping. The controller starts every
/// animation (`withAnimation`); nothing here animates on its own except hover and drop highlights.
struct ShelfView: View {

    @ObservedObject var model: ShelfModel
    @ObservedObject var store: ShelfStore
    @ObservedObject var clipboard: ClipboardHistory
    let controller: ShelfController

    @Namespace private var tabIndicator
    /// The selection box being dragged over the Files tab, in the item strip's coordinates.
    @State private var selectionBox: CGRect?
    /// What the box adds to (the selection when ⌘ or Shift was held as it began).
    @State private var selectionBoxBase: Set<UUID> = []
    /// Where each item sits in the item strip, for hit-testing the selection box.
    @State private var itemFrames: [UUID: CGRect] = [:]

    private var isTray: Bool { model.phase == .tray }

    private var shapeSize: CGSize {
        isTray ? CGSize(width: model.trayWidth, height: model.trayHeight) : model.tabSize
    }

    private var notch: NotchShape {
        NotchShape(topRadius: isTray ? 12 : 6, bottomRadius: isTray ? 24 : 8)
    }

    var body: some View {
        ZStack(alignment: .top) {
            if model.phase != .hidden {
                surface
                    .frame(width: shapeSize.width, height: shapeSize.height)
                    // Content is laid out at its final size and revealed as the shape grows. Only the
                    // content is masked, so the glass keeps its edge light and shadow.
                    .overlay(alignment: .top) {
                        content.mask(alignment: .top) {
                            notch.frame(width: shapeSize.width, height: shapeSize.height)
                        }
                    }
                    .onDrop(of: ShelfIngest.acceptedTypes, isTargeted: $model.dropTargeted) { providers in
                        // On the Terminal tab a drop types the paths in; elsewhere it goes on the shelf.
                        showsTerminal ? controller.dropIntoTerminal(providers) : controller.ingest(providers)
                    }
                    .offset(x: model.offsetX)
                    .transition(.opacity)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .environment(\.colorScheme, .dark)
    }

    /// Dark Liquid Glass, or black where the tab blends into a hardware notch (or glass is not available).
    @ViewBuilder
    private var surface: some View {
        if model.usesGlass {
            Color.clear.glassSurface(in: notch)
        } else {
            notch.fill(Color.black)
        }
    }

    /// Tab and tray content overlap while one gives way to the other, so neither pushes the other aside.
    private var content: some View {
        ZStack(alignment: .top) {
            if model.phase == .tray {
                trayContent
                    .transition(.asymmetric(insertion: .opacity.animation(Motion.fadeIn),
                                            removal: .opacity.animation(Motion.fadeOut)))
            } else if model.phase == .tab && model.showsCount {
                tabContent
                    .transition(.opacity.animation(Motion.quick))
            }
        }
    }

    // MARK: - Tab

    private var tabContent: some View {
        HStack(spacing: 5) {
            Image(systemName: "tray.full.fill").font(.system(size: 10, weight: .semibold))
            Text("\(store.items.count)")
                .font(.system(size: 11, weight: .semibold))
                .monospacedDigit()
        }
        .foregroundStyle(Color.white.opacity(0.85))
        .frame(width: model.tabSize.width, height: model.tabSize.height)
    }

    // MARK: - Tray

    private var showsTerminal: Bool { model.mode == .terminal && model.terminalEnabled }
    private var showsClipboard: Bool { model.mode == .clipboard && model.clipboardEnabled }

    private var trayContent: some View {
        VStack(spacing: 0) {
            header
                .frame(height: model.tabSize.height)
                .padding(.top, model.headerInset)
            // One tab's content at a time, stacked on top of each other while they crossfade.
            ZStack(alignment: .top) {
                if showsTerminal {
                    // The dark panel grows with the tray; the live terminal joins it at the end.
                    terminalArea
                        .transition(Self.tabTransition)
                } else if showsClipboard {
                    clipboardArea
                        .padding(.top, 8)
                        .transition(Self.tabTransition)
                } else {
                    itemArea
                        .padding(.top, 8)
                        .transition(Self.tabTransition)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        }
        .padding(.horizontal, 28)
        .frame(width: model.trayWidth, height: model.trayHeight, alignment: .top)
    }

    /// Computed, not stored, so it follows Reduce Motion (a plain fade, no scaling).
    private static var tabTransition: AnyTransition {
        AnyTransition.asymmetric(
            insertion: Motion.transition(.opacity.combined(with: .scale(scale: 0.97, anchor: .top)))
                .animation(Motion.fadeIn),
            removal: .opacity.animation(Motion.fadeOut)
        )
    }

    private var terminalArea: some View {
        VStack(spacing: 6) {
            bookmarksBar
            ZStack {
                if model.terminalReady {
                    ShelfTerminalHost(terminal: controller.terminal)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .padding(8)
            .background(
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .fill(Color(white: 0.07))
            )
        }
        .padding(.top, 6)
        .padding(.bottom, 22)
    }

    /// Saved folders: click one and the shell goes there. The + saves the folder the shell is in now.
    private var bookmarksBar: some View {
        HStack(spacing: 6) {
            Button { controller.bookmarkCurrentDirectory() } label: {
                Image(systemName: "bookmark")
                    .font(.system(size: 11, weight: .medium))
                    .frame(width: 24, height: 22)
                    .background(Capsule().fill(Color.white.opacity(0.1)))
                    .contentShape(Capsule())
            }
            .buttonStyle(.plain)
            .help("Save the terminal's current folder")
            .accessibilityLabel("Save the current folder")

            if model.terminalBookmarks.isEmpty {
                Text("Save folders here to jump to them with one click")
                    .font(.system(size: 11))
                    .foregroundStyle(Color.white.opacity(0.4))
                Spacer(minLength: 0)
            } else {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 6) {
                        ForEach(model.terminalBookmarks) { bookmark in
                            bookmarkChip(bookmark)
                        }
                    }
                }
            }
        }
        .foregroundStyle(Color.white.opacity(0.9))
        .frame(height: ShelfLayout.terminalBarHeight - 8)
    }

    private func bookmarkChip(_ bookmark: TerminalBookmark) -> some View {
        Button { controller.openBookmark(bookmark) } label: {
            HStack(spacing: 4) {
                Image(systemName: "folder.fill").font(.system(size: 10))
                    .foregroundStyle(Color.white.opacity(0.55))
                Text(bookmark.name).font(.system(size: 11, weight: .medium)).lineLimit(1)
            }
            .padding(.horizontal, 9)
            .frame(height: 22)
            .background(Capsule().fill(Color.white.opacity(0.1)))
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .help((bookmark.path as NSString).abbreviatingWithTildeInPath)
        .contextMenu {
            Button("Show in Finder") { controller.revealBookmark(bookmark) }
            Button("Remove", role: .destructive) { controller.removeBookmark(bookmark) }
        }
    }

    /// The header shares the top row with the notch, so it is split: tabs on the left, buttons on the
    /// right, and nothing in the middle where the notch (or the tab on other displays) sits.
    private var header: some View {
        HStack(spacing: 4) {
            if model.terminalEnabled || model.clipboardEnabled {
                modeButton("tray.full", help: "Files", mode: .files)
                if model.clipboardEnabled { modeButton("doc.on.clipboard", help: "Clipboard", mode: .clipboard) }
                if model.terminalEnabled { modeButton("terminal", help: "Terminal", mode: .terminal) }
            } else {
                Text("Shelf").font(.system(size: 12, weight: .semibold))
            }
            Spacer(minLength: model.tabSize.width + 8)
            // One slot whose button changes with the tab; the buttons crossfade in place.
            ZStack {
                if showsTerminal {
                    headerButton("arrow.clockwise", help: "Restart the terminal") { controller.restartTerminal() }
                        .transition(.opacity)
                } else if showsClipboard {
                    headerButton("trash", help: "Clear the clipboard history") { clipboard.clear() }
                        .disabled(clipboard.entries.isEmpty)
                        .transition(.opacity)
                } else {
                    headerButton("trash", help: "Clear the shelf") { controller.clearAll() }
                        .disabled(store.items.isEmpty)
                        .transition(.opacity)
                }
            }
            .frame(width: 22, height: 22)
            headerButton("gearshape", help: "Shelf settings") { controller.openSettings() }
            headerButton("xmark", help: "Close") { controller.close() }
        }
        .foregroundStyle(Color.white.opacity(0.9))
    }

    private func modeButton(_ symbol: String, help: String, mode: ShelfModel.Mode) -> some View {
        let selected = model.mode == mode
        return Button { controller.setMode(mode) } label: {
            Image(systemName: symbol)
                .font(.system(size: 11, weight: selected ? .semibold : .regular))
                .foregroundStyle(Color.white.opacity(selected ? 1 : 0.5))
                .frame(width: 28, height: 22)
                .background {
                    // One pill that slides from tab to tab.
                    if selected {
                        Capsule()
                            .fill(Color.white.opacity(0.16))
                            .matchedGeometryEffect(id: "selectedTab", in: tabIndicator)
                    }
                }
                .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .help(help)
        .accessibilityLabel(help)
        .accessibilityAddTraits(selected ? .isSelected : [])
    }

    private func headerButton(_ symbol: String, help: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: 11, weight: .medium))
                .frame(width: 22, height: 22)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help(help)
        .accessibilityLabel(help)
    }

    /// How an item arrives on or leaves the shelf (or the clipboard list).
    /// Computed, not stored, so it follows Reduce Motion (a plain fade, no scaling).
    private static var itemTransition: AnyTransition {
        AnyTransition.asymmetric(
            insertion: Motion.transition(.scale(scale: 0.6).combined(with: .opacity)),
            removal: Motion.transition(.scale(scale: 0.8).combined(with: .opacity))
        )
    }

    private var clipboardArea: some View {
        ZStack {
            if clipboard.entries.isEmpty {
                VStack(spacing: 6) {
                    Image(systemName: "doc.on.clipboard").font(.system(size: 22))
                    Text("What you copy shows up here").font(.system(size: 12))
                }
                .foregroundStyle(Color.white.opacity(0.6))
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .transition(.opacity)
            } else {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(alignment: .top, spacing: 10) {
                        ForEach(clipboard.entries) { entry in
                            ClipboardEntryView(entry: entry, clipboard: clipboard, controller: controller)
                                .transition(Self.itemTransition)
                        }
                    }
                    .padding(.horizontal, 4)
                    .padding(.vertical, 4)
                    .animation(Motion.resize, value: clipboard.entries.map(\.id))
                }
                .transition(.opacity)
            }
        }
        .animation(Motion.quick, value: clipboard.entries.isEmpty)
        .frame(height: 100)
        .background(
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .fill(Color.white.opacity(0.05))
        )
    }

    // MARK: Selection box

    private static let stripSpace = "shelfItemStrip"

    private var selectionBoxGesture: some Gesture {
        DragGesture(minimumDistance: 3, coordinateSpace: .named(Self.stripSpace))
            .onChanged { value in
                if selectionBox == nil { selectionBoxBase = controller.selectionBoxBase }
                let box = CGRect(x: min(value.startLocation.x, value.location.x),
                                 y: min(value.startLocation.y, value.location.y),
                                 width: abs(value.location.x - value.startLocation.x),
                                 height: abs(value.location.y - value.startLocation.y))
                selectionBox = box
                let hit = Set(itemFrames.filter { $0.value.intersects(box) }.map(\.key))
                controller.selectInBox(hit, base: selectionBoxBase)
            }
            .onEnded { _ in selectionBox = nil }
    }

    @ViewBuilder
    private var selectionBoxView: some View {
        if let box = selectionBox {
            RoundedRectangle(cornerRadius: 3, style: .continuous)
                .fill(Brand.accent.opacity(0.18))
                .overlay(RoundedRectangle(cornerRadius: 3, style: .continuous)
                    .strokeBorder(Brand.accent.opacity(0.8), lineWidth: 1))
                .frame(width: box.width, height: box.height)
                .offset(x: box.minX, y: box.minY)
                .allowsHitTesting(false)
        }
    }

    private var itemArea: some View {
        ZStack {
            if store.items.isEmpty {
                VStack(spacing: 6) {
                    Image(systemName: "square.and.arrow.down").font(.system(size: 22))
                    Text("Drop files, links, text or images here").font(.system(size: 12))
                }
                .foregroundStyle(Color.white.opacity(0.6))
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .transition(.opacity)
            } else {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(alignment: .top, spacing: 10) {
                        ForEach(store.items) { item in
                            ShelfItemView(item: item, store: store, controller: controller,
                                          isSelected: model.selection.contains(item.id))
                                .background(GeometryReader { proxy in
                                    Color.clear.preference(key: ShelfItemFramesKey.self,
                                                           value: [item.id: proxy.frame(in: .named(Self.stripSpace))])
                                })
                                .transition(Self.itemTransition)
                        }
                    }
                    .padding(.horizontal, 4)
                    .padding(.vertical, 4)
                    // As wide as the tray, so empty space next to the items can be clicked.
                    .frame(minWidth: max(0, model.trayWidth - 64), alignment: .leading)
                    // Behind the items: a click on empty space clears the selection, a drag from empty
                    // space draws a selection box (⌘ or Shift adds to the selection), and a click or
                    // drag on an item still reaches the item.
                    .background(
                        Color.white.opacity(0.001)
                            .onTapGesture { controller.clearSelection() }
                            .gesture(selectionBoxGesture)
                    )
                    .overlay(alignment: .topLeading) { selectionBoxView }
                    .coordinateSpace(name: Self.stripSpace)
                    .onPreferenceChange(ShelfItemFramesKey.self) { itemFrames = $0 }
                    .animation(Motion.resize, value: store.items.map(\.id))
                }
                .transition(.opacity)
            }
        }
        .animation(Motion.quick, value: store.items.isEmpty)
        .frame(height: 100)
        .background(
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .fill(Color.white.opacity(model.dropTargeted ? 0.12 : 0.05))
        )
        .overlay(
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .strokeBorder(Color.white.opacity(model.dropTargeted ? 0.6 : 0),
                              style: StrokeStyle(lineWidth: 1.5, dash: [5, 4]))
        )
        // Something dragged over the tray: the drop area lights up and leans in a little.
        .scaleEffect(Motion.scale(model.dropTargeted ? 1.015 : 1))
        .animation(Motion.quick, value: model.dropTargeted)
    }
}

/// One item in the tray: a thumbnail and a name. Drag it out into any app; double-click to open it.
struct ShelfItemView: View {

    let item: ShelfItem
    @ObservedObject var store: ShelfStore
    let controller: ShelfController
    var isSelected: Bool = false

    @State private var thumbnail: NSImage?
    @State private var resolved = ShelfStore.Resolved(url: nil, isMissing: false)

    private var symbolName: String {
        switch item.kind {
        case .file: return "doc"
        case .folder: return "folder"
        case .url: return "link"
        case .text: return "text.alignleft"
        case .image: return "photo"
        }
    }

    var body: some View {
        VStack(spacing: 4) {
            ZStack(alignment: .bottomTrailing) {
                thumbnailView
                if resolved.isMissing {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .font(.system(size: 12))
                        .foregroundStyle(Color.yellow)
                        .padding(2)
                }
            }
            .frame(width: 56, height: 56)

            Text(item.title)
                .font(.system(size: 10.5))
                .lineLimit(2)
                .multilineTextAlignment(.center)
                .foregroundStyle(Color.white.opacity(0.85))
                .frame(width: 74)
        }
        .frame(width: 76)
        .padding(.vertical, 3)
        .background(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .fill(Color.white.opacity(isSelected ? 0.14 : 0))
        )
        .overlay(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .strokeBorder(Brand.accent.opacity(isSelected ? 0.9 : 0), lineWidth: 1.5)
        )
        .opacity(resolved.isMissing ? 0.45 : 1)
        .contentShape(Rectangle())
        .onTapGesture(count: 2) { controller.open(item) }
        // Selecting doesn't wait to see whether a double-click follows.
        .simultaneousGesture(TapGesture().onEnded { controller.click(item) })
        .onDrag { controller.dragProvider(for: item) }
        // Part of a selection of several: a drag takes them all (an AppKit session, started by the controller).
        .simultaneousGesture(DragGesture(minimumDistance: 0)
            .onChanged { _ in controller.multiDragPress(item) }
            .onEnded { _ in controller.multiDragRelease() })
        .contextMenu {
            let urls = controller.convertibleURLs(around: item)
            let targets = ConvertTarget.targets(for: urls)
            let actions = FileAction.actions(for: urls)
            if !targets.isEmpty {
                Menu("Convert") {
                    ForEach(targets) { target in
                        Button(target.label) { controller.convert(.convert(target), around: item) }
                    }
                }
            }
            if !actions.isEmpty {
                Menu("Actions") {
                    ForEach(actions) { action in
                        Button { controller.convert(.action(action), around: item) } label: {
                            Label(Self.menuTitle(action), systemImage: action.symbol)
                        }
                    }
                }
            }
            if !targets.isEmpty || !actions.isEmpty { Divider() }
            Button("Open") { controller.open(item) }
            if item.kind == .file || item.kind == .folder || item.kind == .image {
                Button("Quick Look") { controller.quickLook(item) }
                Button("Show in Finder") { controller.reveal(item) }
            }
            Button("Copy") { controller.copy(item) }
            Button("Share…") { controller.share(item) }
            Divider()
            Button(isSelected && controller.selectionCount > 1 ? "Remove \(controller.selectionCount) Items" : "Remove from Shelf",
                   role: .destructive) { controller.remove(around: item) }
        }
        .help(helpText)
        .task(id: item.id) { await load() }
    }

    /// The ring's short names, spelled out for a menu.
    private static func menuTitle(_ action: FileAction) -> String {
        switch action {
        case .metadata: return "Remove Metadata"
        case .background: return "Add Background"
        case .merge: return "Merge into PDF"
        default: return action.label
        }
    }

    @ViewBuilder
    private var thumbnailView: some View {
        if let thumbnail {
            Image(nsImage: thumbnail)
                .resizable()
                .scaledToFit()
                .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
        } else {
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .fill(Color.white.opacity(0.1))
                .overlay {
                    if item.kind == .text {
                        Text(item.text ?? "")
                            .font(.system(size: 6.5))
                            .lineLimit(7)
                            .padding(5)
                            .foregroundStyle(Color.white.opacity(0.8))
                            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                    } else {
                        Image(systemName: symbolName)
                            .font(.system(size: 22))
                            .foregroundStyle(Color.white.opacity(0.7))
                    }
                }
        }
    }

    private var helpText: String {
        switch item.kind {
        case .file, .folder:
            return resolved.isMissing ? "\(item.title) can no longer be found" : (resolved.url?.path ?? item.title)
        case .url: return item.urlString ?? item.title
        case .text: return String((item.text ?? "").prefix(300))
        case .image: return item.title
        }
    }

    private func load() async {
        let now = store.resolve(item.id)
        resolved = now
        guard !now.isMissing else {
            thumbnail = nil
            return
        }
        thumbnail = await ShelfThumbnails.shared.image(for: item, resolved: now.url, side: 56)
    }
}

/// Shows the shelf's one terminal view. The view (and its shell) belongs to `ShelfTerminal`, so it
/// outlives SwiftUI taking it off screen when you switch tabs or close the tray.
struct ShelfTerminalHost: NSViewRepresentable {
    let terminal: ShelfTerminal

    func makeNSView(context: Context) -> LocalProcessTerminalView {
        terminal.view
    }

    func updateNSView(_ view: LocalProcessTerminalView, context: Context) {}
}

/// One entry in the Clipboard tab. Click to copy it again, drag it into any app, or right-click.
struct ClipboardEntryView: View {

    let entry: ClipboardEntry
    let clipboard: ClipboardHistory
    let controller: ShelfController

    private var symbolName: String {
        switch entry.kind {
        case .text: return "text.alignleft"
        case .url: return "link"
        case .files: return entry.fileURLs.count > 1 ? "doc.on.doc" : "doc"
        case .image: return "photo"
        }
    }

    var body: some View {
        VStack(spacing: 4) {
            preview.frame(width: 56, height: 56)
            Text(entry.title)
                .font(.system(size: 10.5))
                .lineLimit(2)
                .multilineTextAlignment(.center)
                .foregroundStyle(Color.white.opacity(0.85))
                .frame(width: 74)
        }
        .frame(width: 76)
        .contentShape(Rectangle())
        .onTapGesture { controller.copyFromHistory(entry) }
        .onDrag { clipboard.dragProvider(for: entry) }
        .contextMenu {
            Button("Copy") { controller.copyFromHistory(entry) }
            Button("Add to Shelf") { controller.addToShelf(entry) }
            if let image = entry.image {
                Button("Copy Text") { TextGrabber.copyText(from: image) }
            }
            Divider()
            Button("Remove", role: .destructive) { clipboard.remove(entry.id) }
        }
        .help(helpText)
    }

    @ViewBuilder
    private var preview: some View {
        if let image = entry.preview {
            Image(nsImage: image)
                .resizable()
                .scaledToFit()
                .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
        } else {
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .fill(Color.white.opacity(0.1))
                .overlay {
                    if entry.kind == .text {
                        Text(entry.text ?? "")
                            .font(.system(size: 6.5))
                            .lineLimit(7)
                            .padding(5)
                            .foregroundStyle(Color.white.opacity(0.8))
                            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                    } else {
                        Image(systemName: symbolName)
                            .font(.system(size: 22))
                            .foregroundStyle(Color.white.opacity(0.7))
                    }
                }
        }
    }

    private var helpText: String {
        switch entry.kind {
        case .text: return String((entry.text ?? "").prefix(300))
        case .url: return entry.url?.absoluteString ?? ""
        case .files: return entry.fileURLs.map(\.path).joined(separator: "\n")
        case .image: return "Image · click to copy"
        }
    }
}

/// Where each shelf item sits, gathered for the selection box.
private struct ShelfItemFramesKey: PreferenceKey {
    static let defaultValue: [UUID: CGRect] = [:]
    static func reduce(value: inout [UUID: CGRect], nextValue: () -> [UUID: CGRect]) {
        value.merge(nextValue()) { _, new in new }
    }
}

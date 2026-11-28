import AppKit
import QuartzCore

/// The window overview: one full-screen panel per display, each showing that display's strip seen from
/// further away (the same windows, in order, at their real relative sizes and positions). Dragging a
/// window off its display and dropping it on another display's row moves it there. Pure presentation;
/// `StripController` decides what selecting, reordering or moving does.
final class OverviewController {

    /// One window. Frames are in AX space (top-left origin). "Strip" frames are on the unscrolled strip
    /// and relative to the display's visible area; "live" and "revealed" ones are global.
    struct Item {
        let key: String
        let title: String
        /// The owning app's name, which the type-to-filter also searches.
        let appName: String
        let icon: NSImage?
        /// The window's frame on the unscrolled strip.
        var stripFrame: CGRect
        /// The window's slot on the unscrolled strip (the window sits inside it).
        var slotFrame: CGRect
        /// Where the window is on screen right now (off the display when scrolled out of view).
        var liveFrame: CGRect
        /// Where it will be once it is selected and the strip has scrolled to it.
        var revealedFrame: CGRect
    }

    /// One display's strip.
    struct Display {
        let id: String
        let screen: NSScreen
        var items: [Item]
        var selected: Int
        /// The display's visible area, global AX space.
        let viewport: CGRect
        /// How far the strip is scrolled right now.
        let stripOffset: CGFloat
        /// Space between the display edge and the first slot, and between slots.
        let edgeInset: CGFloat
        let slotGap: CGFloat
        /// Whether selecting a window centres it (`StripConfig.centerFocused`).
        let centerFocused: Bool
        /// How long the strip's own glide takes (`StripController.animationDuration`). The cards fly for
        /// the same time, so a selected card arrives together with its real window.
        let glideDuration: TimeInterval
    }

    /// How the overview leaves.
    enum Exit {
        /// Everything dissolves.
        case fade
        /// The cards fly back over their real windows.
        case dismiss
        /// This window's card flies to where it will be; the rest dissolve.
        case select(String)
    }

    /// The user picked a window (click, Return, Space, a digit).
    var onSelect: ((String) -> Void)?
    /// The order on one display changed: display id, and the keys in the new strip order.
    var onReorder: ((String, [String]) -> Void)?
    /// A window was dropped on another display: key, that display's id, and the position in its strip.
    /// Returns whether the move happened.
    var onMove: ((String, String, Int) -> Bool)?
    /// The overview went away (for any reason).
    var onClose: (() -> Void)?
    /// The user asked to close a window (the card's × button or ⌘W). The controller closes the real
    /// window; its card has already left the row.
    var onCloseWindow: ((String) -> Void)?
    /// Whether a window is still open. Asked shortly after `onCloseWindow`: a window that refused to
    /// close (an app asking to save, say) gets its card back.
    var isWindowOpen: ((String) -> Bool)?

    private var panels: [String: OverviewPanel] = [:]
    private var views: [String: OverviewView] = [:]
    private var screens: [String: NSScreen] = [:]
    private var viewports: [String: CGRect] = [:]
    private var itemsByDisplay: [String: [Item]] = [:]
    private var thumbnails: [String: NSImage] = [:]
    /// A copy of the dragged card that follows the pointer across displays.
    private var ghost: NSPanel?
    /// Counts openings, so a late check never touches a newer overview.
    private var session = 0

    var isOpen: Bool { !panels.isEmpty }

    func show(displays: [Display], keyDisplayID: String?, thumbnails: [String: NSImage]) {
        close(animated: false)
        guard displays.contains(where: { !$0.items.isEmpty }) else { return }
        session += 1
        self.thumbnails = thumbnails
        let multiple = displays.count > 1

        for display in displays {
            let id = display.id
            let screen = display.screen
            let panel = OverviewPanel(contentRect: screen.frame, styleMask: [.borderless, .nonactivatingPanel],
                                      backing: .buffered, defer: false)
            panel.level = .popUpMenu
            panel.isOpaque = false
            panel.backgroundColor = .clear
            panel.hasShadow = false
            panel.hidesOnDeactivate = false
            panel.acceptsMouseMovedEvents = true
            panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary]
            panel.setFrame(screen.frame, display: false)

            // The panel's top-left corner in global AX space.
            let axOrigin = ScreenHelper.quartzToAX(rect: screen.frame).origin
            let view = OverviewView(frame: CGRect(origin: .zero, size: screen.frame.size),
                                    display: display, axOrigin: axOrigin, scale: screen.backingScaleFactor,
                                    screen: screen)
            for (key, image) in thumbnails { view.setThumbnail(image, for: key) }
            view.onSelect = { [weak self] key in
                // The strip starts moving underneath while the card flies to where the window will be.
                self?.onSelect?(key)
                self?.close(exit: .select(key))
            }
            view.onReorder = { [weak self] keys in
                guard let self else { return }
                let byKey = Dictionary((self.itemsByDisplay[id] ?? []).map { ($0.key, $0) }, uniquingKeysWith: { a, _ in a })
                self.itemsByDisplay[id] = keys.compactMap { byKey[$0] }
                self.onReorder?(id, keys)
            }
            view.onDismiss = { [weak self] in self?.close(exit: .dismiss) }
            view.onCloseCard = { [weak self] key in self?.closeCard(display: id, key: key) }
            if multiple {
                view.onDragOutside = { [weak self] key, point in self?.dragOutside(from: id, key: key, at: point) }
                view.onDragReturned = { [weak self] in self?.cancelGhost() }
                view.onDropOutside = { [weak self] key, point in self?.dropOutside(from: id, key: key, at: point) }
            }

            panel.contentView = view
            panel.alphaValue = 0
            panels[id] = panel
            views[id] = view
            screens[id] = screen
            viewports[id] = display.viewport
            itemsByDisplay[id] = display.items
        }

        // The display the user is working on gets the keyboard; the others just show.
        let keyID = keyDisplayID.flatMap { panels[$0] != nil ? $0 : nil } ?? displays.first?.id
        for (id, panel) in panels where id != keyID { panel.orderFront(nil) }
        if let keyID, let panel = panels[keyID], let view = views[keyID] {
            panel.makeKeyAndOrderFront(nil)
            panel.makeFirstResponder(view)
        }
        // The backdrop fades in while every card flies from its real window to its place in the row.
        for (_, panel) in panels {
            NSAnimationContext.runAnimationGroup { context in
                context.duration = Motion.reduceMotion ? 0.12 : 0.2
                context.timingFunction = Motion.easeOutCurve
                panel.animator().alphaValue = 1
            }
        }
        for (_, view) in views { view.playEntrance(flyIn: true) }
    }

    func setThumbnail(_ image: NSImage, for key: String) {
        thumbnails[key] = image
        for (_, view) in views { view.setThumbnail(image, for: key) }
    }

    /// Trackpad or mouse swipes move along the row on the display under the pointer.
    func swipeMoved(dx: Double) { viewUnderPointer()?.swipeMoved(dx: dx) }
    func swipeEnded(velocity: Double) { viewUnderPointer()?.swipeEnded(velocity: velocity) }

    private func viewUnderPointer() -> OverviewView? {
        displayID(at: NSEvent.mouseLocation).flatMap { views[$0] } ?? views.values.first
    }

    /// Closes every panel. With `animated` false they vanish at once; otherwise they leave as `exit` says
    /// (Reduce Motion makes every exit a plain fade). `onClose` is called straight away, not when the
    /// animation ends.
    func close(animated: Bool = true, exit: Exit = .fade) {
        guard !panels.isEmpty else { return }
        cancelGhost()
        let closing = panels
        let closingViews = views
        panels = [:]
        views = [:]
        screens = [:]
        viewports = [:]
        itemsByDisplay = [:]
        thumbnails = [:]
        for (id, panel) in closing {
            let finish = {
                panel.orderOut(nil)
                panel.contentView = nil
            }
            guard animated, let view = closingViews[id] else {
                finish()
                continue
            }
            panel.ignoresMouseEvents = true
            let flight = view.playExit(exit)
            let fadeOut = {
                NSAnimationContext.runAnimationGroup({ context in
                    context.duration = 0.16
                    context.timingFunction = Motion.easeInCurve
                    panel.animator().alphaValue = 0
                }, completionHandler: finish)
            }
            if flight > 0 {
                DispatchQueue.main.asyncAfter(deadline: .now() + flight, execute: fadeOut)
            } else {
                fadeOut()
            }
        }
        onClose?()
    }

    // MARK: - Closing a window

    /// The card leaves the row at once and the real window is asked to close. If it is still open after a
    /// moment (an app asking to save, a window that cannot be closed), the card comes back.
    private func closeCard(display id: String, key: String) {
        guard var items = itemsByDisplay[id], let index = items.firstIndex(where: { $0.key == key }) else { return }
        let item = items.remove(at: index)
        itemsByDisplay[id] = items
        views[id]?.removeCard(key)
        onCloseWindow?(key)

        let current = session
        if itemsByDisplay.values.allSatisfy({ $0.isEmpty }) {
            // That was the last window anywhere: nothing left to show.
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) { [weak self] in
                guard let self, self.session == current, self.isOpen,
                      self.itemsByDisplay.values.allSatisfy({ $0.isEmpty }) else { return }
                self.close(exit: .fade)
            }
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) { [weak self] in
            guard let self, self.session == current, self.isOpen, let view = self.views[id],
                  self.isWindowOpen?(key) == true else { return }
            var restored = self.itemsByDisplay[id] ?? []
            guard !restored.contains(where: { $0.key == key }) else { return }
            let at = min(index, restored.count)
            restored.insert(item, at: at)
            self.itemsByDisplay[id] = restored
            view.reload(items: restored, selected: at)
        }
    }

    // MARK: - Dragging a window to another display

    /// Which display the pointer is over. `point` is in global (Cocoa) screen coordinates.
    private func displayID(at point: CGPoint) -> String? {
        screens.first { $0.value.frame.contains(point) }?.key
    }

    /// The window is being dragged outside its own display: a copy follows the pointer, and the display
    /// under it lights up as the place to drop.
    private func dragOutside(from id: String, key: String, at point: CGPoint) {
        showGhost(for: key, at: point)
        let target = displayID(at: point)
        for (otherID, view) in views { view.setDropHighlight(otherID == target && otherID != id) }
    }

    private func cancelGhost() {
        ghost?.orderOut(nil)
        ghost = nil
        for (_, view) in views { view.setDropHighlight(false) }
    }

    private func showGhost(for key: String, at point: CGPoint) {
        if ghost == nil {
            let size = views.values.lazy.compactMap { $0.cardSize(for: key) }.first ?? CGSize(width: 240, height: 160)
            let panel = NSPanel(contentRect: CGRect(origin: .zero, size: size), styleMask: [.borderless, .nonactivatingPanel],
                                backing: .buffered, defer: false)
            panel.level = NSWindow.Level(rawValue: NSWindow.Level.popUpMenu.rawValue + 1)
            panel.isOpaque = false
            panel.backgroundColor = .clear
            panel.hasShadow = true
            panel.ignoresMouseEvents = true
            panel.hidesOnDeactivate = false
            panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary]
            let icon = itemsByDisplay.values.flatMap { $0 }.first { $0.key == key }?.icon
            let imageView = NSImageView(frame: CGRect(origin: .zero, size: size))
            imageView.image = thumbnails[key] ?? icon
            imageView.imageScaling = .scaleProportionallyUpOrDown
            imageView.wantsLayer = true
            imageView.layer?.cornerRadius = 8
            imageView.layer?.masksToBounds = true
            imageView.layer?.backgroundColor = NSColor(white: 0.16, alpha: 1).cgColor
            panel.contentView = imageView
            panel.orderFrontRegardless()
            ghost = panel
        }
        guard let ghost else { return }
        ghost.setFrameOrigin(CGPoint(x: point.x - ghost.frame.width / 2, y: point.y - ghost.frame.height / 2))
    }

    /// The button came up with the window outside its own display: move it to the display it was dropped on.
    private func dropOutside(from id: String, key: String, at point: CGPoint) {
        cancelGhost()
        guard let target = displayID(at: point), target != id,
              let screen = screens[target], let targetView = views[target],
              let fromViewport = viewports[id], let toViewport = viewports[target],
              var source = itemsByDisplay[id], let original = source.first(where: { $0.key == key }),
              // To the panel's own top-left coordinates.
              case let local = CGPoint(x: point.x - screen.frame.minX, y: screen.frame.maxY - point.y),
              case let index = targetView.insertionIndex(at: local),
              onMove?(key, target, index) == true
        else {
            views[id]?.restoreCards()
            return
        }
        // The two displays can differ in size, so the window's frame is scaled to the new display.
        let sx = toViewport.width / max(1, fromViewport.width)
        let sy = toViewport.height / max(1, fromViewport.height)
        func scaled(_ rect: CGRect) -> CGRect {
            CGRect(x: rect.minX * sx, y: rect.minY * sy, width: rect.width * sx, height: rect.height * sy)
        }
        var item = original
        item.stripFrame = scaled(original.stripFrame)
        item.slotFrame = scaled(original.slotFrame)

        var destination = itemsByDisplay[target] ?? []
        source.removeAll { $0.key == key }
        destination.insert(item, at: min(max(index, 0), destination.count))
        itemsByDisplay[id] = source
        itemsByDisplay[target] = destination
        views[id]?.reload(items: source, selected: 0)
        targetView.reload(items: destination, selected: min(max(index, 0), max(destination.count - 1, 0)))
    }
}

// MARK: - Panel

private final class OverviewPanel: NSPanel {
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }
}

// MARK: - Cards

/// One window's card: its picture (or app icon until the picture arrives), a selection border, an app
/// badge, and a caption underneath. Built at its final size in the row.
private final class CardLayer: CALayer {

    static let radius: CGFloat = 6

    let picture = CALayer()
    let iconLayer = CALayer()
    let border = CALayer()
    let badge = CALayer()
    let caption = CATextLayer()
    private let badgeFits: Bool

    /// The parts that fade in and out separately from the picture.
    var overlays: [CALayer] { [caption, badge] }

    init(size: CGSize, title: String, icon: NSImage?, scale: CGFloat) {
        badgeFits = size.width >= 50 && size.height >= 40
        super.init()
        let radius = Self.radius
        let iconImage = icon?.cgImage(forProposedRect: nil, context: nil, hints: nil)

        bounds = CGRect(origin: .zero, size: size)
        cornerRadius = radius
        backgroundColor = NSColor(white: 0.16, alpha: 1).cgColor
        shadowColor = NSColor.black.cgColor
        shadowOpacity = 0.4
        shadowRadius = 10
        shadowOffset = CGSize(width: 0, height: -4)
        shadowPath = CGPath(roundedRect: bounds, cornerWidth: radius, cornerHeight: radius, transform: nil)
        contentsScale = scale

        picture.frame = bounds
        picture.cornerRadius = radius
        picture.masksToBounds = true
        picture.contentsGravity = .resizeAspectFill
        picture.contentsScale = scale
        addSublayer(picture)

        let side = min(96, min(size.width, size.height) * 0.6)
        iconLayer.frame = CGRect(x: (size.width - side) / 2, y: (size.height - side) / 2, width: side, height: side)
        iconLayer.contentsGravity = .resizeAspect
        iconLayer.contentsScale = scale
        iconLayer.contents = iconImage
        addSublayer(iconLayer)

        // Shown once the picture has arrived (until then the big icon stands in).
        badge.frame = CGRect(x: 6, y: 6, width: 20, height: 20)
        badge.contentsGravity = .resizeAspect
        badge.contentsScale = scale
        badge.contents = iconImage
        badge.isHidden = true
        addSublayer(badge)

        // A separate layer, so the picture stays masked to the card.
        border.frame = bounds
        border.cornerRadius = radius
        border.borderWidth = 3
        border.borderColor = NSColor.controlAccentColor.cgColor
        border.isHidden = true
        addSublayer(border)

        caption.string = title
        caption.fontSize = 12
        caption.alignmentMode = .center
        caption.truncationMode = .end
        caption.foregroundColor = NSColor.white.cgColor
        caption.contentsScale = scale
        caption.frame = CGRect(x: 0, y: -22, width: size.width, height: 18)
        caption.isHidden = size.width < 90
        addSublayer(caption)
    }

    override init(layer: Any) {
        badgeFits = false
        super.init(layer: layer)
    }
    required init?(coder: NSCoder) { fatalError("not used") }

    func setPicture(_ image: NSImage) {
        picture.contents = image.cgImage(forProposedRect: nil, context: nil, hints: nil)
        iconLayer.isHidden = true
        badge.isHidden = !badgeFits || badge.contents == nil
    }

    func setSelected(_ selected: Bool) {
        border.isHidden = !selected
    }
}

// MARK: - View

private final class OverviewView: NSView {

    var onSelect: ((String) -> Void)?
    var onReorder: (([String]) -> Void)?
    var onDismiss: (() -> Void)?
    /// The user asked to close this card's window (× button or ⌘W).
    var onCloseCard: ((String) -> Void)?
    /// A card is being dragged beyond this display (global screen point), back onto it, or dropped outside it.
    var onDragOutside: ((String, CGPoint) -> Void)?
    var onDragReturned: (() -> Void)?
    var onDropOutside: ((String, CGPoint) -> Void)?

    /// Keys 1 to 9 on the main row (virtual key codes) and the number they mean.
    private static let digitKeys: [UInt16: Int] = [18: 1, 19: 2, 20: 3, 21: 4, 23: 5, 22: 6, 26: 7, 28: 8, 25: 9]

    // What the display looks like (fixed while the overview is open).
    private let viewportSize: CGSize
    /// The visible area's top-left corner in panel space.
    private let viewportOrigin: CGPoint
    /// The panel's top-left corner in global AX space.
    private let axOrigin: CGPoint
    private let edgeInset: CGFloat
    private let slotGap: CGFloat
    private let centerFocused: Bool
    private var visibleOffset: CGFloat

    // The windows, in their current order.
    private var itemsByKey: [String: OverviewController.Item] = [:]
    private var keys: [String] = []
    /// Slots and frames as the strip had them; every new order is laid out from these.
    private var baseSlots: [String: CGRect] = [:]
    private var baseFrames: [String: CGRect] = [:]
    /// Slots and frames in the current order (strip space).
    private var placed: [String: OverviewLayout.Placed] = [:]
    private var stripWidth: CGFloat = 0
    /// The order or the displays' contents changed, so the items' live and revealed frames are out of date.
    private var layoutChanged = false

    private var selectedIndex = 0
    private var scale: CGFloat = 0.3
    private var rowOrigin: CGPoint = .zero
    /// How far the row is shifted left, in panel points (0 when it fits).
    private var pan: CGFloat = 0
    /// The pointer-like position along the row (in row space) that swipes and scrolling move.
    private var cursor: CGFloat = 0
    private var isClosing = false

    private var cards: [String: CardLayer] = [:]
    private var cardSizes: [String: CGSize] = [:]
    private var thumbnailImages: [String: NSImage] = [:]
    /// All cards live in their own view above the blur, so the blur can never cover them.
    private var ringLayer = CALayer()
    private let tint = CALayer()
    private let blur = NSVisualEffectView()
    /// The outline of what is on screen now.
    private let outline = CALayer()
    private let emptyNote = CATextLayer()
    private let dropHighlight = CALayer()
    /// Layer-only drawing costs no Accessibility calls, so it can follow a 120 Hz display.
    private let animator = StripAnimator(maxFrameRate: 120)
    /// How long the exit flights take: the strip's glide time.
    private let glideDuration: TimeInterval
    private let scaleFactor: CGFloat

    private var pressedKey: String?
    /// The dragged card is beyond this display's edge (its copy follows the pointer elsewhere).
    private var draggedOutside = false
    private var downPoint: CGPoint = .zero
    private var grabOffset: CGSize = .zero
    private var dragging = false
    private var snapWork: DispatchWorkItem?

    // Type to filter.
    private var query = ""
    private let filterPill = CALayer()
    private let filterText = CATextLayer()
    private var filterActive: Bool { !query.isEmpty }

    // The × button that shows on the card under the pointer.
    private static let closeSize: CGFloat = 18
    private let closeButton = CALayer()
    private var hoverPoint: CGPoint?
    /// The card the × button sits on right now (nil while it is hidden).
    private var closeKey: String?
    private var pressedClose: String?
    private var trackingArea: NSTrackingArea?

    // Panning the row while a card is dragged to an edge.
    private var edgeTicker: DisplayTicker?
    private var edgeVelocity: CGFloat = 0
    private var edgeLast: CFTimeInterval = 0
    private var lastDragPoint: CGPoint = .zero

    override var acceptsFirstResponder: Bool { true }

    /// All mouse input is handled here, not by the blur or the card container.
    override func hitTest(_ point: NSPoint) -> NSView? { self }

    init(frame: CGRect, display: OverviewController.Display, axOrigin: CGPoint, scale backing: CGFloat,
         screen: NSScreen) {
        viewportSize = display.viewport.size
        viewportOrigin = CGPoint(x: display.viewport.minX - axOrigin.x, y: display.viewport.minY - axOrigin.y)
        self.axOrigin = axOrigin
        edgeInset = display.edgeInset
        slotGap = display.slotGap
        centerFocused = display.centerFocused
        visibleOffset = display.stripOffset
        scaleFactor = backing
        glideDuration = display.glideDuration
        super.init(frame: frame)
        animator.screen = screen
        wantsLayer = true

        blur.frame = bounds
        blur.autoresizingMask = [.width, .height]
        blur.material = .hudWindow
        blur.blendingMode = .behindWindow
        blur.state = .active
        addSubview(blur, positioned: .below, relativeTo: nil)

        let ring = NSView(frame: bounds)
        ring.autoresizingMask = [.width, .height]
        ring.wantsLayer = true
        addSubview(ring, positioned: .above, relativeTo: blur)
        ringLayer = ring.layer ?? ringLayer

        tint.frame = ring.bounds
        tint.backgroundColor = NSColor(white: 0, alpha: 0.35).cgColor
        tint.zPosition = -1
        ringLayer.addSublayer(tint)

        outline.borderWidth = 2
        outline.borderColor = NSColor(white: 1, alpha: 0.35).cgColor
        outline.cornerRadius = 10
        outline.zPosition = 0
        ringLayer.addSublayer(outline)

        dropHighlight.frame = bounds.insetBy(dx: 14, dy: 14)
        dropHighlight.cornerRadius = 28
        dropHighlight.borderWidth = 3
        dropHighlight.borderColor = NSColor(white: 1, alpha: 0.55).cgColor
        dropHighlight.backgroundColor = NSColor(white: 1, alpha: 0.06).cgColor
        dropHighlight.opacity = 0
        dropHighlight.zPosition = 5000
        ringLayer.addSublayer(dropHighlight)

        emptyNote.string = "No windows here. Drag one in from another display."
        emptyNote.fontSize = 15
        emptyNote.alignmentMode = .center
        emptyNote.foregroundColor = NSColor(white: 1, alpha: 0.6).cgColor
        emptyNote.contentsScale = backing
        emptyNote.frame = CGRect(x: 0, y: bounds.height / 2 - 12, width: bounds.width, height: 24)
        ringLayer.addSublayer(emptyNote)

        filterPill.backgroundColor = NSColor(white: 0, alpha: 0.6).cgColor
        filterPill.borderWidth = 1
        filterPill.borderColor = NSColor(white: 1, alpha: 0.25).cgColor
        filterPill.cornerRadius = 14
        filterPill.zPosition = 6000
        filterPill.isHidden = true
        filterText.fontSize = 14
        filterText.alignmentMode = .center
        filterText.truncationMode = .end
        filterText.foregroundColor = NSColor.white.cgColor
        filterText.contentsScale = backing
        filterPill.addSublayer(filterText)
        ringLayer.addSublayer(filterPill)

        let side = Self.closeSize
        closeButton.bounds = CGRect(x: 0, y: 0, width: side, height: side)
        closeButton.cornerRadius = side / 2
        closeButton.backgroundColor = NSColor(white: 0, alpha: 0.7).cgColor
        closeButton.borderWidth = 1
        closeButton.borderColor = NSColor(white: 1, alpha: 0.5).cgColor
        closeButton.zPosition = 3000
        closeButton.opacity = 0
        // The glyph is a white fill masked by the symbol, rendered at twice the points for a sharp edge.
        let glyph = CALayer()
        glyph.frame = CGRect(x: 4, y: 4, width: side - 8, height: side - 8)
        glyph.backgroundColor = NSColor.white.cgColor
        let configuration = NSImage.SymbolConfiguration(pointSize: (side - 8) * backing, weight: .bold)
        if let symbol = NSImage(systemSymbolName: "xmark", accessibilityDescription: nil)?
            .withSymbolConfiguration(configuration),
           let cgSymbol = symbol.cgImage(forProposedRect: nil, context: nil, hints: nil) {
            let mask = CALayer()
            mask.frame = glyph.bounds
            mask.contents = cgSymbol
            mask.contentsGravity = .resizeAspect
            mask.contentsScale = backing
            glyph.mask = mask
        }
        closeButton.addSublayer(glyph)
        ringLayer.addSublayer(closeButton)

        setItems(display.items, selected: display.selected)
    }

    required init?(coder: NSCoder) { fatalError("not used") }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let trackingArea { removeTrackingArea(trackingArea) }
        let area = NSTrackingArea(rect: .zero,
                                  options: [.mouseMoved, .mouseEnteredAndExited, .activeAlways, .inVisibleRect],
                                  owner: self, userInfo: nil)
        addTrackingArea(area)
        trackingArea = area
    }

    // MARK: Items and geometry

    /// Takes a new list of windows: lays the row out, picks the scale and builds the cards.
    private func setItems(_ items: [OverviewController.Item], selected: Int) {
        itemsByKey = Dictionary(items.map { ($0.key, $0) }, uniquingKeysWith: { a, _ in a })
        keys = items.map(\.key)
        baseSlots = Dictionary(items.map { ($0.key, $0.slotFrame) }, uniquingKeysWith: { a, _ in a })
        baseFrames = Dictionary(items.map { ($0.key, $0.stripFrame) }, uniquingKeysWith: { a, _ in a })
        selectedIndex = min(max(selected, 0), max(keys.count - 1, 0))
        repack()

        scale = OverviewLayout.scale(stripWidth: stripWidth, viewportSize: viewportSize, panelSize: bounds.size)
        rowOrigin = OverviewLayout.rowOrigin(stripWidth: stripWidth, viewportSize: viewportSize, scale: scale,
                                             panelSize: bounds.size)
        visibleOffset = min(max(visibleOffset, 0), max(0, stripWidth - viewportSize.width))
        pan = 0
        pan = revealSelected()
        cursor = selectedMidX()
        makeCards()
    }

    /// Lays the slots out again for the current order.
    private func repack() {
        let row = OverviewLayout.relaid(slots: baseSlots, frames: baseFrames, order: keys, gap: slotGap,
                                        edgeInset: edgeInset, viewportWidth: viewportSize.width)
        placed = row.placed
        stripWidth = row.stripWidth
    }

    private func makeCards() {
        for key in keys {
            guard let item = itemsByKey[key], let frame = placed[key]?.frame else { continue }
            let size = CGSize(width: max(8, frame.width * scale), height: max(8, frame.height * scale))
            let card = CardLayer(size: size, title: item.title, icon: item.icon, scale: scaleFactor)
            if let image = thumbnailImages[key] { card.setPicture(image) }
            ringLayer.addSublayer(card)
            cards[key] = card
            cardSizes[key] = size
        }
        emptyNote.isHidden = !keys.isEmpty
        outline.isHidden = keys.isEmpty
        layoutAll(animated: false)
    }

    /// Replaces the row's windows (after one moved to or from another display).
    func reload(items: [OverviewController.Item], selected: Int) {
        animator.cancel()
        stopEdgePan()
        snapWork?.cancel()
        for (_, card) in cards { card.removeFromSuperlayer() }
        cards.removeAll()
        cardSizes.removeAll()
        layoutChanged = true
        setItems(items, selected: selected)
        playEntrance(flyIn: false)
    }

    /// Size of a card on this display, for the copy that follows the pointer.
    func cardSize(for key: String) -> CGSize? { cardSizes[key] }

    /// Where a window dropped at `point` (panel top-left coordinates) would sit in the strip.
    func insertionIndex(at point: CGPoint) -> Int {
        guard !keys.isEmpty else { return 0 }
        return OverviewLayout.insertionIndex(x: point.x - rowOrigin.x + pan, cardMidXs: midXs())
    }

    /// Lights up this display as the place a dragged window would land.
    func setDropHighlight(_ on: Bool) {
        dropHighlight.opacity = on ? 1 : 0
    }

    /// The drag went nowhere: the hidden card comes back to its place.
    func restoreCards() {
        draggedOutside = false
        layoutAll(animated: true)
    }

    func setThumbnail(_ image: NSImage, for key: String) {
        thumbnailImages[key] = image
        cards[key]?.setPicture(image)
    }

    /// A card's rectangle in panel space (top-left origin).
    private func rect(for key: String) -> CGRect {
        guard let frame = placed[key]?.frame else { return .zero }
        return OverviewLayout.cardRect(stripFrame: frame, scale: scale, pan: pan, rowOrigin: rowOrigin)
    }

    /// The cards' middles along the row (row space: panel x without the pan and row origin), in order.
    private func midXs() -> [CGFloat] {
        keys.map { (placed[$0]?.frame.midX ?? 0) * scale }
    }

    private func selectedMidX() -> CGFloat {
        let mids = midXs()
        return mids.indices.contains(selectedIndex) ? mids[selectedIndex] : 0
    }

    /// The pan that keeps the selected card between the margins, moving as little as possible.
    private func revealSelected() -> CGFloat {
        guard keys.indices.contains(selectedIndex), let frame = placed[keys[selectedIndex]]?.frame else {
            return OverviewLayout.clampPan(pan, stripWidth: stripWidth, scale: scale, panelWidth: bounds.width)
        }
        return OverviewLayout.pan(toReveal: frame, current: pan, stripWidth: stripWidth, scale: scale,
                                  panelWidth: bounds.width)
    }

    /// Where a window really is now, in panel space. After a reorder or move the items' own frames are
    /// out of date, so it is worked out from the new layout and the strip's current scroll.
    private func liveRect(for key: String) -> CGRect? {
        guard let item = itemsByKey[key] else { return nil }
        if !layoutChanged { return item.liveFrame.offsetBy(dx: -axOrigin.x, dy: -axOrigin.y) }
        guard let frame = placed[key]?.frame else { return nil }
        return frame.offsetBy(dx: viewportOrigin.x - visibleOffset, dy: viewportOrigin.y)
    }

    /// Where the window will be once selected, in panel space.
    private func revealedRect(for key: String) -> CGRect? {
        guard let item = itemsByKey[key] else { return nil }
        if !layoutChanged { return item.revealedFrame.offsetBy(dx: -axOrigin.x, dy: -axOrigin.y) }
        guard let p = placed[key] else { return nil }
        let offset = OverviewLayout.revealOffset(slot: p.slot, current: visibleOffset, viewportWidth: viewportSize.width,
                                                 edgeInset: edgeInset, stripWidth: stripWidth, center: centerFocused)
        return p.frame.offsetBy(dx: viewportOrigin.x - offset, dy: viewportOrigin.y)
    }

    // MARK: Layout

    private func toLayer(_ point: CGPoint) -> CGPoint {
        CGPoint(x: point.x, y: bounds.height - point.y)
    }

    /// Puts every card (except `excluding`, which the pointer is holding) and the viewport outline where
    /// the current order, pan and selection say.
    private func layoutAll(animated: Bool, excluding: String? = nil) {
        guard !isClosing else { return }
        CATransaction.begin()
        CATransaction.setDisableActions(!animated)
        if animated {
            CATransaction.setAnimationDuration(Motion.reduceMotion ? 0.12 : 0.32)
            CATransaction.setAnimationTimingFunction(Motion.easeOutCurve)
        }
        for (index, key) in keys.enumerated() where key != excluding {
            guard let card = cards[key] else { continue }
            let r = rect(for: key)
            card.position = toLayer(CGPoint(x: r.midX, y: r.midY))
            card.transform = CATransform3DIdentity
            card.opacity = matches(key) ? 1 : Self.dimmedOpacity
            card.zPosition = index == selectedIndex ? 100 : 1
            card.setSelected(index == selectedIndex)
        }
        let v = OverviewLayout.viewportRect(offset: visibleOffset, viewportSize: viewportSize, scale: scale,
                                            pan: pan, rowOrigin: rowOrigin)
        outline.frame = CGRect(x: v.minX, y: bounds.height - v.maxY, width: v.width, height: v.height)
        placeCloseButton()
        CATransaction.commit()
    }

    // MARK: Filter

    /// Cards that do not match the typed filter are drawn at this opacity.
    private static let dimmedOpacity: Float = 0.25

    private func matches(_ key: String) -> Bool {
        guard filterActive, let item = itemsByKey[key] else { return true }
        return OverviewLayout.matches(query: query, title: item.title, appName: item.appName)
    }

    /// Whether each card (in row order) passes the filter.
    private func matchFlags() -> [Bool] { keys.map { matches($0) } }

    /// The query changed: update the label, dim the others and jump to the first match.
    private func queryChanged() {
        updateFilterLabel()
        if filterActive, let first = matchFlags().firstIndex(of: true) {
            selectCard(first)
        } else {
            layoutAll(animated: true)
        }
    }

    private func updateFilterLabel() {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        defer { CATransaction.commit() }
        guard filterActive else {
            filterPill.isHidden = true
            return
        }
        let text = matchFlags().contains(true) ? "Filter: \(query)" : "Filter: \(query)  (no match)"
        let measured = (text as NSString).size(withAttributes: [.font: NSFont.systemFont(ofSize: 14, weight: .medium)])
        let height: CGFloat = 28
        let width = min(ceil(measured.width) + 40, max(140, bounds.width - 96))
        filterPill.frame = CGRect(x: (bounds.width - width) / 2, y: bounds.height - 36 - height,
                                  width: width, height: height)
        filterText.string = text
        filterText.frame = CGRect(x: 14, y: (height - 18) / 2, width: width - 28, height: 18)
        filterPill.isHidden = false
    }

    private func appendToQuery(_ text: String) {
        query += text
        queryChanged()
    }

    private func deleteFromQuery() {
        guard filterActive else { return }
        query.removeLast()
        queryChanged()
    }

    // MARK: Close button and removing a card

    /// Puts the × on the card under the pointer (hidden while dragging or closing). Call inside a transaction.
    private func placeCloseButton() {
        var target: String?
        if !dragging, !isClosing, let point = hoverPoint, let hovered = self.key(at: point) {
            let r = rect(for: hovered)
            if r.width >= 44, r.height >= 36 { target = hovered }
        }
        closeKey = target
        guard let target else {
            closeButton.opacity = 0
            return
        }
        let r = rect(for: target)
        let inset = 5 + Self.closeSize / 2
        closeButton.position = toLayer(CGPoint(x: r.minX + inset, y: r.minY + inset))
        closeButton.opacity = 1
    }

    /// The card whose × button is under `point` (panel top-left coordinates).
    private func closeHit(_ point: CGPoint) -> String? {
        guard let target = closeKey, closeButton.opacity > 0 else { return nil }
        let r = rect(for: target)
        let inset = 5 + Self.closeSize / 2
        let centre = CGPoint(x: r.minX + inset, y: r.minY + inset)
        return hypot(point.x - centre.x, point.y - centre.y) <= Self.closeSize / 2 + 3 ? target : nil
    }

    private func refreshCloseButton() {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        placeCloseButton()
        CATransaction.commit()
    }

    /// The selected window's card leaves (⌘W).
    private func closeSelected() {
        guard keys.indices.contains(selectedIndex) else { return }
        onCloseCard?(keys[selectedIndex])
    }

    /// Takes a card out of the row: it fades and shrinks away, the others close the gap.
    func removeCard(_ key: String) {
        guard let index = keys.firstIndex(of: key) else { return }
        stopEdgePan()
        animator.cancel()
        snapWork?.cancel()
        if let card = cards.removeValue(forKey: key) {
            CATransaction.begin()
            CATransaction.setAnimationDuration(Motion.reduceMotion ? 0.12 : 0.22)
            CATransaction.setAnimationTimingFunction(Motion.easeInCurve)
            CATransaction.setCompletionBlock { card.removeFromSuperlayer() }
            card.opacity = 0
            if !Motion.reduceMotion { card.transform = CATransform3DMakeScale(0.8, 0.8, 1) }
            CATransaction.commit()
        }
        cardSizes[key] = nil
        itemsByKey[key] = nil
        baseSlots[key] = nil
        baseFrames[key] = nil
        keys.remove(at: index)
        if pressedKey == key { pressedKey = nil }

        // The selection stays on the same window, or moves to the one that took the place of a closed one.
        if index < selectedIndex {
            selectedIndex -= 1
        } else if index == selectedIndex {
            let candidate = min(index, max(keys.count - 1, 0))
            let flags = matchFlags()
            if flags.indices.contains(candidate), !flags[candidate] {
                selectedIndex = OverviewLayout.nextMatch(from: candidate, step: 1, flags: flags)
                    ?? OverviewLayout.nextMatch(from: candidate, step: -1, flags: flags) ?? candidate
            } else {
                selectedIndex = candidate
            }
        }
        layoutChanged = true
        repack()
        rowOrigin = OverviewLayout.rowOrigin(stripWidth: stripWidth, viewportSize: viewportSize, scale: scale,
                                             panelSize: bounds.size)
        pan = revealSelected()
        cursor = selectedMidX()
        emptyNote.isHidden = !keys.isEmpty
        outline.isHidden = keys.isEmpty
        updateFilterLabel()
        layoutAll(animated: true)
    }

    /// The topmost card under a point (panel top-left coordinates); the selected one wins an overlap.
    private func key(at point: CGPoint) -> String? {
        var hit: String?
        for (index, key) in keys.enumerated() where rect(for: key).contains(point) {
            if index == selectedIndex { return key }
            hit = key
        }
        return hit
    }

    private func mousePoint(_ event: NSEvent) -> CGPoint {
        let p = convert(event.locationInWindow, from: nil)
        return CGPoint(x: p.x, y: bounds.height - p.y)
    }

    // MARK: Entrance and exit

    private func spring(_ keyPath: String, from: Any, to: Any) -> CASpringAnimation {
        Motion.layerSpring(keyPath: keyPath, from: from, to: to)
    }

    /// A critically damped flight that takes `duration`, the same curve as `SpringCurve(duration:)`, so a
    /// card and the real window it flies to move in step.
    private func flightSpring(_ keyPath: String, from: Any, to: Any, duration: TimeInterval) -> CASpringAnimation {
        let omega = SpringCurve.settle / duration
        return Motion.layerSpring(keyPath: keyPath, from: from, to: to,
                                  response: 2 * Double.pi / omega, damping: 1, duration: duration)
    }

    /// A fade-in that waits a moment (used for the parts that should not be seen while a card is still scaling).
    private func delayedFadeIn(_ layer: CALayer, delay: TimeInterval) {
        let fade = CABasicAnimation(keyPath: "opacity")
        fade.fromValue = 0
        fade.toValue = 1
        fade.duration = 0.2
        fade.beginTime = CACurrentMediaTime() + delay
        fade.fillMode = .backwards
        fade.timingFunction = Motion.easeOutCurve
        layer.add(fade, forKey: "fadeIn")
    }

    /// With `flyIn`, every card starts exactly over its real window and springs to its place in the row
    /// (the card is built at its row size, so it starts scaled up). Otherwise the cards just fade in.
    /// The viewport outline, captions and badges fade in.
    func playEntrance(flyIn: Bool) {
        guard !Motion.reduceMotion else { return }
        delayedFadeIn(outline, delay: 0.1)
        for key in keys {
            guard let card = cards[key] else { continue }
            card.overlays.forEach { delayedFadeIn($0, delay: 0.15) }
            if flyIn, let live = liveRect(for: key), card.bounds.width > 0 {
                let from = Double(live.width / card.bounds.width)
                card.add(spring("transform.scale", from: from, to: 1.0), forKey: "enterScale")
                card.add(spring("position", from: NSValue(point: toLayer(CGPoint(x: live.midX, y: live.midY))),
                                to: NSValue(point: card.position)), forKey: "enterPosition")
            } else {
                delayedFadeIn(card, delay: 0)
            }
        }
    }

    /// Fades a layer to `value`, from wherever it is on screen now.
    private func fade(_ layer: CALayer, to value: Float, duration: TimeInterval) {
        let animation = CABasicAnimation(keyPath: "opacity")
        animation.fromValue = layer.presentation()?.opacity ?? layer.opacity
        animation.toValue = value
        animation.duration = duration
        animation.timingFunction = Motion.easeInCurve
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        layer.opacity = value
        CATransaction.commit()
        layer.add(animation, forKey: "fadeOut")
    }

    /// Flies a card, from where it is now, to cover `rect` (panel space) at full size in `duration`.
    private func fly(_ card: CardLayer, to rect: CGRect, duration: TimeInterval) {
        let target = toLayer(CGPoint(x: rect.midX, y: rect.midY))
        let targetScale = rect.width / max(1, card.bounds.width)
        let fromPosition = card.presentation()?.position ?? card.position
        let fromScale = (card.presentation()?.value(forKeyPath: "transform.scale") as? NSNumber)?.doubleValue ?? 1
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        card.zPosition = 2000
        card.position = target
        card.transform = CATransform3DMakeScale(targetScale, targetScale, 1)
        CATransaction.commit()
        card.add(flightSpring("position", from: NSValue(point: fromPosition), to: NSValue(point: target),
                        duration: duration), forKey: "exitPosition")
        card.add(flightSpring("transform.scale", from: fromScale, to: Double(targetScale), duration: duration),
                 forKey: "exitScale")
    }

    /// Starts the exit and returns how long the cards take, the strip's glide time (0 when there is
    /// nothing to wait for, as with Reduce Motion or a plain fade: the controller then fades the whole panel).
    func playExit(_ exit: OverviewController.Exit) -> TimeInterval {
        isClosing = true
        animator.cancel()
        stopEdgePan()
        closeButton.opacity = 0
        filterPill.isHidden = true
        snapWork?.cancel()
        if case .fade = exit { return 0 }
        guard !Motion.reduceMotion, glideDuration > 0.01 else { return 0 }

        let flight = glideDuration
        NSAnimationContext.runAnimationGroup { context in
            context.duration = flight
            context.timingFunction = Motion.easeInCurve
            self.blur.animator().alphaValue = 0
        }
        fade(tint, to: 0, duration: flight)
        fade(outline, to: 0, duration: flight * 0.6)
        emptyNote.isHidden = true

        var chosen: String?
        if case .select(let key) = exit { chosen = key }
        for (key, card) in cards {
            card.overlays.forEach { fade($0, to: 0, duration: flight * 0.5) }
            if case .select = exit {
                if key == chosen, let target = revealedRect(for: key) {
                    fly(card, to: target, duration: flight)
                } else {
                    fade(card, to: 0, duration: flight * 0.6)
                }
            } else if let live = liveRect(for: key) {
                fly(card, to: live, duration: flight)
            } else {
                fade(card, to: 0, duration: flight * 0.6)
            }
        }
        return flight
    }

    // MARK: Moving along the row

    /// Makes the card at `index` the selected one, brings it into view and moves the cursor to it.
    private func selectCard(_ index: Int) {
        guard !keys.isEmpty else { return }
        animator.cancel()
        selectedIndex = min(max(index, 0), keys.count - 1)
        cursor = selectedMidX()
        pan = revealSelected()
        layoutAll(animated: true)
    }

    /// Selects the card nearest the cursor and pans to keep it in view.
    private func followCursor() {
        cursor = min(max(cursor, 0), stripWidth * scale)
        selectedIndex = OverviewLayout.nearest(toX: cursor, cardMidXs: midXs())
        pan = revealSelected()
        layoutAll(animated: false)
    }

    /// Glides the pan to `target`. `velocity` (panel points per second) is how fast the row was already
    /// moving, such as at the end of a swipe; a glide that interrupts another keeps that one's speed by itself.
    private func animatePan(to target: CGFloat, velocity: CGFloat? = nil) {
        let from = pan
        let span = target - from
        guard abs(span) > 0.5 else {
            animator.cancel()
            pan = target
            layoutAll(animated: false)
            return
        }
        animator.animate(duration: 0.45, distance: Double(span), initialVelocity: velocity.map { Double($0 / span) },
                         frame: { [weak self] progress in
            guard let self else { return }
            self.pan = from + span * CGFloat(progress)
            self.layoutAll(animated: false)
        }, completion: { [weak self] in
            self?.pan = target
            self?.layoutAll(animated: false)
        })
    }

    func swipeMoved(dx: Double) {
        guard !isClosing, !keys.isEmpty else { return }
        animator.cancel()
        snapWork?.cancel()
        cursor -= CGFloat(dx) * (bounds.width - 2 * OverviewLayout.margin)
        followCursor()
    }

    func swipeEnded(velocity: Double) {
        guard !isClosing, !keys.isEmpty else { return }
        // The row keeps moving at the speed the fingers left it, and settles on the nearest window.
        let travel = bounds.width - 2 * OverviewLayout.margin
        let projected = cursor - CGFloat(velocity) * 0.15 * travel
        selectedIndex = OverviewLayout.nearest(toX: projected, cardMidXs: midXs())
        cursor = selectedMidX()
        animatePan(to: revealSelected(), velocity: -CGFloat(velocity) * travel)
    }

    /// Moves the selected window `delta` places along the strip.
    private func moveSelected(by delta: Int) {
        guard keys.indices.contains(selectedIndex) else { return }
        let target = selectedIndex + delta
        guard keys.indices.contains(target) else { return }
        animator.cancel()
        keys = OverviewLayout.moved(keys, key: keys[selectedIndex], to: target)
        selectedIndex = target
        layoutChanged = true
        repack()
        cursor = selectedMidX()
        pan = revealSelected()
        layoutAll(animated: true)
        onReorder?(keys)
    }

    private func chooseSelected() {
        guard keys.indices.contains(selectedIndex), matches(keys[selectedIndex]) else { return }
        onSelect?(keys[selectedIndex])
    }

    /// ← / →: the next card that passes the filter (every card when there is none).
    private func stepSelection(_ step: Int) {
        guard let next = OverviewLayout.nextMatch(from: selectedIndex, step: step, flags: matchFlags()) else { return }
        selectCard(next)
    }

    // MARK: Mouse

    override func mouseDown(with event: NSEvent) {
        guard !isClosing else { return }
        animator.cancel()
        snapWork?.cancel()
        downPoint = mousePoint(event)
        hoverPoint = downPoint
        dragging = false
        if let target = closeHit(downPoint) {
            // On the × button: nothing is selected or dragged, and the window closes on release.
            pressedClose = target
            pressedKey = nil
            return
        }
        pressedClose = nil
        pressedKey = key(at: downPoint)
    }

    override func mouseMoved(with event: NSEvent) {
        guard !isClosing else { return }
        hoverPoint = mousePoint(event)
        refreshCloseButton()
    }

    override func mouseEntered(with event: NSEvent) {
        mouseMoved(with: event)
    }

    override func mouseExited(with event: NSEvent) {
        hoverPoint = nil
        refreshCloseButton()
    }

    override func mouseDragged(with event: NSEvent) {
        guard !isClosing, let pressed = pressedKey, let card = cards[pressed],
              let index = keys.firstIndex(of: pressed) else { return }
        let point = mousePoint(event)
        lastDragPoint = point
        hoverPoint = point

        if !dragging {
            guard hypot(point.x - downPoint.x, point.y - downPoint.y) > 6 else { return }
            dragging = true
            let r = rect(for: pressed)
            grabOffset = CGSize(width: r.midX - downPoint.x, height: r.midY - downPoint.y)
            selectedIndex = index
            cursor = selectedMidX()
            layoutAll(animated: false, excluding: pressed)
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            card.zPosition = 1000
            card.opacity = 1
            card.setSelected(true)
            card.transform = CATransform3DMakeScale(1.04, 1.04, 1)
            CATransaction.commit()
        }

        // Beyond this display's edge (with another display showing): a copy follows the pointer there.
        let inside = point.x >= 0 && point.x <= bounds.width && point.y >= 0 && point.y <= bounds.height
        if !inside, onDragOutside != nil {
            if !draggedOutside {
                draggedOutside = true
                CATransaction.begin()
                CATransaction.setAnimationDuration(0.12)
                card.opacity = 0
                CATransaction.commit()
            }
            stopEdgePan()
            onDragOutside?(pressed, NSEvent.mouseLocation)
            return
        }
        if draggedOutside {
            draggedOutside = false
            card.opacity = 1
            onDragReturned?()
        }

        CATransaction.begin()
        CATransaction.setDisableActions(true)
        card.position = toLayer(CGPoint(x: point.x + grabOffset.width, y: point.y + grabOffset.height))
        CATransaction.commit()

        reorderDragged(pressed, at: point, animated: true)
        updateEdgePan(at: point)
    }

    /// The others make room: the dragged card takes the place after as many of them as are left of `point`.
    private func reorderDragged(_ pressed: String, at point: CGPoint, animated: Bool) {
        guard let index = keys.firstIndex(of: pressed) else { return }
        let others = keys.filter { $0 != pressed }
        let mids = others.map { (placed[$0]?.frame.midX ?? 0) * scale }
        let target = OverviewLayout.insertionIndex(x: point.x - rowOrigin.x + pan, cardMidXs: mids)
        guard target != index else { return }
        keys = OverviewLayout.moved(keys, key: pressed, to: target)
        selectedIndex = target
        layoutChanged = true
        repack()
        layoutAll(animated: animated, excluding: pressed)
    }

    // MARK: Edge auto-pan

    /// Starts or stops panning the row according to how deep into an edge zone the pointer is.
    private func updateEdgePan(at point: CGPoint) {
        let canPan = OverviewLayout.maxPan(stripWidth: stripWidth, scale: scale, panelWidth: bounds.width) > 0
        edgeVelocity = canPan ? OverviewLayout.autoPanVelocity(x: point.x, panelWidth: bounds.width) : 0
        if edgeVelocity == 0 {
            stopEdgePan()
        } else if edgeTicker == nil {
            edgeLast = CACurrentMediaTime()
            let ticker = DisplayTicker(screen: animator.screen, maxFrameRate: 120) { [weak self] in
                self?.edgePanTick()
            }
            edgeTicker = ticker
            ticker.start()
        }
    }

    private func stopEdgePan() {
        edgeTicker?.stop()
        edgeTicker = nil
        edgeVelocity = 0
    }

    private func edgePanTick() {
        let now = CACurrentMediaTime()
        let dt = min(max(now - edgeLast, 0), 0.05)
        edgeLast = now
        guard dragging, !draggedOutside, !isClosing, let pressed = pressedKey, edgeVelocity != 0 else {
            stopEdgePan()
            return
        }
        let next = OverviewLayout.clampPan(pan + edgeVelocity * CGFloat(dt), stripWidth: stripWidth, scale: scale,
                                           panelWidth: bounds.width)
        guard abs(next - pan) > 0.001 else { return }
        pan = next
        let before = keys
        reorderDragged(pressed, at: lastDragPoint, animated: false)
        if keys == before { layoutAll(animated: false, excluding: pressed) }
    }

    override func mouseUp(with event: NSEvent) {
        stopEdgePan()
        if let target = pressedClose {
            pressedClose = nil
            hoverPoint = mousePoint(event)
            if !isClosing, closeHit(hoverPoint ?? .zero) == target { onCloseCard?(target) }
            return
        }
        let wasDragging = dragging
        let pressed = pressedKey
        pressedKey = nil
        dragging = false
        guard !isClosing else { return }
        hoverPoint = mousePoint(event)
        if wasDragging, draggedOutside, let pressed {
            draggedOutside = false
            onDropOutside?(pressed, NSEvent.mouseLocation)
            return
        }
        if wasDragging {
            cursor = selectedMidX()
            layoutAll(animated: true)
            onReorder?(keys)
        } else if let pressed {
            onSelect?(pressed)
        } else {
            onDismiss?()
        }
    }

    override func scrollWheel(with event: NSEvent) {
        guard !isClosing, !keys.isEmpty else { return }
        let horizontal = abs(event.scrollingDeltaX) > abs(event.scrollingDeltaY)
        let delta = CGFloat(horizontal ? event.scrollingDeltaX : event.scrollingDeltaY)
        animator.cancel()
        cursor -= delta * (event.hasPreciseScrollingDeltas ? 1.5 : 20)
        followCursor()

        // When the scrolling pauses the cursor settles on the selected card.
        snapWork?.cancel()
        let work = DispatchWorkItem { [weak self] in
            guard let self, !self.isClosing else { return }
            self.cursor = self.selectedMidX()
        }
        snapWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.14, execute: work)
    }

    // MARK: Keyboard

    /// ⌘W closes the selected window. Handled here as well as in `keyDown` so no menu item can take it first.
    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        guard !isClosing, event.type == .keyDown,
              event.modifierFlags.intersection(.deviceIndependentFlagsMask) == .command,
              event.charactersIgnoringModifiers?.lowercased() == "w" else { return false }
        closeSelected()
        return true
    }

    /// Characters that can go into the filter (digits stay selection keys).
    private static let filterPunctuation = Set(" .-_+&'".unicodeScalars)

    override func keyDown(with event: NSEvent) {
        guard !isClosing else { return }
        let command = event.modifierFlags.contains(.command)
        let typing = event.modifierFlags.intersection([.command, .control, .option]).isEmpty
        if command, event.charactersIgnoringModifiers?.lowercased() == "w" {
            closeSelected()
            return
        }
        switch event.keyCode {
        case 123: command ? moveSelected(by: -1) : stepSelection(-1)           // left
        case 124: command ? moveSelected(by: 1) : stepSelection(1)             // right
        case 36, 76: chooseSelected()                                          // return, enter
        case 49:                                                               // space
            if filterActive && typing { appendToQuery(" ") } else { chooseSelected() }
        case 51: deleteFromQuery()                                             // backspace
        case 53:                                                               // escape
            if filterActive {
                query = ""
                queryChanged()
            } else {
                onDismiss?()
            }
        default:
            if let number = Self.digitKeys[event.keyCode] {
                // The n-th card, or the n-th matching card while a filter is typed.
                let target = filterActive
                    ? OverviewLayout.nthMatch(number, flags: matchFlags())
                    : (keys.indices.contains(number - 1) ? number - 1 : nil)
                if let target { onSelect?(keys[target]) }
            } else if typing, let text = event.characters, text.unicodeScalars.count == 1,
                      let scalar = text.unicodeScalars.first,
                      CharacterSet.letters.contains(scalar) || Self.filterPunctuation.contains(scalar) {
                appendToQuery(text)
            }
        }
    }
}

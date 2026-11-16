import AppKit
import QuartzCore

/// The circular window overview: one full-screen panel per display, each showing that display's strip
/// windows on a rotating ring. Dragging a window off its ring and dropping it on another display's ring
/// moves it there. Pure presentation; `StripController` decides what selecting, reordering or moving does.
final class OverviewController {

    struct Item {
        let key: String
        let title: String
        /// Window width divided by height.
        let aspect: CGFloat
        let icon: NSImage?
    }

    /// One display's ring.
    struct Display {
        let id: String
        let screen: NSScreen
        var items: [Item]
        var selected: Int
    }

    /// The user picked a window (click, Return, Space).
    var onSelect: ((String) -> Void)?
    /// The order on one display changed: display id, and the keys in the new strip order.
    var onReorder: ((String, [String]) -> Void)?
    /// A window was dropped on another display: key, that display's id, and the position on its ring.
    /// Returns whether the move happened.
    var onMove: ((String, String, Int) -> Bool)?
    /// The overview went away (for any reason).
    var onClose: (() -> Void)?

    private var panels: [String: OverviewPanel] = [:]
    private var views: [String: OverviewView] = [:]
    private var screens: [String: NSScreen] = [:]
    private var itemsByDisplay: [String: [Item]] = [:]
    private var thumbnails: [String: NSImage] = [:]
    /// A copy of the dragged card that follows the pointer across displays.
    private var ghost: NSPanel?

    var isOpen: Bool { !panels.isEmpty }

    func show(displays: [Display], keyDisplayID: String?, thumbnails: [String: NSImage]) {
        close(animated: false)
        guard displays.contains(where: { !$0.items.isEmpty }) else { return }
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
            panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary]
            panel.setFrame(screen.frame, display: false)

            let view = OverviewView(frame: CGRect(origin: .zero, size: screen.frame.size),
                                    items: display.items, selected: display.selected,
                                    scale: screen.backingScaleFactor)
            for (key, image) in thumbnails { view.setThumbnail(image, for: key) }
            view.onSelect = { [weak self] key in
                self?.onSelect?(key)
                self?.close()
            }
            view.onReorder = { [weak self] keys in
                guard let self else { return }
                let byKey = Dictionary((self.itemsByDisplay[id] ?? []).map { ($0.key, $0) }, uniquingKeysWith: { a, _ in a })
                self.itemsByDisplay[id] = keys.compactMap { byKey[$0] }
                self.onReorder?(id, keys)
            }
            view.onDismiss = { [weak self] in self?.close() }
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
            itemsByDisplay[id] = display.items
        }

        // The display the user is working on gets the keyboard; the others just show.
        let keyID = keyDisplayID.flatMap { panels[$0] != nil ? $0 : nil } ?? displays.first?.id
        for (id, panel) in panels where id != keyID { panel.orderFront(nil) }
        if let keyID, let panel = panels[keyID], let view = views[keyID] {
            panel.makeKeyAndOrderFront(nil)
            panel.makeFirstResponder(view)
        }
        // The backdrop fades in while the ring springs up from slightly smaller.
        for (_, panel) in panels {
            NSAnimationContext.runAnimationGroup { context in
                context.duration = Motion.reduceMotion ? 0.12 : 0.2
                context.timingFunction = Motion.easeOutCurve
                panel.animator().alphaValue = 1
            }
        }
        for (_, view) in views { view.playEntrance() }
    }

    func setThumbnail(_ image: NSImage, for key: String) {
        thumbnails[key] = image
        for (_, view) in views { view.setThumbnail(image, for: key) }
    }

    /// Trackpad or mouse swipes turn the ring on the display under the pointer.
    func swipeMoved(dx: Double) { viewUnderPointer()?.swipeMoved(dx: dx) }
    func swipeEnded(velocity: Double) { viewUnderPointer()?.swipeEnded(velocity: velocity) }

    private func viewUnderPointer() -> OverviewView? {
        displayID(at: NSEvent.mouseLocation).flatMap { views[$0] } ?? views.values.first
    }

    func close(animated: Bool = true) {
        guard !panels.isEmpty else { return }
        cancelGhost()
        let closing = panels
        let closingViews = views
        panels = [:]
        views = [:]
        screens = [:]
        itemsByDisplay = [:]
        thumbnails = [:]
        for (id, panel) in closing {
            let finish = {
                panel.orderOut(nil)
                panel.contentView = nil
            }
            if animated {
                closingViews[id]?.playExit()
                NSAnimationContext.runAnimationGroup({ context in
                    context.duration = 0.16
                    context.timingFunction = Motion.easeInCurve
                    panel.animator().alphaValue = 0
                }, completionHandler: finish)
            } else {
                finish()
            }
        }
        onClose?()
    }

    // MARK: - Dragging a window to another display

    /// Which display's ring the pointer is over. `point` is in global (Cocoa) screen coordinates.
    private func displayID(at point: CGPoint) -> String? {
        screens.first { $0.value.frame.contains(point) }?.key
    }

    /// The window is being dragged outside its own display: a copy follows the pointer, and the ring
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
            imageView.layer?.cornerRadius = 12
            imageView.layer?.masksToBounds = true
            imageView.layer?.backgroundColor = NSColor(white: 0.16, alpha: 1).cgColor
            panel.contentView = imageView
            panel.orderFrontRegardless()
            ghost = panel
        }
        guard let ghost else { return }
        ghost.setFrameOrigin(CGPoint(x: point.x - ghost.frame.width / 2, y: point.y - ghost.frame.height / 2))
    }

    /// The button came up with the window outside its own display: move it to the ring it was dropped on.
    private func dropOutside(from id: String, key: String, at point: CGPoint) {
        cancelGhost()
        guard let target = displayID(at: point), target != id,
              let screen = screens[target], let targetView = views[target],
              var source = itemsByDisplay[id], let item = source.first(where: { $0.key == key }),
              // To the ring's own top-left coordinates.
              case let local = CGPoint(x: point.x - screen.frame.minX, y: screen.frame.maxY - point.y),
              case let index = targetView.insertionIndex(at: local),
              onMove?(key, target, index) == true
        else {
            views[id]?.restoreCards()
            return
        }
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

private final class CardLayer: CALayer {

    let picture = CALayer()
    let iconLayer = CALayer()
    let caption = CATextLayer()

    init(size: CGSize, title: String, icon: NSImage?, scale: CGFloat) {
        super.init()
        bounds = CGRect(origin: .zero, size: size)
        cornerRadius = 12
        backgroundColor = NSColor(white: 0.16, alpha: 1).cgColor
        shadowColor = NSColor.black.cgColor
        shadowOpacity = 0.45
        shadowRadius = 18
        shadowOffset = CGSize(width: 0, height: -8)
        contentsScale = scale

        picture.frame = bounds
        picture.cornerRadius = 12
        picture.masksToBounds = true
        picture.contentsGravity = .resizeAspectFill
        picture.contentsScale = scale
        addSublayer(picture)

        let side = min(96, min(size.width, size.height) * 0.6)
        iconLayer.frame = CGRect(x: (size.width - side) / 2, y: (size.height - side) / 2, width: side, height: side)
        iconLayer.contentsGravity = .resizeAspect
        iconLayer.contentsScale = scale
        iconLayer.contents = icon?.cgImage(forProposedRect: nil, context: nil, hints: nil)
        addSublayer(iconLayer)

        caption.string = title
        caption.fontSize = 13
        caption.alignmentMode = .center
        caption.truncationMode = .end
        caption.foregroundColor = NSColor.white.cgColor
        caption.contentsScale = scale
        caption.frame = CGRect(x: 0, y: -24, width: size.width, height: 20)
        addSublayer(caption)
    }

    override init(layer: Any) { super.init(layer: layer) }
    required init?(coder: NSCoder) { fatalError("not used") }

    func setPicture(_ image: NSImage) {
        picture.contents = image.cgImage(forProposedRect: nil, context: nil, hints: nil)
        iconLayer.isHidden = true
    }
}

// MARK: - View

private final class OverviewView: NSView {

    var onSelect: ((String) -> Void)?
    var onReorder: (([String]) -> Void)?
    var onDismiss: (() -> Void)?
    /// A card is being dragged beyond this display (global screen point), back onto it, or dropped outside it.
    var onDragOutside: ((String, CGPoint) -> Void)?
    var onDragReturned: (() -> Void)?
    var onDropOutside: ((String, CGPoint) -> Void)?

    private var keys: [String]
    private var rotation: Double
    private var cards: [String: CardLayer] = [:]
    /// All cards live in their own view above the blur, so the blur can never cover them.
    private var ringLayer = CALayer()
    /// A plain layer holding the cards, so the whole ring can zoom on open and close. (The ring view's
    /// own layer belongs to AppKit and must not be transformed.)
    private let stage = CALayer()
    private var cardSizes: [String: CGSize] = [:]
    private let animator = StripAnimator()

    private var pressedKey: String?
    /// The dragged card is beyond this display's edge (its copy follows the pointer elsewhere).
    private var draggedOutside = false
    private let scaleFactor: CGFloat
    private var thumbnailImages: [String: NSImage] = [:]
    private let emptyNote = CATextLayer()
    private let dropHighlight = CALayer()
    private var downPoint: CGPoint = .zero
    private var grabOffset: CGSize = .zero
    private var dragging = false
    private var snapWork: DispatchWorkItem?

    override var acceptsFirstResponder: Bool { true }

    /// All mouse input is handled here, not by the blur or the card container.
    override func hitTest(_ point: NSPoint) -> NSView? { self }

    init(frame: CGRect, items: [OverviewController.Item], selected: Int, scale: CGFloat) {
        keys = items.map(\.key)
        rotation = Double(min(max(selected, 0), max(items.count - 1, 0)))
        scaleFactor = scale
        super.init(frame: frame)
        wantsLayer = true
        layer?.backgroundColor = NSColor(white: 0, alpha: 0.35).cgColor

        let blur = NSVisualEffectView(frame: bounds)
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
        stage.frame = ring.bounds
        ringLayer.addSublayer(stage)

        dropHighlight.frame = bounds.insetBy(dx: 14, dy: 14)
        dropHighlight.cornerRadius = 28
        dropHighlight.borderWidth = 3
        dropHighlight.borderColor = NSColor(white: 1, alpha: 0.55).cgColor
        dropHighlight.backgroundColor = NSColor(white: 1, alpha: 0.06).cgColor
        dropHighlight.opacity = 0
        ringLayer.addSublayer(dropHighlight)

        emptyNote.string = "No windows here. Drag one in from another display."
        emptyNote.fontSize = 15
        emptyNote.alignmentMode = .center
        emptyNote.foregroundColor = NSColor(white: 1, alpha: 0.6).cgColor
        emptyNote.contentsScale = scale
        emptyNote.frame = CGRect(x: 0, y: bounds.height / 2 - 12, width: bounds.width, height: 24)
        ringLayer.addSublayer(emptyNote)

        makeCards(items)
    }

    /// Builds one card per item, sized for the ring they will share.
    private func makeCards(_ items: [OverviewController.Item]) {
        for item in items {
            let size = OverviewLayout.cardSize(aspect: item.aspect, count: items.count, in: bounds.size)
            let card = CardLayer(size: size, title: item.title, icon: item.icon, scale: scaleFactor)
            if let image = thumbnailImages[item.key] { card.setPicture(image) }
            stage.addSublayer(card)
            cards[item.key] = card
            cardSizes[item.key] = size
        }
        emptyNote.isHidden = !items.isEmpty
        layoutAll(animated: false)
    }

    /// Replaces the ring's windows (after one moved to or from another display).
    func reload(items: [OverviewController.Item], selected: Int) {
        animator.cancel()
        for (_, card) in cards { card.removeFromSuperlayer() }
        cards.removeAll()
        cardSizes.removeAll()
        keys = items.map(\.key)
        rotation = Double(min(max(selected, 0), max(items.count - 1, 0)))
        makeCards(items)
        playEntrance()
    }

    /// Size of a card on this ring, for the copy that follows the pointer.
    func cardSize(for key: String) -> CGSize? {
        guard let size = cardSizes[key], let index = keys.firstIndex(of: key) else { return nil }
        let scale = slot(at: index).scale
        return CGSize(width: size.width * scale, height: size.height * scale)
    }

    /// Where a window dropped at `point` (top-left coordinates) would sit on the ring.
    func insertionIndex(at point: CGPoint) -> Int {
        guard !keys.isEmpty else { return 0 }
        return OverviewLayout.nearestSlot(to: point, count: keys.count, rotation: rotation, in: bounds.size)
    }

    /// Lights up this ring as the place a dragged window would land.
    func setDropHighlight(_ on: Bool) {
        dropHighlight.opacity = on ? 1 : 0
    }

    /// The drag went nowhere: the hidden card comes back to its place.
    func restoreCards() {
        draggedOutside = false
        layoutAll(animated: true)
    }

    required init?(coder: NSCoder) { fatalError("not used") }

    func setThumbnail(_ image: NSImage, for key: String) {
        thumbnailImages[key] = image
        cards[key]?.setPicture(image)
    }

    // MARK: Entrance and exit

    /// The ring grows into place with a soft spring.
    func playEntrance() {
        guard !Motion.reduceMotion else { return }
        stage.add(Motion.layerSpring(keyPath: "transform.scale", from: 0.86, to: 1.0), forKey: "entrance")
        let fade = CABasicAnimation(keyPath: "opacity")
        fade.fromValue = 0
        fade.toValue = 1
        fade.duration = 0.2
        fade.timingFunction = Motion.easeOutCurve
        stage.add(fade, forKey: "entranceFade")
    }

    /// The ring sinks back a little as the overview fades away.
    func playExit() {
        guard !Motion.reduceMotion else { return }
        let shrink = CABasicAnimation(keyPath: "transform.scale")
        shrink.fromValue = 1.0
        shrink.toValue = 0.94
        shrink.duration = 0.16
        shrink.timingFunction = Motion.easeInCurve
        shrink.fillMode = .forwards
        shrink.isRemovedOnCompletion = false
        stage.add(shrink, forKey: "exit")
    }

    // MARK: Layout

    private func toLayer(_ point: CGPoint) -> CGPoint {
        CGPoint(x: point.x, y: bounds.height - point.y)
    }

    private func slot(at index: Int) -> OverviewLayout.Slot {
        OverviewLayout.slot(index: index, count: keys.count, rotation: rotation, in: bounds.size)
    }

    private func layoutAll(animated: Bool, excluding: String? = nil) {
        CATransaction.begin()
        CATransaction.setDisableActions(!animated)
        if animated {
            CATransaction.setAnimationDuration(Motion.reduceMotion ? 0.12 : 0.32)
            CATransaction.setAnimationTimingFunction(Motion.easeOutCurve)
        }
        for (index, key) in keys.enumerated() where key != excluding {
            guard let card = cards[key] else { continue }
            let s = slot(at: index)
            card.position = toLayer(s.center)
            card.transform = CATransform3DMakeScale(s.scale, s.scale, 1)
            card.zPosition = 1 + s.depth * 100
            card.opacity = Float(s.alpha)
        }
        CATransaction.commit()
    }

    private func key(at point: CGPoint) -> String? {
        var hit: (key: String, depth: CGFloat)?
        for (index, key) in keys.enumerated() {
            guard let size = cardSizes[key] else { continue }
            let s = slot(at: index)
            let rect = CGRect(x: s.center.x - size.width * s.scale / 2, y: s.center.y - size.height * s.scale / 2,
                              width: size.width * s.scale, height: size.height * s.scale)
            if rect.contains(point), hit == nil || s.depth > hit!.depth { hit = (key, s.depth) }
        }
        return hit?.key
    }

    private func mousePoint(_ event: NSEvent) -> CGPoint {
        let p = convert(event.locationInWindow, from: nil)
        return CGPoint(x: p.x, y: bounds.height - p.y)
    }

    // MARK: Rotation

    /// Turns the ring to `target`. `velocity` (ring slots per second) is how fast it was already turning,
    /// such as at the end of a swipe; a turn that interrupts another keeps that one's speed by itself.
    private func rotate(to target: Double, velocity: Double? = nil) {
        let from = rotation
        let span = target - from
        guard abs(span) > 0.001 else {
            animator.cancel()
            rotation = target
            layoutAll(animated: false)
            return
        }
        animator.animate(duration: 0.45, distance: span, initialVelocity: velocity.map { $0 / span },
                         frame: { [weak self] progress in
            guard let self else { return }
            self.rotation = from + (target - from) * Double(progress)
            self.layoutAll(animated: false)
        }, completion: { [weak self] in
            self?.rotation = target
            self?.layoutAll(animated: false)
        })
    }

    private func rotate(by delta: Int) {
        guard keys.count > 1 else { return }
        rotate(to: rotation.rounded() + Double(delta))
    }

    func swipeMoved(dx: Double) {
        animator.cancel()
        rotation -= dx * 3
        layoutAll(animated: false)
    }

    func swipeEnded(velocity: Double) {
        // The ring keeps turning at the speed the fingers left it, and settles on the nearest window.
        rotate(to: (rotation - velocity * 0.15 * 3).rounded(), velocity: -velocity * 3)
    }

    private func selectFront() {
        guard !keys.isEmpty else { return }
        onSelect?(keys[OverviewLayout.frontIndex(rotation: rotation, count: keys.count)])
    }

    private func moveFront(by delta: Int) {
        let front = OverviewLayout.frontIndex(rotation: rotation, count: keys.count)
        let target = front + delta
        guard keys.indices.contains(target) else { return }
        animator.cancel()
        keys = OverviewLayout.moved(keys, key: keys[front], to: target)
        rotation += Double(delta)
        layoutAll(animated: true)
        onReorder?(keys)
    }

    // MARK: Mouse

    override func mouseDown(with event: NSEvent) {
        animator.cancel()
        downPoint = mousePoint(event)
        pressedKey = key(at: downPoint)
        dragging = false
    }

    override func mouseDragged(with event: NSEvent) {
        guard let pressed = pressedKey, let card = cards[pressed],
              let index = keys.firstIndex(of: pressed) else { return }
        let point = mousePoint(event)

        if !dragging {
            guard hypot(point.x - downPoint.x, point.y - downPoint.y) > 6 else { return }
            dragging = true
            let center = slot(at: index).center
            grabOffset = CGSize(width: center.x - downPoint.x, height: center.y - downPoint.y)
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            card.zPosition = 1000
            card.opacity = 1
            card.transform = CATransform3DMakeScale(1.08, 1.08, 1)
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

        let target = OverviewLayout.nearestSlot(to: point, count: keys.count, rotation: rotation, in: bounds.size)
        if target != index {
            keys = OverviewLayout.moved(keys, key: pressed, to: target)
            layoutAll(animated: true, excluding: pressed)
        }
    }

    override func mouseUp(with event: NSEvent) {
        defer {
            pressedKey = nil
            dragging = false
        }
        if dragging, draggedOutside, let pressed = pressedKey {
            draggedOutside = false
            onDropOutside?(pressed, NSEvent.mouseLocation)
            return
        }
        if dragging {
            layoutAll(animated: true)
            onReorder?(keys)
        } else if let pressed = pressedKey {
            onSelect?(pressed)
        } else {
            onDismiss?()
        }
    }

    override func scrollWheel(with event: NSEvent) {
        let horizontal = abs(event.scrollingDeltaX) > abs(event.scrollingDeltaY)
        let delta = Double(horizontal ? event.scrollingDeltaX : event.scrollingDeltaY)
        animator.cancel()
        rotation -= delta / (event.hasPreciseScrollingDeltas ? 220 : 20)
        layoutAll(animated: false)

        snapWork?.cancel()
        let work = DispatchWorkItem { [weak self] in
            guard let self else { return }
            self.rotate(to: self.rotation.rounded())
        }
        snapWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.14, execute: work)
    }

    // MARK: Keyboard

    override func keyDown(with event: NSEvent) {
        let command = event.modifierFlags.contains(.command)
        switch event.keyCode {
        case 123: command ? moveFront(by: -1) : rotate(by: -1)   // left
        case 124: command ? moveFront(by: 1) : rotate(by: 1)     // right
        case 36, 76, 49: selectFront()                           // return, enter, space
        case 53: onDismiss?()                                    // escape
        default: break
        }
    }
}

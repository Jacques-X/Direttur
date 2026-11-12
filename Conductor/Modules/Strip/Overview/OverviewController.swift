import AppKit
import QuartzCore

/// The circular window overview: a full-screen panel that shows one display's strip windows on a
/// rotating ring. Pure presentation; `StripController` decides what selecting or reordering does.
final class OverviewController {

    struct Item {
        let key: String
        let title: String
        /// Window width divided by height.
        let aspect: CGFloat
        let icon: NSImage?
    }

    /// The user picked a window (click, Return, Space).
    var onSelect: ((String) -> Void)?
    /// The order changed; keys are in the new strip order.
    var onReorder: (([String]) -> Void)?
    /// The overview went away (for any reason).
    var onClose: (() -> Void)?

    private var panel: OverviewPanel?
    private var view: OverviewView?

    var isOpen: Bool { panel != nil }

    func show(on screen: NSScreen, items: [Item], selected: Int, thumbnails: [String: NSImage]) {
        close(animated: false)
        guard !items.isEmpty else { return }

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
                                items: items, selected: selected, scale: screen.backingScaleFactor)
        for (key, image) in thumbnails { view.setThumbnail(image, for: key) }
        view.onSelect = { [weak self] key in
            self?.onSelect?(key)
            self?.close()
        }
        view.onReorder = { [weak self] keys in self?.onReorder?(keys) }
        view.onDismiss = { [weak self] in self?.close() }

        panel.contentView = view
        panel.alphaValue = 0
        panel.makeKeyAndOrderFront(nil)
        panel.makeFirstResponder(view)
        // The backdrop fades in while the ring springs up from slightly smaller.
        NSAnimationContext.runAnimationGroup { context in
            context.duration = Motion.reduceMotion ? 0.12 : 0.2
            context.timingFunction = Motion.easeOutCurve
            panel.animator().alphaValue = 1
        }
        view.playEntrance()
        self.panel = panel
        self.view = view
    }

    func setThumbnail(_ image: NSImage, for key: String) {
        view?.setThumbnail(image, for: key)
    }

    func swipeMoved(dx: Double) { view?.swipeMoved(dx: dx) }
    func swipeEnded(velocity: Double) { view?.swipeEnded(velocity: velocity) }

    func close(animated: Bool = true) {
        guard let panel else { return }
        let view = self.view
        self.panel = nil
        self.view = nil
        let finish = {
            panel.orderOut(nil)
            panel.contentView = nil
        }
        if animated {
            view?.playExit()
            NSAnimationContext.runAnimationGroup({ context in
                context.duration = 0.16
                context.timingFunction = Motion.easeInCurve
                panel.animator().alphaValue = 0
            }, completionHandler: finish)
        } else {
            finish()
        }
        onClose?()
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

        for item in items {
            let size = OverviewLayout.cardSize(aspect: item.aspect, count: items.count, in: frame.size)
            let card = CardLayer(size: size, title: item.title, icon: item.icon, scale: scale)
            stage.addSublayer(card)
            cards[item.key] = card
            cardSizes[item.key] = size
        }
        layoutAll(animated: false)
    }

    required init?(coder: NSCoder) { fatalError("not used") }

    func setThumbnail(_ image: NSImage, for key: String) {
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

import CoreGraphics

/// One window on a strip. `key` is the stable window identifier from `WindowMover.windowIdentifier`.
struct StripItem: Codable, Equatable {
    var key: String
    var bundleId: String
    var title: String
    /// Fraction of the usable screen width (see `StripLayout`).
    var widthFraction: Double
    /// When true the window gets a slot as wide as the whole screen. The window itself can be
    /// narrower (resize it freely); it sits where you put it in its own screen-wide slot.
    var ownScreen: Bool = false
    /// Where the window sits in the free space of its slot: 0 is against the left (top) edge,
    /// 1 against the right (bottom) edge, nil centred. Set by dragging the window within its slot.
    var anchorX: Double?
    var anchorY: Double?
    /// Window height in points; nil means the full height of the screen.
    var height: Double?
    /// Maximized (⌃⌥↩): fills the whole visible screen, ignoring the strip's edge padding,
    /// exactly like Maximize off the strip. Implies `ownScreen`.
    var maximized: Bool = false

    /// How much of the strip this item occupies.
    var slotFraction: Double { ownScreen ? 1.0 : widthFraction }

    init(key: String, bundleId: String, title: String, widthFraction: Double, ownScreen: Bool = false, height: Double? = nil) {
        self.key = key
        self.bundleId = bundleId
        self.title = title
        self.widthFraction = widthFraction
        self.ownScreen = ownScreen
        self.height = height
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        key = try c.decode(String.self, forKey: .key)
        bundleId = try c.decode(String.self, forKey: .bundleId)
        title = try c.decode(String.self, forKey: .title)
        widthFraction = try c.decode(Double.self, forKey: .widthFraction)
        ownScreen = try c.decodeIfPresent(Bool.self, forKey: .ownScreen) ?? false
        height = try c.decodeIfPresent(Double.self, forKey: .height)
        maximized = try c.decodeIfPresent(Bool.self, forKey: .maximized) ?? false
        anchorX = try c.decodeIfPresent(Double.self, forKey: .anchorX)
        anchorY = try c.decodeIfPresent(Double.self, forKey: .anchorY)
    }
}

/// The ordered windows of one display plus the scroll position. A plain value type,
/// so all ordering and focus rules are unit-testable without any real windows.
struct Strip: Equatable {
    var items: [StripItem] = []
    var focusedKey: String?
    /// Scroll position the strip is heading to (the on-screen position can lag during animation).
    var offset: CGFloat = 0

    /// Slot widths, used for layout and scrolling.
    var fractions: [Double] { items.map(\.slotFraction) }
    var focusedIndex: Int? { focusedKey.flatMap { index(of: $0) } }

    func index(of key: String) -> Int? {
        items.firstIndex { $0.key == key }
    }

    /// Inserts an item. With no index it goes right after the focused window (or at the end).
    mutating func insert(_ item: StripItem, at position: Int? = nil, focus: Bool = true) {
        guard index(of: item.key) == nil else { return }
        let target: Int
        if let position {
            target = min(max(position, 0), items.count)
        } else if let focused = focusedIndex {
            target = focused + 1
        } else {
            target = items.count
        }
        items.insert(item, at: target)
        if focus || focusedKey == nil { focusedKey = item.key }
    }

    /// Removes an item. If it had focus, the window that slides into its place gets it.
    @discardableResult
    mutating func remove(key: String) -> Bool {
        guard let i = index(of: key) else { return false }
        items.remove(at: i)
        if focusedKey == key {
            focusedKey = items.isEmpty ? nil : items[min(i, items.count - 1)].key
        }
        return true
    }

    /// Moves focus by `delta` positions (clamped, no wrap-around). Returns the newly focused key.
    @discardableResult
    mutating func moveFocus(by delta: Int) -> String? {
        guard !items.isEmpty else { return nil }
        let current = focusedIndex ?? (delta > 0 ? -1 : items.count)
        let next = min(max(current + delta, 0), items.count - 1)
        focusedKey = items[next].key
        return focusedKey
    }

    @discardableResult
    mutating func focusFirst() -> String? {
        focusedKey = items.first?.key
        return focusedKey
    }

    @discardableResult
    mutating func focusLast() -> String? {
        focusedKey = items.last?.key
        return focusedKey
    }

    /// Swaps the focused window with its neighbour. Returns false at either end.
    @discardableResult
    mutating func moveFocusedWindow(by delta: Int) -> Bool {
        guard let i = focusedIndex else { return false }
        let j = i + delta
        guard items.indices.contains(j) else { return false }
        items.swapAt(i, j)
        return true
    }

    /// Moves an item to a new position (used when the user drags a window along the strip).
    mutating func move(key: String, to newIndex: Int) {
        guard let i = index(of: key) else { return }
        let item = items.remove(at: i)
        items.insert(item, at: min(max(newIndex, 0), items.count))
    }

    mutating func setFraction(_ fraction: Double, for key: String) {
        guard let i = index(of: key) else { return }
        items[i].widthFraction = fraction
    }
}

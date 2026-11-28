import CoreGraphics

/// Pure geometry and ordering for the window overview: the strip seen from further away. No AppKit,
/// so it is unit-testable.
///
/// Each display shows one horizontal row. Windows keep their order, real relative sizes and positions,
/// all multiplied by one `scale`. "Strip space" is the unscrolled strip, relative to the display's
/// visible area (what `StripLayout.frames` gives at offset 0, minus the viewport origin). "Panel space"
/// is the overview panel, with a top-left origin (y grows downward); the view flips it when it draws.
enum OverviewLayout {

    /// Space kept free at both ends of the panel when the row has to pan.
    static let margin: CGFloat = 48
    /// The row never shrinks below this, however many windows there are (it pans instead).
    static let minScale: CGFloat = 0.18
    static let maxScale: CGFloat = 0.5
    /// One viewport is about this fraction of the panel's height tall.
    static let bandFraction: CGFloat = 0.40

    // MARK: Scale and placement

    /// How much the strip is shrunk. The preferred size makes one viewport about 40 % of the panel
    /// tall (at most 0.5); if the whole strip fits at that size it is used. Otherwise the scale that
    /// fits the whole strip, but not below `minScale` (then the row pans).
    static func scale(stripWidth: CGFloat, viewportSize: CGSize, panelSize: CGSize) -> CGFloat {
        let preferred = min(bandFraction * panelSize.height / max(1, viewportSize.height), maxScale)
        let available = max(1, panelSize.width - 2 * margin)
        guard stripWidth * preferred > available else { return preferred }
        return max(available / max(1, stripWidth), minScale)
    }

    /// Whether the whole row fits between the margins without panning.
    static func fits(stripWidth: CGFloat, scale: CGFloat, panelWidth: CGFloat) -> Bool {
        stripWidth * scale <= panelWidth - 2 * margin + 0.001
    }

    /// Panel position of the strip's top-left corner (at pan 0). The row is centred horizontally when
    /// it fits (else it starts at the margin) and a band one viewport tall is centred vertically.
    static func rowOrigin(stripWidth: CGFloat, viewportSize: CGSize, scale: CGFloat, panelSize: CGSize) -> CGPoint {
        let x = fits(stripWidth: stripWidth, scale: scale, panelWidth: panelSize.width)
            ? (panelSize.width - stripWidth * scale) / 2
            : margin
        return CGPoint(x: x, y: (panelSize.height - viewportSize.height * scale) / 2)
    }

    /// Where a window's card sits in panel space. `pan` (panel points) shifts the row left.
    static func cardRect(stripFrame: CGRect, scale: CGFloat, pan: CGFloat, rowOrigin: CGPoint) -> CGRect {
        CGRect(x: rowOrigin.x + stripFrame.minX * scale - pan,
               y: rowOrigin.y + stripFrame.minY * scale,
               width: stripFrame.width * scale,
               height: stripFrame.height * scale)
    }

    /// The outline of what is on screen now, in panel space: the strip scrolled by `offset`.
    static func viewportRect(offset: CGFloat, viewportSize: CGSize, scale: CGFloat, pan: CGFloat,
                             rowOrigin: CGPoint) -> CGRect {
        CGRect(x: rowOrigin.x + offset * scale - pan,
               y: rowOrigin.y,
               width: viewportSize.width * scale,
               height: viewportSize.height * scale)
    }

    // MARK: Panning

    /// The furthest the row can be panned (0 when it fits).
    static func maxPan(stripWidth: CGFloat, scale: CGFloat, panelWidth: CGFloat) -> CGFloat {
        max(0, stripWidth * scale - (panelWidth - 2 * margin))
    }

    static func clampPan(_ pan: CGFloat, stripWidth: CGFloat, scale: CGFloat, panelWidth: CGFloat) -> CGFloat {
        min(max(pan, 0), maxPan(stripWidth: stripWidth, scale: scale, panelWidth: panelWidth))
    }

    /// The smallest pan change that puts a card (given in strip space) fully between the margins.
    /// A card wider than the space keeps its left edge in view.
    static func pan(toReveal stripFrame: CGRect, current: CGFloat, stripWidth: CGFloat, scale: CGFloat,
                    panelWidth: CGFloat) -> CGFloat {
        let available = panelWidth - 2 * margin
        let left = stripFrame.minX * scale
        let right = stripFrame.maxX * scale
        var target = current
        if right > current + available { target = right - available }
        if left < target { target = left }
        return clampPan(target, stripWidth: stripWidth, scale: scale, panelWidth: panelWidth)
    }

    // MARK: Filtering

    /// Lower-cased and without accents, so "cafe" finds "Café" and "SAFARI" finds "Safari".
    static func fold(_ text: String) -> String {
        text.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: nil)
    }

    /// Whether a window passes the typed filter: the query is a substring of its title or its app's name
    /// (case- and diacritic-insensitive). An empty query matches everything.
    static func matches(query: String, title: String, appName: String) -> Bool {
        let needle = fold(query)
        guard !needle.isEmpty else { return true }
        return fold(title).contains(needle) || fold(appName).contains(needle)
    }

    /// The nearest matching index from `index` (exclusive) going `step` places (+1 or -1) at a time,
    /// without wrapping; nil when there is none.
    static func nextMatch(from index: Int, step: Int, flags: [Bool]) -> Int? {
        guard step != 0 else { return nil }
        var i = index + step
        while flags.indices.contains(i) {
            if flags[i] { return i }
            i += step
        }
        return nil
    }

    /// The index of the n-th matching card (`number` counts from 1); nil when there are fewer.
    static func nthMatch(_ number: Int, flags: [Bool]) -> Int? {
        guard number >= 1 else { return nil }
        var seen = 0
        for (index, flag) in flags.enumerated() where flag {
            seen += 1
            if seen == number { return index }
        }
        return nil
    }

    // MARK: Auto-pan while dragging

    /// How close to a panel edge (points) a dragged card starts panning the row.
    static let edgeZone: CGFloat = 60
    /// The panning speed (panel points per second) at the very edge.
    static let edgeMaxSpeed: CGFloat = 900

    /// The pan speed for a pointer at `x` (panel space): 0 outside the edge zones, otherwise growing
    /// with how far into the zone it is, up to `maxSpeed`. Negative near the left edge (the row moves
    /// right, so the pan decreases), positive near the right edge.
    static func autoPanVelocity(x: CGFloat, panelWidth: CGFloat, zone: CGFloat = OverviewLayout.edgeZone,
                                maxSpeed: CGFloat = OverviewLayout.edgeMaxSpeed) -> CGFloat {
        guard zone > 0 else { return 0 }
        if x < zone { return -min((zone - x) / zone, 1) * maxSpeed }
        let rightStart = panelWidth - zone
        if x > rightStart { return min((x - rightStart) / zone, 1) * maxSpeed }
        return 0
    }

    // MARK: Order

    /// The index a dragged card takes: how many of the other cards have their middle left of `x`.
    /// `cardMidXs` are those other cards' middles, in strip order, in the same space as `x`.
    static func insertionIndex(x: CGFloat, cardMidXs: [CGFloat]) -> Int {
        cardMidXs.filter { $0 < x }.count
    }

    /// The card whose middle is closest to `x` (0 when there are none).
    static func nearest(toX x: CGFloat, cardMidXs: [CGFloat]) -> Int {
        var best = 0
        var bestDistance = CGFloat.infinity
        for (index, mid) in cardMidXs.enumerated() {
            let distance = abs(mid - x)
            if distance < bestDistance {
                bestDistance = distance
                best = index
            }
        }
        return best
    }

    /// Moves `key` to position `index` (clamped), keeping the others in order.
    static func moved(_ keys: [String], key: String, to index: Int) -> [String] {
        guard let from = keys.firstIndex(of: key) else { return keys }
        var result = keys
        result.remove(at: from)
        result.insert(key, at: min(max(index, 0), result.count))
        return result
    }

    // MARK: Repacking after a reorder

    /// A window's slot on the strip and the window's frame inside it (both in strip space).
    struct Placed: Equatable {
        var slot: CGRect
        var frame: CGRect
    }

    struct Row: Equatable {
        var placed: [String: Placed]
        /// Width of the whole strip in strip space: at least the viewport's.
        var stripWidth: CGFloat
    }

    /// Lays the slots out again in `order`, the way `StripLayout` does: left to right with `gap` between
    /// them, starting at `edgeInset`, or centred when everything is narrower than the usable width.
    /// Each window keeps its size and its place inside its slot (so anchors and own-screen windows stay
    /// right). `slots` and `frames` are in any earlier arrangement; keys missing from `frames` are skipped.
    static func relaid(slots: [String: CGRect], frames: [String: CGRect], order: [String], gap: CGFloat,
                       edgeInset: CGFloat, viewportWidth: CGFloat) -> Row {
        let keys = order.filter { frames[$0] != nil }
        let widths = keys.map { slots[$0]?.width ?? frames[$0]?.width ?? 0 }
        let total = widths.reduce(0, +) + gap * CGFloat(max(0, keys.count - 1))
        let usable = max(1, viewportWidth - 2 * edgeInset)
        var x = edgeInset + (total < usable ? (usable - total) / 2 : 0)

        var placed: [String: Placed] = [:]
        for (key, width) in zip(keys, widths) {
            guard let frame = frames[key] else { continue }
            let slot = slots[key] ?? frame
            placed[key] = Placed(
                slot: CGRect(x: x, y: slot.minY, width: width, height: slot.height),
                frame: frame.offsetBy(dx: x - slot.minX, dy: 0))
            x += width + gap
        }
        let stripWidth = keys.isEmpty ? viewportWidth : max(viewportWidth, total + 2 * edgeInset)
        return Row(placed: placed, stripWidth: stripWidth)
    }

    /// The scroll offset the real strip ends up at when the window in `slot` is brought into view.
    /// Mirrors `StripLayout.offsetToReveal`, for a strip whose order changed in the overview.
    static func revealOffset(slot: CGRect, current: CGFloat, viewportWidth: CGFloat, edgeInset: CGFloat,
                             stripWidth: CGFloat, center: Bool) -> CGFloat {
        let scrollWidth = max(1, viewportWidth - 2 * edgeInset)
        let maxOffset = max(0, stripWidth - viewportWidth)
        let left = slot.minX - edgeInset
        let right = slot.maxX - edgeInset
        var target = current
        if center {
            target = (left + right) / 2 - scrollWidth / 2
        } else if left < current {
            target = left
        } else if right > current + scrollWidth {
            target = right - scrollWidth
        }
        return min(max(target, 0), maxOffset)
    }
}

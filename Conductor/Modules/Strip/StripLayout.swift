import CoreGraphics

/// Pure geometry for the window strip. No Accessibility or AppKit calls, so it is fully unit-testable.
///
/// Coordinates are AX/CG space (top-left origin), matching `WindowMover`.
/// A window's width is a *fraction* of the usable width. The formula
/// `width = fraction * (usable + gap) - gap` makes two halves, a third plus two-thirds,
/// and so on, fill the usable width exactly once the gaps are included.
enum StripLayout {

    struct Geometry: Equatable {
        /// Visible area of the display (menu bar and Dock excluded), in AX space.
        var viewport: CGRect
        var padding: CGFloat
        var gap: CGFloat
        /// "A screen per window": every window gets a slot exactly as wide as the display, slots
        /// touch each other with no gap or padding, and the window sits inside its slot at any size.
        var screenSlots: Bool = false

        /// Width the strip scrolls across (the whole display in screen-slot mode).
        var scrollWidth: CGFloat { screenSlots ? max(1, viewport.width) : usableWidth }
        /// Space between neighbouring slots.
        var slotGap: CGFloat { screenSlots ? 0 : gap }
        /// Space between the display edge and the first slot.
        var edgeInset: CGFloat { screenSlots ? 0 : padding }

        var usableWidth: CGFloat { max(1, viewport.width - 2 * padding) }
        var usableHeight: CGFloat { max(1, viewport.height - 2 * padding) }
    }

    struct Extents: Equatable {
        /// Left edge of each item on the unscrolled strip (first item starts at 0).
        var xs: [CGFloat]
        var widths: [CGFloat]
        var total: CGFloat
    }

    static let minFraction = 0.2
    static let minWidth: CGFloat = 80

    // MARK: Widths

    static func width(forFraction fraction: Double, in g: Geometry) -> CGFloat {
        let f = CGFloat(min(max(fraction, minFraction), 1))
        return max(minWidth, f * (g.usableWidth + g.gap) - g.gap)
    }

    static func fraction(forWidth width: CGFloat, in g: Geometry) -> Double {
        let f = Double((width + g.gap) / (g.usableWidth + g.gap))
        return min(max(f, minFraction), 1)
    }

    static func extents(fractions: [Double], in g: Geometry) -> Extents {
        var xs: [CGFloat] = []
        var widths: [CGFloat] = []
        var x: CGFloat = 0
        for fraction in fractions {
            let w = g.screenSlots ? g.scrollWidth : width(forFraction: fraction, in: g)
            xs.append(x)
            widths.append(w)
            x += w + g.slotGap
        }
        let total = fractions.isEmpty ? 0 : x - g.slotGap
        return Extents(xs: xs, widths: widths, total: total)
    }

    // MARK: Scrolling

    static func maxOffset(total: CGFloat, in g: Geometry) -> CGFloat {
        max(0, total - g.scrollWidth)
    }

    static func clamp(offset: CGFloat, total: CGFloat, in g: Geometry) -> CGFloat {
        min(max(offset, 0), maxOffset(total: total, in: g))
    }

    /// When the whole strip is narrower than the screen it is centered.
    static func leadingInset(total: CGFloat, in g: Geometry) -> CGFloat {
        total < g.scrollWidth ? (g.scrollWidth - total) / 2 : 0
    }

    /// Frames for every item at the given scroll offset.
    static func frames(fractions: [Double], offset: CGFloat, in g: Geometry) -> [CGRect] {
        let e = extents(fractions: fractions, in: g)
        let originX = g.viewport.minX + g.edgeInset + leadingInset(total: e.total, in: g) - offset
        let y = g.viewport.minY + g.padding
        return zip(e.xs, e.widths).map { x, w in
            CGRect(x: originX + x, y: y, width: w, height: g.usableHeight)
        }
    }

    /// Scroll offset that brings `index` into view: the minimum movement, or centered.
    static func offsetToReveal(
        index: Int,
        fractions: [Double],
        current: CGFloat,
        center: Bool,
        in g: Geometry
    ) -> CGFloat {
        let e = extents(fractions: fractions, in: g)
        guard e.xs.indices.contains(index) else {
            return clamp(offset: current, total: e.total, in: g)
        }
        let left = e.xs[index]
        let right = left + e.widths[index]
        var target = current
        if center {
            target = left + e.widths[index] / 2 - g.scrollWidth / 2
        } else if left < current {
            target = left
        } else if right > current + g.scrollWidth {
            target = right - g.scrollWidth
        }
        return clamp(offset: target, total: e.total, in: g)
    }

    /// The nearest offset where a window's left edge (or right edge) lines up with the screen edge.
    static func snappedOffset(near offset: CGFloat, fractions: [Double], in g: Geometry) -> CGFloat {
        let e = extents(fractions: fractions, in: g)
        guard !e.xs.isEmpty else { return 0 }
        var candidates: [CGFloat] = []
        for (x, w) in zip(e.xs, e.widths) {
            candidates.append(x)
            candidates.append(x + w - g.scrollWidth)
        }
        let clamped = candidates.map { clamp(offset: $0, total: e.total, in: g) }
        return clamped.min(by: { abs($0 - offset) < abs($1 - offset) })
            ?? clamp(offset: offset, total: e.total, in: g)
    }

    // MARK: Parking

    /// Where a scrolled-out window is parked: tucked into a bottom corner of its display with only
    /// a single pixel left on screen. macOS never lets a window go fully off-screen; asked to put
    /// one entirely off-screen it pulls it back until a corner shows (the window corners that used
    /// to peek out at the bottom). The corner is chosen so the window does not reach onto another
    /// display. AX space; `area` is the display's visible frame. If both corners would still cover
    /// part of another display (displays stacked above/below each other), the window goes below every
    /// display at `fallbackY` instead: macOS lets a corner peek out there, which beats covering a
    /// neighbouring display with a whole window.
    static func parkingOrigin(in area: CGRect, windowSize size: CGSize, otherDisplays: [CGRect],
                              fallbackY: CGFloat? = nil) -> CGPoint {
        let candidates = [
            CGPoint(x: area.maxX - 1, y: area.maxY - 1),                  // bottom-right
            CGPoint(x: area.minX - size.width + 1, y: area.maxY - 1),     // bottom-left
        ]
        func overlap(_ origin: CGPoint) -> CGFloat {
            let rect = CGRect(origin: origin, size: size)
            return otherDisplays.reduce(0) { total, display in
                let i = display.intersection(rect)
                return total + (i.isNull ? 0 : i.width * i.height)
            }
        }
        let best = candidates.min { overlap($0) < overlap($1) } ?? candidates[0]
        if overlap(best) > 0, let fallbackY {
            return CGPoint(x: area.minX, y: fallbackY)
        }
        return best
    }

    // MARK: Visibility

    /// True when any part of the frame is on the viewport horizontally.
    static func isVisible(_ frame: CGRect, in viewport: CGRect) -> Bool {
        frame.maxX > viewport.minX + 1 && frame.minX < viewport.maxX - 1
    }

    /// True when more of the frame would land on other displays than on its own. Such a window is
    /// parked instead: macOS (with "Displays have separate Spaces") shows a window only on the
    /// display holding most of it, so it would jump to the neighbouring screen and cover it.
    static func isMostlyOnOtherDisplays(_ frame: CGRect, viewport: CGRect, otherDisplays: [CGRect]) -> Bool {
        func area(_ rect: CGRect) -> CGFloat {
            let i = frame.intersection(rect)
            return i.isNull ? 0 : i.width * i.height
        }
        let elsewhere = otherDisplays.reduce(0) { $0 + area($1) }
        return elsewhere > 0 && elsewhere > area(viewport)
    }

    // MARK: Width presets

    static func nextPreset(after current: Double, presets: [Double], forward: Bool) -> Double {
        let sorted = presets.sorted()
        guard !sorted.isEmpty else { return current }
        if forward {
            return sorted.first(where: { $0 > current + 0.01 }) ?? sorted[0]
        }
        return sorted.last(where: { $0 < current - 0.01 }) ?? sorted[sorted.count - 1]
    }
}

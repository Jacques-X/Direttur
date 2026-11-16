import CoreGraphics

/// Pure geometry and ordering for the circular window overview. No AppKit, so it is unit-testable.
///
/// Every window sits on one flat circle, all fully visible. The window at `rotation` (rounded) is at
/// the top and slightly larger; turning the ring brings the next one there.
/// Positions use a top-left origin (y grows downward); the view flips them when it draws.
enum OverviewLayout {

    struct Slot: Equatable {
        var center: CGPoint
        var scale: CGFloat
        var alpha: CGFloat
        /// 1 for the selected window, falling to 0 one position away; used for stacking.
        var depth: CGFloat
    }

    static func radius(in size: CGSize) -> CGFloat {
        min(size.width, size.height) * 0.33
    }

    static func slot(index: Int, count: Int, rotation: Double, in size: CGSize) -> Slot {
        let n = max(1, count)
        let unit = 2 * Double.pi / Double(n)
        let theta = unit * (Double(index) - rotation)
        // Angular distance from the top, folded into 0...pi.
        var distance = abs(theta.truncatingRemainder(dividingBy: 2 * Double.pi))
        if distance > Double.pi { distance = 2 * Double.pi - distance }
        let t = CGFloat(max(0, 1 - distance / unit))
        let r = radius(in: size)
        return Slot(
            center: CGPoint(x: size.width / 2 + r * CGFloat(sin(theta)),
                            y: size.height / 2 - r * CGFloat(cos(theta))),
            scale: 1 + 0.15 * t,
            alpha: 0.8 + 0.2 * t,
            depth: t)
    }

    /// The largest box a card may fill: as big as possible while neighbours on the ring never touch
    /// and the whole ring, captions included, stays on screen.
    static func cardBox(count: Int, in size: CGSize) -> CGSize {
        let n = max(1, count)
        let r = radius(in: size)
        let ratio: CGFloat = 0.7                       // box height / box width
        let gap: CGFloat = 12
        let selectedScale: CGFloat = 1.15
        let margin: CGFloat = 24

        var width = size.width * 0.26
        while width > 60 {
            let height = width * ratio
            var fits = true

            // Top and bottom of the ring (and a caption under the lowest card) stay on screen.
            let top = size.height / 2 - r - height * selectedScale / 2
            let bottom = size.height / 2 + r + height / 2 + 24
            if top < margin || bottom > size.height - margin { fits = false }

            // No two cards overlap (checked with the selected one at the top, scaled up).
            if fits, n > 1 {
                let unit = 2 * Double.pi / Double(n)
                outer: for i in 0..<n {
                    for j in (i + 1)..<n {
                        let si: CGFloat = i == 0 ? selectedScale : 1
                        let sj: CGFloat = 1
                        let dx = abs(r * CGFloat(sin(unit * Double(i)) - sin(unit * Double(j))))
                        let dy = abs(r * CGFloat(cos(unit * Double(i)) - cos(unit * Double(j))))
                        if dx < width * (si + sj) / 2 + gap && dy < height * (si + sj) / 2 + gap {
                            fits = false
                            break outer
                        }
                    }
                }
            }
            if fits { break }
            width -= 4
        }
        return CGSize(width: width, height: width * ratio)
    }

    /// Size of a card: the window's aspect ratio fitted in the common box.
    static func cardSize(aspect: CGFloat, count: Int, in size: CGSize) -> CGSize {
        let box = cardBox(count: count, in: size)
        let a = min(max(aspect, 0.2), 5)
        var width = box.width
        var height = width / a
        if height > box.height {
            height = box.height
            width = height * a
        }
        return CGSize(width: width, height: height)
    }

    /// The ring position closest to a point (used while dragging a window to a new place).
    static func nearestSlot(to point: CGPoint, count: Int, rotation: Double, in size: CGSize) -> Int {
        var best = 0
        var bestDistance = CGFloat.infinity
        for index in 0..<max(count, 0) {
            let c = slot(index: index, count: count, rotation: rotation, in: size).center
            let d = hypot(c.x - point.x, c.y - point.y)
            if d < bestDistance {
                bestDistance = d
                best = index
            }
        }
        return best
    }

    static func wrap(_ index: Int, count: Int) -> Int {
        count <= 0 ? 0 : ((index % count) + count) % count
    }

    /// Which item is in front.
    static func frontIndex(rotation: Double, count: Int) -> Int {
        wrap(Int(rotation.rounded()), count: count)
    }

    /// The rotation that brings `index` to the front by the shortest way round from `current`.
    static func rotation(toFront index: Int, from current: Double, count: Int) -> Double {
        guard count > 0 else { return 0 }
        let n = Double(count)
        let base = Double(index)
        return base + ((current - base) / n).rounded() * n
    }

    /// Moves `key` to position `index` (clamped), keeping the others in order.
    static func moved(_ keys: [String], key: String, to index: Int) -> [String] {
        guard let from = keys.firstIndex(of: key) else { return keys }
        var result = keys
        result.remove(at: from)
        result.insert(key, at: min(max(index, 0), result.count))
        return result
    }
}

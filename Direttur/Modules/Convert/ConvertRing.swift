import AppKit
import SwiftUI

/// Geometry of the ring, shared by drawing and hit-testing. Points are in a top-left-origin space
/// (y grows downwards), angles in degrees with 0 at three o'clock, slice 0 starting at twelve o'clock
/// and the rest following clockwise.
enum RingGeometry {
    static let size: CGFloat = 288
    static let outerRadius: CGFloat = 136
    static let innerRadius: CGFloat = 48

    /// The slice under `point`, or nil in the middle or outside the ring.
    static func index(at point: CGPoint, center: CGPoint, count: Int,
                      inner: CGFloat = innerRadius, outer: CGFloat = outerRadius) -> Int? {
        guard count > 0 else { return nil }
        let dx = point.x - center.x, dy = point.y - center.y
        let distance = (dx * dx + dy * dy).squareRoot()
        guard distance >= inner, distance <= outer + 12 else { return nil }
        var degrees = atan2(dy, dx) * 180 / .pi + 90      // 0 at twelve o'clock, clockwise
        if degrees < 0 { degrees += 360 }
        return min(count - 1, Int(degrees / (360 / CGFloat(count))))
    }

    static func point(center: CGPoint, radius: CGFloat, degrees: CGFloat) -> CGPoint {
        let radians = degrees * .pi / 180
        return CGPoint(x: center.x + radius * cos(radians), y: center.y + radius * sin(radians))
    }

    /// Start and end angle of a slice (screen angles, y down), with a small gap between slices.
    static func angles(of index: Int, count: Int, gap: CGFloat = 1.6) -> (start: CGFloat, end: CGFloat) {
        let step = 360 / CGFloat(max(count, 1))
        let start = -90 + CGFloat(index) * step + gap / 2
        return (start, start + step - gap)
    }
}

/// What the ring shows. The controller fills it in; the view draws it.
@MainActor
final class ConvertRingModel: ObservableObject {
    enum Page { case convert, actions }
    enum Choice { case convert(ConvertTarget), action(FileAction) }

    struct Item: Identifiable {
        let id: String
        let title: String
        let symbol: String?
        let choice: Choice
    }

    @Published var page: Page = .convert
    @Published var hovered: Int?
    /// Whether the ring is out. It blooms open from the pointer and shrinks back when this changes.
    @Published var presented = false
    @Published var sizeText = ""
    @Published var convertItems: [Item] = []
    @Published var actionItems: [Item] = []

    var items: [Item] { page == .convert ? convertItems : actionItems }
    var canSwitch: Bool { !convertItems.isEmpty && !actionItems.isEmpty }

    func togglePage() {
        guard canSwitch else { return }
        page = page == .convert ? .actions : .convert
        hovered = nil
    }
}

/// One slice of the ring.
struct RingSlice: Shape {
    let index: Int
    let count: Int

    func path(in rect: CGRect) -> Path {
        let center = CGPoint(x: rect.midX, y: rect.midY)
        let (start, end) = RingGeometry.angles(of: index, count: count)
        let steps = 24
        var path = Path()
        for step in 0...steps {
            let angle = start + (end - start) * CGFloat(step) / CGFloat(steps)
            let point = RingGeometry.point(center: center, radius: RingGeometry.outerRadius, degrees: angle)
            if step == 0 { path.move(to: point) } else { path.addLine(to: point) }
        }
        for step in stride(from: steps, through: 0, by: -1) {
            let angle = start + (end - start) * CGFloat(step) / CGFloat(steps)
            path.addLine(to: RingGeometry.point(center: center, radius: RingGeometry.innerRadius + 4, degrees: angle))
        }
        path.closeSubpath()
        return path
    }
}

struct ConvertRingView: View {
    @ObservedObject var model: ConvertRingModel

    private let size = RingGeometry.size
    private var center: CGPoint { CGPoint(x: size / 2, y: size / 2) }

    /// On Liquid Glass the ring is one glass disc with translucent slices; before that, opaque slices
    /// on a blurred disc.
    private let glass = LiquidGlass.isAvailable

    var body: some View {
        let items = model.items
        ZStack {
            disc
                .frame(width: RingGeometry.outerRadius * 2 + 10, height: RingGeometry.outerRadius * 2 + 10)

            ForEach(Array(items.enumerated()), id: \.element.id) { index, item in
                let hovered = model.hovered == index
                ZStack {
                    RingSlice(index: index, count: items.count)
                        .fill(hovered ? Brand.accent : Color.white.opacity(glass ? 0.32 : 0.82))
                    label(item, hovered: hovered)
                        .position(labelPoint(index: index, count: items.count))
                }
                // The slice under the pointer leans outward.
                .scaleEffect(Motion.scale(hovered ? 1.035 : 1))
                // Switching between formats and actions sweeps the new slices out from the middle (a fade under
                // Reduce Motion).
                .transition(Motion.transition(.scale(scale: 0.7).combined(with: .opacity)))
            }

            Circle()
                .fill(Color.white.opacity(glass ? 0.5 : 0.92))
                .frame(width: RingGeometry.innerRadius * 2 - 6, height: RingGeometry.innerRadius * 2 - 6)
            VStack(spacing: 2) {
                Text(model.sizeText)
                    .font(.system(size: 11, weight: .semibold))
                    .monospacedDigit()
                if model.canSwitch {
                    Text(model.page == .convert ? "⇧ actions" : "⇧ formats")
                        .font(.system(size: 9))
                        .foregroundStyle(.secondary)
                }
            }
            .foregroundStyle(Color.black.opacity(0.75))
        }
        .frame(width: size, height: size)
        .scaleEffect(Motion.scale(model.presented ? 1 : 0.55))
        .rotationEffect(.degrees(Motion.reduceMotion ? 0 : (model.presented ? 0 : -30)))
        .opacity(model.presented ? 1 : 0)
        .environment(\.colorScheme, .light)
        .animation(Motion.quick, value: model.hovered)
        .animation(Motion.resize, value: model.page)
    }

    @ViewBuilder
    private var disc: some View {
        if glass {
            Color.clear.glassSurface(in: Circle())
        } else {
            Circle()
                .fill(.ultraThinMaterial)
                .shadow(color: .black.opacity(0.25), radius: 14, y: 6)
        }
    }

    private func label(_ item: ConvertRingModel.Item, hovered: Bool) -> some View {
        VStack(spacing: 3) {
            if let symbol = item.symbol {
                Image(systemName: symbol).font(.system(size: 13, weight: .medium))
            }
            Text(item.title).font(.system(size: item.symbol == nil ? 12 : 9.5, weight: .semibold))
        }
        .foregroundStyle(hovered ? Color.white : Color.black.opacity(0.72))
        .fixedSize()
    }

    private func labelPoint(index: Int, count: Int) -> CGPoint {
        let (start, end) = RingGeometry.angles(of: index, count: count)
        let radius = (RingGeometry.innerRadius + RingGeometry.outerRadius) / 2 + 4
        return RingGeometry.point(center: center, radius: radius, degrees: (start + end) / 2)
    }
}

/// Receives the file drop. It sits on top of the drawing and reports where the drag is.
final class ConvertDropView: NSView {
    /// The pointer moved over the ring (top-left origin) or left it (nil). Returns whether a drop there would do something.
    var onHover: ((CGPoint?) -> Bool)?
    var onDrop: (([URL], CGPoint) -> Bool)?

    override init(frame: NSRect) {
        super.init(frame: frame)
        registerForDraggedTypes([.fileURL])
    }

    required init?(coder: NSCoder) { nil }

    private func local(_ info: NSDraggingInfo) -> CGPoint {
        let point = convert(info.draggingLocation, from: nil)
        return CGPoint(x: point.x, y: bounds.height - point.y)
    }

    override func draggingEntered(_ sender: NSDraggingInfo) -> NSDragOperation {
        (onHover?(local(sender)) ?? false) ? .copy : []
    }

    override func draggingUpdated(_ sender: NSDraggingInfo) -> NSDragOperation {
        (onHover?(local(sender)) ?? false) ? .copy : []
    }

    override func draggingExited(_ sender: NSDraggingInfo?) {
        _ = onHover?(nil)
    }

    override func performDragOperation(_ sender: NSDraggingInfo) -> Bool {
        let urls = sender.draggingPasteboard.readObjects(forClasses: [NSURL.self],
                                                          options: [.urlReadingFileURLsOnly: true]) as? [URL] ?? []
        return onDrop?(urls, local(sender)) ?? false
    }
}

/// The floating window the ring lives in: above other windows, never takes focus.
final class ConvertRingPanel: NSPanel {

    let dropView: ConvertDropView

    init(model: ConvertRingModel) {
        let rect = NSRect(x: 0, y: 0, width: RingGeometry.size, height: RingGeometry.size)
        dropView = ConvertDropView(frame: rect)
        super.init(contentRect: rect, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        level = .popUpMenu
        isOpaque = false
        backgroundColor = .clear
        hasShadow = false
        hidesOnDeactivate = false
        isReleasedWhenClosed = false
        animationBehavior = .none
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .transient, .ignoresCycle]

        let container = NSView(frame: rect)
        let host = StableHostingView(rootView: ConvertRingView(model: model))
        host.sizingOptions = []
        host.frame = rect
        host.autoresizingMask = [.width, .height]
        container.addSubview(host)
        dropView.autoresizingMask = [.width, .height]
        container.addSubview(dropView)
        contentView = container
    }

    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }
}

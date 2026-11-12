import AppKit
import SwiftUI
import UniformTypeIdentifiers

/// The editors behind the action ring: Crop, Add Background, Redact, Annotate and Edit. Each works on the
/// image (or a PDF's first page) and saves a new file next to the original.
@MainActor
final class ImageEditorModel: ObservableObject {

    enum Tool {
        case crop, background, redact, annotate, adjust

        init?(_ action: FileAction) {
            switch action {
            case .crop: self = .crop
            case .background: self = .background
            case .redact: self = .redact
            case .annotate: self = .annotate
            case .edit: self = .adjust
            case .merge, .copyText, .compress, .metadata: return nil
            }
        }

        var title: String {
            switch self {
            case .crop: return "Crop Image"
            case .background: return "Add Background"
            case .redact: return "Redact"
            case .annotate: return "Annotate"
            case .adjust: return "Edit Image"
            }
        }

        var saveTitle: String { self == .background ? "Save with Background" : "Apply" }

        var suffix: String {
            switch self {
            case .crop: return "Cropped"
            case .background: return "With Background"
            case .redact: return "Redacted"
            case .annotate: return "Annotated"
            case .adjust: return "Edited"
            }
        }
    }

    enum CropAspect: String, CaseIterable, Identifiable {
        case free = "Free", square = "1:1", wide = "16:9", tall = "9:16", classic = "4:3", portrait = "3:4"
        var id: String { rawValue }
        var ratio: CGFloat? {
            switch self {
            case .free: return nil
            case .square: return 1
            case .wide: return 16.0 / 9.0
            case .tall: return 9.0 / 16.0
            case .classic: return 4.0 / 3.0
            case .portrait: return 3.0 / 4.0
            }
        }
    }

    enum PenColor: String, CaseIterable, Identifiable {
        case red, orange, yellow, green, blue, black, white
        var id: String { rawValue }
        var cgColor: CGColor {
            switch self {
            case .red: return CGColor(srgbRed: 0.94, green: 0.2, blue: 0.2, alpha: 1)
            case .orange: return CGColor(srgbRed: 0.98, green: 0.55, blue: 0.1, alpha: 1)
            case .yellow: return CGColor(srgbRed: 0.98, green: 0.85, blue: 0.1, alpha: 1)
            case .green: return CGColor(srgbRed: 0.2, green: 0.75, blue: 0.35, alpha: 1)
            case .blue: return CGColor(srgbRed: 0.2, green: 0.45, blue: 0.95, alpha: 1)
            case .black: return CGColor(gray: 0, alpha: 1)
            case .white: return CGColor(gray: 1, alpha: 1)
            }
        }
    }

    let tool: Tool
    let source: URL
    let image: CGImage
    /// A smaller copy the editors draw and preview with.
    let preview: CGImage

    // Crop (normalised, top-left origin)
    @Published var crop = CGRect(x: 0, y: 0, width: 1, height: 1)
    @Published var cropAspect: CropAspect = .free { didSet { applyAspect() } }
    // Redact
    @Published var redactions: [CGRect] = []
    @Published var drawingBox: CGRect?
    // Annotate
    @Published var strokes: [EditorRendering.Stroke] = []
    @Published var penColor: PenColor = .red
    @Published var penWidth: Double = 6
    // Edit
    @Published var adjustments = EditorRendering.Adjustments() { didSet { refreshPreview() } }
    // Background
    @Published var background = EditorRendering.BackgroundSettings() { didSet { refreshPreview() } }

    /// What the canvas shows for Edit and Add Background (the others draw on top of `preview`).
    @Published private(set) var rendered: CGImage
    @Published var isSaving = false

    init(tool: Tool, source: URL, image: CGImage) {
        self.tool = tool
        self.source = source
        self.image = image
        let preview = EditorRendering.preview(of: image, maxSide: tool == .background ? 900 : 1400)
        self.preview = preview
        self.rendered = preview
        refreshPreview()
    }

    var pixelSize: CGSize { CGSize(width: image.width, height: image.height) }

    private func refreshPreview() {
        switch tool {
        case .adjust: rendered = EditorRendering.adjust(preview, adjustments) ?? preview
        case .background: rendered = EditorRendering.background(preview, background) ?? preview
        default: rendered = preview
        }
    }

    // MARK: Crop

    /// Keeps the crop at the chosen aspect ratio (in pixels), centred on where it was.
    func applyAspect() {
        guard let ratio = cropAspect.ratio else { return }
        let w = pixelSize.width, h = pixelSize.height
        var width = crop.width * w
        var height = width / ratio
        if height > h { height = h; width = height * ratio }
        if width > w { width = w; height = width / ratio }
        let center = CGPoint(x: crop.midX, y: crop.midY)
        crop = clampedCrop(CGRect(x: center.x - width / w / 2, y: center.y - height / h / 2,
                                  width: width / w, height: height / h))
    }

    func clampedCrop(_ rect: CGRect) -> CGRect {
        var r = rect
        r.size.width = min(max(r.width, 0.02), 1)
        r.size.height = min(max(r.height, 0.02), 1)
        r.origin.x = min(max(r.minX, 0), 1 - r.width)
        r.origin.y = min(max(r.minY, 0), 1 - r.height)
        return r
    }

    /// Moves one corner (0 top-left, 1 top-right, 2 bottom-right, 3 bottom-left) to `point`,
    /// keeping the opposite corner where it was and the aspect ratio if one is chosen.
    func dragCorner(_ corner: Int, from start: CGRect, to point: CGPoint) {
        let p = CGPoint(x: min(max(point.x, 0), 1), y: min(max(point.y, 0), 1))
        let anchor: CGPoint
        switch corner {
        case 0: anchor = CGPoint(x: start.maxX, y: start.maxY)
        case 1: anchor = CGPoint(x: start.minX, y: start.maxY)
        case 2: anchor = CGPoint(x: start.minX, y: start.minY)
        default: anchor = CGPoint(x: start.maxX, y: start.minY)
        }
        var width = max(abs(p.x - anchor.x), 0.02)
        var height = max(abs(p.y - anchor.y), 0.02)
        if let ratio = cropAspect.ratio {
            // Width wins; height follows in pixel terms.
            height = width * pixelSize.width / ratio / pixelSize.height
            if height > 1 { height = 1; width = height * pixelSize.height * ratio / pixelSize.width }
        }
        let x = p.x < anchor.x ? anchor.x - width : anchor.x
        let y = p.y < anchor.y ? anchor.y - height : anchor.y
        crop = clampedCrop(CGRect(x: x, y: y, width: width, height: height))
    }

    /// The crop's size in pixels, for the W and H fields.
    var cropPixelWidth: Int {
        get { Int((crop.width * pixelSize.width).rounded()) }
        set { crop = clampedCrop(CGRect(x: crop.minX, y: crop.minY, width: CGFloat(newValue) / pixelSize.width, height: crop.height)) }
    }

    var cropPixelHeight: Int {
        get { Int((crop.height * pixelSize.height).rounded()) }
        set { crop = clampedCrop(CGRect(x: crop.minX, y: crop.minY, width: crop.width, height: CGFloat(newValue) / pixelSize.height)) }
    }

    // MARK: Reset and save

    func reset() {
        crop = CGRect(x: 0, y: 0, width: 1, height: 1)
        cropAspect = .free
        redactions = []
        strokes = []
        adjustments = EditorRendering.Adjustments()
        background = EditorRendering.BackgroundSettings()
    }

    func undo() {
        switch tool {
        case .redact: if !redactions.isEmpty { redactions.removeLast() }
        case .annotate: if !strokes.isEmpty { strokes.removeLast() }
        default: break
        }
    }

    /// Renders the full-size result and saves it next to the original. Calls `done` with the new file.
    func save(done: @escaping @MainActor (URL?) -> Void) {
        guard !isSaving else { return }
        isSaving = true
        let tool = tool, image = image, source = source
        let crop = crop, redactions = redactions, strokes = strokes
        let adjustments = adjustments, background = background
        Task.detached(priority: .userInitiated) {
            let result: CGImage?
            switch tool {
            case .crop: result = EditorRendering.crop(image, to: crop)
            case .redact: result = EditorRendering.redact(image, boxes: redactions)
            case .annotate: result = EditorRendering.annotate(image, strokes: strokes)
            case .adjust: result = EditorRendering.adjust(image, adjustments)
            case .background: result = EditorRendering.background(image, background)
            }
            let saved: URL? = result.flatMap {
                try? FileConverter.writeImage($0, from: source, as: Self.outputFormat(for: source, tool: tool),
                                              suffix: tool.suffix, quality: 0.92)
            }
            await MainActor.run {
                self.isSaving = false
                done(saved)
            }
        }
    }

    /// Keeps the original's format when it is a writable image without transparency concerns;
    /// PDFs (a rendered page) and backgrounds (rounded corners) become PNG.
    nonisolated static func outputFormat(for source: URL, tool: Tool) -> ConvertTarget {
        guard tool != .background, FileFamily.of(source) == .image else { return .png }
        let ext = source.pathExtension.lowercased()
        return ConvertTarget.allCases.first { $0.imageType != nil && $0.isAvailable && $0.isSameFormat(as: source) && ext != "gif" }
            ?? .png
    }
}

// MARK: - Window

@MainActor
enum ImageEditorWindow {
    private static var windows: [NSWindow] = []

    static func open(_ action: FileAction, for url: URL) {
        guard let tool = ImageEditorModel.Tool(action) else { return }
        let image: CGImage
        do {
            image = try FileConverter.editableImage(for: url)
        } catch {
            Toast.shared.show("This file can't be opened in the editor", symbol: "exclamationmark.triangle.fill")
            return
        }
        let model = ImageEditorModel(tool: tool, source: url, image: image)
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 480, height: 660),
                              styleMask: [.titled, .closable, .fullSizeContentView], backing: .buffered, defer: false)
        window.title = tool.title
        window.titlebarAppearsTransparent = true
        window.isReleasedWhenClosed = false
        window.level = .floating
        window.contentView = NSHostingView(rootView: ImageEditorView(model: model) { [weak window] saved in
            if let saved {
                Toast.shared.show("Saved \(saved.lastPathComponent)", symbol: "checkmark.circle.fill")
            } else {
                Toast.shared.show("The image couldn't be saved", symbol: "exclamationmark.triangle.fill")
            }
            window?.close()
        } cancel: { [weak window] in
            window?.close()
        })
        if let screen = NSScreen.screens.first(where: { $0.frame.contains(NSEvent.mouseLocation) }) ?? NSScreen.main {
            let area = screen.visibleFrame
            window.setFrameOrigin(CGPoint(x: area.midX - 240, y: area.midY - 330))
        }
        ImageEditorWindow.windows.append(window)
        let id = ObjectIdentifier(window)
        NotificationCenter.default.addObserver(forName: NSWindow.willCloseNotification, object: window, queue: .main) { _ in
            Task { @MainActor in ImageEditorWindow.windows.removeAll { ObjectIdentifier($0) == id } }
        }
        NSApp.activate(ignoringOtherApps: true)
        window.makeKeyAndOrderFront(nil)
    }
}

// MARK: - Views

struct ImageEditorView: View {
    @ObservedObject var model: ImageEditorModel
    let done: @MainActor (URL?) -> Void
    let cancel: @MainActor () -> Void

    private let canvasSize = CGSize(width: 440, height: 420)

    var body: some View {
        VStack(spacing: 14) {
            canvas
                .frame(width: canvasSize.width, height: canvasSize.height)
                .background(RoundedRectangle(cornerRadius: 10).fill(Color.black.opacity(0.06)))
            controls
            Spacer(minLength: 0)
            HStack {
                Button("Reset") { model.reset() }
                if model.tool == .redact || model.tool == .annotate {
                    Button("Undo") { model.undo() }
                        .keyboardShortcut("z", modifiers: .command)
                }
                Spacer()
                Button("Cancel") { cancel() }
                    .keyboardShortcut(.cancelAction)
                Button(model.tool.saveTitle) { model.save(done: done) }
                    .keyboardShortcut(.defaultAction)
                    .disabled(model.isSaving)
            }
        }
        .padding(.horizontal, 20)
        .padding(.top, 34)
        .padding(.bottom, 18)
        .frame(width: 480, height: 660)
    }

    // MARK: Canvas

    /// Where the image sits inside the canvas, scaled to fit.
    private func imageRect(for image: CGImage) -> CGRect {
        let scale = min(canvasSize.width / CGFloat(image.width), canvasSize.height / CGFloat(image.height))
        let size = CGSize(width: CGFloat(image.width) * scale, height: CGFloat(image.height) * scale)
        return CGRect(x: (canvasSize.width - size.width) / 2, y: (canvasSize.height - size.height) / 2,
                      width: size.width, height: size.height)
    }

    private func normalised(_ point: CGPoint, in rect: CGRect) -> CGPoint {
        CGPoint(x: min(max((point.x - rect.minX) / rect.width, 0), 1),
                y: min(max((point.y - rect.minY) / rect.height, 0), 1))
    }

    private func onCanvas(_ normalisedRect: CGRect, in rect: CGRect) -> CGRect {
        CGRect(x: rect.minX + normalisedRect.minX * rect.width, y: rect.minY + normalisedRect.minY * rect.height,
               width: normalisedRect.width * rect.width, height: normalisedRect.height * rect.height)
    }

    @ViewBuilder
    private var canvas: some View {
        let shown = model.rendered
        let rect = imageRect(for: shown)
        ZStack(alignment: .topLeading) {
            Image(decorative: shown, scale: 1)
                .resizable()
                .frame(width: rect.width, height: rect.height)
                .offset(x: rect.minX, y: rect.minY)
            switch model.tool {
            case .crop: cropOverlay(rect)
            case .redact: redactOverlay(rect)
            case .annotate: annotateOverlay(rect)
            case .adjust, .background: EmptyView()
            }
        }
        .frame(width: canvasSize.width, height: canvasSize.height, alignment: .topLeading)
        .coordinateSpace(name: "canvas")
        .clipped()
    }

    @State private var cropAtDragStart: CGRect?

    private func cropOverlay(_ rect: CGRect) -> some View {
        let box = onCanvas(model.crop, in: rect)
        return ZStack(alignment: .topLeading) {
            // Dim everything outside the crop.
            Path { path in
                path.addRect(rect)
                path.addRect(box)
            }
            .fill(Color.black.opacity(0.45), style: FillStyle(eoFill: true))
            Rectangle()
                .stroke(Color.orange, lineWidth: 2)
                .frame(width: box.width, height: box.height)
                .offset(x: box.minX, y: box.minY)
            // Drag inside to move.
            Rectangle()
                .fill(Color.white.opacity(0.001))
                .frame(width: box.width, height: box.height)
                .offset(x: box.minX, y: box.minY)
                .gesture(DragGesture(coordinateSpace: .named("canvas"))
                    .onChanged { value in
                        let start = cropAtDragStart ?? model.crop
                        cropAtDragStart = start
                        let dx = value.translation.width / rect.width, dy = value.translation.height / rect.height
                        model.crop = model.clampedCrop(start.offsetBy(dx: dx, dy: dy))
                    }
                    .onEnded { _ in cropAtDragStart = nil })
            ForEach(0..<4, id: \.self) { corner in
                let point = [CGPoint(x: box.minX, y: box.minY), CGPoint(x: box.maxX, y: box.minY),
                             CGPoint(x: box.maxX, y: box.maxY), CGPoint(x: box.minX, y: box.maxY)][corner]
                Circle()
                    .fill(Color.orange)
                    .frame(width: 14, height: 14)
                    .position(point)
                    .gesture(DragGesture(coordinateSpace: .named("canvas"))
                        .onChanged { value in
                            let start = cropAtDragStart ?? model.crop
                            cropAtDragStart = start
                            model.dragCorner(corner, from: start, to: normalised(value.location, in: rect))
                        }
                        .onEnded { _ in cropAtDragStart = nil })
            }
        }
    }

    private func redactOverlay(_ rect: CGRect) -> some View {
        ZStack(alignment: .topLeading) {
            Color.white.opacity(0.001)
                .frame(width: rect.width, height: rect.height)
                .offset(x: rect.minX, y: rect.minY)
                .gesture(DragGesture(minimumDistance: 2, coordinateSpace: .named("canvas"))
                    .onChanged { value in
                        let a = normalised(value.startLocation, in: rect), b = normalised(value.location, in: rect)
                        model.drawingBox = CGRect(x: min(a.x, b.x), y: min(a.y, b.y), width: abs(a.x - b.x), height: abs(a.y - b.y))
                    }
                    .onEnded { _ in
                        if let box = model.drawingBox, box.width > 0.005, box.height > 0.005 { model.redactions.append(box) }
                        model.drawingBox = nil
                    })
            ForEach(Array((model.redactions + [model.drawingBox].compactMap { $0 }).enumerated()), id: \.offset) { _, box in
                let shown = onCanvas(box, in: rect)
                Rectangle()
                    .fill(Color.black)
                    .frame(width: shown.width, height: shown.height)
                    .offset(x: shown.minX, y: shown.minY)
                    .allowsHitTesting(false)
            }
        }
    }

    private func annotateOverlay(_ rect: CGRect) -> some View {
        ZStack(alignment: .topLeading) {
            ForEach(Array(model.strokes.enumerated()), id: \.offset) { _, stroke in
                strokePath(stroke, in: rect)
            }
            Color.white.opacity(0.001)
                .frame(width: rect.width, height: rect.height)
                .offset(x: rect.minX, y: rect.minY)
                .gesture(DragGesture(minimumDistance: 0, coordinateSpace: .named("canvas"))
                    .onChanged { value in
                        let point = normalised(value.location, in: rect)
                        let width = CGFloat(model.penWidth) / rect.width
                        if value.translation == .zero || model.strokes.isEmpty || isNewStroke {
                            model.strokes.append(.init(points: [point], color: model.penColor.cgColor, width: width))
                            isNewStroke = false
                        } else {
                            model.strokes[model.strokes.count - 1].points.append(point)
                        }
                    }
                    .onEnded { _ in isNewStroke = true })
        }
    }

    @State private var isNewStroke = true

    private func strokePath(_ stroke: EditorRendering.Stroke, in rect: CGRect) -> some View {
        Path { path in
            let points = stroke.points.map { CGPoint(x: rect.minX + $0.x * rect.width, y: rect.minY + $0.y * rect.height) }
            guard let first = points.first else { return }
            path.move(to: first)
            if points.count == 1 { path.addLine(to: first) }
            for point in points.dropFirst() { path.addLine(to: point) }
        }
        .stroke(Color(cgColor: stroke.color), style: StrokeStyle(lineWidth: stroke.width * rect.width, lineCap: .round, lineJoin: .round))
        .allowsHitTesting(false)
    }

    // MARK: Controls

    @ViewBuilder
    private var controls: some View {
        switch model.tool {
        case .crop: cropControls
        case .background: backgroundControls
        case .redact:
            Text("Drag over anything you want to black out.")
                .font(.callout).foregroundStyle(.secondary)
        case .annotate: annotateControls
        case .adjust: adjustControls
        }
    }

    private var cropControls: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text("Aspect ratio").foregroundStyle(.secondary)
                Picker("", selection: $model.cropAspect) {
                    ForEach(ImageEditorModel.CropAspect.allCases) { Text($0.rawValue).tag($0) }
                }
                .pickerStyle(.segmented)
                .labelsHidden()
            }
            HStack(spacing: 8) {
                Text("W").foregroundStyle(.secondary)
                TextField("", value: Binding(get: { model.cropPixelWidth }, set: { model.cropPixelWidth = $0 }), format: .number)
                    .frame(width: 70)
                Text("H").foregroundStyle(.secondary)
                TextField("", value: Binding(get: { model.cropPixelHeight }, set: { model.cropPixelHeight = $0 }), format: .number)
                    .frame(width: 70)
                    .disabled(model.cropAspect != .free)
                Text("px").foregroundStyle(.secondary)
            }
            .textFieldStyle(.roundedBorder)
        }
        .font(.callout)
    }

    private var backgroundControls: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 6) {
                Text("Background").foregroundStyle(.secondary).frame(width: 82, alignment: .leading)
                ForEach(Array(EditorRendering.Backdrop.presets.enumerated()), id: \.offset) { _, backdrop in
                    Button {
                        model.background.backdrop = backdrop
                    } label: {
                        LinearGradient(colors: [Color(cgColor: backdrop.top), Color(cgColor: backdrop.bottom)],
                                       startPoint: .topLeading, endPoint: .bottomTrailing)
                            .frame(width: 22, height: 22)
                            .clipShape(RoundedRectangle(cornerRadius: 5))
                            .overlay(RoundedRectangle(cornerRadius: 5)
                                .stroke(model.background.backdrop == backdrop ? Color.orange : Color.black.opacity(0.15),
                                        lineWidth: model.background.backdrop == backdrop ? 2 : 1))
                    }
                    .buttonStyle(.plain)
                }
            }
            slider("Padding", value: $model.background.padding, in: 0...0.4)
            slider("Corners", value: $model.background.corners, in: 0...0.2)
            slider("Shadow", value: $model.background.shadow, in: 0...1)
            HStack {
                Text("Ratio").foregroundStyle(.secondary).frame(width: 82, alignment: .leading)
                Picker("", selection: $model.background.ratio) {
                    ForEach(EditorRendering.Ratio.allCases) { Text($0.rawValue).tag($0) }
                }
                .pickerStyle(.segmented)
                .labelsHidden()
            }
        }
        .font(.callout)
    }

    private var annotateControls: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                Text("Colour").foregroundStyle(.secondary).frame(width: 82, alignment: .leading)
                ForEach(ImageEditorModel.PenColor.allCases) { color in
                    Button { model.penColor = color } label: {
                        Circle()
                            .fill(Color(cgColor: color.cgColor))
                            .frame(width: 20, height: 20)
                            .overlay(Circle().stroke(model.penColor == color ? Color.orange : Color.black.opacity(0.2),
                                                     lineWidth: model.penColor == color ? 2.5 : 1))
                    }
                    .buttonStyle(.plain)
                }
            }
            slider("Line", value: $model.penWidth, in: 2...24)
        }
        .font(.callout)
    }

    private var adjustControls: some View {
        VStack(alignment: .leading, spacing: 10) {
            slider("Brightness", value: $model.adjustments.brightness, in: -0.5...0.5)
            slider("Contrast", value: $model.adjustments.contrast, in: 0.5...1.5)
            slider("Saturation", value: $model.adjustments.saturation, in: 0...2)
            HStack {
                Text("Rotate").foregroundStyle(.secondary).frame(width: 82, alignment: .leading)
                Button { model.adjustments.quarterTurns -= 1 } label: { Image(systemName: "rotate.left") }
                Button { model.adjustments.quarterTurns += 1 } label: { Image(systemName: "rotate.right") }
                Button { model.adjustments.flipped.toggle() } label: { Image(systemName: "arrow.left.and.right.righttriangle.left.righttriangle.right") }
                    .help("Flip horizontally")
            }
        }
        .font(.callout)
    }

    private func slider(_ title: String, value: Binding<Double>, in range: ClosedRange<Double>) -> some View {
        HStack {
            Text(title).foregroundStyle(.secondary).frame(width: 82, alignment: .leading)
            Slider(value: value, in: range)
        }
    }
}

import AppKit
import CoreImage
import UniformTypeIdentifiers

/// The editors' image work, kept free of UI so it can run off the main thread and be tested.
/// Rectangles and points are normalised (0…1) with a top-left origin, so the same edits apply to
/// the small preview and the full-size image.
enum EditorRendering {

    // MARK: Shared

    static func context(width: Int, height: Int) -> CGContext? {
        CGContext(data: nil, width: max(1, width), height: max(1, height), bitsPerComponent: 8, bytesPerRow: 0,
                  space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
    }

    /// A normalised top-left rect in pixels, bottom-left origin (for drawing into a CGContext).
    static func pixelRect(_ rect: CGRect, width: Int, height: Int) -> CGRect {
        CGRect(x: rect.minX * CGFloat(width), y: (1 - rect.maxY) * CGFloat(height),
               width: rect.width * CGFloat(width), height: rect.height * CGFloat(height))
    }

    /// A smaller copy for previews.
    static func preview(of image: CGImage, maxSide: Int) -> CGImage {
        FileConverter.scaledDown(image, maxSide: maxSide) ?? image
    }

    // MARK: Crop

    static func crop(_ image: CGImage, to rect: CGRect) -> CGImage? {
        let pixels = CGRect(x: rect.minX * CGFloat(image.width), y: rect.minY * CGFloat(image.height),
                            width: rect.width * CGFloat(image.width), height: rect.height * CGFloat(image.height)).integral
        return image.cropping(to: pixels)
    }

    // MARK: Redact

    static func redact(_ image: CGImage, boxes: [CGRect]) -> CGImage? {
        guard let context = context(width: image.width, height: image.height) else { return nil }
        context.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
        context.setFillColor(CGColor(gray: 0, alpha: 1))
        for box in boxes { context.fill(pixelRect(box, width: image.width, height: image.height)) }
        return context.makeImage()
    }

    // MARK: Annotate

    struct Stroke: Equatable {
        var points: [CGPoint]
        var color: CGColor
        /// Line width as a fraction of the image's width.
        var width: CGFloat

        static func == (a: Stroke, b: Stroke) -> Bool { a.points == b.points && a.width == b.width && a.color == b.color }
    }

    static func annotate(_ image: CGImage, strokes: [Stroke]) -> CGImage? {
        guard let context = context(width: image.width, height: image.height) else { return nil }
        let w = CGFloat(image.width), h = CGFloat(image.height)
        context.draw(image, in: CGRect(x: 0, y: 0, width: w, height: h))
        context.setLineCap(.round)
        context.setLineJoin(.round)
        for stroke in strokes where !stroke.points.isEmpty {
            context.setStrokeColor(stroke.color)
            context.setLineWidth(max(1, stroke.width * w))
            let points = stroke.points.map { CGPoint(x: $0.x * w, y: (1 - $0.y) * h) }
            context.beginPath()
            context.move(to: points[0])
            if points.count == 1 { context.addLine(to: points[0]) }
            for point in points.dropFirst() { context.addLine(to: point) }
            context.strokePath()
        }
        return context.makeImage()
    }

    // MARK: Adjust

    struct Adjustments: Equatable {
        var brightness: Double = 0      // -0.5…0.5
        var contrast: Double = 1        // 0.5…1.5
        var saturation: Double = 1      // 0…2
        var quarterTurns: Int = 0       // clockwise
        var flipped = false
    }

    private static let ciContext = CIContext(options: [.useSoftwareRenderer: false])

    static func adjust(_ image: CGImage, _ settings: Adjustments) -> CGImage? {
        var picture = CIImage(cgImage: image)
        let controls = CIFilter(name: "CIColorControls")
        controls?.setValue(picture, forKey: kCIInputImageKey)
        controls?.setValue(settings.brightness, forKey: kCIInputBrightnessKey)
        controls?.setValue(settings.contrast, forKey: kCIInputContrastKey)
        controls?.setValue(settings.saturation, forKey: kCIInputSaturationKey)
        picture = controls?.outputImage ?? picture

        let orientations: [CGImagePropertyOrientation] = settings.flipped
            ? [.upMirrored, .rightMirrored, .downMirrored, .leftMirrored]
            : [.up, .right, .down, .left]
        picture = picture.oriented(orientations[((settings.quarterTurns % 4) + 4) % 4])
        return ciContext.createCGImage(picture, from: picture.extent)
    }

    // MARK: Background

    struct Backdrop: Equatable {
        let top: CGColor
        let bottom: CGColor

        static func == (a: Backdrop, b: Backdrop) -> Bool { a.top == b.top && a.bottom == b.bottom }

        static func rgb(_ r: CGFloat, _ g: CGFloat, _ b: CGFloat) -> CGColor {
            CGColor(srgbRed: r / 255, green: g / 255, blue: b / 255, alpha: 1)
        }

        static let presets: [Backdrop] = [
            Backdrop(top: rgb(255, 196, 70), bottom: rgb(236, 64, 100)),     // tangerine
            Backdrop(top: rgb(255, 128, 171), bottom: rgb(139, 92, 246)),    // pink to violet
            Backdrop(top: rgb(56, 189, 248), bottom: rgb(99, 102, 241)),     // sky to indigo
            Backdrop(top: rgb(52, 211, 153), bottom: rgb(13, 148, 136)),     // mint to teal
            Backdrop(top: rgb(253, 224, 71), bottom: rgb(249, 115, 22)),     // lemon to orange
            Backdrop(top: rgb(71, 85, 105), bottom: rgb(15, 23, 42)),        // slate
            Backdrop(top: rgb(255, 255, 255), bottom: rgb(255, 255, 255)),   // white
            Backdrop(top: rgb(243, 244, 246), bottom: rgb(243, 244, 246)),   // light grey
            Backdrop(top: rgb(254, 243, 199), bottom: rgb(254, 243, 199)),   // cream
            Backdrop(top: rgb(17, 24, 39), bottom: rgb(17, 24, 39)),         // near black
        ]
    }

    enum Ratio: String, CaseIterable, Identifiable {
        case auto = "Auto", square = "1:1", wide = "16:9", portrait = "4:5"
        var id: String { rawValue }
        var value: CGFloat? {
            switch self {
            case .auto: return nil
            case .square: return 1
            case .wide: return 16.0 / 9.0
            case .portrait: return 4.0 / 5.0
            }
        }
    }

    struct BackgroundSettings: Equatable {
        var backdrop = Backdrop.presets[0]
        /// Space around the image, as a fraction of its longest side.
        var padding: Double = 0.12
        /// Corner radius, as a fraction of its shortest side.
        var corners: Double = 0.04
        /// Shadow strength, 0…1.
        var shadow: Double = 0.5
        var ratio: Ratio = .auto
    }

    /// The image on a backdrop with padding, rounded corners and a soft shadow.
    static func background(_ image: CGImage, _ settings: BackgroundSettings) -> CGImage? {
        let w = CGFloat(image.width), h = CGFloat(image.height)
        let pad = (max(w, h) * settings.padding).rounded()
        var canvas = CGSize(width: w + 2 * pad, height: h + 2 * pad)
        if let ratio = settings.ratio.value {
            if canvas.width / canvas.height < ratio {
                canvas.width = canvas.height * ratio
            } else {
                canvas.height = canvas.width / ratio
            }
        }
        guard let context = context(width: Int(canvas.width), height: Int(canvas.height)) else { return nil }
        let bounds = CGRect(origin: .zero, size: canvas)

        // Backdrop: a top-to-bottom gradient (or a single colour).
        if let gradient = CGGradient(colorsSpace: CGColorSpace(name: CGColorSpace.sRGB),
                                     colors: [settings.backdrop.top, settings.backdrop.bottom] as CFArray,
                                     locations: [0, 1]) {
            context.drawLinearGradient(gradient, start: CGPoint(x: 0, y: canvas.height),
                                       end: CGPoint(x: canvas.width, y: 0), options: [])
        } else {
            context.setFillColor(settings.backdrop.top)
            context.fill(bounds)
        }

        let frame = CGRect(x: ((canvas.width - w) / 2).rounded(), y: ((canvas.height - h) / 2).rounded(), width: w, height: h)
        let radius = min(w, h) * settings.corners
        let shape = CGPath(roundedRect: frame, cornerWidth: radius, cornerHeight: radius, transform: nil)

        if settings.shadow > 0 {
            context.saveGState()
            context.setShadow(offset: CGSize(width: 0, height: -max(w, h) * 0.012 * settings.shadow),
                              blur: max(w, h) * 0.05 * settings.shadow,
                              color: CGColor(gray: 0, alpha: 0.45 * settings.shadow))
            context.addPath(shape)
            context.setFillColor(CGColor(gray: 1, alpha: 1))
            context.fillPath()
            context.restoreGState()
        }
        context.saveGState()
        context.addPath(shape)
        context.clip()
        context.draw(image, in: frame)
        context.restoreGState()
        return context.makeImage()
    }
}

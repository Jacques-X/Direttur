import AppKit
import CoreGraphics

enum ScreenHelper {

    /// Height of the primary screen (the one containing the menu bar, origin (0,0)),
    /// used as the flip axis between CG/AX (top-left) and Cocoa (bottom-left) coordinates.
    /// Returns 0 when no screens are attached (clamshell edge cases) instead of crashing.
    private static var primaryScreenHeight: CGFloat {
        NSScreen.screens.first?.frame.height ?? 0
    }

    /// Returns the screen whose visible frame overlaps the most with the given AX-coordinate rect.
    /// When a window straddles two displays, this correctly picks the one with the larger overlap.
    static func screen(containingAXRect axRect: CGRect) -> NSScreen {
        let quartzRect = axToQuartz(rect: axRect)
        return NSScreen.screens.max(by: {
            intersectionArea($0.frame, quartzRect) < intersectionArea($1.frame, quartzRect)
        }) ?? NSScreen.main ?? NSScreen()
    }

    /// The screen whose frame contains a point in Quartz/NS space (bottom-left origin), if any.
    static func screen(containing point: CGPoint) -> NSScreen? {
        NSScreen.screens.first { $0.frame.contains(point) }
    }

    // MARK: - Coordinate conversion

    /// Convert an AX/CG-space point (top-left origin) to Quartz/NS space (bottom-left origin).
    /// Also valid for CGEvent.location, which uses the same top-left global space as AX.
    static func axToQuartz(point: CGPoint) -> CGPoint {
        CGPoint(x: point.x, y: primaryScreenHeight - point.y)
    }

    /// Convert a Quartz/NSScreen rect to AX space.
    static func quartzToAX(rect: CGRect) -> CGRect { flipped(rect) }

    /// Convert an AX-space rect to Quartz space.
    static func axToQuartz(rect: CGRect) -> CGRect { flipped(rect) }

    /// Flipping around the primary screen's height is its own inverse, so one formula serves both directions.
    private static func flipped(_ rect: CGRect) -> CGRect {
        CGRect(x: rect.minX, y: primaryScreenHeight - rect.maxY, width: rect.width, height: rect.height)
    }

    // MARK: - Private helpers

    /// Returns the area (in points²) of the intersection between a screen frame and a window rect.
    private static func intersectionArea(_ frame: CGRect, _ rect: CGRect) -> CGFloat {
        let intersection = frame.intersection(rect)
        guard !intersection.isNull else { return 0 }
        return intersection.width * intersection.height
    }
}

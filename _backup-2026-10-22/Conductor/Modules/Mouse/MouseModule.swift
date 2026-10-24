import CoreGraphics
import Foundation

/// Mouse customisation module. Handles smooth scrolling and button remapping.
final class MouseModule: EventConsumer {

    // Written on main (update), read on the tap thread (handle).
    private let lock = NSLock()
    private var config: MouseConfig
    private let scrollTransformer: ScrollTransformer
    private let buttonMapper = ButtonMapper()

    init(config: MouseConfig) {
        self.config = config
        self.scrollTransformer = ScrollTransformer(
            config: config.smoothScrolling,
            direction: config.scrollDirection
        )
        buttonMapper.update(mappings: config.gestureMappings, legacyMappings: config.buttonMappings)
    }

    func update(config: MouseConfig) {
        lock.withLock { self.config = config }
        scrollTransformer.update(config: config.smoothScrolling, direction: config.scrollDirection)
        buttonMapper.update(mappings: config.gestureMappings, legacyMappings: config.buttonMappings)
    }

    // MARK: - EventConsumer

    func handle(proxy: CGEventTapProxy, type: CGEventType, event: CGEvent) -> Unmanaged<CGEvent>? {
        guard lock.withLock({ config.enabled }) else { return Unmanaged.passUnretained(event) }

        switch type {
        case .scrollWheel:
            if let result = scrollTransformer.handle(event: event) {
                return Unmanaged.passUnretained(result)
            }
            return nil  // suppressed

        case .keyDown, .keyUp, .otherMouseDown, .otherMouseDragged, .otherMouseUp:
            if let result = buttonMapper.handle(event: event) {
                return Unmanaged.passUnretained(result)
            }
            return nil  // suppressed

        default:
            return Unmanaged.passUnretained(event)
        }
    }
}

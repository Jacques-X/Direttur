import Foundation

/// Optional access to raw trackpad touches through Apple's private MultitouchSupport framework.
///
/// The framework is loaded at runtime with dlopen, so Conductor still launches if a macOS update
/// removes or changes it; `start` then returns false and `unavailableReason` says why.
/// The touch record layout (96-byte stride, normalized x at byte 32) matches the long-standing
/// community-documented layout. Frames with implausible values are ignored.
final class MultitouchBridge {

    static let shared = MultitouchBridge()

    struct Frame {
        let fingers: Int
        /// Average horizontal position of all touches, 0 (left edge) to 1 (right edge).
        let centroidX: Double
        /// Average vertical position, 0 (nearest the user) to 1 (far edge).
        let centroidY: Double
        let timestamp: Double
    }

    private typealias Callback = @convention(c) (UnsafeMutableRawPointer?, UnsafeMutableRawPointer?, Int32, Double, Int32) -> Int32
    private typealias CreateListFunction = @convention(c) () -> UnsafeMutableRawPointer?
    private typealias RegisterFunction = @convention(c) (UnsafeMutableRawPointer, Callback) -> Void
    private typealias DeviceStartFunction = @convention(c) (UnsafeMutableRawPointer, Int32) -> Void
    private typealias DeviceStopFunction = @convention(c) (UnsafeMutableRawPointer) -> Void

    private static let touchStride = 96
    private static let normalizedXOffset = 32
    private static let normalizedYOffset = 36

    private let lock = NSLock()
    private var handler: ((Frame) -> Void)?

    private var createList: CreateListFunction?
    private var registerCallback: RegisterFunction?
    private var unregisterCallback: RegisterFunction?
    private var deviceStart: DeviceStartFunction?
    private var deviceStop: DeviceStopFunction?

    private var deviceList: CFArray?
    private var devices: [UnsafeMutableRawPointer] = []

    private(set) var unavailableReason: String?

    private init() {}

    var isRunning: Bool { !devices.isEmpty }

    // MARK: - Lifecycle

    /// Starts delivering touch frames on a private thread. Returns false if unavailable.
    @discardableResult
    func start(handler: @escaping (Frame) -> Void) -> Bool {
        guard loadSymbols() else { return false }
        lock.withLock { self.handler = handler }
        guard devices.isEmpty else { return true }

        guard let listPointer = createList?() else {
            unavailableReason = "No trackpad was found."
            return false
        }
        let list = Unmanaged<CFArray>.fromOpaque(listPointer).takeRetainedValue()
        deviceList = list

        for index in 0..<CFArrayGetCount(list) {
            guard let value = CFArrayGetValueAtIndex(list, index) else { continue }
            let device = UnsafeMutableRawPointer(mutating: value)
            registerCallback?(device, MultitouchBridge.callback)
            deviceStart?(device, 0)
            devices.append(device)
        }
        if devices.isEmpty {
            unavailableReason = "No trackpad was found."
            return false
        }
        unavailableReason = nil
        return true
    }

    func stop() {
        for device in devices {
            unregisterCallback?(device, MultitouchBridge.callback)
            deviceStop?(device)
        }
        devices.removeAll()
        deviceList = nil
        lock.withLock { handler = nil }
    }

    // MARK: - Symbols

    private func loadSymbols() -> Bool {
        if createList != nil { return true }
        let path = "/System/Library/PrivateFrameworks/MultitouchSupport.framework/MultitouchSupport"
        guard let library = dlopen(path, RTLD_LAZY) else {
            unavailableReason = "The trackpad framework could not be loaded on this version of macOS."
            return false
        }
        guard let list = dlsym(library, "MTDeviceCreateList"),
              let register = dlsym(library, "MTRegisterContactFrameCallback"),
              let unregister = dlsym(library, "MTUnregisterContactFrameCallback"),
              let start = dlsym(library, "MTDeviceStart"),
              let stop = dlsym(library, "MTDeviceStop")
        else {
            unavailableReason = "The trackpad framework changed in this version of macOS."
            return false
        }
        createList = unsafeBitCast(list, to: CreateListFunction.self)
        registerCallback = unsafeBitCast(register, to: RegisterFunction.self)
        unregisterCallback = unsafeBitCast(unregister, to: RegisterFunction.self)
        deviceStart = unsafeBitCast(start, to: DeviceStartFunction.self)
        deviceStop = unsafeBitCast(stop, to: DeviceStopFunction.self)
        return true
    }

    // MARK: - Callback (runs on a private multitouch thread)

    private static let callback: Callback = { _, touches, count, timestamp, _ in
        MultitouchBridge.shared.receive(touches: touches, count: Int(count), timestamp: timestamp)
        return 0
    }

    private func receive(touches: UnsafeMutableRawPointer?, count: Int, timestamp: Double) {
        guard let handler = lock.withLock({ self.handler }) else { return }
        guard count >= 0, count <= 16 else { return }

        var centroid = 0.0
        var centroidY = 0.5
        if count > 0 {
            guard let touches else { return }
            var sum = 0.0
            var sumY = 0.0
            for index in 0..<count {
                let x = Double(touches.load(
                    fromByteOffset: index * Self.touchStride + Self.normalizedXOffset, as: Float.self))
                let y = Double(touches.load(
                    fromByteOffset: index * Self.touchStride + Self.normalizedYOffset, as: Float.self))
                guard x > -0.2, x < 1.2, y > -0.2, y < 1.2 else { return }   // layout sanity check
                sum += x
                sumY += y
            }
            centroid = sum / Double(count)
            centroidY = sumY / Double(count)
        }
        handler(Frame(fingers: count, centroidX: centroid, centroidY: centroidY, timestamp: timestamp))
    }
}

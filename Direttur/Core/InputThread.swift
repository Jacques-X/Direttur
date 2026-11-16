import Foundation

/// Somewhere to run input work: the real input thread in the app, a manual fake in tests.
protocol InputScheduling: AnyObject {
    /// Runs `block` soon on the input thread.
    func perform(_ block: @escaping () -> Void)
    /// Runs `block` on the input thread after `delay` seconds.
    func schedule(after delay: TimeInterval, _ block: @escaping () -> Void)
}

/// The thread that runs the event tap, and everything that has to share its timing
/// (tap-hold timers, state resets).
///
/// The tap used to sit on the main run loop, so every keystroke and click on the system waited
/// behind window moves, Accessibility calls and SwiftUI work, and macOS switched the tap off
/// whenever the main thread stalled for too long. On its own thread, input keeps flowing while
/// the main thread is busy. Modules still hand window work back to the main thread.
final class InputThread: InputScheduling, @unchecked Sendable {

    static let shared = InputThread()

    /// The input thread's run loop. Adding and removing sources and timers from other threads is safe.
    let runLoop: CFRunLoop

    private final class Box: @unchecked Sendable { var loop: CFRunLoop? }

    private init() {
        let box = Box()
        let ready = DispatchSemaphore(value: 0)
        let thread = Thread {
            box.loop = CFRunLoopGetCurrent()
            // A run loop with no sources returns at once; this port keeps it alive forever.
            RunLoop.current.add(NSMachPort(), forMode: .default)
            ready.signal()
            while true {
                _ = RunLoop.current.run(mode: .default, before: .distantFuture)
            }
        }
        thread.name = "com.jacquesx.direttur.input"
        thread.qualityOfService = .userInteractive
        thread.start()
        ready.wait()
        runLoop = box.loop!
    }

    func perform(_ block: @escaping () -> Void) {
        CFRunLoopPerformBlock(runLoop, CFRunLoopMode.commonModes.rawValue, block)
        CFRunLoopWakeUp(runLoop)
    }

    func schedule(after delay: TimeInterval, _ block: @escaping () -> Void) {
        let timer = CFRunLoopTimerCreateWithHandler(
            kCFAllocatorDefault, CFAbsoluteTimeGetCurrent() + max(0, delay), 0, 0, 0
        ) { _ in block() }
        CFRunLoopAddTimer(runLoop, timer, .commonModes)
        CFRunLoopWakeUp(runLoop)
    }
}

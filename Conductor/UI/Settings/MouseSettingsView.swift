import CoreGraphics
import SwiftUI

/// The mouse part of the Input pane: smooth scrolling and scroll direction. What the extra buttons
/// do is set with the rest of the shortcuts.
struct MouseSettingsView: View {

    @EnvironmentObject var prefs: PreferencesStore

    var body: some View {
        ModuleSwitchSection(module: .mouse,
                            detail: "Smooths the scroll wheel and sets its direction.")
        Group {
            smoothScrollingSection
            if prefs.config.mouse.smoothScrolling.enabled { tryScrollingSection }
            scrollDirectionSection
        }
        .moduleContent(isOn: prefs.config.mouse.enabled)
    }

    // MARK: - Scrolling

    private var smoothScrollingSection: some View {
        Section("Smooth Scrolling") {
            Toggle("Smooth scrolling (mouse wheel only)", isOn: Binding(
                get: { prefs.config.mouse.smoothScrolling.enabled },
                set: { prefs.config.mouse.smoothScrolling.enabled = $0; prefs.persist() }
            ))
            Hint("Trackpads are already smooth and are left alone.")

            if prefs.config.mouse.smoothScrolling.enabled {
                HStack {
                    Text("Speed")
                    Slider(
                        value: Binding(
                            get: { prefs.config.mouse.smoothScrolling.speedMultiplier },
                            set: { prefs.config.mouse.smoothScrolling.speedMultiplier = $0; prefs.persist() }
                        ),
                        in: 0.5...3.0,
                        step: 0.1
                    )
                    Text(String(format: "%.1f×", prefs.config.mouse.smoothScrolling.speedMultiplier))
                        .monospacedDigit()
                        .frame(width: 40, alignment: .trailing)
                }

                HStack {
                    Text("Momentum")
                    Slider(
                        value: Binding(
                            get: { prefs.config.mouse.smoothScrolling.decayFactor },
                            set: { prefs.config.mouse.smoothScrolling.decayFactor = $0; prefs.persist() }
                        ),
                        in: 0.7...0.98,
                        step: 0.01
                    )
                    Text(String(format: "%.2f", prefs.config.mouse.smoothScrolling.decayFactor))
                        .monospacedDigit()
                        .frame(width: 40, alignment: .trailing)
                }
                Hint("Higher momentum keeps scrolling longer after you stop turning the wheel.")
            }
        }
    }

    private var tryScrollingSection: some View {
        Section("Try It") {
            ScrollView {
                VStack(alignment: .leading, spacing: 12) {
                    ForEach(1...30, id: \.self) { row in
                        Text("Scroll test · Line \(row)").frame(maxWidth: .infinity, alignment: .leading)
                    }
                }.padding()
            }
            .frame(height: 130)
            .background(Color(nsColor: .controlBackgroundColor))
            .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
        }
    }

    private var scrollDirectionSection: some View {
        Section("Scroll Direction") {
            Toggle("Override the system scroll direction for the mouse", isOn: Binding(
                get: { prefs.config.mouse.scrollDirection.overrideSystem },
                set: { prefs.config.mouse.scrollDirection.overrideSystem = $0; prefs.persist() }
            ))
            if prefs.config.mouse.scrollDirection.overrideSystem {
                Picker("Direction", selection: Binding(
                    get: { prefs.config.mouse.scrollDirection.natural },
                    set: { prefs.config.mouse.scrollDirection.natural = $0; prefs.persist() }
                )) {
                    Text("Natural (content follows finger)").tag(true)
                    Text("Traditional (scroll bar follows wheel)").tag(false)
                }
                .pickerStyle(.radioGroup)
            }
        }
    }
}

enum RecordedMouseInput: Equatable {
    case mouseButton(Int)
    case keyCombo(HotkeyParser.Combo)

    var id: String {
        switch self {
        case .mouseButton(let button):
            return "button:\(button)"
        case .keyCombo(let combo):
            let modifiers = combo.flags.modifierStrings.joined(separator: "+")
            return "key:\(combo.keyCode):\(modifiers)"
        }
    }
}

@MainActor
final class MouseButtonRecorder: ObservableObject {

    @Published var errorMessage: String?
    private var isBypassingRemaps = false
    private var captureTimeout: Timer?
    @Published private(set) var recordingID: String?
    @Published private(set) var isRecordingForNewMapping = false

    private var tap: CFMachPort?
    private var runLoopSource: CFRunLoopSource?
    private var onCapture: ((RecordedMouseInput) -> Void)?

    func isRecording(for id: String) -> Bool {
        recordingID == id
    }

    func start(currentID: String, onCapture: @escaping (RecordedMouseInput) -> Void) {
        start(recordingID: currentID, isNewMapping: false, onCapture: onCapture)
    }

    func startForNewMapping(onCapture: @escaping (RecordedMouseInput) -> Void) {
        start(recordingID: nil, isNewMapping: true, onCapture: onCapture)
    }

    func cancel() {
        captureTimeout?.invalidate()
        captureTimeout = nil
        if isBypassingRemaps { EventBus.shared.endInputRecording(); isBypassingRemaps = false }
        stopTap()
        recordingID = nil
        isRecordingForNewMapping = false
        onCapture = nil
    }

    private func start(recordingID: String?, isNewMapping: Bool, onCapture: @escaping (RecordedMouseInput) -> Void) {
        cancel()
        self.recordingID = recordingID
        self.isRecordingForNewMapping = isNewMapping
        self.onCapture = onCapture
        errorMessage = nil
        EventBus.shared.beginInputRecording()
        isBypassingRemaps = true
        startTap()
        if tap != nil {
            captureTimeout = Timer.scheduledTimer(withTimeInterval: 15, repeats: false) { [weak self] _ in
                Task { @MainActor in self?.cancel() }
            }
        }
    }

    private func startTap() {
        let mask = CGEventMask(1 << CGEventType.otherMouseDown.rawValue)
            | CGEventMask(1 << CGEventType.keyDown.rawValue)
        let refcon = Unmanaged.passUnretained(self).toOpaque()
        tap = CGEvent.tapCreate(
            tap: .cghidEventTap,
            place: .headInsertEventTap,
            options: .listenOnly,
            eventsOfInterest: mask,
            callback: { _, type, event, refcon in
                guard event.getIntegerValueField(EventBus.syntheticMarkerField) != 1 else { return Unmanaged.passUnretained(event) }
                guard let refcon else {
                    return Unmanaged.passUnretained(event)
                }
                let input: RecordedMouseInput
                switch type {
                case .otherMouseDown:
                    let button = Int(event.getIntegerValueField(.mouseEventButtonNumber))
                    input = .mouseButton(button)
                case .keyDown:
                    input = .keyCombo(HotkeyParser.Combo(
                        keyCode: CGKeyCode(event.getIntegerValueField(.keyboardEventKeycode)),
                        flags: event.flags
                    ))
                default:
                    return Unmanaged.passUnretained(event)
                }
                let recorder = Unmanaged<MouseButtonRecorder>.fromOpaque(refcon).takeUnretainedValue()
                Task { @MainActor in
                    recorder.capture(input: input)
                }
                return Unmanaged.passUnretained(event)
            },
            userInfo: refcon
        )

        guard let tap else {
            cancel()
            errorMessage = "Could not start input capture. Check Input Monitoring permission and try again."
            return
        }

        runLoopSource = CFMachPortCreateRunLoopSource(kCFAllocatorDefault, tap, 0)
        if let runLoopSource {
            CFRunLoopAddSource(CFRunLoopGetMain(), runLoopSource, .commonModes)
        }
        CGEvent.tapEnable(tap: tap, enable: true)
    }

    private func capture(input: RecordedMouseInput) {
        let callback = onCapture
        cancel()
        callback?(input)
    }

    private func stopTap() {
        if let tap {
            CGEvent.tapEnable(tap: tap, enable: false)
            CFMachPortInvalidate(tap)
        }
        if let runLoopSource {
            CFRunLoopRemoveSource(CFRunLoopGetMain(), runLoopSource, .commonModes)
        }
        tap = nil
        runLoopSource = nil
    }

}

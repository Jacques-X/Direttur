import CoreGraphics
import SwiftUI

struct MouseSettingsView: View {

    @EnvironmentObject var prefs: PreferencesStore
    @StateObject private var buttonRecorder = MouseButtonRecorder()
    @State private var pendingMapping: MouseGestureMapping?
    @State private var replacedMappingID: String?
    @State private var showingConflict = false
    @State private var conflictMessage = ""

    var body: some View {
        Form {
            Section("Module") {
                Toggle("Enable mouse customisation", isOn: Binding(
                    get: { prefs.config.mouse.enabled },
                    set: { prefs.config.mouse.enabled = $0; prefs.persist() }
                ))
            }

            Section("Smooth Scrolling") {
                Toggle("Smooth scrolling (mouse wheel only)", isOn: Binding(
                    get: { prefs.config.mouse.smoothScrolling.enabled },
                    set: { prefs.config.mouse.smoothScrolling.enabled = $0; prefs.persist() }
                ))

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
                            .frame(width: 36)
                    }

                    HStack {
                        Text("Scroll momentum")
                        Slider(
                            value: Binding(
                                get: { prefs.config.mouse.smoothScrolling.decayFactor },
                                set: { prefs.config.mouse.smoothScrolling.decayFactor = $0; prefs.persist() }
                            ),
                            in: 0.7...0.98,
                            step: 0.01
                        )
                        Text(String(format: "%.2f", prefs.config.mouse.smoothScrolling.decayFactor))
                            .frame(width: 36)
                    }
                }
            }

            Section("Try Scrolling") {
                Text("Higher momentum keeps scrolling longer after you stop turning the wheel.")
                    .font(.caption).foregroundStyle(.secondary)
                ScrollView {
                    VStack(alignment: .leading, spacing: 12) {
                        ForEach(1...30, id: \.self) { row in
                            Text("Scroll test · Line \(row)").frame(maxWidth: .infinity, alignment: .leading)
                        }
                    }.padding()
                }.frame(height: 130).background(Color(nsColor: .controlBackgroundColor))
            }

            Section("Scroll Direction") {
                Toggle("Override system scroll direction for mouse", isOn: Binding(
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

            Section("Button Gestures") {
                ForEach($prefs.config.mouse.gestureMappings) { $mapping in
                    DisclosureGroup(mapping.triggerDisplayName) {
                        HStack {
                            Text("Trigger")
                            Spacer()
                            Text(buttonRecorder.isRecording(for: mapping.id) ? "Press a mouse button..." : mapping.triggerDisplayName)
                                .foregroundStyle(buttonRecorder.isRecording(for: mapping.id) ? .orange : .secondary)
                            Button(buttonRecorder.isRecording(for: mapping.id) ? "Cancel" : "Use Next Pressed Input") {
                                if buttonRecorder.isRecording(for: mapping.id) {
                                    buttonRecorder.cancel()
                                } else {
                                    buttonRecorder.start(currentID: mapping.id) { detectedInput in
                                        var candidate = mapping
                                        candidate.apply(trigger: detectedInput)
                                        propose(candidate, replacing: mapping.id)
                                    }
                                }
                            }
                        }
                        if mapping.isKeyboardTrigger {
                            Text("This trigger is a keyboard shortcut emitted by the mouse. Click actions are supported; hold and drag gestures need a real mouse-button event.")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }

                        Picker("Preset", selection: $mapping.preset) {
                            ForEach(MouseGesturePreset.allCases, id: \.self) { preset in
                                Text(preset.displayName).tag(preset)
                            }
                        }
                        .onChange(of: mapping.preset) { preset in
                            let trigger = mapping.triggerInput
                            mapping = MouseGestureMapping.preset(preset, button: mapping.button)
                            mapping.apply(trigger: trigger)
                            prefs.persist()
                        }
                        actionPicker("Click", selection: $mapping.clickAction)
                        if !mapping.isKeyboardTrigger {
                            actionPicker("Hold", selection: $mapping.holdAction)
                            actionPicker("Drag Left", selection: $mapping.leftAction)
                            actionPicker("Drag Right", selection: $mapping.rightAction)
                            actionPicker("Drag Up", selection: $mapping.upAction)
                            actionPicker("Drag Down", selection: $mapping.downAction)
                            HStack {
                                Text("Drag threshold")
                                Slider(value: $mapping.dragThresholdPx, in: 8...80, step: 1)
                                Text("\(Int(mapping.dragThresholdPx)) px")
                            }
                        }
                        Button("Remove", role: .destructive) {
                            prefs.config.mouse.gestureMappings.removeAll { $0.id == mapping.id }
                            prefs.persist()
                        }
                    }
                    .onChange(of: mapping) { _ in prefs.persist() }
                }

                Button("Add button gesture…") {
                    addGestureForNextAvailableButton()
                    prefs.persist()
                }

                Button(buttonRecorder.isRecordingForNewMapping ? "Cancel button capture" : "Add from next pressed button…") {
                    if buttonRecorder.isRecordingForNewMapping {
                        buttonRecorder.cancel()
                    } else {
                        buttonRecorder.startForNewMapping { detectedInput in
                            var mapping = MouseGestureMapping.preset(.spacesAndMissionControl, button: nextPlaceholderButton())
                            mapping.apply(trigger: detectedInput)
                            propose(mapping, replacing: nil)
                        }
                    }
                }

                if buttonRecorder.isRecordingForNewMapping {
                    Text("Press the mouse button you want Conductor to configure. If the mouse sends a keyboard shortcut, Conductor will record that shortcut instead.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
        }
        .formStyle(.grouped)
        .padding()
        .onDisappear { buttonRecorder.cancel() }
        .alert("Review Input Assignment", isPresented: $showingConflict) {
            Button("Cancel", role: .cancel) { pendingMapping = nil; replacedMappingID = nil }
            Button("Save Assignment") { commitPendingMapping() }
        } message: { Text(conflictMessage) }
        .alert("Input Capture Failed", isPresented: Binding(
            get: { buttonRecorder.errorMessage != nil },
            set: { if !$0 { buttonRecorder.errorMessage = nil } }
        )) { Button("OK") { buttonRecorder.errorMessage = nil } }
        message: { Text(buttonRecorder.errorMessage ?? "") }
    }

    private func actionPicker(_ title: String, selection: Binding<MouseButtonAction>) -> some View {
        Picker(title, selection: selection) {
            ForEach(MouseButtonAction.allCases, id: \.self) { action in
                Text(action.displayName).tag(action)
            }
        }
    }

    private func addGestureForNextAvailableButton() {
        prefs.config.mouse.gestureMappings.append(.preset(.spacesAndMissionControl, button: nextPlaceholderButton()))
    }

    private func nextPlaceholderButton() -> Int {
        let usedButtons = Set(prefs.config.mouse.gestureMappings.map { $0.button })
        return (3...20).first { !usedButtons.contains($0) } ?? 3
    }

    private func propose(_ mapping: MouseGestureMapping, replacing oldID: String?) {
        pendingMapping = mapping
        replacedMappingID = oldID
        let collision = prefs.config.mouse.gestureMappings.contains { $0.id == mapping.id && $0.id != oldID }
        var candidate = prefs.config
        candidate.mouse.gestureMappings.removeAll { $0.id == mapping.id || $0.id == oldID }
        candidate.mouse.gestureMappings.append(mapping)
        let warnings = candidate.inputWarnings
        if collision || !warnings.isEmpty {
            conflictMessage = (collision ? "This input already has a mouse mapping. Saving will replace it.\n\n" : "") + warnings.joined(separator: "\n\n")
            showingConflict = true
        } else { commitPendingMapping() }
    }

    private func commitPendingMapping() {
        guard let mapping = pendingMapping else { return }
        prefs.config.mouse.gestureMappings.removeAll { $0.id == mapping.id || $0.id == replacedMappingID }
        prefs.config.mouse.gestureMappings.append(mapping)
        prefs.config.mouse.gestureMappings.sort { $0.triggerDisplayName < $1.triggerDisplayName }
        pendingMapping = nil
        replacedMappingID = nil
        prefs.persist()
    }

}

private enum RecordedMouseInput: Equatable {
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

private extension MouseGestureMapping {
    var triggerInput: RecordedMouseInput {
        if let combo = triggerCombo {
            return .keyCombo(combo)
        }
        return .mouseButton(button)
    }

    mutating func apply(trigger: RecordedMouseInput) {
        switch trigger {
        case .mouseButton(let button):
            self.button = button
            self.triggerKeyCode = nil
            self.triggerModifiers = nil
        case .keyCombo(let combo):
            self.triggerKeyCode = Int(combo.keyCode)
            self.triggerModifiers = combo.flags.modifierStrings
        }
    }
}

@MainActor
private final class MouseButtonRecorder: ObservableObject {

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

import SwiftUI
import AppKit
import XToolsKit

// MARK: - What the editor offers

/// When a shortcut fires.
enum TriggerKind: String, CaseIterable, Identifiable {
    case key, sequence, mouse

    var id: String { rawValue }

    var title: String {
        switch self {
        case .key: return "A key or shortcut"
        case .sequence: return "A key sequence"
        case .mouse: return "A mouse button"
        }
    }

    init(_ trigger: BindingTrigger) {
        switch trigger {
        case .key, .gesture(.key, _, _): self = .key
        case .sequence: self = .sequence
        case .gesture(.mouseButton, _, _): self = .mouse
        }
    }
}

/// What a shortcut does.
enum ActionKind: String, CaseIterable, Identifiable {
    case remap, tapHold, keystroke, window, strip, system, pause, shelf, grabText

    var id: String { rawValue }

    var title: String {
        switch self {
        case .remap: return "Remap to another key"
        case .tapHold: return "Tap or hold"
        case .keystroke: return "Press a key"
        case .window: return "Window action"
        case .strip: return "Strip action"
        case .system: return "System action"
        case .pause: return "Pause Direttur"
        case .shelf: return "Toggle the shelf"
        case .grabText: return "Grab text from the screen"
        }
    }

    /// Remapping and tap-or-hold change how a key itself behaves, so only a key can trigger them.
    var needsKeyTrigger: Bool { self == .remap || self == .tapHold }

    func allowed(with trigger: TriggerKind) -> Bool { !needsKeyTrigger || trigger == .key }

    init(_ action: BindingAction) {
        switch action {
        case .remap: self = .remap
        case .tapHold: self = .tapHold
        case .keystroke: self = .keystroke
        case .window: self = .window
        case .strip: self = .strip
        case .system: self = .system
        case .pause: self = .pause
        case .toggleShelf: self = .shelf
        case .grabText: self = .grabText
        }
    }

    /// A new shortcut doing this, with starting values to change.
    func template() -> InputBinding {
        let id = UUID().uuidString
        func spec(_ key: String, _ modifiers: [String] = []) -> KeySpec { KeySpec(key: key, modifiers: modifiers) }
        switch self {
        case .remap:
            return InputBinding(id: id, trigger: .key(spec("caps_lock")), action: .remap(spec("escape")))
        case .tapHold:
            return InputBinding(id: id, trigger: .key(spec("caps_lock")),
                                action: .tapHold(tap: spec("escape"), hold: spec("left_ctrl"), thresholdMs: 200),
                                label: "Tap or hold")
        case .keystroke:
            return InputBinding(id: id, trigger: .key(spec("f13")), action: .keystroke(spec("c", ["cmd"])))
        case .window:
            return InputBinding(id: id, trigger: .key(spec("left", ["ctrl", "option"])), action: .window(.leftHalf))
        case .strip:
            return InputBinding(id: id, trigger: .key(spec("left", ["ctrl", "cmd"])), action: .strip(.focusLeft))
        case .system:
            return InputBinding(id: id, trigger: .key(spec("f13")), action: .system(.missionControl))
        case .pause:
            return InputBinding(id: id, trigger: .key(spec("p", ["ctrl", "option"])), action: .pause)
        case .shelf:
            return InputBinding(id: id, trigger: .key(spec("s", ["ctrl", "option"])), action: .toggleShelf)
        case .grabText:
            return InputBinding(id: id, trigger: .key(spec("t", ["ctrl", "option", "cmd"])), action: .grabText)
        }
    }

    /// A new mouse button gesture: the back side button dragged left snaps a window to the left half.
    static func mouseTemplate() -> InputBinding {
        InputBinding(id: UUID().uuidString, trigger: .gesture(.mouseButton(3), .left, dragThresholdPx: 24),
                     action: .window(.leftHalf))
    }
}

// MARK: - Text for a binding

private func gestureTitle(_ source: GestureSource, _ direction: GestureDirection) -> String {
    switch source {
    case .mouseButton(let button): return "Button \(button) · \(direction.displayName)"
    case .key(let spec): return "\(spec.displayString) · \(direction.displayName)"
    }
}

private func triggerText(_ trigger: BindingTrigger) -> String {
    switch trigger {
    case .key(let spec): return spec.displayString
    case .sequence(let keys, _): return keys.map(\.displayString).joined(separator: " ")
    case .gesture(let source, let direction, _): return gestureTitle(source, direction)
    }
}

private func actionText(_ action: BindingAction) -> String {
    action.title
}

private func moduleTitle(_ module: BindingModule) -> String {
    switch module {
    case .keyboard: return "Keyboard"
    case .windows: return "Windows"
    case .strip: return "Strip"
    case .mouse: return "Mouse"
    case .shelf: return "Shelf"
    case .general: return "General"
    }
}

// MARK: - The Shortcuts pane

/// Every remap, shortcut and mouse mapping in one list. Each row is an `InputBinding`; the module that
/// runs it (Keyboard, Windows, Strip, Mouse…) is shown under the action.
struct ShortcutsSettingsView: View {

    @EnvironmentObject var prefs: PreferencesStore
    @ObservedObject private var router = SettingsRouter.shared
    @State private var query = ""
    @State private var editing: InputBinding?

    private var filter: Filter { router.shortcutsFilter }

    enum Filter: String, CaseIterable, Identifiable {
        case all = "All"
        case keys = "Keys"
        case windows = "Windows"
        case strip = "Strip"
        case mouse = "Mouse"
        case other = "Other"

        var id: String { rawValue }

        func includes(_ module: BindingModule) -> Bool {
            switch self {
            case .all: return true
            case .keys: return module == .keyboard
            case .windows: return module == .windows
            case .strip: return module == .strip
            case .mouse: return module == .mouse
            case .other: return module == .shelf || module == .general
            }
        }
    }

    /// Listens for a mouse button for "Add Strip Swipe Gestures".
    @StateObject private var swipeRecorder = MouseButtonRecorder()

    var body: some View {
        let conflicts = conflictingIDs
        return Form {
            Section {
                HStack(spacing: 10) {
                    Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
                    TextField("Find a shortcut", text: $query)
                        .textFieldStyle(.plain)
                    if !query.isEmpty {
                        Button { query = "" } label: {
                            Image(systemName: "xmark.circle.fill").foregroundStyle(.tertiary)
                        }
                        .buttonStyle(.plain)
                    }
                    Picker("Show", selection: $router.shortcutsFilter) {
                        ForEach(Filter.allCases) { Text($0.rawValue).tag($0) }
                    }
                    .pickerStyle(.segmented)
                    .labelsHidden()
                    .fixedSize()
                }
            }

            Section {
                let shown = rows
                if shown.isEmpty {
                    EmptyRow(query.isEmpty && filter == .all
                             ? "Nothing here yet. Use Add to make a shortcut."
                             : "No shortcuts match.")
                }
                ForEach(shown) { binding in
                    row(binding, conflicts: conflicts)
                }
            } header: {
                HStack {
                    Text("Shortcuts")
                    Spacer()
                    Menu {
                        ForEach(ActionKind.allCases) { kind in
                            Button("\(kind.title)…") { editing = kind.template() }
                        }
                        Divider()
                        Button("Mouse Button Gesture…") { editing = ActionKind.mouseTemplate() }
                    } label: {
                        Label("Add", systemImage: "plus")
                    }
                    .menuStyle(.borderlessButton)
                    .fixedSize()
                }
            } footer: {
                Hint("Any trigger can run any action: a mouse button dragged left can snap a window, a key sequence can open the strip overview. Remapping and tap-or-hold need a key. When adding a mouse gesture, Detect Button listens for the next button you press.")
            }

            Section("Restore") {
                HStack {
                    Button("Restore Rectangle Window Shortcuts") {
                        prefs.config.windows.shortcuts = WindowShortcut.rectangleDefaults
                        prefs.persist()
                    }
                    Button("Add Suggested Strip Shortcuts") {
                        prefs.config.strip.shortcuts = StripShortcut.suggested
                        prefs.persist()
                    }
                    Button(swipeRecorder.isRecordingForNewMapping ? "Press a mouse button…" : "Add Strip Swipe Gestures…") {
                        if swipeRecorder.isRecordingForNewMapping {
                            swipeRecorder.cancel()
                        } else {
                            swipeRecorder.startForNewMapping { input in
                                if case .mouseButton(let number) = input {
                                    addStripSwipes(button: number)
                                } else {
                                    Toast.shared.show("That was a key. Press a mouse button.", symbol: "computermouse")
                                }
                            }
                        }
                    }
                }
                Hint("Strip swipe: press the mouse button you want, then hold it and drag. The strip follows your hand and settles with momentum, like the three-finger trackpad swipe; up opens the window overview. The button's normal click is not passed on to other apps.")
            }
        }
        .formStyle(.grouped)
        .onDisappear { swipeRecorder.cancel() }
        .sheet(item: $editing) { binding in
            InputBindingEditor(initial: binding, configuration: prefs.config) { result in save(result) }
        }
    }

    // MARK: - Rows

    private var rows: [InputBinding] {
        let needle = query.trimmingCharacters(in: .whitespaces)
        return prefs.config.bindings
            .filter { filter.includes($0.module) }
            .filter { needle.isEmpty || searchText($0).localizedCaseInsensitiveContains(needle) }
            .sorted { sortKey($0) < sortKey($1) }
    }

    private func searchText(_ binding: InputBinding) -> String {
        [actionText(binding.action), triggerText(binding.trigger), binding.label ?? "",
         moduleTitle(binding.module), binding.apps.joined(separator: " ")].joined(separator: " ")
    }

    private func sortKey(_ binding: InputBinding) -> String {
        let order = BindingModule.allCases.firstIndex(of: binding.module) ?? 0
        return "\(order)|\(actionText(binding.action))|\(triggerText(binding.trigger))"
    }

    /// Bindings that share a plain key combo with another enabled binding that is switched on.
    private var conflictingIDs: Set<String> {
        var byCombo: [HotkeyParser.Combo: [String]] = [:]
        for binding in prefs.config.bindings where binding.enabled && binding.apps.isEmpty
            && prefs.config.isEnabled(binding.module) {
            guard let combo = binding.keyCombo else { continue }
            byCombo[combo, default: []].append(binding.id)
        }
        var ids = Set<String>()
        for group in byCombo.values where group.count > 1 { ids.formUnion(group) }
        return ids
    }

    private func detail(_ binding: InputBinding, moduleOn: Bool) -> String {
        var parts = [moduleTitle(binding.module)]
        if let label = binding.label, !label.isEmpty { parts.append(label) }
        if let app = binding.apps.first { parts.append("only in \(AppIdentity(bundleID: app).name)") }
        if !moduleOn { parts.append("module is off") }
        return parts.joined(separator: " · ")
    }

    @ViewBuilder
    private func triggerView(_ trigger: BindingTrigger) -> some View {
        switch trigger {
        case .key(let spec):
            KeyCaps(display: spec.displayString)
        case .sequence(let keys, _):
            HStack(spacing: 4) {
                ForEach(Array(keys.enumerated()), id: \.offset) { _, spec in
                    KeyCaps(display: spec.displayString)
                }
            }
        case .gesture(let source, let direction, _):
            HStack(spacing: 6) {
                Image(systemName: "computermouse").foregroundStyle(.secondary)
                Text(gestureTitle(source, direction)).font(.callout)
            }
        }
    }

    private func row(_ binding: InputBinding, conflicts: Set<String>) -> some View {
        let moduleOn = prefs.config.isEnabled(binding.module)
        return HStack(spacing: 10) {
            triggerView(binding.trigger)
            Image(systemName: "arrow.right").font(.caption).foregroundStyle(.secondary)
            VStack(alignment: .leading, spacing: 1) {
                Text(actionText(binding.action))
                Text(detail(binding, moduleOn: moduleOn)).font(.caption).foregroundStyle(.secondary)
            }
            Spacer(minLength: 8)
            if conflicts.contains(binding.id) {
                Image(systemName: "exclamationmark.triangle.fill")
                    .foregroundStyle(.orange)
                    .help("Another shortcut uses the same keys.")
            }
            Toggle("Enabled", isOn: Binding(get: { binding.enabled }, set: { setEnabled(binding, $0) }))
                .labelsHidden()
                .toggleStyle(.switch)
                .controlSize(.small)
            RowMenu {
                Button("Edit…") { editing = binding }
                Button("Duplicate") {
                    var copy = binding
                    copy.id = UUID().uuidString
                    editing = copy
                }
                if let link = LinkCommand.link(for: binding.action) {
                    Button("Copy Link") {
                        NSPasteboard.general.clearContents()
                        NSPasteboard.general.setString(link.absoluteString, forType: .string)
                        Toast.shared.show("Copied \(link.absoluteString)", symbol: "link")
                    }
                }
                Divider()
                Button("Delete", role: .destructive) { update { $0.removeAll { $0.id == binding.id } } }
            }
        }
        .opacity(binding.enabled && moduleOn ? 1 : 0.55)
        .contentShape(Rectangle())
        .onTapGesture(count: 2) { editing = binding }
    }

    // MARK: - Changes

    private func update(_ change: (inout [InputBinding]) -> Void) {
        var list = prefs.config.bindings
        change(&list)
        prefs.config.bindings = list
        prefs.persist()
    }

    private func setEnabled(_ binding: InputBinding, _ enabled: Bool) {
        update { list in
            if let index = list.firstIndex(where: { $0.id == binding.id }) { list[index].enabled = enabled }
        }
    }

    /// Hold `button` and drag: the strip follows like a three-finger swipe; up opens the overview.
    private func addStripSwipes(button: Int) {
        update { list in
            // One swipe replaces any strip actions already on this button, and whatever held its Click slot:
            // a button has one action per gesture, and the first one in the list wins, so an older click
            // action would otherwise keep the swipe switched off without saying so.
            list.removeAll { binding in
                guard case .gesture(.mouseButton(let b), let direction, _) = binding.trigger, b == button else { return false }
                if case .strip = binding.action { return true }
                return direction == .click
            }
            list.append(InputBinding(id: "strip-swipe-\(button)",
                                     trigger: .gesture(.mouseButton(button), .click, dragThresholdPx: 24),
                                     action: .strip(.swipe)))
        }
        Toast.shared.show("Button \(button): hold and drag to swipe the strip", symbol: "computermouse")
    }

    private func save(_ result: InputBinding) {
        update { list in
            if let index = list.firstIndex(where: { $0.id == result.id }) { list[index] = result }
            else { list.append(result) }
        }
    }
}

// MARK: - Editor

/// One shortcut: *When* (a key, a key sequence or a mouse button gesture) and *Do* (any action that fits).
struct InputBindingEditor: View {
    private let bindingID: String
    let configuration: DiretturConfig
    let onSave: (InputBinding) -> Void

    @State private var trigger: TriggerKind
    @State private var actionKind: ActionKind
    @State private var enabled: Bool
    @State private var label: String
    // When
    @State private var key: KeySpec
    @State private var sequence: [KeySpec]
    @State private var windowMs: Int
    @State private var button: Int
    @State private var direction: GestureDirection
    @State private var dragThreshold: Double
    // Do
    @State private var output: KeySpec
    @State private var tap: KeySpec
    @State private var hold: KeySpec
    @State private var thresholdMs: Int
    @State private var windowAction: WindowAction
    @State private var stripAction: StripAction
    @State private var systemAction: MouseButtonAction
    @State private var appID: String
    /// Listens for the next mouse button you press.
    @StateObject private var buttonRecorder = MouseButtonRecorder()

    init(initial: InputBinding, configuration: DiretturConfig, onSave: @escaping (InputBinding) -> Void) {
        bindingID = initial.id
        self.configuration = configuration
        self.onSave = onSave

        var key = KeySpec(key: "caps_lock", modifiers: [])
        var sequence = [KeySpec(key: "g", modifiers: []), KeySpec(key: "g", modifiers: [])]
        var windowMs = 750
        var button = 3
        var direction = GestureDirection.click
        var dragThreshold = 24.0
        switch initial.trigger {
        case .key(let spec):
            key = spec
        case .sequence(let keys, let ms):
            sequence = keys; windowMs = ms
        case .gesture(.mouseButton(let number), let gesture, let threshold):
            button = number; direction = gesture; dragThreshold = threshold
        case .gesture(.key(let spec), _, _):
            key = spec
        }

        var output = KeySpec(key: "escape", modifiers: [])
        var tap = KeySpec(key: "escape", modifiers: [])
        var hold = KeySpec(key: "left_ctrl", modifiers: [])
        var thresholdMs = 200
        var windowAction = WindowAction.leftHalf
        var stripAction = StripAction.focusLeft
        var systemAction = MouseButtonAction.missionControl
        switch initial.action {
        case .remap(let spec), .keystroke(let spec):
            output = spec
        case .tapHold(let tapKey, let holdKey, let ms):
            tap = tapKey; hold = holdKey; thresholdMs = ms
        case .window(let action):
            windowAction = action
        case .strip(let action):
            stripAction = action
        case .system(let action):
            systemAction = action
        case .pause, .toggleShelf, .grabText:
            break
        }

        _trigger = State(initialValue: TriggerKind(initial.trigger))
        _actionKind = State(initialValue: ActionKind(initial.action))
        _enabled = State(initialValue: initial.enabled)
        _label = State(initialValue: initial.label ?? "")
        _key = State(initialValue: key)
        _sequence = State(initialValue: sequence)
        _windowMs = State(initialValue: windowMs)
        _button = State(initialValue: button)
        _direction = State(initialValue: direction)
        _dragThreshold = State(initialValue: dragThreshold)
        _output = State(initialValue: output)
        _tap = State(initialValue: tap)
        _hold = State(initialValue: hold)
        _thresholdMs = State(initialValue: thresholdMs)
        _windowAction = State(initialValue: windowAction)
        _stripAction = State(initialValue: stripAction)
        _systemAction = State(initialValue: systemAction)
        _appID = State(initialValue: initial.apps.first ?? "")
    }

    private var isNew: Bool {
        !configuration.bindings.contains { $0.id == bindingID }
    }

    private var draftTrigger: BindingTrigger {
        switch trigger {
        case .key: return .key(key)
        case .sequence: return .sequence(sequence, windowMs: windowMs)
        case .mouse:
            // Swipe the Strip only starts from a button's Click slot (ButtonMapper checks .click on button down).
            let gesture = actionKind == .strip && stripAction == .swipe ? GestureDirection.click : direction
            return .gesture(.mouseButton(button), gesture, dragThresholdPx: dragThreshold)
        }
    }

    private var draftAction: BindingAction {
        switch actionKind {
        case .remap: return .remap(output)
        case .tapHold: return .tapHold(tap: tap, hold: hold, thresholdMs: thresholdMs)
        case .keystroke: return .keystroke(output)
        case .window: return .window(windowAction)
        case .strip: return .strip(stripAction)
        case .system: return .system(systemAction)
        case .pause: return .pause
        case .shelf: return .toggleShelf
        case .grabText: return .grabText
        }
    }

    /// The binding the form describes right now.
    private var draft: InputBinding {
        let trimmedApp = appID.trimmingCharacters(in: .whitespaces)
        let trimmedLabel = label.trimmingCharacters(in: .whitespaces)
        let apps = actionKind == .remap && trigger == .key && !trimmedApp.isEmpty ? [trimmedApp] : []
        var name: String? = trimmedLabel.isEmpty ? nil : trimmedLabel
        if name == nil, actionKind == .tapHold { name = "Tap or hold" }
        if name == nil, trigger == .sequence { name = "Key sequence" }
        return InputBinding(id: bindingID, enabled: enabled, trigger: draftTrigger, action: draftAction,
                            apps: apps, label: name)
    }

    /// The whole configuration with the draft in place, for validation and overlap warnings.
    private var candidate: DiretturConfig {
        var copy = configuration
        var list = copy.bindings
        if let index = list.firstIndex(where: { $0.id == bindingID }) { list[index] = draft }
        else { list.append(draft) }
        copy.bindings = list
        return copy
    }

    /// Said when the shortcut could not run as set up: its trigger is already taken (one pause key, one
    /// action per mouse button direction…), so saving keeps it switched off.
    private var staysOffNote: String? {
        let draft = self.draft
        guard draft.enabled else { return nil }
        // A button's gestures share one drag distance, so compare gestures without it.
        func sameTrigger(_ a: BindingTrigger, _ b: BindingTrigger) -> Bool {
            if case .gesture(let sourceA, let directionA, _) = a, case .gesture(let sourceB, let directionB, _) = b {
                return sourceA == sourceB && directionA == directionB
            }
            return a == b
        }
        let runs = candidate.bindings.contains { $0.enabled && sameTrigger($0.trigger, draft.trigger) && $0.action == draft.action }
        return runs ? nil : "Another shortcut already uses this trigger for something only one can do, so this one would stay switched off."
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                HStack {
                    Text(isNew ? "New Shortcut" : "Edit Shortcut").font(.headline)
                    Spacer()
                    Toggle("Enabled", isOn: $enabled)
                }

                GroupBox("When") {
                    VStack(alignment: .leading, spacing: 12) {
                        Button(buttonRecorder.isRecordingForNewMapping
                               ? "Press a key or a mouse button…" : "Record a Key or Mouse Button") {
                            if buttonRecorder.isRecordingForNewMapping {
                                buttonRecorder.cancel()
                            } else {
                                buttonRecorder.startForNewMapping { input in
                                    switch input {
                                    case .mouseButton(let number):
                                        trigger = .mouse
                                        button = number
                                    case .keyCombo(let combo):
                                        guard let name = KeyCodes.name(for: combo.keyCode) else { return }
                                        trigger = .key
                                        key = KeySpec(key: name, modifiers: combo.flags.modifierStrings)
                                    }
                                }
                            }
                        }
                        Picker("Trigger", selection: $trigger) {
                            ForEach(TriggerKind.allCases) { Text($0.title).tag($0) }
                        }
                        whenFields
                    }
                    .padding(6)
                }

                GroupBox("Do") {
                    VStack(alignment: .leading, spacing: 12) {
                        Picker("Action", selection: $actionKind) {
                            ForEach(ActionKind.allCases.filter { $0.allowed(with: trigger) }) { Text($0.title).tag($0) }
                        }
                        doFields
                    }
                    .padding(6)
                }

                if trigger == .sequence || actionKind == .tapHold {
                    TextField("Name (optional)", text: $label)
                }

                RuleEditorFooter(configuration: candidate, note: staysOffNote) { onSave(draft) }
            }
            .padding(20)
        }
        .frame(width: 600, height: 600)
        .onDisappear { buttonRecorder.cancel() }
        .onChange(of: trigger) { newTrigger in
            // Remapping and tap-or-hold only work on a key; pick something that works instead.
            if !actionKind.allowed(with: newTrigger) { actionKind = .keystroke }
        }
    }

    @ViewBuilder
    private var whenFields: some View {
        switch trigger {
        case .key:
            KeySpecEditor(title: "Key", spec: $key)
            Hint("The recorder here only hears keyboard keys. For a mouse button, use Record a Key or Mouse Button above, or choose \"A mouse button\" as the trigger.")
        case .sequence:
            ForEach(Array(sequence.indices), id: \.self) { index in
                HStack {
                    KeySpecEditor(title: "Key \(index + 1)", spec: sequenceBinding(index))
                    Button("Remove") { if index < sequence.count { sequence.remove(at: index) } }
                        .disabled(sequence.count <= 1)
                }
            }
            Button("Add Sequence Key") { sequence.append(KeySpec(key: "g", modifiers: [])) }
            Stepper("Within \(windowMs) ms", value: $windowMs, in: 50...5000, step: 50)
            Hint("The keys before the last are typed as usual and erased with backspace when the sequence completes, so sequences suit text fields.")
        case .mouse:
            HStack {
                Stepper("Button \(button)", value: $button, in: 2...31)
                Spacer()
                Button(buttonRecorder.isRecordingForNewMapping ? "Press a mouse button…" : "Detect Button") {
                    if buttonRecorder.isRecordingForNewMapping {
                        buttonRecorder.cancel()
                    } else {
                        buttonRecorder.startForNewMapping { input in
                            if case .mouseButton(let number) = input { button = number }
                        }
                    }
                }
            }
            if let error = buttonRecorder.errorMessage {
                Text(error).font(.caption).foregroundStyle(.red)
            }
            Hint("Button 2 is usually the middle button (the wheel); 3 and 4 are the side buttons. Detect Button waits for the one you press.")
            Picker("Gesture", selection: $direction) {
                ForEach(GestureDirection.allCases, id: \.self) { Text($0.displayName).tag($0) }
            }
            if direction != .click && direction != .hold {
                HStack {
                    Text("Drag at least")
                    Slider(value: $dragThreshold, in: 8...80, step: 1)
                    Text("\(Int(dragThreshold)) px").monospacedDigit().frame(width: 48, alignment: .trailing)
                }
            }
        }
    }

    @ViewBuilder
    private var doFields: some View {
        switch actionKind {
        case .remap:
            KeySpecEditor(title: "Send", spec: $output)
            HStack {
                TextField("Only in this app (bundle ID, optional)", text: $appID)
                Button("Choose App…") {
                    if let id = chooseApplicationBundleID() { appID = id }
                }
            }
        case .tapHold:
            KeySpecEditor(title: "Tap sends", spec: $tap)
            KeySpecEditor(title: "Hold acts as", spec: $hold)
            Stepper("Timeout: \(thresholdMs) ms", value: $thresholdMs, in: 50...5000, step: 50)
        case .keystroke:
            KeySpecEditor(title: "Press", spec: $output)
        case .window:
            Picker("Window action", selection: $windowAction) {
                ForEach(WindowAction.allCases, id: \.self) { Text($0.displayName).tag($0) }
            }
        case .strip:
            Picker("Strip action", selection: $stripAction) {
                ForEach(StripAction.allCases.filter { $0 != .swipe || trigger == .mouse }, id: \.self) { Text($0.displayName).tag($0) }
            }
            if stripAction == .swipe {
                Hint("Hold the button and drag: left and right slide the strip with your hand, with momentum when you let go; up opens the window overview, down closes it. It always uses the button's Click gesture. The button's normal click is not passed on to other apps.")
            }
        case .system:
            Picker("System action", selection: $systemAction) {
                ForEach(MouseButtonAction.allCases.filter { $0 != .none }, id: \.self) { Text($0.displayName).tag($0) }
            }
        case .pause:
            Hint("Pauses and resumes all of Direttur. There is one pause shortcut on a key; adding another replaces it.")
        case .shelf:
            Hint("Opens and closes the shelf. There is one shelf shortcut on a key; adding another replaces it.")
        case .grabText:
            Hint("Select part of the screen; its text, or the contents of a QR code or barcode, is copied.")
        }
    }

    private func sequenceBinding(_ index: Int) -> Binding<KeySpec> {
        Binding(
            get: { index < sequence.count ? sequence[index] : KeySpec(key: "g", modifiers: []) },
            set: { if index < sequence.count { sequence[index] = $0 } }
        )
    }
}

// MARK: - Shared editor pieces

struct KeySpecEditor: View {
    let title: String
    @Binding var spec: KeySpec
    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Picker(title, selection: $spec.key) {
                    ForEach(KeyCodes.nameToCode.keys.sorted(), id: \.self) { key in
                        Text(KeySpec(key: key, modifiers: []).displayString).tag(key)
                    }
                }
                KeyRecorderView(combo: Binding(get: { HotkeyParser.Combo(key: spec.key, modifiers: spec.modifiers) }, set: { combo in
                    guard let combo, let key = KeyCodes.name(for: combo.keyCode) else { return }
                    spec = .init(key: key, modifiers: combo.flags.modifierStrings)
                })).frame(width: 130, height: 26)
            }
            HStack {
                ForEach(["ctrl", "option", "cmd", "shift"], id: \.self) { modifier in
                    Toggle(modifier.capitalized, isOn: Binding(
                        get: { spec.cgFlags.contains(CGEventFlags(modifierStrings: [modifier])) },
                        set: { value in
                            var flags = spec.cgFlags
                            let flag = CGEventFlags(modifierStrings: [modifier])
                            if value { flags.insert(flag) } else { flags.remove(flag) }
                            spec.modifiers = flags.modifierStrings
                        }
                    ))
                }
            }.font(.caption)
        }
    }
}

struct RuleEditorFooter: View {
    @Environment(\.dismiss) private var dismiss
    let configuration: DiretturConfig
    /// An extra line in orange, such as why the shortcut would stay off.
    var note: String? = nil
    let onSave: () -> Void
    private var error: String? {
        do { try configuration.validate(); return nil }
        catch { return error.localizedDescription }
    }
    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            if let error { Text(error).foregroundStyle(.red).font(.caption) }
            if let note { Text(note).foregroundStyle(.orange).font(.caption) }
            ForEach(configuration.inputWarnings, id: \.self) { Text($0).font(.caption).foregroundStyle(.orange) }
            HStack {
                Spacer()
                Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
                Button("Save") { onSave(); dismiss() }.keyboardShortcut(.defaultAction).disabled(error != nil)
            }
        }
    }
}

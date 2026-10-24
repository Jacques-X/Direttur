import SwiftUI
import AppKit

struct KeyboardSettingsView: View {
    @EnvironmentObject var prefs: PreferencesStore
    @EnvironmentObject var cleaningMode: KeyboardCleaningMode
    @ObservedObject private var bus = EventBus.shared
    @State private var editingRemap: SimpleRemap?
    @State private var editingComplex: ComplexModification?
    @State private var editingGroup: AppSpecificRules?

    private var profile: KeyboardProfile { prefs.config.keyboard.currentProfile ?? KeyboardProfile() }

    private func update(_ change: (inout KeyboardProfile) -> Void) {
        guard let index = prefs.config.keyboard.profiles.firstIndex(where: { $0.id == prefs.config.keyboard.activeProfile }) else { return }
        change(&prefs.config.keyboard.profiles[index])
        prefs.persist()
    }

    var body: some View {
        Form {
            Section("Module") {
                Toggle("Enable keyboard remapping", isOn: Binding(
                    get: { prefs.config.keyboard.enabled },
                    set: { prefs.config.keyboard.enabled = $0; prefs.persist() }
                ))
            }
            Section("Cleaning Mode") {
                HStack {
                    VStack(alignment: .leading, spacing: 4) {
                        TimelineView(.periodic(from: .now, by: 1)) { context in
                            Text(cleaningMode.isActive ? "Keyboard locked — \(max(0, Int(ceil((cleaningMode.endsAt ?? context.date).timeIntervalSince(context.date)))))s remaining" : "Keyboard available")
                        }
                        Text("Auto-unlocks after 30 seconds. Emergency exit: Ctrl Option Command Esc.")
                            .font(.caption).foregroundStyle(.secondary)
                    }
                    Spacer()
                    Button(cleaningMode.isActive ? "Unlock Now" : "Lock for Cleaning") {
                        if cleaningMode.isActive { cleaningMode.stop() }
                        else { cleaningMode.start() }
                    }.disabled(!bus.isRunning && !cleaningMode.isActive)
                }
            }
            Section("Profile") {
                Picker("Active profile", selection: Binding(
                    get: { prefs.config.keyboard.activeProfile },
                    set: { prefs.config.keyboard.activeProfile = $0; prefs.persist() }
                )) {
                    ForEach(prefs.config.keyboard.profiles) { Text($0.name).tag($0.id) }
                }
                TextField("Profile name", text: Binding(get: { profile.name }, set: { name in update { $0.name = name } }))
                HStack {
                    Button("New") {
                        let new = KeyboardProfile(id: UUID().uuidString, name: "New Profile")
                        prefs.config.keyboard.profiles.append(new)
                        prefs.config.keyboard.activeProfile = new.id
                        prefs.persist()
                    }
                    Button("Duplicate") {
                        var copy = profile
                        copy.id = UUID().uuidString
                        copy.name += " Copy"
                        prefs.config.keyboard.profiles.append(copy)
                        prefs.config.keyboard.activeProfile = copy.id
                        prefs.persist()
                    }
                    Button("Delete", role: .destructive) {
                        prefs.config.keyboard.profiles.removeAll { $0.id == profile.id }
                        prefs.config.keyboard.activeProfile = prefs.config.keyboard.profiles[0].id
                        prefs.persist()
                    }.disabled(prefs.config.keyboard.profiles.count <= 1)
                }
            }
            Section("Simple Remaps") {
                if profile.simpleRemaps.isEmpty { Text("No remaps configured.").foregroundStyle(.secondary) }
                ForEach(profile.simpleRemaps) { remap in
                    HStack {
                        Text("\(remap.from.displayString) → \(remap.to.displayString)")
                        Spacer()
                        Toggle("Enable remap", isOn: Binding(get: { remap.enabled }, set: { value in
                            update { p in
                                if let i = p.simpleRemaps.firstIndex(where: { $0.id == remap.id }) { p.simpleRemaps[i].enabled = value }
                            }
                        })).labelsHidden()
                        Button("Edit") { editingRemap = remap }
                        Button("Duplicate") { var copy = remap; copy.id = UUID().uuidString; editingRemap = copy }
                        Button("Delete", role: .destructive) { update { $0.simpleRemaps.removeAll { $0.id == remap.id } } }
                    }
                }
                Button("Add Remap…") { editingRemap = SimpleRemap(from: .init(key: "caps_lock", modifiers: []), to: .init(key: "escape", modifiers: [])) }
            }
            Section("Complex Modifications") {
                if profile.complexModifications.isEmpty { Text("No complex modifications.").foregroundStyle(.secondary) }
                ForEach(profile.complexModifications) { rule in
                    HStack {
                        VStack(alignment: .leading) {
                            Text(rule.description)
                            Text(rule.type == .tapHold ? "Tap or hold" : "Key sequence").font(.caption).foregroundStyle(.secondary)
                        }
                        Spacer()
                        Toggle("Enable rule", isOn: Binding(get: { rule.enabled }, set: { value in
                            update { p in
                                if let i = p.complexModifications.firstIndex(where: { $0.id == rule.id }) { p.complexModifications[i].enabled = value }
                            }
                        })).labelsHidden()
                        Button("Edit") { editingComplex = rule }
                        Button("Duplicate") { var copy = rule; copy.id = UUID().uuidString; editingComplex = copy }
                        Button("Delete", role: .destructive) { update { $0.complexModifications.removeAll { $0.id == rule.id } } }
                    }
                }
                Button("Add Complex Rule…") {
                    editingComplex = .init(id: UUID().uuidString, description: "Tap or hold", type: .tapHold,
                                           from: .init(key: "caps_lock", modifiers: []), tap: .init(key: "escape", modifiers: []),
                                           hold: .init(key: "left_ctrl", modifiers: []))
                }
            }
            Section("App-Specific Remaps") {
                if profile.appSpecific.isEmpty { Text("No app-specific remaps.").foregroundStyle(.secondary) }
                ForEach(profile.appSpecific) { group in
                    HStack {
                        VStack(alignment: .leading) {
                            Text(group.appBundleId)
                            Text("\(group.simpleRemaps.count) remaps").font(.caption).foregroundStyle(.secondary)
                        }
                        Spacer()
                        Button("Edit") { editingGroup = group }
                        Button("Duplicate") { var copy = group; copy.id = UUID().uuidString; editingGroup = copy }
                        Button("Delete", role: .destructive) { update { $0.appSpecific.removeAll { $0.id == group.id } } }
                    }
                }
                Button("Add App Rule…") { editingGroup = .init(appBundleId: "", simpleRemaps: []) }
            }
        }
        .formStyle(.grouped).padding()
        .sheet(item: $editingRemap) { remap in
            SimpleRemapEditor(initial: remap, configuration: prefs.config) { result in
                update { p in
                    if let i = p.simpleRemaps.firstIndex(where: { $0.id == result.id }) { p.simpleRemaps[i] = result }
                    else { p.simpleRemaps.append(result) }
                }
            }
        }
        .sheet(item: $editingComplex) { rule in
            ComplexRuleEditor(initial: rule, configuration: prefs.config) { result in
                update { p in
                    if let i = p.complexModifications.firstIndex(where: { $0.id == result.id }) { p.complexModifications[i] = result }
                    else { p.complexModifications.append(result) }
                }
            }
        }
        .sheet(item: $editingGroup) { group in
            AppRuleEditor(initial: group, configuration: prefs.config) { result in
                update { p in
                    if let i = p.appSpecific.firstIndex(where: { $0.id == result.id }) { p.appSpecific[i] = result }
                    else { p.appSpecific.append(result) }
                }
            }
        }
    }
}

extension KeySpec {
    var displayString: String {
        KeyCodes.displayName(for: modifiers) + (KeyCodes.code(for: key).map { KeyCodes.displayName(for: $0) } ?? key)
    }
}

private struct KeySpecEditor: View {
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

private struct RuleEditorFooter: View {
    @Environment(\.dismiss) private var dismiss
    let configuration: ConductorConfig
    let onSave: () -> Void
    private var error: String? {
        do { try configuration.validate(); return nil }
        catch { return error.localizedDescription }
    }
    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            if let error { Text(error).foregroundStyle(.red).font(.caption) }
            ForEach(configuration.inputWarnings, id: \.self) { Text($0).font(.caption).foregroundStyle(.orange) }
            HStack {
                Spacer()
                Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
                Button("Save") { onSave(); dismiss() }.keyboardShortcut(.defaultAction).disabled(error != nil)
            }
        }
    }
}

private struct SimpleRemapEditor: View {
    @State private var draft: SimpleRemap
    let configuration: ConductorConfig
    let onSave: (SimpleRemap) -> Void
    init(initial: SimpleRemap, configuration: ConductorConfig, onSave: @escaping (SimpleRemap) -> Void) {
        _draft = State(initialValue: initial); self.configuration = configuration; self.onSave = onSave
    }
    private var candidate: ConductorConfig {
        configuration.editingActiveProfile { p in
            p.simpleRemaps.removeAll { $0.id == draft.id }; p.simpleRemaps.append(draft)
        }
    }
    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                Text("Keyboard Remap").font(.headline)
                Toggle("Enabled", isOn: $draft.enabled)
                KeySpecEditor(title: "From", spec: $draft.from)
                KeySpecEditor(title: "To", spec: $draft.to)
                RuleEditorFooter(configuration: candidate) { onSave(draft) }
            }.padding(20)
        }.frame(width: 560, height: 360)
    }
}

private struct ComplexRuleEditor: View {
    @State private var draft: ComplexModification
    let configuration: ConductorConfig
    let onSave: (ComplexModification) -> Void
    init(initial: ComplexModification, configuration: ConductorConfig, onSave: @escaping (ComplexModification) -> Void) {
        _draft = State(initialValue: initial); self.configuration = configuration; self.onSave = onSave
    }
    private var candidate: ConductorConfig {
        configuration.editingActiveProfile { p in
            p.complexModifications.removeAll { $0.id == draft.id }; p.complexModifications.append(draft)
        }
    }
    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                Text("Complex Rule").font(.headline)
                TextField("Name", text: $draft.description)
                Toggle("Enabled", isOn: $draft.enabled)
                Picker("Type", selection: $draft.type) {
                    Text("Tap or hold").tag(ComplexModificationType.tapHold)
                    Text("Sequence").tag(ComplexModificationType.sequence)
                }
                if draft.type == .tapHold {
                    KeySpecEditor(title: "From", spec: $draft.from)
                    KeySpecEditor(title: "Hold", spec: Binding(get: { draft.hold ?? .init(key: "left_ctrl", modifiers: []) }, set: { draft.hold = $0 }))
                } else {
                    ForEach(Array((draft.sequence ?? []).indices), id: \.self) { i in
                        HStack {
                            KeySpecEditor(title: "Key \(i + 1)", spec: Binding(get: { draft.sequence![i] }, set: { draft.sequence?[i] = $0 }))
                            Button("Remove") { draft.sequence?.remove(at: i) }
                        }
                    }
                    Button("Add Sequence Key") {
                        if draft.sequence == nil { draft.sequence = [] }
                        draft.sequence?.append(.init(key: "g", modifiers: []))
                    }
                    Text("Sequence prefixes are typed immediately and erased with backspace when the sequence completes. Use sequences in text-entry contexts.")
                        .font(.caption).foregroundStyle(.secondary)
                }
                KeySpecEditor(title: draft.type == .tapHold ? "Tap" : "Output", spec: Binding(get: { draft.tap ?? .init(key: "escape", modifiers: []) }, set: { draft.tap = $0 }))
                Stepper("Timeout: \(draft.type == .tapHold ? draft.tapThresholdMs : (draft.sequenceWindowMs ?? 750)) ms", value: Binding(
                    get: { draft.type == .tapHold ? draft.tapThresholdMs : (draft.sequenceWindowMs ?? 750) },
                    set: { if draft.type == .tapHold { draft.tapThresholdMs = $0 } else { draft.sequenceWindowMs = $0 } }
                ), in: 50...5000, step: 50)
                RuleEditorFooter(configuration: candidate) { onSave(draft) }
            }.padding(20)
        }.frame(width: 580, height: 540)
        .onChange(of: draft.type) { type in
            if type == .tapHold && draft.hold == nil { draft.hold = .init(key: "left_ctrl", modifiers: []) }
        }
    }
}

private struct AppRuleEditor: View {
    @State private var draft: AppSpecificRules
    let configuration: ConductorConfig
    let onSave: (AppSpecificRules) -> Void
    init(initial: AppSpecificRules, configuration: ConductorConfig, onSave: @escaping (AppSpecificRules) -> Void) {
        _draft = State(initialValue: initial); self.configuration = configuration; self.onSave = onSave
    }
    private var candidate: ConductorConfig {
        configuration.editingActiveProfile { p in
            p.appSpecific.removeAll { $0.id == draft.id }; p.appSpecific.append(draft)
        }
    }
    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                Text("App-Specific Remaps").font(.headline)
                HStack {
                    TextField("Bundle ID or wildcard, e.g. com.apple.*", text: $draft.appBundleId)
                    Button("Choose App…") {
                        let panel = NSOpenPanel()
                        panel.allowedContentTypes = [.application]
                        panel.directoryURL = URL(fileURLWithPath: "/Applications")
                        panel.allowsMultipleSelection = false
                        if panel.runModal() == .OK, let url = panel.url, let id = Bundle(url: url)?.bundleIdentifier { draft.appBundleId = id }
                    }
                }
                ForEach($draft.simpleRemaps) { $remap in
                    VStack(alignment: .leading, spacing: 10) {
                        Toggle("Enabled", isOn: $remap.enabled)
                        KeySpecEditor(title: "From", spec: $remap.from)
                        KeySpecEditor(title: "To", spec: $remap.to)
                        Button("Delete", role: .destructive) { draft.simpleRemaps.removeAll { $0.id == remap.id } }
                    }
                    Divider()
                }
                Button("Add Remap") { draft.simpleRemaps.append(.init(from: .init(key: "caps_lock", modifiers: []), to: .init(key: "escape", modifiers: []))) }
                RuleEditorFooter(configuration: candidate) { onSave(draft) }
            }.padding(20)
        }.frame(width: 600, height: 540)
    }
}

import SwiftUI

struct SettingsView: View {

    enum Tab: String, CaseIterable {
        case general  = "General"
        case keyboard = "Keyboard"
        case windows  = "Windows"
        case mouse    = "Mouse"

        var icon: String {
            switch self {
            case .general:  return "gearshape"
            case .keyboard: return "keyboard"
            case .windows:  return "rectangle.3.group"
            case .mouse:    return "cursorarrow"
            }
        }

        var color: Color {
            switch self {
            case .general:  return .gray
            case .keyboard: return .blue
            case .windows:  return .purple
            case .mouse:    return .orange
            }
        }
    }

    @EnvironmentObject var prefs: PreferencesStore
    @State private var selectedTab: Tab = .general

    var body: some View {
        NavigationSplitView {
            List(Tab.allCases, id: \.self, selection: $selectedTab) { tab in
                Label {
                    Text(tab.rawValue)
                } icon: {
                    Image(systemName: tab.icon)
                        .foregroundStyle(tab.color)
                }
            }
            .navigationTitle("Conductor")
            .navigationSplitViewColumnWidth(180)
        } detail: {
            switch selectedTab {
            case .general:  GeneralSettingsView()
            case .keyboard: KeyboardSettingsView()
            case .windows:  WindowSettingsView()
            case .mouse:    MouseSettingsView()
            }
        }
        .safeAreaInset(edge: .bottom) {
            VStack(alignment: .leading, spacing: 0) {
            if !prefs.config.inputWarnings.isEmpty {
                DisclosureGroup("Input assignment warnings (\(prefs.config.inputWarnings.count))") {
                    ScrollView {
                        VStack(alignment: .leading, spacing: 8) {
                            ForEach(prefs.config.inputWarnings, id: \.self) { Text($0).font(.caption) }
                        }
                    }.frame(maxHeight: 120)
                }.foregroundStyle(.orange).padding(12)
            }
            if let error = prefs.errorMessage {
                HStack {
                    Text(error).font(.caption).foregroundStyle(.red).textSelection(.enabled)
                    Spacer()
                    Button("Recovery Settings") { selectedTab = .general }
                }.padding(12).background(.regularMaterial)
            }
            }
        }
        .frame(minWidth: 720, minHeight: 500)
    }
}

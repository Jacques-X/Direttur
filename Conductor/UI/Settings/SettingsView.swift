import SwiftUI

struct SettingsView: View {

    enum Tab: String, CaseIterable {
        case general  = "General"
        case keyboard = "Keyboard"
        case windows  = "Windows"
        case strip    = "Strip"
        case mouse    = "Mouse"

        var icon: String {
            switch self {
            case .general:  return "gearshape"
            case .keyboard: return "keyboard"
            case .windows:  return "rectangle.3.group"
            case .strip:    return "rectangle.split.3x1"
            case .mouse:    return "cursorarrow"
            }
        }

        var color: Color {
            switch self {
            case .general:  return .gray
            case .keyboard: return .blue
            case .windows:  return .purple
            case .strip:    return .teal
            case .mouse:    return .orange
            }
        }
    }

    @EnvironmentObject var prefs: PreferencesStore
    @State private var selectedTab: Tab = .general

    var body: some View {
        VStack(spacing: 0) {
            tabBar
            Divider()
            Group {
                switch selectedTab {
                case .general:  GeneralSettingsView()
                case .keyboard: KeyboardSettingsView()
                case .windows:  WindowSettingsView()
                case .strip:    StripSettingsView()
                case .mouse:    MouseSettingsView()
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .safeAreaInset(edge: .bottom, spacing: 0) { notices }
        .frame(minWidth: 420, minHeight: 480)
    }

    // MARK: - Tab bar

    private var tabBar: some View {
        HStack(spacing: 2) {
            ForEach(Tab.allCases, id: \.self) { tab in
                let selected = tab == selectedTab
                Button {
                    selectedTab = tab
                } label: {
                    VStack(spacing: 4) {
                        Image(systemName: tab.icon)
                            .font(.system(size: 14, weight: .semibold))
                            .foregroundStyle(.white)
                            .frame(width: 30, height: 30)
                            .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(tab.color))
                            .opacity(selected ? 1 : 0.75)
                        Text(tab.rawValue)
                            .font(.caption)
                            .fontWeight(selected ? .semibold : .regular)
                            .foregroundStyle(selected ? Color.primary : Color.secondary)
                    }
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 7)
                    .background(
                        RoundedRectangle(cornerRadius: 10, style: .continuous)
                            .fill(selected ? Color.primary.opacity(0.09) : Color.clear)
                    )
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(tab.rawValue)
                .accessibilityAddTraits(selected ? .isSelected : [])
            }
        }
        .padding(.horizontal, 10)
        .padding(.top, 30)      // leaves room for the window's traffic-light buttons
        .padding(.bottom, 8)
    }

    // MARK: - Notices

    @ViewBuilder
    private var notices: some View {
        VStack(alignment: .leading, spacing: 0) {
            if !prefs.config.inputWarnings.isEmpty {
                DisclosureGroup("Input assignment warnings (\(prefs.config.inputWarnings.count))") {
                    ScrollView {
                        VStack(alignment: .leading, spacing: 8) {
                            ForEach(prefs.config.inputWarnings, id: \.self) { Text($0).font(.caption) }
                        }
                    }.frame(maxHeight: 120)
                }
                .foregroundStyle(.orange)
                .padding(12)
                .background(.regularMaterial)
            }
            if let error = prefs.errorMessage {
                HStack {
                    Text(error).font(.caption).foregroundStyle(.red).textSelection(.enabled)
                    Spacer()
                    Button("Recovery Settings") { selectedTab = .general }
                }
                .padding(12)
                .background(.regularMaterial)
            }
        }
    }
}

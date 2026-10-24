import SwiftUI

struct MigrationView: View {

    @EnvironmentObject var prefs: PreferencesStore
    @Environment(\.dismiss) var dismiss

    @State private var availableSources: [MigrationSource] = []
    @State private var selectedIds: Set<String> = []
    @State private var didImport = false
    @State private var importWarnings: [String] = []

    var body: some View {
        VStack(spacing: 0) {
            // Header
            VStack(spacing: 8) {
                Image(systemName: "arrow.down.circle")
                    .font(.system(size: 40))
                    .foregroundStyle(Color.accentColor)
                Text("Import Existing Settings")
                    .font(.title2.bold())
                Text("Conductor found configs from apps you've used. Select which to import.")
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
                    .frame(maxWidth: 380)
            }
            .padding(.top, 32)
            .padding(.bottom, 24)

            // Source rows
            VStack(spacing: 12) {
                ForEach(availableSources) { source in
                    sourceRow(source: source)
                }
            }
            .padding(.horizontal, 40)

            Spacer(minLength: 24)

            if !importWarnings.isEmpty {
                VStack(alignment: .leading, spacing: 4) {
                    ForEach(importWarnings, id: \.self) { warning in
                        Text(warning).font(.caption).foregroundStyle(.orange)
                    }
                }
                .padding(.horizontal, 40)
            }

            // Actions
            HStack(spacing: 16) {
                Button("Skip") { dismiss() }
                    .buttonStyle(.bordered)

                Button(didImport ? "Done" : "Import Selected") {
                    if didImport {
                        dismiss()
                    } else {
                        performImport()
                    }
                }
                .buttonStyle(.borderedProminent)
                .disabled(selectedIds.isEmpty && !didImport)
            }
            .padding(.bottom, 32)
        }
        .frame(width: 480, height: 380)
        .onAppear {
            availableSources = MigrationCoordinator.detectAvailableImports()
            selectedIds = Set(availableSources.map { $0.id })
        }
    }

    @ViewBuilder
    private func sourceRow(source: MigrationSource) -> some View {
        let isSelected = selectedIds.contains(source.id)
        HStack(spacing: 14) {
            Toggle("", isOn: Binding(
                get: { selectedIds.contains(source.id) },
                set: { on in
                    if on { selectedIds.insert(source.id) }
                    else  { selectedIds.remove(source.id)  }
                }
            ))
            .toggleStyle(.checkbox)
            .labelsHidden()

            VStack(alignment: .leading, spacing: 2) {
                Text(source.displayName).font(.headline)
                Text(source.url.path)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .truncationMode(.middle)
            }
            Spacer()
        }
        .padding(12)
        .background(
            isSelected
                ? Color.accentColor.opacity(0.08)
                : Color(nsColor: .controlBackgroundColor)
        )
        .clipShape(RoundedRectangle(cornerRadius: 8))
        .overlay(
            RoundedRectangle(cornerRadius: 8)
                .stroke(isSelected ? Color.accentColor.opacity(0.4) : Color.clear, lineWidth: 1)
        )
    }

    private func performImport() {
        let toImport = availableSources.filter { selectedIds.contains($0.id) }
        importWarnings = MigrationCoordinator.importSources(toImport, into: &prefs.config)
        prefs.persist()
        didImport = true
    }
}

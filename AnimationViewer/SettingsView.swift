import AnimationViewerKit
import SwiftUI

/// The feed address (typed here, never in the repository) and the cache.
struct SettingsView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    @State private var text = ""
    @State private var invalid = false

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    TextField("https://<tailnet-host>/", text: $text)
                        .keyboardType(.URL)
                        .textContentType(.URL)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .onSubmit { Task { await save() } }
                    if invalid {
                        Text("That isn't a web address.").foregroundStyle(.red)
                    }
                } header: {
                    Text("Feed address")
                } footer: {
                    Text("The phone must be on the tailnet to reach it.")
                }
                Section("Feed") {
                    if let index = model.snapshot.index {
                        LabeledContent("Updated", value: index.generated.formatted(date: .abbreviated, time: .shortened))
                        LabeledContent("Items", value: "\(index.items.count)")
                        LabeledContent("Version", value: "\(index.version)")
                    } else {
                        Text("Nothing loaded.").foregroundStyle(.secondary)
                    }
                }
                Section {
                    Button("Clear saved thumbnails and index", role: .destructive) {
                        Task { await model.clearCache() }
                    }
                }
            }
            .navigationTitle("Settings")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Close") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Save") { Task { await save() } }
                }
            }
            .onAppear { text = model.addressText }
        }
    }

    private func save() async {
        if await model.setAddress(text) {
            dismiss()
        } else {
            invalid = true
        }
    }
}

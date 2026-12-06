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
                Section {
                    NavigationLink("Models in the feed") { ModelDebugList() }
                    NavigationLink("Placeholder figure (bundled)") { ModelViewerView(source: .bundled) }
                } header: {
                    Text("3D models (debug)")
                } footer: {
                    Text("Until the Models home screen exists. The Look menu inside the viewer holds the outline and shading routes.")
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
                if let problem = model.lastPlaybackProblem {
                    Section("Last playback problem") {
                        Text(problem).font(.footnote.monospaced()).textSelection(.enabled)
                    }
                }
                Section {
                    Button("Mark everything as seen") { model.markAllSeen() }
                }
                Section {
                    LabeledContent("Files on this phone", value: "\(model.savedKeys.count)")
                    LabeledContent("Space used",
                                   value: ByteCountFormatter.string(fromByteCount: model.savedBytes, countStyle: .file))
                    Picker("Keep up to", selection: Binding(get: { model.cacheLimit }, set: { model.setCacheLimit($0) })) {
                        ForEach(CacheLimit.choices, id: \.self) { bytes in
                            Text(ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file)).tag(bytes)
                        }
                    }
                    Toggle("Fetch new items ahead of time", isOn: Binding(
                        get: { model.prefetchNew }, set: { model.setPrefetch($0) }))
                    LabeledContent("Pinned", value: "\(model.pinnedKeys.count) (\(ByteCountFormatter.string(fromByteCount: model.pinnedBytes, countStyle: .file)))")
                    if !model.pinnedKeys.isEmpty {
                        Button("Unpin all") { model.unpinAll() }
                    }
                    Button("Remove downloaded files", role: .destructive) { model.removeSavedFiles() }
                    Button("Clear thumbnails and index", role: .destructive) {
                        Task { await model.clearCache() }
                    }
                } header: {
                    Text("Saved on this phone")
                } footer: {
                    Text("Sheets and shots you open are kept so they open off the tailnet. The least recently opened go first when the limit is reached; pinned ones never do. Fetching ahead only happens on Wi-Fi, not on cellular, a hotspot or Low Data Mode.")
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

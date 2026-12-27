import SwiftUI
import UniformTypeIdentifiers
import DesignSystem
import LibraryStore
import RevAMPedDomain

struct LocalCollectionsView: View {
    let model: LocalCollectionModel
    let play: @MainActor ([Track], Int) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var createsPlaylist = false
    @State private var createsSmartCollection = false
    @State private var importsFile = false
    @State private var importDraft: CollectionImportDraft?

    var body: some View {
        NavigationStack {
            List {
                CollectionIntroduction()
                    .listRowBackground(Color.clear)
                    .listRowSeparator(.hidden)
                if let error = model.error { CollectionErrorRow(message: error) }
                if model.account == nil {
                    ContentUnavailableView("Your music, your order", systemImage: "music.note.list", description: Text("Connect to Plex to start a personal collection for your account."))
                        .listRowBackground(Color.clear)
                } else {
                    CollectionCreateActions(
                        createPlaylist: { createsPlaylist = true },
                        createSmartCollection: { createsSmartCollection = true }
                    )
                    .disabled(!model.canEdit)
                    .listRowBackground(Color.clear)
                    .listRowSeparator(.hidden)
                    if model.isLoading { ProgressView("Opening your collection…") }
                    Section("Playlists") {
                        if model.playlists.isEmpty && !model.isLoading {
                            CollectionEmptyRow(title: "Start with a name.", message: "A late-night mix. A weekend soundtrack. Make room for the music you want to keep together.")
                        }
                        ForEach(model.playlists) { playlist in
                            NavigationLink {
                                LocalPlaylistDetailView(model: model, playlistID: playlist.id, play: play)
                            } label: {
                                LocalCollectionSummary(title: playlist.title, count: playlist.entries.count, symbol: "music.note.list", color: Prism.orchid)
                            }
                        }
                    }
                    Section {
                        ForEach(model.smartCollections) { collection in
                            NavigationLink {
                                SmartCollectionResultView(model: model, collection: collection, play: play)
                            } label: {
                                HStack(spacing: 16) {
                                    CollectionGlyph(symbol: "line.3.horizontal.decrease", color: Prism.azure)
                                    VStack(alignment: .leading, spacing: 4) {
                                        Text(collection.title).font(.headline)
                                        Text("\(collection.rules.count) rules · Cached library")
                                            .font(.subheadline).foregroundStyle(.secondary)
                                    }
                                }
                                .padding(.vertical, 8)
                            }
                        }
                        if model.smartCollections.isEmpty {
                            CollectionEmptyRow(title: "Let your library surprise you.", message: "Bring together ratings, years, genres and downloaded music with rules you control.")
                        }
                    } header: {
                        Text("Smart collections")
                    } footer: {
                        Text("Rules use music cached on this device. They do not search your entire Plex library unless that library has been loaded here.")
                    }
                }
            }
            .listStyle(.plain)
            .scrollContentBackground(.hidden)
            .background { PrismBackground() }
            .navigationTitle("Your collection")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) { Button("Done", systemImage: "checkmark") { dismiss() } }
                ToolbarItem(placement: .topBarLeading) {
                    Menu {
                        Button("Import JSON backup", systemImage: "square.and.arrow.down") { importsFile = true }
                            .disabled(!model.canEdit)
                        if let id = model.lastEditedPlaylistID {
                            Button("Undo last playlist change", systemImage: "arrow.uturn.backward") { Task { await model.undo(id) } }
                                .disabled(!model.canEdit)
                        }
                    } label: {
                        Image(systemName: "ellipsis").frame(minWidth: 44, minHeight: 44)
                    }
                    .accessibilityLabel("Collection actions")
                }
            }
            .sheet(isPresented: $createsPlaylist) {
                CollectionNameView(title: "New playlist", initialName: "", model: model) { title in
                    await model.create(title: title) != nil
                }
            }
            .sheet(isPresented: $createsSmartCollection) { SmartCollectionEditor(model: model) }
            .sheet(item: $importDraft) { draft in CollectionImportView(model: model, draft: draft) }
            .fileImporter(isPresented: $importsFile, allowedContentTypes: [.json]) { result in
                Task {
                    do {
                        let data = try await CollectionFileReader.read(result.get())
                        if let preview = await model.previewImport(data) {
                            importDraft = .init(data: data, preview: preview)
                        }
                    } catch {
                        model.error = String(localized: "The backup could not be opened. Choose a RevAMPed JSON backup smaller than 5 MB.")
                    }
                }
            }
            .onChange(of: model.account) { _, _ in dismiss() }
        }
    }
}

private struct CollectionIntroduction: View {
    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Label("On this device · Not synced to Plex", systemImage: "iphone")
                .font(.caption.weight(.semibold)).foregroundStyle(.secondary)
            Text("Make it\npersonal.")
                .font(.largeTitle.weight(.bold)).fontDesign(.rounded)
                .foregroundStyle(.primary)
            PrismRibbon().frame(height: 54).clipped()
            Text("The tracks you love. In the order only you would choose.")
                .font(.title3).foregroundStyle(.secondary)
        }
        .padding(.vertical, 16)
        .accessibilityElement(children: .combine)
    }
}

private struct CollectionCreateActions: View {
    let createPlaylist: () -> Void
    let createSmartCollection: () -> Void

    var body: some View {
        GlassEffectContainer(spacing: 18) {
            VStack(alignment: .leading, spacing: 12) {
                Button("New playlist", systemImage: "plus", action: createPlaylist)
                    .buttonStyle(.glassProminent).tint(Prism.orchid)
                Button("Build a smart collection", systemImage: "line.3.horizontal.decrease", action: createSmartCollection)
                    .buttonStyle(.glass)
            }
        }
        .controlSize(.large)
        .padding(.bottom, 12)
    }
}

struct CollectionGlyph: View {
    let symbol: String
    let color: Color
    var body: some View {
        Image(systemName: symbol)
            .font(.system(size: 24, weight: .semibold)).foregroundStyle(color)
            .frame(width: 50, height: 54)
            .background(color.opacity(0.10), in: .rect(cornerRadius: 14))
            .accessibilityHidden(true)
    }
}

struct LocalCollectionSummary: View {
    let title: String
    let count: Int
    let symbol: String
    let color: Color
    var body: some View {
        HStack(spacing: 16) {
            CollectionGlyph(symbol: symbol, color: color)
            VStack(alignment: .leading, spacing: 5) {
                Text(title).font(.headline)
                Text("\(count) tracks").font(.subheadline).foregroundStyle(.secondary)
            }
        }
        .padding(.vertical, 8)
    }
}

struct CollectionEmptyRow: View {
    let title: LocalizedStringResource
    let message: LocalizedStringResource
    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(title).font(.headline)
            Text(message).font(.subheadline).foregroundStyle(.secondary)
        }
        .padding(.vertical, 16)
        .listRowBackground(Color.clear)
    }
}

struct CollectionErrorRow: View {
    let message: String
    var body: some View {
        Label(message, systemImage: "exclamationmark.circle")
            .font(.subheadline).foregroundStyle(.primary)
            .padding(.vertical, 8)
            .accessibilityElement(children: .combine)
    }
}

struct CollectionNameView: View {
    let title: LocalizedStringResource
    let model: LocalCollectionModel
    let save: @MainActor (String) async -> Bool
    @Environment(\.dismiss) private var dismiss
    @State private var name: String

    init(title: LocalizedStringResource, initialName: String, model: LocalCollectionModel,
         save: @escaping @MainActor (String) async -> Bool) {
        self.title = title; self.model = model; self.save = save; self.name = initialName
    }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    TextField("Playlist name", text: $name).textInputAutocapitalization(.sentences)
                        .submitLabel(.done)
                } footer: {
                    Text("On this device · Not synced to Plex. Your music and its original playlists stay unchanged.")
                }
                if let error = model.error { CollectionErrorRow(message: error) }
            }
            .navigationTitle(Text(title)).navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Save") { Task { if await save(name) { dismiss() } } }
                        .disabled(name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || !model.canEdit)
                }
            }
        }
    }
}

struct CollectionBackupDocument: FileDocument {
    static var readableContentTypes: [UTType] { [.json] }
    var data: Data
    init(data: Data) { self.data = data }
    init(configuration: ReadConfiguration) throws {
        guard let data = configuration.file.regularFileContents else { throw CocoaError(.fileReadCorruptFile) }
        self.data = data
    }
    func fileWrapper(configuration: WriteConfiguration) throws -> FileWrapper { FileWrapper(regularFileWithContents: data) }
}

struct CollectionImportDraft: Identifiable {
    let id = UUID()
    let data: Data
    let preview: PlaylistImportPreview
}

private struct CollectionImportView: View {
    let model: LocalCollectionModel
    let draft: CollectionImportDraft
    @Environment(\.dismiss) private var dismiss
    @State private var name = ""

    var body: some View {
        NavigationStack {
            List {
                Section {
                    TextField("Playlist name", text: $name)
                    LabeledContent("Destination", value: "On this device")
                    LabeledContent("Tracks in backup", value: draft.preview.totalCount.formatted())
                    LabeledContent("Matched", value: draft.preview.matched.count.formatted())
                    LabeledContent("Unresolved", value: draft.preview.unresolved.count.formatted())
                } footer: {
                    Text("Creates a new local playlist. Track order and repeated tracks are preserved. This does not import audio files or change Plex.")
                }
                if !draft.preview.unresolved.isEmpty {
                    Section {
                        ForEach(draft.preview.unresolved) { entry in
                            CollectionTrackText(track: entry.track)
                        }
                    } header: { Text("Needs a matching library") } footer: {
                        Text("Nothing will be imported until every track is resolved. Keep your original backup, load its matching account and library, then import again. Your file is never changed.")
                    }
                } else {
                    Section("Exact order") {
                        ForEach(draft.preview.matched) { entry in CollectionTrackText(track: entry.track) }
                    }
                }
                if let error = model.error { CollectionErrorRow(message: error) }
            }
            .navigationTitle("Review import").navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Import") {
                        Task { if await model.importPlaylist(draft.data, title: name) != nil { dismiss() } }
                    }
                    .disabled(!draft.preview.unresolved.isEmpty || name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || !model.canEdit)
                }
            }
            .task { name = draft.preview.title }
        }
    }
}

struct CollectionTrackText: View {
    var labels = SongLabelSettings()
    let track: Track
    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            Text(track.title).font(.body.weight(.medium)).foregroundStyle(.primary)
            Text(track.artist).font(.subheadline).foregroundStyle(.secondary)
            if !track.album.isEmpty { Text(track.album).font(.caption).foregroundStyle(.secondary) }
            labels.line(for: track)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.vertical, 6)
        .accessibilityElement(children: .combine)
    }
}

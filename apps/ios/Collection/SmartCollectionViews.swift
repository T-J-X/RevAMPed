import SwiftUI
import DesignSystem
import LibraryStore
import RevAMPedDomain

struct SmartCollectionEditor: View {
    let model: LocalCollectionModel
    @Environment(\.dismiss) private var dismiss
    @State private var draft = SmartCollectionDraft()
    @State private var matches: [Track] = []
    @State private var isEvaluating = false

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    TextField("Collection name", text: $draft.title)
                } footer: { Text("On this device · Not synced to Plex. A track must match every enabled rule.") }
                Section("Choose your rules") {
                    Toggle("Minimum rating", isOn: $draft.usesRating)
                    if draft.usesRating {
                        Picker("At least", selection: $draft.minimumRating) {
                            Text("½ star").tag(1)
                            Text("1 star").tag(2)
                            Text("1½ stars").tag(3)
                            Text("2 stars").tag(4)
                            Text("2½ stars").tag(5)
                            Text("3 stars").tag(6)
                            Text("3½ stars").tag(7)
                            Text("4 stars").tag(8)
                            Text("4½ stars").tag(9)
                            Text("5 stars").tag(10)
                        }
                    }
                    Toggle("Genre", isOn: $draft.usesGenre)
                    if draft.usesGenre {
                        TextField("Exact genre, such as Jazz", text: $draft.genre)
                            .textInputAutocapitalization(.words)
                    }
                    Toggle("Year range", isOn: $draft.usesYears)
                    if draft.usesYears {
                        TextField("First year", text: $draft.firstYear).keyboardType(.numberPad)
                        TextField("Last year", text: $draft.lastYear).keyboardType(.numberPad)
                        if !draft.validYears { Text("Enter a complete year range with the first year before the last.").font(.caption).foregroundStyle(.secondary) }
                    }
                    Toggle("Downloaded on this device", isOn: $draft.downloaded)
                    Toggle("No recorded plays on this device", isOn: $draft.unplayed)
                        .disabled(!model.hasListeningHistory && !draft.unplayed)
                    if !model.hasListeningHistory {
                        Text("Enable Listening History in Settings to use this rule.")
                            .font(.footnote).foregroundStyle(.secondary)
                    }
                }
                Section {
                    HStack {
                        Text("\(matches.count) matching tracks").font(.headline)
                        Spacer()
                        if isEvaluating { ProgressView().accessibilityLabel("Updating matches") }
                    }
                    if !draft.hasRules {
                        Text("Enable a rule to build your collection.").foregroundStyle(.secondary)
                    } else if draft.isValid && !isEvaluating && matches.isEmpty {
                        Text("No cached tracks match every rule. Try widening the year range or using fewer rules.").foregroundStyle(.secondary)
                    }
                    ForEach(matches.prefix(5)) { track in CollectionTrackText(track: track) }
                    if matches.count > 5 { Text("And \(matches.count - 5) more").font(.subheadline).foregroundStyle(.secondary) }
                } header: { Text("Live preview") } footer: {
                    Text("Searches \(model.cachedTrackCount) cached tracks for this account. Missing ratings, years or genres do not match those rules. Local play history is separate from Plex play counts.")
                }
                if let error = model.error { CollectionErrorRow(message: error) }
            }
            .tint(Prism.actionTint)
            .navigationTitle("Build a collection").navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Save") {
                        Task { if await model.saveSmartCollection(title: draft.title, rules: draft.rules) { dismiss() } }
                    }
                    .disabled((draft.unplayed && !model.hasListeningHistory) || !draft.isValid || !draft.hasRules || draft.title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || !model.canEdit)
                }
            }
            .task(id: ListeningRefresh(content: draft, changeID: draft.unplayed ? model.listeningChangeID : nil)) {
                guard draft.isValid, draft.hasRules else { matches = []; isEvaluating = false; return }
                isEvaluating = true
                let result = await model.evaluate(draft.rules)
                guard !Task.isCancelled else { return }
                matches = result; isEvaluating = false
            }
        }
    }
}

private struct ListeningRefresh<Content: Equatable>: Equatable {
    let content: Content
    let changeID: UUID?
}

private struct SmartCollectionDraft: Hashable {
    var title = ""
    var usesRating = false
    var minimumRating = 8
    var usesGenre = false
    var genre = ""
    var usesYears = false
    var firstYear = ""
    var lastYear = ""
    var downloaded = false
    var unplayed = false

    var validYears: Bool {
        guard let first = Int(firstYear), let last = Int(lastYear) else { return false }
        return first > 0 && first <= last && last <= 9999
    }
    var isValid: Bool {
        (!usesYears || validYears) && (!usesGenre || !genre.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
    }
    var hasRules: Bool { usesRating || usesGenre || usesYears || downloaded || unplayed }
    var rules: [SmartRule] {
        var rules: [SmartRule] = []
        if usesRating { rules.append(.minimumRating(minimumRating)) }
        if usesGenre { rules.append(.genre(genre.trimmingCharacters(in: .whitespacesAndNewlines))) }
        if usesYears, validYears, let first = Int(firstYear), let last = Int(lastYear) { rules.append(.years(first...last)) }
        if downloaded { rules.append(.downloaded) }
        if unplayed { rules.append(.unplayed) }
        return rules
    }
}

struct SmartCollectionResultView: View {
    let model: LocalCollectionModel
    let collection: SmartCollection
    let play: @MainActor ([Track], Int) -> Void
    @State private var matches: [Track] = []
    @State private var isLoading = true
    @State private var savesSnapshot = false

    var body: some View {
        List {
            SmartCollectionHeader(collection: collection, count: matches.count, isLoading: isLoading) {
                play(matches, 0)
            }
            .listRowBackground(Color.clear).listRowSeparator(.hidden)
            if let error = model.error { CollectionErrorRow(message: error) }
            Section("Matches in your cached library") {
                ForEach(matches) { track in
                    Button {
                        guard let index = matches.firstIndex(where: { $0.id == track.id }) else { return }
                        play(matches, index)
                    } label: { CollectionTrackText(track: track) }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Play \(track.title), \(track.artist)")
                }
                if collection.rules.contains(.unplayed) && !model.hasListeningHistory {
                    CollectionEmptyRow(title: "History is unavailable", message: "Enable Listening History in Settings to use the recorded plays rule.")
                } else if !isLoading && matches.isEmpty {
                    CollectionEmptyRow(title: "No matches here yet.", message: "This collection uses only the cached library for this account. Load more music or return after your library changes.")
                }
            }
        }
        .listStyle(.plain).scrollContentBackground(.hidden)
        .background { PrismBackground() }
        .navigationTitle(collection.title).navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Button("Save as playlist", systemImage: "text.badge.plus") { savesSnapshot = true }
                    .disabled(matches.isEmpty || !model.canEdit || isLoading)
            }
        }
        .sheet(isPresented: $savesSnapshot) { SaveQueueCollectionView(model: model, tracks: matches, source: .smartCollection) }
        .task(id: ListeningRefresh(content: collection, changeID: collection.rules.contains(.unplayed) ? model.listeningChangeID : nil)) {
            isLoading = true
            matches = []
            let result = await model.evaluate(collection.rules)
            guard !Task.isCancelled else { return }
            matches = result; isLoading = false
        }
        .refreshable { matches = await model.evaluate(collection.rules) }
    }
}

private struct SmartCollectionHeader: View {
    let collection: SmartCollection
    let count: Int
    let isLoading: Bool
    let play: () -> Void
    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            CollectionGlyph(symbol: "line.3.horizontal.decrease", color: Prism.azure)
            Text(collection.title).font(.largeTitle.bold()).fontDesign(.rounded)
            Text("\(count) matches · On this device").font(.subheadline).foregroundStyle(.secondary)
            VStack(alignment: .leading, spacing: 8) {
                ForEach(Array(collection.rules.enumerated()), id: \.offset) { item in
                    Label(SmartRuleSummary.title(item.element), systemImage: "checkmark")
                        .font(.subheadline).foregroundStyle(.secondary)
                }
            }
            Text("All rules must match. Not synced to Plex.").font(.caption).foregroundStyle(.secondary)
            Button("Play collection", systemImage: "play.fill", action: play)
                .buttonStyle(.glassProminent).controlSize(.large).tint(Prism.actionTint)
                .disabled(count == 0 || isLoading)
            if isLoading { ProgressView("Finding matches…") }
        }
        .padding(.vertical, 20)
    }
}

private enum SmartRuleSummary {
    static func title(_ rule: SmartRule) -> String {
        switch rule {
        case .minimumRating(let halfStars): String(localized: "Rating: at least \((Double(halfStars) / 2).formatted()) stars")
        case .genre(let genre): String(localized: "Genre: \(genre)")
        case .years(let years): String(localized: "Years: \(years.lowerBound.formatted(.number.grouping(.never)))–\(years.upperBound.formatted(.number.grouping(.never)))")
        case .downloaded: String(localized: "Downloaded on this device")
        case .unplayed: String(localized: "No recorded plays on this device")
        case .text(let query): String(localized: "Contains: \(query)")
        }
    }
}

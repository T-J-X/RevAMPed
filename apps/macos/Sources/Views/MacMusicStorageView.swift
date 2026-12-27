import LibraryStore
import SwiftUI

/// Settings is the only entry point. A new verified source discards the
/// entire pane, including a pending confirmation and cross-library choice.
@MainActor
struct MacMusicStorageView: View {
    let model: MacAppModel

    var body: some View {
        if let session = model.musicStorageSession {
            MacStorageReviewPane(model: model, session: session).id(session)
        } else {
            ContentUnavailableView {
                Label("Choose a library", systemImage: "internaldrive")
            } description: {
                Text("Select a library to review the music saved on this Mac.")
            } actions: {
                Button("Open Connected Services") { model.settingsCategory = .connectedServices }
                    .buttonStyle(.glass)
            }
        }
    }
}

@MainActor
private struct MacStorageReviewPane: View {
    let model: MacAppModel
    let session: MacMusicStorageSession
    @State private var includeImports = false
    @State private var review: MacMusicStorageReview?
    @State private var confirmation: UUID?
    @State private var request = UUID()
    @State private var work: Task<Void, Never>?
    @State private var cancelling = false
    @State private var message: String?
    @State private var completed: OriginalStorageResult?

    private var current: Bool {
        model.settingsCategory == .musicStorage && model.musicStorageSession == session
    }

    var body: some View {
        Form {
            if current {
                if let review, review.includesImports == includeImports {
                    inventory(review)
                    duplicates(review)
                } else if let completed {
                    outcome(completed)
                } else if let message {
                    Section {
                        Text(message).fixedSize(horizontal: false, vertical: true)
                        checkAgain
                    }
                } else {
                    ProgressView("Reviewing saved music…")
                }
            }
        }
        .formStyle(.grouped)
        .privacySensitive()
        .accessibilityIdentifier("music-storage")
        .task(id: request) {
            guard current else { return }
            let stamp = request
            do {
                let value = try await model.reviewMusicStorage(session: session, includeImports: includeImports)
                guard !Task.isCancelled, current, stamp == request, value.includesImports == includeImports else { return }
                review = value
            } catch {
                guard !Task.isCancelled, current, stamp == request else { return }
                message = "Couldn’t review saved music. Try again when your library is ready."
            }
        }
        .onDisappear {
            confirmation = nil
            work?.cancel()
        }
    }

    private func inventory(_ receipt: MacMusicStorageReview) -> some View {
        let counts = receipt.summary
        return Section {
            LabeledContent("Songs", value: counts.songs.formatted())
            LabeledContent("Saved files", value: counts.files.formatted())
            LabeledContent("Original audio", value: bytes(counts.fileBytes))
            if receipt.canIncludeImports {
                Toggle("Include music imported on this Mac", isOn: Binding(
                    get: { includeImports },
                    set: { value in
                        guard current, work == nil, value != includeImports else { return }
                        includeImports = value
                        refresh()
                    }))
                    .disabled(work != nil)
                    .accessibilityIdentifier("storage.includeDevice")
            }
        } header: {
            Text(model.isUsingDeviceLibrary ? "On This Mac" : includeImports ? "Selected library and imports" : "Selected library")
        } footer: {
            Text("Several songs can use one file. Sizes count original file lengths and exclude artwork and cache files.")
        }
    }

    private func duplicates(_ receipt: MacMusicStorageReview) -> some View {
        let counts = receipt.summary
        return Section {
            if work != nil {
                HStack {
                    ProgressView(cancelling ? "Stopping…" : "Verifying complete files…").controlSize(.small)
                    Spacer()
                    Button("Cancel", role: .cancel) {
                        cancelling = true
                        work?.cancel()
                    }
                    .disabled(cancelling)
                    .accessibilityIdentifier("storage.cancel")
                }
            } else if counts.possibleDuplicateFiles > 0 {
                LabeledContent("Possible duplicates", value: counts.possibleDuplicateFiles.formatted())
                LabeledContent("Possible duplicate size", value: bytes(counts.possibleDuplicateBytes))
                if model.musicStorageBusy {
                    Text("Wait for playback, imports and transfers to finish before verifying.")
                        .foregroundStyle(.secondary)
                }
                HStack {
                    Button("Verify and Share Storage…", systemImage: "square.stack.3d.up") {
                        guard current, review?.id == receipt.id, work == nil else { return }
                        confirmation = receipt.id
                    }
                    .buttonStyle(.glassProminent)
                    .disabled(model.musicStorageBusy)
                    .accessibilityIdentifier("storage.verify")
                    checkAgain
                }
                .confirmationDialog("Use one copy of identical files?", isPresented: Binding(
                    get: { confirmation != nil }, set: { if !$0 { confirmation = nil } }),
                    titleVisibility: .visible, presenting: confirmation) { approved in
                    Button("Verify and Share Storage", role: .destructive) {
                        verify(receipt, confirmation: approved)
                    }
                    Button("Cancel", role: .cancel) {}
                } message: { _ in
                    Text("RevAMPed will remove verified duplicate copies and keep each song and playlist. Future matches within a library can use one file. This upgrades storage on this Mac. Older versions of RevAMPed won’t open the upgraded library.")
                }
            } else {
                Label("No duplicate files found", systemImage: "checkmark.circle")
                checkAgain
            }
        } header: {
            Text("Identical files")
        } footer: {
            Text("Verification happens on this Mac. Your original source files and server stay untouched. Changes in available disk space may differ from the file sizes shown.")
        }
    }

    private func outcome(_ result: OriginalStorageResult) -> some View {
        Section("Verification complete") {
            LabeledContent("Files verified", value: result.verifiedFiles.formatted())
            LabeledContent("Duplicate files removed", value: result.removedFiles.formatted())
            LabeledContent("File size removed", value: bytes(result.removedFileBytes))
            LabeledContent("Songs retained", value: result.after.songs.formatted())
            Text("Songs and playlists remain separate. Actual free space may differ because of compression and local snapshots.")
                .foregroundStyle(.secondary)
            checkAgain
        }
    }

    private var checkAgain: some View {
        Button("Check Again") { refresh() }
            .accessibilityIdentifier("storage.refresh")
            .disabled(work != nil)
    }

    private func bytes(_ value: Int64) -> String { value.formatted(.byteCount(style: .file)) }

    private func refresh() {
        guard current, work == nil else { return }
        confirmation = nil
        review = nil
        completed = nil
        message = nil
        request = UUID()
    }

    private func verify(_ receipt: MacMusicStorageReview, confirmation: UUID) {
        guard current, work == nil, review?.id == receipt.id,
              receipt.accepts(session, confirmation: confirmation, includeImports: includeImports) else { return }
        let stamp = request
        work = Task { @MainActor in
            defer { work = nil; cancelling = false }
            do {
                let result = try await model.optimizeMusicStorage(receipt, confirmation: confirmation,
                                                                  includeImports: includeImports)
                try Task.checkCancellation()
                guard current, request == stamp else { return }
                review = nil
                completed = result
            } catch {
                guard current, request == stamp else { return }
                review = nil
                if Task.isCancelled || error is CancellationError {
                    message = "Verification stopped. Check again for current file counts."
                } else if let failure = error as? OriginalStorageError {
                    message = failure.localizedDescription
                } else {
                    message = "Couldn’t update storage. Reopen your library before trying again."
                }
            }
        }
    }
}

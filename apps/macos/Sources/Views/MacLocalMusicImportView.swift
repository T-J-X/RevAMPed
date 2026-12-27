import DesignSystem
import Foundation
import RevAMPedDomain
import SwiftUI
import UniformTypeIdentifiers

/// Native selection and presentation; the app model and shared importer own every music change.
@MainActor
struct MacLocalMusicImportView: View {
    let model: MacAppModel
    @Environment(\.dismiss) private var dismiss
    @State private var chooser: MacMusicChooserRequest?
    @State private var isChoosing = false
    @State private var pickerIssue: String?
    @State private var isVisible = false

    var body: some View {
        let request = chooser
        VStack(alignment: .leading, spacing: 24) {
            MacMusicImportHeader()
            if model.isLoadingDeviceLibrary {
                ProgressView("Opening your music library…")
            } else if !model.isUsingDeviceLibrary {
                Text("Choose your device library to add music stored on this Mac.")
                    .foregroundStyle(.secondary)
                Button("Use On This Mac", systemImage: "internaldrive") {
                    Task { await model.selectDeviceLibrary() }
                }
                .buttonStyle(.glassProminent)
                .accessibilityIdentifier("local-music-select-device")
                if let issue = model.message {
                    Label(issue, systemImage: "exclamationmark.circle")
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                        .accessibilityIdentifier("local-music-device-notice")
                }
            } else {
                MacMusicImportProgress(model: model)
                if let issue = pickerIssue ?? model.musicImportError {
                    Label(issue, systemImage: "exclamationmark.circle")
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                        .accessibilityIdentifier("local-music-import-error")
                }
                if let batch = model.musicImportBatch, !batch.outcomes.isEmpty {
                    MacMusicImportResults(batch: batch)
                } else if !model.isImportingMusic {
                    Label("Choose audio files from Finder, an external drive or a file provider.",
                          systemImage: "doc.badge.plus")
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                        .frame(maxWidth: .infinity, minHeight: 100, alignment: .leading)
                }
            }
            Divider()
            GlassEffectContainer(spacing: 12) {
                HStack(spacing: 12) {
                    if model.isUsingDeviceLibrary {
                        Button("Choose Music Files…", systemImage: "plus") { beginChooser() }
                            .buttonStyle(.glassProminent)
                            .keyboardShortcut(.defaultAction)
                            .disabled(!model.canImportMusic || isChoosing)
                            .accessibilityIdentifier("local-music-choose-files")
                    }
                    if model.isImportingMusic {
                        Button(model.isCancellingMusicImport ? "Cancelling…" : "Cancel Import") {
                            model.cancelMusicImport()
                        }
                        .buttonStyle(.glass)
                        .disabled(model.isCancellingMusicImport)
                        .accessibilityIdentifier("local-music-cancel-import")
                    }
                    Spacer()
                    Button(model.isImportingMusic ? "Keep Browsing" : "Done") { dismiss() }
                        .buttonStyle(.glass)
                        .keyboardShortcut(.cancelAction)
                        .accessibilityIdentifier("local-music-import-done")
                }
                .controlSize(.large)
            }
        }
        .padding(28)
        .frame(minWidth: 560, idealWidth: 640, maxWidth: 740, minHeight: 350)
        .background { MacContentBackground() }
        .fileImporter(isPresented: Binding(get: {
            isChoosing && isVisible && chooser?.context == model.libraryPresentationID
        }, set: { isChoosing = $0 }),
                      allowedContentTypes: [.audio, .data], allowsMultipleSelection: true,
                      onCompletion: { result in completeChooser(result, request: request) },
                      onCancellation: { cancelChooser(request) })
        .onAppear { isVisible = true }
        .onChange(of: model.libraryPresentationID) { _, _ in resetChooser() }
        .onDisappear { isVisible = false; resetChooser() }
        .accessibilityIdentifier("local-music-import-sheet")
    }

    private func beginChooser() {
        guard isVisible, model.canImportMusic, let library = model.deviceLibraryID else { return }
        chooser = MacMusicChooserRequest(context: model.libraryPresentationID, library: library)
        pickerIssue = nil
        isChoosing = true
    }

    private func cancelChooser(_ request: MacMusicChooserRequest?) {
        guard let request, chooser?.id == request.id else { return }
        resetChooser()
    }

    private func completeChooser(_ result: Result<[URL], any Error>, request: MacMusicChooserRequest?) {
        guard let request, chooser?.id == request.id else { return }
        resetChooser()
        guard isVisible, request.context == model.libraryPresentationID,
              request.library == model.deviceLibraryID, model.canImportMusic else { return }
        switch result {
        case .success(let urls):
            guard !urls.isEmpty else { return }
            // Once accepted, import belongs to the app model and continues while the person browses.
            Task {
                guard request.context == model.libraryPresentationID,
                      request.library == model.deviceLibraryID, model.canImportMusic else { return }
                await model.importMusic(urls)
            }
        case .failure:
            pickerIssue = "The file selection could not be opened. Choose the music files again."
        }
    }

    private func resetChooser() {
        chooser = nil
        isChoosing = false
    }
}

private struct MacMusicChooserRequest: Identifiable {
    let id = UUID()
    let context: UUID
    let library: DeviceLibraryID
}

private struct MacMusicImportHeader: View {
    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Label("ON THIS MAC", systemImage: "internaldrive")
                .font(.caption.weight(.semibold))
                .foregroundStyle(.secondary)
            Text("Add your music")
                .font(.system(.largeTitle, design: .rounded, weight: .bold))
            Text("Choose up to 256 files at a time. RevAMPed keeps its own copy and leaves your originals untouched.")
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            Text("Audio is checked before it enters your library. Identical files already saved here are skipped.")
                .font(.callout)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }
}

private struct MacMusicImportProgress: View {
    let model: MacAppModel

    var body: some View {
        if model.isImportingMusic {
            VStack(alignment: .leading, spacing: 8) {
                if let progress = model.musicImportProgress {
                    ProgressView(value: Double(progress.completedItems), total: Double(max(1, progress.totalItems))) {
                        Text(model.isCancellingMusicImport ? "Finishing cancellation…" : "Adding your music…")
                    }
                    Text("\(progress.completedItems) of \(progress.totalItems) files finished")
                        .font(.callout.monospacedDigit())
                    Text("Current file: \(progress.bytesCopied.formatted(.byteCount(style: .file))) copied")
                        .font(.caption.monospacedDigit())
                        .foregroundStyle(.secondary)
                } else {
                    ProgressView(model.isCancellingMusicImport ? "Cancelling import…" : "Checking your selection…")
                }
                Text("Finished songs are available in your library. You can keep browsing.")
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .accessibilityIdentifier("local-music-import-progress")
        }
    }
}

private struct MacMusicImportResults: View {
    let batch: LocalMusicImportBatch

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(batch.state == .running ? "Files" : batch.state == .completed ? "Import results" : "Saved results")
                .font(.headline)
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 14) {
                    ForEach(batch.outcomes) { outcome in MacMusicImportOutcomeRow(outcome: outcome) }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.vertical, 4)
            }
            .frame(minHeight: 90, idealHeight: 220, maxHeight: 280)
        }
        .accessibilityIdentifier("local-music-import-results")
    }
}

private struct MacMusicImportOutcomeRow: View {
    let outcome: LocalMusicImportOutcome

    private var status: LocalizedStringKey {
        switch outcome.disposition {
        case .queued: "Waiting"
        case .imported: "Added to your library"
        case .alreadyPresent: "Already in your library"
        case .failed: "Could not be added"
        case .cancelled: "Cancelled"
        }
    }

    private var symbol: String {
        switch outcome.disposition {
        case .queued: "clock"
        case .imported: "checkmark.circle.fill"
        case .alreadyPresent: "checkmark.circle"
        case .failed: "exclamationmark.circle"
        case .cancelled: "minus.circle"
        }
    }

    var body: some View {
        HStack(alignment: .top, spacing: 12) {
            Image(systemName: symbol)
                .foregroundStyle(outcome.disposition == .imported ? Color.accentColor : .secondary)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 4) {
                Text(outcome.displayFilename).fontWeight(.medium).textSelection(.enabled)
                Text(status).font(.callout).foregroundStyle(.secondary)
                if let issue = outcome.error {
                    Text(issue.localizedDescription)
                        .font(.callout)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
        }
        .accessibilityElement(children: .combine)
    }
}

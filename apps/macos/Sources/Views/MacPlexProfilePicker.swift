import SwiftUI

/// Presentation-only identity. Authentication and the active account remain service-owned.
struct MacPlexProfileOption: Identifiable, Hashable, Sendable {
    let id: String
    let name: String
    let isProtected: Bool

    init(id: String, name: String, isProtected: Bool) {
        self.id = id
        self.name = name
        self.isProtected = isProtected
    }
}

/// The presenter owns closing its window or sheet through `onClose`. `select` must return
/// after committing confirmed identity, honor cancellation before committing, and throw on
/// failure. Supply sanitized error text.
@MainActor
struct MacPlexProfilePicker: View {
    let profiles: [MacPlexProfileOption]
    let currentProfileID: String?
    let isLoading: Bool
    let errorMessage: String?
    private let reload: @MainActor () async -> Void
    private let select: @MainActor (_ id: String, _ pin: String?) async throws -> Void
    private let onClose: @MainActor () -> Void

    @State private var selectedProfileID: String?
    @State private var pin = ""
    @State private var switchFailed = false
    @State private var isSwitching = false
    @State private var operationID: UUID?
    @State private var operation: Task<Void, Never>?

    init(
        profiles: [MacPlexProfileOption],
        currentProfileID: String?,
        isLoading: Bool,
        errorMessage: String?,
        reload: @escaping @MainActor () async -> Void,
        select: @escaping @MainActor (_ id: String, _ pin: String?) async throws -> Void,
        onClose: @escaping @MainActor () -> Void
    ) {
        self.profiles = profiles
        self.currentProfileID = currentProfileID
        self.isLoading = isLoading
        self.errorMessage = errorMessage
        self.reload = reload
        self.select = select
        self.onClose = onClose
    }

    private var selectedProfile: MacPlexProfileOption? {
        profiles.first { $0.id == selectedProfileID }
    }

    private var isBusy: Bool { isLoading || operationID != nil }

    private var canSwitch: Bool {
        guard !isBusy, let selectedProfile, selectedProfile.id != currentProfileID else { return false }
        return !selectedProfile.isProtected || !pin.isEmpty
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 20) {
            MacPlexProfileHeader()

            ScrollView {
                if profiles.isEmpty {
                    MacPlexProfileEmptyState(isLoading: isBusy)
                        .frame(maxWidth: .infinity, minHeight: 160)
                } else {
                    LazyVGrid(columns: [GridItem(.adaptive(minimum: 210), spacing: 12)], spacing: 12) {
                        ForEach(profiles) { profile in
                            MacPlexProfileCard(
                                profile: profile,
                                isCurrent: profile.id == currentProfileID,
                                isSelected: profile.id == selectedProfileID
                            ) {
                                selectedProfileID = profile.id
                                pin = ""
                                switchFailed = false
                            }
                            .disabled(isBusy)
                        }
                    }
                    .padding(3)
                }
            }
            .frame(minHeight: 160, idealHeight: 260, maxHeight: 320)

            if let selectedProfile, selectedProfile.isProtected, selectedProfile.id != currentProfileID {
                MacPlexProfilePINEntry(name: selectedProfile.name, pin: $pin, isBusy: isBusy,
                                       submit: beginSwitch)
                    .id(selectedProfile.id)
            }

            MacPlexProfileFeedback(
                switchFailed: switchFailed,
                errorMessage: errorMessage
            )

            MacPlexProfileActions(
                isBusy: isBusy,
                isSwitching: isSwitching,
                canSwitch: canSwitch,
                cancel: cancel,
                reload: beginReload,
                submit: beginSwitch
            )
        }
        .padding(24)
        .frame(minWidth: 490, idealWidth: 540, maxWidth: 620)
        .onAppear {
            if profiles.isEmpty && !isLoading { beginReload() }
        }
        .onChange(of: profiles) { _, updated in
            if let selectedProfileID, !updated.contains(where: { $0.id == selectedProfileID }) {
                self.selectedProfileID = nil
                pin = ""
                switchFailed = false
            }
        }
        .onChange(of: currentProfileID) { _, _ in pin = "" }
        .onDisappear(perform: cancelOperation)
    }

    private func beginReload() {
        guard !isBusy else { return }
        pin = ""
        switchFailed = false
        let id = UUID()
        operationID = id
        operation = Task { @MainActor in
            guard !Task.isCancelled else { return }
            await reload()
            guard !Task.isCancelled, operationID == id else { return }
            operationID = nil
            operation = nil
        }
    }

    private func beginSwitch() {
        guard canSwitch, let profile = selectedProfile else { return }
        // The PIN is never copied to display text, logs, preferences, or persisted view state.
        let submittedPIN = profile.isProtected ? pin : nil
        pin = ""
        switchFailed = false
        isSwitching = true
        let id = UUID()
        operationID = id
        operation = Task { @MainActor in
            do {
                try Task.checkCancellation()
                try await select(profile.id, submittedPIN)
                try Task.checkCancellation()
                guard operationID == id else { return }
                operationID = nil
                operation = nil
                isSwitching = false
                onClose()
            } catch {
                guard operationID == id else { return }
                operationID = nil
                operation = nil
                isSwitching = false
                guard !Task.isCancelled, !(error is CancellationError) else { return }
                // Service diagnostics can contain request details. Render a safe retry state.
                switchFailed = true
            }
        }
    }

    private func cancelOperation() {
        operationID = nil
        operation?.cancel()
        operation = nil
        isSwitching = false
        pin = ""
    }

    private func cancel() {
        cancelOperation()
        onClose()
    }
}

private struct MacPlexProfileHeader: View {
    var body: some View {
        HStack(alignment: .top, spacing: 14) {
            Image(systemName: "person.2.fill")
                .font(.system(size: 25, weight: .semibold))
                .foregroundStyle(.white)
                .frame(width: 54, height: 54)
                .background {
                    RoundedRectangle(cornerRadius: 16)
                        .fill(LinearGradient(colors: [.indigo, .purple, .pink],
                                             startPoint: .topLeading, endPoint: .bottomTrailing))
                }
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 5) {
                Text("Choose your Plex profile")
                    .font(.title2.bold())
                    .accessibilityAddTraits(.isHeader)
                Text("Use your own profile to see the music available to you.")
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }
}

private struct MacPlexProfileCard: View {
    let profile: MacPlexProfileOption
    let isCurrent: Bool
    let isSelected: Bool
    let choose: () -> Void
    @Environment(\.colorSchemeContrast) private var contrast

    private var initials: String {
        profile.name.split(whereSeparator: \.isWhitespace)
            .prefix(2).compactMap(\.first).map(String.init).joined().localizedUppercase
    }

    var body: some View {
        Button(action: choose) {
            HStack(spacing: 12) {
                ZStack {
                    Circle().fill(LinearGradient(colors: [.indigo, .purple],
                                                 startPoint: .topLeading, endPoint: .bottomTrailing))
                    if initials.isEmpty {
                        Image(systemName: "person.fill")
                    } else {
                        Text(initials).font(.headline)
                    }
                }
                .foregroundStyle(.white)
                .frame(width: 42, height: 42)
                .accessibilityHidden(true)

                VStack(alignment: .leading, spacing: 4) {
                    Text(profile.name)
                        .font(.headline)
                        .lineLimit(2)
                        .multilineTextAlignment(.leading)
                    Text("Plex Home profile")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    if isCurrent {
                        Label("Current", systemImage: "checkmark.circle.fill")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(.primary)
                    } else if profile.isProtected {
                        Label("PIN required", systemImage: "lock.fill")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
                Spacer(minLength: 0)
            }
            .frame(maxWidth: .infinity, minHeight: 72, alignment: .leading)
            .padding(12)
            .background {
                RoundedRectangle(cornerRadius: 16)
                    .fill(isSelected ? Color.accentColor.opacity(0.12) : Color.secondary.opacity(0.06))
            }
            .overlay {
                RoundedRectangle(cornerRadius: 16)
                    .strokeBorder(isSelected ? Color.accentColor : Color.secondary.opacity(contrast == .increased ? 0.7 : 0.22),
                                  lineWidth: isSelected ? 2 : 1)
            }
            .contentShape(.rect(cornerRadius: 16))
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(isSelected ? .isSelected : [])
        .accessibilityHint(isCurrent ? "This is your active profile." : "Select this profile, then choose Use Profile.")
    }
}

private struct MacPlexProfilePINEntry: View {
    let name: String
    @Binding var pin: String
    let isBusy: Bool
    let submit: () -> Void
    @FocusState private var pinIsFocused: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Label("PIN for \(name)", systemImage: "lock.fill")
                .font(.headline)
            SecureField("Plex profile PIN", text: $pin)
                .textContentType(.password)
                .textFieldStyle(.roundedBorder)
                .focused($pinIsFocused)
                .onSubmit(submit)
                .disabled(isBusy)
                .frame(maxWidth: 230)
            Text("Enter this profile’s Plex Home PIN.")
                .font(.caption)
                .foregroundStyle(.secondary)
        }
        .onAppear { pinIsFocused = true }
        .onChange(of: isBusy) { _, busy in
            if !busy { pinIsFocused = true }
        }
    }
}

private struct MacPlexProfileEmptyState: View {
    let isLoading: Bool

    var body: some View {
        VStack(spacing: 10) {
            if isLoading {
                ProgressView("Loading Plex profiles…")
            } else {
                Image(systemName: "person.crop.circle.badge.questionmark")
                    .font(.system(size: 30))
                    .foregroundStyle(.secondary)
                    .accessibilityHidden(true)
                Text("No profiles loaded").font(.headline)
                Text("Choose Reload to try again.").foregroundStyle(.secondary)
            }
        }
    }
}

private struct MacPlexProfileFeedback: View {
    let switchFailed: Bool
    let errorMessage: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            if switchFailed {
                Label("Couldn’t switch profiles", systemImage: "exclamationmark.triangle.fill")
                    .font(.callout.weight(.semibold))
                if let errorMessage, !errorMessage.isEmpty {
                    Text(errorMessage)
                } else {
                    Text("Plex could not finish switching profiles. Your profile remains locked.")
                }
            } else if let errorMessage, !errorMessage.isEmpty {
                Label("Profiles unavailable", systemImage: "exclamationmark.triangle.fill")
                    .font(.callout.weight(.semibold))
                Text(errorMessage)
            }
        }
        .font(.callout)
        .foregroundStyle(.primary)
        .fixedSize(horizontal: false, vertical: true)
        .accessibilityElement(children: .combine)
    }
}

private struct MacPlexProfileActions: View {
    let isBusy: Bool
    let isSwitching: Bool
    let canSwitch: Bool
    let cancel: () -> Void
    let reload: () -> Void
    let submit: () -> Void

    var body: some View {
        GlassEffectContainer(spacing: 12) {
            HStack(spacing: 12) {
                Button("Cancel", role: .cancel, action: cancel)
                    .buttonStyle(.glass)
                    .keyboardShortcut(.cancelAction)
                Button("Reload", systemImage: "arrow.clockwise", action: reload)
                    .buttonStyle(.glass)
                    .disabled(isBusy)
                Spacer(minLength: 0)
                if isBusy {
                    ProgressView()
                        .controlSize(.small)
                        .accessibilityLabel(isSwitching ? "Switching profile" : "Loading profiles")
                }
                Button(isSwitching ? "Switching…" : "Use Profile", action: submit)
                    .buttonStyle(.glassProminent)
                    .keyboardShortcut(.defaultAction)
                    .disabled(!canSwitch)
            }
        }
        .controlSize(.large)
    }
}

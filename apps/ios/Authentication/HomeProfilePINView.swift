import SwiftUI
import DesignSystem
import PlexKit

/// Holds a Home PIN only for the current entry attempt; never persists or logs it.
@MainActor
struct HomeProfilePINView: View {
    let model: AppModel
    let member: PlexHomeMember
    let contextID: UUID
    @State private var pin = ""
    @State private var hasAttemptedUnlock = false
    @State private var attemptID: UUID?
    @State private var unlockTask: Task<Void, Never>?
    @FocusState private var isPINFocused: Bool
    @Environment(\.dismiss) private var dismiss
    @Environment(\.scenePhase) private var scenePhase

    private var isPending: Bool { attemptID != nil || model.isUnlockingProfile }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    VStack(alignment: .leading, spacing: 12) {
                        Label("Plex Home", systemImage: "lock.shield")
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(Prism.actionTint)
                        Text(member.title)
                            .privacySensitive()
                            .font(.system(.title, design: .rounded, weight: .bold))
                            .fixedSize(horizontal: false, vertical: true)
                        Text("Enter the four-digit PIN for this profile.")
                            .foregroundStyle(Prism.secondaryText)
                    }
                    .padding(.vertical, 8)
                    .listRowBackground(Color.clear)
                }
                Section {
                    SecureField("Four-digit PIN", text: $pin)
                        .keyboardType(.numberPad)
                        .textContentType(nil)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .submitLabel(.continue)
                        .focused($isPINFocused)
                        .privacySensitive()
                        .frame(minHeight: 44)
                        .disabled(isPending)
                        .accessibilityLabel("Plex Home PIN")
                        .accessibilityHint("Four digits, zero through nine.")
                        .accessibilityIdentifier("home.profile.pin")
                        .onSubmit(unlock)
                    if !pin.isEmpty && !HomePINValidation.accepts(pin) {
                        Text("Use exactly four digits, from 0 to 9.")
                            .font(.footnote)
                            .foregroundStyle(Prism.secondaryText)
                    }
                } footer: {
                    Text("Your PIN is used for this unlock and is not saved. An internet connection is needed to unlock your profile.")
                }
                if hasAttemptedUnlock, let error = model.profileError {
                    Section { HomeProfileError(message: error) }
                }
                Section {
                    if isPending {
                        ProgressView("Unlocking your profile…")
                            .frame(minHeight: 44)
                        Button("Cancel unlock", role: .cancel, action: cancelAttempt)
                            .frame(minHeight: 44)
                    } else {
                        Button(action: unlock) {
                            Label("Unlock profile", systemImage: "lock.open")
                                .font(.body.weight(.semibold))
                                .frame(maxWidth: .infinity, minHeight: 44)
                        }
                        .buttonStyle(.glassProminent)
                        .disabled(!HomePINValidation.accepts(pin))
                        .accessibilityIdentifier("home.profile.unlock")
                    }
                }
            }
            .formStyle(.grouped)
            .scrollContentBackground(.hidden)
            .scrollDismissesKeyboard(.interactively)
            .background { PrismBackground() }
            .navigationTitle("Unlock profile")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Back", action: back)
                        .accessibilityIdentifier("home.profile.back")
                }
            }
        }
        .tint(Prism.actionTint)
        .interactiveDismissDisabled(isPending)
        .onAppear { isPINFocused = true }
        .onChange(of: scenePhase) { _, phase in
            if phase != .active { cancelAttempt() }
        }
        .onChange(of: model.libraryPresentationID) { _, current in
            if current != contextID {
                cancelAttempt()
                dismiss()
            }
        }
        .onChange(of: model.requiresProfileSelection) { _, isRequired in
            if !isRequired {
                clearPIN()
                dismiss()
            }
        }
        .onDisappear { cancelAttempt() }
    }

    private func unlock() {
        guard !isPending, HomePINValidation.accepts(pin), contextID == model.libraryPresentationID,
              model.requiresProfileSelection else { return }
        let submittedPIN = pin
        clearPIN()
        hasAttemptedUnlock = true
        let attempt = UUID()
        attemptID = attempt
        unlockTask = Task {
            guard !Task.isCancelled, attemptID == attempt, contextID == model.libraryPresentationID,
                  model.requiresProfileSelection else { return }
            await model.unlockHomeProfile(member, pin: submittedPIN)
            guard attemptID == attempt else { return }
            attemptID = nil
            unlockTask = nil
            if contextID == model.libraryPresentationID && model.requiresProfileSelection && scenePhase == .active {
                isPINFocused = true
            }
        }
    }

    private func clearPIN() {
        pin = ""
        isPINFocused = false
    }

    private func cancelAttempt() {
        clearPIN()
        unlockTask?.cancel()
        unlockTask = nil
        attemptID = nil
        if contextID == model.libraryPresentationID && model.requiresProfileSelection && model.isUnlockingProfile {
            model.cancelProfileUnlock()
        }
    }

    private func back() {
        cancelAttempt()
        dismiss()
    }
}

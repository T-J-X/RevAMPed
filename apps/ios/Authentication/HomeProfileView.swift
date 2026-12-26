import SwiftUI
import DesignSystem
import PlexKit

/// The profile gate's interface. AppModel remains the authority for account access.
@MainActor
struct HomeProfileView: View {
    let model: AppModel
    @State private var protectedMember: PlexHomeMember?
    @State private var reloadID = UUID()
    @State private var selectionID: UUID?
    @State private var selectionTask: Task<Void, Never>?
    @Environment(\.scenePhase) private var scenePhase

    private var isSelecting: Bool { selectionID != nil || model.isUnlockingProfile }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    HomeProfileIntroduction()
                        .listRowBackground(Color.clear)
                }
                if let error = model.profileError {
                    Section {
                        HomeProfileError(message: error)
                    }
                }
                Section {
                    if model.isLoadingProfiles {
                        ProgressView("Finding your Plex Home…")
                            .frame(minHeight: 44)
                    } else if model.homeMembers.isEmpty {
                        ContentUnavailableView(
                            "No profiles loaded",
                            systemImage: "person.2",
                            description: Text("Connect to the internet, then try loading your Plex Home again.")
                        )
                    } else {
                        ForEach(model.homeMembers) { member in
                            HomeProfileRow(member: member) { select(member) }
                                .disabled(isSelecting)
                        }
                    }
                } header: {
                    Text("Your profiles")
                } footer: {
                    Text("Choose the profile you use for music. Protected profiles need their own Plex Home PIN.")
                }
                if isSelecting && protectedMember == nil {
                    Section {
                        ProgressView("Opening your profile…")
                        Button("Cancel selection", role: .cancel, action: cancelSelection)
                            .frame(minHeight: 44)
                    }
                }
                Section {
                    Button("Reload profiles", systemImage: "arrow.clockwise") {
                        reloadID = UUID()
                    }
                    .frame(minHeight: 44)
                    .disabled(model.isLoadingProfiles || isSelecting)
                    .accessibilityIdentifier("home.profiles.reload")
                    Button("Sign out of Plex", role: .destructive, action: signOut)
                        .frame(minHeight: 44)
                        .accessibilityIdentifier("home.profiles.signout")
                }
            }
            .formStyle(.grouped)
            .scrollContentBackground(.hidden)
            .frame(maxWidth: 680)
            .frame(maxWidth: .infinity)
            .background { PrismBackground() }
            .navigationTitle("Plex Home")
            .navigationBarTitleDisplayMode(.inline)
        }
        .tint(Prism.azure)
        .accessibilityIdentifier("home.profiles")
        .sheet(item: $protectedMember) { member in
            HomeProfilePINView(model: model, member: member)
        }
        .task(id: reloadID) {
            guard model.requiresProfileSelection, !model.isLoadingProfiles else { return }
            await model.reloadHomeMembers()
        }
        .onChange(of: scenePhase) { _, phase in
            if phase != .active { cancelSelection() }
        }
        .onDisappear { cancelSelection() }
    }

    private func select(_ member: PlexHomeMember) {
        guard !isSelecting, !model.isLoadingProfiles else { return }
        if member.isProtected {
            protectedMember = member
        } else {
            let attempt = UUID()
            selectionID = attempt
            selectionTask = Task {
                guard !Task.isCancelled, selectionID == attempt, model.requiresProfileSelection else { return }
                await model.unlockHomeProfile(member, pin: nil)
                guard selectionID == attempt else { return }
                selectionID = nil
                selectionTask = nil
            }
        }
    }

    private func cancelSelection() {
        selectionTask?.cancel()
        selectionTask = nil
        selectionID = nil
        if model.requiresProfileSelection && model.isUnlockingProfile { model.cancelProfileUnlock() }
    }

    private func signOut() {
        cancelSelection()
        protectedMember = nil
        model.signOut()
    }
}

private struct HomeProfileIntroduction: View {
    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Image(systemName: "person.crop.circle.badge.checkmark")
                .font(.system(.largeTitle, weight: .medium))
                .foregroundStyle(Prism.azure)
                .accessibilityHidden(true)
            Text("Make yourself at home.")
                .font(.system(.largeTitle, design: .rounded, weight: .bold))
                .fixedSize(horizontal: false, vertical: true)
            Text("Your profile. Your music.")
                .font(.title3)
                .foregroundStyle(Prism.secondaryText)
        }
        .padding(.vertical, 12)
        .accessibilityElement(children: .combine)
    }
}

private struct HomeProfileRow: View {
    let member: PlexHomeMember
    let select: () -> Void
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    var body: some View {
        let layout = dynamicTypeSize.isAccessibilitySize
            ? AnyLayout(VStackLayout(alignment: .leading, spacing: 12))
            : AnyLayout(HStackLayout(alignment: .center, spacing: 14))
        layout {
            VStack(alignment: .leading, spacing: 6) {
                Text(member.title)
                    .font(.headline)
                    .foregroundStyle(.primary)
                    .fixedSize(horizontal: false, vertical: true)
                if member.isProtected {
                    Label("PIN protected", systemImage: "lock.fill")
                        .font(.subheadline)
                        .foregroundStyle(Prism.secondaryText)
                }
                if member.isAdministrator == true {
                    Text("Home administrator")
                        .font(.caption)
                        .foregroundStyle(Prism.secondaryText)
                } else if member.isRestricted == true {
                    Text("Restricted profile")
                        .font(.caption)
                        .foregroundStyle(Prism.secondaryText)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            Button(action: select) {
                Text(member.isProtected ? "Unlock" : "Select")
                    .font(.body.weight(.semibold))
                    .frame(minWidth: 44, minHeight: 44)
            }
            .buttonStyle(.borderless)
            .accessibilityLabel(member.isProtected ? "Unlock \(member.title)" : "Select \(member.title)")
        }
        .padding(.vertical, 6)
    }
}

struct HomeProfileError: View {
    let message: String

    var body: some View {
        Label(message, systemImage: "exclamationmark.circle")
            .font(.subheadline)
            .foregroundStyle(.primary)
            .fixedSize(horizontal: false, vertical: true)
            .accessibilityElement(children: .combine)
            .accessibilityIdentifier("home.profile.error")
    }
}

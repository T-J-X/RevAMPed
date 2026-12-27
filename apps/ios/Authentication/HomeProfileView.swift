import SwiftUI
import DesignSystem
import PlexKit

/// Only mounted inside Connected Services. Leaving Settings never unlocks a profile.
@MainActor
struct HomeProfileView: View {
    let model: AppModel
    let contextID: UUID
    @State private var protectedMember: PlexHomeMember?
    @State private var selectionID: UUID?
    @State private var selectionTask: Task<Void, Never>?
    @Environment(\.scenePhase) private var scenePhase

    private var isSelecting: Bool { selectionID != nil || model.isUnlockingProfile }

    var body: some View {
        Section {
            if let error = model.profileError {
                HomeProfileError(message: error)
            }
            if model.isLoadingProfiles {
                ProgressView("Loading profiles…")
                    .frame(minHeight: 44)
            } else if model.homeMembers.isEmpty && model.profileError == nil {
                Text("No profiles loaded. Check your connection and reload Plex Home.")
                    .foregroundStyle(Prism.secondaryText)
            } else {
                ForEach(model.homeMembers) { member in
                    HomeProfileRow(member: member) { select(member) }
                        .disabled(isSelecting)
                }
            }
            if isSelecting && protectedMember == nil {
                Button("Cancel selection", role: .cancel, action: cancelSelection)
                    .frame(minHeight: 44)
            }
            Button("Reload profiles", systemImage: "arrow.clockwise") {
                // Initial discovery belongs to AppModel. Never retry a failed unlock on appearance.
                Task {
                    guard contextID == model.libraryPresentationID, model.requiresProfileSelection else { return }
                    await model.reloadHomeMembers()
                }
            }
            .frame(minHeight: 44)
            .disabled(model.isLoadingProfiles || isSelecting)
            .accessibilityIdentifier("home.profiles.reload")
        } header: {
            Text("Plex Home")
                .accessibilityIdentifier("home.profiles")
        } footer: {
            Text("Protected profiles use their own four-digit PIN. You can close Settings and come back later.")
        }
        .sheet(item: $protectedMember) { member in
            HomeProfilePINView(model: model, member: member, contextID: contextID)
        }
        .onChange(of: scenePhase) { _, phase in
            if phase != .active { cancelSelection() }
        }
        .onDisappear { cancelSelection() }
    }

    private func select(_ member: PlexHomeMember) {
        guard !isSelecting, !model.isLoadingProfiles, contextID == model.libraryPresentationID,
              model.requiresProfileSelection, model.homeMembers.contains(where: { $0.id == member.id }) else { return }
        if member.isProtected {
            protectedMember = member
        } else {
            let attempt = UUID()
            selectionID = attempt
            selectionTask = Task {
                guard !Task.isCancelled, selectionID == attempt, contextID == model.libraryPresentationID,
                      model.requiresProfileSelection else { return }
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
        if contextID == model.libraryPresentationID && model.requiresProfileSelection && model.isUnlockingProfile {
            model.cancelProfileUnlock()
        }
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
                    .privacySensitive()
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

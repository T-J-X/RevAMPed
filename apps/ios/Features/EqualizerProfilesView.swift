import SwiftUI
import PlaybackKit
import DesignSystem

/// Output and preset IDs can both repeat after the listener changes the sound.
struct EqualizerProfileContext: Hashable {
    let outputGeneration: UUID
    let selectionGeneration: UUID

    @MainActor
    init(_ profiles: EqualizerProfiles) {
        outputGeneration = profiles.outputGeneration
        selectionGeneration = profiles.selectionGeneration
    }
}

/// Saving also depends on the exact draft displayed when the action was offered.
private struct EqualizerSaveRequest {
    let context: EqualizerProfileContext
    let output: EqualizerOutputIdentity
    let settings: EqualizerSettings

    @MainActor
    init(_ profiles: EqualizerProfiles) {
        context = EqualizerProfileContext(profiles)
        output = profiles.output
        settings = profiles.settings
    }

    @MainActor
    func validationError(in profiles: EqualizerProfiles) -> String? {
        guard context.outputGeneration == profiles.outputGeneration else {
            return EqualizerProfileError.outputChanged.localizedDescription
        }
        guard context.selectionGeneration == profiles.selectionGeneration, settings == profiles.settings else {
            return "The equalizer settings changed. Review the current sound before saving."
        }
        return nil
    }
}

@MainActor
struct EqualizerProfilesView: View {
    let model: AppModel
    @Environment(\.dismiss) private var dismiss
    @State private var nameRequest: EqualizerNameRequest?
    @State private var deletingPreset: EqualizerPreset?
    @State private var confirmsDeletion = false
    @State private var operation: String?
    @State private var operationError: String?
    @State private var successMessage: String?

    private var profiles: EqualizerProfiles { model.playback.equalizerProfiles }
    private var isBusy: Bool { operation != nil || profiles.isSaving }

    var body: some View {
        let request = EqualizerSaveRequest(profiles)
        NavigationStack {
            Form {
                EqualizerProfileFeedback(profiles: profiles, operation: operation,
                                         error: operationError, success: successMessage)
                EqualizerCurrentSelection(profiles: profiles, isBusy: isBusy,
                                          saveNew: { nameRequest = .saveNew(request) },
                                          update: { updateSelectedPreset(request) },
                                          clearFeedback: clearFeedback)
                Section {
                    ForEach(profiles.presets) { preset in
                        EqualizerPresetRow(
                            preset: preset,
                            isSelected: preset.id == profiles.selectedPresetID,
                            isModified: preset.id == profiles.selectedPresetID && profiles.hasUnsavedChanges,
                            select: {
                                guard request.context == EqualizerProfileContext(profiles) else { return }
                                clearFeedback()
                                profiles.selectPreset(id: preset.id)
                            },
                            rename: { nameRequest = .rename(preset) },
                            duplicate: { nameRequest = .duplicate(preset) },
                            delete: { deletingPreset = preset; confirmsDeletion = true }
                        )
                    }
                } header: {
                    Text("Presets")
                } footer: {
                    Text("Selecting a preset applies it for this session. Save a default or an output assignment to use it automatically next time.")
                }
                .disabled(isBusy || !profiles.isLoaded)
                EqualizerOutputProfileSection(
                    output: request.output,
                    canSave: profiles.isLoaded && !isBusy,
                    saveDefault: { saveDefault(request) },
                    saveOutput: { saveOutput(request, useCategory: false) },
                    saveCategory: { saveOutput(request, useCategory: true) }
                )
                .id(request.context)
                Section {
                    if profiles.assignments.isEmpty {
                        Text("No output assignments saved.").foregroundStyle(.secondary)
                    }
                    ForEach(profiles.assignments) { assignment in
                        EqualizerSavedAssignmentRow(
                            assignment: assignment,
                            preset: profiles.presets.first { $0.id == assignment.presetID },
                            remove: { removeAssignment(assignment) }
                        )
                    }
                } header: {
                    Text("Saved output assignments")
                } footer: {
                    Text("Without a session override, this output’s assignment takes priority, followed by its output type and then your global default.")
                }
                .disabled(isBusy || !profiles.isLoaded)
            }
            .scrollContentBackground(.hidden)
            .background { PrismBackground() }
            .navigationTitle("Presets & outputs")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { dismiss() }.disabled(isBusy)
                }
            }
            .sheet(item: $nameRequest) { request in
                EqualizerPresetNameSheet(profiles: profiles, request: request) { message in
                    operationError = nil
                    successMessage = message
                }
            }
            .confirmationDialog("Delete this preset?", isPresented: $confirmsDeletion,
                                titleVisibility: .visible, presenting: deletingPreset) { preset in
                Button("Delete preset", role: .destructive) {
                    perform("Deleting preset…", success: "\(preset.name) deleted.") {
                        try await profiles.deletePreset(id: preset.id)
                    }
                }
                Button("Cancel", role: .cancel) {}
            } message: { preset in
                Text("\(preset.name) will be removed. Existing output assignments and your default keep their saved sound settings.")
            }
        }
        .interactiveDismissDisabled(isBusy)
        .environment(\.prismPalette, model.ambientPalette)
    }

    private func clearFeedback() {
        operationError = nil
        successMessage = nil
    }

    private func updateSelectedPreset(_ request: EqualizerSaveRequest) {
        perform("Updating preset…", success: "Preset updated.", request: request) {
            try await profiles.saveChangesToSelectedPreset()
        }
    }

    private func saveDefault(_ request: EqualizerSaveRequest) {
        perform("Saving global default…", success: "Global default saved.", request: request) {
            try await profiles.useCurrentAsDefault()
        }
    }

    private func saveOutput(_ request: EqualizerSaveRequest, useCategory: Bool) {
        let output = request.output
        let name = useCategory ? output.categoryName ?? output.displayName : output.displayName
        perform("Saving output assignment…", success: "Settings saved for \(name).", request: request) {
            try await profiles.assignCurrentToOutput(useCategory: useCategory,
                                                     expectedOutputGeneration: request.context.outputGeneration)
        }
    }

    private func removeAssignment(_ assignment: EqualizerOutputAssignment) {
        perform("Removing output assignment…", success: "Assignment removed for \(assignment.outputName).") {
            try await profiles.removeOutputAssignment(id: assignment.id)
        }
    }

    private func perform(_ label: String, success: String, request: EqualizerSaveRequest? = nil,
                         action: @escaping @MainActor () async throws -> Void) {
        guard !isBusy, profiles.isLoaded else { return }
        clearFeedback()
        operation = label
        Task {
            defer { operation = nil }
            if let message = request?.validationError(in: profiles) {
                operationError = message
                return
            }
            do {
                try await action()
                successMessage = success
            } catch {
                operationError = equalizerProfileMessage(error)
            }
        }
    }
}

@MainActor
private struct EqualizerProfileFeedback: View {
    let profiles: EqualizerProfiles
    let operation: String?
    let error: String?
    let success: String?

    var body: some View {
        if operation != nil || profiles.isSaving || !profiles.isLoaded || error != nil || profiles.persistenceError != nil || success != nil {
            Section {
                if let operation {
                    ProgressView(operation)
                } else if profiles.isSaving {
                    ProgressView(profiles.isLoaded ? "Saving equalizer settings…" : "Opening saved equalizer settings…")
                } else if !profiles.isLoaded {
                    Text("Saved equalizer settings are not ready. If loading failed, restart the app to try again.")
                        .foregroundStyle(.secondary)
                }
                if let message = error ?? profiles.persistenceError {
                    Label(message, systemImage: "exclamationmark.triangle")
                        .foregroundStyle(.primary)
                        .fixedSize(horizontal: false, vertical: true)
                        .accessibilityIdentifier("equalizer.profiles.error")
                } else if let success {
                    Label(success, systemImage: "checkmark.circle")
                        .fixedSize(horizontal: false, vertical: true)
                        .accessibilityIdentifier("equalizer.profiles.success")
                }
            }
        }
    }
}

@MainActor
private struct EqualizerCurrentSelection: View {
    let profiles: EqualizerProfiles
    let isBusy: Bool
    let saveNew: () -> Void
    let update: () -> Void
    let clearFeedback: () -> Void

    var body: some View {
        let context = EqualizerProfileContext(profiles)
        Section {
            VStack(alignment: .leading, spacing: 6) {
                Text(profiles.selectedPresetName ?? "Custom settings").font(.headline)
                Text(profiles.effectiveSource).foregroundStyle(.secondary)
                Text(profiles.settings.enabled ? "Equalizer enabled" : "Equalizer bypassed")
                    .font(.subheadline).foregroundStyle(.secondary)
                if profiles.hasUnsavedChanges {
                    Label("Unsaved changes", systemImage: "pencil.circle")
                        .font(.subheadline)
                }
            }
            .accessibilityElement(children: .combine)
            Button("Save current settings as a new preset", systemImage: "plus") { saveNew() }
                .accessibilityIdentifier("equalizer.preset.saveNew")
            if let preset = profiles.presets.first(where: { $0.id == profiles.selectedPresetID }), !preset.isFactory {
                Button("Update \(preset.name)", systemImage: "square.and.arrow.down") { update() }
                    .disabled(!profiles.hasUnsavedChanges)
                    .accessibilityIdentifier("equalizer.preset.update")
                Text("Updating this preset also updates your default and output assignments that use it.")
                    .font(.footnote).foregroundStyle(.secondary)
            }
            if profiles.hasUnsavedChanges {
                Button("Revert unsaved changes", systemImage: "arrow.uturn.backward") {
                    guard context == EqualizerProfileContext(profiles) else { return }
                    clearFeedback()
                    profiles.revertChanges()
                }
            }
            if profiles.hasSessionOverride {
                VStack(alignment: .leading, spacing: 8) {
                    Text("Your session override takes priority over saved output assignments and the global default.")
                        .font(.footnote).foregroundStyle(.secondary)
                    Button("Clear session override", systemImage: "arrow.counterclockwise") {
                        guard context == EqualizerProfileContext(profiles) else { return }
                        clearFeedback()
                        profiles.clearSessionOverride()
                    }
                    .accessibilityIdentifier("equalizer.override.clear")
                }
            }
        } header: {
            Text("Current sound")
        }
        .disabled(isBusy || !profiles.isLoaded)
    }
}

@MainActor
private struct EqualizerPresetRow: View {
    let preset: EqualizerPreset
    let isSelected: Bool
    let isModified: Bool
    let select: () -> Void
    let rename: () -> Void
    let duplicate: () -> Void
    let delete: () -> Void

    var body: some View {
        HStack(alignment: .center, spacing: 12) {
            Button(action: select) {
                HStack(alignment: .center, spacing: 12) {
                    Image(systemName: isSelected ? "checkmark.circle.fill" : "circle")
                        .foregroundStyle(.tint)
                        .accessibilityHidden(true)
                    VStack(alignment: .leading, spacing: 4) {
                        Text(preset.name).foregroundStyle(.primary)
                            .fixedSize(horizontal: false, vertical: true)
                        Text(isModified ? "Modified · unsaved" : preset.isFactory ? "Built-in preset" : "Custom preset")
                            .font(.caption).foregroundStyle(.secondary)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
                .frame(minHeight: 44)
                .contentShape(.rect)
            }
            .buttonStyle(.plain)
            .accessibilityLabel(preset.name)
            .accessibilityValue(isSelected ? isModified ? "Selected, unsaved changes" : "Selected" : "Not selected")
            .accessibilityHint("Applies this preset for the current session")
            Menu {
                Button("Duplicate", systemImage: "plus.square.on.square") { duplicate() }
                if !preset.isFactory {
                    Button("Rename", systemImage: "pencil") { rename() }
                    Button("Delete", systemImage: "trash", role: .destructive) { delete() }
                }
            } label: {
                Image(systemName: "ellipsis")
                    .frame(width: 44, height: 44)
                    .contentShape(.rect)
            }
            .accessibilityLabel("Actions for \(preset.name)")
        }
    }
}

@MainActor
private struct EqualizerOutputProfileSection: View {
    let output: EqualizerOutputIdentity
    let canSave: Bool
    let saveDefault: () -> Void
    let saveOutput: () -> Void
    let saveCategory: () -> Void

    var body: some View {
        Section {
            VStack(alignment: .leading, spacing: 6) {
                Text(output.displayName).font(.headline)
                Text(output.scopeDescription)
                    .font(.subheadline).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .accessibilityElement(children: .combine)
            if output.scope != .systemDefault {
                Button { saveOutput() } label: {
                    Label(output.scope == .category
                          ? "Save current settings for this output type"
                          : "Save current settings for this output", systemImage: "speaker.wave.2")
                        .fixedSize(horizontal: false, vertical: true)
                }
                .accessibilityIdentifier("equalizer.output.assign")
                if output.scope == .systemIdentifier,
                   output.categoryID != nil, let categoryName = output.categoryName {
                    Button { saveCategory() } label: {
                        Label("Save for output type: \(categoryName)", systemImage: "speaker.wave.2.bubble")
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    Text("This broader assignment applies when an output of this type has no assignment of its own.")
                        .font(.footnote).foregroundStyle(.secondary)
                }
                Text("Saving an output assignment clears the session override and applies the matching saved profile.")
                    .font(.footnote).foregroundStyle(.secondary)
            }
            Button("Use current settings as global default", systemImage: "globe") { saveDefault() }
                .accessibilityIdentifier("equalizer.default.save")
            Text("The global default is used when no session override or matching output assignment is active.")
                .font(.footnote).foregroundStyle(.secondary)
        } header: {
            Text("Current output & default")
        }
        .disabled(!canSave)
    }
}

@MainActor
private struct EqualizerSavedAssignmentRow: View {
    let assignment: EqualizerOutputAssignment
    let preset: EqualizerPreset?
    let remove: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(assignment.outputName).font(.headline)
                .fixedSize(horizontal: false, vertical: true)
            Text(assignment.scope == .category ? "All outputs of this type" : "This system-identified output")
                .font(.subheadline).foregroundStyle(.secondary)
            if let preset {
                Text(assignment.settings == preset.settings ? preset.name : "\(preset.name) · modified settings")
                    .font(.subheadline).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            } else {
                Text("Saved custom settings").font(.subheadline).foregroundStyle(.secondary)
            }
            Button("Remove assignment", systemImage: "minus.circle", role: .destructive) { remove() }
                .accessibilityLabel("Remove assignment for \(assignment.outputName)")
        }
    }
}

private enum EqualizerNameRequest: Identifiable {
    case saveNew(EqualizerSaveRequest)
    case rename(EqualizerPreset)
    case duplicate(EqualizerPreset)

    var id: String {
        switch self {
        case .saveNew: "save-new"
        case .rename(let preset): "rename-\(preset.id)"
        case .duplicate(let preset): "duplicate-\(preset.id)"
        }
    }
    var title: String {
        switch self {
        case .saveNew: "Save preset"
        case .rename: "Rename preset"
        case .duplicate: "Duplicate preset"
        }
    }
    var initialName: String {
        switch self {
        case .saveNew: ""
        case .rename(let preset): preset.name
        case .duplicate(let preset): "\(preset.name) copy"
        }
    }
}

@MainActor
private struct EqualizerPresetNameSheet: View {
    let profiles: EqualizerProfiles
    let request: EqualizerNameRequest
    let onSaved: (String) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var name = ""
    @State private var isSaving = false
    @State private var error: String?
    @FocusState private var isNameFocused: Bool

    private var trimmedName: String { name.trimmingCharacters(in: .whitespacesAndNewlines) }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    TextField("Preset name", text: $name, axis: .vertical)
                        .lineLimit(1...3)
                        .textInputAutocapitalization(.words)
                        .autocorrectionDisabled()
                        .focused($isNameFocused)
                        .submitLabel(.done)
                        .onSubmit { save() }
                        .disabled(isSaving)
                        .accessibilityIdentifier("equalizer.preset.name")
                } footer: {
                    Text("Use a unique name with 1–80 characters.")
                }
                if case .saveNew = request {
                    Text("Saves the current band gains, preamp, headroom and bypass setting.")
                        .font(.footnote).foregroundStyle(.secondary)
                } else if case .duplicate = request {
                    Text("Copies the saved preset. Unsaved edits to the current sound are not included.")
                        .font(.footnote).foregroundStyle(.secondary)
                }
                if isSaving { ProgressView("Saving preset…") }
                if let error {
                    Label(error, systemImage: "exclamationmark.triangle")
                        .fixedSize(horizontal: false, vertical: true)
                        .accessibilityIdentifier("equalizer.preset.nameError")
                }
            }
            .scrollContentBackground(.hidden)
            .background { PrismBackground() }
            .navigationTitle(request.title)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }.disabled(isSaving)
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Save") { save() }
                        .disabled(isSaving || profiles.isSaving || !profiles.isLoaded || trimmedName.isEmpty || trimmedName.count > 80)
                        .accessibilityIdentifier("equalizer.preset.commit")
                }
            }
            .onAppear {
                name = request.initialName
                isNameFocused = true
            }
        }
        .interactiveDismissDisabled(isSaving)
    }

    private func save() {
        guard !isSaving, !profiles.isSaving, profiles.isLoaded,
              !trimmedName.isEmpty, trimmedName.count <= 80 else { return }
        let submittedName = trimmedName
        isSaving = true
        error = nil
        Task {
            defer { isSaving = false }
            do {
                switch request {
                case .saveNew(let request):
                    if let message = request.validationError(in: profiles) {
                        error = "\(message) Cancel and reopen Save Preset to use the new settings."
                        return
                    }
                    try await profiles.savePreset(named: submittedName)
                case .rename(let preset):
                    try await profiles.renamePreset(id: preset.id, to: submittedName)
                case .duplicate(let preset):
                    try await profiles.duplicatePreset(id: preset.id, named: submittedName)
                }
                onSaved("\(submittedName) saved.")
                dismiss()
            } catch {
                self.error = equalizerProfileMessage(error)
            }
        }
    }
}

private func equalizerProfileMessage(_ error: any Error) -> String {
    if let profileError = error as? EqualizerProfileError { return profileError.localizedDescription }
    return "Equalizer changes could not be saved. Try again."
}

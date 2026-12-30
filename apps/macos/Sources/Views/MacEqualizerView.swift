import DesignSystem
import PlaybackKit
import SwiftUI

/// A window over the application's existing playback authority; it owns no audio engine.
struct MacEqualizerView: View {
    let model: MacAppModel
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @Environment(\.colorSchemeContrast) private var contrast
    @SceneStorage("mac.equalizer.basic") private var showsBasic = false
    @State private var namingAction: MacEQNamingAction?
    @State private var presetToDelete: MacEQDeletion?

    private var canEdit: Bool { model.isEqualizerReady && !model.equalizerProfiles.isSaving }

    var body: some View {
        let context = MacEQEditContext(model)
        MacReactiveEqualizerHost(model: model) {
            let request = MacEQSaveRequest(context: context, draft: model.transport.equalizerSettings)
            let systemBypass = model.transport.systemAudioProcessingReason != nil
            VStack(alignment: .leading, spacing: 14) {
                MacEQHeading(model: model, context: context, showsBasic: $showsBasic)
                MacEQProcessingStatus(transport: model.transport)
                MacEQPreferenceFeedback(model: model)
                presetBar(request)
                MacEQResponseView(settings: request.draft, observedRate: context.sampleRate, systemBypass: systemBypass)
                    .id(MacEQCurveScope(context: context, enabled: request.draft.enabled, systemBypass: systemBypass,
                                        canEdit: canEdit, libraryAvailable: model.canUseSelectedLibrary))
                VStack(alignment: .leading, spacing: 14) {
                    if showsBasic {
                        MacEQZones(model: model, context: context)
                    } else {
                        MacEQBands(model: model, context: context)
                    }
                    Divider()
                    MacEQGainControls(model: model, context: context)
                }
                .id(context)
                MacEQProfileControls(model: model, request: request)
            }
            .disabled(!canEdit)
        }
        .id(model.libraryPresentationID)
        .background {
            ZStack {
                // Retain the AppKit chrome owner when accessibility settings change.
                MacEqualizerWindowAppearance()
                if reduceTransparency || contrast == .increased {
                    Color(nsColor: .windowBackgroundColor)
                }
            }
            .ignoresSafeArea()
            .allowsHitTesting(false)
        }
        .containerBackground(.clear, for: .window)
        .frame(minWidth: 560, minHeight: 620)
        .navigationTitle("Equalizer")
        .sheet(item: $namingAction) { action in
            MacEQPresetNameSheet(action: action, canEdit: canEdit) { name in
                guard action.request.isCurrent(in: model) else {
                    return "The equalizer changed. Close this sheet and review the current settings before saving."
                }
                switch action.kind {
                case .save:
                    guard await model.saveEqualizerPreset(name: name) != nil else { return model.equalizerPreferenceError ?? "The preset could not be saved." }
                case .rename(let id):
                    guard await model.renameEqualizerPreset(id: id, name: name) else {
                        return model.equalizerPreferenceError ?? "The preset could not be renamed."
                    }
                case .duplicate(let id):
                    guard await model.duplicateEqualizerPreset(id: id, name: name) != nil else { return model.equalizerPreferenceError ?? "The preset could not be duplicated." }
                }
                if namingAction?.id == action.id { namingAction = nil }
                return nil
            }
        }
        .confirmationDialog("Delete this preset?", isPresented: Binding(
            get: { presetToDelete != nil }, set: { if !$0 { presetToDelete = nil } }
        ), titleVisibility: .visible, presenting: presetToDelete) { action in
            if !action.preset.isFactory {
                Button("Delete \(action.preset.name)", role: .destructive) {
                    Task {
                        guard action.context.isCurrent(in: model), model.equalizerPresets.contains(action.preset) else { return }
                        await model.removeEqualizerPreset(id: action.preset.id)
                    }
                }
                .disabled(!canEdit || !action.context.isCurrent(in: model))
            }
        } message: { _ in
            Text("The current equalizer settings will stay in place.")
        }
    }

    private func presetBar(_ request: MacEQSaveRequest) -> some View {
        let context = request.context
        let selection = model.equalizerProfiles.selectedPresetID
        let preset = model.equalizerPresets.first { $0.id == selection }
        return MacEQPresetBar(
            presets: model.equalizerPresets,
            selection: selection,
            hasEdits: model.equalizerProfiles.hasUnsavedChanges,
            select: { id in
                guard context.isCurrent(in: model) else { return }
                model.selectEqualizerPreset(id: id)
            },
            save: {
                guard request.isCurrent(in: model) else { return }
                namingAction = .init(kind: .save, name: "My preset", request: request)
            },
            rename: {
                guard let preset, request.isCurrent(in: model) else { return }
                namingAction = .init(kind: .rename(preset.id), name: preset.name, request: request)
            },
            duplicate: {
                guard let preset, request.isCurrent(in: model) else { return }
                namingAction = .init(kind: .duplicate(preset.id), name: "\(preset.name) Copy", request: request)
            },
            update: {
                Task {
                    guard let preset, request.isCurrent(in: model) else { return }
                    await model.updateEqualizerPreset(id: preset.id)
                }
            },
            revert: {
                guard context.isCurrent(in: model) else { return }
                model.revertEqualizerChanges()
            },
            delete: {
                guard let preset, context.isCurrent(in: model) else { return }
                presetToDelete = MacEQDeletion(preset: preset, context: context)
            }
        )
    }
}

/// Native fields and sliders can finish an edit after their output or preset has
/// changed. Keep their identity stable across draft edits, including a long drag.
private struct MacEQEditContext: Hashable {
    let libraryPresentationID: UUID
    let outputGeneration: UUID
    let selectionGeneration: UUID
    let sampleRate: Double?

    @MainActor
    init(_ model: MacAppModel) {
        libraryPresentationID = model.libraryPresentationID
        outputGeneration = model.equalizerProfiles.outputGeneration
        selectionGeneration = model.equalizerProfiles.selectionGeneration
        sampleRate = model.transport.equalizerSampleRate
    }

    @MainActor
    func isCurrent(in model: MacAppModel) -> Bool {
        self == Self(model)
    }

    @MainActor
    func edit(in model: MacAppModel, _ change: (inout EqualizerSettings) -> Void) {
        guard isCurrent(in: model) else { return }
        var settings = model.transport.equalizerSettings.normalized
        change(&settings)
        if settings != model.transport.equalizerSettings { model.setEqualizer(settings) }
    }

    @MainActor
    func binding<Value: Sendable>(
        in model: MacAppModel,
        get: @escaping @MainActor (EqualizerSettings) -> Value,
        set: @escaping @MainActor (inout EqualizerSettings, Value) -> Void
    ) -> Binding<Value> {
        let displayed = get(model.transport.equalizerSettings)
        return Binding(get: {
            isCurrent(in: model) ? get(model.transport.equalizerSettings) : displayed
        }, set: { value in
            edit(in: model) { settings in set(&settings, value) }
        })
    }
}

/// A deferred save must match the exact draft shown when the menu opened.
/// Keep this comparison separate from the identity of live editing controls.
private struct MacEQSaveRequest {
    let context: MacEQEditContext
    let draft: EqualizerSettings

    @MainActor
    func isCurrent(in model: MacAppModel) -> Bool {
        context.isCurrent(in: model) && draft == model.transport.equalizerSettings
    }
}

private struct MacEQPreferenceFeedback: View {
    let model: MacAppModel

    var body: some View {
        if let error = model.equalizerPreferenceError {
            Label(error, systemImage: "exclamationmark.circle")
                .font(.callout)
                .fixedSize(horizontal: false, vertical: true)
                .accessibilityIdentifier("equalizer-preference-error")
        } else if !model.isEqualizerReady || model.equalizerProfiles.isSaving {
            HStack(spacing: 8) {
                ProgressView().controlSize(.small)
                Text(model.isEqualizerReady ? "Saving equalizer settings…" : "Loading saved equalizer settings…")
                    .font(.callout)
            }
            .accessibilityElement(children: .combine)
        }
    }
}

private struct MacEQHeading: View {
    let model: MacAppModel
    let context: MacEQEditContext
    @Binding var showsBasic: Bool

    var body: some View {
        let bypassHint = model.transport.systemAudioProcessingReason != nil
            ? Text("Changes your profile for compatible playback. System audio bypasses EQ.")
            : Text("Bypass keeps your saved controls and stops equalizer processing.")
        HStack(alignment: .center, spacing: 20) {
            Picker("Equalizer controls", selection: $showsBasic) {
                Text("Basic").tag(true)
                Text("Full").tag(false)
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .frame(maxWidth: 220)
            .accessibilityIdentifier("equalizer-mode")
            .help("Adjust three groups in Basic or all ten bands individually in Full. Switching views keeps your settings.")
            Spacer(minLength: 12)
            Toggle("Equalizer", isOn: context.binding(in: model, get: { $0.enabled }, set: { $0.enabled = $1 }))
                .id(context)
                .toggleStyle(.switch)
                .tint(MacPalette.azure)
                .fixedSize()
                .accessibilityIdentifier("equalizer-enabled")
                .accessibilityHint(bypassHint)
                .help(bypassHint)
        }
    }
}

private struct MacEQProfileControls: View {
    private enum SaveNotice {
        case changed
        case saved(String)
    }

    let model: MacAppModel
    let request: MacEQSaveRequest
    @State private var saveNotice: SaveNotice?

    private var profiles: EqualizerProfiles { model.equalizerProfiles }
    private var context: MacEQEditContext { request.context }

    var body: some View {
        // The menu may stay open while the system selects a different device.
        let output = profiles.output
        let canAssign = model.canAssignEqualizerToOutput
        VStack(alignment: .leading, spacing: 10) {
            Divider()
            HStack(alignment: .center, spacing: 12) {
                VStack(alignment: .leading, spacing: 4) {
                    Label(output.displayName, systemImage: "speaker.wave.2")
                        .font(.headline)
                    Text(profiles.effectiveSource)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .accessibilityIdentifier("equalizer-profile-source")
                }
                Spacer(minLength: 0)
                Menu {
                    Button("Save as Global Default", systemImage: "globe") {
                        Task {
                            guard beginSave(forOutput: false) else { return }
                            if await model.saveEqualizerAsDefault(), context.libraryPresentationID == model.libraryPresentationID {
                                saveNotice = .saved("Saved as the global default. Output profiles still take precedence.")
                            }
                        }
                    }
                    Button("Save for \(output.displayName)", systemImage: "speaker.wave.2") {
                        saveForOutput(useCategory: false, name: output.displayName)
                    }
                    .disabled(!canAssign)
                    if let categoryName = output.categoryName, output.categoryID != nil {
                        Button("Save for All \(categoryName) Outputs", systemImage: "speaker.wave.2.circle") {
                            saveForOutput(useCategory: true, name: categoryName)
                        }
                        .disabled(!canAssign)
                    }
                } label: {
                    Label("Save For…", systemImage: "tray.and.arrow.down")
                }
                .buttonStyle(.glass)
                .accessibilityIdentifier("equalizer-save-profile")
            }
            if profiles.hasSessionOverride {
                HStack(alignment: .firstTextBaseline, spacing: 12) {
                    Text("Your changes are temporary. Save a preset, default or output profile to keep them.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                    Spacer(minLength: 0)
                    Button("Use Saved Profile") {
                        guard context.isCurrent(in: model) else { return }
                        model.clearEqualizerOverride()
                        saveNotice = nil
                    }
                    .buttonStyle(.borderless)
                    .help("Clear the session override and follow the current output's saved profile or global default.")
                    .accessibilityIdentifier("equalizer-clear-session")
                }
            }
            if let saveNotice {
                Group {
                    switch saveNotice {
                    case .changed:
                        Label("Nothing was saved. Review the current output and equalizer settings, then try again.",
                              systemImage: "exclamationmark.circle")
                    case .saved(let message):
                        Label(message, systemImage: "checkmark.circle")
                    }
                }
                .font(.caption)
                .fixedSize(horizontal: false, vertical: true)
            }
            DisclosureGroup("Output profiles (\(profiles.assignments.count))") {
                VStack(alignment: .leading, spacing: 10) {
                    Text(model.transport.outputDescription)
                    Text(output.scopeDescription)
                    Text("Session override → this output → output category → global default. The first matching settings apply.")
                    if profiles.assignments.isEmpty {
                        Text("No output profiles saved yet.")
                    }
                    ForEach(profiles.assignments) { assignment in
                        HStack(spacing: 12) {
                            VStack(alignment: .leading, spacing: 3) {
                                Text(assignment.outputName).fontWeight(.medium)
                                Text("\(assignment.scope == .category ? "Output category" : "Specific output") · \(presetDescription(for: assignment))")
                                    .foregroundStyle(.secondary)
                            }
                            Spacer(minLength: 0)
                            Menu {
                                Button("Remove Profile", systemImage: "trash", role: .destructive) {
                                    Task {
                                        guard context.isCurrent(in: model), profiles.assignments.contains(assignment) else { return }
                                        saveNotice = nil
                                        if await model.removeEqualizerOutputAssignment(id: assignment.id),
                                           context.libraryPresentationID == model.libraryPresentationID {
                                            saveNotice = .saved("Removed the profile for \(assignment.outputName). Other saved settings are retained.")
                                        }
                                    }
                                }
                            } label: {
                                Image(systemName: "ellipsis")
                            }
                            .menuStyle(.borderlessButton)
                            .fixedSize()
                            .accessibilityLabel("Manage profile for \(assignment.outputName)")
                        }
                    }
                }
                .font(.caption)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.top, 8)
            }
            .font(.caption)
            .accessibilityIdentifier("equalizer-output-profiles")
        }
        .onChange(of: context.outputGeneration) { saveNotice = nil }
    }

    private func beginSave(forOutput: Bool) -> Bool {
        guard context.libraryPresentationID == model.libraryPresentationID else { return false }
        guard request.isCurrent(in: model), !forOutput || model.canAssignEqualizerToOutput else {
            saveNotice = .changed
            return false
        }
        saveNotice = nil
        return true
    }

    private func saveForOutput(useCategory: Bool, name: String) {
        Task {
            guard beginSave(forOutput: true) else { return }
            if await model.assignEqualizerToOutput(useCategory: useCategory, expectedOutputGeneration: context.outputGeneration),
               context.libraryPresentationID == model.libraryPresentationID, context.outputGeneration == profiles.outputGeneration {
                saveNotice = .saved("Saved for \(name).")
            }
        }
    }

    private func presetDescription(for assignment: EqualizerOutputAssignment) -> String {
        guard let preset = profiles.presets.first(where: { $0.id == assignment.presetID }) else { return "Saved settings" }
        return preset.settings == assignment.settings ? preset.name : "\(preset.name), modified settings"
    }
}

private struct MacEQProcessingStatus: View {
    let transport: MacTransportModel

    private var statusText: String {
        if let error = transport.equalizerError { return error }
        if let status = transport.equalizerStatus, status.sourceError != 0 {
            return "Audio processing is waiting for the source to recover."
        }
        if transport.equalizerStatus?.isProcessing == true {
            return transport.equalizerSettings.enabled ? "Equalizer processing is active" : "Finishing the transition to bypass"
        }
        if !transport.equalizerSettings.enabled { return "Bypassed · your settings are retained" }
        if let status = transport.equalizerStatus, status.sampleRate != nil, !status.formatSupported {
            return "This audio format is playing without equalizer processing."
        }
        return "Ready · processing will be confirmed during playback"
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            if let reason = transport.systemAudioProcessingReason {
                Label(reason, systemImage: "info.circle")
                    .font(.callout)
                Text("Your EQ profile is retained. You can still edit and save it for compatible playback.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            } else {
                Label(statusText, systemImage: transport.equalizerStatus?.isProcessing == true ? "checkmark.circle.fill" : "info.circle")
                    .font(.callout)
                if let status = transport.equalizerStatus, status.overloadSampleCount > 0 {
                    Label("Overload detected. Lower the preamp or boosted bands to leave more headroom.", systemImage: "exclamationmark.triangle")
                        .font(.caption)
                        .foregroundStyle(.primary)
                }
            }
        }
        .fixedSize(horizontal: false, vertical: true)
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("equalizer-processing-status")
    }
}

private struct MacEQPresetBar: View {
    let presets: [MacEqualizerPreset]
    let selection: String?
    let hasEdits: Bool
    let select: (String) -> Void
    let save: () -> Void
    let rename: () -> Void
    let duplicate: () -> Void
    let update: () -> Void
    let revert: () -> Void
    let delete: () -> Void

    private var selected: MacEqualizerPreset? { presets.first { $0.id == selection } }

    var body: some View {
        GlassEffectContainer(spacing: 12) {
            HStack(spacing: 12) {
                Picker("Preset", selection: Binding(get: { selection }, set: { if let id = $0 { select(id) } })) {
                    Text("Current settings").tag(String?.none).disabled(true)
                    ForEach(presets) { preset in
                        Text(preset.name).tag(Optional(preset.id))
                    }
                }
                .frame(maxWidth: 260)
                .accessibilityIdentifier("equalizer-preset-picker")
                if hasEdits {
                    Text("Edited").font(.caption).foregroundStyle(.secondary)
                }
                Spacer(minLength: 0)
                if hasEdits {
                    Button("Revert", action: revert)
                        .buttonStyle(.glass)
                        .help("Restore the saved preset or profile settings for this draft.")
                }
                Menu {
                    Button("Save as New Preset…", systemImage: "plus", action: save)
                    if let selected {
                        Button("Duplicate Saved Preset…", systemImage: "doc.on.doc", action: duplicate)
                            .help("Save a named copy without changing your current selection.")
                        if !selected.isFactory {
                            Button("Save Changes", systemImage: "checkmark", action: update).disabled(!hasEdits)
                            Button("Rename Preset…", systemImage: "pencil", action: rename)
                            Divider()
                            Button("Delete Preset…", systemImage: "trash", role: .destructive, action: delete)
                        }
                    }
                } label: {
                    Label("Presets", systemImage: "slider.horizontal.3")
                }
                .buttonStyle(.glass)
                .accessibilityIdentifier("equalizer-preset-actions")
            }
        }
    }
}

private struct MacEQZones: View {
    let model: MacAppModel
    let context: MacEQEditContext
    @Environment(\.colorSchemeContrast) private var contrast

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Grid(alignment: .leading, horizontalSpacing: 12, verticalSpacing: 14) {
                ForEach(EqualizerZone.allCases) { zone in
                    let control = model.transport.equalizerSettings.zoneControl(zone, sampleRate: context.sampleRate)
                    let canAdjust = control.map { $0.rangeDB.lowerBound < $0.rangeDB.upperBound } ?? false
                    GridRow {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(title(zone)).font(.headline)
                            if let control {
                                Text(frequencies(control))
                                    .font(.callout)
                                    .foregroundStyle(.secondary)
                            }
                        }
                        .accessibilityHidden(canAdjust)
                        if let control {
                            if canAdjust {
                                slider(zone, control: control)
                            } else {
                                Text("Bands are at both gain limits. Switch to Full to adjust them individually.")
                                    .font(.callout)
                                    .fixedSize(horizontal: false, vertical: true)
                                    .accessibilityIdentifier("equalizer-zone-\(zone.rawValue)-locked")
                            }
                            Text("\(decibels(control.gainDB)) dB")
                                .font(.body.weight(.semibold))
                                .monospacedDigit()
                                .frame(minWidth: 76, alignment: .trailing)
                                .accessibilityHidden(canAdjust)
                        } else {
                            Text("Unavailable at this sample rate.")
                                .font(.callout)
                                .fixedSize(horizontal: false, vertical: true)
                                .gridCellColumns(2)
                                .accessibilityIdentifier("equalizer-zone-\(zone.rawValue)-unavailable")
                        }
                    }
                }
            }
            .padding(14)
            .background(.quaternary, in: .rect(cornerRadius: 14))
            Text("Each slider shows the average gain. Move it to raise or lower the active bands together.")
                .font(.callout)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private func slider(_ zone: EqualizerZone, control: EqualizerZoneControl) -> some View {
        let lower = decibels(control.rangeDB.lowerBound)
        let upper = decibels(control.rangeDB.upperBound)
        let value = decibels(control.gainDB)
        let enabled = model.transport.equalizerSettings.enabled && model.transport.systemAudioProcessingReason == nil
        let gain = context.binding(
            in: model,
            get: { $0.zoneControl(zone, sampleRate: context.sampleRate)?.gainDB ?? control.gainDB },
            set: { $0.setZoneGain($1, for: zone, sampleRate: context.sampleRate) }
        )
        // Neither endpoint nor the mean of a shaped preset has to fall on a half-dB step.
        return HStack(spacing: 8) {
            Text(lower)
                .frame(minWidth: 44, alignment: .trailing)
                .accessibilityHidden(true)
            Slider(value: gain, in: control.rangeDB) {
                Text("\(title(zone)) average gain, \(frequencies(control))")
            }
            .labelsHidden()
            .tint(contrast == .increased ? Color.accentColor : tint(zone))
            .accessibilityValue(enabled ? Text("\(value) decibels") : Text("\(value) decibels, bypassed"))
            .accessibilityHint("Adjusts the group from \(lower) to \(upper) decibels.")
            .accessibilityIdentifier("equalizer-zone-\(zone.rawValue)")
            Text(upper)
                .frame(minWidth: 44, alignment: .leading)
                .accessibilityHidden(true)
        }
        .font(.callout)
        .monospacedDigit()
    }

    private func frequencies(_ control: EqualizerZoneControl) -> String {
        guard let first = control.activeFrequencies.first, let last = control.activeFrequencies.last else { return "" }
        if first == last { return MacEQFormat.frequency(first) }
        return String(localized: "\(MacEQFormat.frequency(first)) – \(MacEQFormat.frequency(last))")
    }

    private func decibels(_ value: Double) -> String {
        value.formatted(.number.precision(.fractionLength(1...2)))
    }

    private func title(_ zone: EqualizerZone) -> String {
        switch zone {
        case .bass: String(localized: "Bass")
        case .midrange: String(localized: "Midrange")
        case .treble: String(localized: "Treble")
        }
    }

    private func tint(_ zone: EqualizerZone) -> Color {
        switch zone {
        case .bass: MacPalette.azure
        case .midrange: MacPalette.action
        case .treble: MacPalette.orchid
        }
    }
}

private struct MacEQBands: View {
    let model: MacAppModel
    let context: MacEQEditContext

    var body: some View {
        let systemBypass = model.transport.systemAudioProcessingReason != nil
        let active = context.sampleRate.map { model.transport.equalizerSettings.activeBandIndices(sampleRate: $0) }
            ?? Array(EqualizerSettings.centerFrequencies.indices)
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text("Frequency bands").font(.headline)
                Spacer()
                Button("Reset bands") {
                    context.edit(in: model) { settings in
                        for index in active { settings.gains[index] = 0 }
                    }
                }
                .buttonStyle(.borderless)
                .disabled(active.isEmpty)
                .help("Reset the active bands to zero. Preamp, bypass and unavailable bands are preserved.")
            }
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 132), spacing: 10)], spacing: 10) {
                ForEach(EqualizerSettings.centerFrequencies.indices, id: \.self) { index in
                    let frequency = EqualizerSettings.centerFrequencies[index]
                    let available = active.contains(index)
                    let gain = context.binding(in: model, get: { $0.normalized.gains[index] }, set: { settings, value in
                        guard available, value.isFinite else { return }
                        settings.gains[index] = min(12, max(-12, value))
                    })
                    MacEQBandControl(frequency: frequency, gain: gain, available: available,
                                     bypassed: systemBypass || !model.transport.equalizerSettings.enabled,
                                     accent: index < 5 ? MacPalette.azure : MacPalette.orchid)
                }
            }
            Text(systemBypass || model.transport.equalizerSettings.enabled ? "Adjust with the sliders, arrow keys, or enter a gain in dB." : "Edit your saved shape while bypassed. Turn on Equalizer to hear it.")
                .font(.caption)
                .foregroundStyle(.secondary)
        }
    }
}

private struct MacEQBandControl: View {
    let frequency: Double
    @Binding var gain: Double
    let available: Bool
    let bypassed: Bool
    let accent: Color

    private var frequencyLabel: String { MacEQFormat.frequency(frequency) }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text(frequencyLabel).font(.system(.headline, design: .rounded))
                Spacer(minLength: 4)
                Button("Reset \(frequencyLabel)", systemImage: "arrow.counterclockwise") { gain = 0 }
                    .labelStyle(.iconOnly)
                    .buttonStyle(.borderless)
                    .help("Reset \(frequencyLabel) to zero decibels.")
            }
            Slider(value: $gain, in: -12...12, step: 0.5) {
                Text("\(frequencyLabel) gain")
            }
            .labelsHidden()
            .tint(accent)
            .accessibilityValue(MacEQFormat.gain(gain, bypassed: bypassed))
            .accessibilityIdentifier("equalizer-band-\(Int(frequency))")
            HStack(spacing: 4) {
                TextField("\(frequencyLabel) gain", value: $gain, format: .number.precision(.fractionLength(1)))
                    .textFieldStyle(.roundedBorder)
                    .multilineTextAlignment(.trailing)
                    .frame(width: 58)
                    .monospacedDigit()
                    .accessibilityLabel("\(frequencyLabel) gain in decibels")
                Text("dB").font(.caption).foregroundStyle(.secondary)
                Spacer(minLength: 0)
            }
            if !available {
                Text("Outside this audio's range")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
            }
        }
        .padding(10)
        .background(.quaternary, in: .rect(cornerRadius: 12))
        .disabled(!available)
        .accessibilityElement(children: .contain)
    }
}

private struct MacEQGainControls: View {
    let model: MacAppModel
    let context: MacEQEditContext

    private var headroomExplanation: Text {
        if model.transport.systemAudioProcessingReason != nil {
            return Text("Headroom settings apply when EQ processing is available.")
        }
        if model.transport.equalizerSettings.autoHeadroom {
            return Text("Automatically lowers gain when boosted bands need more room. Overloads can still occur. Lower the preamp if you hear distortion.")
        }
        return Text("Boosted bands may overload. Lower the preamp to leave room for the loudest peaks.")
    }

    var body: some View {
        let systemBypass = model.transport.systemAudioProcessingReason != nil
        let preamp = context.binding(in: model, get: { $0.preampDB }, set: { settings, value in
            guard value.isFinite else { return }
            settings.preampDB = min(0, max(-24, value))
        })
        let autoHeadroom = context.binding(in: model, get: { $0.autoHeadroom }, set: { $0.autoHeadroom = $1 })
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 18) {
                Text("Preamp").font(.headline)
                Slider(value: preamp, in: -24...0, step: 0.5) { Text("Preamp attenuation") }
                    .labelsHidden()
                    .tint(MacPalette.azure)
                    .accessibilityValue(MacEQFormat.gain(preamp.wrappedValue, bypassed: systemBypass || !model.transport.equalizerSettings.enabled))
                    .accessibilityIdentifier("equalizer-preamp")
                TextField("Preamp in decibels", value: preamp, format: .number.precision(.fractionLength(1)))
                    .textFieldStyle(.roundedBorder)
                    .frame(width: 62)
                    .multilineTextAlignment(.trailing)
                    .monospacedDigit()
                Text("dB").foregroundStyle(.secondary)
            }
            HStack {
                Toggle("Auto headroom", isOn: autoHeadroom)
                    .toggleStyle(.switch)
                    .tint(MacPalette.azure)
                    .accessibilityIdentifier("equalizer-auto-headroom")
                Spacer(minLength: 8)
                if let rate = context.sampleRate, model.transport.equalizerSettings.enabled {
                    let attenuation = model.transport.equalizerSettings.headroomAttenuationDB(sampleRate: rate)
                    Text("Extra attenuation: \(attenuation.formatted(.number.precision(.fractionLength(1)))) dB")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .monospacedDigit()
                }
            }
            headroomExplanation
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }
}

/// Keep the last complete curve during a drag. Retire only the preview when
/// the output, preset, rate, library or processing mode changes.
private struct MacEQCurveScope: Hashable {
    let context: MacEQEditContext
    let enabled: Bool
    let systemBypass: Bool
    let canEdit: Bool
    let libraryAvailable: Bool
}

private struct MacEQResponseView: View {
    let settings: EqualizerSettings
    let observedRate: Double?
    let systemBypass: Bool
    @Environment(\.colorSchemeContrast) private var contrast
    @State private var points: [EqualizerResponsePoint] = []
    @State private var latest: EqualizerSettings?
    @State private var displayed: EqualizerSettings?
    @State private var updates: AsyncStream<EqualizerSettings>.Continuation?

    // The bypassed response is flat even when the saved profile is edited.
    private var curveSettings: EqualizerSettings { settings.enabled ? settings.normalized : EqualizerSettings() }

    @ViewBuilder private var rateLabel: some View {
        Group {
            if let observedRate {
                Text("\((observedRate / 1_000).formatted(.number.precision(.fractionLength(0...3)))) kHz processing rate")
            } else {
                Text("48 kHz preview · playback rate not observed")
            }
        }
        .font(.caption)
        .foregroundStyle(.secondary)
    }

    private var spokenResponse: Text {
        if !settings.enabled { return Text("Bypassed, zero decibels. Saved band settings are retained.") }
        guard displayed == curveSettings else { return Text("Updating response") }
        let values = points.map(\.decibels)
        guard let low = values.min(), let high = values.max(), let upper = points.last?.frequency,
              low.isFinite, high.isFinite, upper.isFinite else { return Text("Response unavailable") }
        if observedRate == nil {
            return Text("48 kHz preview from \(low, specifier: "%.1f") to \(high, specifier: "%.1f") decibels.")
        }
        let endpoint = EqualizerAxisLayout.Scale.hertz(upper)
        if systemBypass {
            return Text("Profile preview from \(low, specifier: "%.1f") to \(high, specifier: "%.1f") decibels between 20 and \(endpoint) hertz.")
        }
        return Text("Calculated response from \(low, specifier: "%.1f") to \(high, specifier: "%.1f") decibels between 20 and \(endpoint) hertz.")
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            ViewThatFits(in: .horizontal) {
                HStack(alignment: .firstTextBaseline) {
                    Text("Frequency response · dB").font(.headline).fixedSize()
                    Spacer()
                    rateLabel.fixedSize()
                }
                VStack(alignment: .leading, spacing: 4) {
                    Text("Frequency response · dB").font(.headline)
                    rateLabel
                }
                .fixedSize(horizontal: false, vertical: true)
            }
            MacEQResponsePlot(points: points, enabled: settings.enabled)
                .frame(height: 116)
                .accessibilityElement(children: .ignore)
                .accessibilityLabel("Equalizer frequency response")
                .accessibilityValue(spokenResponse)
            Text(systemBypass ? "Profile preview only. System audio bypasses these settings." : "Configured response includes preamp and headroom. Applied processing is confirmed above.")
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(14)
        .background(.primary.opacity(contrast == .increased ? 0.08 : 0.025), in: .rect(cornerRadius: 16))
        .overlay {
            RoundedRectangle(cornerRadius: 16)
                .strokeBorder(LinearGradient(colors: contrast == .increased ? [.primary.opacity(0.55), .primary.opacity(0.55)] : [MacPalette.azure.opacity(0.45), MacPalette.orchid.opacity(0.35)], startPoint: .leading, endPoint: .trailing), lineWidth: 1)
        }
        .onChange(of: curveSettings, initial: true) { _, draft in
            latest = draft
            updates?.yield(draft)
        }
        .task(priority: .userInitiated) {
            // One view-owned consumer and one pending draft, even during a long drag.
            guard !Task.isCancelled else { return }
            let (stream, continuation) = AsyncStream<EqualizerSettings>.makeStream(bufferingPolicy: .bufferingNewest(1))
            updates = continuation
            defer { continuation.finish() }
            if let latest { continuation.yield(latest) }
            for await draft in stream {
                guard !Task.isCancelled else { return }
                let curve = await MacEQCurveRenderer.shared.render(draft, rate: observedRate ?? 48_000)
                guard !Task.isCancelled else { return }
                // A newer drag may have queued a different curve during the
                // coefficient pass. Never publish a superseded response.
                guard latest == draft else { continue }
                points = curve
                displayed = draft
            }
        }
    }
}

/// PlaybackKit's synchronous coefficient pass cannot be interrupted midway.
/// Serialize it off the main actor and drop cancelled work before starting it.
private actor MacEQCurveRenderer {
    static let shared = MacEQCurveRenderer()

    func render(_ settings: EqualizerSettings, rate: Double) -> [EqualizerResponsePoint] {
        guard !Task.isCancelled else { return [] }
        return settings.responseCurve(sampleRate: rate, pointCount: 160)
    }
}

private struct MacEQResponsePlot: View {
    let points: [EqualizerResponsePoint]
    let enabled: Bool
    @Environment(\.colorSchemeContrast) private var contrast

    var body: some View {
        Canvas { context, size in
            let finite = points.filter { $0.frequency.isFinite && $0.decibels.isFinite }
            let low = min(-24, floor((finite.map(\.decibels).min() ?? -24) / 12) * 12)
            let high = max(12, ceil((finite.map(\.decibels).max() ?? 12) / 12) * 12)
            let upperFrequency = max(21, finite.last?.frequency ?? 20_000)
            guard let scale = EqualizerAxisLayout.Scale(lowerDB: low, upperDB: high, upperFrequency: upperFrequency),
                  let plot = scale.drawAxes(in: &context, size: size, increasedContrast: contrast == .increased)
            else { return }
            func x(_ frequency: Double) -> CGFloat {
                plot.minX + scale.frequencyFraction(frequency) * plot.width
            }
            func y(_ decibels: Double) -> CGFloat {
                plot.minY + scale.levelFraction(decibels) * plot.height
            }
            guard let first = finite.first, let last = finite.last else { return }
            var curve = Path()
            curve.move(to: CGPoint(x: x(first.frequency), y: y(first.decibels)))
            for point in finite.dropFirst() { curve.addLine(to: CGPoint(x: x(point.frequency), y: y(point.decibels))) }
            var fill = curve
            fill.addLine(to: CGPoint(x: x(last.frequency), y: y(0)))
            fill.addLine(to: CGPoint(x: x(first.frequency), y: y(0)))
            fill.closeSubpath()
            if contrast == .increased {
                context.stroke(curve, with: .color(.primary),
                               style: StrokeStyle(lineWidth: 3, lineCap: .round, lineJoin: .round,
                                                  dash: enabled ? [] : [6, 4]))
            } else {
                context.fill(fill, with: .color(MacPalette.azure.opacity(0.10)))
                let colors: [Color] = enabled ? [MacPalette.azure, MacPalette.orchid] : [.secondary, .secondary]
                context.stroke(curve, with: .linearGradient(Gradient(colors: colors),
                    startPoint: CGPoint(x: plot.minX, y: 0), endPoint: CGPoint(x: plot.maxX, y: 0)),
                    style: StrokeStyle(lineWidth: 2.5, lineCap: .round, lineJoin: .round))
            }
        }
    }
}

private struct MacEQDeletion {
    let preset: MacEqualizerPreset
    let context: MacEQEditContext
}

private struct MacEQNamingAction: Identifiable {
    enum Kind { case save, rename(String), duplicate(String) }
    let id = UUID()
    let kind: Kind
    let name: String
    let request: MacEQSaveRequest

    var title: String {
        switch kind {
        case .save: "Save Preset"
        case .rename: "Rename Preset"
        case .duplicate: "Duplicate Preset"
        }
    }
}

private struct MacEQPresetNameSheet: View {
    let action: MacEQNamingAction
    let canEdit: Bool
    let save: @MainActor (String) async -> String?
    @Environment(\.dismiss) private var dismiss
    @State private var name = ""
    @State private var validationError: String?
    @State private var isSaving = false
    @FocusState private var nameFocused: Bool

    private var cleanedName: String { name.trimmingCharacters(in: .whitespacesAndNewlines) }
    private var canSave: Bool { canEdit && !isSaving && (1...80).contains(cleanedName.count) }

    var body: some View {
        VStack(alignment: .leading, spacing: 20) {
            Text(action.title).font(.title2.bold())
            TextField("Preset name", text: $name)
                .textFieldStyle(.roundedBorder)
                .focused($nameFocused)
                .disabled(isSaving)
                .onSubmit { submit() }
            if let validationError {
                Label(validationError, systemImage: "exclamationmark.circle")
                    .font(.callout)
                    .fixedSize(horizontal: false, vertical: true)
            }
            HStack {
                Spacer()
                if isSaving { ProgressView().controlSize(.small) }
                Button("Cancel") { dismiss() }
                    .keyboardShortcut(.cancelAction)
                    .disabled(isSaving)
                Button("Save") { submit() }
                    .buttonStyle(.glassProminent)
                    .keyboardShortcut(.defaultAction)
                    .disabled(!canSave)
            }
        }
        .padding(24)
        .frame(width: 360)
        .interactiveDismissDisabled(isSaving)
        .onAppear { name = action.name; nameFocused = true }
    }

    private func submit() {
        guard canSave else { return }
        let submittedName = cleanedName
        isSaving = true
        validationError = nil
        Task {
            validationError = await save(submittedName)
            isSaving = false
        }
    }
}

private enum MacEQFormat {
    static func gain(_ value: Double, bypassed: Bool) -> Text {
        let gain = value.formatted(.number.precision(.fractionLength(1)))
        return bypassed ? Text("\(gain) decibels, bypassed") : Text("\(gain) decibels")
    }

    static func frequency(_ value: Double) -> String {
        if value >= 1_000 {
            return String(localized: "\((value / 1_000).formatted(.number.precision(.fractionLength(0...1)))) kHz")
        }
        return String(localized: "\(value.formatted()) Hz")
    }
}

import PlaybackKit
import SwiftUI

/// A window over the application's existing playback authority; it owns no audio engine.
struct MacEqualizerView: View {
    let model: MacAppModel
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @State private var namingAction: MacEQNamingAction?
    @State private var presetToDelete: MacEqualizerPreset?

    private var selectedPreset: MacEqualizerPreset? {
        model.equalizerPresets.first { $0.id == model.equalizerProfiles.selectedPresetID }
    }

    private var canEdit: Bool { model.isEqualizerReady && !model.equalizerProfiles.isSaving }

    var body: some View {
        MacReactiveEqualizerHost(model: model) {
            VStack(alignment: .leading, spacing: 14) {
                MacEQHeading(enabled: setting(\.enabled))
                MacEQProcessingStatus(transport: model.transport)
                MacEQPreferenceFeedback(model: model)
                MacEQPresetBar(
                    presets: model.equalizerPresets,
                    selection: model.equalizerProfiles.selectedPresetID,
                    hasEdits: model.equalizerProfiles.hasUnsavedChanges,
                    select: { model.selectEqualizerPreset(id: $0) },
                    save: { namingAction = .init(kind: .save, name: "My preset") },
                    rename: { if let preset = selectedPreset { namingAction = .init(kind: .rename(preset.id), name: preset.name) } },
                    duplicate: { if let preset = selectedPreset { namingAction = .init(kind: .duplicate(preset.id), name: "\(preset.name) Copy") } },
                    update: { if let preset = selectedPreset { Task { await model.updateEqualizerPreset(id: preset.id) } } },
                    revert: { model.revertEqualizerChanges() },
                    delete: { presetToDelete = selectedPreset }
                )
                MacEQResponseView(settings: model.transport.equalizerSettings,
                                  observedRate: model.transport.equalizerSampleRate)
                MacEQBands(model: model)
                Divider()
                MacEQGainControls(model: model)
                MacEQProfileControls(model: model)
            }
            .disabled(!canEdit)
        }
        .id(model.libraryPresentationID)
        .background {
            ZStack {
                // Retain the AppKit chrome owner when accessibility settings change.
                MacEqualizerWindowAppearance()
                if reduceTransparency { Color(nsColor: .windowBackgroundColor) }
            }
            .ignoresSafeArea()
        }
        .containerBackground(.clear, for: .window)
        .frame(minWidth: 560, minHeight: 620)
        .navigationTitle("Equalizer")
        .sheet(item: $namingAction) { action in
            MacEQPresetNameSheet(action: action, canEdit: canEdit) { name in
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
                namingAction = nil
                return nil
            }
        }
        .confirmationDialog("Delete this preset?", item: $presetToDelete, titleVisibility: .visible) { preset in
            if !preset.isFactory {
                Button("Delete \(preset.name)", role: .destructive) {
                    Task { await model.removeEqualizerPreset(id: preset.id) }
                }
                .disabled(!canEdit)
            }
        } message: { _ in
            Text("The current equalizer settings will stay in place.")
        }
    }

    private func setting<Value>(_ keyPath: WritableKeyPath<EqualizerSettings, Value>) -> Binding<Value> {
        Binding(get: { model.transport.equalizerSettings[keyPath: keyPath] }, set: { value in
            var settings = model.transport.equalizerSettings
            settings[keyPath: keyPath] = value
            model.setEqualizer(settings)
        })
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
    @Binding var enabled: Bool

    var body: some View {
        HStack(alignment: .center, spacing: 20) {
            Text("Ten-band equalizer")
                .font(.system(size: 22, weight: .bold, design: .rounded))
            Spacer(minLength: 12)
            Toggle("Equalizer", isOn: $enabled)
                .toggleStyle(.switch)
                .tint(MacPalette.azure)
                .fixedSize()
                .accessibilityIdentifier("equalizer-enabled")
                .help("Bypass keeps your saved controls and stops equalizer processing.")
        }
    }
}

private struct MacEQProfileControls: View {
    let model: MacAppModel
    @State private var saveNotice: String?

    private var profiles: EqualizerProfiles { model.equalizerProfiles }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Divider()
            HStack(alignment: .center, spacing: 12) {
                VStack(alignment: .leading, spacing: 4) {
                    Label(profiles.output.displayName, systemImage: "speaker.wave.2")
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
                            saveNotice = nil
                            if await model.saveEqualizerAsDefault() {
                                saveNotice = "Saved as the global default. Output profiles still take precedence."
                            }
                        }
                    }
                    Button("Save for \(profiles.output.displayName)", systemImage: "speaker.wave.2") {
                        saveForOutput(useCategory: false)
                    }
                    .disabled(profiles.output.scope == .systemDefault)
                    if let categoryName = profiles.output.categoryName, profiles.output.categoryID != nil {
                        Button("Save for All \(categoryName) Outputs", systemImage: "speaker.wave.2.circle") {
                            saveForOutput(useCategory: true)
                        }
                    }
                } label: {
                    Label("Save For…", systemImage: "tray.and.arrow.down")
                }
                .buttonStyle(.glass)
                .accessibilityIdentifier("equalizer-save-profile")
            }
            if profiles.hasSessionOverride {
                HStack(alignment: .firstTextBaseline, spacing: 12) {
                    Text("Changes are previewed for this session. Save a preset, default or output profile to keep them.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                    Spacer(minLength: 0)
                    Button("Use Saved Profile") {
                        model.clearEqualizerOverride()
                        saveNotice = nil
                    }
                    .buttonStyle(.borderless)
                    .help("Clear the session override and follow the current output's saved profile or global default.")
                    .accessibilityIdentifier("equalizer-clear-session")
                }
            }
            if let saveNotice {
                Label(saveNotice, systemImage: "checkmark.circle")
                    .font(.caption)
                    .fixedSize(horizontal: false, vertical: true)
            }
            DisclosureGroup("Output profiles (\(profiles.assignments.count))") {
                VStack(alignment: .leading, spacing: 10) {
                    Text(model.transport.outputDescription)
                    Text(profiles.output.scopeDescription)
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
                                        saveNotice = nil
                                        if await model.removeEqualizerOutputAssignment(id: assignment.id) {
                                            saveNotice = "Removed the profile for \(assignment.outputName). Other saved settings are retained."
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
    }

    private func saveForOutput(useCategory: Bool) {
        Task {
            let name = useCategory ? profiles.output.categoryName ?? profiles.output.displayName : profiles.output.displayName
            saveNotice = nil
            if await model.assignEqualizerToOutput(useCategory: useCategory) {
                saveNotice = "Saved for \(name)."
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
            Label(statusText, systemImage: transport.equalizerStatus?.isProcessing == true ? "checkmark.circle.fill" : "info.circle")
                .font(.callout)
            if let status = transport.equalizerStatus, status.overloadSampleCount > 0 {
                Label("Overload detected. Lower the preamp or boosted bands to leave more headroom.", systemImage: "exclamationmark.triangle")
                    .font(.caption)
                    .foregroundStyle(.primary)
            }
        }
        .fixedSize(horizontal: false, vertical: true)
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

private struct MacEQBands: View {
    let model: MacAppModel

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text("Frequency bands").font(.headline)
                Spacer()
                Button("Reset bands") {
                    var settings = model.transport.equalizerSettings
                    settings.gains = Array(repeating: 0, count: EqualizerSettings.centerFrequencies.count)
                    model.setEqualizer(settings)
                }
                .buttonStyle(.borderless)
                .help("Reset all ten gains to zero; preamp and bypass are preserved.")
            }
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 132), spacing: 10)], spacing: 10) {
                ForEach(EqualizerSettings.centerFrequencies.indices, id: \.self) { index in
                    let frequency = EqualizerSettings.centerFrequencies[index]
                    MacEQBandControl(frequency: frequency, gain: band(index),
                                     available: model.transport.equalizerSampleRate.map { frequency < $0 / 2 } ?? true,
                                     accent: index < 5 ? MacPalette.azure : MacPalette.orchid)
                }
            }
            Text(model.transport.equalizerSettings.enabled ? "Adjust with the sliders, arrow keys, or enter a gain in dB." : "Edit your saved shape while bypassed. Turn on Equalizer to hear it.")
                .font(.caption)
                .foregroundStyle(.secondary)
        }
    }

    private func band(_ index: Int) -> Binding<Double> {
        Binding(get: { model.transport.equalizerSettings.normalized.gains[index] }, set: { value in
            var settings = model.transport.equalizerSettings.normalized
            settings.gains[index] = value.isFinite ? min(12, max(-12, value)) : 0
            model.setEqualizer(settings)
        })
    }
}

private struct MacEQBandControl: View {
    let frequency: Double
    @Binding var gain: Double
    let available: Bool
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
            .accessibilityValue("\(gain.formatted(.number.precision(.fractionLength(1)))) decibels")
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

    private var preamp: Binding<Double> {
        Binding(get: { model.transport.equalizerSettings.preampDB }, set: { value in
            var settings = model.transport.equalizerSettings
            settings.preampDB = value
            model.setEqualizer(settings)
        })
    }

    private var autoHeadroom: Binding<Bool> {
        Binding(get: { model.transport.equalizerSettings.autoHeadroom }, set: { value in
            var settings = model.transport.equalizerSettings
            settings.autoHeadroom = value
            model.setEqualizer(settings)
        })
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 18) {
                Text("Preamp").font(.headline)
                Slider(value: preamp, in: -24...0, step: 0.5) { Text("Preamp attenuation") }
                    .labelsHidden()
                    .tint(MacPalette.azure)
                    .accessibilityValue("\(preamp.wrappedValue.formatted(.number.precision(.fractionLength(1)))) decibels")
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
                if let rate = model.transport.equalizerSampleRate, model.transport.equalizerSettings.enabled {
                    let attenuation = model.transport.equalizerSettings.headroomAttenuationDB(sampleRate: rate)
                    Text("Extra attenuation: \(attenuation.formatted(.number.precision(.fractionLength(1)))) dB")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .monospacedDigit()
                }
            }
            Text(autoHeadroom.wrappedValue ? "Automatically lowers gain when boosted bands need more room. Overloads can still occur; lower the preamp if you hear distortion." : "Manual headroom: boosted bands may overload. Lower the preamp to leave room for the loudest peaks.")
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }
}

private struct MacEQResponseView: View {
    let settings: EqualizerSettings
    let observedRate: Double?
    @Environment(\.colorSchemeContrast) private var contrast
    @State private var points: [EqualizerResponsePoint] = []
    @State private var renderedInput: MacEQCurveInput?

    private var input: MacEQCurveInput { .init(settings: settings.normalized, rate: observedRate ?? 48_000) }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .firstTextBaseline) {
                Text("Frequency response · dB").font(.headline)
                Spacer()
                if let observedRate {
                    Text("\((observedRate / 1_000).formatted(.number.precision(.fractionLength(0...1)))) kHz processing rate")
                        .font(.caption).foregroundStyle(.secondary)
                } else {
                    Text("48 kHz preview · playback rate not observed")
                        .font(.caption).foregroundStyle(.secondary)
                }
            }
            MacEQResponsePlot(points: renderedInput == input ? points : [], enabled: settings.enabled)
                .frame(height: 116)
                .accessibilityElement(children: .ignore)
                .accessibilityLabel("Equalizer frequency response")
                .accessibilityValue(settings.enabled ? "Configured filter response. Adjust the labelled bands below." : "Bypassed, zero decibels. Saved band settings are retained.")
            Text("Configured response includes preamp and headroom. Applied processing is confirmed above.")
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
        .task(id: input) {
            let requested = input
            let calculated = await Task.detached(priority: .userInitiated) {
                requested.settings.responseCurve(sampleRate: requested.rate, pointCount: 160)
            }.value
            guard !Task.isCancelled else { return }
            points = calculated
            renderedInput = requested
        }
    }
}

private struct MacEQCurveInput: Equatable, Sendable {
    let settings: EqualizerSettings
    let rate: Double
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
            let upperFrequency = finite.last?.frequency ?? 20_000
            let plot = CGRect(x: 36, y: 8, width: max(1, size.width - 48), height: max(1, size.height - 34))
            let gridColor = Color.primary.opacity(contrast == .increased ? 0.35 : 0.13)
            func x(_ frequency: Double) -> CGFloat {
                plot.minX + CGFloat(log10(max(20, frequency) / 20) / log10(upperFrequency / 20)) * plot.width
            }
            func y(_ decibels: Double) -> CGFloat {
                plot.maxY - CGFloat((decibels - low) / (high - low)) * plot.height
            }
            for db in stride(from: low, through: high, by: 12) {
                var line = Path()
                line.move(to: CGPoint(x: plot.minX, y: y(db)))
                line.addLine(to: CGPoint(x: plot.maxX, y: y(db)))
                context.stroke(line, with: .color(gridColor), style: StrokeStyle(lineWidth: db == 0 ? 1.2 : 0.7, dash: db == 0 ? [] : [3, 4]))
                context.draw(Text("\(Int(db))").font(.caption2).foregroundStyle(.secondary), at: CGPoint(x: plot.minX - 7, y: y(db)), anchor: .trailing)
            }
            for frequency: Double in [20, 100, 1_000, 10_000, 20_000] where frequency <= upperFrequency + 1 {
                var line = Path()
                line.move(to: CGPoint(x: x(frequency), y: plot.minY))
                line.addLine(to: CGPoint(x: x(frequency), y: plot.maxY))
                context.stroke(line, with: .color(gridColor), lineWidth: 0.6)
                let label = frequency >= 1_000 ? "\(Int(frequency / 1_000))k" : "\(Int(frequency))"
                context.draw(Text(label).font(.caption2).foregroundStyle(.secondary), at: CGPoint(x: x(frequency), y: plot.maxY + 14), anchor: frequency == 20_000 ? .trailing : .center)
            }
            guard let first = finite.first, let last = finite.last else { return }
            var curve = Path()
            curve.move(to: CGPoint(x: x(first.frequency), y: y(first.decibels)))
            for point in finite.dropFirst() { curve.addLine(to: CGPoint(x: x(point.frequency), y: y(point.decibels))) }
            var fill = curve
            fill.addLine(to: CGPoint(x: x(last.frequency), y: y(0)))
            fill.addLine(to: CGPoint(x: x(first.frequency), y: y(0)))
            fill.closeSubpath()
            context.fill(fill, with: .color(MacPalette.azure.opacity(0.10)))
            let colors: [Color] = enabled ? [MacPalette.azure, MacPalette.orchid] : [.secondary, .secondary]
            context.stroke(curve, with: .linearGradient(Gradient(colors: colors), startPoint: CGPoint(x: plot.minX, y: 0), endPoint: CGPoint(x: plot.maxX, y: 0)), style: StrokeStyle(lineWidth: contrast == .increased ? 3 : 2.5, lineCap: .round, lineJoin: .round))
        }
    }
}

private struct MacEQNamingAction: Identifiable {
    enum Kind { case save, rename(String), duplicate(String) }
    let id = UUID()
    let kind: Kind
    let name: String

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
    static func frequency(_ value: Double) -> String {
        value >= 1_000 ? "\((value / 1_000).formatted(.number.precision(.fractionLength(0...1)))) kHz" : "\(Int(value)) Hz"
    }
}

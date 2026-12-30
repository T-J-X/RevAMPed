import SwiftUI
import PlaybackKit
import DesignSystem

@MainActor
struct EqualizerView: View {
    let model: AppModel
    @Environment(\.dismiss) private var dismiss
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @Environment(\.colorSchemeContrast) private var contrast
    @State private var showsProfiles = false

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 24) {
                    EqualizerStatusHeader(model: model)
                    EqualizerPresetBar(profiles: model.playback.equalizerProfiles,
                                       openProfiles: { showsProfiles = true })
                    VStack(alignment: .leading, spacing: 24) {
                        if let reason = model.playback.systemAudioProcessingReason {
                            VStack(alignment: .leading, spacing: 6) {
                                Text(reason).font(.subheadline)
                                Text("You can still edit your profile. Changes won’t affect this playback.")
                                    .font(.footnote).foregroundStyle(.secondary)
                            }
                            .fixedSize(horizontal: false, vertical: true)
                            .accessibilityElement(children: .combine)
                            .accessibilityIdentifier("equalizer.systemPlayback")
                        } else {
                            EqualizerResponseView(settings: model.playback.equalizerSettings,
                                                  sampleRate: model.playback.equalizerStatus?.sampleRate)
                        }
                        Divider()
                        EqualizerBandBank(model: model)
                        Divider()
                        EqualizerHeadroomView(model: model)
                    }
                    .padding(20)
                    .background(.background.opacity(reduceTransparency || contrast == .increased ? 1 : 0.88), in: .rect(cornerRadius: 24))
                }
                .frame(maxWidth: 840)
                .padding(16)
                .frame(maxWidth: .infinity)
            }
            .background { PrismBackground() }
            .navigationTitle("Equalizer")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { dismiss() }
                }
            }
            .sheet(isPresented: $showsProfiles) { EqualizerProfilesView(model: model) }
        }
        .environment(\.prismPalette, model.ambientPalette)
    }
}

/// A control belongs to the sound and render rate shown when SwiftUI created it.
/// A draft edit keeps this identity, so a drag or VoiceOver adjustment can continue.
private struct EqualizerEditContext: Hashable {
    let profile: EqualizerProfileContext
    let sampleRate: Double?

    @MainActor
    init(_ playback: PlaybackController) {
        profile = EqualizerProfileContext(playback.equalizerProfiles)
        sampleRate = playback.equalizerStatus?.sampleRate
    }

    @MainActor
    func binding<Value: Sendable>(
        in playback: PlaybackController,
        get: @escaping @MainActor (EqualizerSettings) -> Value,
        set: @escaping @MainActor (inout EqualizerSettings, Value) -> Void
    ) -> Binding<Value> {
        let displayed = get(playback.equalizerSettings)
        return Binding(get: {
            self == Self(playback) ? get(playback.equalizerSettings) : displayed
        }, set: { value in
            guard self == Self(playback) else { return }
            // Merge into the latest draft to preserve adjustments to other bands.
            var settings = playback.equalizerSettings
            set(&settings, value)
            guard settings != playback.equalizerSettings else { return }
            playback.updateEqualizer(settings)
        })
    }
}

@MainActor
private struct EqualizerStatusHeader: View {
    let model: AppModel

    var body: some View {
        let context = EqualizerEditContext(model.playback)
        VStack(alignment: .leading, spacing: 12) {
            Toggle(isOn: context.binding(
                in: model.playback, get: { $0.enabled }, set: { $0.enabled = $1 }
            )) {
                Text("10-band equalizer").font(.title2.weight(.bold)).fontDesign(.rounded)
            }
            .id(context)
            .accessibilityLabel("Equalizer")
            .accessibilityHint(model.playback.systemAudioProcessingReason == nil
                ? Text("Bypassing preserves your band and preamp settings")
                : Text("Changes the profile. System playback bypasses the equalizer."))
            .accessibilityIdentifier("equalizer.enabled")
            Text(state).font(.subheadline).foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
                .accessibilityIdentifier("equalizer.processingState")
            Label(model.playback.equalizerProfiles.output.displayName, systemImage: "speaker.wave.2")
                .font(.subheadline).foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            if model.playback.systemAudioProcessingReason == nil, let error = model.playback.equalizerError {
                Label(error, systemImage: "exclamationmark.triangle")
                    .font(.subheadline).foregroundStyle(.primary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    private var state: LocalizedStringResource {
        if model.playback.systemAudioProcessingReason != nil { return "System playback bypasses your EQ profile" }
        let status = model.playback.equalizerStatus
        if !model.playback.equalizerSettings.enabled {
            return status?.isProcessing == true ? "Bypassing equalizer…" : "Bypassed · your settings are kept"
        }
        if status?.sampleRate != nil, status?.formatSupported == false { return "Unavailable for this audio format" }
        return status?.isProcessing == true ? "Processing audio" : "Waiting for supported audio"
    }
}

@MainActor
private struct EqualizerPresetBar: View {
    let profiles: EqualizerProfiles
    let openProfiles: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            GlassEffectContainer(spacing: 12) {
                ViewThatFits(in: .horizontal) {
                    HStack(spacing: 12) {
                        EqualizerPresetMenu(profiles: profiles)
                            .fixedSize(horizontal: true, vertical: false)
                        EqualizerManageProfilesButton(action: openProfiles)
                            .fixedSize(horizontal: true, vertical: false)
                    }
                    VStack(alignment: .leading, spacing: 12) {
                        EqualizerPresetMenu(profiles: profiles)
                        EqualizerManageProfilesButton(action: openProfiles)
                    }
                }
            }
            if profiles.isSaving {
                ProgressView(profiles.isLoaded ? "Saving settings…" : "Opening saved presets…")
                    .font(.footnote)
            } else if !profiles.isLoaded {
                Text("Saved presets are not ready. You can still adjust EQ for this session.")
                    .font(.footnote).foregroundStyle(.secondary)
            }
            if profiles.hasUnsavedChanges {
                Label("Unsaved changes", systemImage: "pencil.circle")
                    .font(.footnote).foregroundStyle(.secondary)
            }
            Text(profiles.effectiveSource).font(.footnote).foregroundStyle(.secondary)
            if let error = profiles.persistenceError {
                Label(error, systemImage: "exclamationmark.triangle")
                    .font(.footnote).fixedSize(horizontal: false, vertical: true)
            }
        }
    }
}

private struct EqualizerManageProfilesButton: View {
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Label("Presets & outputs", systemImage: "slider.horizontal.3")
                .frame(minHeight: 44)
                .contentShape(.rect)
        }
            .buttonStyle(.glass)
            .accessibilityIdentifier("equalizer.profiles.open")
    }
}

@MainActor
private struct EqualizerPresetMenu: View {
    let profiles: EqualizerProfiles

    var body: some View {
        let context = EqualizerProfileContext(profiles)
        Menu {
            ForEach(profiles.presets) { preset in
                Button {
                    guard context == EqualizerProfileContext(profiles) else { return }
                    profiles.selectPreset(id: preset.id)
                } label: {
                    if preset.id == profiles.selectedPresetID {
                        Label(preset.name, systemImage: "checkmark")
                    } else {
                        Text(preset.name)
                    }
                }
            }
            if profiles.hasUnsavedChanges {
                Divider()
                Button("Revert unsaved changes", systemImage: "arrow.uturn.backward") {
                    guard context == EqualizerProfileContext(profiles) else { return }
                    profiles.revertChanges()
                }
            }
            if profiles.hasSessionOverride {
                Button("Use saved output or default", systemImage: "speaker.wave.2") {
                    guard context == EqualizerProfileContext(profiles) else { return }
                    profiles.clearSessionOverride()
                }
            }
        } label: {
            Label(profiles.selectedPresetName ?? "Custom settings", systemImage: "line.3.horizontal.decrease")
                .frame(minHeight: 44)
                .fixedSize(horizontal: false, vertical: true)
        }
        .buttonStyle(.glass)
        .disabled(profiles.isSaving || !profiles.isLoaded)
        .accessibilityLabel("Change equalizer preset")
        .accessibilityValue(profiles.selectedPresetName ?? "Custom settings")
        .accessibilityHint("Applies the selected preset for this session")
        .accessibilityIdentifier("equalizer.preset.choose")
    }
}

private struct EqualizerBand: Identifiable {
    let id: Int
    let frequency: Double
    static let all = EqualizerSettings.centerFrequencies.enumerated().map { Self(id: $0.offset, frequency: $0.element) }
    var compactLabel: String { frequency >= 1_000 ? "\((frequency / 1_000).formatted())k" : frequency.formatted() }
    var label: String { frequency >= 1_000 ? "\((frequency / 1_000).formatted()) kHz" : "\(frequency.formatted()) Hz" }
}

@MainActor
private struct EqualizerBandBank: View {
    let model: AppModel
    @Environment(\.dynamicTypeSize) private var dynamicType
    @Environment(\.accessibilityVoiceOverEnabled) private var voiceOver
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @SceneStorage("ios.equalizer.basic") private var usesBasicControls = false
    @State private var prefersSliders = false

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            if dynamicType.isAccessibilitySize {
                LabeledContent("Controls") {
                    modePicker.pickerStyle(.menu)
                }
            } else {
                modePicker.pickerStyle(.segmented)
            }
            if usesBasicControls {
                ForEach(EqualizerZone.allCases) { zone in
                    EqualizerZoneRow(model: model, zone: zone)
                }
                Text("Each slider shows the average gain. Moving it shifts the active bands together and keeps their relative levels.")
                    .font(.footnote).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            } else {
                fullControls
            }
        }
        .animation(reduceMotion ? nil : Prism.response(reduceMotion: false), value: usesBasicControls)
    }

    private var modePicker: some View {
        Picker("Equalizer controls", selection: $usesBasicControls) {
            Text("Basic").tag(true)
            Text("Full").tag(false)
        }
        .frame(minHeight: 44)
        .accessibilityIdentifier("equalizer.mode")
        .accessibilityHint("Basic groups related bands. Full lets you adjust each band separately.")
    }

    private var fullControls: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack(alignment: .firstTextBaseline) {
                Text("Ten bands").font(.headline)
                Spacer(minLength: 12)
                if !voiceOver && dynamicType < .xxxLarge {
                    Button { prefersSliders.toggle() } label: {
                        Text(prefersSliders ? LocalizedStringResource("Show faders") : LocalizedStringResource("Show sliders"))
                            .frame(minWidth: 44, minHeight: 44)
                            .contentShape(.rect)
                    }
                        .font(.subheadline)
                }
            }
            if prefersSliders || voiceOver || dynamicType >= .xxxLarge {
                VStack(spacing: 16) {
                    ForEach(EqualizerBand.all) { band in
                        EqualizerBandControl(model: model, band: band, usesFader: false)
                    }
                }
            } else {
                ViewThatFits(in: .horizontal) {
                    EqualizerFaderRow(model: model, bands: EqualizerBand.all)
                    VStack(spacing: 20) {
                        EqualizerFaderRow(model: model, bands: Array(EqualizerBand.all.prefix(5)))
                        EqualizerFaderRow(model: model, bands: Array(EqualizerBand.all.suffix(5)))
                    }
                }
            }
            Text("Each band adjusts by 0.5 dB. Bypass keeps your edits for the next time you enable EQ.")
                .font(.footnote).foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            if let rate = model.playback.equalizerStatus?.sampleRate,
               model.playback.equalizerSettings.activeBandIndices(sampleRate: rate).count < EqualizerBand.all.count {
                Text("Some bands are unavailable at this sample rate. Their settings are saved.")
                    .font(.footnote).foregroundStyle(.secondary)
            }
        }
    }
}

@MainActor
private struct EqualizerZoneRow: View {
    let model: AppModel
    let zone: EqualizerZone
    @Environment(\.colorSchemeContrast) private var contrast

    private var title: LocalizedStringResource {
        switch zone {
        case .bass: "Bass"
        case .midrange: "Midrange"
        case .treble: "Treble"
        }
    }

    private var tint: Color {
        if contrast == .increased { return Prism.actionTint }
        switch zone {
        case .bass: return Prism.azure
        case .midrange: return Prism.actionTint
        case .treble: return Prism.orchid
        }
    }

    var body: some View {
        let context = EqualizerEditContext(model.playback)
        VStack(alignment: .leading, spacing: 6) {
            if let control = model.playback.equalizerSettings.zoneControl(zone, sampleRate: context.sampleRate) {
                let canAdjust = control.rangeDB.lowerBound < control.rangeDB.upperBound
                let frequencies = frequencyLabel(control.activeFrequencies)
                LabeledContent {
                    Text("\(decibels(control.gainDB)) dB")
                        .font(.headline.monospacedDigit())
                } label: {
                    VStack(alignment: .leading, spacing: 3) {
                        Text(title).font(.headline)
                        frequencies.font(.subheadline.monospacedDigit()).foregroundStyle(.secondary)
                    }
                }
                .accessibilityHidden(canAdjust)
                if canAdjust {
                    slider(control, context: context, frequencies: frequencies)
                } else {
                    Text("Bands are at both gain limits. Switch to Full to adjust them individually.")
                        .font(.footnote).foregroundStyle(.secondary)
                }
            } else {
                Text(title).font(.headline)
                Text("No bands in this group are available at the current sample rate.")
                    .font(.footnote).foregroundStyle(.secondary)
            }
        }
        .fixedSize(horizontal: false, vertical: true)
    }

    private func slider(_ control: EqualizerZoneControl, context: EqualizerEditContext, frequencies: Text) -> some View {
        let gain = context.binding(
            in: model.playback,
            get: { $0.zoneControl(zone, sampleRate: context.sampleRate)?.gainDB ?? control.gainDB },
            set: { $0.setZoneGain($1, for: zone, sampleRate: context.sampleRate) }
        )
        let value = decibels(control.gainDB)
        let lower = decibels(control.rangeDB.lowerBound)
        let upper = decibels(control.rangeDB.upperBound)
        let enabled = model.playback.equalizerSettings.enabled && model.playback.systemAudioProcessingReason == nil
        // A preset's mean and range can fall between the Full editor's half-decibel steps.
        return Slider(value: gain, in: control.rangeDB)
            .id(context)
            .frame(minHeight: 44)
            .tint(tint)
            .accessibilityLabel(Text("\(Text(title)) average gain, \(frequencies)"))
            .accessibilityValue(enabled ? Text("\(value) decibels") : Text("\(value) decibels, bypassed"))
            .accessibilityHint("Adjusts the group from \(lower) to \(upper) decibels.")
            .accessibilityAdjustableAction { direction in
                switch direction {
                case .increment: gain.wrappedValue += 0.5
                case .decrement: gain.wrappedValue -= 0.5
                @unknown default: break
                }
            }
            .accessibilityIdentifier("equalizer.zone.\(zone.rawValue)")
    }

    private func decibels(_ value: Double) -> String {
        value.formatted(.number.precision(.fractionLength(1...2)))
    }

    private func frequencyLabel(_ frequencies: [Double]) -> Text {
        guard let first = frequencies.first, let last = frequencies.last else { return Text("") }
        if first == last {
            return first >= 1_000 ? Text("\((first / 1_000).formatted()) kHz") : Text("\(first.formatted()) Hz")
        }
        if first >= 1_000 {
            return Text("\((first / 1_000).formatted())–\((last / 1_000).formatted()) kHz")
        }
        return Text("\(first.formatted())–\(last.formatted()) Hz")
    }
}

@MainActor
private struct EqualizerFaderRow: View {
    let model: AppModel
    let bands: [EqualizerBand]

    var body: some View {
        HStack(alignment: .top, spacing: 6) {
            ForEach(bands) { band in
                EqualizerBandControl(model: model, band: band, usesFader: true)
                    .frame(minWidth: 44, maxWidth: .infinity)
            }
        }
    }
}

@MainActor
private struct EqualizerBandControl: View {
    let model: AppModel
    let band: EqualizerBand
    let usesFader: Bool

    var body: some View {
        let context = EqualizerEditContext(model.playback)
        let gain = model.playback.equalizerSettings.gains[band.id]
        let isInactive = context.sampleRate.map {
            !model.playback.equalizerSettings.activeBandIndices(sampleRate: $0).contains(band.id)
        } ?? false
        let gainBinding = context.binding(in: model.playback, get: { $0.gains[band.id] }, set: { settings, value in
            guard !isInactive, value.isFinite else { return }
            settings.gains[band.id] = value
        })
        if usesFader {
            VStack(spacing: 8) {
                Text(band.compactLabel).font(.caption.weight(.semibold).monospacedDigit())
                    .accessibilityHidden(true)
                Text("\(gain, specifier: "%.1f")")
                    .font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                    .accessibilityHidden(true)
                Slider(value: gainBinding, in: -12...12, step: 0.5)
                    .frame(width: 144, height: 44)
                    .rotationEffect(.degrees(-90))
                    .frame(width: 44, height: 144)
                    .disabled(isInactive)
                    .accessibilityLabel("\(band.label) gain")
                    .accessibilityValue("\(gain, specifier: "%.1f") decibels")
                    .accessibilityIdentifier("equalizer.band.\(band.id)")
                Text(isInactive ? "Inactive" : "dB")
                    .font(.caption2).foregroundStyle(.secondary)
                    .accessibilityHidden(true)
                Button { gainBinding.wrappedValue = 0 } label: {
                    Text("Reset").font(.caption)
                        .frame(minWidth: 44, minHeight: 44)
                        .contentShape(.rect)
                }
                    .disabled(isInactive || gain == 0)
                    .accessibilityLabel("Reset \(band.label) gain")
            }
            .id(context)
        } else {
            VStack(alignment: .leading, spacing: 5) {
                HStack(alignment: .top) {
                    VStack(alignment: .leading, spacing: 5) {
                        Text(band.label).font(.subheadline.weight(.medium).monospacedDigit())
                        Text("\(gain, specifier: "%.1f") dB").font(.subheadline.monospacedDigit())
                            .foregroundStyle(.secondary)
                    }
                    Spacer()
                    Button { gainBinding.wrappedValue = 0 } label: {
                        Image(systemName: "arrow.counterclockwise").frame(width: 44, height: 44)
                            .contentShape(.rect)
                    }
                    .disabled(isInactive || gain == 0)
                    .accessibilityLabel("Reset \(band.label) gain")
                }
                Slider(value: gainBinding, in: -12...12, step: 0.5)
                    .frame(minHeight: 44)
                    .disabled(isInactive)
                    .accessibilityLabel("\(band.label) gain")
                    .accessibilityValue("\(gain, specifier: "%.1f") decibels")
                    .accessibilityIdentifier("equalizer.band.\(band.id)")
                if isInactive {
                    Text("Unavailable at this sample rate.").font(.caption).foregroundStyle(.secondary)
                }
            }
            .id(context)
        }
    }
}

@MainActor
private struct EqualizerHeadroomView: View {
    let model: AppModel
    @State private var attenuation: Double?

    var body: some View {
        let context = EqualizerEditContext(model.playback)
        VStack(alignment: .leading, spacing: 16) {
            Text("Headroom").font(.headline)
            EqualizerPreampControl(model: model)
            Toggle("Automatic headroom", isOn: context.binding(
                in: model.playback, get: { $0.autoHeadroom }, set: { $0.autoHeadroom = $1 }
            ))
            .id(context)
            .accessibilityIdentifier("equalizer.autoHeadroom")
            if let attenuation {
                LabeledContent("Calculated auto adjustment") {
                    Text("\(attenuation, specifier: "%.1f") dB").monospacedDigit()
                }
                .font(.subheadline)
            }
            Text("Reduces gain to leave room for boosted frequencies. This estimate is not a guarantee against clipping.")
                .font(.footnote).foregroundStyle(.secondary)
            if let status = model.playback.equalizerStatus {
                LabeledContent("Overload samples observed", value: status.overloadSampleCount.formatted())
                    .font(.subheadline).monospacedDigit()
                if status.overloadSampleCount > 0 {
                    Label("Try lowering the preamp or band gains.", systemImage: "exclamationmark.triangle")
                        .font(.footnote).fixedSize(horizontal: false, vertical: true)
                }
            }
        }
        .task(id: ResponseInput(settings: model.playback.equalizerSettings,
                                sampleRate: model.playback.equalizerStatus?.sampleRate)) {
            attenuation = model.playback.equalizerStatus?.sampleRate.map {
                model.playback.equalizerSettings.headroomAttenuationDB(sampleRate: $0)
            }
        }
    }
}

@MainActor
private struct EqualizerPreampControl: View {
    let model: AppModel

    var body: some View {
        let context = EqualizerEditContext(model.playback)
        VStack(alignment: .leading, spacing: 8) {
            LabeledContent("Preamp") {
                Text("\(model.playback.equalizerSettings.preampDB, specifier: "%.1f") dB").monospacedDigit()
            }
            Slider(value: context.binding(
                in: model.playback,
                get: { $0.preampDB },
                set: { settings, gain in
                    guard gain.isFinite else { return }
                    settings.preampDB = gain
                }
            ), in: -24...0, step: 0.5)
            .id(context)
            .frame(minHeight: 44)
            .accessibilityLabel("Preamp attenuation")
            .accessibilityValue("\(model.playback.equalizerSettings.preampDB, specifier: "%.1f") decibels")
            .accessibilityIdentifier("equalizer.preamp")
            HStack {
                Text("−24 dB")
                Spacer()
                Text("0 dB")
            }
            .font(.caption).foregroundStyle(.secondary).accessibilityHidden(true)
        }
    }
}

private struct EqualizerResponseView: View {
    let settings: EqualizerSettings
    let sampleRate: Double?
    @ScaledMetric(relativeTo: .caption2) private var responseHeight: CGFloat = 190
    @Environment(\.dynamicTypeSize) private var typeSize
    @State private var plot: EqualizerResponsePlot?
    @State private var completed: ResponseInput?

    var body: some View {
        let request = ResponseInput(settings: settings, sampleRate: sampleRate)
        VStack(alignment: .leading, spacing: 12) {
            Text("Filter response").font(.headline)
            if let sampleRate, sampleRate.isFinite, sampleRate > 0 {
                Group {
                    if completed == request, let plot {
                        EqualizerResponseCanvas(plot: plot)
                            .accessibilityElement(children: .ignore)
                            .accessibilityLabel("Calculated equalizer filter response, including preamp and headroom")
                            .accessibilityValue(plot.accessibilitySummary)
                    } else {
                        Text(completed == request ? "No response at this sample rate" : "Updating response…")
                            .font(.subheadline).foregroundStyle(.secondary)
                            .frame(maxWidth: .infinity)
                    }
                }
                .frame(height: min(300, max(190, responseHeight)))
                if typeSize.isAccessibilitySize, completed == request, let plot {
                    plot.accessibilitySummary.font(.footnote).fixedSize(horizontal: false, vertical: true)
                        .accessibilityHidden(true)
                }
                Text("Calculated at \((sampleRate / 1_000).formatted()) kHz, the playback render rate.")
                    .font(.footnote).foregroundStyle(.secondary)
            } else {
                Label("Play a track to see its filter response", systemImage: "waveform.path")
                    .font(.subheadline).foregroundStyle(.secondary)
                    .frame(minHeight: 80)
                Text("The curve uses the playback sample rate. Your settings remain editable.")
                    .font(.footnote).foregroundStyle(.secondary)
            }
        }
        .task(id: request) {
            let updated = await request.calculateResponse()
            guard !Task.isCancelled else { return }
            plot = updated
            completed = request
        }
    }
}

private struct EqualizerResponseCanvas: View {
    let plot: EqualizerResponsePlot
    @Environment(\.colorSchemeContrast) private var contrast

    var body: some View {
        Canvas { context, size in
            guard let scale = EqualizerAxisLayout.Scale(lowerDB: plot.lowerDB, upperDB: plot.upperDB,
                                                       upperFrequency: plot.upperFrequency),
                  let area = scale.drawAxes(in: &context, size: size, increasedContrast: contrast == .increased)
            else { return }
            var line = Path()
            for (index, point) in plot.points.enumerated() {
                let position = CGPoint(x: area.minX + point.x * area.width, y: area.minY + point.y * area.height)
                if index == 0 { line.move(to: position) } else { line.addLine(to: position) }
            }
            context.stroke(line, with: .color(contrast == .increased ? .primary : Prism.azure),
                           style: StrokeStyle(lineWidth: 3, lineCap: .round, lineJoin: .round))
        }
    }
}

private struct EqualizerResponsePlot: Sendable {
    let points: [CGPoint]
    let lowerDB: Double
    let upperDB: Double
    let upperFrequency: Double
    let settings: EqualizerSettings
    let minimumDB: Double
    let maximumDB: Double

    var accessibilitySummary: Text {
        guard settings.enabled else { return Text("Bypassed, zero decibel response") }
        return Text("Calculated response from \(minimumDB, specifier: "%.1f") to \(maximumDB, specifier: "%.1f") decibels between 20 and \(EqualizerAxisLayout.Scale.hertz(upperFrequency)) hertz.")
    }

    init?(settings: EqualizerSettings, sampleRate: Double) {
        let response = settings.responseCurve(sampleRate: sampleRate)
        guard let first = response.first, let last = response.last,
              first.frequency > 0, last.frequency > first.frequency,
              response.allSatisfy({ $0.decibels.isFinite }) else { return nil }
        minimumDB = response.map(\.decibels).min() ?? 0
        maximumDB = response.map(\.decibels).max() ?? 0
        let lower = min(-24, floor(minimumDB / 12) * 12)
        let upper = max(12, ceil(maximumDB / 12) * 12)
        lowerDB = lower
        upperDB = upper
        upperFrequency = last.frequency
        self.settings = settings
        let width = log10(last.frequency / first.frequency)
        points = response.map {
            CGPoint(x: log10($0.frequency / first.frequency) / width,
                    y: (upper - $0.decibels) / (upper - lower))
        }
    }
}

private struct ResponseInput: Equatable, Sendable {
    let settings: EqualizerSettings
    let sampleRate: Double?

    @concurrent
    func calculateResponse() async -> EqualizerResponsePlot? {
        guard !Task.isCancelled, let sampleRate else { return nil }
        return EqualizerResponsePlot(settings: settings, sampleRate: sampleRate)
    }
}

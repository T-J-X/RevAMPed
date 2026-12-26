import SwiftUI
import PlaybackKit
import DesignSystem

@MainActor
struct EqualizerView: View {
    let model: AppModel
    @Environment(\.dismiss) private var dismiss
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @State private var showsProfiles = false

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 24) {
                    EqualizerStatusHeader(model: model)
                    EqualizerPresetBar(profiles: model.playback.equalizerProfiles,
                                       openProfiles: { showsProfiles = true })
                    VStack(alignment: .leading, spacing: 24) {
                        EqualizerResponseView(settings: model.playback.equalizerSettings,
                                              sampleRate: model.playback.equalizerStatus?.sampleRate)
                        Divider()
                        EqualizerBandBank(model: model)
                        Divider()
                        EqualizerHeadroomView(model: model)
                    }
                    .padding(20)
                    .background(.background.opacity(reduceTransparency ? 1 : 0.88), in: .rect(cornerRadius: 24))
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

@MainActor
private struct EqualizerStatusHeader: View {
    let model: AppModel

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Toggle(isOn: Binding(
                get: { model.playback.equalizerSettings.enabled },
                set: { enabled in
                    var settings = model.playback.equalizerSettings
                    settings.enabled = enabled
                    model.playback.updateEqualizer(settings)
                }
            )) {
                VStack(alignment: .leading, spacing: 5) {
                    Text("10-band equalizer").font(.title2.weight(.bold)).fontDesign(.rounded)
                    Text(state).font(.subheadline).foregroundStyle(.secondary)
                }
            }
            .accessibilityLabel("Equalizer")
            .accessibilityHint("Bypassing preserves your band and preamp settings")
            .accessibilityIdentifier("equalizer.enabled")
            Label(model.playback.equalizerProfiles.output.displayName, systemImage: "speaker.wave.2")
                .font(.subheadline).foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            if let error = model.playback.equalizerError {
                Label(error, systemImage: "exclamationmark.triangle")
                    .font(.subheadline).foregroundStyle(.primary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    private var state: LocalizedStringResource {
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
        Menu {
            ForEach(profiles.presets) { preset in
                Button {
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
                Button("Revert unsaved changes", systemImage: "arrow.uturn.backward") { profiles.revertChanges() }
            }
            if profiles.hasSessionOverride {
                Button("Use saved output or default", systemImage: "speaker.wave.2") { profiles.clearSessionOverride() }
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
    @State private var prefersSliders = false

    var body: some View {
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
               EqualizerBand.all.contains(where: { $0.frequency >= rate / 2 }) {
                Text("Inactive bands are above this track’s render range.")
                    .font(.footnote).foregroundStyle(.secondary)
            }
        }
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

    private var gain: Double { model.playback.equalizerSettings.gains[band.id] }
    private var isInactive: Bool {
        model.playback.equalizerStatus?.sampleRate.map { band.frequency >= $0 / 2 } ?? false
    }
    private var gainBinding: Binding<Double> {
        Binding(get: { model.playback.equalizerSettings.gains[band.id] }, set: updateGain)
    }

    var body: some View {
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
                Button { updateGain(0) } label: {
                    Text("Reset").font(.caption)
                        .frame(minWidth: 44, minHeight: 44)
                        .contentShape(.rect)
                }
                    .disabled(gain == 0)
                    .accessibilityLabel("Reset \(band.label) gain")
            }
        } else {
            VStack(alignment: .leading, spacing: 5) {
                HStack(alignment: .top) {
                    VStack(alignment: .leading, spacing: 5) {
                        Text(band.label).font(.subheadline.weight(.medium).monospacedDigit())
                        Text("\(gain, specifier: "%.1f") dB").font(.subheadline.monospacedDigit())
                            .foregroundStyle(.secondary)
                    }
                    Spacer()
                    Button { updateGain(0) } label: {
                        Image(systemName: "arrow.counterclockwise").frame(width: 44, height: 44)
                            .contentShape(.rect)
                    }
                    .disabled(gain == 0)
                    .accessibilityLabel("Reset \(band.label) gain")
                }
                Slider(value: gainBinding, in: -12...12, step: 0.5)
                    .frame(minHeight: 44)
                    .disabled(isInactive)
                    .accessibilityLabel("\(band.label) gain")
                    .accessibilityValue("\(gain, specifier: "%.1f") decibels")
                    .accessibilityIdentifier("equalizer.band.\(band.id)")
                if isInactive {
                    Text("Above this track’s render range").font(.caption).foregroundStyle(.secondary)
                }
            }
        }
    }

    private func updateGain(_ gain: Double) {
        var settings = model.playback.equalizerSettings
        settings.gains[band.id] = gain
        model.playback.updateEqualizer(settings)
    }
}

@MainActor
private struct EqualizerHeadroomView: View {
    let model: AppModel
    @State private var attenuation: Double?

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text("Headroom").font(.headline)
            EqualizerPreampControl(model: model)
            Toggle("Automatic headroom", isOn: Binding(
                get: { model.playback.equalizerSettings.autoHeadroom },
                set: { enabled in
                    var settings = model.playback.equalizerSettings
                    settings.autoHeadroom = enabled
                    model.playback.updateEqualizer(settings)
                }
            ))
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
        VStack(alignment: .leading, spacing: 8) {
            LabeledContent("Preamp") {
                Text("\(model.playback.equalizerSettings.preampDB, specifier: "%.1f") dB").monospacedDigit()
            }
            Slider(value: Binding(
                get: { model.playback.equalizerSettings.preampDB },
                set: { gain in
                    var settings = model.playback.equalizerSettings
                    settings.preampDB = gain
                    model.playback.updateEqualizer(settings)
                }
            ), in: -24...0, step: 0.5)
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
    @State private var plot: EqualizerResponsePlot?

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Filter response").font(.headline)
            if sampleRate != nil, let plot {
                EqualizerResponseCanvas(plot: plot)
                    .frame(height: 190)
                    .accessibilityElement(children: .ignore)
                    .accessibilityLabel("Calculated equalizer filter response, including preamp and headroom")
                    .accessibilityValue(plot.enabled ? "Equalizer enabled" : "Bypassed, zero decibel response")
                Text("Calculated at \((plot.sampleRate / 1_000).formatted()) kHz, the playback render rate.")
                    .font(.footnote).foregroundStyle(.secondary)
            } else {
                Label("Play a track to see its filter response", systemImage: "waveform.path")
                    .font(.subheadline).foregroundStyle(.secondary)
                    .frame(minHeight: 80)
                Text("The curve uses the playback sample rate. Your settings remain editable.")
                    .font(.footnote).foregroundStyle(.secondary)
            }
        }
        .task(id: ResponseInput(settings: settings, sampleRate: sampleRate)) {
            plot = sampleRate.flatMap { EqualizerResponsePlot(settings: settings, sampleRate: $0) }
        }
    }
}

private struct EqualizerResponseCanvas: View {
    let plot: EqualizerResponsePlot
    @Environment(\.colorSchemeContrast) private var contrast

    var body: some View {
        Canvas { context, size in
            let area = CGRect(x: 34, y: 12, width: max(1, size.width - 40), height: max(1, size.height - 44))
            for level in [plot.upperDB, 0, plot.lowerDB] {
                let y = area.minY + (plot.upperDB - level) / (plot.upperDB - plot.lowerDB) * area.height
                var axis = Path()
                axis.move(to: CGPoint(x: area.minX, y: y))
                axis.addLine(to: CGPoint(x: area.maxX, y: y))
                context.stroke(axis, with: .color(.secondary.opacity(contrast == .increased ? 0.65 : 0.25)), lineWidth: 1)
                context.draw(Text("\(level, specifier: "%.0f")")
                    .font(.caption2.monospacedDigit()).foregroundStyle(.secondary),
                             at: CGPoint(x: area.minX - 8, y: y), anchor: .trailing)
            }
            for frequency in [100.0, 1_000, 10_000] where frequency < plot.upperFrequency {
                let x = area.minX + log10(frequency / 20) / log10(plot.upperFrequency / 20) * area.width
                var axis = Path()
                axis.move(to: CGPoint(x: x, y: area.minY))
                axis.addLine(to: CGPoint(x: x, y: area.maxY))
                context.stroke(axis, with: .color(.secondary.opacity(contrast == .increased ? 0.5 : 0.15)), lineWidth: 1)
                // Omit an intermediate label when it would collide with the endpoint label.
                if x > area.minX + 38, x < area.maxX - 46 {
                    let label = frequency >= 1_000 ? "\((frequency / 1_000).formatted())k" : frequency.formatted()
                    context.draw(Text(label).font(.caption2.monospacedDigit()).foregroundStyle(.secondary),
                                 at: CGPoint(x: x, y: area.maxY + 16))
                }
            }
            context.draw(Text("20 Hz").font(.caption2.monospacedDigit()).foregroundStyle(.secondary),
                         at: CGPoint(x: area.minX, y: area.maxY + 16), anchor: .leading)
            context.draw(Text("\((plot.upperFrequency / 1_000).formatted(.number.precision(.fractionLength(0...2)))) kHz")
                .font(.caption2.monospacedDigit()).foregroundStyle(.secondary),
                         at: CGPoint(x: area.maxX, y: area.maxY + 16), anchor: .trailing)
            var line = Path()
            for (index, point) in plot.points.enumerated() {
                let position = CGPoint(x: area.minX + point.x * area.width, y: area.minY + point.y * area.height)
                if index == 0 { line.move(to: position) } else { line.addLine(to: position) }
            }
            context.stroke(line, with: .color(contrast == .increased ? .primary : Prism.azure),
                           style: StrokeStyle(lineWidth: 3, lineCap: .round, lineJoin: .round))
        }
        .overlay(alignment: .topLeading) {
            Text("dB").font(.caption2).foregroundStyle(.secondary).offset(y: -8)
        }
    }
}

private struct EqualizerResponsePlot {
    let points: [CGPoint]
    let lowerDB: Double
    let upperDB: Double
    let upperFrequency: Double
    let sampleRate: Double
    let enabled: Bool

    init?(settings: EqualizerSettings, sampleRate: Double) {
        let response = settings.responseCurve(sampleRate: sampleRate)
        guard let first = response.first, let last = response.last,
              first.frequency > 0, last.frequency > first.frequency,
              response.allSatisfy({ $0.decibels.isFinite }) else { return nil }
        let lower = min(-24, floor((response.map(\.decibels).min() ?? -24) / 12) * 12)
        let upper = max(12, ceil((response.map(\.decibels).max() ?? 12) / 12) * 12)
        lowerDB = lower
        upperDB = upper
        upperFrequency = last.frequency
        self.sampleRate = sampleRate
        enabled = settings.enabled
        let width = log10(last.frequency / first.frequency)
        points = response.map {
            CGPoint(x: log10($0.frequency / first.frequency) / width,
                    y: (upper - $0.decibels) / (upper - lower))
        }
    }
}

private struct ResponseInput: Equatable {
    let settings: EqualizerSettings
    let sampleRate: Double?
}

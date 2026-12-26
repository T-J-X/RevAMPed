import SwiftUI

/// A native entry point over the process-owned route session; opening a view starts no observer.
struct MacAudioOutputMenu: View {
    let model: MacAppModel
    var presentationChanged: (@MainActor (Bool) -> Void)? = nil
    @State private var showsDetails = false

    var body: some View {
        if let routing = model.outputRouting {
            let capture = model.captureAudioOutputIntent()
            OutputDeviceMenu(snapshot: routing.snapshot,
                select: { preference, context in
                    Task { _ = await model.selectAudioOutput(preference, in: context, from: capture) }
                }, showDetails: { showsDetails = true })
                .accessibilityIdentifier("mac-choose-audio-output")
                .sheet(isPresented: $showsDetails) { MacAudioOutputPickerView(model: model) }
                .onChange(of: model.libraryPresentationID) { _, _ in showsDetails = false }
                .onChange(of: model.captureAudioOutputIntent()) { _, _ in showsDetails = false }
                .onChange(of: showsDetails) { _, visible in presentationChanged?(visible) }
                .onDisappear { presentationChanged?(false) }
        }
    }
}

struct MacAudioOutputPickerView: View {
    let model: MacAppModel
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(spacing: 0) {
            if let routing = model.outputRouting {
                let capture = model.captureAudioOutputIntent()
                OutputDevicePanel(snapshot: routing.snapshot,
                    select: { preference, context in
                        Task { _ = await model.selectAudioOutput(preference, in: context, from: capture) }
                    }, refresh: { context in
                        Task { await model.refreshAudioOutputs(in: context, from: capture) }
                    })
                    .disabled(routing.isSelectingOutput || routing.nativePresentationIsOpen)
            }
            Divider()
            MacSystemAirPlayOutputSection(model: model)
            Divider()
            HStack {
                Spacer()
                Button("Done") { dismiss() }
                    .keyboardShortcut(.cancelAction)
                    .buttonStyle(.glass)
            }
            .padding(16)
        }
        .frame(minWidth: 440, idealWidth: 520, minHeight: 420, idealHeight: 620)
        .navigationTitle("Audio Output")
        .onChange(of: model.libraryPresentationID) { _, _ in dismiss() }
        .onChange(of: model.captureAudioOutputIntent()) { _, _ in dismiss() }
    }
}

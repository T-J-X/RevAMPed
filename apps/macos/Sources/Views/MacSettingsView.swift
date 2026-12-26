import DesignSystem
import SwiftUI

struct MacSettingsView: View {
    let model: MacAppModel
    @Environment(MacAppIconController.self) private var appIconController
    @AppStorage("appearance") private var appearance = "system"
    @Environment(\.openWindow) private var openWindow
    @State private var showsOutput = false

    var body: some View {
        Form {
            Section("Appearance") {
                Picker("Appearance", selection: $appearance) {
                    Text("System").tag("system")
                    Text("Light").tag("light")
                    Text("Dark").tag("dark")
                }
                .pickerStyle(.segmented)
                .accessibilityIdentifier("appearance-picker")
                Text("RevAMPed follows your Mac’s contrast, transparency, and motion preferences.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            Section("Dock icon") {
                MacAppIconSettingsView(controller: appIconController)
            }
            Section("Sound") {
                if model.outputRouting != nil {
                    Button("Choose Audio Output", systemImage: "hifispeaker") { showsOutput = true }
                        .accessibilityIdentifier("settings-choose-output")
                }
                Button("Open Equalizer", systemImage: "slider.vertical.3") { openWindow(id: "equalizer") }
                    .accessibilityIdentifier("settings-open-equalizer")
            }
            MacSettingsVisualizerSection(model: model)
            Section("Lyrics") {
                Toggle("Find Lyrics Automatically", isOn: Binding(
                    get: { model.findsLyricsAutomatically },
                    set: { model.findsLyricsAutomatically = $0 }
                ))
                .accessibilityIdentifier("settings-automatic-lyrics")
                Text("While Lyrics is visible, look up this song’s title, artist, album and duration with LRCLIB. Saved and embedded lyrics take priority. Online results stay in memory for this session.")
                    .font(.callout)
                    .foregroundStyle(.primary)
                    .fixedSize(horizontal: false, vertical: true)
                if !model.isAutomaticLyricsConfigured {
                    Text("Automatic lyrics are unavailable right now. You can still add a TXT or LRC file in the player.")
                        .font(.callout)
                        .foregroundStyle(.primary)
                        .fixedSize(horizontal: false, vertical: true)
                        .accessibilityIdentifier("settings-lyrics-not-configured")
                }
            }
            Section("Music Library") {
                LabeledContent("Plex Account", value: model.hasLinkedPlexAccount ? "Linked to this Mac" : "Not linked")
                if let profileName = model.currentProfileDisplayName {
                    LabeledContent("Plex Profile", value: profileName)
                } else if model.isHomeProfileLocked {
                    LabeledContent("Plex Profile", value: "Choose a profile to continue")
                }
                if let server = model.servers.first(where: { $0.id == model.selectedServerID }) {
                    LabeledContent("Server", value: server.name)
                }
                if let library = model.libraries.first(where: { $0.id == model.selectedLibraryID }) {
                    LabeledContent("Library", value: library.title)
                }
                if model.isBusy || model.isHomeProfileLocked || model.connectionStage == .failed || model.connectionStage == .cancelled {
                    VStack(alignment: .leading, spacing: 6) {
                        Text(MacConnectionPresentation(model: model).title).fontWeight(.medium)
                        Text(MacConnectionPresentation(model: model).detail)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
                MacConnectionActions(model: model)
            }
            Section("About") {
                LabeledContent("RevAMPed", value: "Your personal Plex music client")
                Text("Abstract cover artwork is a placeholder. Source audio information comes from your library; output quality is reported separately.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
        .formStyle(.grouped)
        .frame(width: 480)
        .padding(.vertical, 8)
        .navigationTitle("Settings")
        .sheet(isPresented: $showsOutput) { MacAudioOutputPickerView(model: model) }
        .onChange(of: model.libraryPresentationID) { _, _ in showsOutput = false }
    }
}

@MainActor
private struct MacSettingsVisualizerSection: View {
    let model: MacAppModel
    @Environment(\.openWindow) private var openWindow
    @State private var showsPaletteControls = false

    var body: some View {
        let palette = MacVisualizerPalettePresentation(model: model)
        Section("Visualizer") {
            MacVisualizerDesignControls(preferences: model.visualizerPreferences,
                editColors: { showsPaletteControls = true })
            Text(palette.sourceDescription)
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
                .accessibilityIdentifier("settings-visualizer-colour-source")
            Text("Styles and colours are saved separately for each On This Mac library and verified Plex profile. Playlist colours apply to the playlist selected in Colours.")
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            Button("Open Now Playing", systemImage: "play.rectangle") {
                openWindow(id: "now-playing")
            }
            .accessibilityIdentifier("settings-open-now-playing")
            Button("Open Visualizer Window", systemImage: "sparkles") {
                openWindow(id: "visualizer")
            }
            .accessibilityIdentifier("settings-open-visualizer")
            Text("Start or stop the visualizer and choose Full HD or 4K in the player or visualizer window.")
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
        .accessibilityIdentifier("settings-visualizer-section")
        .sheet(isPresented: $showsPaletteControls) {
            MacVisualizerPaletteControls(model: model,
                artworkColors: palette.artwork.map { PrismVisualizerColors(artworkPalette: $0) })
                .id(model.visualizerPreferences.contextID)
        }
        .onChange(of: model.visualizerPreferences.contextID) { _, _ in
            showsPaletteControls = false
        }
        .onChange(of: model.deviceCollection.librarySessionID) { _, _ in
            showsPaletteControls = false
        }
        .onChange(of: model.selectedServerID) { _, _ in
            showsPaletteControls = false
        }
        .onChange(of: model.selectedLibraryID) { _, _ in
            showsPaletteControls = false
        }
        .onChange(of: model.remotePlaylistContext?.id) { oldID, newID in
            guard oldID != nil, oldID != newID else { return }
            showsPaletteControls = false
        }
    }
}

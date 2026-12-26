import AppIntents

struct MacPlayTrackIntent: AppIntent {
    static let title: LocalizedStringResource = "Play Song"
    static let description = IntentDescription("Play a song from your selected On This Mac library.")
    static var supportedModes: IntentModes { .foreground }
    static var allowedExecutionTargets: IntentExecutionTargets { .main }
    @Parameter(title: "Song") var track: MacMusicTrackEntity
    @Dependency private var model: MacAppModel
    static var parameterSummary: some ParameterSummary { Summary("Play \(\.$track)") }
    func perform() async throws -> some IntentResult & ProvidesDialog {
        try await model.intentPlayTrack(id: track.id, expectedContextID: track.contextID)
        return .result(dialog: "Song playback requested in RevAMPed.")
    }
}
struct MacPlayAlbumIntent: AppIntent {
    static let title: LocalizedStringResource = "Play Album"
    static let description = IntentDescription("Play an album in disc and track order from On This Mac.")
    static var supportedModes: IntentModes { .foreground }
    static var allowedExecutionTargets: IntentExecutionTargets { .main }
    @Parameter(title: "Album") var album: MacMusicAlbumEntity
    @Dependency private var model: MacAppModel
    static var parameterSummary: some ParameterSummary { Summary("Play album \(\.$album)") }
    func perform() async throws -> some IntentResult & ProvidesDialog {
        try await model.intentPlayAlbum(id: album.id, expectedContextID: album.contextID)
        return .result(dialog: "Album playback requested in RevAMPed.")
    }
}
struct MacPlayPlaylistIntent: AppIntent {
    static let title: LocalizedStringResource = "Play Playlist"
    static let description = IntentDescription("Play every playlist occurrence in order from On This Mac.")
    static var supportedModes: IntentModes { .foreground }
    static var allowedExecutionTargets: IntentExecutionTargets { .main }
    @Parameter(title: "Playlist") var playlist: MacMusicPlaylistEntity
    @Dependency private var model: MacAppModel
    static var parameterSummary: some ParameterSummary { Summary("Play playlist \(\.$playlist)") }
    func perform() async throws -> some IntentResult & ProvidesDialog {
        try await model.intentPlayDevicePlaylist(id: playlist.id, expectedContextID: playlist.contextID,
                                                expectedPlaylistSessionID: playlist.playlistSessionID)
        return .result(dialog: "Playlist playback requested in RevAMPed.")
    }
}
enum MacEqualizerIntentState: String, AppEnum {
    case enabled = "enabled", bypassed = "bypassed"
    static let typeDisplayRepresentation: TypeDisplayRepresentation = "Equalizer State"
    static let caseDisplayRepresentations: [Self: DisplayRepresentation] = [.enabled: "On", .bypassed: "Off"]
}
struct MacSetEqualizerStateIntent: AppIntent {
    static let title: LocalizedStringResource = "Set Equalizer"
    static let description = IntentDescription("Enable or bypass your current equalizer without changing its bands or preamp.")
    static var supportedModes: IntentModes { .foreground }
    static var allowedExecutionTargets: IntentExecutionTargets { .main }
    @Parameter(title: "State") var state: MacEqualizerIntentState
    @Dependency private var model: MacAppModel
    static var parameterSummary: some ParameterSummary { Summary("Turn equalizer \(\.$state)") }
    func perform() async throws -> some IntentResult & ProvidesDialog {
        let catalog = try await model.musicIntentCatalog()
        guard catalog.canSetEqualizer else { throw MacMusicIntentError.equalizerNotReady }
        try await model.intentSetEqualizerEnabled(state == .enabled, expectedContextID: catalog.contextID)
        if state == .enabled { return .result(dialog: "Equalizer set to On in RevAMPed.") }
        return .result(dialog: "Equalizer set to Off in RevAMPed.")
    }
}

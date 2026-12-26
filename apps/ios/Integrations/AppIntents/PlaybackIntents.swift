import AppIntents

struct ResumeMusicIntent: AppIntent {
    static let title: LocalizedStringResource = "Resume Music"
    static let description = IntentDescription("Resume your current RevAMPed queue in the app.")
    static var supportedModes: IntentModes { .foreground }
    static var allowedExecutionTargets: IntentExecutionTargets { .main }
    @Dependency private var bridge: IntegrationBridge

    func perform() async throws -> some IntentResult {
        do { try await bridge.resume() }
        catch let error as IntegrationError { throw error }
        catch let error as MusicIntentError { throw error }
        catch is CancellationError { throw CancellationError() }
        catch { throw IntegrationError.playbackUnavailable }
        return .result()
    }
}

struct PauseMusicIntent: AppIntent {
    static let title: LocalizedStringResource = "Pause Music"
    static let description = IntentDescription("Pause the current RevAMPed queue.")
    static var supportedModes: IntentModes { .foreground }
    static var allowedExecutionTargets: IntentExecutionTargets { .main }
    @Dependency private var bridge: IntegrationBridge

    func perform() async throws -> some IntentResult {
        do { try await bridge.pause() }
        catch let error as IntegrationError { throw error }
        catch let error as MusicIntentError { throw error }
        catch is CancellationError { throw CancellationError() }
        catch { throw IntegrationError.playbackUnavailable }
        return .result()
    }
}

struct NextTrackIntent: AppIntent {
    static let title: LocalizedStringResource = "Next Track"
    static let description = IntentDescription("Advance your current RevAMPed queue by one track.")
    static var supportedModes: IntentModes { .foreground }
    static var allowedExecutionTargets: IntentExecutionTargets { .main }
    @Dependency private var bridge: IntegrationBridge

    func perform() async throws -> some IntentResult {
        // No prompts or restartPerform errors follow the queue-changing command.
        do { try await bridge.next() }
        catch let error as IntegrationError { throw error }
        catch let error as MusicIntentError { throw error }
        catch is CancellationError { throw CancellationError() }
        catch { throw IntegrationError.playbackUnavailable }
        return .result()
    }
}

struct PreviousTrackIntent: AppIntent {
    static let title: LocalizedStringResource = "Previous Track"
    static let description = IntentDescription("Return to the previous track or restart the current track in your RevAMPed queue.")
    static var supportedModes: IntentModes { .foreground }
    static var allowedExecutionTargets: IntentExecutionTargets { .main }
    @Dependency private var bridge: IntegrationBridge

    func perform() async throws -> some IntentResult {
        do { try await bridge.previous() }
        catch let error as IntegrationError { throw error }
        catch let error as MusicIntentError { throw error }
        catch is CancellationError { throw CancellationError() }
        catch { throw IntegrationError.playbackUnavailable }
        return .result()
    }
}

struct OpenDownloadsIntent: AppIntent {
    static let title: LocalizedStringResource = "Open Offline Library"
    static let description = IntentDescription("Browse music saved to this device in RevAMPed.")
    static var supportedModes: IntentModes { .foreground }
    static var allowedExecutionTargets: IntentExecutionTargets { .main }
    @Dependency private var bridge: IntegrationBridge

    func perform() async throws -> some IntentResult {
        try await bridge.openDownloads()
        return .result()
    }
}

struct RevAMPedShortcuts: AppShortcutsProvider {
    static var appShortcuts: [AppShortcut] {
        AppShortcut(
            intent: PlayTrackIntent(),
            phrases: ["Play \(\.$track) in \(.applicationName)"],
            shortTitle: "Play Track", systemImageName: "music.note"
        )
        AppShortcut(
            intent: PlayPlaylistIntent(),
            phrases: ["Play playlist \(\.$playlist) in \(.applicationName)"],
            shortTitle: "Play Playlist", systemImageName: "music.note.list"
        )
        AppShortcut(
            intent: ResumeMusicIntent(),
            phrases: ["Resume music in \(.applicationName)"],
            shortTitle: "Resume Music", systemImageName: "play.fill"
        )
        AppShortcut(
            intent: PauseMusicIntent(),
            phrases: ["Pause music in \(.applicationName)"],
            shortTitle: "Pause Music", systemImageName: "pause.fill"
        )
        AppShortcut(
            intent: NextTrackIntent(),
            phrases: ["Next track in \(.applicationName)"],
            shortTitle: "Next Track", systemImageName: "forward.end.fill"
        )
        AppShortcut(
            intent: OpenDownloadsIntent(),
            phrases: ["Open downloads in \(.applicationName)"],
            shortTitle: "Offline Library", systemImageName: "arrow.down.circle.fill"
        )
        AppShortcut(
            intent: PlayAlbumIntent(),
            phrases: ["Play album \(\.$album) in \(.applicationName)"],
            shortTitle: "Play Album", systemImageName: "square.stack.fill"
        )
        AppShortcut(
            intent: PreviousTrackIntent(),
            phrases: ["Previous track in \(.applicationName)"],
            shortTitle: "Previous Track", systemImageName: "backward.end.fill"
        )
        AppShortcut(
            intent: EnableEqualizerIntent(),
            phrases: ["Enable equalizer in \(.applicationName)"],
            shortTitle: "Enable Equalizer", systemImageName: "slider.horizontal.3"
        )
        AppShortcut(
            intent: BypassEqualizerIntent(),
            phrases: ["Bypass equalizer in \(.applicationName)"],
            shortTitle: "Bypass Equalizer", systemImageName: "slider.horizontal.3"
        )
    }
}

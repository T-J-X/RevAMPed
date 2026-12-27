import AppIntents
import Foundation

/// Sets paused state on the app's existing playback authority.
struct MacPausePlaybackIntent: AppIntent {
    static let title: LocalizedStringResource = "Pause Playback"
    static let description = IntentDescription("Pause the current RevAMPed listening session.")
    static var supportedModes: IntentModes { .foreground }
    static var allowedExecutionTargets: IntentExecutionTargets { .main }

    @Dependency private var model: MacAppModel

    @MainActor
    func perform() async throws -> some IntentResult & ProvidesDialog {
        try Task.checkCancellation()
        await model.start()
        try Task.checkCancellation()
        try await model.intentPause()
        return .result(dialog: "Playback paused in RevAMPed.")
    }
}

/// Requests playback without reversing an already playing session on a retry.
struct MacResumePlaybackIntent: AppIntent {
    static let title: LocalizedStringResource = "Resume Playback"
    static let description = IntentDescription("Resume the current RevAMPed queue. Choose music in the app first.")
    static var supportedModes: IntentModes { .foreground }
    static var allowedExecutionTargets: IntentExecutionTargets { .main }

    @Dependency private var model: MacAppModel

    @MainActor
    func perform() async throws -> some IntentResult & ProvidesDialog {
        try Task.checkCancellation()
        await model.start()
        try Task.checkCancellation()
        try await model.intentResume()
        return .result(dialog: "Resume requested in RevAMPed.")
    }
}

/// Advances the existing queue after validating the current occurrence.
struct MacNextTrackIntent: AppIntent {
    static let title: LocalizedStringResource = "Next Track"
    static let description = IntentDescription("Advance to the next track in the current RevAMPed queue.")
    static var supportedModes: IntentModes { .foreground }
    static var allowedExecutionTargets: IntentExecutionTargets { .main }

    @Dependency private var model: MacAppModel

    @MainActor
    func perform() async throws -> some IntentResult & ProvidesDialog {
        try Task.checkCancellation()
        await model.start()
        try Task.checkCancellation()
        guard let currentEntryID = model.transport.currentEntryID else {
            throw MacPlaybackActionError.noCurrentTrack
        }
        // All validation precedes the occurrence-fenced command; no prompting
        // or restartPerform operation follows a queue change.
        try await model.intentNext(expectedCurrentEntryID: currentEntryID, stamp: model.personalQueueStamp)
        return .result(dialog: "Next track requested in RevAMPed.")
    }
}

/// Literal resources give Shortcuts useful errors without exposing server details.
extension MacPlaybackActionError: CustomLocalizedStringResourceConvertible {
    var localizedStringResource: LocalizedStringResource {
        switch self {
        case .noCurrentTrack:
            "Choose music in RevAMPed before using this action."
        case .queueChanged:
            "The current track changed. Check the queue in RevAMPed before trying again."
        case .noFollowingTrack:
            "There is no following track in the RevAMPed queue. Add more music in the app."
        }
    }
}

/// A small discoverable catalog; system indexing and voice invocation need runtime proof.
struct MacPlaybackShortcuts: AppShortcutsProvider {
    static var appShortcuts: [AppShortcut] {
        AppShortcut(intent: MacPlayTrackIntent(), phrases: ["Play \(\.$track) in \(.applicationName)"],
                    shortTitle: "Play Song", systemImageName: "music.note")
        AppShortcut(intent: MacPlayAlbumIntent(), phrases: ["Play album \(\.$album) in \(.applicationName)"],
                    shortTitle: "Play Album", systemImageName: "square.stack")
        AppShortcut(intent: MacPlayPlaylistIntent(), phrases: ["Play playlist \(\.$playlist) in \(.applicationName)"],
                    shortTitle: "Play Playlist", systemImageName: "music.note.list")
        AppShortcut(intent: MacSetEqualizerStateIntent(), phrases: ["Turn equalizer \(\.$state) in \(.applicationName)"],
                    shortTitle: "Set Equalizer", systemImageName: "slider.horizontal.3")
        AppShortcut(
            intent: MacPausePlaybackIntent(),
            phrases: ["Pause playback in \(.applicationName)"],
            shortTitle: "Pause Playback",
            systemImageName: "pause.fill"
        )
        AppShortcut(
            intent: MacResumePlaybackIntent(),
            phrases: ["Resume playback in \(.applicationName)"],
            shortTitle: "Resume Playback",
            systemImageName: "play.fill"
        )
        AppShortcut(
            intent: MacNextTrackIntent(),
            phrases: ["Next track in \(.applicationName)"],
            shortTitle: "Next Track",
            systemImageName: "forward.end.fill"
        )
    }
}

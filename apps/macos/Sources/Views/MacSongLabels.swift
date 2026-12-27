import RevAMPedDomain
import SwiftUI

/// Uses the app's configured defaults suite, including isolated design studies.
struct MacSongLabelSettings: DynamicProperty {
    @AppStorage(MusicLabelPreferences.explicitKey) var explicit = true
    @AppStorage(MusicLabelPreferences.qualityKey) var quality = false
    @AppStorage(MusicLabelPreferences.codecKey) var codec = false
    @Environment(\.locale) private var locale

    @MainActor func personalLine(for track: Track, source: AudioQuality?) -> String {
        let preferences = MusicLabelPreferences(showExplicit: explicit, showQuality: quality, showCodec: codec)
        let facts = preferences.labels(advisory: track.advisory, source: source, locale: locale)
        return [facts.explicit ? "Explicit" : nil, facts.sourceText].compactMap { $0 }.joined(separator: " · ")
    }

    @MainActor func line(for track: Track, model: MacAppModel) -> String {
        let preferences = MusicLabelPreferences(showExplicit: explicit, showQuality: quality, showCodec: codec)
        return model.songLabels(for: track, preferences: preferences, locale: locale)?.line ?? ""
    }
}

struct MacSongLabelLine: View {
    let model: MacAppModel
    let track: Track
    var compact = false
    var onPlayer = false
    var settings = MacSongLabelSettings()

    var body: some View {
        let detail = settings.line(for: track, model: model)
        if !detail.isEmpty {
            Text(verbatim: detail)
                .font(.caption.weight(.medium))
                .foregroundStyle(onPlayer ? Color.primary : Color.secondary)
                .lineLimit(compact ? 1 : nil)
                .fixedSize(horizontal: false, vertical: !compact)
                .help(detail)
                .accessibilityLabel(detail)
                .accessibilityIdentifier("music.inlineLabels")
        }
    }
}

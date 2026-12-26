import SwiftUI
import DesignSystem

/// Compact source identity and real device-import actions. The caller owns import admission and presentation.
@MainActor
struct DeviceLibraryHero: View {
    let totalCount: Int
    let playableCount: Int
    let isImporting: Bool
    let canAddMusic: Bool
    let showsImportResults: Bool
    let addMusic: () -> Void
    let showImportResults: () -> Void
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @Environment(\.colorSchemeContrast) private var contrast

    init(
        totalCount: Int,
        playableCount: Int,
        isImporting: Bool,
        canAddMusic: Bool,
        showsImportResults: Bool,
        addMusic: @escaping () -> Void,
        showImportResults: @escaping () -> Void
    ) {
        self.totalCount = totalCount
        self.playableCount = playableCount
        self.isImporting = isImporting
        self.canAddMusic = canAddMusic
        self.showsImportResults = showsImportResults
        self.addMusic = addMusic
        self.showImportResults = showImportResults
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            DeviceLibraryHeroSummary(totalCount: totalCount, playableCount: playableCount)
            if !reduceTransparency && contrast != .increased {
                PrismRibbon(isAnimated: false)
                    .frame(height: 6)
                    .padding(.horizontal, 12)
                    .clipped()
                    .allowsHitTesting(false)
            }
            DeviceLibraryHeroActions(
                isImporting: isImporting,
                canAddMusic: canAddMusic,
                showsImportResults: showsImportResults,
                addMusic: addMusic,
                showImportResults: showImportResults
            )
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("library.device.hero")
    }
}

private struct DeviceLibraryHeroSummary: View {
    let totalCount: Int
    let playableCount: Int
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    var body: some View {
        if dynamicTypeSize.isAccessibilitySize {
            verticalSummary
        } else {
            ViewThatFits(in: .horizontal) {
                HStack(alignment: .firstTextBaseline, spacing: 12) {
                    DeviceLibraryHeroTitle()
                        .fixedSize(horizontal: true, vertical: false)
                    DeviceLibraryHeroAvailability(totalCount: totalCount, playableCount: playableCount)
                        .fixedSize(horizontal: true, vertical: false)
                }
                verticalSummary
            }
        }
    }

    private var verticalSummary: some View {
        VStack(alignment: .leading, spacing: 5) {
            DeviceLibraryHeroTitle()
            DeviceLibraryHeroAvailability(totalCount: totalCount, playableCount: playableCount)
        }
    }
}

private struct DeviceLibraryHeroTitle: View {
    var body: some View {
        Text("On this device")
            .font(.headline)
            .fixedSize(horizontal: false, vertical: true)
            .accessibilityAddTraits(.isHeader)
    }
}

private struct DeviceLibraryHeroAvailability: View {
    let totalCount: Int
    let playableCount: Int

    var body: some View {
        Group {
            if totalCount == 0 {
                Text("Add your originals from Files.")
            } else if totalCount == 1 {
                Text("1 track · \(playableCount) playable",
                     comment: "Registered device-library track count and count of originals currently available to play.")
            } else {
                Text("\(totalCount) tracks · \(playableCount) playable",
                     comment: "Registered device-library track count and count of originals currently available to play.")
            }
        }
        .font(.footnote)
        .monospacedDigit()
        .foregroundStyle(Prism.secondaryText)
        .fixedSize(horizontal: false, vertical: true)
        .accessibilityIdentifier("library.device.hero.availability")
    }
}

private struct DeviceLibraryHeroActions: View {
    let isImporting: Bool
    let canAddMusic: Bool
    let showsImportResults: Bool
    let addMusic: () -> Void
    let showImportResults: () -> Void
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    var body: some View {
        GlassEffectContainer(spacing: 8) {
            Group {
                if dynamicTypeSize.isAccessibilitySize {
                    verticalActions
                } else {
                    ViewThatFits(in: .horizontal) {
                        HStack(spacing: 8) {
                            addButton.fixedSize(horizontal: true, vertical: false)
                            if showsImportResults {
                                resultsButton.fixedSize(horizontal: true, vertical: false)
                            }
                        }
                        verticalActions
                    }
                }
            }
        }
    }

    private var verticalActions: some View {
        VStack(alignment: .leading, spacing: 8) {
            addButton
            if showsImportResults { resultsButton }
        }
    }

    private var addButton: some View {
        Button(action: addMusic) {
            let title: LocalizedStringKey = isImporting ? "Importing…" : "Add Music"
            Label(title, systemImage: "plus")
                .frame(minHeight: 44)
                .fixedSize(horizontal: false, vertical: true)
                .contentShape(.rect)
        }
        .buttonStyle(.glassProminent)
        .controlSize(.regular)
        .disabled(!canAddMusic || isImporting)
        .accessibilityLabel("Add Music")
        .accessibilityHint(isImporting
            ? Text("An import is already in progress.")
            : canAddMusic
                ? Text("Choose music files to add to this device.")
                : Text("Music import is currently unavailable."))
        .accessibilityIdentifier("library.device.import.add")
    }

    private var resultsButton: some View {
        Button(action: showImportResults) {
            let title: LocalizedStringKey = isImporting ? "Import activity" : "Import results"
            Label(title, systemImage: "tray")
                .foregroundStyle(.primary)
                .frame(minHeight: 44)
                .fixedSize(horizontal: false, vertical: true)
                .contentShape(.rect)
        }
        .buttonStyle(.glass)
        .controlSize(.regular)
        .tint(Color.primary)
        .accessibilityIdentifier("library.device.import.activity")
    }
}

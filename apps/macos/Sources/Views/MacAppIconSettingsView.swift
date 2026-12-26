import DesignSystem
import ImageIO
import SwiftUI

/// Dock-only Settings content. Every window consumes the one app-owned controller.
struct MacAppIconSettingsView: View {
    @Bindable var controller: MacAppIconController
    var bundle: Bundle = .main

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text("Changes the Dock icon while RevAMPed is running. Finder and the app file keep Prism Pulse.")
                .font(.callout)
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 112), spacing: 12)], spacing: 12) {
                ForEach(PrismAppIconChoice.allCases) { choice in
                    Button { controller.choose(choice) } label: {
                        VStack(spacing: 8) {
                            MacAppIconPreview(resourceName: choice.previewResourceName, bundle: bundle)
                                .id(bundle.bundleURL)
                                .frame(width: 64, height: 64)
                                .clipShape(.rect(cornerRadius: 14))
                                .accessibilityHidden(true)
                            Text(choice.displayName).font(.callout.weight(.medium))
                                .fixedSize(horizontal: false, vertical: true)
                            choiceState(choice).font(.caption)
                        }
                        .foregroundStyle(.primary)
                        .frame(maxWidth: .infinity, minHeight: 120)
                        .padding(8)
                    }
                    .buttonStyle(.glass)
                    .buttonBorderShape(.roundedRectangle(radius: 18))
                    .disabled(controller.isApplying)
                    .accessibilityLabel(Text(choice.displayName))
                    .accessibilityValue(choiceState(choice))
                    .accessibilityIdentifier("dock-icon.choice.\(choice.rawValue)")
                }
            }
            if let choice = controller.currentChoice {
                Label("Applied to the Dock: \(choice.displayName)", systemImage: "checkmark.circle")
                    .font(.callout)
            } else {
                Text("No Dock choice has been applied in this session.").font(.callout)
            }
            if let issue = controller.issue {
                switch issue {
                case .invalidSavedChoice:
                    Text("The saved choice is unavailable. Prism Pulse is being used; choose an icon to replace that preference.")
                        .font(.callout)
                case .unavailableResource:
                    Text("This icon’s bundled resources couldn’t be opened. The current Dock icon and saved preference are unchanged.")
                        .font(.callout)
                }
            }
            HStack {
                Button("Apply Dock Icon") { controller.applyDraft() }
                    .buttonStyle(.glassProminent)
                    .disabled(!controller.canApply)
                    .accessibilityIdentifier("dock-icon.apply")
                Button("Cancel", role: .cancel) { controller.cancelDraft() }
                    .buttonStyle(.glass)
                    .disabled(controller.isApplying || controller.draftChoice == nil)
                    .accessibilityIdentifier("dock-icon.cancel-draft")
            }
        }
        .foregroundStyle(.primary)
        .accessibilityIdentifier("dock-icon.settings")
        .task { controller.refreshAvailability() }
    }

    private func choiceState(_ choice: PrismAppIconChoice) -> Text {
        if controller.currentChoice == choice { return Text("Current Dock icon") }
        if !controller.availableChoices.contains(choice) { return Text("Unavailable in this build") }
        if controller.draftChoice == choice { return Text("Selected, not applied") }
        return Text("Choose icon")
    }
}

/// The six immutable preview cells retain their own small decoded image across redraws.
private struct MacAppIconPreview: View {
    let resourceName: String
    let bundle: Bundle
    @State private var thumbnail: CGImage?
    @State private var hasLoaded = false

    var body: some View {
        Group {
            if let thumbnail {
                Image(decorative: thumbnail, scale: 1).resizable().scaledToFit()
            } else if hasLoaded {
                Text("Preview unavailable").font(.caption).multilineTextAlignment(.center)
            } else {
                ProgressView()
            }
        }
        .task(id: resourceName) {
            guard !hasLoaded else { return }
            guard let url = bundle.url(forResource: resourceName, withExtension: "png") else {
                hasLoaded = true
                return
            }
            let worker = Task.detached(priority: .utility) { Self.loadThumbnail(at: url) }
            let image = await withTaskCancellationHandler { await worker.value } onCancel: { worker.cancel() }
            guard !Task.isCancelled else { return }
            thumbnail = image
            hasLoaded = true
        }
    }

    nonisolated private static func loadThumbnail(at url: URL) -> CGImage? {
        guard !Task.isCancelled,
              let values = try? url.resourceValues(forKeys: [.fileSizeKey, .isRegularFileKey]),
              values.isRegularFile == true, let bytes = values.fileSize, bytes > 0, bytes <= 1_048_576,
              let source = CGImageSourceCreateWithURL(url as CFURL, [kCGImageSourceShouldCache: false] as CFDictionary),
              CGImageSourceGetCount(source) == 1,
              let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let width = properties[kCGImagePropertyPixelWidth] as? NSNumber,
              let height = properties[kCGImagePropertyPixelHeight] as? NSNumber,
              width.intValue > 0, height.intValue > 0, width.intValue <= 1_024, height.intValue <= 1_024,
              !Task.isCancelled else { return nil }
        let image = CGImageSourceCreateThumbnailAtIndex(source, 0, [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: 256,
            kCGImageSourceShouldCacheImmediately: true
        ] as CFDictionary)
        return Task.isCancelled ? nil : image
    }
}

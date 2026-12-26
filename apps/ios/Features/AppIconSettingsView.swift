import DesignSystem
import ImageIO
import SwiftUI

/// Settings content only; the app entry owns the controller and its native request lifetime.
struct AppIconSettingsView: View {
    @Bindable var controller: AppIconController
    var bundle: Bundle = .main
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    private var columns: [GridItem] {
        [GridItem(.adaptive(minimum: dynamicTypeSize.isAccessibilitySize ? 220 : 112), spacing: 12)]
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text("Choose your RevAMPed app icon.")
            LazyVGrid(columns: columns, spacing: 12) {
                ForEach(PrismAppIconChoice.allCases) { choice in
                    Button { controller.choose(choice) } label: {
                        VStack(spacing: 8) {
                            AppIconPreview(resourceName: choice.previewResourceName, bundle: bundle)
                                .id(bundle.bundleURL)
                                .frame(width: 72, height: 72)
                                .clipShape(.rect(cornerRadius: 16))
                                .accessibilityHidden(true)
                            Text(choice.displayName).font(.callout.weight(.medium))
                                .fixedSize(horizontal: false, vertical: true)
                            choiceState(choice).font(.caption)
                        }
                        .foregroundStyle(.primary)
                        .frame(maxWidth: .infinity, minHeight: 128)
                        .padding(8)
                    }
                    .buttonStyle(.glass)
                    .buttonBorderShape(.roundedRectangle(radius: 18))
                    .disabled(controller.isPending)
                    .accessibilityLabel(Text(choice.displayName))
                    .accessibilityValue(choiceState(choice))
                    .accessibilityIdentifier("app-icon.choice.\(choice.rawValue)")
                }
            }
            if let choice = controller.currentChoice {
                Label("Current: \(choice.displayName)", systemImage: "checkmark.circle")
                    .font(.callout)
            } else if controller.hasReconciled {
                Text("The current system icon is not one of these choices.").font(.callout)
            } else {
                Text("Checking the current icon…").font(.callout)
            }
            if controller.isPending {
                ProgressView("Changing the app icon…")
                Text("You can close Settings while the system finishes.").font(.caption)
            } else {
                if let issue = controller.issue { issueText(issue).font(.callout) }
                else if controller.hasReconciled && !controller.supportsAlternateIcons {
                    Text("This app currently can’t change its icon.").font(.callout)
                }
                HStack {
                    Button("Apply Icon") { controller.applyDraft() }
                        .buttonStyle(.glassProminent)
                        .disabled(!controller.canApply)
                        .accessibilityIdentifier("app-icon.apply")
                    Button("Cancel", role: .cancel) { controller.cancelDraft() }
                        .buttonStyle(.glass)
                        .disabled(controller.draftChoice == nil)
                        .accessibilityIdentifier("app-icon.cancel-draft")
                }
            }
        }
        .foregroundStyle(.primary)
        .accessibilityIdentifier("app-icon.settings")
        .task { controller.reconcile() }
        .onChange(of: scenePhase) { _, phase in
            if phase == .active { controller.reconcile() }
        }
    }

    private func choiceState(_ choice: PrismAppIconChoice) -> Text {
        if controller.pendingChoice == choice { return Text("Changing…") }
        if controller.currentChoice == choice { return Text("Current icon") }
        if controller.hasReconciled && !controller.availableChoices.contains(choice) { return Text("Unavailable in this build") }
        if controller.draftChoice == choice { return Text("Selected, not applied") }
        return Text("Choose icon")
    }

    private func issueText(_ issue: AppIconController.Issue) -> Text {
        switch issue {
        case .unsupported: Text("This app currently can’t change its icon.")
        case .inactive: Text("Return to RevAMPed, then apply your icon.")
        case .unavailableResource: Text("This icon’s bundled resources are unavailable. Your current icon is unchanged.")
        case .changeFailed: Text("The system couldn’t change the icon. Your current icon is shown above; you can try again.")
        case .unconfirmedChange: Text("The system hasn’t confirmed this icon. Your current icon is shown above; you can try again.")
        }
    }
}

/// A stable cell owns one bounded thumbnail; controller changes do not re-read the PNG.
private struct AppIconPreview: View {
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

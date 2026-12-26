import DesignSystem
import Foundation
import Observation
#if canImport(AppKit)
import AppKit
import ImageIO
#endif

/// One app-owned Dock preference. It never writes a Finder icon or mutates the signed bundle.
@MainActor @Observable
final class MacAppIconController {
    enum Issue: Equatable { case invalidSavedChoice, unavailableResource }

    @MainActor
    struct Native {
        let hasPreview: (PrismAppIconChoice) -> Bool
        let canResolve: (PrismAppIconChoice) -> Bool
        /// True means the synchronous native assignment succeeded, not a visually verified Dock.
        let apply: (PrismAppIconChoice) -> Bool

        #if canImport(AppKit)
        /// No NSApplication singleton is accessed until the returned apply closure is invoked.
        static func live(bundle: Bundle = .main) -> Self {
            .init(hasPreview: { bundle.url(forResource: $0.previewResourceName, withExtension: "png") != nil },
                  canResolve: { choice in
                      guard let name = choice.dockIconResourceName else { return true }
                      return bundle.url(forResource: name, withExtension: "icns") != nil
                  },
                  apply: { choice in
                      guard let name = choice.dockIconResourceName else {
                          NSApplication.shared.applicationIconImage = nil
                          return true
                      }
                      guard let url = bundle.url(forResource: name, withExtension: "icns"),
                            let image = dockPresentationImage(at: url) else { return false }
                      NSApplication.shared.applicationIconImage = image
                      return true
                  })
        }

        /// Decodes only a bounded bundled ICNS representation before preparing the Dock image.
        /// No application singleton or native assignment is needed to validate this path.
        static func dockPresentationImage(at url: URL) -> NSImage? {
            guard url.isFileURL,
                  let values = try? url.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey]),
                  values.isRegularFile == true, let bytes = values.fileSize,
                  bytes > 0, bytes <= 16 * 1_024 * 1_024,
                  let source = CGImageSourceCreateWithURL(url as CFURL,
                    [kCGImageSourceShouldCache: false] as CFDictionary),
                  let type = CGImageSourceGetType(source), type as String == "com.apple.icns" else { return nil }
            let count = CGImageSourceGetCount(source)
            guard (1...16).contains(count) else { return nil }
            var bestIndex = 0
            var bestWidth = 0
            for index in 0..<count {
                guard let properties = CGImageSourceCopyPropertiesAtIndex(source, index, nil) as? [CFString: Any],
                      let width = properties[kCGImagePropertyPixelWidth] as? Int,
                      let height = properties[kCGImagePropertyPixelHeight] as? Int,
                      width > 0, width == height, width <= 1_024 else { return nil }
                if width > bestWidth { bestIndex = index; bestWidth = width }
            }
            guard let original = CGImageSourceCreateImageAtIndex(source, bestIndex,
                    [kCGImageSourceShouldCacheImmediately: true] as CFDictionary),
                  let presented = roundedDockImage(from: original) else { return nil }
            return NSImage(cgImage: presented, size: NSSize(width: 1_024, height: 1_024))
        }

        /// A single immutable raster preserves the whole mark within an inset native rounded tile.
        /// The transparent exterior is presentation only; bundled icon bytes remain untouched.
        static func roundedDockImage(from original: CGImage) -> CGImage? {
            guard original.width > 0, original.width == original.height, original.width <= 1_024,
                  let colorSpace = original.colorSpace?.model == .rgb
                    ? original.colorSpace : CGColorSpace(name: CGColorSpace.sRGB),
                  let context = CGContext(data: nil, width: 1_024, height: 1_024,
                    bitsPerComponent: 8, bytesPerRow: 1_024 * 4, space: colorSpace,
                    bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue | CGBitmapInfo.byteOrder32Big.rawValue)
                  else { return nil }
            let canvas = CGRect(x: 0, y: 0, width: 1_024, height: 1_024)
            let tile = canvas.insetBy(dx: canvas.width * 0.1, dy: canvas.height * 0.1)
            let radius = tile.width * 0.22
            context.clear(canvas)
            context.addPath(CGPath(roundedRect: tile, cornerWidth: radius, cornerHeight: radius, transform: nil))
            context.clip()
            context.interpolationQuality = .high
            context.draw(original, in: tile)
            return context.makeImage()
        }
        #endif
    }

    static let preferenceKey = "revamped.appIconChoice.v1"
    private(set) var currentChoice: PrismAppIconChoice?
    private(set) var draftChoice: PrismAppIconChoice?
    private(set) var isApplying = false
    private(set) var hasHandledLaunch = false
    private(set) var previewChoices: Set<PrismAppIconChoice> = []
    private(set) var availableChoices: Set<PrismAppIconChoice> = []
    private(set) var issue: Issue?
    @ObservationIgnored private let defaults: UserDefaults
    @ObservationIgnored private let native: Native

    init(defaults: UserDefaults, native: Native) {
        self.defaults = defaults
        self.native = native
    }

    var canApply: Bool {
        guard !isApplying, let draftChoice else { return false }
        return draftChoice == currentChoice || availableChoices.contains(draftChoice)
    }

    func refreshAvailability() {
        previewChoices = Set(PrismAppIconChoice.allCases.filter(native.hasPreview))
        availableChoices = Set(previewChoices.filter(native.canResolve))
        if let draftChoice, !isApplying {
            if draftChoice == currentChoice { issue = nil }
            else if !availableChoices.contains(draftChoice) { issue = .unavailableResource }
            else if issue == .unavailableResource { issue = nil }
        }
    }

    /// Called once by the existing app delegate, after validated production/study/QA composition.
    /// Music storage/auth startup and opening Settings are not prerequisites or duplicate triggers.
    @discardableResult
    func applySavedChoiceAtLaunch() -> Bool {
        guard !hasHandledLaunch, !isApplying else { return false }
        hasHandledLaunch = true
        let saved = defaults.object(forKey: Self.preferenceKey)
        let recognized = (saved as? String).flatMap(PrismAppIconChoice.init(rawValue:))
        let invalid = saved != nil && recognized == nil
        let choice = recognized ?? .prismPulse
        refreshAvailability()
        isApplying = true
        defer { isApplying = false }
        guard native.canResolve(choice), native.apply(choice) else {
            draftChoice = recognized
            issue = .unavailableResource
            return false
        }
        currentChoice = choice
        issue = invalid ? .invalidSavedChoice : nil
        return true
    }

    @discardableResult
    func choose(_ choice: PrismAppIconChoice) -> Bool {
        guard !isApplying else { return false }
        draftChoice = choice
        issue = nil
        refreshAvailability()
        return true
    }

    @discardableResult
    func cancelDraft() -> Bool {
        guard !isApplying else { return false }
        draftChoice = nil
        issue = nil
        return true
    }

    @discardableResult
    func applyDraft() -> Bool {
        guard !isApplying, let choice = draftChoice else { return false }
        refreshAvailability()
        guard choice == currentChoice || availableChoices.contains(choice) else { issue = .unavailableResource; return false }
        isApplying = true
        defer { isApplying = false }
        if choice != currentChoice {
            guard native.apply(choice) else { issue = .unavailableResource; return false }
            currentChoice = choice
        }
        defaults.set(choice.rawValue, forKey: Self.preferenceKey)
        draftChoice = nil
        issue = nil
        return true
    }
}

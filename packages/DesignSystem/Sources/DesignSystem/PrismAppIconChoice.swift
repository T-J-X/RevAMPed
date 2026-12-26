import Foundation

/// Stable branding choices, independent of music accounts, libraries and artwork palettes.
public enum PrismAppIconChoice: String, CaseIterable, Codable, Identifiable, Sendable {
    case prismPulse = "prism-pulse", aurora, ember, midnight, pearl, electric

    public var id: String { rawValue }
    public var displayName: String {
        switch self {
        case .prismPulse: "Prism Pulse"
        case .aurora: "Aurora"
        case .ember: "Ember"
        case .midnight: "Midnight"
        case .pearl: "Pearl"
        case .electric: "Electric"
        }
    }
    /// UIKit's primary icon uses nil; the other names must be emitted by the actual app bundle.
    public var alternateIconName: String? {
        switch self {
        case .prismPulse: nil
        case .aurora: "PrismAurora"
        case .ember: "PrismEmber"
        case .midnight: "PrismMidnight"
        case .pearl: "PrismPearl"
        case .electric: "PrismElectric"
        }
    }
    public var previewResourceName: String { "icon-\(rawValue)-preview" }
    /// The primary Dock choice resets AppKit to the existing compiled app icon.
    public var dockIconResourceName: String? { self == .prismPulse ? nil : "icon-\(rawValue)" }

    /// An unrecognized nonnil system name remains unknown, rather than pretending to be primary.
    public static func choice(forAlternateIconName name: String?) -> Self? {
        allCases.first { $0.alternateIconName == name }
    }
}

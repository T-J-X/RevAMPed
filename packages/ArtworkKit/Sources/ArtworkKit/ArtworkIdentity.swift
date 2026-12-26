import CryptoKit
import Foundation
import RevAMPedDomain

/// Internal cache identity never contains authorization or connection addresses.
struct ArtworkIdentity: Hashable, Sendable {
    let accountDirectory: String
    let resource: String
    let pixelSize: Int
    let localOwner: String?
    let localRevision: String?
    var filename: String { resource + "-" + String(pixelSize) + ".png" }

    init?(track: Track, pixelSize: Int) {
        guard let path = track.artworkPath,
              Self.isSafeResourcePath(path),
              !track.id.account.isEmpty, !track.id.server.isEmpty else { return nil }
        self.pixelSize = min(max(pixelSize, 32), ArtworkDecoder.maximumThumbnailDimension)
        accountDirectory = Self.digest(["account-v1", track.id.account])
        resource = Self.digest(["thumbnail-v1", track.id.account, track.id.server, path])
        localOwner = nil
        localRevision = nil
    }

    init(local: LocalArtworkIdentity, pixelSize: Int) {
        self.pixelSize = min(max(pixelSize, 32), ArtworkDecoder.maximumThumbnailDimension)
        accountDirectory = local.libraryDirectory
        resource = Self.digest(["device-thumbnail-v1", local.libraryID.uuidString, local.recordingID.uuidString, local.artworkRevision])
        localOwner = local.retentionDirectory
        localRevision = local.artworkRevision
    }

    static func accountDirectory(for account: String) -> String { digest(["account-v1", account]) }

    static func retentionDirectory(for track: Track) -> String {
        digest(["retention-v1", track.id.account, track.id.server, track.id.library, track.id.key])
    }

    static func isSafeResourcePath(_ path: String) -> Bool {
        guard path.hasPrefix("/"), !path.hasPrefix("//"),
              !path.contains("\\"),
              !path.unicodeScalars.contains(where: { CharacterSet.controlCharacters.contains($0) }),
              let components = URLComponents(string: path),
              components.scheme == nil, components.host == nil,
              components.query == nil, components.fragment == nil,
              !components.path.hasPrefix("//"), !components.path.contains("\\") else { return false }
        return !components.path.split(separator: "/").contains(where: { $0 == "." || $0 == ".." })
    }

    static func digest(_ fields: [String]) -> String {
        // Length-prefix each field so embedded separators cannot alias another identity.
        var input = Data()
        for field in fields {
            let bytes = Data(field.utf8)
            input.append(contentsOf: String(bytes.count).utf8)
            input.append(0)
            input.append(bytes)
        }
        return SHA256.hash(data: input).map { String(format: "%02x", $0) }.joined()
    }
}

struct ArtworkOrigin: Equatable, Sendable {
    let host: String
    let port: Int

    init?(_ url: URL) {
        guard let components = URLComponents(url: url, resolvingAgainstBaseURL: false),
              components.scheme?.lowercased() == "https",
              let host = components.host, !host.isEmpty,
              components.user == nil, components.password == nil,
              components.fragment == nil,
              components.query == nil else { return nil }
        self.host = host.lowercased()
        port = components.port ?? 443
        guard (1...65535).contains(port) else { return nil }
    }

    func allows(_ url: URL) -> Bool { ArtworkOrigin(url) == self }
}

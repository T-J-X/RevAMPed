import Foundation
import RevAMPedDomain

struct HTTPResult: Sendable {
    let data: Data
    let status: Int
    let headers: [String: String]
}

protocol PlexTransport: Sendable {
    func send(_ request: URLRequest, maximumBytes: Int) async throws -> HTTPResult
}

/// Never forwards requests or credentials to a redirect destination.
final class NoRedirectDelegate: NSObject, URLSessionTaskDelegate {
    func urlSession(_ session: URLSession, task: URLSessionTask,
                    willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest) async -> URLRequest? { nil }
}

struct SecureTransport: PlexTransport {
    private let session: URLSession

    init() {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.urlCache = nil
        configuration.httpCookieStorage = nil
        configuration.httpShouldSetCookies = false
        configuration.timeoutIntervalForRequest = 20
        configuration.timeoutIntervalForResource = 45
        configuration.httpMaximumConnectionsPerHost = 4
        session = URLSession(configuration: configuration, delegate: NoRedirectDelegate(), delegateQueue: nil)
    }

    func send(_ request: URLRequest, maximumBytes: Int = 8 * 1_024 * 1_024) async throws -> HTTPResult {
        guard let url = request.url else { throw MusicError.unsafeURL }
        try SecureOrigin.validate(url)
        do {
            let (bytes, response) = try await session.bytes(for: request)
            defer { bytes.task.cancel() }
            guard let response = response as? HTTPURLResponse,
                  let finalURL = response.url,
                  SecureOrigin.matches(url, finalURL) else { throw MusicError.unsafeURL }
            guard !(300...399).contains(response.statusCode) else { throw MusicError.unsafeURL }
            guard response.expectedContentLength <= maximumBytes else { throw MusicError.invalidResponse }
            var data = Data()
            data.reserveCapacity(min(maximumBytes, max(0, Int(response.expectedContentLength))))
            for try await byte in bytes {
                guard data.count < maximumBytes else { throw MusicError.invalidResponse }
                data.append(byte)
            }
            try Task.checkCancellation()
            var headers: [String: String] = [:]
            for (key, value) in response.allHeaderFields {
                if let key = key as? String { headers[key.lowercased()] = String(describing: value) }
            }
            return HTTPResult(data: data, status: response.statusCode, headers: headers)
        } catch is CancellationError {
            throw CancellationError()
        } catch let error as MusicError {
            throw error
        } catch {
            if Task.isCancelled { throw CancellationError() }
            // URLSession errors may contain credential-bearing URLs in userInfo.
            throw MusicError.serverUnavailable
        }
    }
}

enum SecureOrigin {
    static func validate(_ url: URL) throws {
        guard url.scheme?.lowercased() == "https", let host = url.host, !host.isEmpty,
              url.user == nil, url.password == nil, url.fragment == nil,
              url.port.map({ (1...65_535).contains($0) }) ?? true else { throw MusicError.unsafeURL }
    }

    static func matches(_ lhs: URL, _ rhs: URL) -> Bool {
        lhs.scheme?.lowercased() == rhs.scheme?.lowercased()
            && lhs.host?.lowercased() == rhs.host?.lowercased()
            && (lhs.port ?? 443) == (rhs.port ?? 443)
    }

    static func resolve(_ path: String, on base: URL) throws -> URL {
        try validate(base)
        guard path.count <= 8_192, !path.hasPrefix("//"),
              !path.contains("\\"), !path.unicodeScalars.contains(where: { CharacterSet.controlCharacters.contains($0) }),
              let resolved = URL(string: path, relativeTo: base)?.absoluteURL else { throw MusicError.unsafeURL }
        try validate(resolved)
        guard !resolved.path.split(separator: "/").contains(where: { $0 == "." || $0 == ".." || $0.contains("\\") }) else { throw MusicError.unsafeURL }
        guard matches(base, resolved) else { throw MusicError.unsafeURL }
        let query = URLComponents(url: resolved, resolvingAgainstBaseURL: false)?.queryItems ?? []
        guard !query.contains(where: { item in
            ["x-plex-token", "devicejwt", "auth_token", "authtoken"].contains(item.name.lowercased())
        }) else { throw MusicError.unsafeURL }
        return resolved
    }

    static func endpoint(_ base: URL, path: String, query: [URLQueryItem] = []) throws -> URL {
        let url = try resolve(path, on: base)
        guard var components = URLComponents(url: url, resolvingAgainstBaseURL: false) else { throw MusicError.unsafeURL }
        let items = (components.queryItems ?? []) + query
        components.queryItems = items.isEmpty ? nil : items
        guard let result = components.url else { throw MusicError.unsafeURL }
        return result
    }
}

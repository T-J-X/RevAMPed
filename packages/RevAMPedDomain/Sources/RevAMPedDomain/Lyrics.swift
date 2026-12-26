import Foundation

/// Lyrics belong to one exact account-scoped recording and media representation.
public struct LyricsRecording: Codable, Hashable, Sendable {
    public let mediaID: MediaID
    public let sourcePartID: String

    public init(mediaID: MediaID, sourcePartID: String) {
        self.mediaID = mediaID
        self.sourcePartID = sourcePartID
    }

    /// Requires bounded opaque identifiers, never connection URLs or credentials.
    public var isValid: Bool {
        [mediaID.account, mediaID.server, mediaID.library, mediaID.key, sourcePartID].allSatisfy {
            !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && $0.utf8.count <= 1_024
                && !$0.contains("://") && !$0.unicodeScalars.contains { CharacterSet.controlCharacters.contains($0) }
        }
    }
}

/// Supported supplied text formats; no timing is inferred for plain lyrics.
public enum LyricsFormat: String, Codable, CaseIterable, Hashable, Sendable {
    case plain, lrc
}

/// Actual local provenance; an imported filename or authenticated URL is never retained.
public enum LyricsSource: String, Codable, Hashable, Sendable {
    case userImport, embedded
}

/// A supplied line or one occurrence of a repeated LRC cue.
public struct LyricsLine: Identifiable, Hashable, Sendable {
    /// Source occurrence order, stable across reparsing the same text.
    public let id: Int
    public let text: String
    /// Seconds from the recording's start; nil for plain text.
    public let startTime: Double?
}

/// Validated supplied lyrics. Persist raw text and reparse rather than trusting saved cue arrays.
public struct LyricsDocument: Equatable, Sendable {
    public let recording: LyricsRecording
    public let source: LyricsSource
    public let format: LyricsFormat
    public let rawText: String
    public let lines: [LyricsLine]
    /// Supplied LRC tags are informational and do not prove recording/edition matching.
    public let metadata: [String: String]
    public var isTimed: Bool { format == .lrc }

    /// All cues at the latest supplied timestamp, until the next supplied cue.
    /// Plain text and invalid/before-first playback positions have no active cues.
    public func activeCues(at position: Double) -> [LyricsLine] {
        LyricsParser.activeCues(in: lines, isTimed: isTimed, at: position)
    }
}

/// Bounded, sanitized parsing errors; supplied text is never interpolated into diagnostics.
public enum LyricsError: Error, Equatable, Sendable, LocalizedError {
    case invalidRecording, inputTooLarge, invalidEncoding, invalidText, emptyLyrics
    case tooManyLines, tooManyCues
    case malformedLRC(line: Int), timestampOutOfRange(line: Int)

    public var errorDescription: String? {
        switch self {
        case .invalidRecording: "Lyrics require a valid recording and source part."
        case .inputTooLarge: "The supplied lyrics exceed the supported text size."
        case .invalidEncoding: "Use UTF-8 text or UTF-16 text with a byte-order mark."
        case .invalidText: "The supplied lyrics contain unsupported control characters."
        case .emptyLyrics: "The supplied text contains no lyrics."
        case .tooManyLines: "The supplied lyrics contain too many lines."
        case .tooManyCues: "The supplied lyrics contain too many timed cues."
        case .malformedLRC(let line): "Lyrics timing or metadata on line \(line) is malformed."
        case .timestampOutOfRange(let line): "Lyrics timing on line \(line) is outside the supported range."
        }
    }
}

/// Pure parser for supplied plain text and line-timed LRC; no provider or generated timing.
public enum LyricsParser {
    public static let maximumInputBytes = 1_048_576
    public static let maximumLines = 10_000
    public static let maximumCues = 20_000
    public static let maximumTimestamp: Double = 86_400

    /// Decodes strict UTF-8 or BOM-marked UTF-16, then validates the supplied document.
    public static func parse(data: Data, recording: LyricsRecording, format: LyricsFormat,
                             source: LyricsSource = .userImport) throws -> LyricsDocument {
        try Task.checkCancellation()
        guard data.count <= maximumInputBytes else { throw LyricsError.inputTooLarge }
        let bytes = [UInt8](data)
        let text: String
        if bytes.starts(with: [0xFF, 0xFE]) || bytes.starts(with: [0xFE, 0xFF]) {
            guard bytes.count.isMultiple(of: 2) else { throw LyricsError.invalidEncoding }
            let little = bytes[0] == 0xFF
            var units: [UInt16] = []
            units.reserveCapacity((bytes.count - 2) / 2)
            for index in stride(from: 2, to: bytes.count, by: 2) {
                let first = UInt16(bytes[index]), second = UInt16(bytes[index + 1])
                units.append(little ? first | (second << 8) : (first << 8) | second)
            }
            var index = 0
            while index < units.count {
                let unit = units[index]
                if (0xD800...0xDBFF).contains(unit) {
                    guard index + 1 < units.count, (0xDC00...0xDFFF).contains(units[index + 1]) else {
                        throw LyricsError.invalidEncoding
                    }
                    index += 2
                } else {
                    guard !(0xDC00...0xDFFF).contains(unit) else { throw LyricsError.invalidEncoding }
                    index += 1
                }
            }
            text = String(decoding: units, as: UTF16.self)
        } else {
            let content = bytes.starts(with: [0xEF, 0xBB, 0xBF]) ? Data(bytes.dropFirst(3)) : data
            guard let decoded = String(data: content, encoding: .utf8) else { throw LyricsError.invalidEncoding }
            text = decoded
        }
        return try parse(text: text, recording: recording, format: format, source: source)
    }

    /// Parses an already decoded supplied string with the same bounds and recording checks.
    public static func parse(text: String, recording: LyricsRecording, format: LyricsFormat,
                             source: LyricsSource = .userImport) throws -> LyricsDocument {
        try Task.checkCancellation()
        guard recording.isValid else { throw LyricsError.invalidRecording }
        let parsed = try parseText(text: text, format: format)
        return LyricsDocument(recording: recording, source: source, format: format, rawText: parsed.rawText,
                              lines: parsed.lines, metadata: parsed.metadata)
    }

    /// Parses provider text without assigning supplied provenance or opening a store.
    public static func parseProvider(text: String, descriptor: LyricsLookupDescriptor, format: LyricsFormat,
                                     provenance: LyricsProviderProvenance) throws -> LyricsResolvedContent {
        try Task.checkCancellation()
        guard provenance.descriptor == descriptor else { throw LyricsError.invalidRecording }
        let parsed = try parseText(text: text, format: format)
        if format == .lrc, parsed.lines.contains(where: { ($0.startTime ?? 0) > descriptor.durationSeconds + 2 }) {
            throw LyricsError.timestampOutOfRange(line: 1)
        }
        return LyricsResolvedContent(recording: descriptor.recording, format: format, rawText: parsed.rawText,
                                     lines: parsed.lines, metadata: parsed.metadata, provenance: .provider(provenance))
    }

    private struct ParsedText {
        let rawText: String
        let lines: [LyricsLine]
        let metadata: [String: String]
    }

    private static func parseText(text: String, format: LyricsFormat) throws -> ParsedText {
        let raw = text.hasPrefix("\u{FEFF}") ? String(text.dropFirst()) : text
        guard raw.utf8.count <= maximumInputBytes else { throw LyricsError.inputTooLarge }
        guard !raw.unicodeScalars.contains(where: { ($0.value < 32 && ![9, 10, 13].contains($0.value)) || $0.value == 127 }) else {
            throw LyricsError.invalidText
        }
        let sourceLines = raw.replacingOccurrences(of: "\r\n", with: "\n")
            .replacingOccurrences(of: "\r", with: "\n").components(separatedBy: "\n")
        guard sourceLines.count <= maximumLines else { throw LyricsError.tooManyLines }
        if format == .plain {
            guard sourceLines.contains(where: { !$0.trimmingCharacters(in: .whitespaces).isEmpty }) else { throw LyricsError.emptyLyrics }
            return ParsedText(rawText: raw,
                                  lines: sourceLines.enumerated().map { LyricsLine(id: $0.offset, text: $0.element, startTime: nil) },
                                  metadata: [:])
        }
        return try parseLRC(raw: raw, sourceLines: sourceLines)
    }

    private struct Cue {
        let id: Int
        let line: Int
        let text: String
        let time: Double
    }

    private static func parseLRC(raw: String, sourceLines: [String]) throws -> ParsedText {
        var cues: [Cue] = [], metadata: [String: String] = [:]
        var offsetMilliseconds = 0
        for (index, original) in sourceLines.enumerated() {
            try Task.checkCancellation()
            let line = index + 1
            var remaining = original.trimmingCharacters(in: .whitespaces)[...]
            if remaining.isEmpty { continue }
            var times: [Double] = []
            while remaining.first == "[" {
                guard let close = remaining.firstIndex(of: "]") else {
                    if times.isEmpty || remaining.dropFirst().first?.isASCII == true && remaining.dropFirst().first?.isNumber == true {
                        throw LyricsError.malformedLRC(line: line)
                    }
                    break
                }
                let tag = remaining[remaining.index(after: remaining.startIndex)..<close]
                let tail = remaining[remaining.index(after: close)...]
                if tag.first?.isASCII == true && tag.first?.isNumber == true {
                    times.append(try timestamp(tag, line: line))
                    remaining = tail
                } else if times.isEmpty {
                    guard tail.trimmingCharacters(in: .whitespaces).isEmpty,
                          let colon = tag.firstIndex(of: ":") else { throw LyricsError.malformedLRC(line: line) }
                    let key = String(tag[..<colon]).lowercased()
                    guard !key.isEmpty, key.utf8.count <= 64,
                          key.utf8.allSatisfy({ (97...122).contains($0) || (48...57).contains($0) || $0 == 95 }) else {
                        throw LyricsError.malformedLRC(line: line)
                    }
                    let value = String(tag[tag.index(after: colon)...]).trimmingCharacters(in: .whitespaces)
                    metadata[key] = value
                    if key == "offset" {
                        let digits = value.hasPrefix("+") || value.hasPrefix("-") ? value.dropFirst() : value[...]
                        guard !digits.isEmpty, digits.utf8.allSatisfy({ (48...57).contains($0) }),
                              let milliseconds = Int(value), (-86_400_000...86_400_000).contains(milliseconds) else {
                            throw LyricsError.malformedLRC(line: line)
                        }
                        offsetMilliseconds = milliseconds
                    }
                    remaining = ""
                    break
                } else { break }
            }
            if times.isEmpty {
                guard remaining.isEmpty else { throw LyricsError.malformedLRC(line: line) }
                continue
            }
            let body = String(remaining).trimmingCharacters(in: .whitespaces)
            for time in times {
                guard cues.count < maximumCues else { throw LyricsError.tooManyCues }
                cues.append(Cue(id: cues.count, line: line, text: body, time: time))
            }
        }
        guard cues.contains(where: { !$0.text.isEmpty }) else { throw LyricsError.emptyLyrics }
        let lines = try cues.map { cue in
            // Positive LRC offset shows earlier; timestamps before zero clamp to the recording start.
            let time = max(0, cue.time - Double(offsetMilliseconds) / 1_000)
            guard time.isFinite, time <= maximumTimestamp else { throw LyricsError.timestampOutOfRange(line: cue.line) }
            return LyricsLine(id: cue.id, text: cue.text, startTime: time)
        }.sorted {
            if $0.startTime != $1.startTime { return ($0.startTime ?? 0) < ($1.startTime ?? 0) }
            return $0.id < $1.id
        }
        return ParsedText(rawText: raw, lines: lines, metadata: metadata)
    }

    static func activeCues(in lines: [LyricsLine], isTimed: Bool, at position: Double) -> [LyricsLine] {
        guard isTimed, position.isFinite, position >= 0 else { return [] }
        var lower = 0, upper = lines.count
        while lower < upper {
            let middle = lower + (upper - lower) / 2
            if let start = lines[middle].startTime, start <= position { lower = middle + 1 }
            else { upper = middle }
        }
        guard lower > 0, let time = lines[lower - 1].startTime else { return [] }
        var first = lower - 1
        while first > 0, lines[first - 1].startTime == time { first -= 1 }
        return Array(lines[first..<lower])
    }

    private static func timestamp(_ tag: Substring, line: Int) throws -> Double {
        let parts = tag.split(separator: ":", omittingEmptySubsequences: false)
        guard parts.count == 2, !parts[0].isEmpty, parts[0].utf8.allSatisfy({ (48...57).contains($0) }) else {
            throw LyricsError.malformedLRC(line: line)
        }
        let seconds = parts[1].split(separator: ".", omittingEmptySubsequences: false)
        guard (1...2).contains(seconds.count), seconds[0].utf8.count == 2,
              seconds[0].utf8.allSatisfy({ (48...57).contains($0) }) else { throw LyricsError.malformedLRC(line: line) }
        var fraction: Double = 0
        if seconds.count == 2 {
            guard (1...3).contains(seconds[1].utf8.count), seconds[1].utf8.allSatisfy({ (48...57).contains($0) }),
                  let value = Int(seconds[1]) else { throw LyricsError.malformedLRC(line: line) }
            fraction = Double(value) / pow(10, Double(seconds[1].utf8.count))
        }
        guard let minutes = Int(parts[0]), minutes <= 1_440,
              let wholeSeconds = Int(seconds[0]), wholeSeconds < 60 else { throw LyricsError.timestampOutOfRange(line: line) }
        let value = Double(minutes) * 60 + Double(wholeSeconds) + fraction
        guard value.isFinite, value <= maximumTimestamp else { throw LyricsError.timestampOutOfRange(line: line) }
        return value
    }
}

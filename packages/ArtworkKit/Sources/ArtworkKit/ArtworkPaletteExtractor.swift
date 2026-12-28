#if canImport(CoreGraphics) && canImport(ImageIO)
import CoreGraphics
import ImageIO
#endif
#if canImport(CryptoKit)
import CryptoKit
#else
import Crypto
#endif
import Foundation
import RevAMPedDomain

/// Deterministic, bounded sRGB palette extraction without any UI-framework dependency.
public enum ArtworkPaletteExtractor {
    private static let sampleEdge = 32

    private struct Bin {
        var red = 0.0
        var green = 0.0
        var blue = 0.0
        var weight = 0.0

        var color: ArtworkColor {
            ArtworkColor(red: red / weight, green: green / weight, blue: blue / weight)
        }

        mutating func merge(_ other: Bin) {
            red += other.red
            green += other.green
            blue += other.blue
            weight += other.weight
        }
    }

    #if canImport(CoreGraphics) && canImport(ImageIO)
    private static let maximumInputBytes = ArtworkDecoder.maximumInputBytes

    /// Samples at most 1024 color-managed pixels on the concurrent executor. Input uses the
    /// image pipeline's byte/dimension limits; corrupt or fully transparent artwork returns nil.
    /// Swatches describe visible artwork only and do not guarantee text or control contrast.
    @concurrent public static func extract(from data: Data, source: MediaID) async -> ArtworkPalette? {
        guard !Task.isCancelled,
              let thumbnail = ArtworkDecoder.thumbnail(data, pixelSize: sampleEdge),
              let imageSource = CGImageSourceCreateWithData(thumbnail as CFData, nil),
              let image = CGImageSourceCreateImageAtIndex(imageSource, 0, nil),
              let space = CGColorSpace(name: CGColorSpace.sRGB),
              image.width <= sampleEdge, image.height <= sampleEdge else { return nil }
        var pixels = [UInt8](repeating: 0, count: image.width * image.height * 4)
        let drawn = pixels.withUnsafeMutableBytes { buffer in
            guard let context = CGContext(data: buffer.baseAddress, width: image.width, height: image.height,
                                          bitsPerComponent: 8, bytesPerRow: image.width * 4, space: space,
                                          bitmapInfo: CGBitmapInfo.byteOrder32Big.rawValue | CGImageAlphaInfo.premultipliedLast.rawValue) else { return false }
            context.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
            return true
        }
        guard drawn else { return nil }
        return extract(premultipliedRGBA: pixels, width: image.width, height: image.height,
                       artworkData: data, source: source)
    }
    #else
    // Portable checks have no ImageIO decoder. Mirror its original-artwork byte limit.
    private static let maximumInputBytes = 12 * 1024 * 1024
    #endif

    /// Tightly packed, premultiplied sRGB RGBA8 from the thumbnail. The revision belongs to
    /// the original artwork bytes, even when two images yield identical sampled colors.
    static func extract(premultipliedRGBA pixels: [UInt8], width: Int, height: Int,
                        artworkData data: Data, source: MediaID) -> ArtworkPalette? {
        guard !Task.isCancelled, !data.isEmpty, data.count <= maximumInputBytes,
              (1...sampleEdge).contains(width), (1...sampleEdge).contains(height),
              pixels.count == width * height * 4 else { return nil }
        var bins: [Int: Bin] = [:]
        for offset in stride(from: 0, to: pixels.count, by: 4) {
            let alpha = Double(pixels[offset + 3])
            // Transparent RGB is not visible artwork. Weight partially covered pixels by alpha.
            guard alpha >= 32 else { continue }
            let red = min(Double(pixels[offset]), alpha)
            let green = min(Double(pixels[offset + 1]), alpha)
            let blue = min(Double(pixels[offset + 2]), alpha)
            let key = (Int(red / alpha * 31) << 10) | (Int(green / alpha * 31) << 5) | Int(blue / alpha * 31)
            // Premultiplied channels already carry their alpha weight. Summing byte units
            // keeps equal coverage exact regardless of sample order, even after clustering.
            var bin = bins[key, default: Bin()]
            bin.red += red
            bin.green += green
            bin.blue += blue
            bin.weight += alpha
            bins[key] = bin
        }
        let ordered = bins.sorted { left, right in
            if left.value.weight == right.value.weight { return left.key < right.key }
            return left.value.weight > right.value.weight
        }
        guard let regions = cluster(ordered.map(\.value)),
              let dominant = regions.max(by: { $0.weight < $1.weight }),
              !Task.isCancelled else { return nil }
        let primary = dominant.color
        let total = regions.reduce(0.0) { $0 + $1.weight }
        // Apply coverage to coherent color regions, not exact RGB bins. Smooth gradients can
        // occupy much of a cover without any one quantized shade reaching this threshold.
        let candidates = regions.filter { $0.weight * 50 >= total } // Inclusive 2% in alpha units.
        let secondary = candidates.max { left, right in
            score(left, from: primary, total: total) < score(right, from: primary, total: total)
        }?.color ?? primary
        let distinct = candidates.filter { distance($0.color, primary) > 0.02 && distance($0.color, secondary) > 0.02 }
        let accent = distinct.max { left, right in
            accentScore(left, primary: primary, secondary: secondary, total: total)
                < accentScore(right, primary: primary, secondary: secondary, total: total)
        }?.color ?? (saturation(primary) >= saturation(secondary) ? primary : secondary)
        let revision = SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
        guard !Task.isCancelled else { return nil }
        return ArtworkPalette(primary: primary, secondary: secondary, accent: accent, source: source, artworkRevision: revision)
    }

    /// Weighted, deterministic clustering: at most eight centers and eight refinement passes
    /// over at most 1024 occupied bins. Every center is an average of visible source colors.
    private static func cluster(_ bins: [Bin]) -> [Bin]? {
        guard let first = bins.first else { return nil }
        var centers = [first.color]
        while centers.count < min(8, bins.count) {
            guard !Task.isCancelled else { return nil }
            var next: ArtworkColor?
            var greatestError = 0.0
            for bin in bins {
                let color = bin.color
                let error = centers.reduce(Double.infinity) { min($0, distance(color, $1)) } * bin.weight
                if error > greatestError {
                    next = color
                    greatestError = error
                }
            }
            guard let next, greatestError > 0 else { break }
            centers.append(next)
        }

        var regions: [Bin] = []
        for _ in 0..<8 {
            guard !Task.isCancelled else { return nil }
            regions = [Bin](repeating: Bin(), count: centers.count)
            for bin in bins {
                let color = bin.color
                var nearest = 0
                var leastDistance = Double.infinity
                for index in centers.indices {
                    let candidateDistance = distance(color, centers[index])
                    if candidateDistance < leastDistance {
                        nearest = index
                        leastDistance = candidateDistance
                    }
                }
                regions[nearest].merge(bin)
            }
            regions.removeAll { $0.weight == 0 }
            let refined = regions.map(\.color)
            if refined == centers { break }
            centers = refined
        }
        return regions
    }

    private static func distance(_ a: ArtworkColor, _ b: ArtworkColor) -> Double {
        let red = a.red - b.red
        let green = a.green - b.green
        let blue = a.blue - b.blue
        return red * red + green * green + blue * blue
    }

    private static func saturation(_ color: ArtworkColor) -> Double {
        let maximum = max(color.red, color.green, color.blue)
        let minimum = min(color.red, color.green, color.blue)
        return maximum > 0 ? (maximum - minimum) / maximum : 0
    }

    private static func score(_ bin: Bin, from primary: ArtworkColor, total: Double) -> Double {
        distance(bin.color, primary) * sqrt(bin.weight / total)
    }

    private static func accentScore(_ bin: Bin, primary: ArtworkColor, secondary: ArtworkColor, total: Double) -> Double {
        min(distance(bin.color, primary), distance(bin.color, secondary))
            * sqrt(bin.weight / total) * (0.35 + saturation(bin.color))
    }
}

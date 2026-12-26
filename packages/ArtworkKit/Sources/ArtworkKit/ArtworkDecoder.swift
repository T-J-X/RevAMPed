import Foundation
import ImageIO
import UniformTypeIdentifiers

enum ArtworkDecoder {
    static let maximumInputBytes = 12 * 1024 * 1024
    static let maximumThumbnailBytes = 20 * 1024 * 1024
    static let maximumThumbnailDimension = 2_048
    static let maximumSourceDimension = 16_384
    static let maximumSourcePixels = 64_000_000

    /// Must run on the artwork worker executor, never during a view body or render callback.
    static func thumbnail(_ data: Data, pixelSize: Int) -> Data? {
        guard !Task.isCancelled, data.count <= maximumInputBytes,
              let source = CGImageSourceCreateWithData(data as CFData, [kCGImageSourceShouldCache: false] as CFDictionary),
              CGImageSourceGetStatus(source) == .statusComplete,
              let dimensions = dimensions(source),
              dimensions.width <= maximumSourceDimension,
              dimensions.height <= maximumSourceDimension,
              dimensions.width <= maximumSourcePixels / dimensions.height else { return nil }

        let size = min(max(pixelSize, 32), maximumThumbnailDimension)
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: size,
            kCGImageSourceShouldCacheImmediately: true
        ]
        guard !Task.isCancelled,
              let image = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary),
              image.width <= size, image.height <= size,
              !Task.isCancelled else { return nil }
        let output = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(output, UTType.png.identifier as CFString, 1, nil) else { return nil }
        CGImageDestinationAddImage(destination, image, nil)
        guard CGImageDestinationFinalize(destination), output.length <= maximumThumbnailBytes, !Task.isCancelled else { return nil }
        return output as Data
    }

    static func isValidThumbnail(_ data: Data, pixelSize: Int) -> Bool {
        guard !data.isEmpty, data.count <= maximumThumbnailBytes,
              let source = CGImageSourceCreateWithData(data as CFData, [kCGImageSourceShouldCache: false] as CFDictionary),
              CGImageSourceGetStatus(source) == .statusComplete,
              CGImageSourceGetType(source) as String? == UTType.png.identifier,
              let dimensions = dimensions(source),
              dimensions.width <= pixelSize, dimensions.height <= pixelSize else { return false }
        return CGImageSourceCreateImageAtIndex(source, 0, [kCGImageSourceShouldCache: false] as CFDictionary) != nil
    }

    private static func dimensions(_ source: CGImageSource) -> (width: Int, height: Int)? {
        guard let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let width = properties[kCGImagePropertyPixelWidth] as? NSNumber,
              let height = properties[kCGImagePropertyPixelHeight] as? NSNumber,
              width.intValue > 0, height.intValue > 0 else { return nil }
        return (width.intValue, height.intValue)
    }
}

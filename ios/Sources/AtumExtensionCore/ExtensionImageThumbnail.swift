import CoreGraphics
import Foundation
import ImageIO
import UniformTypeIdentifiers

/// Bounded `CGImageSource` thumbnail decoder shared by Notification Service,
/// Share, and Widget extensions. Always disables source image caching
/// (`kCGImageSourceShouldCache: false`) and forces immediate thumbnail decode
/// to stay safely within iOS extension memory ceilings (24 MiB NSE budget).
public enum ExtensionImageThumbnail {
    private static var sourceOptions: CFDictionary { [kCGImageSourceShouldCache: false] as CFDictionary }

    public static func cgImage(url: URL, maxPixelSize: Int) -> CGImage? {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, sourceOptions) else { return nil }
        return thumbnail(from: source, maxPixelSize: maxPixelSize)
    }

    public static func cgImage(data: Data, maxPixelSize: Int, maximumBytes: Int? = nil) -> CGImage? {
        if let maximumBytes, data.count > maximumBytes { return nil }
        guard let source = CGImageSourceCreateWithData(data as CFData, sourceOptions) else { return nil }
        return thumbnail(from: source, maxPixelSize: maxPixelSize)
    }

    /// Decodes a bounded thumbnail and re-encodes it compactly: JPEG for opaque
    /// images, PNG when transparency is present. Undecodable bytes return nil.
    public static func normalizedData(from data: Data, maxPixelSize: Int,
                                      maximumBytes: Int = 4 * 1_024 * 1_024,
                                      jpegQuality: Double = 0.85) -> Data? {
        guard let image = cgImage(data: data, maxPixelSize: maxPixelSize, maximumBytes: maximumBytes) else {
            return nil
        }
        let opaque = [.none, .noneSkipFirst, .noneSkipLast].contains(image.alphaInfo)
        let output = NSMutableData()
        let type = (opaque ? UTType.jpeg : UTType.png).identifier as CFString
        guard let destination = CGImageDestinationCreateWithData(output, type, 1, nil) else { return nil }
        CGImageDestinationAddImage(
            destination, image,
            opaque ? [kCGImageDestinationLossyCompressionQuality: jpegQuality] as CFDictionary : nil
        )
        guard CGImageDestinationFinalize(destination) else { return nil }
        return output as Data
    }

    /// Validates an image's container UTType and exact pixel dimensions without
    /// decoding or caching its full pixel buffer.
    public static func isValidImage(_ data: Data, typeIdentifier: String,
                                    width: Int, height: Int, maximumBytes: Int) -> Bool {
        guard !data.isEmpty, data.count <= maximumBytes,
              let source = CGImageSourceCreateWithData(data as CFData, sourceOptions),
              CGImageSourceGetType(source) as String? == typeIdentifier,
              let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any] else {
            return false
        }
        return properties[kCGImagePropertyPixelWidth] as? Int == width
            && properties[kCGImagePropertyPixelHeight] as? Int == height
    }

    private static func thumbnail(from source: CGImageSource, maxPixelSize: Int) -> CGImage? {
        let options = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: max(1, maxPixelSize),
            kCGImageSourceShouldCacheImmediately: true,
        ] as CFDictionary
        return CGImageSourceCreateThumbnailAtIndex(source, 0, options)
    }
}

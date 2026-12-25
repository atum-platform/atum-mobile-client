import CoreGraphics
import CoreText
import Foundation
import ImageIO
import UniformTypeIdentifiers

/// Pure CoreGraphics/CoreText circular monogram renderer shared by Push
/// Notifications and Share Suggestions. Uses Apple system frameworks only
/// (zero third-party deps, zero UIKit dependency, zero resource bundles).
public enum ExtensionMonogramRenderer {
    /// One sRGB colour stop of the Atum Kit light `monogram` gradient
    /// (`atum-kit-tokens.json`, `gradients.light.monogram`).
    public struct Stop: Equatable, Sendable {
        public let red: Double
        public let green: Double
        public let blue: Double

        public init(red: Double, green: Double, blue: Double) {
            self.red = red
            self.green = green
            self.blue = blue
        }
    }

    public static let lightGradientStops = [
        Stop(red: 169 / 255, green: 173 / 255, blue: 181 / 255),
        Stop(red: 134 / 255, green: 138 / 255, blue: 147 / 255),
    ]

    /// Renders a circular monogram with the Atum Kit light gradient (top to
    /// bottom) and a centered white semibold initial at 37% of `side`, encoded
    /// as PNG bytes ready for `INImage`.
    public static func pngData(for name: String, side: Int = 192) -> Data? {
        let pixels = max(1, side)
        guard let colorSpace = CGColorSpace(name: CGColorSpace.sRGB),
              let context = CGContext(
                  data: nil, width: pixels, height: pixels, bitsPerComponent: 8, bytesPerRow: 0,
                  space: colorSpace, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
              ) else {
            return nil
        }

        let dimension = CGFloat(pixels)
        let rect = CGRect(x: 0, y: 0, width: dimension, height: dimension)
        context.addEllipse(in: rect)
        context.clip()

        let colors = lightGradientStops.map {
            CGColor(colorSpace: colorSpace, components: [$0.red, $0.green, $0.blue, 1])!
        } as CFArray
        if let gradient = CGGradient(colorsSpace: colorSpace, colors: colors, locations: [0, 1]) {
            // CGContext origin is bottom-left: start at top (y = dimension) and end at bottom (y = 0).
            context.drawLinearGradient(
                gradient,
                start: CGPoint(x: 0, y: dimension),
                end: CGPoint(x: 0, y: 0),
                options: []
            )
        }

        let initial = AvatarMonogram.text(for: name)
        let font = semiboldSystemFont(size: dimension * 0.37)
        let white = CGColor(colorSpace: colorSpace, components: [1, 1, 1, 1])!
        let attributes = [
            kCTFontAttributeName: font,
            kCTForegroundColorAttributeName: white,
        ] as CFDictionary
        if let attributed = CFAttributedStringCreate(kCFAllocatorDefault, initial as CFString, attributes) {
            let line = CTLineCreateWithAttributedString(attributed)
            var ascent: CGFloat = 0
            var descent: CGFloat = 0
            var leading: CGFloat = 0
            let width = CGFloat(CTLineGetTypographicBounds(line, &ascent, &descent, &leading))
            let x = (dimension - width) / 2
            let y = (dimension - (ascent + descent)) / 2 + descent
            context.textMatrix = .identity
            context.textPosition = CGPoint(x: x, y: y)
            CTLineDraw(line, context)
        }

        guard let cgImage = context.makeImage() else { return nil }
        let output = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(
            output, UTType.png.identifier as CFString, 1, nil
        ) else {
            return nil
        }
        CGImageDestinationAddImage(destination, cgImage, nil)
        guard CGImageDestinationFinalize(destination) else { return nil }
        return output as Data
    }

    private static func semiboldSystemFont(size: CGFloat) -> CTFont {
        let base = CTFontCreateUIFontForLanguage(.system, size, nil)
            ?? CTFontCreateWithName("HelveticaNeue" as CFString, size, nil)
        let traits = [kCTFontWeightTrait: 0.23] as CFDictionary
        let descriptor = CTFontDescriptorCreateCopyWithAttributes(
            CTFontCopyFontDescriptor(base),
            [kCTFontTraitsAttribute: traits] as CFDictionary
        )
        return CTFontCreateWithFontDescriptor(descriptor, size, nil)
    }
}

import Foundation

/// Slice T (`T-M2`): bounded OKLCH seeds from a company logo, and the sRGB
/// preview of one seed.
///
/// - `rgbToOklch` and `extractLogoSwatches` port Desktop `0.20.87`
///   `workspace-theme.ts:19-71` (Ottosson's OKLab, as in the vendored MIT T3
///   `themePalette.ts`), so the phone sends the seeds the desktop would for the
///   same 64×64 straight-alpha RGBA buffer.
/// - `oklchToSRGB` ports the Shell's gamut-mapped `paint`
///   (`company-workspace-theme.ts:57-81`): only the selector's preview circles
///   use it. Team Space itself paints the tokens the server derived.
public enum CompanyWorkspaceThemeSwatches {
    /// Side of the square buffer the logo is downsampled to.
    public static let side = 64
    static let bins = 24

    /// sRGB bytes to OKLCH, unclamped (white sits a hair under `l == 1`).
    public static func rgbToOklch(red: UInt8, green: UInt8, blue: UInt8) -> CompanyWorkspaceThemeSwatch {
        func linear(_ byte: UInt8) -> Double {
            let v = Double(byte) / 255
            return v <= 0.04045 ? v / 12.92 : pow((v + 0.055) / 1.055, 2.4)
        }
        let (lr, lg, lb) = (linear(red), linear(green), linear(blue))
        let l = cbrt(0.4122214708 * lr + 0.5363325363 * lg + 0.0514459929 * lb)
        let m = cbrt(0.2119034982 * lr + 0.6806995451 * lg + 0.1073969566 * lb)
        let s = cbrt(0.0883024619 * lr + 0.2817188376 * lg + 0.6299787005 * lb)
        let a = 1.9779984951 * l - 2.428592205 * m + 0.4505937099 * s
        let b = 0.0259040371 * l + 0.7827717662 * m - 0.808675766 * s
        return CompanyWorkspaceThemeSwatch(
            unchecked: 0.2104542553 * l + 0.793617785 * m - 0.0040720468 * s,
            c: hypot(a, b),
            h: degrees(atan2(b, a)))
    }

    /// Ranked swatches (at most four) from straight-alpha RGBA bytes: translucent
    /// (`alpha < 128`), near-white, near-black and grey pixels are dropped; fewer
    /// than 3 % of the opaque pixels left means no distinct colour (`[]`).
    public static func extractLogoSwatches(rgba: [UInt8]) -> [CompanyWorkspaceThemeSwatch] {
        struct Bin { var w = 0.0, l = 0.0, c = 0.0, x = 0.0, y = 0.0 }
        var histogram = [Bin](repeating: Bin(), count: bins)
        var opaque = 0
        var kept = 0
        var index = 0
        while index + 3 < rgba.count {
            defer { index += 4 }
            guard rgba[index + 3] >= 128 else { continue }
            opaque += 1
            let pixel = rgbToOklch(red: rgba[index], green: rgba[index + 1], blue: rgba[index + 2])
            let (l, c, h) = (pixel.l, pixel.c, pixel.h)
            if l > 0.93 || l < 0.15 || c < 0.04 { continue }
            kept += 1
            let weight = c * (1 - abs(l - 0.6))
            let slot = Int((h / (360 / Double(bins))).rounded(.down)) % bins
            let radians = h * .pi / 180
            histogram[slot].w += weight
            histogram[slot].l += weight * l
            histogram[slot].c += weight * c
            histogram[slot].x += weight * cos(radians)
            histogram[slot].y += weight * sin(radians)
        }
        guard opaque > 0, Double(kept) >= Double(opaque) * 0.03 else { return [] }

        // A stable sort, like `Array.prototype.sort`: equal weights keep hue order.
        let ranked = histogram.enumerated().filter { $0.element.w > 0 }
            .sorted { $0.element.w != $1.element.w ? $0.element.w > $1.element.w : $0.offset < $1.offset }
            .prefix(CompanyWorkspaceThemeContract.maximumSwatches)
        return ranked.map { _, bin in
            CompanyWorkspaceThemeSwatch(unchecked: bounded(bin.l / bin.w, 1),
                                        c: bounded(bin.c / bin.w, 0.4),
                                        h: bounded(degrees(atan2(bin.y, bin.x)), 360))
        }
    }

    /// The seed as opaque sRGB, reducing only out-of-gamut chroma so hue and
    /// lightness hold (the Shell's `paint`, byte for byte).
    public static func oklchToSRGB(_ swatch: CompanyWorkspaceThemeSwatch) -> CompanyWorkspaceThemeColor {
        let (l, h) = (swatch.l, swatch.h)
        func fits(_ chroma: Double) -> Bool {
            let rgb = linearSRGB(l: l, c: chroma, h: h)
            return [rgb.0, rgb.1, rgb.2].allSatisfy { $0 >= -0.0001 && $0 <= 1.0001 }
        }
        var low = 0.0
        var high = swatch.c
        if fits(swatch.c) { low = swatch.c }
        while high - low > 1e-6 {
            let mid = (low + high) / 2
            if fits(mid) { low = mid } else { high = mid }
        }
        func byte(_ v: Double) -> UInt8 {
            let channel = v <= 0.0031308 ? v * 12.92 : 1.055 * pow(v, 1 / 2.4) - 0.055
            return UInt8((max(0, min(1, channel)) * 255).rounded())
        }
        let rgb = linearSRGB(l: l, c: low, h: h)
        return CompanyWorkspaceThemeColor(red: byte(rgb.0), green: byte(rgb.1), blue: byte(rgb.2))
    }

    // MARK: - Helpers

    private static func linearSRGB(l: Double, c: Double, h: Double) -> (Double, Double, Double) {
        let a = c * cos(h * .pi / 180), b = c * sin(h * .pi / 180)
        func cube(_ v: Double) -> Double { v * v * v }
        let x = cube(l + 0.3963377774 * a + 0.2158037573 * b)
        let y = cube(l - 0.1055613458 * a - 0.0638541728 * b)
        let z = cube(l - 0.0894841775 * a - 1.291485548 * b)
        return (4.0767416621 * x - 3.3077115913 * y + 0.2309699292 * z,
                -1.2684380046 * x + 2.6097574011 * y - 0.3413193965 * z,
                -0.0041960863 * x - 0.7034186147 * y + 1.707614701 * z)
    }

    /// `((atan2 · 180 / π) + 360) % 360`.
    private static func degrees(_ radians: Double) -> Double {
        (radians * 180 / .pi + 360).truncatingRemainder(dividingBy: 360)
    }

    /// Clamped to `0...maximum`, then rounded to three decimals (`Math.round`; never negative here).
    private static func bounded(_ value: Double, _ maximum: Double) -> Double {
        (min(maximum, max(0, value)) * 1000).rounded() / 1000
    }
}

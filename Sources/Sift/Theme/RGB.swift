import AppKit
import SwiftUI

/// A plain, Sendable, Codable colour. SwiftUI `Color` is neither Codable nor
/// easy to inspect, so themes and extracted artwork colours use this.
struct RGB: Codable, Hashable, Sendable {
    var r: Double
    var g: Double
    var b: Double

    init(_ r: Double, _ g: Double, _ b: Double) {
        self.r = r; self.g = g; self.b = b
    }

    init(hex: String) {
        let s = hex.trimmingCharacters(in: CharacterSet(charactersIn: "#"))
        let v = UInt32(s, radix: 16) ?? 0
        self.init(Double((v >> 16) & 0xFF) / 255, Double((v >> 8) & 0xFF) / 255, Double(v & 0xFF) / 255)
    }

    init(_ color: Color) {
        let ns = NSColor(color).usingColorSpace(.sRGB) ?? .gray
        self.init(Double(ns.redComponent), Double(ns.greenComponent), Double(ns.blueComponent))
    }

    var color: Color { Color(.sRGB, red: r, green: g, blue: b) }

    var hex: String {
        String(format: "#%02X%02X%02X", Int(r * 255), Int(g * 255), Int(b * 255))
    }

    // MARK: HSB helpers

    var hsb: (h: Double, s: Double, b: Double) {
        let maxV = max(r, g, b), minV = min(r, g, b), delta = maxV - minV
        var h = 0.0
        if delta > 0 {
            if maxV == r { h = ((g - b) / delta).truncatingRemainder(dividingBy: 6) }
            else if maxV == g { h = (b - r) / delta + 2 }
            else { h = (r - g) / delta + 4 }
            h /= 6
            if h < 0 { h += 1 }
        }
        return (h, maxV == 0 ? 0 : delta / maxV, maxV)
    }

    init(h: Double, s: Double, b: Double) {
        let ns = NSColor(hue: h, saturation: s, brightness: b, alpha: 1)
        self.init(Double(ns.redComponent), Double(ns.greenComponent), Double(ns.blueComponent))
    }

    var luminance: Double { 0.2126 * r + 0.7152 * g + 0.0722 * b }

    /// Same hue, with saturation/brightness clamped into a range.
    func adjusted(saturation: ClosedRange<Double> = 0...1, brightness: ClosedRange<Double> = 0...1) -> RGB {
        let c = hsb
        return RGB(h: c.h, s: min(max(c.s, saturation.lowerBound), saturation.upperBound),
                   b: min(max(c.b, brightness.lowerBound), brightness.upperBound))
    }

    /// A version vivid enough to use as an accent on a dark background.
    var asAccent: RGB { adjusted(saturation: 0.45...1, brightness: 0.75...1) }

    /// WCAG relative luminance (gamma-corrected), for contrast checks.
    var relativeLuminance: Double {
        func lin(_ c: Double) -> Double { c <= 0.04045 ? c / 12.92 : pow((c + 0.055) / 1.055, 2.4) }
        return 0.2126 * lin(r) + 0.7152 * lin(g) + 0.0722 * lin(b)
    }

    /// Contrast ratio against another colour (1…21).
    func contrast(with other: RGB) -> Double {
        let a = relativeLuminance, b = other.relativeLuminance
        return (max(a, b) + 0.05) / (min(a, b) + 0.05)
    }

    /// The same hue made readable as text/icons on a light background
    /// (yellow → deep gold, mint → teal); colours that already work are kept.
    var forLightBackground: RGB {
        let white = RGB(0.97, 0.97, 0.97)
        var c = hsb
        var out = self
        // A touch richer as it darkens, so it stays a colour instead of mud.
        while out.contrast(with: white) < 3.6, c.b > 0.2 {
            c.b -= 0.03
            c.s = min(1, c.s + (c.s > 0.15 ? 0.02 : 0))
            out = RGB(h: c.h, s: c.s, b: c.b)
        }
        return out
    }

    /// Readable on a dark background: too-dark accents are lifted.
    var forDarkBackground: RGB {
        let black = RGB(0.08, 0.08, 0.09)
        var c = hsb
        var out = self
        while out.contrast(with: black) < 4.5, c.b < 1 {
            c.b = min(1, c.b + 0.03)
            c.s = max(0, c.s - 0.01)
            out = RGB(h: c.h, s: c.s, b: c.b)
        }
        return out
    }

    var nsColor: NSColor { NSColor(srgbRed: r, green: g, blue: b, alpha: 1) }
}

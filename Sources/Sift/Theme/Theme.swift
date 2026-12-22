import AppKit
import SwiftUI

/// A named colour scheme for the animated background (same presets as Flow).
struct ThemePreset: Identifiable, Hashable, Sendable {
    let id: String
    let name: String
    let colors: [RGB]
    let accent: RGB

    static let all: [ThemePreset] = [
        preset("midnight", "Midnight", ["#0F0C29", "#302B63", "#24243E", "#6A3093"], accent: "#9D7BFF"),
        preset("aurora", "Aurora", ["#00C9A7", "#00A3E0", "#7B2FF7", "#10133A"], accent: "#2EF2C4"),
        preset("ocean", "Ocean", ["#1CB5E0", "#000851", "#2C5364", "#43C6AC"], accent: "#3FD0FF"),
        preset("sunset", "Sunset", ["#FF5F6D", "#FFC371", "#C33764", "#1D2671"], accent: "#FF8A5C"),
        preset("neon", "Neon", ["#FF00C8", "#00E5FF", "#6A00FF", "#0A0018"], accent: "#FF3DDB"),
        preset("forest", "Forest", ["#134E5E", "#71B280", "#0B3D2E", "#A8E063"], accent: "#8BE07A"),
        preset("lava", "Lava", ["#F12711", "#F5AF19", "#8E0E00", "#1F1C18"], accent: "#FF6A2B"),
        preset("candy", "Candy", ["#FF9A9E", "#A18CD1", "#FBC2EB", "#84FAB0"], accent: "#FF6FB5"),
        preset("peach", "Peach", ["#FFB88C", "#DE6262", "#FFDDE1", "#EE9CA7"], accent: "#FF7E67"),
        preset("mono", "Mono", ["#232526", "#414345", "#0B0B0C", "#5B5B60"], accent: "#E8E8ED"),
    ]

    static func preset(_ id: String, _ name: String, _ hex: [String], accent: String) -> ThemePreset {
        ThemePreset(id: id, name: name, colors: hex.map(RGB.init(hex:)), accent: RGB(hex: accent))
    }

    static func named(_ id: String) -> ThemePreset { all.first { $0.id == id } ?? all[0] }
}

/// Appearance settings, stored inside `SiftSettings`.
struct ThemeSettings: Codable, Hashable, Sendable {
    enum Appearance: String, Codable, CaseIterable, Sendable { case dark, light, system }
    enum Density: String, Codable, CaseIterable, Sendable { case compact, comfortable }

    var presetID = "midnight"
    /// nil = the theme's own accent.
    var accentHex: String?
    var animatedBackground = true
    /// 0 = calm and dark, 1 = full colour.
    var vividness = 0.4
    var appearance = Appearance.dark
    var density = Density.comfortable

    init() {}

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let d = ThemeSettings()
        presetID = try c.decodeIfPresent(String.self, forKey: .presetID) ?? d.presetID
        accentHex = try c.decodeIfPresent(String.self, forKey: .accentHex)
        animatedBackground = try c.decodeIfPresent(Bool.self, forKey: .animatedBackground) ?? d.animatedBackground
        vividness = try c.decodeIfPresent(Double.self, forKey: .vividness) ?? d.vividness
        appearance = try c.decodeIfPresent(Appearance.self, forKey: .appearance) ?? d.appearance
        density = try c.decodeIfPresent(Density.self, forKey: .density) ?? d.density
    }

    var preset: ThemePreset { ThemePreset.named(presetID) }
    var palette: Palette { Palette(colors: preset.colors, accent: accentHex.map(RGB.init(hex:)) ?? preset.accent) }

    var colorScheme: ColorScheme? {
        switch appearance {
        case .dark: .dark
        case .light: .light
        case .system: nil
        }
    }
}

/// The colours the UI is currently painted with.
struct Palette: Equatable, Sendable {
    var colors: [RGB]
    var accent: RGB

    /// For text, icons, links, dots and strokes: a deeper shade in light mode,
    /// a bright one in dark mode, so it always reads.
    var accentColor: Color { Color(nsColor: Self.adaptive(accent)) }
    /// For soft tinted backgrounds (selection, your chat bubbles): the accent as
    /// chosen, which looks right at low opacity in both modes.
    var accentTint: Color { accent.color }

    static func adaptive(_ c: RGB) -> NSColor {
        let light = c.forLightBackground.nsColor, dark = c.forDarkBackground.nsColor
        return NSColor(name: nil) { appearance in
            appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua ? dark : light
        }
    }
    static let fallback = ThemeSettings().palette
}

enum AccentSwatches {
    static let all: [String] = [
        "#9D7BFF", "#FF4F8B", "#FF3B30", "#FF8A00", "#FFD60A", "#34C759",
        "#2EF2C4", "#00C7FF", "#0A84FF", "#5E5CE6", "#BF5AF2", "#E8E8ED",
    ]
}

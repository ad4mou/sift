import AppKit
import SwiftUI

/// The living background: soft blobs of the theme's colours (or the playing
/// album's) drifting like an aurora. Colours cross-fade when the song changes.
///
/// The motion is driven by Core Animation, which runs in the window server,
/// not by a SwiftUI timeline. A SwiftUI-driven animation re-rendered the whole
/// window every frame and cost ~35% CPU. This costs almost nothing in-app.
struct BackgroundView: View {
    let palette: Palette
    let theme: ThemeSettings
    /// Slows the drift to a crawl when nothing is playing.
    var isActive: Bool
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        AuroraLayerView(colors: palette.colors.isEmpty ? Palette.fallback.colors : palette.colors,
                        speed: theme.animatedBackground ? (isActive ? 1 : 0.25) : 0)
            .overlay(dimming)
            .ignoresSafeArea()
    }

    /// Darkens (or lightens) the colours so text stays readable; vividness controls how much.
    private var dimming: some View {
        let amount = 0.82 - theme.vividness * 0.6
        return Group {
            if colorScheme == .dark {
                LinearGradient(colors: [.black.opacity(amount), .black.opacity(min(0.95, amount + 0.15))],
                               startPoint: .top, endPoint: .bottom)
            } else {
                LinearGradient(colors: [.white.opacity(amount), .white.opacity(min(0.95, amount + 0.1))],
                               startPoint: .top, endPoint: .bottom)
            }
        }
        .animation(.easeInOut(duration: 0.4), value: theme.vividness)
    }
}

private struct AuroraLayerView: NSViewRepresentable {
    let colors: [RGB]
    let speed: Float

    func makeNSView(context: Context) -> AuroraNSView { AuroraNSView() }

    func updateNSView(_ view: AuroraNSView, context: Context) {
        view.update(colors: colors, speed: speed)
    }
}

/// Five large radial-gradient blobs on a dark base, each wandering along its
/// own slow looping path.
final class AuroraNSView: NSView {
    private let base = CALayer()
    private var blobs: [CAGradientLayer] = []
    private var colors: [RGB] = []
    private var lastSize: CGSize = .zero

    /// Relative paths each blob loops along (x, y in 0…1).
    private static let paths: [[CGPoint]] = [
        [CGPoint(x: 0.15, y: 0.2), CGPoint(x: 0.4, y: 0.35), CGPoint(x: 0.25, y: 0.6), CGPoint(x: 0.1, y: 0.4)],
        [CGPoint(x: 0.85, y: 0.15), CGPoint(x: 0.65, y: 0.4), CGPoint(x: 0.9, y: 0.55), CGPoint(x: 0.7, y: 0.25)],
        [CGPoint(x: 0.5, y: 0.85), CGPoint(x: 0.3, y: 0.7), CGPoint(x: 0.6, y: 0.6), CGPoint(x: 0.75, y: 0.9)],
        [CGPoint(x: 0.3, y: 0.95), CGPoint(x: 0.1, y: 0.75), CGPoint(x: 0.35, y: 0.85), CGPoint(x: 0.2, y: 1.0)],
        [CGPoint(x: 0.65, y: 0.5), CGPoint(x: 0.45, y: 0.3), CGPoint(x: 0.55, y: 0.15), CGPoint(x: 0.8, y: 0.35)],
    ]
    private static let durations: [CFTimeInterval] = [26, 31, 23, 37, 29]

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        layer = CALayer()
        layer?.addSublayer(base)
        for _ in Self.paths {
            let blob = CAGradientLayer()
            blob.type = .radial
            blob.startPoint = CGPoint(x: 0.5, y: 0.5)
            blob.endPoint = CGPoint(x: 1, y: 1)
            blob.locations = [0, 0.45, 1]
            layer?.addSublayer(blob)
            blobs.append(blob)
        }
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    func update(colors newColors: [RGB], speed: Float) {
        if newColors != colors {
            colors = newColors
            applyColors(animated: true)
        }
        setSpeed(speed)
    }

    /// Changes speed without the blobs jumping: re-anchors the layer's clock
    /// so its current local time is preserved.
    private func setSpeed(_ speed: Float) {
        guard let layer, layer.speed != speed else { return }
        let current = layer.convertTime(CACurrentMediaTime(), from: nil)
        layer.speed = speed
        layer.timeOffset = current
        layer.beginTime = CACurrentMediaTime()
    }

    override func layout() {
        super.layout()
        guard bounds.size != lastSize, bounds.width > 0 else { return }
        lastSize = bounds.size
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        base.frame = bounds
        layoutBlobs()
        applyColors(animated: false)
        CATransaction.commit()
    }

    private func layoutBlobs() {
        let side = max(bounds.width, bounds.height) * 0.95
        for (i, blob) in blobs.enumerated() {
            blob.bounds = CGRect(x: 0, y: 0, width: side, height: side)
            let path = Self.paths[i].map { CGPoint(x: $0.x * bounds.width, y: $0.y * bounds.height) }
            blob.position = path[0]

            let move = CAKeyframeAnimation(keyPath: "position")
            move.values = (path + [path[0]]).map { NSValue(point: $0) }
            move.duration = Self.durations[i]
            move.calculationMode = .cubic
            move.repeatCount = .infinity
            blob.add(move, forKey: "drift")

            let breathe = CABasicAnimation(keyPath: "transform.scale")
            breathe.fromValue = 0.85
            breathe.toValue = 1.15
            breathe.duration = Self.durations[i] / 2.3
            breathe.autoreverses = true
            breathe.repeatCount = .infinity
            breathe.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
            blob.add(breathe, forKey: "breathe")
        }
    }

    private func applyColors(animated: Bool) {
        guard !colors.isEmpty else { return }
        CATransaction.begin()
        CATransaction.setAnimationDuration(animated ? 1.4 : 0)
        CATransaction.setDisableActions(!animated)
        let darkest = colors.min { $0.luminance < $1.luminance } ?? colors[0]
        base.backgroundColor = darkest.adjusted(brightness: 0...0.35).cgColor
        for (i, blob) in blobs.enumerated() {
            let c = colors[i % colors.count]
            blob.colors = [c.cgColor(alpha: 0.95), c.cgColor(alpha: 0.45), c.cgColor(alpha: 0)]
        }
        CATransaction.commit()
    }
}

private extension RGB {
    var cgColor: CGColor { cgColor(alpha: 1) }
    func cgColor(alpha: Double) -> CGColor {
        CGColor(srgbRed: r, green: g, blue: b, alpha: alpha)
    }
}

// Renders Sift's app icon: swift design/make-icon.swift out.png
import AppKit

let S: CGFloat = 1024
let out = CommandLine.arguments.count > 1 ? CommandLine.arguments[1] : "icon.png"
let cs = CGColorSpace(name: CGColorSpace.displayP3)!
let ctx = CGContext(data: nil, width: Int(S), height: Int(S), bitsPerComponent: 8, bytesPerRow: 0,
                    space: cs, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
func c(_ r: CGFloat, _ g: CGFloat, _ b: CGFloat, _ a: CGFloat = 1) -> CGColor { CGColor(colorSpace: cs, components: [r, g, b, a])! }

// macOS grid: 824pt body centred, continuous corners.
let body = CGRect(x: 100, y: 100, width: 824, height: 824)
let shape = CGPath(roundedRect: body, cornerWidth: 185, cornerHeight: 185, transform: nil)

// Drop shadow.
ctx.saveGState()
ctx.setShadow(offset: CGSize(width: 0, height: -12), blur: 28, color: c(0, 0, 0, 0.35))
ctx.addPath(shape); ctx.setFillColor(c(0.07, 0.07, 0.09)); ctx.fillPath()
ctx.restoreGState()

// Background: deep graphite gradient with a soft warm glow up top.
ctx.saveGState()
ctx.addPath(shape); ctx.clip()
let bg = CGGradient(colorsSpace: cs, colors: [c(0.17, 0.17, 0.20), c(0.06, 0.06, 0.08)] as CFArray, locations: [0, 1])!
ctx.drawLinearGradient(bg, start: CGPoint(x: 0, y: body.maxY), end: CGPoint(x: 0, y: body.minY), options: [])
let glow = CGGradient(colorsSpace: cs, colors: [c(1, 0.84, 0.04, 0.16), c(1, 0.84, 0.04, 0)] as CFArray, locations: [0, 1])!
ctx.drawRadialGradient(glow, startCenter: CGPoint(x: 512, y: 380), startRadius: 0,
                       endCenter: CGPoint(x: 512, y: 380), endRadius: 360, options: [])
// Hairline top highlight.
ctx.addPath(shape); ctx.setStrokeColor(c(1, 1, 1, 0.10)); ctx.setLineWidth(4); ctx.strokePath()
ctx.restoreGState()

// The sieve: bars narrowing to one gold bar.
func bar(_ y: CGFloat, _ w: CGFloat, _ color: CGColor, glow: Bool = false) {
    let h: CGFloat = 76
    let r = CGRect(x: 512 - w / 2, y: y - h / 2, width: w, height: h)
    let p = CGPath(roundedRect: r, cornerWidth: h / 2, cornerHeight: h / 2, transform: nil)
    ctx.saveGState()
    if glow { ctx.setShadow(offset: .zero, blur: 40, color: c(1, 0.84, 0.04, 0.55)) }
    ctx.addPath(p); ctx.setFillColor(color); ctx.fillPath()
    ctx.restoreGState()
}
bar(680, 520, c(1, 1, 1, 0.92))
bar(530, 360, c(1, 1, 1, 0.55))
bar(380, 180, c(1, 0.84, 0.04), glow: true)

let img = ctx.makeImage()!
let rep = NSBitmapImageRep(cgImage: img)
try! rep.representation(using: .png, properties: [:])!.write(to: URL(fileURLWithPath: out))

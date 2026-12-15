import AppKit
import CoreGraphics

let S: CGFloat = 1024
let space = CGColorSpace(name: CGColorSpace.displayP3)!
func c(_ hex: UInt32, _ a: CGFloat = 1) -> CGColor {
    CGColor(colorSpace: space, components: [CGFloat(hex >> 16 & 0xFF) / 255, CGFloat(hex >> 8 & 0xFF) / 255, CGFloat(hex & 0xFF) / 255, a])!
}
func squircle(_ r: CGRect, _ radius: CGFloat) -> CGPath { CGPath(roundedRect: r, cornerWidth: radius, cornerHeight: radius, transform: nil) }

let ctx = CGContext(data: nil, width: Int(S), height: Int(S), bitsPerComponent: 8, bytesPerRow: 0, space: space,
                    bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
// Frame recreated from the reference artwork (black bezel, violet screen). Coordinates: origin bottom-left.
let outer = CGRect(x: 100, y: 100, width: 824, height: 824)
// Drop shadow
ctx.saveGState()
ctx.setShadow(offset: CGSize(width: 0, height: -14), blur: 40, color: c(0x000000, 0.45))
ctx.addPath(squircle(outer, 200)); ctx.setFillColor(c(0x1a1a1d)); ctx.fillPath()
ctx.restoreGState()
// Bezel gradient
ctx.saveGState()
ctx.addPath(squircle(outer, 200)); ctx.clip()
ctx.drawLinearGradient(CGGradient(colorsSpace: space, colors: [c(0x45444a), c(0x1f1f22), c(0x111113)] as CFArray, locations: [0, 0.45, 1])!,
                       start: CGPoint(x: 512, y: 924), end: CGPoint(x: 512, y: 100), options: [])
ctx.restoreGState()
// Screen
let inner = CGRect(x: 162, y: 162, width: 700, height: 700)
ctx.saveGState()
ctx.addPath(squircle(inner, 140)); ctx.clip()
ctx.drawLinearGradient(CGGradient(colorsSpace: space,
                                  colors: [c(0x120b3a), c(0x2a1b86), c(0x4b2fb8), c(0x7a52d6), c(0xb79ae9)] as CFArray,
                                  locations: [0, 0.3, 0.55, 0.8, 1])!,
                       start: CGPoint(x: 512, y: 862), end: CGPoint(x: 512, y: 162), options: [])
// soft glow bottom
ctx.drawRadialGradient(CGGradient(colorsSpace: space, colors: [c(0xffffff, 0.12), c(0xffffff, 0)] as CFArray, locations: [0, 1])!,
                       startCenter: CGPoint(x: 512, y: 170), startRadius: 0, endCenter: CGPoint(x: 512, y: 170), endRadius: 420, options: [])
// inner top shade
ctx.drawLinearGradient(CGGradient(colorsSpace: space, colors: [c(0x000000, 0.35), c(0x000000, 0)] as CFArray, locations: [0, 1])!,
                       start: CGPoint(x: 512, y: 862), end: CGPoint(x: 512, y: 800), options: [])
ctx.restoreGState()
ctx.addPath(squircle(inner, 140)); ctx.setStrokeColor(c(0x000000, 0.5)); ctx.setLineWidth(3); ctx.strokePath()

// ---- Centre: the Audio MIDI Setup icon, rendered by macOS at full resolution
let midiPath = "/System/Applications/Utilities/Audio MIDI Setup.app"
let midi = NSWorkspace.shared.icon(forFile: midiPath)
let side: CGFloat = 560
let rect = CGRect(x: (S - side) / 2, y: (S - side) / 2 - 4, width: side, height: side)
var proposed = CGRect(origin: .zero, size: CGSize(width: side * 2, height: side * 2))
let midiImage = midi.cgImage(forProposedRect: &proposed, context: nil, hints: [.ctm: NSAffineTransform()])!
ctx.saveGState()
ctx.setShadow(offset: CGSize(width: 0, height: -10), blur: 30, color: c(0x000000, 0.45))
ctx.interpolationQuality = .high
ctx.draw(midiImage, in: rect)
ctx.restoreGState()

let image = ctx.makeImage()!
let out = URL(fileURLWithPath: CommandLine.arguments[1])
try FileManager.default.createDirectory(at: out, withIntermediateDirectories: true)
var entries: [String] = []
for base in [16, 32, 128, 256, 512] {
    for scale in [1, 2] {
        let px = base * scale
        let small = CGContext(data: nil, width: px, height: px, bitsPerComponent: 8, bytesPerRow: 0, space: space, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        small.interpolationQuality = .high
        small.draw(image, in: CGRect(x: 0, y: 0, width: px, height: px))
        let name = "icon_\(base)x\(base)@\(scale)x.png"
        try NSBitmapImageRep(cgImage: small.makeImage()!).representation(using: .png, properties: [:])!.write(to: out.appendingPathComponent(name))
        entries.append("{\"idiom\":\"mac\",\"scale\":\"\(scale)x\",\"size\":\"\(base)x\(base)\",\"filename\":\"\(name)\"}")
    }
}
try "{\"images\":[\(entries.joined(separator: ","))],\"info\":{\"version\":1,\"author\":\"xcode\"}}".write(to: out.appendingPathComponent("Contents.json"), atomically: true, encoding: .utf8)

// Renders the IPBar app icon: a globe with a green "connected" dot on a blue squircle.
// Usage: swift icon/make-icon.swift <out.png>
import AppKit

let size: CGFloat = 1024
let out = CommandLine.arguments[1]
let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: Int(size), pixelsHigh: Int(size), bitsPerSample: 8,
                           samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
let ctx = NSGraphicsContext.current!.cgContext

// macOS icon grid: 824pt body centred on a 1024 canvas, with a soft drop shadow.
let body = CGRect(x: 100, y: 100, width: 824, height: 824)
let squircle = CGPath(roundedRect: body, cornerWidth: 185, cornerHeight: 185, transform: nil)
ctx.saveGState()
ctx.setShadow(offset: CGSize(width: 0, height: -10), blur: 28, color: NSColor.black.withAlphaComponent(0.3).cgColor)
ctx.addPath(squircle); ctx.setFillColor(NSColor.black.cgColor); ctx.fillPath()
ctx.restoreGState()

ctx.saveGState()
ctx.addPath(squircle); ctx.clip()
let gradient = CGGradient(colorsSpace: CGColorSpaceCreateDeviceRGB(), colors: [
    NSColor(red: 0.22, green: 0.56, blue: 1.00, alpha: 1).cgColor,
    NSColor(red: 0.08, green: 0.25, blue: 0.70, alpha: 1).cgColor,
] as CFArray, locations: [0, 1])!
ctx.drawLinearGradient(gradient, start: CGPoint(x: 512, y: 924), end: CGPoint(x: 512, y: 100), options: [])
// Faint top sheen.
let sheen = CGGradient(colorsSpace: CGColorSpaceCreateDeviceRGB(), colors: [
    NSColor.white.withAlphaComponent(0.18).cgColor, NSColor.white.withAlphaComponent(0).cgColor,
] as CFArray, locations: [0, 1])!
ctx.drawLinearGradient(sheen, start: CGPoint(x: 512, y: 924), end: CGPoint(x: 512, y: 560), options: [])

// Globe.
let center = CGPoint(x: 492, y: 532)
let r: CGFloat = 250
let line: CGFloat = 26
let dot = CGPoint(x: center.x + r * 0.78, y: center.y - r * 0.78)
let dotR: CGFloat = 78
ctx.beginTransparencyLayer(auxiliaryInfo: nil)
ctx.setStrokeColor(NSColor.white.cgColor)
ctx.setLineWidth(line)
ctx.setLineCap(.round)
let globe = CGRect(x: center.x - r, y: center.y - r, width: 2 * r, height: 2 * r)
ctx.saveGState()
ctx.addEllipse(in: globe.insetBy(dx: line / 2, dy: line / 2)); ctx.clip()
ctx.strokeEllipse(in: CGRect(x: center.x - r * 0.45, y: center.y - r, width: r * 0.9, height: 2 * r))
ctx.move(to: CGPoint(x: center.x, y: center.y - r)); ctx.addLine(to: CGPoint(x: center.x, y: center.y + r))
for dy in [-0.5, 0, 0.5] {
    ctx.move(to: CGPoint(x: center.x - r, y: center.y + r * dy)); ctx.addLine(to: CGPoint(x: center.x + r, y: center.y + r * dy))
}
ctx.strokePath()
ctx.restoreGState()
ctx.strokeEllipse(in: globe.insetBy(dx: line / 2, dy: line / 2))

// Status dot: erase a gap in the globe lines, then draw the dot inside it.
ctx.setBlendMode(.clear)
ctx.fillEllipse(in: CGRect(x: dot.x - dotR - 24, y: dot.y - dotR - 24, width: 2 * (dotR + 24), height: 2 * (dotR + 24)))
ctx.setBlendMode(.normal)
ctx.endTransparencyLayer()
ctx.setFillColor(NSColor(red: 0.20, green: 0.80, blue: 0.40, alpha: 1).cgColor)
ctx.fillEllipse(in: CGRect(x: dot.x - dotR, y: dot.y - dotR, width: 2 * dotR, height: 2 * dotR))
ctx.restoreGState()

NSGraphicsContext.current = nil
try! rep.representation(using: .png, properties: [:])!.write(to: URL(fileURLWithPath: out))
